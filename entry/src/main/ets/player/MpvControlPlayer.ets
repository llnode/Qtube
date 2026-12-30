import bridge from 'libqtube_player.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { deviceInfo, systemDateTime } from '@kit.BasicServicesKit';
import { BackgroundPlayback } from './BackgroundPlayback';
import { AudioSyncManager } from './AudioSyncManager';

function monotonicNowMs(): number {
  try {
    // Use TimeType.STARTUP (CLOCK_BOOTTIME, includes deep sleep) instead of ACTIVE so
    // screen-off background audio playback never reports false 1000ms clock jumps on wake.
    return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP, false);
  } catch (_) {
    return Date.now();
  }
}

const TAG = 'QtubeMpv';

export function isHardwareDecodeAllowed(): boolean {
  const stored = AppStorage.get<boolean>('qtubeHardwareDecode');
  const userHardwareDecode = stored === true;
  return userHardwareDecode && deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
}

export class MpvControlPlayer {
  private static activePlayingIds: Set<number> = new Set();
  private id: number;
  private timer: number = -1;
  private playing: boolean = false;
  private wantsPlay: boolean;
  private completed: boolean = false;
  private seeking: boolean = false;
  private clock: number;
  private clockSampleAt: number = 0;
  private lastLog: number = -3;
  private height: number = 0;
  private displayHeight: number = 0;
  private dropped: number = 0;
  private avsyncMs: number = 0;
  private appliedAudioDelaySec: number = 0;
  private hdrOutput: boolean = false;
  private aspect: number = 0;
  private cover: boolean = false;
  private speed: number = 1;
  private zoom: number = 0;
  private videoOutputEnabled: boolean = true;
  private audioOnlySource: boolean = false;
  private hardwareDecodeUsed: boolean = false;
  private muted: boolean = false;
  private surfaceWidth: number = 0;
  private surfaceHeight: number = 0;
  private lastTickAt: number = 0;
  private lastTickPosition: number = 0;
  private started: boolean = false;
  private hasPlayedOnce: boolean = false;
  private pausedSettlePolls: number = 0;
  private settleUntilMs: number = 0;
  private externalMismatchPolls: number = 0;
  private base: number;
  private background?: BackgroundPlayback;
  private title: string = '';
  private playRequestSeq: number = 0;
  private pendingPlayApply: boolean = false;
  private suppressTimelineReport: boolean = false;
  private onStarted?: () => void;
  private onCompleted?: () => void;
  private onFailure?: () => void;
  private onPlaybackStateChange?: (playing: boolean) => void;
  private readonly onAudioSyncChanged = (delaySec: number, _routeKind: string): void => {
    this.applyAudioDelay(delaySec);
  };

  static hasActivePlaying(): boolean {
    return MpvControlPlayer.activePlayingIds.size > 0;
  }

  constructor(url: string, surfaceId: string, autoplay: boolean, base: number,
    start: number, width: number, height: number, background?: BackgroundPlayback, _useTvHardware: boolean = false,
    muted: boolean = false, outputFrameRateLimit: number = 0, videoOutputEnabled: boolean = true,
    allowHardwareOverride?: boolean, audioUrl: string = '', audioOnlySource: boolean = false) {
    this.base = base;
    this.background = background;
    this.surfaceWidth = width;
    this.surfaceHeight = height;
    this.videoOutputEnabled = videoOutputEnabled;
    this.audioOnlySource = audioOnlySource;
    this.muted = muted;
    AudioSyncManager.init();
    const initialAudioDelaySec = AudioSyncManager.getEffectiveDelaySec();
    this.appliedAudioDelaySec = initialAudioDelaySec;
    // OHCodec copy can produce corrupt frames on HarmonyOS PCs and TVs, and can be toggled off in settings
    // or explicitly disabled by SABR capability probing.
    const hardwareDecode = isHardwareDecodeAllowed() && !outputFrameRateLimit && allowHardwareOverride !== false;
    this.hardwareDecodeUsed = hardwareDecode && !audioOnlySource;
    const shaderCacheDir = AppStorage.get<string>('qtubeShaderCacheDir') ?? '';
    const waitAudioFocus = autoplay && !muted && this.background !== undefined && !BackgroundPlayback.isAudioSessionReady();
    const initialPlay = autoplay && !waitAudioFocus;
    this.id = bridge.create(url, surfaceId, initialPlay, Math.max(0, start - base), width, height,
      hardwareDecode, muted, outputFrameRateLimit, shaderCacheDir, videoOutputEnabled, audioUrl, initialAudioDelaySec);
    if (this.id > 0) {
      AudioSyncManager.subscribe(this.onAudioSyncChanged);
      if (initialPlay) {
        MpvControlPlayer.activePlayingIds.add(this.id);
      }
      // Subscribe to C++ event-thread push wakeups so state transitions react cleanly
      // and paused/idle JS polling drops to 0 Hz. Always defer poll() via schedulePoll(0)
      // so onCompleted/onFailure/release NEVER run synchronously on the TSFN callback stack.
      try {
        bridge.setEventCallback(this.id, () => {
          if (this.id > 0 && !this.completed) {
            this.schedulePoll(0);
          }
        });
      } catch (_) {}
    }
    this.wantsPlay = autoplay;
    this.settleUntilMs = Date.now() + 1000;
    this.clock = Math.max(base, start);
    if (this.id > 0 && autoplay && !muted) {
      if (waitAudioFocus) {
        const seq = ++this.playRequestSeq;
        this.pendingPlayApply = true;
        const resumeAfterFocus = (): void => {
          if (seq === this.playRequestSeq) {
            this.pendingPlayApply = false;
          }
          if (this.id > 0 && this.wantsPlay && !this.completed && seq === this.playRequestSeq) {
            this.settleUntilMs = Date.now() + 1000;
            this.externalMismatchPolls = 0;
            bridge.setPlaying(this.id, true);
            this.schedulePoll(40);
          }
        };
        this.background?.prepareAudioFocus().then(resumeAfterFocus).catch(resumeAfterFocus);
      }
      this.background?.update(true, this.title);
    }
    this.schedulePoll();
  }

  private schedulePoll(delayOverride?: number): void {
    clearTimeout(this.timer);
    this.timer = -1;
    if (this.id <= 0 || this.completed) {
      return;
    }
    const inBackground = AppStorage.get<boolean>('qtubeInBackground') === true;
    const pausedIdle = this.started && !this.wantsPlay && !this.playing && !this.seeking && this.pausedSettlePolls <= 0;
    if (pausedIdle && delayOverride === undefined) {
      // Dedicated C++ event thread pushes external focus/state transitions via TSFN;
      // zero ArkTS timer wakeups while paused and settled!
      return;
    }
    const defaultDelay = (!this.started || this.seeking) ? 80 :
      (inBackground ? (this.videoOutputEnabled ? 500 : 1500) : 450);
    const delay = delayOverride !== undefined ? delayOverride : defaultDelay;
    this.timer = setTimeout(() => this.poll(), delay);
  }

  private poll(): void {
    this.timer = -1;
    if (this.id <= 0 || this.completed) {
      return;
    }
    const sample = bridge.poll(this.id);
    if (sample.error < 0) {
      hilog.error(0, TAG, 'Native engine error %{public}d', sample.error);
      const failure = this.onFailure;
      this.release();
      failure?.();
      return;
    }
    this.dropped = sample.droppedFrames + sample.decoderDroppedFrames;
    if (sample.avsync !== undefined && Number.isFinite(sample.avsync)) {
      this.avsyncMs = Math.round(sample.avsync * 1000);
    }
    this.hdrOutput = sample.hdrOutput;
    if (sample.height > 0) {
      this.height = sample.height;
    }
    if (sample.displayHeight && sample.displayHeight > 0) {
      this.displayHeight = sample.displayHeight;
    }
    if (sample.aspect > 0) {
      this.aspect = sample.aspect;
    }
    this.seeking = sample.seeking === true;
    if (sample.completed) {
      if (sample.position > 0) {
        this.clock = this.base + sample.position;
        this.clockSampleAt = Date.now();
      }
      clearTimeout(this.timer);
      this.timer = -1;
      this.completed = true;
      this.wantsPlay = false;
      this.playing = false;
      this.seeking = false;
      MpvControlPlayer.activePlayingIds.delete(this.id);
      this.onCompleted?.();
      return;
    }
    if (!sample.started) {
      this.schedulePoll();
      return;
    }
    if (!this.seeking) {
      this.clock = this.base + sample.position;
      this.clockSampleAt = Date.now();
    } else {
      this.lastTickAt = 0;
    }
    this.playing = !sample.paused && !sample.buffering;
    if (this.playing) {
      MpvControlPlayer.activePlayingIds.add(this.id);
    } else {
      MpvControlPlayer.activePlayingIds.delete(this.id);
    }
    if (this.playing) {
      this.hasPlayedOnce = true;
      if (this.wantsPlay) {
        this.pausedSettlePolls = 0;
      } else if (this.started && !this.seeking && this.pausedSettlePolls > 0) {
        this.pausedSettlePolls--;
      }
      if (!this.seeking) {
        const now = monotonicNowMs();
        if (this.lastTickAt === 0) {
          this.lastTickAt = now;
          this.lastTickPosition = sample.position;
        } else if (sample.position !== this.lastTickPosition) {
          const mediaDelta = (sample.position - this.lastTickPosition) * 1000;
          const expectedMediaDelta = Math.max(0, now - this.lastTickAt) * Math.max(0.25, this.speed);
          if (mediaDelta - expectedMediaDelta > 750) {
            hilog.warn(0, TAG, 'Playback clock jumped at %{public}d ms by %{public}d ms (speed=%{public}s)',
              Math.round(this.clock * 1000), Math.round(mediaDelta), this.speed.toFixed(2));
          }
          this.lastTickAt = now;
          this.lastTickPosition = sample.position;
        }
      }
    } else {
      this.lastTickAt = 0;
      if (this.started && !this.seeking && this.pausedSettlePolls > 0) {
        this.pausedSettlePolls--;
      }
    }
    if (!this.started) {
      this.started = true;
      this.settleUntilMs = Date.now() + 800;
      this.externalMismatchPolls = 0;
      if (this.wantsPlay || !BackgroundPlayback.isFocusHeld()) {
        this.background?.update(this.wantsPlay, this.title);
      }
      this.background?.confirmPlayback();
      this.onStarted?.();
    } else if (this.hasPlayedOnce && !this.pendingPlayApply && this.pausedSettlePolls === 0 &&
      Date.now() >= this.settleUntilMs && !sample.buffering && !this.seeking && this.wantsPlay !== !sample.paused) {
      // Reconcile persistent external pause/resume driven by ao_ohaudio focus callbacks inside libmpv.
      this.externalMismatchPolls++;
      if (this.externalMismatchPolls >= 3) {
        this.externalMismatchPolls = 0;
        this.playRequestSeq++;
        this.wantsPlay = !sample.paused;
        this.background?.update(this.wantsPlay, this.title);
        this.onPlaybackStateChange?.(this.wantsPlay);
      }
    } else {
      this.externalMismatchPolls = 0;
    }
    if (this.playing && !this.suppressTimelineReport) {
      this.background?.reportTimeline(this.clock, 0, this.speed);
    }
    const logGap = AppStorage.get<boolean>('qtubeInBackground') === true ? 30 : 3;
    if (this.playing && this.clock - this.lastLog >= logGap) {
      this.lastLog = this.clock;
      hilog.info(0, TAG,
        'Position %{public}d ms, avsync %{public}d ms, delay %{public}d ms (%{public}s), output drops %{public}d, decoder drops %{public}d',
        Math.round(this.clock * 1000), this.avsyncMs, Math.round(this.appliedAudioDelaySec * 1000),
        AudioSyncManager.getRouteKind(), sample.droppedFrames, sample.decoderDroppedFrames);
    }
    this.schedulePoll();
  }

  isHdrOutput(): boolean {
    return this.hdrOutput;
  }

  droppedFrameCount(): number {
    return this.dropped;
  }

  setStartHandler(handler: () => void): void {
    this.onStarted = handler;
    if (this.started) {
      handler();
    }
  }

  setCompletionHandler(handler: () => void): void {
    this.onCompleted = handler;
    if (this.completed) {
      setTimeout(() => {
        if (this.completed) {
          this.onCompleted?.();
        }
      }, 0);
    }
  }

  setSuppressTimelineReport(suppress: boolean): void {
    this.suppressTimelineReport = suppress;
  }

  setFailureHandler(handler: () => void): void {
    this.onFailure = handler;
    if (this.id <= 0) {
      setTimeout(() => {
        if (this.id <= 0) {
          this.onFailure?.();
        }
      }, 0);
    }
  }

  setPlaybackStateHandler(handler: (playing: boolean) => void): void {
    this.onPlaybackStateChange = handler;
  }

  setBackgroundPlayback(background?: BackgroundPlayback): void {
    this.background = background;
  }

  isCompleted(): boolean {
    return this.completed;
  }

  setPlayingFromSession(playing: boolean): void {
    if (this.completed) {
      this.wantsPlay = false;
      this.playing = false;
      this.background?.update(false, this.title);
      return;
    }
    if (this.id <= 0) {
      return;
    }
    const seq = ++this.playRequestSeq;
    const applyState = () => {
      if (seq === this.playRequestSeq) {
        this.pendingPlayApply = false;
      }
      if (this.id <= 0 || this.completed || seq !== this.playRequestSeq || this.wantsPlay !== playing) {
        return;
      }
      if (bridge.setPlaying(this.id, playing)) {
        this.settleUntilMs = Date.now() + 800;
        this.externalMismatchPolls = 0;
        if (playing) {
          this.pausedSettlePolls = 2;
          this.schedulePoll(40);
        } else {
          this.pausedSettlePolls = 3;
          this.schedulePoll(120);
        }
      }
    };
    this.wantsPlay = playing;
    this.settleUntilMs = Date.now() + 1000;
    this.externalMismatchPolls = 0;
    this.background?.update(playing, this.title);
    if (playing && this.background && !BackgroundPlayback.isAudioSessionReady()) {
      this.pendingPlayApply = true;
      this.background.prepareAudioFocus().then(applyState).catch(applyState);
    } else {
      this.pendingPlayApply = false;
      applyState();
    }
  }

  setVolume(volume: number): boolean {
    const ok = this.id > 0 && bridge.setVolume(this.id, volume);
    if (ok && volume > 0) {
      this.muted = false;
    }
    return ok;
  }

  estimatedTime(now: number): number {
    return this.clock + (this.playing && this.clockSampleAt ? Math.min(1200, now - this.clockSampleAt) * this.speed / 1000 : 0);
  }

  setSpeed(speed: number): void {
    if (this.id > 0 && this.speed !== speed && bridge.setSpeed(this.id, speed)) {
      this.speed = speed;
      this.lastTickAt = 0;
    }
  }

  applyAudioDelay(seconds: number): void {
    if (this.id <= 0 || !Number.isFinite(seconds)) {
      return;
    }
    const clamped = Math.max(-1.0, Math.min(1.0, seconds));
    if (Math.abs(this.appliedAudioDelaySec - clamped) < 0.0005) {
      return;
    }
    if (bridge.setAudioDelay(this.id, clamped)) {
      this.appliedAudioDelaySec = clamped;
    }
  }

  shouldPlay(): boolean {
    return this.wantsPlay;
  }

  isReady(): boolean {
    return this.started;
  }

  isPlaying(): boolean {
    return this.playing;
  }

  isSeeking(): boolean {
    return this.seeking;
  }

  isActive(): boolean {
    return this.id > 0;
  }

  resize(width: number, height: number): void {
    if (this.id > 0 && (width !== this.surfaceWidth || height !== this.surfaceHeight) &&
      bridge.resize(this.id, width, height)) {
      this.surfaceWidth = width;
      this.surfaceHeight = height;
    }
  }

  swapSurface(surfaceId: string, width: number, height: number): boolean {
    if (this.id <= 0 || !surfaceId) {
      return false;
    }
    if (bridge.swapSurface(this.id, surfaceId, width, height)) {
      if (width > 0 && height > 0) {
        this.surfaceWidth = width;
        this.surfaceHeight = height;
      }
      return true;
    }
    return false;
  }

  videoAspect(): number {
    return this.aspect;
  }

  setCover(enabled: boolean): void {
    if (this.id > 0 && this.cover !== enabled && bridge.setCover(this.id, enabled)) {
      this.cover = enabled;
    }
  }

  setZoom(zoom: number): void {
    if (this.id > 0 && Math.abs(this.zoom - zoom) >= 0.001 && bridge.setZoom(this.id, zoom)) {
      this.zoom = zoom;
    }
  }

  isVideoOutputEnabled(): boolean {
    return this.videoOutputEnabled;
  }

  isAudioOnlySource(): boolean {
    return this.audioOnlySource;
  }

  isUsingHardwareDecode(): boolean {
    return this.hardwareDecodeUsed && !this.audioOnlySource;
  }

  syncNow(): number {
    if (this.id > 0) {
      this.poll();
    }
    return this.clock;
  }

  setVideoOutput(enabled: boolean): void {
    const changed = this.videoOutputEnabled !== enabled;
    this.videoOutputEnabled = enabled;
    if (this.id > 0) {
      bridge.setVideoOutput(this.id, enabled);
      if (changed) {
        if (enabled) {
          this.lastTickAt = 0;
        }
        this.schedulePoll(enabled ? 40 : undefined);
      }
    }
  }

  detachSurface(): void {
    if (this.id > 0) {
      this.videoOutputEnabled = false;
      bridge.detachSurface(this.id);
    }
  }

  seek(seconds: number): boolean {
    if (this.id <= 0 || !Number.isFinite(seconds)) {
      return false;
    }
    const target = Math.max(0, seconds - this.base);
    if (!bridge.seek(this.id, target)) {
      return false;
    }
    this.completed = false;
    this.seeking = true;
    this.settleUntilMs = Date.now() + 800;
    this.externalMismatchPolls = 0;
    this.clock = this.base + target;
    this.clockSampleAt = Date.now();
    this.lastTickAt = 0;
    if (!this.wantsPlay) {
      this.pausedSettlePolls = 3;
    }
    this.schedulePoll(35);
    return true;
  }

  replaceMedia(url: string, audioUrl: string, startSeconds: number, autoplay?: boolean,
    audioOnlySource: boolean = false): boolean {
    if (this.id <= 0 || !url) {
      return false;
    }
    const target = Number.isFinite(startSeconds) && startSeconds >= 0 ? startSeconds : this.clock;
    const playAfter = autoplay !== undefined ? autoplay : this.wantsPlay;
    if (!bridge.replaceMedia(this.id, url, audioUrl || '', target)) {
      return false;
    }
    this.audioOnlySource = audioOnlySource;
    this.applyAudioDelay(AudioSyncManager.getEffectiveDelaySec());
    this.base = 0;
    this.started = false;
    this.hasPlayedOnce = false;
    this.completed = false;
    this.seeking = false;
    this.clock = target;
    this.clockSampleAt = Date.now();
    this.lastTickAt = 0;
    this.wantsPlay = playAfter;
    this.settleUntilMs = Date.now() + 1500;
    this.externalMismatchPolls = 0;
    if (playAfter) {
      if (!this.muted && this.background !== undefined && !BackgroundPlayback.isAudioSessionReady()) {
        const seq = ++this.playRequestSeq;
        this.pendingPlayApply = true;
        const resumeAfterFocus = (): void => {
          if (seq === this.playRequestSeq) {
            this.pendingPlayApply = false;
          }
          if (this.id > 0 && this.wantsPlay && !this.completed && seq === this.playRequestSeq) {
            bridge.setPlaying(this.id, true);
            this.background?.update(true, this.title, true);
            this.schedulePoll(35);
          }
        };
        this.background.prepareAudioFocus().then(resumeAfterFocus).catch(resumeAfterFocus);
      } else {
        bridge.setPlaying(this.id, true);
        this.background?.update(true, this.title, true);
      }
    }
    this.schedulePoll(35);
    return true;
  }

  videoHeight(): number {
    return this.displayHeight > 0 ? this.displayHeight : this.height;
  }

  codedVideoHeight(): number {
    return this.height;
  }

  currentTime(): number {
    return this.clock;
  }

  setPresentation(title: string, _artist: string, _artwork?: image.PixelMap | string): void {
    // WatchPage owns BackgroundPlayback.setPresentation() as single source of truth to avoid double IPCs.
    if (title) {
      this.title = title;
    }
  }

  release(): void {
    clearTimeout(this.timer);
    this.timer = -1;
    this.playRequestSeq++;
    this.pendingPlayApply = false;
    this.onStarted = undefined;
    this.onCompleted = undefined;
    this.onFailure = undefined;
    this.onPlaybackStateChange = undefined;
    AudioSyncManager.unsubscribe(this.onAudioSyncChanged);
    if (this.id > 0) {
      MpvControlPlayer.activePlayingIds.delete(this.id);
      bridge.release(this.id);
      this.id = 0;
    }
  }
}
