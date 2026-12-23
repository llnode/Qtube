import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';

const PAUSE_TASK_GRACE_MS = 5000;
const PAUSE_AUDIO_SESSION_GRACE_MS = 1200;
const CLOSE_SESSION_GRACE_MS = 4500;
const CLOSE_TASK_GRACE_MS = 5000;
const HANDOFF_PRESERVE_MAX_MS = 15000;
const LIVE_DURATION_METADATA_STEP_MS = 15000;
const AVSESSION_PIN_KEY = '__qtube_avsession_pin';

export class BackgroundPlayback {
  private static activeTaskId?: number;
  private static startingTask?: Promise<void>;
  private static activeOwner?: BackgroundPlayback;
  private static stopTaskTimer: number = -1;
  private static teardownSessionTimer: number = -1;
  private static deactivateAudioTimer: number = -1;
  private static handoffExpiryTimer: number = -1;
  private static audioSessionManager?: audio.AudioSessionManager;
  private static audioSessionActive: boolean = false;
  private static audioListenersRegistered: boolean = false;
  private static sharedSession?: avSession.AVSession;
  private static sharedSessionActive: boolean = false;
  private static sessionQueue: Promise<void> = Promise.resolve();
  private static readonly onAudioSessionDeactivated = (event?: audio.AudioSessionDeactivatedEvent): void => {
    BackgroundPlayback.audioSessionActive = false;
    const reason = event?.reason ?? -1;
    hilog.info(0x0, 'QtubeRelay', 'AudioSession deactivated reason=%{public}d', reason);
    const owner = BackgroundPlayback.activeOwner;
    if (!owner) {
      return;
    }
    const wasPausedByFocus = owner.pausedByFocus;
    owner.pausedByFocus = false;
    if (reason === audio.AudioSessionDeactivatedReason.DEACTIVATED_LOWER_PRIORITY && owner.playing) {
      owner.control(false);
    } else if (!owner.playing && wasPausedByFocus && !owner.preservedOnPause) {
      AppStorage.setOrCreate('qtubePlaybackActive', false);
      BackgroundPlayback.scheduleStopContinuousTask(owner.context, PAUSE_TASK_GRACE_MS);
    }
  };
  private static readonly onAudioSessionStateChanged = (event: audio.AudioSessionStateChangedEvent): void => {
    const owner = BackgroundPlayback.activeOwner;
    const hint = event.stateChangeHint;
    hilog.info(0x0, 'QtubeRelay', 'AudioSession state hint=%{public}d ownerPlaying=%{public}d',
      hint, owner?.playing ? 1 : 0);
    if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_STOP ||
      hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_TIME_OUT_STOP) {
      BackgroundPlayback.audioSessionActive = false;
      if (owner) {
        owner.pausedByFocus = false;
        if (owner.playing) {
          owner.control(false);
        } else if (!owner.preservedOnPause) {
          AppStorage.setOrCreate('qtubePlaybackActive', false);
          BackgroundPlayback.scheduleStopContinuousTask(owner.context, PAUSE_TASK_GRACE_MS);
        }
      }
      return;
    }
    if (!owner) {
      return;
    }
    if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE) {
      if (owner.playing) {
        owner.pausedByFocus = true;
        owner.applyingFocusPause = true;
        try {
          owner.control(false);
        } finally {
          owner.applyingFocusPause = false;
        }
      }
    } else if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_RESUME) {
      if (owner.pausedByFocus && !owner.playing) {
        owner.pausedByFocus = false;
        owner.control(true);
      }
    }
  };

  private playing: boolean = false;
  private preservedOnPause: boolean = false;
  private closed: boolean = false;
  private pausedByFocus: boolean = false;
  private applyingFocusPause: boolean = false;
  private title: string = '';
  private artist: string = '';
  private artwork?: image.PixelMap | string;
  private durationMs: number = 0;
  private publishedDurationMs: number = 0;
  private positionMs: number = 0;
  private speed: number = 1;
  private lastTimelineUpdate: number = 0;
  private lastPublishedPlaying?: boolean;
  private lastPublishedStateAt: number = 0;
  private lastPublishedStatePosMs: number = 0;
  private lastPublishedStateSpeed: number = 1;
  private lastPublishedStateDurationMs: number = 0;
  private lastMetadataSignature: string = '';
  private artworkVersion: number = 0;
  private metadataDebounceTimer: number = -1;
  private timelineQueued: boolean = false;
  private metadataQueued: boolean = false;
  private refreshQueued: boolean = false;

  private context: common.UIAbilityContext;
  private assetId: string;
  private control: (playing: boolean) => void;
  private seekTo?: (seconds: number) => void;
  private nextHandler?: () => void;
  private previousHandler?: () => void;

  constructor(context: common.UIAbilityContext, assetId: string, control: (playing: boolean) => void,
    seekTo?: (seconds: number) => void, nextHandler?: () => void, previousHandler?: () => void) {
    this.context = context;
    this.assetId = assetId;
    this.control = control;
    this.seekTo = seekTo;
    this.nextHandler = nextHandler;
    this.previousHandler = previousHandler;
  }

  static isAudioSessionReady(): boolean {
    return BackgroundPlayback.audioSessionActive;
  }

  static isActuallyPlaying(): boolean {
    return BackgroundPlayback.activeOwner?.playing === true;
  }

  static isFocusHeld(): boolean {
    return BackgroundPlayback.activeOwner?.pausedByFocus === true;
  }

  static isHandoffPreserved(): boolean {
    return BackgroundPlayback.activeOwner?.preservedOnPause === true;
  }

  static releaseArtworkDeferred(artwork?: image.PixelMap | string): void {
    if (!artwork || typeof artwork === 'string') {
      return;
    }
    BackgroundPlayback.enqueue(async () => {
      try {
        await artwork.release();
      } catch (_) {}
    });
  }

  static shutdown(context: common.UIAbilityContext): void {
    BackgroundPlayback.cancelPendingTeardown();
    BackgroundPlayback.activeOwner = undefined;
    AppStorage.setOrCreate('qtubePlaybackActive', false);
    const id = BackgroundPlayback.activeTaskId;
    BackgroundPlayback.activeTaskId = undefined;
    if (id !== undefined) {
      try {
        const stop = id >= 0 ?
          backgroundTaskManager.stopBackgroundRunning(context, id) :
          backgroundTaskManager.stopBackgroundRunning(context);
        stop.catch(() => {});
      } catch (_) {}
    }
    BackgroundPlayback.enqueue(async () => {
      await BackgroundPlayback.deactivateAudioSessionNow(true);
      const session = BackgroundPlayback.sharedSession;
      BackgroundPlayback.sharedSession = undefined;
      BackgroundPlayback.sharedSessionActive = false;
      if (session) {
        await session.deactivate().catch(() => {});
        await session.destroy().catch(() => {});
        if (AppStorage.get<avSession.AVSession>(AVSESSION_PIN_KEY) === session) {
          AppStorage.delete(AVSESSION_PIN_KEY);
        }
      }
    });
  }

  static ensureContinuousTaskOnBackground(context: common.UIAbilityContext): void {
    if (!BackgroundPlayback.isActuallyPlaying() && !BackgroundPlayback.isFocusHeld() &&
      !BackgroundPlayback.isHandoffPreserved()) {
      BackgroundPlayback.stopContinuousTaskIfIdle(context);
      return;
    }
    if (BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isHandoffPreserved()) {
      clearTimeout(BackgroundPlayback.stopTaskTimer);
      BackgroundPlayback.stopTaskTimer = -1;
    }
    if (BackgroundPlayback.activeTaskId !== undefined) {
      return;
    }
    BackgroundPlayback.startContinuousTask(context).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Background safety-net task failed code=%{public}d', error.code);
    });
  }

  static stopContinuousTaskIfIdle(context: common.UIAbilityContext): void {
    // Keep the 120s focus-hold timer alive during transient phone-call interruptions so HINT_RESUME works,
    // and preserve the continuous task across short video-switch/seek handoffs.
    if (BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isFocusHeld() ||
      BackgroundPlayback.isHandoffPreserved()) {
      return;
    }
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = -1;
    const id = BackgroundPlayback.activeTaskId;
    if (id === undefined) {
      return;
    }
    BackgroundPlayback.activeTaskId = undefined;
    try {
      const stop = id >= 0 ?
        backgroundTaskManager.stopBackgroundRunning(context, id) :
        backgroundTaskManager.stopBackgroundRunning(context);
      stop.catch(() => {});
    } catch (_) {
      // Ignore if the system already cleared the continuous task.
    }
  }

  private static cancelPendingTeardown(): void {
    clearTimeout(BackgroundPlayback.teardownSessionTimer);
    BackgroundPlayback.teardownSessionTimer = -1;
    clearTimeout(BackgroundPlayback.deactivateAudioTimer);
    BackgroundPlayback.deactivateAudioTimer = -1;
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = -1;
    clearTimeout(BackgroundPlayback.handoffExpiryTimer);
    BackgroundPlayback.handoffExpiryTimer = -1;
  }

  private static armHandoffExpiry(owner: BackgroundPlayback, context: common.UIAbilityContext): void {
    clearTimeout(BackgroundPlayback.handoffExpiryTimer);
    BackgroundPlayback.handoffExpiryTimer = setTimeout(() => {
      BackgroundPlayback.handoffExpiryTimer = -1;
      if (BackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus) {
        return;
      }
      owner.preservedOnPause = false;
      AppStorage.setOrCreate('qtubePlaybackActive', false);
      BackgroundPlayback.scheduleDeactivateAudioSession(owner, PAUSE_AUDIO_SESSION_GRACE_MS);
      BackgroundPlayback.scheduleStopContinuousTask(context, PAUSE_TASK_GRACE_MS);
    }, HANDOFF_PRESERVE_MAX_MS);
  }

  private static enqueue(task: () => Promise<void>): Promise<void> {
    BackgroundPlayback.sessionQueue = BackgroundPlayback.sessionQueue
      .then(task)
      .catch((error: BusinessError) => {
        hilog.warn(0x0, 'QtubeRelay', 'Background session operation failed %{public}s', String(error.code ?? error));
      });
    return BackgroundPlayback.sessionQueue;
  }

  private static async buildLaunchAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    return wantAgent.getWantAgent({
      wants: [{ bundleName: context.applicationInfo.name, abilityName: 'EntryAbility' }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
  }

  private static async startContinuousTask(context: common.UIAbilityContext,
    existingAgent?: WantAgent): Promise<void> {
    if (BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isHandoffPreserved()) {
      clearTimeout(BackgroundPlayback.stopTaskTimer);
      BackgroundPlayback.stopTaskTimer = -1;
    }
    if (BackgroundPlayback.activeTaskId !== undefined) {
      return;
    }
    if (BackgroundPlayback.startingTask) {
      await BackgroundPlayback.startingTask;
      return;
    }
    const startOp = (async (): Promise<void> => {
      const agent = existingAgent ?? await BackgroundPlayback.buildLaunchAgent(context);
      try {
        const task = await backgroundTaskManager.startBackgroundRunning(context, ['audioPlayback'], agent);
        const taskId = typeof task.continuousTaskId === 'number' && task.continuousTaskId >= 0 ?
          task.continuousTaskId : -1;
        const stillNeeded = BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isFocusHeld() ||
          BackgroundPlayback.isHandoffPreserved();
        if (!stillNeeded) {
          const stop = taskId >= 0 ?
            backgroundTaskManager.stopBackgroundRunning(context, taskId) :
            backgroundTaskManager.stopBackgroundRunning(context);
          stop.catch(() => {});
          return;
        }
        BackgroundPlayback.activeTaskId = taskId;
        hilog.info(0x0, 'QtubeRelay', 'Background audio task registered id=%{public}d', taskId);
      } catch (error) {
        const err = error as BusinessError;
        if (err.code === 9800005) {
          // 9800005 can indicate a continuous task of the same type is already active on this UIAbility.
          if (BackgroundPlayback.activeTaskId === undefined) {
            BackgroundPlayback.activeTaskId = -1;
          }
          hilog.info(0x0, 'QtubeRelay', 'Background audio task already active');
          return;
        }
        throw new Error(String(err.code ?? error));
      }
    })();
    BackgroundPlayback.startingTask = startOp;
    try {
      await startOp;
    } finally {
      if (BackgroundPlayback.startingTask === startOp) {
        BackgroundPlayback.startingTask = undefined;
      }
    }
  }

  private static scheduleStopContinuousTask(context: common.UIAbilityContext, delayMs: number,
    focusHoldOwner?: BackgroundPlayback): void {
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = setTimeout(() => {
      BackgroundPlayback.stopTaskTimer = -1;
      if (BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isHandoffPreserved()) {
        return;
      }
      if (focusHoldOwner && BackgroundPlayback.activeOwner === focusHoldOwner && focusHoldOwner.pausedByFocus) {
        focusHoldOwner.pausedByFocus = false;
        AppStorage.setOrCreate('qtubePlaybackActive', false);
        BackgroundPlayback.enqueue(async () => {
          if (BackgroundPlayback.activeOwner === focusHoldOwner && !focusHoldOwner.playing &&
            !focusHoldOwner.pausedByFocus && !focusHoldOwner.preservedOnPause) {
            await BackgroundPlayback.deactivateAudioSessionNow(false);
          }
        });
      }
      if (BackgroundPlayback.isFocusHeld()) {
        return;
      }
      const id = BackgroundPlayback.activeTaskId;
      if (id === undefined) {
        return;
      }
      BackgroundPlayback.activeTaskId = undefined;
      const stop = id >= 0 ?
        backgroundTaskManager.stopBackgroundRunning(context, id) :
        backgroundTaskManager.stopBackgroundRunning(context);
      stop.catch(() => {});
    }, delayMs);
  }

  private static async ensureAudioSessionActive(): Promise<void> {
    try {
      const manager = BackgroundPlayback.audioSessionManager ?? audio.getAudioManager().getSessionManager();
      BackgroundPlayback.audioSessionManager = manager;
      let alreadyActive = BackgroundPlayback.audioSessionActive;
      try {
        alreadyActive = manager.isAudioSessionActivated();
        BackgroundPlayback.audioSessionActive = alreadyActive;
      } catch (_) {}
      if (!BackgroundPlayback.audioListenersRegistered) {
        manager.on('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
        manager.on('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
        BackgroundPlayback.audioListenersRegistered = true;
      }
      if (alreadyActive) {
        return;
      }
      try {
        manager.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA);
      } catch (_) {
        // Scene hint is optional and must not abort session activation.
      }
      const strategy: audio.AudioSessionStrategy = {
        concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT
      };
      await manager.activateAudioSession(strategy);
      BackgroundPlayback.audioSessionActive = true;
      hilog.info(0x0, 'QtubeRelay', 'AudioSession activated');
    } catch (error) {
      hilog.warn(0x0, 'QtubeRelay', 'AudioSession activation failed: %{public}s', String(error));
    }
  }

  private static async deactivateAudioSessionNow(releaseListeners: boolean): Promise<void> {
    const manager = BackgroundPlayback.audioSessionManager;
    if (!manager) {
      return;
    }
    if (releaseListeners && BackgroundPlayback.audioListenersRegistered) {
      try {
        manager.off('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
        manager.off('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
      } catch (_) {}
      BackgroundPlayback.audioListenersRegistered = false;
    }
    if (BackgroundPlayback.audioSessionActive) {
      BackgroundPlayback.audioSessionActive = false;
      try {
        await manager.deactivateAudioSession();
        hilog.info(0x0, 'QtubeRelay', 'AudioSession deactivated cleanly');
      } catch (_) {}
    }
  }

  private static scheduleDeactivateAudioSession(owner: BackgroundPlayback, delayMs: number): void {
    clearTimeout(BackgroundPlayback.deactivateAudioTimer);
    BackgroundPlayback.deactivateAudioTimer = setTimeout(() => {
      BackgroundPlayback.deactivateAudioTimer = -1;
      if (BackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus || owner.preservedOnPause) {
        return;
      }
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus || owner.preservedOnPause) {
          return;
        }
        await BackgroundPlayback.deactivateAudioSessionNow(false);
      });
    }, delayMs);
  }

  private static scheduleSessionTeardown(delayMs: number): void {
    clearTimeout(BackgroundPlayback.teardownSessionTimer);
    BackgroundPlayback.teardownSessionTimer = setTimeout(() => {
      BackgroundPlayback.teardownSessionTimer = -1;
      if (BackgroundPlayback.activeOwner !== undefined) {
        return;
      }
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner !== undefined) {
          return;
        }
        await BackgroundPlayback.deactivateAudioSessionNow(true);
        const session = BackgroundPlayback.sharedSession;
        BackgroundPlayback.sharedSession = undefined;
        BackgroundPlayback.sharedSessionActive = false;
        if (!session) {
          return;
        }
        try {
          await session.setAVPlaybackState({
            state: avSession.PlaybackState.PLAYBACK_STATE_STOP
          });
        } catch (_) {}
        await session.deactivate().catch(() => {});
        await session.destroy().catch(() => {});
        if (AppStorage.get<avSession.AVSession>(AVSESSION_PIN_KEY) === session) {
          AppStorage.delete(AVSESSION_PIN_KEY);
        }
      });
    }, delayMs);
  }

  /**
   * Called when a new WatchPage becomes active. If another video was just playing or
   * closing, seamlessly inherit the active AudioSession/AVSession/background task
   * instead of tearing down and recreating audio focus between videos.
   */
  claimHandoff(): void {
    if (this.closed) {
      return;
    }
    const previousPlaying = BackgroundPlayback.activeOwner?.playing === true;
    const hadRecentSession = previousPlaying ||
      BackgroundPlayback.audioSessionActive ||
      BackgroundPlayback.activeTaskId !== undefined ||
      BackgroundPlayback.deactivateAudioTimer !== -1 ||
      BackgroundPlayback.stopTaskTimer !== -1 ||
      (BackgroundPlayback.sharedSession !== undefined && BackgroundPlayback.teardownSessionTimer !== -1);
    BackgroundPlayback.cancelPendingTeardown();
    BackgroundPlayback.activeOwner = this;
    if (hadRecentSession) {
      this.preservedOnPause = true;
      BackgroundPlayback.armHandoffExpiry(this, this.context);
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner === this && !this.closed && (this.playing || this.preservedOnPause)) {
          await BackgroundPlayback.ensureAudioSessionActive();
        }
      });
    }
  }

  /**
   * Ensures audio focus / AudioSession is active before starting a new native audio renderer.
   */
  prepareAudioFocus(): Promise<void> {
    if (this.closed) {
      return BackgroundPlayback.sessionQueue;
    }
    BackgroundPlayback.cancelPendingTeardown();
    BackgroundPlayback.activeOwner = this;
    return BackgroundPlayback.enqueue(async () => {
      if (BackgroundPlayback.activeOwner === this && !this.closed) {
        await BackgroundPlayback.ensureAudioSessionActive();
      }
    });
  }

  pauseForFocus(): Promise<void> {
    this.pausedByFocus = true;
    this.applyingFocusPause = true;
    try {
      return this.update(false, this.title, false);
    } finally {
      this.applyingFocusPause = false;
    }
  }

  private queueMetadataPublish(): void {
    if (!BackgroundPlayback.sharedSession || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    // Coalesce bursty startup metadata updates (setAsset + title/artist + duration + artwork)
    // into a single setAVMetadata IPC so HarmonyOS avsession_service syncExecutor does not saturate.
    if (this.metadataDebounceTimer !== -1) {
      clearTimeout(this.metadataDebounceTimer);
    }
    this.metadataDebounceTimer = setTimeout(() => {
      this.metadataDebounceTimer = -1;
      if (!BackgroundPlayback.sharedSession || BackgroundPlayback.activeOwner !== this || this.closed || this.metadataQueued) {
        return;
      }
      this.metadataQueued = true;
      BackgroundPlayback.enqueue(async () => {
        this.metadataQueued = false;
        if (BackgroundPlayback.activeOwner === this && !this.closed) {
          await this.publishMetadata();
        }
      });
    }, 80);
  }

  setAsset(assetId: string, title: string): void {
    this.assetId = assetId;
    this.title = title;
    this.artist = '';
    this.artwork = undefined;
    this.artworkVersion++;
    this.lastMetadataSignature = '';
    this.lastPublishedPlaying = undefined;
    this.durationMs = 0;
    this.publishedDurationMs = 0;
    this.positionMs = 0;
    this.speed = 1;
    if (BackgroundPlayback.sharedSession && BackgroundPlayback.activeOwner === this) {
      this.queueMetadataPublish();
    }
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    if (this.title === title && this.artist === artist && this.artwork === artwork) {
      return;
    }
    if (this.artwork !== artwork) {
      this.artwork = artwork;
      this.artworkVersion++;
    }
    this.title = title;
    this.artist = artist;
    this.queueMetadataPublish();
  }

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1, isLive: boolean = false): void {
    if (!Number.isFinite(seconds) || seconds < 0) {
      return;
    }
    const durationMs = isLive ? 0 : (Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) : this.durationMs);
    const normalizedSpeed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    const durationChanged = durationMs !== this.durationMs;
    const changed = durationChanged || normalizedSpeed !== this.speed;
    const positionMs = Math.round(seconds * 1000);
    const jump = Math.abs(positionMs - this.positionMs) >= 2000;
    if (durationChanged) {
      const prevPublished = this.publishedDurationMs;
      this.durationMs = durationMs;
      // Avoid flooding setAVMetadata on incremental growing durations (e.g., live DVR edges).
      if (prevPublished === 0 || durationMs === 0 || Math.abs(durationMs - prevPublished) >= LIVE_DURATION_METADATA_STEP_MS) {
        this.queueMetadataPublish();
      }
    }
    this.positionMs = durationMs > 0 ? Math.min(positionMs, durationMs) : positionMs;
    this.speed = normalizedSpeed;
    if (!BackgroundPlayback.sharedSession || !BackgroundPlayback.sharedSessionActive ||
      BackgroundPlayback.activeOwner !== this || this.timelineQueued) {
      return;
    }
    const now = Date.now();
    const elapsedSinceLast = now - this.lastTimelineUpdate;
    if (!this.playing) {
      // While paused, only push explicit seek jumps (throttled) and never flood state updates before startup.
      if (!jump || elapsedSinceLast < 1000) {
        return;
      }
    } else {
      // HarmonyOS AVSession interpolates elapsedTime automatically using speed + updateTime;
      // only send IPC on duration/speed changes or explicit seek jumps to avoid syncExecutor timeouts.
      if (!changed && (!jump || elapsedSinceLast < 1000)) {
        return;
      }
    }
    this.timelineQueued = true;
    BackgroundPlayback.enqueue(async () => {
      this.timelineQueued = false;
      if (BackgroundPlayback.activeOwner === this && !this.closed) {
        await this.publishPlaybackState(this.playing);
      }
    });
  }

  reportEnd(): void {
    if (this.durationMs) {
      this.reportTimeline(this.durationMs / 1000, 0, this.speed);
    }
  }

  update(playing: boolean, title: string, preserveAudioSession: boolean = false): Promise<void> {
    if (this.closed && playing) {
      return BackgroundPlayback.sessionQueue;
    }
    if (title && this.title !== title) {
      this.setPresentation(title, this.artist, this.artwork);
    }
    let wasPreserved = false;
    let wasPausedByFocus = false;
    if (playing) {
      this.pausedByFocus = false;
      this.preservedOnPause = false;
      BackgroundPlayback.cancelPendingTeardown();
      BackgroundPlayback.activeOwner = this;
      AppStorage.setOrCreate('qtubePlaybackActive', true);
    } else if (BackgroundPlayback.activeOwner === this) {
      if (preserveAudioSession) {
        this.pausedByFocus = false;
        clearTimeout(BackgroundPlayback.deactivateAudioTimer);
        BackgroundPlayback.deactivateAudioTimer = -1;
        clearTimeout(BackgroundPlayback.stopTaskTimer);
        BackgroundPlayback.stopTaskTimer = -1;
        clearTimeout(BackgroundPlayback.teardownSessionTimer);
        BackgroundPlayback.teardownSessionTimer = -1;
        this.preservedOnPause = true;
        BackgroundPlayback.armHandoffExpiry(this, this.context);
      } else {
        wasPreserved = this.preservedOnPause;
        this.preservedOnPause = false;
        if (!this.applyingFocusPause && this.pausedByFocus) {
          wasPausedByFocus = true;
          this.pausedByFocus = false;
        }
        clearTimeout(BackgroundPlayback.handoffExpiryTimer);
        BackgroundPlayback.handoffExpiryTimer = -1;
        if (!this.pausedByFocus) {
          AppStorage.setOrCreate('qtubePlaybackActive', false);
        }
      }
    }
    if (this.playing === playing) {
      if (playing && BackgroundPlayback.activeOwner === this &&
        (!BackgroundPlayback.audioSessionActive || !BackgroundPlayback.sharedSessionActive ||
          BackgroundPlayback.activeTaskId === undefined)) {
        return BackgroundPlayback.enqueue(() => this.apply(true, false));
      }
      if (!playing && !preserveAudioSession && BackgroundPlayback.activeOwner === this &&
        ((!this.pausedByFocus && (wasPreserved || wasPausedByFocus || BackgroundPlayback.audioSessionActive ||
          BackgroundPlayback.activeTaskId !== undefined)) || (wasPreserved && this.pausedByFocus))) {
        return BackgroundPlayback.enqueue(() => this.apply(false, false));
      }
      return BackgroundPlayback.sessionQueue;
    }
    this.playing = playing;
    this.preservedOnPause = !playing && preserveAudioSession;
    return BackgroundPlayback.enqueue(() => this.apply(playing, preserveAudioSession));
  }

  confirmPlayback(): void {
    if (this.closed || !this.playing ||
      (BackgroundPlayback.sharedSession && BackgroundPlayback.sharedSessionActive &&
        BackgroundPlayback.audioSessionActive && BackgroundPlayback.activeTaskId !== undefined) ||
      this.refreshQueued) {
      return;
    }
    this.refreshQueued = true;
    BackgroundPlayback.enqueue(async () => {
      try {
        if (!this.closed && this.playing && BackgroundPlayback.activeOwner === this &&
          (!BackgroundPlayback.sharedSession || !BackgroundPlayback.sharedSessionActive ||
            !BackgroundPlayback.audioSessionActive || BackgroundPlayback.activeTaskId === undefined)) {
          await this.apply(true, false);
        }
      } finally {
        this.refreshQueued = false;
      }
    });
  }

  close(): void {
    this.closed = true;
    this.playing = false;
    this.pausedByFocus = false;
    this.preservedOnPause = false;
    this.artwork = undefined;
    if (this.metadataDebounceTimer !== -1) {
      clearTimeout(this.metadataDebounceTimer);
      this.metadataDebounceTimer = -1;
    }
    if (BackgroundPlayback.activeOwner === this) {
      BackgroundPlayback.activeOwner = undefined;
      clearTimeout(BackgroundPlayback.handoffExpiryTimer);
      BackgroundPlayback.handoffExpiryTimer = -1;
      AppStorage.setOrCreate('qtubePlaybackActive', false);
      // Defer AudioSession / AVSession / continuous-task teardown briefly so switching videos
      // hands off audio focus seamlessly without racing deactivateAudioSession against the new video.
      BackgroundPlayback.scheduleSessionTeardown(CLOSE_SESSION_GRACE_MS);
      BackgroundPlayback.scheduleStopContinuousTask(this.context, CLOSE_TASK_GRACE_MS);
    }
  }

  private async publishMetadata(): Promise<void> {
    const session = BackgroundPlayback.sharedSession;
    if (!session || !BackgroundPlayback.sharedSessionActive || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    const title = this.title || 'Qtube';
    const hasPixelMapArtwork = Boolean(this.artwork && typeof this.artwork !== 'string');
    const sig = `${this.assetId}|${title}|${this.artist}|${this.durationMs}|${hasPixelMapArtwork ? this.artworkVersion : 'none'}`;
    if (sig === this.lastMetadataSignature) {
      return;
    }
    const metadata: avSession.AVMetadata = { assetId: this.assetId, title };
    if (this.artist) {
      metadata.artist = this.artist;
    }
    if (this.durationMs > 0) {
      metadata.duration = this.durationMs;
    }
    if (hasPixelMapArtwork && this.artwork && typeof this.artwork !== 'string') {
      metadata.mediaImage = this.artwork;
    }
    this.publishedDurationMs = this.durationMs;
    this.lastMetadataSignature = sig;
    await session.setAVMetadata(metadata);
    if (metadata.mediaImage) {
      hilog.info(0x0, 'QtubeRelay', 'AVSession creator artwork published pixelMap=1');
    }
  }

  private async publishPlaybackState(playing: boolean): Promise<void> {
    const session = BackgroundPlayback.sharedSession;
    if (!session || !BackgroundPlayback.sharedSessionActive || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    const now = Date.now();
    const speed = Number.isFinite(this.speed) && this.speed > 0 ? this.speed : 1;
    const posMs = Math.max(0, this.positionMs);
    if (this.lastPublishedPlaying === playing &&
      this.lastPublishedStateDurationMs === this.durationMs &&
      this.lastPublishedStateSpeed === speed &&
      (now - this.lastPublishedStateAt) < 1000) {
      const expectedPos = playing ?
        this.lastPublishedStatePosMs + Math.round((now - this.lastPublishedStateAt) * speed) :
        this.lastPublishedStatePosMs;
      if (Math.abs(posMs - expectedPos) < 1500) {
        return;
      }
    }
    this.lastTimelineUpdate = now;
    this.lastPublishedPlaying = playing;
    this.lastPublishedStateAt = now;
    this.lastPublishedStatePosMs = posMs;
    this.lastPublishedStateSpeed = speed;
    this.lastPublishedStateDurationMs = this.durationMs;
    const state: avSession.AVPlaybackState = {
      state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      position: { elapsedTime: posMs, updateTime: now },
      // HarmonyOS AVPlaybackState::IsValid requires speed > 0 even in PLAYBACK_STATE_PAUSE.
      speed
    };
    if (this.durationMs > 0) {
      state.duration = this.durationMs;
    }
    await session.setAVPlaybackState(state);
  }

  private async apply(playing: boolean, preserveAudioSession: boolean): Promise<void> {
    if (!playing) {
      if (BackgroundPlayback.activeOwner === this) {
        await this.publishPlaybackState(false).catch(() => {});
        if (!preserveAudioSession && !this.pausedByFocus) {
          BackgroundPlayback.scheduleDeactivateAudioSession(this, PAUSE_AUDIO_SESSION_GRACE_MS);
        }
        if (!preserveAudioSession) {
          // Keep the continuous task alive longer during transient focus interruptions (e.g. phone call)
          // so HINT_RESUME can restore background audio cleanly without the process getting suspended.
          BackgroundPlayback.scheduleStopContinuousTask(this.context, this.pausedByFocus ? 120000 : PAUSE_TASK_GRACE_MS,
            this.pausedByFocus ? this : undefined);
        }
      }
      return;
    }
    if (!this.playing || this.closed || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    await BackgroundPlayback.ensureAudioSessionActive();
    if (!this.playing || this.closed || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    const agent = await BackgroundPlayback.buildLaunchAgent(this.context);
    // Start continuous background task in parallel with AVSession activation so rapid
    // foreground-to-background transitions never get suspended waiting for AVSession IPCs.
    const continuousTaskPromise = BackgroundPlayback.startContinuousTask(this.context, agent)
      .catch((error: BusinessError) => {
        hilog.warn(0x0, 'QtubeRelay', 'Parallel background audio task failed code=%{public}s', String(error.code ?? error));
      });
    const sessionReadyPromise = (async (): Promise<void> => {
      if (!BackgroundPlayback.sharedSession) {
        const session = await avSession.createAVSession(this.context, 'Qtube', 'video');
        try {
          session.on('play', () => BackgroundPlayback.activeOwner?.control(true));
          session.on('pause', () => BackgroundPlayback.activeOwner?.control(false));
          session.on('stop', () => BackgroundPlayback.activeOwner?.control(false));
          session.on('seek', (milliseconds: number) => BackgroundPlayback.activeOwner?.seekTo?.(milliseconds / 1000));
          session.on('playNext', () => BackgroundPlayback.activeOwner?.nextHandler?.());
          session.on('playPrevious', () => BackgroundPlayback.activeOwner?.previousHandler?.());
          await session.setLaunchAbility(agent).catch(() => {});
          await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY).catch((error: BusinessError) => {
            hilog.warn(0x0, 'QtubeRelay', 'setBackgroundPlayMode skipped code=%{public}d', error.code);
          });
          await session.activate();
          BackgroundPlayback.sharedSession = session;
          BackgroundPlayback.sharedSessionActive = true;
          AppStorage.setOrCreate(AVSESSION_PIN_KEY, session);
        } catch (error) {
          await session.destroy().catch(() => {});
          throw new Error(String(error));
        }
      } else if (!BackgroundPlayback.sharedSessionActive) {
        try {
          await BackgroundPlayback.sharedSession.activate();
          BackgroundPlayback.sharedSessionActive = true;
        } catch (error) {
          hilog.warn(0x0, 'QtubeRelay', 'AVSession reactivate failed code=%{public}s', String((error as BusinessError).code ?? error));
        }
      }
      // Cancel any pending debounced metadata publish since we are publishing now,
      // and stamp lastTimelineUpdate before awaiting so concurrent reportTimeline() calls
      // do not queue a back-to-back SetAVPlaybackState IPC right behind this one.
      if (this.metadataDebounceTimer !== -1) {
        clearTimeout(this.metadataDebounceTimer);
        this.metadataDebounceTimer = -1;
      }
      this.lastTimelineUpdate = Date.now();
      await this.publishMetadata().catch((error: BusinessError) => {
        hilog.warn(0x0, 'QtubeRelay', 'Media metadata update failed code=%{public}s', String(error.code ?? error));
      });
      await this.publishPlaybackState(true).catch((error: BusinessError) => {
        hilog.warn(0x0, 'QtubeRelay', 'Media playback state update failed code=%{public}s', String(error.code ?? error));
      });
    })();
    await Promise.all([continuousTaskPromise, sessionReadyPromise]);
    if (!this.playing || this.closed || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    if (BackgroundPlayback.activeTaskId === undefined) {
      await BackgroundPlayback.startContinuousTask(this.context, agent);
    }
  }
}
