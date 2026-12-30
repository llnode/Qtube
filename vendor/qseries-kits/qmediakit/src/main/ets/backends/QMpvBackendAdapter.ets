// @qseries/qmediakit — Pluggable adapter bridging any Q-series libmpv N-API module
// (libqwitter_player.so, libqgram_player.so, libtiktoq_player.so, libqtube_mpv.so)
// into QMediaKit's unified IQMediaBackend contract without forcing libmpv.so into the HAR.

import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  createEmptyMediaSnapshot,
  IQMediaBackend,
  QMediaBackendCallbacks,
  QMediaBackendKind,
  QMediaCapabilities,
  QMediaFitMode,
  QMediaMpvBridge,
  QMediaMpvSample,
  QMediaSnapshot,
  QMediaSource
} from '../core/QMediaTypes';

const DOMAIN = 0xD010;
const TAG = 'QMediaMpv';

export interface QMpvBackendOptions {
  shaderCacheDir?: string;
  hardwareDecode?: boolean;
  stallTimeoutMs?: number;
}

export class QMpvBackendAdapter implements IQMediaBackend {
  readonly kind: QMediaBackendKind = 'mpv';
  readonly capabilities: QMediaCapabilities = {
    supportsExternalAudio: true,
    supportsContinuousSpeed: true,
    supportsAudioDelay: true,
    supportsDrm: false,
    supportsHdrOutput: true,
    supportsHotSwap: true,
    supportsStandbyMode: true
  };

  private readonly bridge: QMediaMpvBridge;
  private readonly hardwareDecode: boolean;
  private readonly stallTimeoutMs: number;
  private shaderCacheDir: string;
  private callbacks?: QMediaBackendCallbacks;
  private snapshot: QMediaSnapshot = createEmptyMediaSnapshot('mpv');
  private mpvId: number = 0;
  private surfaceId: string = '';
  private surfaceW: number = 1080;
  private surfaceH: number = 1920;
  private generation: number = 0;
  private wantsPlay: boolean = false;
  private loop: boolean = false;
  private audioDelaySec: number = 0;
  private videoOutputEnabled: boolean = true;
  private eventDrivenAttached: boolean = false;
  private pollTimer: number = -1;
  private stallTimer: number = -1;
  private unstartedPollTicks: number = 0;
  private loadStartedAtMs: number = 0;
  private completedDispatched: boolean = false;
  private firstFrameDispatched: boolean = false;
  private pendingSource?: QMediaSource;
  private pendingGeneration: number = 0;
  private lastSource?: QMediaSource;
  private disposed: boolean = false;

  constructor(bridge: QMediaMpvBridge, options?: QMpvBackendOptions) {
    this.bridge = bridge;
    this.shaderCacheDir = options?.shaderCacheDir ?? '';
    this.hardwareDecode = options?.hardwareDecode !== false;
    this.stallTimeoutMs = options?.stallTimeoutMs ?? 12000;
  }

  setCallbacks(callbacks: QMediaBackendCallbacks | undefined): void {
    this.callbacks = callbacks;
  }

  setShaderCacheDir(dir: string): void {
    this.shaderCacheDir = dir;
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
      backendKind: 'mpv'
    });
  }

  private clearTimers(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.stallTimer >= 0) {
      clearTimeout(this.stallTimer);
      this.stallTimer = -1;
    }
  }

  private armStallWatchdog(gen: number): void {
    if (this.stallTimer >= 0) {
      clearTimeout(this.stallTimer);
      this.stallTimer = -1;
    }
    if (this.disposed || this.mpvId <= 0 || !this.wantsPlay || this.snapshot.started) return;
    this.stallTimer = setTimeout(() => {
      this.stallTimer = -1;
      if (!this.disposed && this.generation === gen && this.mpvId > 0 && this.wantsPlay && !this.snapshot.started) {
        this.pollOnce(gen);
      }
    }, this.stallTimeoutMs + 200);
  }

  private attachEventCallback(gen: number): boolean {
    if (this.mpvId <= 0 || !this.bridge.setEventCallback) return false;
    try {
      const ok = this.bridge.setEventCallback(this.mpvId, (sample: QMediaMpvSample) => {
        if (this.disposed || this.mpvId <= 0 || this.generation !== gen) return;
        this.applySample(sample, gen);
      });
      this.eventDrivenAttached = Boolean(ok);
      return this.eventDrivenAttached;
    } catch (_) {
      this.eventDrivenAttached = false;
      return false;
    }
  }

  private schedulePoll(gen: number, delayOverride?: number): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.disposed || this.mpvId <= 0 || this.generation !== gen) return;
    let delay = 120;
    if (delayOverride !== undefined) {
      delay = delayOverride;
    } else if (!this.snapshot.started) {
      delay = this.unstartedPollTicks < 40 ? 25 : (this.unstartedPollTicks < 75 ? 160 : 400);
    } else if (!this.wantsPlay && this.snapshot.paused) {
      delay = 1500;
    } else if (this.snapshot.durationSec > 0 && (this.snapshot.durationSec - this.snapshot.positionSec) <= 1.25) {
      delay = 50;
    }
    this.pollTimer = setTimeout(() => {
      this.pollTimer = -1;
      this.pollOnce(gen);
    }, delay);
  }

  private pollOnce(gen: number): void {
    if (this.disposed || this.mpvId <= 0 || this.generation !== gen) return;
    try {
      const sample = this.bridge.poll(this.mpvId);
      if (sample) {
        this.applySample(sample, gen);
      } else if (!this.eventDrivenAttached) {
        this.schedulePoll(gen, 200);
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'mpv poll error: %{public}s', String(err));
      this.snapshot.buffering = false;
      this.snapshot.errorCode = -1;
      this.snapshot.errorMessage = String(err || 'mpv poll failed');
      this.emitSnapshot();
      this.callbacks?.onError?.(gen, -1, this.snapshot.errorMessage);
    }
  }

  private isNaturalCompletion(): boolean {
    if (!this.snapshot.started) return false;
    if (this.snapshot.durationSec <= 0) return this.snapshot.positionSec >= 1.0;
    if (this.snapshot.durationSec <= 3.0) return this.snapshot.positionSec >= 0.3;
    return this.snapshot.positionSec >= Math.max(0.8, this.snapshot.durationSec - 2.5);
  }

  private applySample(sample: QMediaMpvSample, gen: number): void {
    if (this.disposed || this.generation !== gen) return;
    const wasStarted = this.snapshot.started;
    if (sample.started) {
      this.snapshot.started = true;
      this.unstartedPollTicks = 0;
      this.loadStartedAtMs = 0;
      if (this.stallTimer >= 0) {
        clearTimeout(this.stallTimer);
        this.stallTimer = -1;
      }
    } else {
      this.unstartedPollTicks++;
    }
    this.snapshot.paused = sample.paused;
    this.snapshot.playing = !sample.paused;
    this.snapshot.buffering = sample.buffering && !sample.paused;
    if (Number.isFinite(sample.position) && sample.position >= 0) {
      this.snapshot.positionSec = sample.position;
    }
    if (Number.isFinite(sample.duration) && sample.duration > 0) {
      this.snapshot.durationSec = sample.duration;
    }
    if (sample.aspect !== undefined && sample.aspect > 0.1) {
      this.snapshot.aspect = sample.aspect;
    }
    if (sample.height !== undefined && sample.height > 0) {
      this.snapshot.videoHeight = sample.height;
      this.snapshot.videoWidth = Math.round(sample.height * this.snapshot.aspect);
    }
    this.snapshot.hdrOutput = Boolean(sample.hdrOutput);
    this.snapshot.hdrSource = Boolean(sample.hdrSource);
    if (sample.hdrTransfer) {
      this.snapshot.hdrTransfer = sample.hdrTransfer;
    }
    if (sample.droppedFrames !== undefined && Number.isFinite(sample.droppedFrames)) {
      this.snapshot.droppedFrames = sample.droppedFrames;
    }

    const stalledColdStart =
      this.wantsPlay &&
      !this.snapshot.started &&
      this.snapshot.errorCode === 0 &&
      this.loadStartedAtMs > 0 &&
      Date.now() - this.loadStartedAtMs > this.stallTimeoutMs;

    const effectiveError = sample.error < 0 ? sample.error : (stalledColdStart ? -28 : 0);
    if (effectiveError < 0) {
      this.clearTimers();
      this.snapshot.buffering = false;
      this.snapshot.playing = false;
      this.snapshot.paused = true;
      this.snapshot.errorCode = effectiveError;
      this.snapshot.errorMessage = stalledColdStart ? 'mpv load timeout' : `mpv error (${effectiveError})`;
      this.emitSnapshot();
      this.callbacks?.onError?.(gen, effectiveError, this.snapshot.errorMessage);
      return;
    }

    this.emitSnapshot();
    if (!wasStarted && this.snapshot.started && !this.firstFrameDispatched) {
      this.firstFrameDispatched = true;
      this.callbacks?.onFirstFrame?.(gen);
    }
    if (sample.completed && this.wantsPlay && !this.loop && !this.completedDispatched && this.isNaturalCompletion()) {
      this.completedDispatched = true;
      this.wantsPlay = false;
      this.snapshot.completed = true;
      this.snapshot.playing = false;
      this.snapshot.paused = true;
      this.emitSnapshot();
      this.callbacks?.onCompleted?.(gen);
      return;
    }
    if (!this.eventDrivenAttached) {
      this.schedulePoll(gen);
    }
  }

  private safeReleaseMpv(syncDetachVo: boolean): void {
    this.clearTimers();
    this.eventDrivenAttached = false;
    if (this.mpvId > 0) {
      const id = this.mpvId;
      this.mpvId = 0;
      try {
        this.bridge.setEventCallback?.(id, null);
      } catch (_) {}
      try {
        this.bridge.release(id, syncDetachVo);
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'mpv release failed: %{public}s', String(err));
      }
    }
  }

  attachSurface(surfaceId: string, width: number, height: number): void {
    if (this.disposed) return;
    const prev = this.surfaceId;
    this.surfaceId = surfaceId;
    if (width > 0 && height > 0) {
      this.surfaceW = Math.round(width);
      this.surfaceH = Math.round(height);
    }
    if (prev && prev !== surfaceId && this.mpvId > 0) {
      const resume = this.lastSource;
      const resumePos = this.snapshot.positionSec;
      this.safeReleaseMpv(true);
      if (resume) {
        const rebound: QMediaSource = {
          id: resume.id,
          url: resume.url,
          audioUrl: resume.audioUrl,
          fallbackUrl: resume.fallbackUrl,
          headers: resume.headers,
          audioOnly: resume.audioOnly,
          startPositionSec: resumePos,
          loop: this.loop,
          autoplay: this.wantsPlay,
          preferHdr: resume.preferHdr,
          isLive: resume.isLive,
          title: resume.title,
          artist: resume.artist,
          nativeExtra: resume.nativeExtra
        };
        this.load(rebound, this.generation).catch(() => {});
        return;
      }
    } else if (this.mpvId > 0) {
      try {
        this.bridge.resize(this.mpvId, this.surfaceW, this.surfaceH);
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
    // Synchronously detach vo=null before OHNativeWindow destruction to prevent Vulkan swapchain UAF.
    this.safeReleaseMpv(true);
  }

  resizeSurface(width: number, height: number): void {
    if (this.disposed) return;
    const w = Math.round(width);
    const h = Math.round(height);
    if (w <= 0 || h <= 0) return;
    this.surfaceW = w;
    this.surfaceH = h;
    if (this.mpvId > 0) {
      try {
        this.bridge.resize(this.mpvId, w, h);
      } catch (_) {}
    }
  }

  async load(source: QMediaSource, generation: number): Promise<void> {
    if (this.disposed || !source.url) return;
    this.generation = generation;
    this.lastSource = source;
    this.loop = source.loop === true;
    this.wantsPlay = source.autoplay !== false;
    this.unstartedPollTicks = 0;
    this.completedDispatched = false;
    this.firstFrameDispatched = false;
    this.loadStartedAtMs = Date.now();
    this.clearTimers();

    const startSec = Math.max(0, source.startPositionSec ?? 0);
    this.snapshot.started = false;
    this.snapshot.playing = this.wantsPlay;
    this.snapshot.paused = !this.wantsPlay;
    this.snapshot.buffering = true;
    this.snapshot.completed = false;
    this.snapshot.positionSec = startSec;
    this.snapshot.durationSec = 0;
    this.snapshot.errorCode = 0;
    this.snapshot.errorMessage = '';
    this.emitSnapshot();

    if (!this.surfaceId) {
      this.pendingSource = source;
      this.pendingGeneration = generation;
      return;
    }

    if (this.shaderCacheDir) {
      try {
        fs.mkdirSync(this.shaderCacheDir, true);
      } catch (_) {}
    }

    const audioUrl = source.audioUrl ?? '';
    const hdrEnabled = source.preferHdr !== false;
    const shouldMute = this.snapshot.muted || !this.wantsPlay;

    try {
      if (this.mpvId > 0) {
        this.bridge.setVolume(this.mpvId, shouldMute ? 0 : 100);
        const loaded = this.bridge.load(
          this.mpvId,
          source.url,
          this.wantsPlay,
          startSec,
          this.loop,
          audioUrl,
          hdrEnabled
        );
        if (loaded) {
          this.bridge.setFillMode?.(this.mpvId, this.snapshot.fitMode === 'cover');
          this.bridge.setSpeed(this.mpvId, this.snapshot.speed);
          this.bridge.setAudioDelay?.(this.mpvId, this.audioDelaySec);
          this.bridge.setVideoOutput?.(this.mpvId, this.videoOutputEnabled);
          // Always re-bind event callback on hot-swap so closure captures the new `generation`!
          if (this.attachEventCallback(generation)) {
            this.armStallWatchdog(generation);
          } else {
            this.schedulePoll(generation, 25);
          }
          return;
        }
        this.safeReleaseMpv(true);
      }

      const id = this.bridge.create(
        source.url,
        this.surfaceId,
        this.wantsPlay,
        startSec,
        this.surfaceW,
        this.surfaceH,
        this.hardwareDecode,
        shouldMute,
        this.loop,
        this.shaderCacheDir,
        audioUrl,
        hdrEnabled
      );
      if (id <= 0) {
        throw new Error('libmpv create returned invalid handle');
      }
      this.mpvId = id;
      this.bridge.setFillMode?.(id, this.snapshot.fitMode === 'cover');
      this.bridge.setSpeed(id, this.snapshot.speed);
      this.bridge.setAudioDelay?.(id, this.audioDelaySec);
      if (!this.videoOutputEnabled) {
        this.bridge.setVideoOutput?.(id, false);
      }
      if (this.attachEventCallback(generation)) {
        this.armStallWatchdog(generation);
      } else {
        this.schedulePoll(generation, 25);
      }
    } catch (err) {
      if (this.disposed || this.generation !== generation) return;
      const msg = String(err || 'libmpv load failed');
      this.snapshot.buffering = false;
      this.snapshot.playing = false;
      this.snapshot.paused = true;
      this.snapshot.errorCode = -1;
      this.snapshot.errorMessage = msg;
      this.emitSnapshot();
      this.callbacks?.onError?.(generation, -1, msg);
    }
  }

  setPlaying(playing: boolean): void {
    this.wantsPlay = playing;
    this.snapshot.playing = playing;
    this.snapshot.paused = !playing;
    if (playing) {
      this.completedDispatched = false;
      if (!this.snapshot.started) {
        this.loadStartedAtMs = Date.now();
      }
    }
    if (this.mpvId > 0) {
      try {
        this.bridge.setVolume(this.mpvId, (this.snapshot.muted || !playing) ? 0 : 100);
        this.bridge.setPlaying(this.mpvId, playing);
      } catch (_) {}
      if (this.eventDrivenAttached) {
        if (playing && !this.snapshot.started) {
          this.armStallWatchdog(this.generation);
        } else if (!playing && this.stallTimer >= 0) {
          clearTimeout(this.stallTimer);
          this.stallTimer = -1;
        }
      } else {
        this.schedulePoll(this.generation, playing ? 35 : 300);
      }
    }
    this.emitSnapshot();
  }

  seek(seconds: number): void {
    const target = Math.max(0, Number.isFinite(seconds) ? seconds : 0);
    this.snapshot.positionSec = target;
    this.snapshot.completed = false;
    this.completedDispatched = false;
    if (this.mpvId > 0) {
      try {
        this.bridge.seek(this.mpvId, target);
      } catch (_) {}
      if (!this.eventDrivenAttached) {
        this.schedulePoll(this.generation, 40);
      }
    }
    this.emitSnapshot();
  }

  setSpeed(speed: number): void {
    const clamped = Math.max(0.25, Math.min(4.0, Number.isFinite(speed) ? speed : 1.0));
    this.snapshot.speed = clamped;
    if (this.mpvId > 0) {
      try {
        this.bridge.setSpeed(this.mpvId, clamped);
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setMuted(muted: boolean): void {
    this.snapshot.muted = muted;
    if (this.mpvId > 0) {
      try {
        this.bridge.setVolume(this.mpvId, (muted || !this.wantsPlay) ? 0 : 100);
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setLoop(loop: boolean): void {
    this.loop = loop;
    if (this.mpvId > 0) {
      try {
        this.bridge.setLoop?.(this.mpvId, loop);
      } catch (_) {}
    }
  }

  setAudioDelay(delaySec: number): void {
    this.audioDelaySec = Number.isFinite(delaySec) ? delaySec : 0;
    if (this.mpvId > 0) {
      try {
        this.bridge.setAudioDelay?.(this.mpvId, this.audioDelaySec);
      } catch (_) {}
    }
  }

  setFitMode(fitMode: QMediaFitMode): void {
    this.snapshot.fitMode = fitMode;
    if (this.mpvId > 0) {
      try {
        this.bridge.setFillMode?.(this.mpvId, fitMode === 'cover');
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setVideoOutput(enabled: boolean): void {
    if (this.videoOutputEnabled === enabled) return;
    this.videoOutputEnabled = enabled;
    if (this.mpvId > 0) {
      try {
        this.bridge.setVideoOutput?.(this.mpvId, enabled);
        if (enabled && this.snapshot.started && this.snapshot.positionSec > 0.05) {
          this.bridge.seek(this.mpvId, Math.max(0, this.snapshot.positionSec));
        }
      } catch (_) {}
      if (!this.eventDrivenAttached) {
        this.schedulePoll(this.generation, enabled ? 50 : 250);
      }
    }
  }

  setStandbyMode(standby: boolean): void {
    if (this.mpvId > 0) {
      try {
        this.bridge.setStandbyMode?.(this.mpvId, standby);
      } catch (_) {}
    }
  }

  stopIdle(): void {
    this.generation++;
    this.clearTimers();
    this.wantsPlay = false;
    this.pendingSource = undefined;
    if (this.mpvId > 0) {
      try {
        if (this.bridge.stopIdle) {
          this.bridge.stopIdle(this.mpvId);
        } else if (this.bridge.stop) {
          this.bridge.stop(this.mpvId);
        } else {
          this.safeReleaseMpv(true);
        }
      } catch (_) {}
    }
    this.snapshot.started = false;
    this.snapshot.playing = false;
    this.snapshot.paused = true;
    this.snapshot.buffering = false;
    this.emitSnapshot();
  }

  /**
   * Synchronously detaches `vo=null` and releases the underlying libmpv native handle
   * while retaining `surfaceId`, `surfaceW`, and `surfaceH`, preventing Vulkan swapchain
   * use-after-free SIGSEGV when an `XComponent` unmounts synchronously.
   */
  releaseNativeKeepSurfaceSync(): void {
    if (this.disposed) return;
    this.generation++;
    this.pendingSource = undefined;
    this.lastSource = undefined;
    this.wantsPlay = false;
    this.loadStartedAtMs = 0;
    this.unstartedPollTicks = 0;
    this.completedDispatched = false;
    this.firstFrameDispatched = false;
    this.safeReleaseMpv(true);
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
    this.generation++;
    this.pendingSource = undefined;
    this.wantsPlay = false;
    this.safeReleaseMpv(true);
    this.snapshot.started = false;
    this.snapshot.playing = false;
    this.snapshot.paused = true;
    this.snapshot.buffering = false;
    this.emitSnapshot();
  }

  async release(): Promise<void> {
    this.disposed = true;
    this.generation++;
    this.pendingSource = undefined;
    this.safeReleaseMpv(true);
  }
}
