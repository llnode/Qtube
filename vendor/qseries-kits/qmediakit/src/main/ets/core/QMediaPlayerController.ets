// @qseries/qmediakit — Unified Multi-Backend Player Controller:
// - Orchestrates ordered backend fallback chains (e.g. AVPlayer -> libmpv, libmpv -> AVPlayer, or Native-only)
// - Enforces monotonic load generation so stale async callbacks / EOS / errors never leak across source switches
// - Automatically handles local-file -> remote-URL retry and optional expired-stream refresh before backend fallback
// - Automatically wires Bluetooth/route audio sync delay updates into the active backend
// - Dual V1/V2 UI ergonomics: exposes @ObservedV2 `state` for V2 apps AND `subscribeSnapshot()` / `getSnapshot()` for V1 apps

import {
  IQMediaBackend,
  QMediaBackendCallbacks,
  QMediaBackendKind,
  QMediaFitMode,
  QMediaPlaybackState,
  QMediaRefreshedSource,
  QMediaSnapshot,
  QMediaSource,
  QMediaStreamRefresher
} from './QMediaTypes';

export type QMediaSnapshotListener = (snapshot: QMediaSnapshot) => void;

export interface QMediaControllerEvents {
  onSnapshot?: (snapshot: QMediaSnapshot) => void;
  onFirstFrame?: (source: QMediaSource, backendKind: QMediaBackendKind) => void;
  onCompleted?: (source: QMediaSource) => void;
  onError?: (source: QMediaSource, errorCode: number, message: string) => void;
  onBackendSwitched?: (from: QMediaBackendKind, to: QMediaBackendKind, reason: string) => void;
  onLocalFileEvicted?: (mediaId: string, localPath: string) => void;
  onAudioInterruptPause?: () => void;
}

export interface QMediaAudioDelaySource {
  getEffectiveDelaySec(): number;
  subscribe(listener: (delaySec: number, routeKind: string) => void): void;
  unsubscribe(listener: (delaySec: number, routeKind: string) => void): void;
}

export class QMediaPlayerController {
  readonly state: QMediaPlaybackState = new QMediaPlaybackState();

  private readonly backends: IQMediaBackend[];
  private readonly snapshotListeners: Set<QMediaSnapshotListener> = new Set();
  private readonly triedBackendIndices: Set<number> = new Set();
  private activeBackendIndex: number = 0;
  private opChain: Promise<void> = Promise.resolve();
  private events?: QMediaControllerEvents;
  private streamRefresher?: QMediaStreamRefresher;
  private audioDelaySource?: QMediaAudioDelaySource;

  private generation: number = 0;
  private currentSource?: QMediaSource;
  private retriedRemote: boolean = false;
  private refreshedStreamOnce: boolean = false;
  private refreshInFlight: boolean = false;
  private surfaceId: string = '';
  private surfaceW: number = 0;
  private surfaceH: number = 0;
  private disposed: boolean = false;

  private readonly onAudioDelayChanged = (delaySec: number, _routeKind: string): void => {
    if (this.disposed) return;
    const active = this.getActiveBackend();
    if (active) {
      active.setAudioDelay(delaySec);
    }
  };

  constructor(backends: IQMediaBackend[], events?: QMediaControllerEvents) {
    if (backends.length === 0) {
      throw new Error('QMediaPlayerController requires at least one IQMediaBackend');
    }
    this.backends = backends.slice();
    this.events = events;
    this.state.backendKind = this.backends[0].kind;
    this.bindBackendCallbacks(this.backends[0]);
  }

  getActiveBackend(): IQMediaBackend | undefined {
    if (this.activeBackendIndex < 0 || this.activeBackendIndex >= this.backends.length) {
      return undefined;
    }
    return this.backends[this.activeBackendIndex];
  }

  getCurrentSource(): QMediaSource | undefined {
    return this.currentSource;
  }

  getLoadGeneration(): number {
    return this.generation;
  }

  /**
   * Returns a plain snapshot copy of the current playback state.
   * Designed for ArkUI V1 pages (@State / @Prop) and non-UI services.
   */
  getSnapshot(): QMediaSnapshot {
    return this.state.toSnapshot();
  }

  /**
   * Subscribes to playback state snapshots with an unsubscribe handle.
   * Enables zero-boilerplate binding for ArkUI V1 apps (Qflix, Qtube, Qilo, Qast, Qnews)
   * while V2 apps bind directly to `@ObservedV2 controller.state`.
   */
  subscribeSnapshot(listener: QMediaSnapshotListener): () => void {
    if (this.disposed) {
      return (): void => {};
    }
    this.snapshotListeners.add(listener);
    return (): void => {
      this.snapshotListeners.delete(listener);
    };
  }

  private notifySnapshotListeners(snap: QMediaSnapshot): void {
    if (this.disposed || this.snapshotListeners.size === 0) return;
    this.snapshotListeners.forEach((fn: QMediaSnapshotListener) => {
      try {
        fn(snap);
      } catch (_) {}
    });
  }

  setEvents(events: QMediaControllerEvents | undefined): void {
    this.events = events;
  }

  setStreamRefresher(refresher: QMediaStreamRefresher | undefined): void {
    this.streamRefresher = refresher;
  }

  bindAudioDelaySource(source: QMediaAudioDelaySource | undefined): void {
    if (this.audioDelaySource) {
      this.audioDelaySource.unsubscribe(this.onAudioDelayChanged);
    }
    this.audioDelaySource = source;
    if (source) {
      source.subscribe(this.onAudioDelayChanged);
      const active = this.getActiveBackend();
      if (active) {
        active.setAudioDelay(source.getEffectiveDelaySec());
      }
    }
  }

  private bindBackendCallbacks(backend: IQMediaBackend): void {
    for (let i = 0; i < this.backends.length; i++) {
      if (this.backends[i] !== backend) {
        this.backends[i].setCallbacks(undefined);
      }
    }
    const cbs: QMediaBackendCallbacks = {
      onSnapshot: (snap: QMediaSnapshot) => {
        if (this.disposed || this.getActiveBackend() !== backend) return;
        this.state.applySnapshot(snap);
        const copy = this.state.toSnapshot();
        this.events?.onSnapshot?.(copy);
        this.notifySnapshotListeners(copy);
      },
      onFirstFrame: (gen: number) => {
        if (this.disposed || gen !== this.generation || !this.currentSource) return;
        this.events?.onFirstFrame?.(this.currentSource, backend.kind);
      },
      onCompleted: (gen: number) => {
        if (this.disposed || gen !== this.generation || !this.currentSource) return;
        this.events?.onCompleted?.(this.currentSource);
      },
      onError: (gen: number, errorCode: number, message: string) => {
        if (this.disposed || gen !== this.generation || !this.currentSource) return;
        this.handleBackendError(gen, errorCode, message);
      },
      onAudioInterruptPause: () => {
        if (this.disposed) return;
        this.events?.onAudioInterruptPause?.();
      }
    };
    backend.setCallbacks(cbs);
  }

  attachSurface(surfaceId: string, width: number, height: number): void {
    this.surfaceId = surfaceId;
    if (width > 0 && height > 0) {
      this.surfaceW = Math.round(width);
      this.surfaceH = Math.round(height);
    }
    const active = this.getActiveBackend();
    if (active) {
      active.attachSurface(surfaceId, this.surfaceW, this.surfaceH);
    }
  }

  detachSurface(surfaceId: string): void {
    if (surfaceId && this.surfaceId && this.surfaceId !== surfaceId) return;
    this.surfaceId = '';
    const active = this.getActiveBackend();
    if (active) {
      active.detachSurface(surfaceId);
    }
  }

  resizeSurface(width: number, height: number): void {
    if (width <= 0 || height <= 0) return;
    this.surfaceW = Math.round(width);
    this.surfaceH = Math.round(height);
    const active = this.getActiveBackend();
    if (active) {
      active.resizeSurface(this.surfaceW, this.surfaceH);
    }
  }

  private enqueueOp(op: () => Promise<void>): Promise<void> {
    const next = this.opChain.catch(() => {}).then(op);
    this.opChain = next.catch(() => {});
    return next;
  }

  private selectInitialBackendIndex(source: QMediaSource): number {
    // If source requires external audio (separate DASH audio track), pick the first backend that supports it.
    if (source.audioUrl) {
      for (let i = 0; i < this.backends.length; i++) {
        if (this.backends[i].capabilities.supportsExternalAudio) {
          return i;
        }
      }
    }
    return 0;
  }

  private findNextFallbackBackendIndex(source: QMediaSource): number {
    for (let i = 0; i < this.backends.length; i++) {
      if (this.triedBackendIndices.has(i)) {
        continue;
      }
      if (source.audioUrl && !source.fallbackUrl && !this.backends[i].capabilities.supportsExternalAudio) {
        continue;
      }
      return i;
    }
    return -1;
  }

  load(source: QMediaSource): Promise<void> {
    if (this.disposed || !source.url) return Promise.resolve();
    const gen = ++this.generation;
    this.currentSource = source;
    this.retriedRemote = false;
    this.refreshedStreamOnce = false;
    this.refreshInFlight = false;
    this.triedBackendIndices.clear();

    const targetIndex = this.selectInitialBackendIndex(source);
    return this.enqueueOp(async () => {
      if (this.disposed || gen !== this.generation) return;
      this.triedBackendIndices.add(targetIndex);
      await this.switchToBackend(targetIndex, gen, 'initial');
      if (this.disposed || gen !== this.generation) return;
      await this.loadOnActiveBackend(source, gen);
    });
  }

  private async switchToBackend(targetIndex: number, gen: number, reason: string): Promise<void> {
    if (targetIndex < 0 || targetIndex >= this.backends.length) return;
    const prev = this.getActiveBackend();
    const next = this.backends[targetIndex];
    if (prev && prev !== next) {
      prev.setCallbacks(undefined);
      const releaseAvSurfaceProducer =
        prev.kind === 'avplayer' &&
        next.kind === 'mpv' &&
        this.surfaceId.length > 0;
      if (releaseAvSurfaceProducer) {
        // AVPlayer.reset() retains its BufferQueue producer binding on the OHNativeWindow;
        // call full release() before mpv creates a Vulkan swapchain on the same surfaceId.
        await prev.release().catch(() => {});
      } else {
        await prev.stop().catch(() => {});
      }
      if (this.disposed || gen !== this.generation) return;
      this.activeBackendIndex = targetIndex;
      this.bindBackendCallbacks(next);
      if (this.surfaceId) {
        next.attachSurface(this.surfaceId, this.surfaceW, this.surfaceH);
      }
      this.events?.onBackendSwitched?.(prev.kind, next.kind, reason);
    } else {
      this.activeBackendIndex = targetIndex;
      this.bindBackendCallbacks(next);
    }
    next.setMuted(this.state.muted);
    next.setSpeed(this.state.speed);
    next.setFitMode(this.state.fitMode);
    if (this.audioDelaySource) {
      next.setAudioDelay(this.audioDelaySource.getEffectiveDelaySec());
    }
  }

  private cloneSource(
    src: QMediaSource,
    url: string,
    audioUrl: string | undefined,
    fallbackUrl: string | undefined,
    startPositionSec: number | undefined
  ): QMediaSource {
    return {
      id: src.id,
      url,
      audioUrl,
      fallbackUrl,
      headers: src.headers,
      audioOnly: src.audioOnly,
      startPositionSec,
      loop: src.loop,
      autoplay: src.autoplay,
      preferHdr: src.preferHdr,
      isLive: src.isLive,
      title: src.title,
      artist: src.artist,
      nativeExtra: src.nativeExtra
    };
  }

  private async loadOnActiveBackend(source: QMediaSource, gen: number): Promise<void> {
    const active = this.getActiveBackend();
    if (!active || this.disposed || gen !== this.generation) return;
    this.state.resetForLoad(source.startPositionSec ?? 0, active.kind);
    this.notifySnapshotListeners(this.state.toSnapshot());
    const effectiveSource: QMediaSource = (!active.capabilities.supportsExternalAudio && source.audioUrl && source.fallbackUrl)
      ? this.cloneSource(source, source.fallbackUrl, '', source.fallbackUrl, source.startPositionSec)
      : source;
    await active.load(effectiveSource, gen);
  }

  private handleBackendError(gen: number, errorCode: number, message: string): void {
    const src = this.currentSource;
    if (!src || this.disposed || gen !== this.generation) return;

    // 1. If a preloaded local file or split DASH stream failed before first frame, retry fallback remote muxed URL.
    const canRetryRemote = !this.state.started &&
      !this.retriedRemote &&
      Boolean(src.fallbackUrl) &&
      (src.url.startsWith('/') || Boolean(src.audioUrl)) &&
      src.fallbackUrl !== src.url;

    if (canRetryRemote && src.fallbackUrl) {
      this.retriedRemote = true;
      if (src.url.startsWith('/')) {
        this.events?.onLocalFileEvicted?.(src.id, src.url);
      }
      const retried = this.cloneSource(
        src,
        src.fallbackUrl,
        '',
        src.fallbackUrl,
        Math.max(0, this.state.positionSec)
      );
      this.currentSource = retried;
      this.enqueueOp(async () => {
        if (this.disposed || gen !== this.generation) return;
        await this.loadOnActiveBackend(retried, gen);
      }).catch(() => {});
      return;
    }

    // 2. If a stream refresher is registered (e.g. expiring CDN signed URLs), refresh once before switching backend.
    if (!this.state.started && !this.refreshedStreamOnce && !this.refreshInFlight && this.streamRefresher && src.id) {
      this.refreshedStreamOnce = true;
      this.refreshInFlight = true;
      this.state.buffering = true;
      this.state.errorCode = 0;
      this.state.errorMessage = '';
      this.notifySnapshotListeners(this.state.toSnapshot());
      const resumePos = Math.max(0, this.state.positionSec);
      this.streamRefresher(src.id, src.url)
        .then((fresh: QMediaRefreshedSource | null) => {
          if (this.disposed || gen !== this.generation) return;
          this.refreshInFlight = false;
          if (fresh && fresh.url && fresh.url !== src.url) {
            const refreshed = this.cloneSource(
              src,
              fresh.url,
              fresh.audioUrl ?? '',
              fresh.fallbackUrl ?? fresh.url,
              resumePos
            );
            this.currentSource = refreshed;
            this.enqueueOp(async () => {
              if (this.disposed || gen !== this.generation) return;
              await this.loadOnActiveBackend(refreshed, gen);
            }).catch(() => {});
            return;
          }
          this.tryFallbackBackendOrFail(gen, errorCode, message);
        })
        .catch(() => {
          if (this.disposed || gen !== this.generation) return;
          this.refreshInFlight = false;
          this.tryFallbackBackendOrFail(gen, errorCode, message);
        });
      return;
    }

    // 3. Fall back to the next configured backend (e.g. AVPlayer -> libmpv or libmpv -> AVPlayer).
    this.tryFallbackBackendOrFail(gen, errorCode, message);
  }

  private tryFallbackBackendOrFail(gen: number, errorCode: number, message: string): void {
    const src = this.currentSource;
    if (!src || this.disposed || gen !== this.generation) return;
    const nextIndex = this.findNextFallbackBackendIndex(src);
    if (!this.state.started && nextIndex >= 0) {
      this.triedBackendIndices.add(nextIndex);
      const resumeSource = this.cloneSource(
        src,
        src.url,
        src.audioUrl,
        src.fallbackUrl,
        Math.max(0, this.state.positionSec)
      );
      this.currentSource = resumeSource;
      this.enqueueOp(async () => {
        if (this.disposed || gen !== this.generation) return;
        await this.switchToBackend(nextIndex, gen, `fallback:${errorCode}`);
        if (this.disposed || gen !== this.generation) return;
        await this.loadOnActiveBackend(resumeSource, gen);
      }).catch(() => {
        if (!this.disposed && gen === this.generation) {
          this.events?.onError?.(resumeSource, errorCode, message);
        }
      });
      return;
    }
    this.events?.onError?.(src, errorCode, message);
  }

  togglePlayPause(): void {
    this.setPlaying(!this.state.playing);
  }

  setPlaying(playing: boolean): void {
    const active = this.getActiveBackend();
    if (active) {
      active.setPlaying(playing);
    }
  }

  seek(seconds: number): void {
    const active = this.getActiveBackend();
    if (active) {
      active.seek(seconds);
    }
  }

  setSpeed(speed: number): void {
    const clamped = Math.max(0.25, Math.min(4.0, Number.isFinite(speed) ? speed : 1.0));
    this.state.speed = clamped;
    this.notifySnapshotListeners(this.state.toSnapshot());
    const active = this.getActiveBackend();
    if (active) {
      active.setSpeed(clamped);
    }
  }

  setMuted(muted: boolean): void {
    this.state.muted = muted;
    this.notifySnapshotListeners(this.state.toSnapshot());
    const active = this.getActiveBackend();
    if (active) {
      active.setMuted(muted);
    }
  }

  setLoop(loop: boolean): void {
    const active = this.getActiveBackend();
    if (active) {
      active.setLoop(loop);
    }
  }

  setAudioDelay(delaySec: number): void {
    const active = this.getActiveBackend();
    if (active) {
      active.setAudioDelay(delaySec);
    }
  }

  setFitMode(fitMode: QMediaFitMode): void {
    this.state.fitMode = fitMode;
    this.notifySnapshotListeners(this.state.toSnapshot());
    const active = this.getActiveBackend();
    if (active) {
      active.setFitMode(fitMode);
    }
  }

  setVideoOutput(enabled: boolean): void {
    const active = this.getActiveBackend();
    if (active) {
      active.setVideoOutput(enabled);
    }
  }

  setStandbyMode(standby: boolean): void {
    const active = this.getActiveBackend();
    if (active) {
      active.setStandbyMode(standby);
    }
  }

  stopIdle(): void {
    this.generation++;
    this.refreshInFlight = false;
    const active = this.getActiveBackend();
    if (active) {
      active.stopIdle();
    }
  }

  /**
   * Synchronously releases native playback handles while retaining `surfaceId`/`surfaceW`/`surfaceH`
   * and bypassing `opChain`. Prevents Vulkan swapchain UAF SIGSEGV when an `XComponent` unmounts
   * synchronously while async controller operations are queued.
   */
  releaseNativeKeepSurfaceSync(): void {
    if (this.disposed) return;
    this.generation++;
    this.refreshInFlight = false;
    this.currentSource = undefined;
    this.retriedRemote = false;
    this.refreshedStreamOnce = false;
    this.triedBackendIndices.clear();
    const active = this.getActiveBackend();
    for (let i = 0; i < this.backends.length; i++) {
      const backend = this.backends[i];
      if (backend.releaseNativeKeepSurfaceSync !== undefined) {
        try {
          backend.releaseNativeKeepSurfaceSync();
        } catch (_) {}
      } else if (backend === active) {
        try {
          backend.stopIdle();
        } catch (_) {}
      }
    }
    const needsStateSync =
      this.state.started ||
      this.state.playing ||
      !this.state.paused ||
      this.state.buffering ||
      this.state.completed ||
      this.state.errorCode !== 0 ||
      this.state.errorMessage.length > 0;
    if (needsStateSync) {
      this.state.started = false;
      this.state.playing = false;
      this.state.paused = true;
      this.state.buffering = false;
      this.state.completed = false;
      this.state.errorCode = 0;
      this.state.errorMessage = '';
      const copy = this.state.toSnapshot();
      this.events?.onSnapshot?.(copy);
      this.notifySnapshotListeners(copy);
    }
  }

  stop(): Promise<void> {
    this.generation++;
    this.refreshInFlight = false;
    this.currentSource = undefined;
    return this.enqueueOp(async () => {
      if (this.disposed) return;
      const active = this.getActiveBackend();
      if (active) {
        await active.stop();
      }
    });
  }

  release(): Promise<void> {
    this.disposed = true;
    this.generation++;
    this.refreshInFlight = false;
    this.currentSource = undefined;
    this.snapshotListeners.clear();
    if (this.audioDelaySource) {
      this.audioDelaySource.unsubscribe(this.onAudioDelayChanged);
      this.audioDelaySource = undefined;
    }
    return this.enqueueOp(async () => {
      for (let i = 0; i < this.backends.length; i++) {
        this.backends[i].setCallbacks(undefined);
        await this.backends[i].release().catch(() => {});
      }
    });
  }
}
