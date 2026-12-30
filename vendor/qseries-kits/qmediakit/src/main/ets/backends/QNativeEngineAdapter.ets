// @qseries/qmediakit — Pluggable adapter bridging custom native C++ media engines
// (such as Qflix's widevine-hmos Widevine CDM + GLES3 + OHAudio engine)
// into QMediaKit's unified IQMediaBackend contract.
// Features TSFN event-driven snapshots + 0 Hz paused polling + generation-scoped EOS.

import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  createEmptyMediaSnapshot,
  IQMediaBackend,
  QMediaBackendCallbacks,
  QMediaBackendKind,
  QMediaCapabilities,
  QMediaFitMode,
  QMediaNativeEngineBridge,
  QMediaNativeSnapshot,
  QMediaSnapshot,
  QMediaSource
} from '../core/QMediaTypes';

const DOMAIN = 0xD010;
const TAG = 'QMediaNative';

export interface QNativeEngineOptions {
  supportsDrm?: boolean;
  supportsHdrOutput?: boolean;
  activePollIntervalMs?: number;
}

export class QNativeEngineAdapter implements IQMediaBackend {
  readonly kind: QMediaBackendKind = 'native';
  readonly capabilities: QMediaCapabilities;

  private readonly bridge: QMediaNativeEngineBridge;
  private readonly activePollIntervalMs: number;
  private callbacks?: QMediaBackendCallbacks;
  private snapshot: QMediaSnapshot = createEmptyMediaSnapshot('native');
  private playerId: number = -1;
  private surfaceId: string = '';
  private surfaceW: number = 1280;
  private surfaceH: number = 720;
  private generation: number = 0;
  private audioDelaySec: number = 0;
  private pollTimer: number = -1;
  private firstFrameDispatched: boolean = false;
  private completedDispatched: boolean = false;
  private pendingSource?: QMediaSource;
  private pendingGeneration: number = 0;
  private disposed: boolean = false;

  constructor(bridge: QMediaNativeEngineBridge, options?: QNativeEngineOptions) {
    this.bridge = bridge;
    this.activePollIntervalMs = options?.activePollIntervalMs ?? 250;
    this.capabilities = {
      supportsExternalAudio: true,
      supportsContinuousSpeed: true,
      supportsAudioDelay: true,
      supportsDrm: options?.supportsDrm !== false,
      supportsHdrOutput: options?.supportsHdrOutput === true,
      supportsHotSwap: false,
      supportsStandbyMode: false
    };
  }

  setCallbacks(callbacks: QMediaBackendCallbacks | undefined): void {
    this.callbacks = callbacks;
  }

  private clearPollTimer(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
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
      backendKind: 'native'
    });
  }

  private scheduleTick(gen: number): void {
    this.clearPollTimer();
    if (this.disposed || this.playerId <= 0 || this.generation !== gen) return;
    // Zero-Hz paused polling: stop polling completely once started and paused without buffering/seeking.
    if (this.snapshot.started && this.snapshot.paused && !this.snapshot.buffering && !this.snapshot.seeking) {
      return;
    }
    this.pollTimer = setTimeout(() => {
      this.pollTimer = -1;
      this.pollAndEmit(gen);
    }, this.activePollIntervalMs);
  }

  private pollAndEmit(gen: number): void {
    if (this.disposed || this.playerId <= 0 || this.generation !== gen) return;
    let raw: QMediaNativeSnapshot;
    try {
      raw = this.bridge.pollPlayer(this.playerId);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'pollPlayer failed: %{public}s', String(err));
      return;
    }

    const wasStarted = this.snapshot.started;
    this.snapshot.started = raw.started;
    this.snapshot.playing = raw.playing;
    this.snapshot.paused = raw.paused;
    this.snapshot.buffering = raw.buffering;
    this.snapshot.seeking = raw.seeking;
    this.snapshot.completed = raw.completed;
    this.snapshot.positionSec = raw.positionSec;
    this.snapshot.durationSec = raw.durationSec;
    this.snapshot.bufferedSec = raw.bufferedSec;
    if (raw.videoWidth > 0 && raw.videoHeight > 0) {
      this.snapshot.videoWidth = raw.videoWidth;
      this.snapshot.videoHeight = raw.videoHeight;
      this.snapshot.aspect = raw.videoWidth / raw.videoHeight;
    }
    this.snapshot.droppedFrames = raw.droppedFrames;
    this.snapshot.decodedFps = raw.decodedFps;
    this.snapshot.audioSampleRate = raw.audioSampleRate;
    this.snapshot.audioChannels = raw.audioChannels;
    this.snapshot.errorCode = raw.errorCode;
    this.snapshot.errorMessage = raw.errorMessage;

    if (!raw.completed) {
      this.completedDispatched = false;
    }

    this.emitSnapshot();

    if (!wasStarted && raw.started && !this.firstFrameDispatched) {
      this.firstFrameDispatched = true;
      this.callbacks?.onFirstFrame?.(gen);
    }

    if (raw.errorCode !== 0) {
      this.clearPollTimer();
      const msg = (raw.errorMessage && raw.errorMessage.trim().length > 0)
        ? raw.errorMessage
        : `Native engine error (${raw.errorCode})`;
      this.snapshot.buffering = false;
      this.snapshot.playing = false;
      this.snapshot.paused = true;
      this.snapshot.errorMessage = msg;
      this.emitSnapshot();
      this.callbacks?.onError?.(gen, raw.errorCode, msg);
      return;
    }

    if (raw.completed && !this.completedDispatched) {
      this.completedDispatched = true;
      this.clearPollTimer();
      this.callbacks?.onCompleted?.(gen);
      return;
    }

    this.scheduleTick(gen);
  }

  private destroyActiveHandle(): void {
    this.clearPollTimer();
    if (this.playerId > 0) {
      const id = this.playerId;
      this.playerId = -1;
      try {
        this.bridge.setEventCallback?.(id, null);
      } catch (_) {}
      try {
        this.bridge.destroyPlayer(id);
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'destroyPlayer failed: %{public}s', String(err));
      }
    }
  }

  attachSurface(surfaceId: string, width: number, height: number): void {
    if (this.disposed) return;
    this.surfaceId = surfaceId;
    if (width > 0 && height > 0) {
      this.surfaceW = Math.round(width);
      this.surfaceH = Math.round(height);
    }
    if (this.playerId > 0) {
      try {
        this.bridge.setSurface(this.playerId, this.surfaceId, this.surfaceW, this.surfaceH);
      } catch (_) {}
    } else if (this.pendingSource && surfaceId) {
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
    if (this.playerId > 0) {
      try {
        this.bridge.setSurface(this.playerId, '0', 0, 0);
      } catch (_) {}
    }
  }

  resizeSurface(width: number, height: number): void {
    if (this.disposed) return;
    const w = Math.round(width);
    const h = Math.round(height);
    if (w <= 0 || h <= 0) return;
    this.surfaceW = w;
    this.surfaceH = h;
    if (this.playerId > 0 && this.surfaceId) {
      try {
        this.bridge.setSurface(this.playerId, this.surfaceId, w, h);
      } catch (_) {}
    }
  }

  async load(source: QMediaSource, generation: number): Promise<void> {
    if (this.disposed || !source.url) return;
    this.generation = generation;
    this.firstFrameDispatched = false;
    this.completedDispatched = false;
    this.destroyActiveHandle();

    const startSec = Math.max(0, source.startPositionSec ?? 0);
    this.snapshot.started = false;
    this.snapshot.playing = source.autoplay !== false;
    this.snapshot.paused = source.autoplay === false;
    this.snapshot.buffering = true;
    this.snapshot.seeking = false;
    this.snapshot.completed = false;
    this.snapshot.positionSec = startSec;
    this.snapshot.durationSec = 0;
    this.snapshot.bufferedSec = 0;
    this.snapshot.errorCode = 0;
    this.snapshot.errorMessage = '';
    this.emitSnapshot();

    if (!this.surfaceId) {
      this.pendingSource = source;
      this.pendingGeneration = generation;
      return;
    }

    try {
      const id = this.bridge.createPlayer(
        source,
        this.surfaceId,
        this.surfaceW,
        this.surfaceH,
        this.snapshot.muted,
        this.audioDelaySec
      );
      if (id <= 0) {
        throw new Error('Native engine createPlayer returned invalid handle');
      }
      this.playerId = id;
      this.bridge.setVideoFitMode(id, this.snapshot.fitMode === 'cover');
      this.bridge.setSpeed(id, this.snapshot.speed);
      this.bridge.setEventCallback?.(id, () => {
        if (!this.disposed && this.playerId === id && this.generation === generation) {
          this.pollAndEmit(generation);
        }
      });
      this.pollAndEmit(generation);
    } catch (err) {
      if (this.disposed || this.generation !== generation) return;
      const msg = String(err || 'Native engine load failed');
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
    this.snapshot.playing = playing;
    this.snapshot.paused = !playing;
    if (playing) {
      this.completedDispatched = false;
    }
    if (this.playerId > 0) {
      try {
        this.bridge.setPlaying(this.playerId, playing);
      } catch (_) {}
      this.pollAndEmit(this.generation);
    } else {
      this.emitSnapshot();
    }
  }

  seek(seconds: number): void {
    const target = Math.max(0, Number.isFinite(seconds) ? seconds : 0);
    this.snapshot.positionSec = target;
    this.snapshot.completed = false;
    this.completedDispatched = false;
    if (this.playerId > 0) {
      try {
        this.bridge.seek(this.playerId, target);
      } catch (_) {}
      this.pollAndEmit(this.generation);
    } else {
      this.emitSnapshot();
    }
  }

  setSpeed(speed: number): void {
    const clamped = Math.max(0.25, Math.min(4.0, Number.isFinite(speed) ? speed : 1.0));
    this.snapshot.speed = clamped;
    if (this.playerId > 0) {
      try {
        this.bridge.setSpeed(this.playerId, clamped);
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setMuted(muted: boolean): void {
    this.snapshot.muted = muted;
    if (this.playerId > 0) {
      try {
        this.bridge.setMuted(this.playerId, muted);
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setLoop(_loop: boolean): void {
    // Long-form native VOD engines typically handle replay/next-episode in controller callbacks.
  }

  setAudioDelay(delaySec: number): void {
    this.audioDelaySec = Number.isFinite(delaySec) ? delaySec : 0;
    if (this.playerId > 0) {
      try {
        this.bridge.setAudioDelay(this.playerId, this.audioDelaySec);
      } catch (_) {}
    }
  }

  setFitMode(fitMode: QMediaFitMode): void {
    this.snapshot.fitMode = fitMode;
    if (this.playerId > 0) {
      try {
        this.bridge.setVideoFitMode(this.playerId, fitMode === 'cover');
      } catch (_) {}
    }
    this.emitSnapshot();
  }

  setVideoOutput(_enabled: boolean): void {
    // Surface detach/attach governs native GLES output directly.
  }

  setStandbyMode(_standby: boolean): void {
    // Not applicable to single-active VOD native engines.
  }

  stopIdle(): void {
    this.stop().catch(() => {});
  }

  releaseNativeKeepSurfaceSync(): void {
    if (this.disposed) return;
    this.generation++;
    this.pendingSource = undefined;
    this.destroyActiveHandle();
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
    this.destroyActiveHandle();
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
    this.destroyActiveHandle();
  }
}
