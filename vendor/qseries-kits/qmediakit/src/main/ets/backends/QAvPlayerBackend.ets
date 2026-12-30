// @qseries/qmediakit — Built-in zero-copy HarmonyOS media.AVPlayer backend (API 24–26+).
// Supports BOTH video playback (with XComponent surfaceId) and audio-only playback
// (`source.audioOnly === true` or `options.audioOnly === true`, unlocking Musique, Qast, Qnews).
//
// Battle-tested HarmonyOS guarantees preserved:
// - Serialized reset() chain preventing AVPlayer illegal-state races across fast swipes
// - Generation-scoped generation / avActiveGen filtering out stale async callbacks
// - API 26 PlaybackStrategy (showFirstFrameOnPrepare, preferredHdr, fast-start buffer)
// - Exact startRenderFrame reveal with 120 ms fallback timer (instant reveal for audio-only)
// - Local file fd:// opening with leak-free close on reset/release
// - Deferred error dispatch avoiding native callback re-entrancy crashes

import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  createEmptyMediaSnapshot,
  IQMediaBackend,
  QMediaBackendCallbacks,
  QMediaBackendKind,
  QMediaCapabilities,
  QMediaFitMode,
  QMediaSnapshot,
  QMediaSource
} from '../core/QMediaTypes';

const DOMAIN = 0xD010;
const TAG = 'QMediaAvPlayer';

export interface QAvPlayerOptions {
  /** When true, AVPlayer loads and prepares without waiting for an XComponent surfaceId. */
  audioOnly?: boolean;
  preferredBufferDurationForPlaying?: number;
  preferredBufferDuration?: number;
  preferredHdr?: boolean;
  showFirstFrameOnPrepare?: boolean;
  keepDecodingOnMute?: boolean;
}

function mapLegacyAvSpeed(speed: number): media.PlaybackSpeed {
  if (speed <= 0.6) return media.PlaybackSpeed.SPEED_FORWARD_0_50_X;
  if (speed <= 0.85) return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
  if (speed <= 1.12) return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
  if (speed <= 1.37) return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
  if (speed <= 1.62) return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
  if (speed <= 1.87) return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
  return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
}

export class QAvPlayerBackend implements IQMediaBackend {
  readonly kind: QMediaBackendKind = 'avplayer';
  readonly capabilities: QMediaCapabilities = {
    supportsExternalAudio: false,
    supportsContinuousSpeed: true,
    supportsAudioDelay: false,
    supportsDrm: false,
    supportsHdrOutput: true,
    supportsHotSwap: true,
    supportsStandbyMode: false
  };

  private readonly options: QAvPlayerOptions;
  private callbacks?: QMediaBackendCallbacks;
  private snapshot: QMediaSnapshot = createEmptyMediaSnapshot('avplayer');
  private avPlayer?: media.AVPlayer;
  private avState: string = 'idle';
  private avResetChain: Promise<void> = Promise.resolve();
  private avPendingResets: number = 0;
  private avLocalFd: number = -1;
  private surfaceId: string = '';
  private generation: number = 0;
  private avActiveGen: number = 0;
  private loadOpSeq: number = 0;
  private wantsPlay: boolean = false;
  private loop: boolean = false;
  private pendingStartSec: number = 0;
  private preferHdr: boolean = true;
  private currentAudioOnly: boolean = false;
  private inFlightLoad: boolean = false;
  private firstFrameRendered: boolean = false;
  private firstFrameFired: boolean = false;
  private completedDispatched: boolean = false;
  private revealTimer: number = -1;
  private pendingSource?: QMediaSource;
  private pendingGeneration: number = 0;
  private disposed: boolean = false;

  constructor(options?: QAvPlayerOptions) {
    this.options = options ?? {};
    this.preferHdr = this.options.preferredHdr !== false;
    this.currentAudioOnly = this.options.audioOnly === true;
  }

  private resolveAudioOnly(source?: QMediaSource): boolean {
    if (source && source.audioOnly !== undefined) {
      return source.audioOnly === true;
    }
    return this.options.audioOnly === true;
  }

  setCallbacks(callbacks: QMediaBackendCallbacks | undefined): void {
    this.callbacks = callbacks;
  }

  private emitSnapshot(): void {
    if (this.disposed) return;
    this.callbacks?.onSnapshot({
      started: this.snapshot.started,
      playing: this.snapshot.playing,
      paused: this.snapshot.paused,
      buffering: this.snapshot.buffering,
      seeking: this.snapshot.seeking,
      completed: this.snapshot.completed,
      positionSec: this.snapshot.positionSec,
      durationSec: this.snapshot.durationSec,
      bufferedSec: this.snapshot.bufferedSec,
      muted: this.snapshot.muted,
      speed: this.snapshot.speed,
      fitMode: this.snapshot.fitMode,
      videoWidth: this.snapshot.videoWidth,
      videoHeight: this.snapshot.videoHeight,
      aspect: this.snapshot.aspect,
      hdrOutput: this.snapshot.hdrOutput,
      hdrSource: this.snapshot.hdrSource,
      hdrTransfer: this.snapshot.hdrTransfer,
      droppedFrames: this.snapshot.droppedFrames,
      decodedFps: this.snapshot.decodedFps,
      audioSampleRate: this.snapshot.audioSampleRate,
      audioChannels: this.snapshot.audioChannels,
      errorCode: this.snapshot.errorCode,
      errorMessage: this.snapshot.errorMessage,
      backendKind: 'avplayer'
    });
  }

  private isPlayableState(): boolean {
    return this.avState === 'prepared' ||
      this.avState === 'playing' ||
      this.avState === 'paused' ||
      this.avState === 'completed';
  }

  private isResetting(): boolean {
    return this.avPendingResets > 0;
  }

  private clearRevealTimer(): void {
    if (this.revealTimer >= 0) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
  }

  private closeFd(fd: number): void {
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch (_) {}
    }
  }

  private closeLocalFd(): void {
    const fd = this.avLocalFd;
    this.avLocalFd = -1;
    this.closeFd(fd);
  }

  private revealFirstFrame(gen: number): void {
    this.clearRevealTimer();
    const wasStarted = this.snapshot.started;
    this.snapshot.started = true;
    this.snapshot.buffering = false;
    this.emitSnapshot();
    if (!wasStarted && !this.firstFrameFired) {
      this.firstFrameFired = true;
      this.callbacks?.onFirstFrame?.(gen);
    }
  }

  private applyScaleType(player: media.AVPlayer): void {
    if (this.currentAudioOnly && !this.surfaceId) return;
    try {
      player.videoScaleType = this.snapshot.fitMode === 'cover'
        ? media.VideoScaleType.VIDEO_SCALE_TYPE_FIT_CROP
        : media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    } catch (_) {
      try {
        player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
      } catch (_e) {}
    }
  }

  private applyMute(player: media.AVPlayer, shouldMute: boolean): void {
    if (!this.isPlayableState()) return;
    try {
      player.setVolume(shouldMute ? 0 : 1);
    } catch (_) {}
    player.setMediaMuted(media.MediaType.MEDIA_TYPE_AUD, shouldMute).catch(() => {});
  }

  private applySpeed(player: media.AVPlayer, speed: number): void {
    if (!this.isPlayableState()) return;
    const clamped = Math.max(0.25, Math.min(4.0, Number.isFinite(speed) ? speed : 1.0));
    try {
      player.setPlaybackRate(clamped);
    } catch (_) {
      try {
        player.setSpeed(mapLegacyAvSpeed(clamped));
      } catch (_e) {}
    }
  }

  private buildPlaybackStrategy(): media.PlaybackStrategy {
    return {
      showFirstFrameOnPrepare: this.currentAudioOnly ? false : (this.options.showFirstFrameOnPrepare !== false),
      preferredHdr: this.currentAudioOnly ? false : this.preferHdr,
      preferredBufferDurationForPlaying: this.options.preferredBufferDurationForPlaying ?? 0.5,
      preferredBufferDuration: this.options.preferredBufferDuration ?? 8,
      keepDecodingOnMute: this.options.keepDecodingOnMute !== false
    };
  }

  private enqueueReset(player: media.AVPlayer): Promise<void> {
    this.clearRevealTimer();
    // Capture fd now and close it ONLY AFTER player.reset() completes to avoid closing an in-use fd://.
    const fdToClose = this.avLocalFd;
    this.avLocalFd = -1;
    this.avPendingResets++;
    this.avActiveGen = 0;
    const run = this.avResetChain.then(async () => {
      if (this.avState === 'released') {
        this.closeFd(fdToClose);
        return;
      }
      try {
        await player.reset();
      } catch (_) {}
      this.avState = 'idle';
      this.inFlightLoad = false;
      this.closeFd(fdToClose);
    }).finally(() => {
      this.avPendingResets = Math.max(0, this.avPendingResets - 1);
    });
    this.avResetChain = run;
    return run;
  }

  private async ensurePlayer(expectedGen: number, expectedOpSeq: number): Promise<media.AVPlayer | undefined> {
    if (this.avPlayer) {
      if (this.avState === 'released') {
        this.avPlayer = undefined;
      } else {
        if (this.avState !== 'idle' || this.isResetting() || this.inFlightLoad) {
          await this.enqueueReset(this.avPlayer);
        }
        if (this.disposed || this.generation !== expectedGen || this.loadOpSeq !== expectedOpSeq) return undefined;
        return this.avPlayer;
      }
    }

    // Wait for any in-flight release() on avResetChain to complete before creating a new AVPlayer
    // so the previous instance has finished detaching from the shared OHNativeWindow surface.
    await this.avResetChain.catch(() => {});
    if (this.disposed || this.generation !== expectedGen || this.loadOpSeq !== expectedOpSeq) {
      return undefined;
    }

    const player = await media.createAVPlayer();
    if (this.disposed || this.generation !== expectedGen || this.loadOpSeq !== expectedOpSeq) {
      player.release().catch(() => {});
      return undefined;
    }
    this.avState = 'idle';
    this.inFlightLoad = false;
    this.avPlayer = player;
    this.bindPlayerEvents(player);
    return player;
  }

  private bindPlayerEvents(player: media.AVPlayer): void {
    player.on('stateChange', (state: string) => {
      this.avState = state;
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      const gen = this.avActiveGen;
      try {
        if (state === 'initialized') {
          if (!this.currentAudioOnly) {
            if (!this.surfaceId) return;
            player.surfaceId = this.surfaceId;
          }
          const strategy = this.buildPlaybackStrategy();
          player.setPlaybackStrategy(strategy).catch(() => {}).finally(() => {
            if (!this.disposed && this.avPlayer === player && !this.isResetting() &&
              this.avActiveGen === gen && this.avState === 'initialized') {
              player.prepare().catch((prepErr: Object) => {
                hilog.warn(DOMAIN, TAG, 'prepare failed: %{public}s', String(prepErr));
              });
            }
          });
        } else if (state === 'prepared') {
          this.applyScaleType(player);
          if (player.duration > 0) {
            this.snapshot.durationSec = player.duration / 1000;
          }
          player.loop = this.loop;
          const shouldMute = this.snapshot.muted || !this.wantsPlay;
          this.applyMute(player, shouldMute);
          this.applySpeed(player, this.snapshot.speed);
          if (this.pendingStartSec > 0.15) {
            try {
              player.seek(Math.round(this.pendingStartSec * 1000), media.SeekMode.SEEK_PREV_SYNC);
            } catch (_) {}
          }
          if (this.wantsPlay) {
            player.play().catch(() => {});
          } else {
            this.revealFirstFrame(gen);
          }
        } else if (state === 'playing') {
          this.snapshot.playing = true;
          this.snapshot.paused = false;
          this.snapshot.buffering = false;
          this.snapshot.completed = false;
          this.snapshot.errorCode = 0;
          this.snapshot.errorMessage = '';
          if (this.currentAudioOnly || this.firstFrameRendered) {
            this.revealFirstFrame(gen);
          } else {
            this.clearRevealTimer();
            this.revealTimer = setTimeout(() => {
              this.revealTimer = -1;
              if (!this.disposed && !this.isResetting() && this.avActiveGen === gen) {
                this.revealFirstFrame(gen);
              }
            }, 120);
            this.emitSnapshot();
          }
        } else if (state === 'paused') {
          this.snapshot.playing = false;
          this.snapshot.paused = true;
          this.emitSnapshot();
        } else if (state === 'completed') {
          if (!this.loop) {
            this.wantsPlay = false;
            this.snapshot.playing = false;
            this.snapshot.paused = true;
            this.snapshot.buffering = false;
            this.snapshot.completed = true;
            this.emitSnapshot();
            if (!this.completedDispatched) {
              this.completedDispatched = true;
              this.callbacks?.onCompleted?.(gen);
            }
          }
        }
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'stateChange(%{public}s) error: %{public}s', state, String(err));
      }
    });

    player.on('startRenderFrame', () => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      this.firstFrameRendered = true;
      this.revealFirstFrame(this.avActiveGen);
    });

    player.on('videoSizeChange', (width: number, height: number) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      if (width > 0 && height > 0) {
        this.snapshot.videoWidth = width;
        this.snapshot.videoHeight = height;
        this.snapshot.aspect = width / height;
        this.emitSnapshot();
      }
    });

    player.on('durationUpdate', (ms: number) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      if (ms > 0) {
        this.snapshot.durationSec = ms / 1000;
        this.emitSnapshot();
      }
    });

    player.on('bufferingUpdate', (infoType: media.BufferingInfoType, value: number) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        if (this.wantsPlay && !this.snapshot.completed) {
          this.snapshot.buffering = true;
          this.emitSnapshot();
        }
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        this.snapshot.buffering = false;
        this.emitSnapshot();
      } else if (infoType === media.BufferingInfoType.CACHED_DURATION && Number.isFinite(value) && value >= 0) {
        this.snapshot.bufferedSec = this.snapshot.positionSec + value / 1000;
      }
    });

    player.on('timeUpdate', (ms: number) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      if (ms >= 0) {
        this.snapshot.positionSec = ms / 1000;
        this.emitSnapshot();
      }
    });

    player.on('audioInterrupt', (info: audio.InterruptEvent) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting()) return;
      if (info.forceType === audio.InterruptForceType.INTERRUPT_FORCE &&
        (info.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
          info.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP)) {
        this.wantsPlay = false;
        this.snapshot.playing = false;
        this.snapshot.paused = true;
        this.emitSnapshot();
        if (this.avState === 'playing') {
          player.pause().catch(() => {});
        }
        this.callbacks?.onAudioInterruptPause?.();
      }
    });

    player.on('error', (err: BusinessError) => {
      if (this.disposed || this.avPlayer !== player || this.isResetting() || this.avActiveGen !== this.generation) {
        return;
      }
      this.avState = 'error';
      const errCode = typeof err?.code === 'number' ? err.code : -1;
      const errMsg = err?.message || String(err || 'AVPlayer error');
      const capturedGen = this.avActiveGen;
      hilog.warn(DOMAIN, TAG, 'error code=%{public}d msg=%{public}s', errCode, errMsg);
      // Defer out of synchronous native callback to avoid re-entrancy crashes on reset/fallback.
      setTimeout(() => {
        if (this.disposed || this.generation !== capturedGen) return;
        this.clearRevealTimer();
        this.snapshot.buffering = false;
        this.snapshot.playing = false;
        this.snapshot.paused = true;
        this.snapshot.errorCode = errCode;
        this.snapshot.errorMessage = errMsg;
        this.emitSnapshot();
        this.callbacks?.onError?.(capturedGen, errCode, errMsg);
      }, 0);
    });
  }

  attachSurface(surfaceId: string, _width: number, _height: number): void {
    this.disposed = false;
    const prev = this.surfaceId;
    this.surfaceId = surfaceId;
    if (!this.currentAudioOnly && prev && prev !== surfaceId && this.avPlayer && !this.isResetting() && surfaceId) {
      try {
        this.avPlayer.surfaceId = surfaceId;
      } catch (_) {}
    }
    if (this.pendingSource && surfaceId) {
      const src = this.pendingSource;
      const gen = this.pendingGeneration;
      this.pendingSource = undefined;
      this.load(src, gen).catch(() => {});
    }
  }

  detachSurface(surfaceId: string): void {
    if (this.disposed) return;
    if (surfaceId && this.surfaceId && this.surfaceId !== surfaceId) return;
    this.surfaceId = '';
    if (this.currentAudioOnly) {
      return;
    }
    this.clearRevealTimer();
    if (this.avPlayer) {
      this.enqueueReset(this.avPlayer).catch(() => {});
    }
  }

  resizeSurface(_width: number, _height: number): void {
    if (this.disposed) return;
    // AVPlayer scales natively into its attached OHNativeWindow surface.
  }

  async load(source: QMediaSource, generation: number): Promise<void> {
    if (!source.url) return;
    this.disposed = false;
    const opSeq = ++this.loadOpSeq;
    this.generation = generation;
    this.currentAudioOnly = this.resolveAudioOnly(source);
    this.pendingStartSec = Math.max(0, source.startPositionSec ?? 0);
    this.loop = source.loop === true;
    this.wantsPlay = source.autoplay !== false;
    this.preferHdr = source.preferHdr !== undefined ? source.preferHdr : (this.options.preferredHdr !== false);
    this.firstFrameRendered = false;
    this.firstFrameFired = false;
    this.completedDispatched = false;
    this.clearRevealTimer();

    this.snapshot.started = false;
    this.snapshot.playing = false;
    this.snapshot.paused = true;
    this.snapshot.buffering = true;
    this.snapshot.seeking = false;
    this.snapshot.completed = false;
    this.snapshot.positionSec = this.pendingStartSec;
    this.snapshot.durationSec = 0;
    this.snapshot.bufferedSec = 0;
    this.snapshot.errorCode = 0;
    this.snapshot.errorMessage = '';
    this.emitSnapshot();

    if (!this.currentAudioOnly && !this.surfaceId) {
      this.pendingSource = source;
      this.pendingGeneration = generation;
      return;
    }
    this.pendingSource = undefined;

    try {
      const player = await this.ensurePlayer(generation, opSeq);
      if (!player || this.disposed || this.generation !== generation || this.loadOpSeq !== opSeq) {
        return;
      }
      if (!this.currentAudioOnly && !this.surfaceId) {
        // Surface was detached while awaiting ensurePlayer(): re-stash so next attachSurface() resumes.
        this.pendingSource = source;
        this.pendingGeneration = generation;
        return;
      }
      this.avActiveGen = generation;
      this.inFlightLoad = true;
      this.closeLocalFd();

      const targetUrl = source.url;
      if (targetUrl.startsWith('/')) {
        const f = fs.openSync(targetUrl, fs.OpenMode.READ_ONLY);
        if (this.disposed || this.generation !== generation || this.loadOpSeq !== opSeq || this.avPlayer !== player) {
          this.closeFd(f.fd);
          return;
        }
        this.avLocalFd = f.fd;
        player.url = `fd://${f.fd}`;
      } else if (source.headers && Object.keys(source.headers).length > 0) {
        try {
          const mediaSource = media.createMediaSourceWithUrl(targetUrl, source.headers);
          const strategy = this.buildPlaybackStrategy();
          await player.setMediaSource(mediaSource, strategy);
        } catch (_) {
          // Fallback to direct url assignment on APIs where setMediaSource rejects custom header shapes.
          if (!this.disposed && this.generation === generation && this.loadOpSeq === opSeq && this.avPlayer === player) {
            player.url = targetUrl;
          }
        }
      } else {
        player.url = targetUrl;
      }
    } catch (err) {
      this.closeLocalFd();
      if (this.disposed || this.generation !== generation || this.loadOpSeq !== opSeq) return;
      const msg = String(err || 'AVPlayer load failed');
      this.snapshot.buffering = false;
      this.snapshot.errorCode = -1;
      this.snapshot.errorMessage = msg;
      this.emitSnapshot();
      this.callbacks?.onError?.(generation, -1, msg);
    }
  }

  setPlaying(playing: boolean): void {
    this.wantsPlay = playing;
    if (!this.avPlayer || this.isResetting()) {
      this.snapshot.playing = playing;
      this.snapshot.paused = !playing;
      this.emitSnapshot();
      return;
    }
    if (playing) {
      this.completedDispatched = false;
      if (this.avState === 'completed') {
        try {
          this.avPlayer.seek(0, media.SeekMode.SEEK_PREV_SYNC);
        } catch (_) {}
      }
      if (this.avState === 'prepared' || this.avState === 'paused' || this.avState === 'completed') {
        this.applyMute(this.avPlayer, this.snapshot.muted);
        this.applySpeed(this.avPlayer, this.snapshot.speed);
        try { this.avPlayer.loop = this.loop; } catch (_) {}
        this.avPlayer.play().catch(() => {});
      } else if (this.avState === 'playing') {
        this.applyMute(this.avPlayer, this.snapshot.muted);
      }
    } else {
      this.applyMute(this.avPlayer, true);
      if (this.avState === 'playing') {
        this.avPlayer.pause().catch(() => {});
      }
    }
    this.snapshot.playing = playing;
    this.snapshot.paused = !playing;
    this.emitSnapshot();
  }

  seek(seconds: number): void {
    const clamped = Math.max(0, Number.isFinite(seconds) ? seconds : 0);
    const bounded = this.snapshot.durationSec > 0 ? Math.min(clamped, this.snapshot.durationSec) : clamped;
    this.snapshot.positionSec = bounded;
    this.snapshot.completed = false;
    this.completedDispatched = false;
    this.emitSnapshot();
    if (!this.avPlayer || this.isResetting()) {
      this.pendingStartSec = bounded;
      return;
    }
    if (this.isPlayableState()) {
      try {
        this.avPlayer.seek(Math.round(bounded * 1000), media.SeekMode.SEEK_PREV_SYNC);
      } catch (_) {}
      if (this.avState === 'completed' && this.wantsPlay) {
        this.avPlayer.play().catch(() => {});
      }
    } else {
      this.pendingStartSec = bounded;
    }
  }

  setSpeed(speed: number): void {
    const clamped = Math.max(0.25, Math.min(4.0, Number.isFinite(speed) ? speed : 1.0));
    this.snapshot.speed = clamped;
    if (this.avPlayer && !this.isResetting()) {
      this.applySpeed(this.avPlayer, clamped);
    }
    this.emitSnapshot();
  }

  setMuted(muted: boolean): void {
    this.snapshot.muted = muted;
    if (this.avPlayer && !this.isResetting()) {
      this.applyMute(this.avPlayer, muted || !this.wantsPlay);
    }
    this.emitSnapshot();
  }

  setLoop(loop: boolean): void {
    this.loop = loop;
    if (this.avPlayer && !this.isResetting() && this.isPlayableState()) {
      try {
        this.avPlayer.loop = loop;
      } catch (_) {}
    }
  }

  setAudioDelay(_delaySec: number): void {
    // HarmonyOS media.AVPlayer does not expose per-stream A/V offset tuning.
  }

  setFitMode(fitMode: QMediaFitMode): void {
    this.snapshot.fitMode = fitMode;
    if (this.avPlayer && !this.isResetting() && this.isPlayableState()) {
      this.applyScaleType(this.avPlayer);
    }
    this.emitSnapshot();
  }

  setVideoOutput(_enabled: boolean): void {
    // Handled natively by HarmonyOS AVPlayer surface lifecycle.
  }

  setStandbyMode(_standby: boolean): void {
    // Not applicable to AVPlayer.
  }

  stopIdle(): void {
    this.stop().catch(() => {});
  }

  /**
   * Synchronously detaches event listeners and queues native AVPlayer release on `avResetChain`
   * while retaining `surfaceId` so a subsequent `load()` can cleanly recreate AVPlayer.
   */
  releaseNativeKeepSurfaceSync(): void {
    this.releaseActivePlayer(false, false).catch(() => {});
    this.snapshot.started = false;
    this.snapshot.playing = false;
    this.snapshot.paused = true;
    this.snapshot.buffering = false;
    this.snapshot.completed = false;
    this.snapshot.errorCode = 0;
    this.snapshot.errorMessage = '';
    this.emitSnapshot();
  }

  async stop(): Promise<void> {
    this.loadOpSeq++;
    this.generation++;
    this.pendingSource = undefined;
    this.wantsPlay = false;
    this.clearRevealTimer();
    this.snapshot.started = false;
    this.snapshot.playing = false;
    this.snapshot.paused = true;
    this.snapshot.buffering = false;
    this.snapshot.completed = false;
    this.emitSnapshot();
    if (this.avPlayer) {
      await this.enqueueReset(this.avPlayer);
    }
  }

  private releaseActivePlayer(clearSurface: boolean, markDisposed: boolean): Promise<void> {
    if (markDisposed) {
      this.disposed = true;
    }
    this.loadOpSeq++;
    this.generation++;
    this.avActiveGen = 0;
    this.pendingSource = undefined;
    this.inFlightLoad = false;
    this.wantsPlay = false;
    this.clearRevealTimer();
    if (clearSurface) {
      this.surfaceId = '';
    }
    const fdToClose = this.avLocalFd;
    this.avLocalFd = -1;
    const player = this.avPlayer;
    this.avPlayer = undefined;
    this.avState = 'released';
    if (!player) {
      return this.avResetChain.catch(() => {}).then(() => {
        this.closeFd(fdToClose);
      });
    }
    try { player.off('stateChange'); } catch (_) {}
    try { player.off('startRenderFrame'); } catch (_) {}
    try { player.off('videoSizeChange'); } catch (_) {}
    try { player.off('durationUpdate'); } catch (_) {}
    try { player.off('bufferingUpdate'); } catch (_) {}
    try { player.off('timeUpdate'); } catch (_) {}
    try { player.off('audioInterrupt'); } catch (_) {}
    try { player.off('error'); } catch (_) {}
    const task = this.avResetChain.catch(() => {}).then(async () => {
      try {
        await player.release();
      } catch (_) {}
      this.closeFd(fdToClose);
    });
    this.avResetChain = task;
    return task;
  }

  async release(): Promise<void> {
    await this.releaseActivePlayer(true, true);
  }
}
