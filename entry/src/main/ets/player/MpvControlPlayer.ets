import bridge from 'libqtube_player.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { BackgroundPlayback } from './BackgroundPlayback';

const TAG = 'QtubeMpv';

export class MpvControlPlayer {
  private id: number;
  private timer: number = -1;
  private playing: boolean = false;
  private wantsPlay: boolean;
  private clock: number;
  private clockSampleAt: number = 0;
  private lastLog: number = -3;
  private height: number = 0;
  private dropped: number = 0;
  private hdrOutput: boolean = false;
  private aspect: number = 0;
  private cover: boolean = false;
  private speed: number = 1;
  private zoom: number = 0;
  private videoOutputEnabled: boolean = true;
  private surfaceWidth: number = 0;
  private surfaceHeight: number = 0;
  private lastTickAt: number = 0;
  private lastTickPosition: number = 0;
  private started: boolean = false;
  private base: number;
  private background?: BackgroundPlayback;
  private title: string = 'Qflick';
  private onStarted?: () => void;
  private onCompleted?: () => void;
  private onFailure?: () => void;

  constructor(url: string, surfaceId: string, autoplay: boolean, base: number,
    start: number, width: number, height: number, background?: BackgroundPlayback, _useTvHardware: boolean = false,
    muted: boolean = false, outputFrameRateLimit: number = 0) {
    this.base = base;
    this.background = background;
    this.surfaceWidth = width;
    this.surfaceHeight = height;
    // OHCodec copy can produce corrupt frames on HarmonyOS PCs and TVs, and can be toggled off in settings.
    const userHardwareDecode = AppStorage.get<boolean>('qtubeHardwareDecode') !== false;
    const hardwareDecode = userHardwareDecode && !outputFrameRateLimit &&
      deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
    const shaderCacheDir = AppStorage.get<string>('qtubeShaderCacheDir') ?? '';
    this.id = bridge.create(url, surfaceId, autoplay, Math.max(0, start - base), width, height,
      hardwareDecode, muted, outputFrameRateLimit, shaderCacheDir);
    this.wantsPlay = autoplay;
    this.clock = Math.max(base, start);
    if (this.id > 0 && autoplay && !muted) {
      this.background?.update(true, this.title);
    }
    this.schedulePoll();
  }

  private schedulePoll(): void {
    clearTimeout(this.timer);
    if (this.id <= 0) {
      return;
    }
    const delay = !this.started ? 40 : (AppStorage.get<boolean>('qtubeInBackground') === true ? 350 : 150);
    this.timer = setTimeout(() => this.poll(), delay);
  }

  private poll(): void {
    if (this.id <= 0) {
      return;
    }
    const sample = bridge.poll(this.id);
    if (sample.error < 0) {
      hilog.error(0, TAG, 'Native engine error %{public}d', sample.error);
      this.release();
      this.onFailure?.();
      return;
    }
    this.dropped = sample.droppedFrames + sample.decoderDroppedFrames;
    this.hdrOutput = sample.hdrOutput;
    if (sample.height > 0) {
      this.height = sample.height;
    }
    if (sample.aspect > 0) {
      this.aspect = sample.aspect;
    }
    if (sample.completed) {
      clearTimeout(this.timer);
      this.timer = -1;
      this.playing = false;
      this.onCompleted?.();
      return;
    }
    if (!sample.started) {
      this.schedulePoll();
      return;
    }
    this.clock = this.base + sample.position;
    this.clockSampleAt = Date.now();
    this.playing = !sample.paused && !sample.buffering;
    if (this.playing) {
      const now = Date.now();
      const mediaDelta = (sample.position - this.lastTickPosition) * 1000;
      if (this.lastTickAt && mediaDelta - (now - this.lastTickAt) > 500) {
        hilog.warn(0, TAG, 'Playback clock jumped at %{public}d ms by %{public}d ms',
          Math.round(this.clock * 1000), Math.round(mediaDelta));
      }
      this.lastTickAt = now;
      this.lastTickPosition = sample.position;
    } else {
      this.lastTickAt = 0;
    }
    if (!this.started) {
      this.started = true;
      if (!this.videoOutputEnabled) {
        bridge.setVideoOutput(this.id, false);
      }
      this.background?.update(this.wantsPlay, this.title);
      this.background?.confirmPlayback();
      this.onStarted?.();
    }
    this.background?.reportTimeline(this.clock);
    if (this.clock - this.lastLog >= 3) {
      this.lastLog = this.clock;
      hilog.info(0, TAG, 'Position %{public}d ms, output drops %{public}d, decoder drops %{public}d',
        Math.round(this.clock * 1000), sample.droppedFrames, sample.decoderDroppedFrames);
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
    if (this.started) {
      handler();
    } else {
      this.onStarted = handler;
    }
  }

  setCompletionHandler(handler: () => void): void {
    this.onCompleted = handler;
  }

  setFailureHandler(handler: () => void): void {
    this.onFailure = handler;
  }

  setBackgroundPlayback(background?: BackgroundPlayback): void {
    this.background = background;
  }

  setPlayingFromSession(playing: boolean): void {
    if (this.id > 0 && bridge.setPlaying(this.id, playing)) {
      this.wantsPlay = playing;
      this.background?.update(playing, this.title);
    }
  }

  setVolume(volume: number): boolean {
    return this.id > 0 && bridge.setVolume(this.id, volume);
  }

  estimatedTime(now: number): number {
    return this.clock + (this.playing && this.clockSampleAt ? Math.min(150, now - this.clockSampleAt) * this.speed / 1000 : 0);
  }

  setSpeed(speed: number): void {
    if (this.id > 0 && this.speed !== speed && bridge.setSpeed(this.id, speed)) {
      this.speed = speed;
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

  setVideoOutput(enabled: boolean): void {
    this.videoOutputEnabled = enabled;
    if (this.id > 0) {
      bridge.setVideoOutput(this.id, enabled);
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
    this.clock = this.base + target;
    this.clockSampleAt = Date.now();
    this.lastTickAt = 0;
    return true;
  }

  videoHeight(): number {
    return this.height;
  }

  currentTime(): number {
    return this.clock;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.title = title || this.title;
    this.background?.setPresentation(this.title, artist, artwork);
  }

  release(): void {
    clearTimeout(this.timer);
    this.timer = -1;
    if (this.id > 0) {
      bridge.release(this.id);
      this.id = 0;
    }
  }
}
