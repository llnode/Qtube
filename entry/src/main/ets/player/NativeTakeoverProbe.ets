import { webview } from '@kit.ArkWeb';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { BackgroundPlayback } from './BackgroundPlayback';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG = 'QtubeTakeover';
const CONTROL = 'http://127.0.0.1:39334/qtube-bg-control.mp4';
export const FRAGMENT_SOURCE = 'https://com.cex.qtube/qtube-fragment-probe.mp4';
export const FRAGMENT_FIXTURE = 'http://127.0.0.1:39334/qtube-mse-control.html';
export const FRAGMENT_VIDEO_ID = 'aqz-KE-bpKQ';

export function probeNativeTakeover(handler: webview.NativeMediaPlayerHandler,
  info: webview.MediaInfo, context: common.UIAbilityContext, fragments?: Uint8Array, streamUrl?: string, background?: BackgroundPlayback): NativeControlPlayer {
  const inputs = info.mediaSrcList;
  const mse = inputs.filter(source => source.type === webview.SourceType.MSE || source.source.startsWith('blob:')).length;
  const direct = inputs.filter(source => source.type === webview.SourceType.URL &&
    (source.source.startsWith('https://') || source.source.startsWith('http://'))).length;
  hilog.info(0x0, TAG, 'ArkWeb callback media=%{public}d sources=%{public}d mse=%{public}d direct=%{public}d',
    info.mediaType, inputs.length, mse, direct);
  if ((fragments || streamUrl) && inputs.some(source => source.type === webview.SourceType.URL && source.source === FRAGMENT_SOURCE)) {
    return new NativeControlPlayer(handler, info.surfaceInfo.id, info.muted, context, fragments, streamUrl, background);
  }
  if (inputs.some(source => source.type === webview.SourceType.URL && source.source === CONTROL)) {
    return new NativeControlPlayer(handler, info.surfaceInfo.id, info.muted, context, undefined, undefined, background);
  }
  // The probe uses the native player only for its own direct MP4. Other media stays with ArkWeb.
  return null!;
}

export class NativeControlPlayer implements webview.NativeMediaPlayerBridge {
  private handler?: webview.NativeMediaPlayerHandler;
  private surfaceId: string;
  private player?: media.AVPlayer;
  private released: boolean = false;
  private wantsPlay: boolean = false;
  private muted: boolean;
  private volume: number = 1;
  private lastLoggedSeconds: number = -3;
  private lastTickAt: number = 0;
  private lastTickPosition: number = 0;
  private backgroundSession: BackgroundPlayback;
  private ownsBackgroundSession: boolean;
  private pageInBackground: boolean = false;
  private pauseTimer: number = -1;
  private fragments?: Uint8Array;
  private streamUrl?: string;
  private hasStarted: boolean = false;
  private hasVideoFrame: boolean = false;
  private renderTimer: number = -1;
  private relayPlaying: boolean = false;
  private clock: number = 0;
  private timelineBase: number = 0;
  private onCompleted?: () => void;
  private onStarted?: () => void;
  private onFailure?: () => void;
  private playInFlight: boolean = false;
  private playQueued: boolean = false;
  private pausedByFocus: boolean = false;
  private title: string = 'Qflick MP4';

  constructor(handler: webview.NativeMediaPlayerHandler | undefined, surfaceId: string, muted: boolean,
    context: common.UIAbilityContext, fragments?: Uint8Array, streamUrl?: string, background?: BackgroundPlayback, autoplay: boolean = true) {
    this.handler = handler;
    this.surfaceId = surfaceId;
    this.muted = muted;
    this.fragments = fragments;
    this.streamUrl = streamUrl;
    this.wantsPlay = streamUrl !== undefined && autoplay;
    this.ownsBackgroundSession = !background;
    this.title = background ? '' : 'Qflick MP4';
    this.backgroundSession = background ?? new BackgroundPlayback(context, 'qtube-owns-background-control',
      playing => this.setPlayingFromSession(playing));
    this.open().catch((error: BusinessError) => this.reportError(error));
  }

  private async preparePlayer(player: media.AVPlayer): Promise<void> {
    if (this.streamUrl) {
      const delay = this.handler ? 1 : 3;
      await player.setPlaybackStrategy({ preferredBufferDuration: delay, preferredBufferDurationForPlaying: delay })
        .catch(() => {});
    }
    if (!this.released) {
      await player.prepare();
    }
  }

  private async open(): Promise<void> {
    const player = await media.createAVPlayer();
    if (this.released) {
      await player.release();
      return;
    }
    this.player = player;
    player.on('error', error => this.reportError(error));
    player.on('startRenderFrame', () => {
      if (!this.released) {
        this.hasVideoFrame = true;
        this.notifyStarted();
      }
    });
    player.on('audioInterrupt', event => {
      if (this.released) {
        return;
      }
      hilog.info(0x0, TAG, 'AVPlayer audio interrupt type=%{public}d hint=%{public}d',
        event.eventType, event.hintType);
      if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
        if (this.wantsPlay || this.relayPlaying) {
          this.pausedByFocus = true;
          this.pauseNative(true);
        }
      } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
        this.pausedByFocus = false;
        this.pauseNative(false);
      } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
        if (this.pausedByFocus && !this.wantsPlay) {
          this.pausedByFocus = false;
          this.play();
        }
      }
    });
    player.on('stateChange', state => {
      if (this.released) {
        return;
      }
      hilog.info(0x0, TAG, 'AVPlayer %{public}s', state);
      if (state === 'initialized') {
        player.surfaceId = this.surfaceId;
        this.preparePlayer(player).catch((error: BusinessError) => this.reportError(error));
      } else if (state === 'prepared') {
        if (!this.streamUrl) {
          player.loop = AppStorage.get<string>('qtubeMseSource') !== 'youtube';
        }
        hilog.info(0x0, TAG, 'Native media %{public}dx%{public}d durationMs=%{public}d source=%{public}s',
          player.width, player.height, player.duration, this.streamUrl ? 'live-relay' : (this.fragments ? 'merged-fragments' : 'MP4'));
        player.setVolume(this.muted ? 0 : this.volume);
        if (player.duration >= 0) {
          this.handler?.handleDurationChanged(player.duration / 1000);
        }
        this.handler?.handleVideoSizeChanged(player.width, player.height);
        this.handler?.handleReadyStateChanged(webview.ReadyState.HAVE_ENOUGH_DATA);
        if (this.wantsPlay) {
          this.play();
        }
      } else if (state === 'playing' || state === 'paused') {
        this.relayPlaying = state === 'playing';
        if (this.relayPlaying && !this.wantsPlay) {
          player.pause().catch(() => {});
          return;
        }
        if (this.relayPlaying) {
          this.notifyStarted();
          if (!this.hasStarted && !this.handler && this.streamUrl) {
            clearTimeout(this.renderTimer);
            this.renderTimer = setTimeout(() => {
              if (!this.released && !this.hasStarted && this.relayPlaying) {
                hilog.warn(0x0, TAG, 'Native surface did not receive a first frame');
                this.onFailure?.();
              }
            }, 3500);
          }
          this.backgroundSession.confirmPlayback();
        }
        this.handler?.handleStatusChanged(state === 'playing' ? webview.PlaybackStatus.PLAYING :
          webview.PlaybackStatus.PAUSED);
        if (state === 'paused') {
          if (this.wantsPlay && !this.playInFlight) {
            this.startPlayback().catch((error: BusinessError) => this.reportError(error));
          } else if (!this.wantsPlay && !this.pausedByFocus && !BackgroundPlayback.isFocusHeld()) {
            this.backgroundSession.update(false, this.title);
          }
        }
      } else if (state === 'completed') {
        this.relayPlaying = false;
        this.backgroundSession.reportEnd();
        this.backgroundSession.update(false, this.title);
        this.handler?.handleEnded();
        this.onCompleted?.();
      }
    });
    if (this.streamUrl && !this.handler) {
      player.onMetricsEvent(events => {
        for (const event of events) {
          if (event.event === media.AVMetricsEventType.AV_METRICS_EVENT_LIP_ASYNC ||
            event.event === media.AVMetricsEventType.AV_METRICS_EVENT_STALLING) {
            hilog.warn(0x0, TAG, 'AVPlayer metric=%{public}d at %{public}d ms',
              event.event, Math.round(event.playbackPosition));
          }
        }
      });
      player.on('bufferingUpdate', (type, value) => {
        if (!this.released && this.hasStarted &&
          (type === media.BufferingInfoType.BUFFERING_START || type === media.BufferingInfoType.BUFFERING_END)) {
          hilog.info(0x0, TAG, 'AVPlayer buffering %{public}d at %{public}d ms value=%{public}d', type,
            Math.round(this.currentTime() * 1000), value);
        }
      });
    }
    player.on('timeUpdate', milliseconds => {
      if (this.released) {
        return;
      }
      if (this.hasStarted && this.relayPlaying && this.streamUrl && !this.handler) {
        const now = Date.now();
        const progress = milliseconds - this.lastTickPosition;
        const elapsed = now - this.lastTickAt;
        if (this.lastTickAt && (progress - elapsed > 500 || progress < -50)) {
          hilog.warn(0x0, TAG, 'AVPlayer clock jump at %{public}d ms, advanced=%{public}d ms in %{public}d ms',
            milliseconds, progress, elapsed);
        }
        this.lastTickAt = now;
        this.lastTickPosition = milliseconds;
      } else {
        this.lastTickAt = 0;
      }
      const seconds = milliseconds / 1000 + this.timelineBase;
      this.clock = seconds;
      if (this.hasStarted || this.handler || !this.streamUrl) {
        this.backgroundSession.reportTimeline(seconds, this.streamUrl ? 0 : player.duration / 1000);
      }
      this.handler?.handleTimeUpdate(seconds);
      if (seconds < this.lastLoggedSeconds || seconds - this.lastLoggedSeconds >= 3) {
        this.lastLoggedSeconds = seconds;
        hilog.info(0x0, TAG, 'AVPlayer seconds=%{public}d', Math.floor(seconds));
      }
    });
    player.on('seekDone', () => {
      if (!this.released) {
        this.handler?.handleSeekFinished();
      }
    });
    if (this.fragments) {
      player.dataSrc = {
        fileSize: this.fragments.length,
        callback: (buffer: ArrayBuffer, length: number, pos?: number): number => {
          const data = this.fragments;
          if (this.released || !data || pos === undefined || pos < 0 || pos >= data.length) {
            return -1;
          }
          const size = Math.min(length, buffer.byteLength, data.length - pos);
          new Uint8Array(buffer).set(data.subarray(pos, pos + size));
          return size;
        }
      };
    } else {
      player.url = this.streamUrl ?? CONTROL;
    }
  }

  private notifyStarted(): void {
    const awaitingFrame = !this.handler && this.streamUrl && !this.hasVideoFrame &&
      AppStorage.get<boolean>('qtubeInBackground') !== true;
    if (this.hasStarted || !this.relayPlaying || awaitingFrame) {
      return;
    }
    this.hasStarted = true;
    clearTimeout(this.renderTimer);
    this.onStarted?.();
  }

  private reportError(error: BusinessError): void {
    if (!this.released) {
      hilog.warn(0x0, TAG, 'AVPlayer error=%{public}d', error.code);
      this.onFailure?.();
      try {
        this.handler?.handleError(webview.MediaError.DECODE_ERROR, 'Native control playback failed');
      } catch (bridgeError) {
        hilog.warn(0x0, TAG, 'Native media bridge error report could not be delivered');
      }
    }
  }

  updateRect(_x: number, _y: number, _width: number, _height: number): void {}

  setTimelineBase(seconds: number): void {
    this.timelineBase = seconds;
    this.clock = seconds;
  }

  setFailureHandler(onFailure: () => void): void {
    this.onFailure = onFailure;
  }

  setStartHandler(onStarted: () => void): void {
    this.onStarted = onStarted;
    if (this.hasStarted) {
      onStarted();
    }
  }

  setCompletionHandler(onCompleted: () => void): void {
    this.onCompleted = onCompleted;
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.title = title || this.title;
    this.backgroundSession.setPresentation(this.title, artist, artwork);
  }

  setPlayingFromSession(playing: boolean): void {
    if (playing) {
      this.play();
    } else {
      this.pauseNative();
    }
  }

  shouldPlay(): boolean {
    return this.wantsPlay;
  }

  isPlaying(): boolean {
    return this.relayPlaying;
  }

  currentTime(): number {
    return this.clock;
  }

  isActive(): boolean {
    return !this.released;
  }

  play(): void {
    clearTimeout(this.pauseTimer);
    this.pausedByFocus = false;
    this.wantsPlay = true;
    this.startPlayback().catch((error: BusinessError) => this.reportError(error));
  }

  private async startPlayback(): Promise<void> {
    if (this.playInFlight) {
      this.playQueued = true;
      return;
    }
    const player = this.player;
    if (!player || (player.state !== 'prepared' && player.state !== 'paused' &&
      player.state !== 'completed' && player.state !== 'playing')) {
      return;
    }
    this.playInFlight = true;
    this.playQueued = false;
    try {
      await this.backgroundSession.update(true, this.title);
      if (!this.released && this.wantsPlay &&
        (player.state === 'prepared' || player.state === 'paused' || player.state === 'completed')) {
        await player.play();
      }
    } finally {
      this.playInFlight = false;
      if (this.playQueued && !this.released && this.wantsPlay) {
        this.playQueued = false;
        this.startPlayback().catch((error: BusinessError) => this.reportError(error));
      } else {
        this.playQueued = false;
      }
    }
  }

  pause(): void {
    if (this.released) {
      return;
    }
    if (this.streamUrl && !this.hasStarted) {
      if (!this.pageInBackground && AppStorage.get<boolean>('qtubeInBackground') !== true) {
        this.wantsPlay = false;
      }
      return;
    }
    // ArkWeb reports its automatic pause separately from the background transition.
    clearTimeout(this.pauseTimer);
    this.pauseTimer = setTimeout(() => {
      const inBackground = this.pageInBackground || AppStorage.get<boolean>('qtubeInBackground') === true;
      hilog.info(0x0, TAG, 'ArkWeb pause background=%{public}d', inBackground ? 1 : 0);
      if (!inBackground) {
        this.pauseNative();
      }
    }, 150);
  }

  private pauseNative(forFocus: boolean = false): void {
    if (this.released) {
      return;
    }
    this.wantsPlay = false;
    this.playQueued = false;
    if (!forFocus) {
      this.pausedByFocus = false;
    }
    if (forFocus) {
      this.backgroundSession.pauseForFocus();
    } else {
      this.backgroundSession.update(false, this.title);
    }
    if (this.player?.state === 'playing') {
      this.player.pause().catch((error: BusinessError) => this.reportError(error));
    }
  }

  seek(seconds: number): void {
    if (this.streamUrl) {
      // ArkWeb seeks the surface-backed element when restoring visibility.
      // The live playlist is repositioned by WatchPage for explicit user seeks.
      this.handler?.handleTimeUpdate(this.clock);
      this.handler?.handleSeekFinished();
      return;
    }
    const player = this.player;
    if (player && (player.state === 'prepared' || player.state === 'playing' || player.state === 'paused')) {
      this.handler?.handleSeeking();
      player.seek(Math.round(seconds * 1000));
    }
  }

  setVolume(volume: number): void {
    this.volume = volume;
    if (this.player?.state === 'playing' || this.player?.state === 'paused' || this.player?.state === 'prepared') {
      this.player.setVolume(this.muted ? 0 : volume);
    }
    this.handler?.handleVolumeChanged(volume);
  }

  setMuted(muted: boolean): void {
    this.muted = muted;
    this.setVolume(this.volume);
    this.handler?.handleMutedChanged(muted);
  }

  setPlaybackRate(rate: number): void {
    if (this.player?.state !== 'playing' && this.player?.state !== 'paused') {
      return;
    }
    const mapped = rate <= 0.625 ? media.PlaybackSpeed.SPEED_FORWARD_0_50_X :
      rate <= 0.875 ? media.PlaybackSpeed.SPEED_FORWARD_0_75_X :
      rate <= 1.125 ? media.PlaybackSpeed.SPEED_FORWARD_1_00_X :
      rate <= 1.375 ? media.PlaybackSpeed.SPEED_FORWARD_1_25_X :
      rate <= 1.625 ? media.PlaybackSpeed.SPEED_FORWARD_1_50_X :
      rate <= 1.875 ? media.PlaybackSpeed.SPEED_FORWARD_1_75_X :
      media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
    this.player.setSpeed(mapped);
    this.handler?.handlePlaybackRateChanged(rate);
  }

  enterFullscreen(): void {}
  exitFullscreen(): void {}

  suspendPlayer(type: webview.SuspendType): void {
    hilog.info(0x0, TAG, 'ArkWeb suspend type=%{public}d', type);
    if (type === webview.SuspendType.ENTER_BACKGROUND) {
      this.pageInBackground = true;
    } else {
      this.pauseNative();
    }
  }

  resumePlayer(): void {
    this.pageInBackground = false;
  }

  release(): void {
    if (this.released) {
      return;
    }
    this.released = true;
    clearTimeout(this.pauseTimer);
    clearTimeout(this.renderTimer);
    if (this.ownsBackgroundSession) {
      this.backgroundSession.close();
    }
    this.fragments = undefined;
    const player = this.player;
    this.player = undefined;
    if (player) {
      try { player.off('error'); } catch (_) {}
      try { player.off('startRenderFrame'); } catch (_) {}
      try { player.off('audioInterrupt'); } catch (_) {}
      try { player.off('stateChange'); } catch (_) {}
      try { player.off('bufferingUpdate'); } catch (_) {}
      try { player.off('timeUpdate'); } catch (_) {}
      try { player.off('seekDone'); } catch (_) {}
      try { player.offMetricsEvent(); } catch (_) {}
      player.release().catch(() => {});
    }
  }
}
