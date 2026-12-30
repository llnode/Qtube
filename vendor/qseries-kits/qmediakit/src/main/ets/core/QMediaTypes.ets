// @qseries/qmediakit — Unified player contract, reactive playback state, and pluggable backend interfaces.
// Designed for HarmonyOS NEXT (API 24–26+) across Q-series video & audio apps
// (Qflix, Qtube, Qwitter, Tiktoq, Qgram, Musique, Qast, Qnews, Qilo, etc.).

export type QMediaBackendKind = 'avplayer' | 'mpv' | 'native';

export type QMediaFitMode = 'contain' | 'cover';

export interface QMediaCapabilities {
  supportsExternalAudio: boolean;
  supportsContinuousSpeed: boolean;
  supportsAudioDelay: boolean;
  supportsDrm: boolean;
  supportsHdrOutput: boolean;
  supportsHotSwap: boolean;
  supportsStandbyMode: boolean;
}

export interface QMediaTrackDescriptor {
  id: string;
  url: string;
  mimeType?: string;
  codec?: string;
  width?: number;
  height?: number;
  bitrateBps?: number;
  language?: string;
  label?: string;
  sidxOffset?: number;
  sidxSize?: number;
  isHdr?: boolean;
  hdrFormat?: string;
}

export interface QMediaSource {
  id: string;
  url: string;
  /** Optional external audio stream URL (e.g. DASH separate audio track for libmpv / native engines). */
  audioUrl?: string;
  /** Fallback muxed remote URL when local preloaded file or DASH stream fails before first frame. */
  fallbackUrl?: string;
  /** Optional HTTP request headers passed to backends that accept custom headers. */
  headers?: Record<string, string>;
  /** When true, skips XComponent surface requirement (unlocks Musique, Qast, Qnews audio playback). */
  audioOnly?: boolean;
  startPositionSec?: number;
  loop?: boolean;
  autoplay?: boolean;
  preferHdr?: boolean;
  isLive?: boolean;
  title?: string;
  artist?: string;
  /** Optional opaque backend payload (e.g. Widevine sidx/track metadata for custom native C++ engines). */
  nativeExtra?: Record<string, Object>;
}

export interface QMediaRefreshedSource {
  url: string;
  audioUrl?: string;
  fallbackUrl?: string;
}

export type QMediaStreamRefresher = (mediaId: string, failedUrl: string) => Promise<QMediaRefreshedSource | null>;

export interface QMediaSnapshot {
  started: boolean;
  playing: boolean;
  paused: boolean;
  buffering: boolean;
  seeking: boolean;
  completed: boolean;
  positionSec: number;
  durationSec: number;
  bufferedSec: number;
  muted: boolean;
  speed: number;
  fitMode: QMediaFitMode;
  videoWidth: number;
  videoHeight: number;
  aspect: number;
  hdrOutput: boolean;
  hdrSource: boolean;
  hdrTransfer: string;
  droppedFrames: number;
  decodedFps: number;
  audioSampleRate: number;
  audioChannels: number;
  errorCode: number;
  errorMessage: string;
  backendKind: QMediaBackendKind;
}

export function createEmptyMediaSnapshot(backendKind: QMediaBackendKind = 'avplayer'): QMediaSnapshot {
  return {
    started: false,
    playing: false,
    paused: true,
    buffering: false,
    seeking: false,
    completed: false,
    positionSec: 0,
    durationSec: 0,
    bufferedSec: 0,
    muted: false,
    speed: 1.0,
    fitMode: 'contain',
    videoWidth: 0,
    videoHeight: 0,
    aspect: 16 / 9,
    hdrOutput: false,
    hdrSource: false,
    hdrTransfer: '',
    droppedFrames: 0,
    decodedFps: 0,
    audioSampleRate: 0,
    audioChannels: 0,
    errorCode: 0,
    errorMessage: '',
    backendKind
  };
}

/**
 * Fine-grained reactive playback state (@ObservedV2) shared across Q-series V2 player UIs.
 * Allows slim scrub bars / overlays to observe position & duration without rebuilding parent containers.
 * V1 UI apps can bind cleanly via QMediaPlayerController.subscribeSnapshot() / getSnapshot().
 */
@ObservedV2
export class QMediaPlaybackState {
  @Trace started: boolean = false;
  @Trace playing: boolean = false;
  @Trace paused: boolean = true;
  @Trace buffering: boolean = false;
  @Trace seeking: boolean = false;
  @Trace completed: boolean = false;
  @Trace positionSec: number = 0;
  @Trace durationSec: number = 0;
  @Trace bufferedSec: number = 0;
  @Trace muted: boolean = false;
  @Trace speed: number = 1.0;
  @Trace fitMode: QMediaFitMode = 'contain';
  @Trace videoWidth: number = 0;
  @Trace videoHeight: number = 0;
  @Trace aspect: number = 16 / 9;
  @Trace hdrOutput: boolean = false;
  @Trace hdrSource: boolean = false;
  @Trace hdrTransfer: string = '';
  @Trace droppedFrames: number = 0;
  @Trace decodedFps: number = 0;
  @Trace audioSampleRate: number = 0;
  @Trace audioChannels: number = 0;
  @Trace errorCode: number = 0;
  @Trace errorMessage: string = '';
  @Trace backendKind: QMediaBackendKind = 'avplayer';

  applySnapshot(snap: QMediaSnapshot): void {
    this.started = snap.started;
    this.playing = snap.playing;
    this.paused = snap.paused;
    this.buffering = snap.buffering;
    this.seeking = snap.seeking;
    this.completed = snap.completed;
    this.positionSec = snap.positionSec;
    this.durationSec = snap.durationSec;
    this.bufferedSec = snap.bufferedSec;
    this.muted = snap.muted;
    this.speed = snap.speed;
    this.fitMode = snap.fitMode;
    this.videoWidth = snap.videoWidth;
    this.videoHeight = snap.videoHeight;
    this.aspect = snap.aspect;
    this.hdrOutput = snap.hdrOutput;
    this.hdrSource = snap.hdrSource;
    this.hdrTransfer = snap.hdrTransfer;
    this.droppedFrames = snap.droppedFrames;
    this.decodedFps = snap.decodedFps;
    this.audioSampleRate = snap.audioSampleRate;
    this.audioChannels = snap.audioChannels;
    this.errorCode = snap.errorCode;
    this.errorMessage = snap.errorMessage;
    this.backendKind = snap.backendKind;
  }

  toSnapshot(): QMediaSnapshot {
    return {
      started: this.started,
      playing: this.playing,
      paused: this.paused,
      buffering: this.buffering,
      seeking: this.seeking,
      completed: this.completed,
      positionSec: this.positionSec,
      durationSec: this.durationSec,
      bufferedSec: this.bufferedSec,
      muted: this.muted,
      speed: this.speed,
      fitMode: this.fitMode,
      videoWidth: this.videoWidth,
      videoHeight: this.videoHeight,
      aspect: this.aspect,
      hdrOutput: this.hdrOutput,
      hdrSource: this.hdrSource,
      hdrTransfer: this.hdrTransfer,
      droppedFrames: this.droppedFrames,
      decodedFps: this.decodedFps,
      audioSampleRate: this.audioSampleRate,
      audioChannels: this.audioChannels,
      errorCode: this.errorCode,
      errorMessage: this.errorMessage,
      backendKind: this.backendKind
    };
  }

  resetForLoad(startSec: number, backendKind: QMediaBackendKind): void {
    this.started = false;
    this.playing = false;
    this.paused = true;
    this.buffering = true;
    this.seeking = false;
    this.completed = false;
    this.positionSec = Math.max(0, Number.isFinite(startSec) ? startSec : 0);
    this.durationSec = 0;
    this.bufferedSec = 0;
    this.hdrOutput = false;
    this.hdrSource = false;
    this.hdrTransfer = '';
    this.droppedFrames = 0;
    this.decodedFps = 0;
    this.errorCode = 0;
    this.errorMessage = '';
    this.backendKind = backendKind;
  }
}

export interface QMediaBackendCallbacks {
  onSnapshot: (snapshot: QMediaSnapshot) => void;
  onFirstFrame?: (generation: number) => void;
  onCompleted?: (generation: number) => void;
  onError?: (generation: number, errorCode: number, message: string) => void;
  onAudioInterruptPause?: () => void;
}

/**
 * Common player backend contract implemented by:
 * - QAvPlayerBackend (built-in HarmonyOS media.AVPlayer, video + audio-only, zero .so overhead)
 * - QMpvBackendAdapter (pluggable adapter over app-bundled libmpv NAPI module)
 * - QNativeEngineAdapter (pluggable adapter over custom native C++ engines like widevine-hmos / Qflix)
 */
export interface IQMediaBackend {
  readonly kind: QMediaBackendKind;
  readonly capabilities: QMediaCapabilities;
  setCallbacks(callbacks: QMediaBackendCallbacks | undefined): void;
  attachSurface(surfaceId: string, width: number, height: number): void;
  detachSurface(surfaceId: string): void;
  resizeSurface(width: number, height: number): void;
  load(source: QMediaSource, generation: number): Promise<void>;
  setPlaying(playing: boolean): void;
  seek(seconds: number): void;
  setSpeed(speed: number): void;
  setMuted(muted: boolean): void;
  setLoop(loop: boolean): void;
  setAudioDelay(delaySec: number): void;
  setFitMode(fitMode: QMediaFitMode): void;
  setVideoOutput(enabled: boolean): void;
  setStandbyMode(standby: boolean): void;
  stopIdle(): void;
  /** Optional synchronous native handle release retaining surfaceId/dimensions (avoids Vulkan swapchain UAF on XComponent unmount). */
  releaseNativeKeepSurfaceSync?(): void;
  stop(): Promise<void>;
  release(): Promise<void>;
}

/**
 * Standard N-API contract matching Q-series libmpv bridges
 * (libqwitter_player.so, libqgram_player.so, libtiktoq_player.so, libqtube_mpv.so).
 */
export interface QMediaMpvSample {
  position: number;
  duration: number;
  started: boolean;
  paused: boolean;
  buffering: boolean;
  completed: boolean;
  droppedFrames?: number;
  decoderDroppedFrames?: number;
  height?: number;
  hdrOutput?: boolean;
  hdrSource?: boolean;
  hdrTransfer?: string;
  aspect?: number;
  error: number;
}

export interface QMediaMpvBridge {
  preloadLibrary?: () => boolean;
  create: (
    url: string,
    surfaceId: string,
    autoplay: boolean,
    startSeconds: number,
    width: number,
    height: number,
    hardwareDecode: boolean,
    muted: boolean,
    loop: boolean,
    shaderCacheDir: string,
    audioUrl?: string,
    hdrEnabled?: boolean
  ) => number;
  load: (
    id: number,
    url: string,
    autoplay: boolean,
    startSeconds: number,
    loop: boolean,
    audioUrl?: string,
    hdrEnabled?: boolean
  ) => boolean;
  poll: (id: number) => QMediaMpvSample;
  setEventCallback?: (id: number, cb: ((sample: QMediaMpvSample) => void) | null) => boolean;
  setStandbyMode?: (id: number, standby: boolean) => boolean;
  stopIdle?: (id: number) => boolean;
  stop?: (id: number) => boolean;
  setPlaying: (id: number, playing: boolean) => boolean;
  setVolume: (id: number, volume: number) => boolean;
  setFillMode?: (id: number, fill: boolean) => boolean;
  setSpeed: (id: number, speed: number) => boolean;
  setLoop?: (id: number, loop: boolean) => boolean;
  setAudioDelay?: (id: number, delaySec: number) => boolean;
  resize: (id: number, width: number, height: number) => boolean;
  setVideoOutput?: (id: number, enabled: boolean) => boolean;
  seek: (id: number, seconds: number) => boolean;
  release: (id: number, syncDetachVo?: boolean) => boolean;
}

/**
 * Standard N-API contract matching custom native C++ engines (e.g. Qflix / widevine-hmos).
 */
export interface QMediaNativeSnapshot {
  started: boolean;
  playing: boolean;
  paused: boolean;
  buffering: boolean;
  seeking: boolean;
  completed: boolean;
  positionSec: number;
  durationSec: number;
  bufferedSec: number;
  videoWidth: number;
  videoHeight: number;
  droppedFrames: number;
  decodedFps: number;
  audioSampleRate: number;
  audioChannels: number;
  errorCode: number;
  errorMessage: string;
}

export interface QMediaNativeEngineBridge {
  createPlayer: (
    source: QMediaSource,
    surfaceId: string,
    surfaceWidth: number,
    surfaceHeight: number,
    muted: boolean,
    audioDelaySec: number
  ) => number;
  setEventCallback?: (playerId: number, cb: (() => void) | null) => void;
  pollPlayer: (playerId: number) => QMediaNativeSnapshot;
  setPlaying: (playerId: number, playing: boolean) => void;
  seek: (playerId: number, positionSec: number) => void;
  setSpeed: (playerId: number, speed: number) => void;
  setMuted: (playerId: number, muted: boolean) => void;
  setAudioDelay: (playerId: number, delaySec: number) => void;
  setSurface: (playerId: number, surfaceId: string, width: number, height: number) => void;
  setVideoFitMode: (playerId: number, cover: boolean) => void;
  destroyPlayer: (playerId: number) => void;
}
