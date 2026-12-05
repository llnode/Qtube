import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';

const PAUSE_TASK_GRACE_MS = 5000;
const PAUSE_AUDIO_SESSION_GRACE_MS = 1200;
const CLOSE_SESSION_GRACE_MS = 1800;
const CLOSE_TASK_GRACE_MS = 5000;
const AVSESSION_PIN_KEY = '__qtube_avsession_pin';

export class BackgroundPlayback {
  private static activeTaskId?: number;
  private static activeOwner?: BackgroundPlayback;
  private static stopTaskTimer: number = -1;
  private static teardownSessionTimer: number = -1;
  private static deactivateAudioTimer: number = -1;
  private static audioSessionManager?: audio.AudioSessionManager;
  private static audioSessionActive: boolean = false;
  private static audioListenersRegistered: boolean = false;
  private static sharedSession?: avSession.AVSession;
  private static sharedSessionActive: boolean = false;
  private static sessionQueue: Promise<void> = Promise.resolve();
  private static readonly onAudioSessionDeactivated = (event?: audio.AudioSessionDeactivatedEvent): void => {
    BackgroundPlayback.audioSessionActive = false;
    hilog.info(0x0, 'QtubeRelay', 'AudioSession deactivated reason=%{public}d', event?.reason ?? -1);
  };
  private static readonly onAudioSessionStateChanged = (event: audio.AudioSessionStateChangedEvent): void => {
    const owner = BackgroundPlayback.activeOwner;
    const hint = event.stateChangeHint;
    hilog.info(0x0, 'QtubeRelay', 'AudioSession state hint=%{public}d ownerPlaying=%{public}d',
      hint, owner?.playing ? 1 : 0);
    if (!owner) {
      return;
    }
    if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE ||
      hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_STOP) {
      if (owner.playing) {
        owner.pausedByFocus = hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE;
        owner.control(false);
      }
    } else if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_RESUME) {
      if (owner.pausedByFocus && !owner.playing) {
        owner.pausedByFocus = false;
        owner.control(true);
      }
    }
  };

  private playing: boolean = false;
  private closed: boolean = false;
  private pausedByFocus: boolean = false;
  private title: string = '';
  private artist: string = '';
  private artwork?: image.PixelMap | string;
  private durationMs: number = 0;
  private positionMs: number = 0;
  private speed: number = 1;
  private lastTimelineUpdate: number = 0;
  private timelineQueued: boolean = false;
  private refreshQueued: boolean = false;

  private context: common.UIAbilityContext;
  private assetId: string;
  private control: (playing: boolean) => void;
  private seekTo?: (seconds: number) => void;

  constructor(context: common.UIAbilityContext, assetId: string, control: (playing: boolean) => void,
    seekTo?: (seconds: number) => void) {
    this.context = context;
    this.assetId = assetId;
    this.control = control;
    this.seekTo = seekTo;
  }

  static ensureContinuousTaskOnBackground(context: common.UIAbilityContext): void {
    if (AppStorage.get<boolean>('qtubePlaybackActive') !== true) {
      return;
    }
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = -1;
    if (BackgroundPlayback.activeTaskId !== undefined) {
      return;
    }
    BackgroundPlayback.startContinuousTask(context).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Background safety-net task failed code=%{public}d', error.code);
    });
  }

  static stopContinuousTaskIfIdle(context: common.UIAbilityContext): void {
    if (BackgroundPlayback.activeOwner?.playing || AppStorage.get<boolean>('qtubePlaybackActive') === true) {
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
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = -1;
    if (BackgroundPlayback.activeTaskId !== undefined) {
      return;
    }
    const agent = existingAgent ?? await BackgroundPlayback.buildLaunchAgent(context);
    try {
      const task = await backgroundTaskManager.startBackgroundRunning(context, ['audioPlayback'], agent);
      BackgroundPlayback.activeTaskId = task.continuousTaskId;
      hilog.info(0x0, 'QtubeRelay', 'Background audio task registered id=%{public}d', task.continuousTaskId);
    } catch (error) {
      const err = error as BusinessError;
      if (err.code === 9800005) {
        // 9800005 can indicate a continuous task of the same type is already active on this UIAbility.
        BackgroundPlayback.activeTaskId = -1;
        hilog.info(0x0, 'QtubeRelay', 'Background audio task already active');
        return;
      }
      throw new Error(String(err.code ?? error));
    }
  }

  private static scheduleStopContinuousTask(context: common.UIAbilityContext, delayMs: number): void {
    clearTimeout(BackgroundPlayback.stopTaskTimer);
    BackgroundPlayback.stopTaskTimer = setTimeout(() => {
      BackgroundPlayback.stopTaskTimer = -1;
      if (BackgroundPlayback.activeOwner?.playing || AppStorage.get<boolean>('qtubePlaybackActive') === true) {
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
      manager.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA);
      if (!BackgroundPlayback.audioListenersRegistered) {
        try {
          manager.off('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
          manager.off('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
        } catch (_) {}
        manager.on('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
        manager.on('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
        BackgroundPlayback.audioListenersRegistered = true;
      }
      let alreadyActive = BackgroundPlayback.audioSessionActive;
      try {
        alreadyActive = manager.isAudioSessionActivated();
        BackgroundPlayback.audioSessionActive = alreadyActive;
      } catch (_) {}
      if (alreadyActive) {
        return;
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
      if (BackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus) {
        return;
      }
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus) {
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
            state: avSession.PlaybackState.PLAYBACK_STATE_STOP,
            position: { elapsedTime: 0, updateTime: Date.now() },
            speed: 0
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
    const hadPendingTeardown = BackgroundPlayback.teardownSessionTimer !== -1 ||
      BackgroundPlayback.deactivateAudioTimer !== -1 ||
      BackgroundPlayback.stopTaskTimer !== -1 ||
      BackgroundPlayback.audioSessionActive ||
      BackgroundPlayback.sharedSession !== undefined ||
      BackgroundPlayback.activeOwner !== undefined;
    BackgroundPlayback.cancelPendingTeardown();
    BackgroundPlayback.activeOwner = this;
    if (hadPendingTeardown) {
      AppStorage.setOrCreate('qtubePlaybackActive', true);
    }
    BackgroundPlayback.enqueue(async () => {
      if (BackgroundPlayback.activeOwner === this && !this.closed) {
        await BackgroundPlayback.ensureAudioSessionActive();
      }
    });
  }

  /**
   * Ensures audio focus / AudioSession is active before starting a new native audio renderer.
   */
  prepareAudioFocus(): void {
    if (this.closed) {
      return;
    }
    BackgroundPlayback.cancelPendingTeardown();
    BackgroundPlayback.activeOwner = this;
    BackgroundPlayback.enqueue(async () => {
      if (BackgroundPlayback.activeOwner === this && !this.closed) {
        await BackgroundPlayback.ensureAudioSessionActive();
      }
    });
  }

  setAsset(assetId: string, title: string): void {
    this.assetId = assetId;
    this.title = title;
    this.artist = '';
    this.artwork = undefined;
    this.durationMs = 0;
    this.positionMs = 0;
    this.speed = 1;
    if (BackgroundPlayback.sharedSession && BackgroundPlayback.activeOwner === this) {
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner !== this || this.closed) {
          return;
        }
        await this.publishMetadata();
        await this.publishPlaybackState(this.playing);
      });
    }
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    if (this.title === title && this.artist === artist && this.artwork === artwork) {
      return;
    }
    this.title = title;
    this.artist = artist;
    this.artwork = artwork;
    if (BackgroundPlayback.sharedSession && BackgroundPlayback.activeOwner === this && this.playing) {
      BackgroundPlayback.enqueue(async () => {
        if (BackgroundPlayback.activeOwner === this && !this.closed && this.playing) {
          await this.publishMetadata();
        }
      });
    }
  }

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1): void {
    if (!Number.isFinite(seconds) || seconds < 0) {
      return;
    }
    const durationMs = Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) : this.durationMs;
    const changed = durationMs !== this.durationMs || speed !== this.speed;
    const positionMs = Math.round(seconds * 1000);
    const jump = Math.abs(positionMs - this.positionMs) >= 2000;
    if (durationMs !== this.durationMs) {
      this.durationMs = durationMs;
      if (BackgroundPlayback.sharedSession && BackgroundPlayback.activeOwner === this) {
        BackgroundPlayback.enqueue(async () => {
          if (BackgroundPlayback.activeOwner === this && !this.closed) {
            await this.publishMetadata();
          }
        });
      }
    }
    this.positionMs = durationMs > 0 ? Math.min(positionMs, durationMs) : positionMs;
    this.speed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    if (!BackgroundPlayback.sharedSession || BackgroundPlayback.activeOwner !== this ||
      !this.playing || this.timelineQueued) {
      return;
    }
    const minIntervalMs = AppStorage.get<boolean>('qtubeInBackground') === true ? 5000 : 1000;
    if (!changed && !jump && Date.now() - this.lastTimelineUpdate < minIntervalMs) {
      return;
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
      this.reportTimeline(this.durationMs / 1000);
    }
  }

  update(playing: boolean, title: string, preserveAudioSession: boolean = false): Promise<void> {
    if (this.closed && playing) {
      return BackgroundPlayback.sessionQueue;
    }
    if (title && this.title !== title) {
      this.setPresentation(title, this.artist, this.artwork);
    }
    if (playing) {
      this.pausedByFocus = false;
      BackgroundPlayback.cancelPendingTeardown();
      BackgroundPlayback.activeOwner = this;
      AppStorage.setOrCreate('qtubePlaybackActive', true);
    } else if (BackgroundPlayback.activeOwner === this && !preserveAudioSession) {
      AppStorage.setOrCreate('qtubePlaybackActive', false);
    }
    if (this.playing === playing) {
      if (playing && BackgroundPlayback.activeOwner === this &&
        (!BackgroundPlayback.audioSessionActive || !BackgroundPlayback.sharedSessionActive)) {
        return BackgroundPlayback.enqueue(() => this.apply(true, false));
      }
      return BackgroundPlayback.sessionQueue;
    }
    this.playing = playing;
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
    if (BackgroundPlayback.activeOwner === this) {
      BackgroundPlayback.activeOwner = undefined;
      AppStorage.setOrCreate('qtubePlaybackActive', false);
      // Defer AudioSession / AVSession / continuous-task teardown briefly so switching videos
      // hands off audio focus seamlessly without racing deactivateAudioSession against the new video.
      BackgroundPlayback.scheduleSessionTeardown(CLOSE_SESSION_GRACE_MS);
      BackgroundPlayback.scheduleStopContinuousTask(this.context, CLOSE_TASK_GRACE_MS);
    }
  }

  private async publishMetadata(): Promise<void> {
    const session = BackgroundPlayback.sharedSession;
    if (!session || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    const metadata: avSession.AVMetadata = { assetId: this.assetId, title: this.title || 'Qflick' };
    if (this.artist) {
      metadata.artist = this.artist;
    }
    if (this.durationMs > 0) {
      metadata.duration = this.durationMs;
    }
    if (this.artwork) {
      metadata.mediaImage = this.artwork;
    }
    await session.setAVMetadata(metadata);
    if (this.artwork) {
      hilog.info(0x0, 'QtubeRelay', 'AVSession creator artwork published pixelMap=%{public}d',
        typeof this.artwork === 'string' ? 0 : 1);
    }
  }

  private async publishPlaybackState(playing: boolean): Promise<void> {
    const session = BackgroundPlayback.sharedSession;
    if (!session || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    const now = Date.now();
    this.lastTimelineUpdate = now;
    const state: avSession.AVPlaybackState = {
      state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      position: { elapsedTime: this.positionMs, updateTime: now },
      speed: playing ? this.speed : 0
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
          BackgroundPlayback.scheduleStopContinuousTask(this.context, PAUSE_TASK_GRACE_MS);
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
    if (!BackgroundPlayback.sharedSession) {
      const session = await avSession.createAVSession(this.context, 'Qflick', 'video');
      try {
        session.on('play', () => BackgroundPlayback.activeOwner?.control(true));
        session.on('pause', () => BackgroundPlayback.activeOwner?.control(false));
        session.on('stop', () => BackgroundPlayback.activeOwner?.control(false));
        session.on('seek', (milliseconds: number) => BackgroundPlayback.activeOwner?.seekTo?.(milliseconds / 1000));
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
      await BackgroundPlayback.sharedSession.activate().catch(() => {});
      BackgroundPlayback.sharedSessionActive = true;
    }
    await this.publishMetadata().catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media metadata update failed code=%{public}s', String(error.code ?? error));
    });
    await this.publishPlaybackState(true).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media playback state update failed code=%{public}s', String(error.code ?? error));
    });
    if (!this.playing || this.closed || BackgroundPlayback.activeOwner !== this) {
      return;
    }
    await BackgroundPlayback.startContinuousTask(this.context, agent);
  }
}
