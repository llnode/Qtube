import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';

const PAUSE_TASK_GRACE_MS = 5000;
const CLOSE_TASK_GRACE_MS = 1500;
const AVSESSION_PIN_KEY = '__qtube_avsession_pin';

export class BackgroundPlayback {
  private static activeTaskId?: number;
  private static activeOwner?: BackgroundPlayback;
  private static stopTaskTimer: number = -1;
  private static audioSessionManager?: audio.AudioSessionManager;
  private static audioSessionActive: boolean = false;
  private static audioFocusOwner?: BackgroundPlayback;
  private static readonly onAudioSessionDeactivated = (): void => {
    BackgroundPlayback.audioSessionActive = false;
  };
  private static readonly onAudioSessionStateChanged = (event: audio.AudioSessionStateChangedEvent): void => {
    const owner = BackgroundPlayback.audioFocusOwner;
    if (!owner) {
      return;
    }
    const hint = event.stateChangeHint;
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

  private session?: avSession.AVSession;
  private queue: Promise<void> = Promise.resolve();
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

  private activateAudioSession(): void {
    try {
      const manager = BackgroundPlayback.audioSessionManager ?? audio.getAudioManager().getSessionManager();
      BackgroundPlayback.audioSessionManager = manager;
      BackgroundPlayback.audioFocusOwner = this;
      try {
        manager.off('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
        manager.off('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
      } catch (_) {}
      manager.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA);
      manager.on('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
      manager.on('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
      if (BackgroundPlayback.audioSessionActive) {
        return;
      }
      const strategy: audio.AudioSessionStrategy = {
        concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT
      };
      manager.activateAudioSession(strategy).then(() => {
        BackgroundPlayback.audioSessionActive = true;
      }).catch((error: BusinessError) => {
        hilog.warn(0x0, 'QtubeRelay', 'AudioSession activation failed code=%{public}d', error.code);
      });
    } catch (error) {
      hilog.warn(0x0, 'QtubeRelay', 'AudioSession setup unavailable: %{public}s', String(error));
    }
  }

  private deactivateAudioSession(releaseListeners: boolean): void {
    const manager = BackgroundPlayback.audioSessionManager;
    if (!manager || BackgroundPlayback.audioFocusOwner !== this) {
      return;
    }
    if (releaseListeners) {
      try {
        manager.off('audioSessionDeactivated', BackgroundPlayback.onAudioSessionDeactivated);
        manager.off('audioSessionStateChanged', BackgroundPlayback.onAudioSessionStateChanged);
      } catch (_) {}
      BackgroundPlayback.audioFocusOwner = undefined;
    }
    if (BackgroundPlayback.audioSessionActive) {
      BackgroundPlayback.audioSessionActive = false;
      manager.deactivateAudioSession().catch(() => {});
    }
  }

  setAsset(assetId: string, title: string): void {
    this.assetId = assetId;
    this.title = title;
    this.artist = '';
    this.artwork = undefined;
    this.durationMs = 0;
    this.positionMs = 0;
    this.speed = 1;
    if (this.session) {
      this.queue = this.queue.then(async () => {
        await this.publishMetadata();
        await this.publishPlaybackState(this.playing);
      }).catch(() => {});
    }
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    if (this.title === title && this.artist === artist && this.artwork === artwork) {
      return;
    }
    this.title = title;
    this.artist = artist;
    this.artwork = artwork;
    if (this.session && this.playing) {
      this.queue = this.queue.then(() => this.publishMetadata()).catch(() => {});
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
      if (this.session) {
        this.queue = this.queue.then(() => this.publishMetadata()).catch(() => {});
      }
    }
    this.positionMs = durationMs > 0 ? Math.min(positionMs, durationMs) : positionMs;
    this.speed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    if (!this.session || !this.playing || this.timelineQueued) {
      return;
    }
    const minIntervalMs = AppStorage.get<boolean>('qtubeInBackground') === true ? 5000 : 1000;
    if (!changed && !jump && Date.now() - this.lastTimelineUpdate < minIntervalMs) {
      return;
    }
    this.timelineQueued = true;
    this.queue = this.queue.then(async () => {
      this.timelineQueued = false;
      await this.publishPlaybackState(this.playing);
    }).catch(() => { this.timelineQueued = false; });
  }

  reportEnd(): void {
    if (this.durationMs) {
      this.reportTimeline(this.durationMs / 1000);
    }
  }

  update(playing: boolean, title: string): Promise<void> {
    if (this.closed && playing) {
      return this.queue;
    }
    if (title && this.title !== title) {
      this.setPresentation(title, this.artist, this.artwork);
    }
    if (playing) {
      this.pausedByFocus = false;
      BackgroundPlayback.activeOwner = this;
      AppStorage.setOrCreate('qtubePlaybackActive', true);
      clearTimeout(BackgroundPlayback.stopTaskTimer);
      BackgroundPlayback.stopTaskTimer = -1;
    } else if (BackgroundPlayback.activeOwner === this) {
      AppStorage.setOrCreate('qtubePlaybackActive', false);
    }
    if (this.playing === playing) {
      return this.queue;
    }
    this.playing = playing;
    this.queue = this.queue.then(() => this.apply(playing)).catch((error: BusinessError) => {
      hilog.warn(0x0, 'VideoLink', 'Background audio registration error %{public}s', String(error.code ?? error));
    });
    return this.queue;
  }

  confirmPlayback(): void {
    if (this.closed || !this.playing || (this.session && BackgroundPlayback.activeTaskId !== undefined) || this.refreshQueued) {
      return;
    }
    this.refreshQueued = true;
    this.queue = this.queue.then(async () => {
      try {
        if (!this.closed && this.playing && (!this.session || BackgroundPlayback.activeTaskId === undefined)) {
          await this.apply(true);
        }
      } finally {
        this.refreshQueued = false;
      }
    }).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Background playback retry failed code=%{public}s', String(error.code ?? error));
    });
  }

  close(): void {
    this.closed = true;
    this.playing = false;
    this.pausedByFocus = false;
    if (BackgroundPlayback.activeOwner === this) {
      BackgroundPlayback.activeOwner = undefined;
      AppStorage.setOrCreate('qtubePlaybackActive', false);
      BackgroundPlayback.scheduleStopContinuousTask(this.context, CLOSE_TASK_GRACE_MS);
    }
    this.deactivateAudioSession(true);
    this.queue = this.queue.then(async () => {
      const session = this.session;
      this.session = undefined;
      if (!session) {
        return;
      }
      try {
        await session.setAVPlaybackState({
          state: avSession.PlaybackState.PLAYBACK_STATE_STOP,
          position: { elapsedTime: this.positionMs, updateTime: Date.now() },
          speed: 0
        });
      } catch (_) {}
      await session.deactivate().catch(() => {});
      await session.destroy().catch(() => {});
      if (AppStorage.get<avSession.AVSession>(AVSESSION_PIN_KEY) === session) {
        AppStorage.delete(AVSESSION_PIN_KEY);
      }
    }).catch(() => {});
  }

  private async publishMetadata(): Promise<void> {
    if (!this.session) {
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
    await this.session.setAVMetadata(metadata);
    if (this.artwork) {
      hilog.info(0x0, 'QtubeRelay', 'AVSession creator artwork published pixelMap=%{public}d',
        typeof this.artwork === 'string' ? 0 : 1);
    }
  }

  private async publishPlaybackState(playing: boolean): Promise<void> {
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
    await this.session?.setAVPlaybackState(state);
  }

  private async apply(playing: boolean): Promise<void> {
    if (!playing) {
      await this.publishPlaybackState(false).catch(() => {});
      if (!this.pausedByFocus) {
        this.deactivateAudioSession(false);
      }
      if (BackgroundPlayback.activeOwner === this) {
        BackgroundPlayback.scheduleStopContinuousTask(this.context, PAUSE_TASK_GRACE_MS);
      }
      return;
    }
    if (!this.playing || this.closed) {
      return;
    }
    this.activateAudioSession();
    const agent = await BackgroundPlayback.buildLaunchAgent(this.context);
    if (!this.session) {
      const session = await avSession.createAVSession(this.context, 'Qflick', 'video');
      try {
        session.on('play', () => this.control(true));
        session.on('pause', () => this.control(false));
        session.on('stop', () => this.control(false));
        if (this.seekTo) {
          session.on('seek', (milliseconds: number) => this.seekTo?.(milliseconds / 1000));
        }
        await session.setLaunchAbility(agent).catch(() => {});
        await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY).catch((error: BusinessError) => {
          hilog.warn(0x0, 'QtubeRelay', 'setBackgroundPlayMode skipped code=%{public}d', error.code);
        });
        await session.activate();
        this.session = session;
        AppStorage.setOrCreate(AVSESSION_PIN_KEY, session);
      } catch (error) {
        await session.destroy().catch(() => {});
        throw new Error(String(error));
      }
    }
    await this.publishMetadata().catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media metadata update failed code=%{public}d', error.code);
    });
    await this.publishPlaybackState(true).catch((error: BusinessError) => {
      hilog.warn(0x0, 'QtubeRelay', 'Media playback state update failed code=%{public}d', error.code);
    });
    if (!this.playing || this.closed) {
      return;
    }
    await BackgroundPlayback.startContinuousTask(this.context, agent);
  }
}
