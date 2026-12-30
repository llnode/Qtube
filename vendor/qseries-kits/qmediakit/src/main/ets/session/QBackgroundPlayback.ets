// @qseries/qmediakit — Unified Video & Audio Background Playback, AVSession & AudioSession Controller.
// Single source of truth for Q-series video & audio apps (Qtube, Qflix, Tiktoq, Qgram, Musique, Qast, Qnews).
//
// Hard-won HarmonyOS guarantees preserved verbatim:
// - Seamless claimHandoff() between media items without tearing down AudioSession / continuous task
// - 120 s focus-hold retention during phone calls so HINT_RESUME resumes background audio cleanly
// - Debounced setAVMetadata coalescing + immediate text metadata push prior to async cover decode
// - Positive speed invariant in PLAYBACK_STATE_PAUSE (required by AVPlaybackState::IsValid)
// - Parallel continuous-task + AVSession startup and error 9800005 already-active tolerance
// - Audio-app controls: optional fastForward, rewind, toggleFavorite + isFavorite state propagation
// - SSRF-safe async 256x256 PixelMap cover art loader (isValidPublicHttpsUrl + per-hop resolveRedirectUrl
//   + isValidImageMagic from @qseries/qnetworkkit); NEVER assigns `mediaImage: undefined` (avoids NAPI 401)

import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo, runningLock } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  getHeaderCaseInsensitive,
  isValidImageMagic,
  isValidPublicHttpsUrl,
  normalizeHeaders,
  resolveRedirectUrl
} from '@qseries/qnetworkkit';

const DOMAIN = 0xD010;
const PAUSE_TASK_GRACE_MS = 5000;
const PAUSE_AUDIO_SESSION_GRACE_MS = 1200;
const CLOSE_SESSION_GRACE_MS = 4500;
const CLOSE_TASK_GRACE_MS = 5000;
const HANDOFF_PRESERVE_MAX_MS = 15000;
const LIVE_DURATION_METADATA_STEP_MS = 15000;
const MAX_COVER_BYTES = 4 * 1024 * 1024;
const MAX_COVER_REDIRECTS = 3;
const COVER_PIXELMAP_SIZE = 256;
const WAKE_LOCK_WATCHDOG_MS = 60000;

/**
 * Explicit AVSession playback state override for audio players that distinguish
 * buffering/warming (`'prepare'`) and empty-queue idle (`'idle'`) from `'play'` / `'pause'`.
 * Never emits `PLAYBACK_STATE_BUFFERING` (rejected on HarmonyOS 7) and always maintains
 * `speed > 0` per OpenHarmony `AVPlaybackState::IsValid()`.
 */
export type QBackgroundPlaybackStateKind = 'idle' | 'prepare' | 'play' | 'pause';

export interface QBackgroundPlaybackUpdateOptions {
  /** Keep AudioSession & continuous task alive across brief track transitions (default `false`). */
  preserveAudioSession?: boolean;
  /** Report `PLAYBACK_STATE_PREPARE` during buffering/warming while maintaining `speed > 0`. */
  isBuffering?: boolean;
  /** Explicit state override (`'idle' | 'prepare' | 'play' | 'pause'`); takes precedence over `isBuffering` & `playing`. */
  playbackStateOverride?: QBackgroundPlaybackStateKind;
}

export interface QBackgroundPlaybackConfig {
  /** Display app name fallback when media title is empty (e.g. 'Qflix', 'Qtube', 'Musique', 'Qast'). */
  appName: string;
  /** AVSession tag string (defaults to appName). */
  sessionTag?: string;
  /** Session media kind ('video' or 'audio', default 'video'). */
  sessionType?: avSession.AVSessionType;
  /** AudioSession concurrency mode (defaults to CONCURRENCY_DEFAULT; e.g. Qilo may pass CONCURRENCY_PAUSE_OTHERS). */
  concurrencyMode?: audio.AudioConcurrencyMode;
  /** Launch UIAbility name for WantAgent (default 'EntryAbility'). */
  abilityName?: string;
  /** AppStorage boolean key tracking active background playback (e.g. 'qflixPlaybackActive'). */
  playbackActiveStorageKey?: string;
  /** AppStorage key pinning the live AVSession against GC. */
  sessionPinStorageKey?: string;
  /** Hilog tag (default 'QMediaBgPlay'). */
  logTag?: string;
  /** Optional custom HTTP headers merged into remote cover artwork fetches (e.g. User-Agent, Referer). */
  coverHeaders?: Record<string, string>;
  /** Optional debounce delay in ms before fetching remote cover artwork (0 or unset = immediate). */
  coverDebounceMs?: number;
  /**
   * Opt-in `RunningLockType.BACKGROUND` CPU wake lock + 60s refresh watchdog + `continuousTaskCancel`
   * auto-recovery for screen-off software audio decoding (default `false` so existing apps require
   * zero extra `ohos.permission.RUNNING_LOCK` permission).
   */
  holdCpuWakeLock?: boolean;
}

export interface QBackgroundPlaybackHandlers {
  control: (playing: boolean) => void;
  onStop?: () => void;
  seekTo?: (seconds: number) => void;
  nextHandler?: () => void;
  previousHandler?: () => void;
  fastForwardHandler?: () => void;
  rewindHandler?: () => void;
  toggleFavoriteHandler?: (assetId: string) => void;
}

export interface QMediaPresentation {
  title: string;
  artist?: string;
  album?: string;
  previousAssetId?: string;
  nextAssetId?: string;
  /** Direct in-memory PixelMap artwork, or a remote HTTPS URL string (decoded safely to 256x256 PixelMap). */
  artwork?: image.PixelMap | string;
  /** Remote HTTPS cover artwork URL decoded via SSRF-safe 256x256 PixelMap pipeline. */
  artworkUrl?: string;
  /** Optional favorite state propagated to AVPlaybackState.isFavorite when set. */
  isFavorite?: boolean;
}

function isAllowedCoverContentType(contentType: string): boolean {
  const ct = (contentType || '').split(';')[0].trim().toLowerCase();
  return ct === 'image/jpeg' || ct === 'image/jpg' || ct === 'image/png' ||
    ct === 'image/webp' || ct === 'image/gif';
}

export class QBackgroundPlayback {
  private static appName: string = 'QMedia';
  private static sessionTag: string = 'QMedia';
  private static sessionType: avSession.AVSessionType = 'video';
  private static concurrencyMode: audio.AudioConcurrencyMode = audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT;
  private static abilityName: string = 'EntryAbility';
  private static playbackActiveKey: string = 'qmediaPlaybackActive';
  private static sessionPinKey: string = '__qmedia_avsession_pin';
  private static logTag: string = 'QMediaBgPlay';
  private static coverHeaders?: Record<string, string>;
  private static coverDebounceMs: number = 0;
  private static holdCpuWakeLock: boolean = false;

  private static activeTaskId?: number;
  private static startingTask?: Promise<void>;
  private static activeOwner?: QBackgroundPlayback;
  private static stopTaskTimer: number = -1;
  private static teardownSessionTimer: number = -1;
  private static deactivateAudioTimer: number = -1;
  private static handoffExpiryTimer: number = -1;
  private static cpuWakeLock?: runningLock.RunningLock;
  private static wakeLockHeld: boolean = false;
  private static wakeLockCreating?: Promise<void>;
  private static wakeLockWatchdogTimer: number = -1;
  private static continuousTaskCancelRegistered: boolean = false;
  private static audioSessionManager?: audio.AudioSessionManager;
  private static audioSessionActive: boolean = false;
  private static audioListenersRegistered: boolean = false;
  private static audioStateListenerRegistered: boolean = false;
  private static sharedSession?: avSession.AVSession;
  private static sharedSessionActive: boolean = false;
  private static registeredFastForward: boolean = false;
  private static registeredRewind: boolean = false;
  private static registeredToggleFavorite: boolean = false;
  private static sessionQueue: Promise<void> = Promise.resolve();

  private static readonly onAudioSessionDeactivated = (event?: audio.AudioSessionDeactivatedEvent): void => {
    QBackgroundPlayback.audioSessionActive = false;
    const reason = event?.reason ?? -1;
    hilog.info(DOMAIN, QBackgroundPlayback.logTag, 'AudioSession deactivated reason=%{public}d', reason);
    const owner = QBackgroundPlayback.activeOwner;
    if (!owner) return;
    const wasPausedByFocus = owner.pausedByFocus;
    owner.pausedByFocus = false;
    if (reason === audio.AudioSessionDeactivatedReason.DEACTIVATED_LOWER_PRIORITY && owner.playing) {
      owner.control(false);
    } else if (!owner.playing && wasPausedByFocus && !owner.preservedOnPause) {
      AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
      QBackgroundPlayback.scheduleStopContinuousTask(owner.context, PAUSE_TASK_GRACE_MS);
    }
  };

  private static readonly onAudioSessionStateChanged = (event: audio.AudioSessionStateChangedEvent): void => {
    if (deviceInfo.sdkApiVersion < 20) {
      return;
    }
    const owner = QBackgroundPlayback.activeOwner;
    const hint = event.stateChangeHint;
    hilog.info(DOMAIN, QBackgroundPlayback.logTag, 'AudioSession state hint=%{public}d ownerPlaying=%{public}d',
      hint, owner?.playing ? 1 : 0);
    if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_STOP ||
      hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_TIME_OUT_STOP) {
      QBackgroundPlayback.audioSessionActive = false;
      if (owner) {
        owner.pausedByFocus = false;
        if (owner.playing) {
          owner.control(false);
        } else if (!owner.preservedOnPause) {
          AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
          QBackgroundPlayback.scheduleStopContinuousTask(owner.context, PAUSE_TASK_GRACE_MS);
        }
      }
      return;
    }
    if (!owner) return;
    if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE) {
      if (owner.playing) {
        owner.pausedByFocus = true;
        owner.applyingFocusPause = true;
        try {
          owner.control(false);
        } finally {
          owner.applyingFocusPause = false;
        }
      }
    } else if (hint === audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_RESUME) {
      if (owner.pausedByFocus && !owner.playing) {
        owner.pausedByFocus = false;
        owner.control(true);
      }
    }
  };

  private static readonly onContinuousTaskCancel = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    const cancelId: number = info && typeof info.id === 'number' ? info.id : -1;
    const cancelReason: number = info && typeof info.reason === 'number' ? info.reason : -1;
    hilog.warn(DOMAIN, QBackgroundPlayback.logTag,
      'Continuous task cancelled by system reason=%{public}d id=%{public}d', cancelReason, cancelId);
    if (QBackgroundPlayback.activeTaskId !== undefined &&
      cancelId >= 0 && QBackgroundPlayback.activeTaskId >= 0 && QBackgroundPlayback.activeTaskId !== cancelId) {
      return;
    }
    QBackgroundPlayback.activeTaskId = undefined;
    const owner = QBackgroundPlayback.activeOwner;
    if (owner && !owner.closed && (owner.playing || owner.preservedOnPause)) {
      QBackgroundPlayback.startContinuousTask(owner.context).catch((error: BusinessError) => {
        hilog.warn(DOMAIN, QBackgroundPlayback.logTag,
          'Auto-recovery startBackgroundRunning failed code=%{public}s', String(error.code ?? error));
      });
    }
  };

  private playing: boolean = false;
  private playbackStateOverride?: QBackgroundPlaybackStateKind;
  private preservedOnPause: boolean = false;
  private closed: boolean = false;
  private pausedByFocus: boolean = false;
  private applyingFocusPause: boolean = false;
  private title: string = '';
  private artist: string = '';
  private album: string = '';
  private previousAssetId: string = '';
  private nextAssetId: string = '';
  private artwork?: image.PixelMap;
  private artworkUrl: string = '';
  private decodedCoverUrl: string = '';
  private decodedCoverPixelMap?: image.PixelMap;
  private coverLoadSeq: number = 0;
  private coverLoadingUrl: string = '';
  private coverPendingUrl: string = '';
  private coverDebounceTimer: number = -1;
  private isFavorite?: boolean;
  private durationMs: number = 0;
  private publishedDurationMs: number = 0;
  private positionMs: number = 0;
  private speed: number = 1;
  private lastTimelineUpdate: number = 0;
  private lastPublishedPlaying?: boolean;
  private lastPublishedAvState?: avSession.PlaybackState;
  private lastPublishedStateAt: number = 0;
  private lastPublishedStatePosMs: number = 0;
  private lastPublishedStateSpeed: number = 1;
  private lastPublishedStateDurationMs: number = 0;
  private lastPublishedStateFavorite?: boolean;
  private lastMetadataSignature: string = '';
  private artworkVersion: number = 0;
  private metadataDebounceTimer: number = -1;
  private timelineQueued: boolean = false;
  private metadataQueued: boolean = false;
  private refreshQueued: boolean = false;

  private readonly context: common.UIAbilityContext;
  private assetId: string;
  private readonly control: (playing: boolean) => void;
  private readonly onStopHandler?: () => void;
  private readonly seekTo?: (seconds: number) => void;
  private readonly nextHandler?: () => void;
  private readonly previousHandler?: () => void;
  private readonly fastForwardHandler?: () => void;
  private readonly rewindHandler?: () => void;
  private readonly toggleFavoriteHandler?: (assetId: string) => void;

  static configure(config: QBackgroundPlaybackConfig): void {
    if (config.appName && config.appName.trim().length > 0) {
      QBackgroundPlayback.appName = config.appName.trim();
      QBackgroundPlayback.sessionTag = (config.sessionTag && config.sessionTag.trim().length > 0)
        ? config.sessionTag.trim()
        : config.appName.trim();
    }
    if (config.sessionType) {
      QBackgroundPlayback.sessionType = config.sessionType;
    }
    if (config.concurrencyMode !== undefined) {
      QBackgroundPlayback.concurrencyMode = config.concurrencyMode;
    }
    if (config.abilityName && config.abilityName.trim().length > 0) {
      QBackgroundPlayback.abilityName = config.abilityName.trim();
    }
    if (config.playbackActiveStorageKey && config.playbackActiveStorageKey.trim().length > 0) {
      QBackgroundPlayback.playbackActiveKey = config.playbackActiveStorageKey.trim();
    }
    if (config.sessionPinStorageKey && config.sessionPinStorageKey.trim().length > 0) {
      QBackgroundPlayback.sessionPinKey = config.sessionPinStorageKey.trim();
    }
    if (config.logTag && config.logTag.trim().length > 0) {
      QBackgroundPlayback.logTag = config.logTag.trim();
    }
    if (config.coverHeaders !== undefined) {
      const copied: Record<string, string> = {};
      const keys = Object.keys(config.coverHeaders);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = config.coverHeaders[k];
        if (v !== undefined && v !== null) {
          copied[k] = v;
        }
      }
      QBackgroundPlayback.coverHeaders = Object.keys(copied).length > 0 ? copied : undefined;
    }
    if (config.coverDebounceMs !== undefined) {
      QBackgroundPlayback.coverDebounceMs =
        Number.isFinite(config.coverDebounceMs) && config.coverDebounceMs > 0
          ? Math.round(config.coverDebounceMs)
          : 0;
    }
    if (config.holdCpuWakeLock !== undefined) {
      QBackgroundPlayback.holdCpuWakeLock = config.holdCpuWakeLock === true;
      if (!QBackgroundPlayback.holdCpuWakeLock) {
        QBackgroundPlayback.stopWakeLockWatchdog();
        QBackgroundPlayback.releaseCpuWakeLock();
        QBackgroundPlayback.unregisterContinuousTaskCancelListener();
      }
    }
  }

  constructor(context: common.UIAbilityContext, assetId: string, handlers: QBackgroundPlaybackHandlers) {
    this.context = context;
    this.assetId = assetId;
    this.control = handlers.control;
    this.onStopHandler = handlers.onStop;
    this.seekTo = handlers.seekTo;
    this.nextHandler = handlers.nextHandler;
    this.previousHandler = handlers.previousHandler;
    this.fastForwardHandler = handlers.fastForwardHandler;
    this.rewindHandler = handlers.rewindHandler;
    this.toggleFavoriteHandler = handlers.toggleFavoriteHandler;
  }

  static isAudioSessionReady(): boolean {
    return QBackgroundPlayback.audioSessionActive;
  }

  static isActuallyPlaying(): boolean {
    return QBackgroundPlayback.activeOwner?.playing === true;
  }

  static isFocusHeld(): boolean {
    return QBackgroundPlayback.activeOwner?.pausedByFocus === true;
  }

  static isHandoffPreserved(): boolean {
    return QBackgroundPlayback.activeOwner?.preservedOnPause === true;
  }

  static releaseArtworkDeferred(artwork?: image.PixelMap | string): void {
    if (!artwork || typeof artwork === 'string') return;
    QBackgroundPlayback.enqueue(async () => {
      try {
        await artwork.release();
      } catch (_) {}
    });
  }

  /**
   * SSRF-guarded, per-hop redirect-validated (`maxRedirects: 0`), byte-capped, strict Content-Type
   * & magic-byte verified 256x256 cover artwork decoder.
   */
  static async decodeCoverPixelMapSafe(
    url: string,
    extraHeaders?: Record<string, string>
  ): Promise<image.PixelMap | undefined> {
    let currentUrl = (url || '').trim();
    if (!isValidPublicHttpsUrl(currentUrl)) {
      return undefined;
    }
    let src: image.ImageSource | undefined;
    try {
      for (let hop = 0; hop <= MAX_COVER_REDIRECTS; hop++) {
        if (!isValidPublicHttpsUrl(currentUrl)) {
          return undefined;
        }
        const client = http.createHttp();
        let resp: http.HttpResponse;
        try {
          const reqHeaders: Record<string, string> = {};
          let hasAccept = false;
          if (QBackgroundPlayback.coverHeaders) {
            const cfgKeys = Object.keys(QBackgroundPlayback.coverHeaders);
            for (let i = 0; i < cfgKeys.length; i++) {
              const k = cfgKeys[i];
              const v = QBackgroundPlayback.coverHeaders[k];
              if (v !== undefined && v !== null) {
                reqHeaders[k] = v;
                if (k.toLowerCase() === 'accept') {
                  hasAccept = true;
                }
              }
            }
          }
          if (extraHeaders) {
            const extKeys = Object.keys(extraHeaders);
            for (let i = 0; i < extKeys.length; i++) {
              const k = extKeys[i];
              const v = extraHeaders[k];
              if (v !== undefined && v !== null) {
                reqHeaders[k] = v;
                if (k.toLowerCase() === 'accept') {
                  hasAccept = true;
                }
              }
            }
          }
          if (!hasAccept) {
            reqHeaders['Accept'] = 'image/*';
          }
          resp = await client.request(currentUrl, {
            method: http.RequestMethod.GET,
            header: reqHeaders,
            expectDataType: http.HttpDataType.ARRAY_BUFFER,
            maxLimit: MAX_COVER_BYTES,
            maxRedirects: 0,
            connectTimeout: 5000,
            readTimeout: 8000,
            usingCache: true
          });
        } finally {
          try {
            client.destroy();
          } catch (_) {}
        }

        const code = resp.responseCode;
        const hdrs = normalizeHeaders(resp.header as Object);
        if (code === 301 || code === 302 || code === 303 || code === 307 || code === 308) {
          const rawLoc = getHeaderCaseInsensitive(hdrs, 'location').trim();
          const nextUrl = resolveRedirectUrl(currentUrl, rawLoc);
          if (!nextUrl || !isValidPublicHttpsUrl(nextUrl)) {
            return undefined;
          }
          currentUrl = nextUrl;
          continue;
        }
        if (code < 200 || code >= 300 || !(resp.result instanceof ArrayBuffer)) {
          return undefined;
        }
        const contentType = getHeaderCaseInsensitive(hdrs, 'content-type');
        if (!isAllowedCoverContentType(contentType)) {
          return undefined;
        }
        const buf: ArrayBuffer = resp.result;
        if (buf.byteLength < 12 || buf.byteLength > MAX_COVER_BYTES) {
          return undefined;
        }
        const head = new Uint8Array(buf, 0, Math.min(16, buf.byteLength));
        if (!isValidImageMagic(head)) {
          return undefined;
        }
        src = image.createImageSource(buf);
        return await src.createPixelMap({
          desiredSize: { width: COVER_PIXELMAP_SIZE, height: COVER_PIXELMAP_SIZE },
          desiredPixelFormat: image.PixelMapFormat.RGBA_8888
        });
      }
      return undefined;
    } catch (_) {
      return undefined;
    } finally {
      if (src) {
        src.release().catch(() => {});
      }
    }
  }

  private static resetOptionalHandlerFlags(): void {
    QBackgroundPlayback.registeredFastForward = false;
    QBackgroundPlayback.registeredRewind = false;
    QBackgroundPlayback.registeredToggleFavorite = false;
  }

  private static registerContinuousTaskCancelListener(): void {
    if (!QBackgroundPlayback.holdCpuWakeLock || QBackgroundPlayback.continuousTaskCancelRegistered) {
      return;
    }
    try {
      backgroundTaskManager.on('continuousTaskCancel', QBackgroundPlayback.onContinuousTaskCancel);
      QBackgroundPlayback.continuousTaskCancelRegistered = true;
    } catch (_) {
      // Ignore on SDK versions / environments without continuousTaskCancel support
    }
  }

  private static unregisterContinuousTaskCancelListener(): void {
    if (!QBackgroundPlayback.continuousTaskCancelRegistered) {
      return;
    }
    QBackgroundPlayback.continuousTaskCancelRegistered = false;
    try {
      backgroundTaskManager.off('continuousTaskCancel', QBackgroundPlayback.onContinuousTaskCancel);
    } catch (_) {
      // Ignore unregister errors
    }
  }

  private static async ensureCpuWakeLockHeld(): Promise<void> {
    if (!QBackgroundPlayback.holdCpuWakeLock) {
      return;
    }
    const owner = QBackgroundPlayback.activeOwner;
    if (!owner || owner.closed || (!owner.playing && !owner.preservedOnPause)) {
      return;
    }
    if (QBackgroundPlayback.wakeLockHeld && QBackgroundPlayback.cpuWakeLock) {
      try {
        if (QBackgroundPlayback.cpuWakeLock.isHolding()) {
          return;
        }
      } catch (_) {}
    }
    if (QBackgroundPlayback.wakeLockCreating) {
      await QBackgroundPlayback.wakeLockCreating;
      return;
    }
    const op = (async (): Promise<void> => {
      try {
        if (!runningLock.isSupported(runningLock.RunningLockType.BACKGROUND)) {
          return;
        }
        if (!QBackgroundPlayback.cpuWakeLock) {
          const lockTag = `${QBackgroundPlayback.sessionTag || QBackgroundPlayback.appName || 'qmedia'}_audio_playback`;
          QBackgroundPlayback.cpuWakeLock = await runningLock.create(
            lockTag,
            runningLock.RunningLockType.BACKGROUND
          );
        }
        const curOwner = QBackgroundPlayback.activeOwner;
        if (QBackgroundPlayback.holdCpuWakeLock && curOwner && !curOwner.closed &&
          (curOwner.playing || curOwner.preservedOnPause) && QBackgroundPlayback.cpuWakeLock) {
          QBackgroundPlayback.cpuWakeLock.hold(-1);
          QBackgroundPlayback.wakeLockHeld = true;
          hilog.info(DOMAIN, QBackgroundPlayback.logTag, 'Acquired BACKGROUND RunningLock');
        }
      } catch (error) {
        hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'RunningLock hold warning: %{public}s', String(error));
      }
    })();
    QBackgroundPlayback.wakeLockCreating = op;
    try {
      await op;
    } finally {
      if (QBackgroundPlayback.wakeLockCreating === op) {
        QBackgroundPlayback.wakeLockCreating = undefined;
      }
    }
  }

  private static releaseCpuWakeLock(): void {
    QBackgroundPlayback.wakeLockHeld = false;
    const lock = QBackgroundPlayback.cpuWakeLock;
    if (!lock) {
      return;
    }
    try {
      if (lock.isHolding()) {
        lock.unhold();
        hilog.info(DOMAIN, QBackgroundPlayback.logTag, 'Released BACKGROUND RunningLock');
      }
    } catch (_) {
      // Ignore release errors
    }
  }

  private static startWakeLockWatchdog(): void {
    if (!QBackgroundPlayback.holdCpuWakeLock || QBackgroundPlayback.wakeLockWatchdogTimer !== -1) {
      return;
    }
    QBackgroundPlayback.wakeLockWatchdogTimer = setInterval(() => {
      const owner = QBackgroundPlayback.activeOwner;
      if (!QBackgroundPlayback.holdCpuWakeLock || !owner || owner.closed ||
        (!owner.playing && !owner.preservedOnPause)) {
        QBackgroundPlayback.stopWakeLockWatchdog();
        QBackgroundPlayback.releaseCpuWakeLock();
        return;
      }
      QBackgroundPlayback.ensureCpuWakeLockHeld().catch(() => {});
      if (QBackgroundPlayback.activeTaskId === undefined) {
        QBackgroundPlayback.startContinuousTask(owner.context).catch(() => {});
      }
    }, WAKE_LOCK_WATCHDOG_MS);
  }

  private static stopWakeLockWatchdog(): void {
    if (QBackgroundPlayback.wakeLockWatchdogTimer !== -1) {
      clearInterval(QBackgroundPlayback.wakeLockWatchdogTimer);
      QBackgroundPlayback.wakeLockWatchdogTimer = -1;
    }
  }

  static shutdown(context: common.UIAbilityContext): void {
    QBackgroundPlayback.cancelPendingTeardown();
    QBackgroundPlayback.stopWakeLockWatchdog();
    QBackgroundPlayback.releaseCpuWakeLock();
    QBackgroundPlayback.cpuWakeLock = undefined;
    QBackgroundPlayback.unregisterContinuousTaskCancelListener();
    const prevOwner = QBackgroundPlayback.activeOwner;
    QBackgroundPlayback.activeOwner = undefined;
    let ownerCoverPm: image.PixelMap | undefined = undefined;
    if (prevOwner) {
      prevOwner.cancelCoverDebounce();
      prevOwner.coverLoadSeq++;
      prevOwner.coverLoadingUrl = '';
      prevOwner.artwork = undefined;
      if (prevOwner.decodedCoverPixelMap) {
        ownerCoverPm = prevOwner.decodedCoverPixelMap;
        prevOwner.decodedCoverPixelMap = undefined;
        prevOwner.decodedCoverUrl = '';
      }
    }
    AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
    const id = QBackgroundPlayback.activeTaskId;
    QBackgroundPlayback.activeTaskId = undefined;
    if (id !== undefined) {
      try {
        const stop = id >= 0
          ? backgroundTaskManager.stopBackgroundRunning(context, id)
          : backgroundTaskManager.stopBackgroundRunning(context);
        stop.catch(() => {});
      } catch (_) {}
    }
    QBackgroundPlayback.enqueue(async () => {
      await QBackgroundPlayback.deactivateAudioSessionNow(true);
      const session = QBackgroundPlayback.sharedSession;
      QBackgroundPlayback.sharedSession = undefined;
      QBackgroundPlayback.sharedSessionActive = false;
      QBackgroundPlayback.resetOptionalHandlerFlags();
      if (session) {
        await session.deactivate().catch(() => {});
        await session.destroy().catch(() => {});
        if (AppStorage.get<avSession.AVSession>(QBackgroundPlayback.sessionPinKey) === session) {
          AppStorage.delete(QBackgroundPlayback.sessionPinKey);
        }
      }
      // Release owner-owned decoded cover PixelMap ONLY AFTER session is deactivated & destroyed.
      if (ownerCoverPm) {
        try { await ownerCoverPm.release(); } catch (_) {}
      }
    });
  }

  static ensureContinuousTaskOnBackground(context: common.UIAbilityContext): void {
    if (!QBackgroundPlayback.isActuallyPlaying() && !QBackgroundPlayback.isFocusHeld() &&
      !QBackgroundPlayback.isHandoffPreserved()) {
      QBackgroundPlayback.stopContinuousTaskIfIdle(context);
      return;
    }
    if (QBackgroundPlayback.isActuallyPlaying() || QBackgroundPlayback.isHandoffPreserved()) {
      clearTimeout(QBackgroundPlayback.stopTaskTimer);
      QBackgroundPlayback.stopTaskTimer = -1;
      if (QBackgroundPlayback.holdCpuWakeLock) {
        QBackgroundPlayback.registerContinuousTaskCancelListener();
        QBackgroundPlayback.ensureCpuWakeLockHeld().catch(() => {});
        QBackgroundPlayback.startWakeLockWatchdog();
      }
    }
    if (QBackgroundPlayback.activeTaskId !== undefined) return;
    QBackgroundPlayback.startContinuousTask(context).catch((error: BusinessError) => {
      hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'Background safety-net task failed code=%{public}d', error.code);
    });
  }

  static stopContinuousTaskIfIdle(context: common.UIAbilityContext): void {
    if (QBackgroundPlayback.isActuallyPlaying() || QBackgroundPlayback.isFocusHeld() ||
      QBackgroundPlayback.isHandoffPreserved()) {
      return;
    }
    QBackgroundPlayback.stopWakeLockWatchdog();
    QBackgroundPlayback.releaseCpuWakeLock();
    QBackgroundPlayback.unregisterContinuousTaskCancelListener();
    clearTimeout(QBackgroundPlayback.stopTaskTimer);
    QBackgroundPlayback.stopTaskTimer = -1;
    const id = QBackgroundPlayback.activeTaskId;
    if (id === undefined) return;
    QBackgroundPlayback.activeTaskId = undefined;
    try {
      const stop = id >= 0
        ? backgroundTaskManager.stopBackgroundRunning(context, id)
        : backgroundTaskManager.stopBackgroundRunning(context);
      stop.catch(() => {});
    } catch (_) {}
  }

  private static cancelPendingTeardown(): void {
    clearTimeout(QBackgroundPlayback.teardownSessionTimer);
    QBackgroundPlayback.teardownSessionTimer = -1;
    clearTimeout(QBackgroundPlayback.deactivateAudioTimer);
    QBackgroundPlayback.deactivateAudioTimer = -1;
    clearTimeout(QBackgroundPlayback.stopTaskTimer);
    QBackgroundPlayback.stopTaskTimer = -1;
    clearTimeout(QBackgroundPlayback.handoffExpiryTimer);
    QBackgroundPlayback.handoffExpiryTimer = -1;
  }

  private static armHandoffExpiry(owner: QBackgroundPlayback, context: common.UIAbilityContext): void {
    clearTimeout(QBackgroundPlayback.handoffExpiryTimer);
    QBackgroundPlayback.handoffExpiryTimer = setTimeout(() => {
      QBackgroundPlayback.handoffExpiryTimer = -1;
      if (QBackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus) return;
      owner.preservedOnPause = false;
      QBackgroundPlayback.stopWakeLockWatchdog();
      QBackgroundPlayback.releaseCpuWakeLock();
      AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
      QBackgroundPlayback.scheduleDeactivateAudioSession(owner, PAUSE_AUDIO_SESSION_GRACE_MS);
      QBackgroundPlayback.scheduleStopContinuousTask(context, PAUSE_TASK_GRACE_MS);
    }, HANDOFF_PRESERVE_MAX_MS);
  }

  private static enqueue(task: () => Promise<void>): Promise<void> {
    QBackgroundPlayback.sessionQueue = QBackgroundPlayback.sessionQueue
      .then(task)
      .catch((error: BusinessError) => {
        hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'Session operation failed %{public}s', String(error.code ?? error));
      });
    return QBackgroundPlayback.sessionQueue;
  }

  private static async buildLaunchAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    return wantAgent.getWantAgent({
      wants: [{ bundleName: context.applicationInfo.name, abilityName: QBackgroundPlayback.abilityName }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    });
  }

  private static async startContinuousTask(context: common.UIAbilityContext,
    existingAgent?: WantAgent): Promise<void> {
    if (QBackgroundPlayback.isActuallyPlaying() || QBackgroundPlayback.isHandoffPreserved()) {
      clearTimeout(QBackgroundPlayback.stopTaskTimer);
      QBackgroundPlayback.stopTaskTimer = -1;
    }
    if (QBackgroundPlayback.activeTaskId !== undefined) return;
    if (QBackgroundPlayback.startingTask) {
      await QBackgroundPlayback.startingTask;
      return;
    }
    const startOp = (async (): Promise<void> => {
      const agent = existingAgent ?? await QBackgroundPlayback.buildLaunchAgent(context);
      try {
        const task = await backgroundTaskManager.startBackgroundRunning(context, ['audioPlayback'], agent);
        const taskId = typeof task.continuousTaskId === 'number' && task.continuousTaskId >= 0
          ? task.continuousTaskId
          : -1;
        const stillNeeded = QBackgroundPlayback.isActuallyPlaying() || QBackgroundPlayback.isFocusHeld() ||
          QBackgroundPlayback.isHandoffPreserved();
        if (!stillNeeded) {
          const stop = taskId >= 0
            ? backgroundTaskManager.stopBackgroundRunning(context, taskId)
            : backgroundTaskManager.stopBackgroundRunning(context);
          stop.catch(() => {});
          return;
        }
        QBackgroundPlayback.activeTaskId = taskId;
        hilog.info(DOMAIN, QBackgroundPlayback.logTag, 'Background audio task registered id=%{public}d', taskId);
      } catch (error) {
        const err = error as BusinessError;
        if (err.code === 9800005) {
          if (QBackgroundPlayback.activeTaskId === undefined) {
            QBackgroundPlayback.activeTaskId = -1;
          }
          return;
        }
        throw new Error(String(err.code ?? error));
      }
    })();
    QBackgroundPlayback.startingTask = startOp;
    try {
      await startOp;
    } finally {
      if (QBackgroundPlayback.startingTask === startOp) {
        QBackgroundPlayback.startingTask = undefined;
      }
    }
  }

  private static scheduleStopContinuousTask(context: common.UIAbilityContext, delayMs: number,
    focusHoldOwner?: QBackgroundPlayback): void {
    clearTimeout(QBackgroundPlayback.stopTaskTimer);
    QBackgroundPlayback.stopTaskTimer = setTimeout(() => {
      QBackgroundPlayback.stopTaskTimer = -1;
      if (QBackgroundPlayback.isActuallyPlaying() || QBackgroundPlayback.isHandoffPreserved()) return;
      if (focusHoldOwner && QBackgroundPlayback.activeOwner === focusHoldOwner && focusHoldOwner.pausedByFocus) {
        focusHoldOwner.pausedByFocus = false;
        AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
        QBackgroundPlayback.enqueue(async () => {
          if (QBackgroundPlayback.activeOwner === focusHoldOwner && !focusHoldOwner.playing &&
            !focusHoldOwner.pausedByFocus && !focusHoldOwner.preservedOnPause) {
            await QBackgroundPlayback.deactivateAudioSessionNow(false);
          }
        });
      }
      if (QBackgroundPlayback.isFocusHeld()) return;
      QBackgroundPlayback.stopWakeLockWatchdog();
      QBackgroundPlayback.releaseCpuWakeLock();
      QBackgroundPlayback.unregisterContinuousTaskCancelListener();
      const id = QBackgroundPlayback.activeTaskId;
      if (id === undefined) return;
      QBackgroundPlayback.activeTaskId = undefined;
      const stop = id >= 0
        ? backgroundTaskManager.stopBackgroundRunning(context, id)
        : backgroundTaskManager.stopBackgroundRunning(context);
      stop.catch(() => {});
    }, delayMs);
  }

  private static async ensureAudioSessionActive(): Promise<void> {
    try {
      const manager = QBackgroundPlayback.audioSessionManager ?? audio.getAudioManager().getSessionManager();
      QBackgroundPlayback.audioSessionManager = manager;
      let alreadyActive = QBackgroundPlayback.audioSessionActive;
      try {
        alreadyActive = manager.isAudioSessionActivated();
        QBackgroundPlayback.audioSessionActive = alreadyActive;
      } catch (_) {}
      if (!QBackgroundPlayback.audioListenersRegistered) {
        manager.on('audioSessionDeactivated', QBackgroundPlayback.onAudioSessionDeactivated);
        QBackgroundPlayback.audioListenersRegistered = true;
      }
      if (!QBackgroundPlayback.audioStateListenerRegistered && deviceInfo.sdkApiVersion >= 20) {
        try {
          manager.on('audioSessionStateChanged', QBackgroundPlayback.onAudioSessionStateChanged);
          QBackgroundPlayback.audioStateListenerRegistered = true;
        } catch (_) {}
      }
      if (alreadyActive) return;
      if (deviceInfo.sdkApiVersion >= 20) {
        try {
          manager.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA);
        } catch (_) {}
      }
      const strategy: audio.AudioSessionStrategy = {
        concurrencyMode: QBackgroundPlayback.concurrencyMode
      };
      await manager.activateAudioSession(strategy);
      QBackgroundPlayback.audioSessionActive = true;
    } catch (error) {
      hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'AudioSession activation failed: %{public}s', String(error));
    }
  }

  private static async deactivateAudioSessionNow(releaseListeners: boolean): Promise<void> {
    const manager = QBackgroundPlayback.audioSessionManager;
    if (!manager) return;
    if (releaseListeners) {
      if (QBackgroundPlayback.audioListenersRegistered) {
        try {
          manager.off('audioSessionDeactivated', QBackgroundPlayback.onAudioSessionDeactivated);
        } catch (_) {}
        QBackgroundPlayback.audioListenersRegistered = false;
      }
      if (QBackgroundPlayback.audioStateListenerRegistered) {
        try {
          manager.off('audioSessionStateChanged', QBackgroundPlayback.onAudioSessionStateChanged);
        } catch (_) {}
        QBackgroundPlayback.audioStateListenerRegistered = false;
      }
    }
    if (QBackgroundPlayback.audioSessionActive) {
      QBackgroundPlayback.audioSessionActive = false;
      try {
        await manager.deactivateAudioSession();
      } catch (_) {}
    }
  }

  private static scheduleDeactivateAudioSession(owner: QBackgroundPlayback, delayMs: number): void {
    clearTimeout(QBackgroundPlayback.deactivateAudioTimer);
    QBackgroundPlayback.deactivateAudioTimer = setTimeout(() => {
      QBackgroundPlayback.deactivateAudioTimer = -1;
      if (QBackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus || owner.preservedOnPause) {
        return;
      }
      QBackgroundPlayback.enqueue(async () => {
        if (QBackgroundPlayback.activeOwner !== owner || owner.playing || owner.pausedByFocus || owner.preservedOnPause) {
          return;
        }
        await QBackgroundPlayback.deactivateAudioSessionNow(false);
      });
    }, delayMs);
  }

  private static scheduleSessionTeardown(delayMs: number): void {
    clearTimeout(QBackgroundPlayback.teardownSessionTimer);
    QBackgroundPlayback.teardownSessionTimer = setTimeout(() => {
      QBackgroundPlayback.teardownSessionTimer = -1;
      if (QBackgroundPlayback.activeOwner !== undefined) return;
      QBackgroundPlayback.stopWakeLockWatchdog();
      QBackgroundPlayback.releaseCpuWakeLock();
      QBackgroundPlayback.unregisterContinuousTaskCancelListener();
      QBackgroundPlayback.enqueue(async () => {
        if (QBackgroundPlayback.activeOwner !== undefined) return;
        await QBackgroundPlayback.deactivateAudioSessionNow(true);
        const session = QBackgroundPlayback.sharedSession;
        QBackgroundPlayback.sharedSession = undefined;
        QBackgroundPlayback.sharedSessionActive = false;
        QBackgroundPlayback.resetOptionalHandlerFlags();
        if (!session) return;
        try {
          await session.setAVPlaybackState({
            state: avSession.PlaybackState.PLAYBACK_STATE_STOP
          });
        } catch (_) {}
        await session.deactivate().catch(() => {});
        await session.destroy().catch(() => {});
        if (AppStorage.get<avSession.AVSession>(QBackgroundPlayback.sessionPinKey) === session) {
          AppStorage.delete(QBackgroundPlayback.sessionPinKey);
        }
      });
    }, delayMs);
  }

  private syncOptionalSessionHandlers(session: avSession.AVSession): void {
    if (this.fastForwardHandler && !QBackgroundPlayback.registeredFastForward) {
      session.on('fastForward', () => QBackgroundPlayback.activeOwner?.fastForwardHandler?.());
      QBackgroundPlayback.registeredFastForward = true;
    } else if (!this.fastForwardHandler && QBackgroundPlayback.registeredFastForward) {
      try { session.off('fastForward'); } catch (_) {}
      QBackgroundPlayback.registeredFastForward = false;
    }

    if (this.rewindHandler && !QBackgroundPlayback.registeredRewind) {
      session.on('rewind', () => QBackgroundPlayback.activeOwner?.rewindHandler?.());
      QBackgroundPlayback.registeredRewind = true;
    } else if (!this.rewindHandler && QBackgroundPlayback.registeredRewind) {
      try { session.off('rewind'); } catch (_) {}
      QBackgroundPlayback.registeredRewind = false;
    }

    if (this.toggleFavoriteHandler && !QBackgroundPlayback.registeredToggleFavorite) {
      session.on('toggleFavorite', (assetId: string) => QBackgroundPlayback.activeOwner?.toggleFavoriteHandler?.(assetId));
      QBackgroundPlayback.registeredToggleFavorite = true;
    } else if (!this.toggleFavoriteHandler && QBackgroundPlayback.registeredToggleFavorite) {
      try { session.off('toggleFavorite'); } catch (_) {}
      QBackgroundPlayback.registeredToggleFavorite = false;
    }
  }

  claimHandoff(): void {
    if (this.closed) return;
    const previousPlaying = QBackgroundPlayback.activeOwner?.playing === true;
    const hadRecentSession = previousPlaying ||
      QBackgroundPlayback.audioSessionActive ||
      QBackgroundPlayback.activeTaskId !== undefined ||
      QBackgroundPlayback.deactivateAudioTimer !== -1 ||
      QBackgroundPlayback.stopTaskTimer !== -1 ||
      (QBackgroundPlayback.sharedSession !== undefined && QBackgroundPlayback.teardownSessionTimer !== -1);
    QBackgroundPlayback.cancelPendingTeardown();
    QBackgroundPlayback.activeOwner = this;
    if (hadRecentSession) {
      this.preservedOnPause = true;
      QBackgroundPlayback.armHandoffExpiry(this, this.context);
      QBackgroundPlayback.enqueue(async () => {
        if (QBackgroundPlayback.activeOwner === this && !this.closed && (this.playing || this.preservedOnPause)) {
          await QBackgroundPlayback.ensureAudioSessionActive();
        }
      });
    }
  }

  prepareAudioFocus(): Promise<void> {
    if (this.closed) return QBackgroundPlayback.sessionQueue;
    QBackgroundPlayback.cancelPendingTeardown();
    QBackgroundPlayback.activeOwner = this;
    return QBackgroundPlayback.enqueue(async () => {
      if (QBackgroundPlayback.activeOwner === this && !this.closed) {
        await QBackgroundPlayback.ensureAudioSessionActive();
      }
    });
  }

  pauseForFocus(): Promise<void> {
    this.pausedByFocus = true;
    this.applyingFocusPause = true;
    try {
      return this.update(false, this.title, false);
    } finally {
      this.applyingFocusPause = false;
    }
  }

  private queueMetadataPublish(immediate: boolean = false): void {
    if (!QBackgroundPlayback.sharedSession || QBackgroundPlayback.activeOwner !== this) return;
    if (this.metadataDebounceTimer !== -1) {
      clearTimeout(this.metadataDebounceTimer);
      this.metadataDebounceTimer = -1;
    }
    if (immediate) {
      this.metadataQueued = true;
      QBackgroundPlayback.enqueue(async () => {
        this.metadataQueued = false;
        if (QBackgroundPlayback.activeOwner === this && !this.closed) {
          await this.publishMetadata();
        }
      });
      return;
    }
    this.metadataDebounceTimer = setTimeout(() => {
      this.metadataDebounceTimer = -1;
      if (!QBackgroundPlayback.sharedSession || QBackgroundPlayback.activeOwner !== this ||
        this.closed || this.metadataQueued) {
        return;
      }
      this.metadataQueued = true;
      QBackgroundPlayback.enqueue(async () => {
        this.metadataQueued = false;
        if (QBackgroundPlayback.activeOwner === this && !this.closed) {
          await this.publishMetadata();
        }
      });
    }, 80);
  }

  private cancelCoverDebounce(): void {
    if (this.coverDebounceTimer !== -1) {
      clearTimeout(this.coverDebounceTimer);
      this.coverDebounceTimer = -1;
    }
    this.coverPendingUrl = '';
  }

  private startAsyncCoverDecode(url: string): void {
    const cleanUrl = (url || '').trim();
    if (!cleanUrl || this.closed) return;
    if (cleanUrl === this.decodedCoverUrl && this.decodedCoverPixelMap) {
      return;
    }
    if (cleanUrl === this.coverLoadingUrl) {
      return;
    }
    if (!isValidPublicHttpsUrl(cleanUrl)) {
      return;
    }
    const debounceMs = QBackgroundPlayback.coverDebounceMs;
    if (debounceMs > 0) {
      if (this.coverDebounceTimer !== -1 && this.coverPendingUrl === cleanUrl) {
        return;
      }
      this.cancelCoverDebounce();
      const seq = ++this.coverLoadSeq;
      this.coverPendingUrl = cleanUrl;
      this.coverDebounceTimer = setTimeout(() => {
        this.coverDebounceTimer = -1;
        if (this.coverPendingUrl === cleanUrl) {
          this.coverPendingUrl = '';
        }
        if (seq !== this.coverLoadSeq || this.closed || QBackgroundPlayback.activeOwner !== this) {
          return;
        }
        this.executeAsyncCoverDecode(cleanUrl, seq);
      }, debounceMs);
      return;
    }
    this.cancelCoverDebounce();
    const seq = ++this.coverLoadSeq;
    this.executeAsyncCoverDecode(cleanUrl, seq);
  }

  private executeAsyncCoverDecode(cleanUrl: string, seq: number): void {
    if (cleanUrl === this.coverLoadingUrl || this.closed) {
      return;
    }
    this.coverLoadingUrl = cleanUrl;
    QBackgroundPlayback.decodeCoverPixelMapSafe(cleanUrl).then((pm: image.PixelMap | undefined) => {
      if (this.coverLoadingUrl === cleanUrl) {
        this.coverLoadingUrl = '';
      }
      if (!pm) {
        return;
      }
      if (seq !== this.coverLoadSeq || this.closed || QBackgroundPlayback.activeOwner !== this) {
        pm.release().catch(() => {});
        return;
      }
      QBackgroundPlayback.enqueue(async () => {
        if (seq !== this.coverLoadSeq || this.closed || QBackgroundPlayback.activeOwner !== this) {
          try { await pm.release(); } catch (_) {}
          return;
        }
        const prevOwned = this.decodedCoverPixelMap;
        this.decodedCoverPixelMap = pm;
        this.decodedCoverUrl = cleanUrl;
        this.artwork = pm;
        this.artworkVersion++;
        if (QBackgroundPlayback.sharedSession && QBackgroundPlayback.sharedSessionActive) {
          await this.publishMetadata();
        }
        if (prevOwned && prevOwned !== pm) {
          try { await prevOwned.release(); } catch (_) {}
        }
      });
    }).catch(() => {
      if (this.coverLoadingUrl === cleanUrl) {
        this.coverLoadingUrl = '';
      }
    });
  }

  setAsset(assetId: string, title: string): void {
    if (assetId === this.assetId) {
      if (title && title !== this.title) {
        this.title = title;
        if (QBackgroundPlayback.sharedSession && QBackgroundPlayback.activeOwner === this) {
          this.queueMetadataPublish();
        }
      }
      return;
    }
    this.assetId = assetId;
    this.title = title;
    this.artist = '';
    this.album = '';
    this.previousAssetId = '';
    this.nextAssetId = '';
    this.artwork = undefined;
    this.artworkUrl = '';
    this.cancelCoverDebounce();
    this.coverLoadSeq++;
    this.coverLoadingUrl = '';
    if (this.decodedCoverPixelMap) {
      const oldPm = this.decodedCoverPixelMap;
      this.decodedCoverPixelMap = undefined;
      this.decodedCoverUrl = '';
      QBackgroundPlayback.releaseArtworkDeferred(oldPm);
    }
    this.artworkVersion++;
    this.lastMetadataSignature = '';
    this.lastPublishedPlaying = undefined;
    this.lastPublishedAvState = undefined;
    this.playbackStateOverride = undefined;
    this.durationMs = 0;
    this.publishedDurationMs = 0;
    this.positionMs = 0;
    this.speed = 1;
    if (QBackgroundPlayback.sharedSession && QBackgroundPlayback.activeOwner === this) {
      this.queueMetadataPublish();
    }
  }

  /**
   * Updates AVSession presentation metadata. Supports either the structured `QMediaPresentation`
   * object (title, artist, album, previousAssetId, nextAssetId, artwork / artworkUrl, isFavorite)
   * or the positional `(title, artist, artwork)` signature.
   * When `artworkUrl` is supplied, pushes text metadata immediately and asynchronously decodes
   * an SSRF-verified 256x256 PixelMap before updating `mediaImage`.
   */
  setPresentation(
    titleOrPresentation: string | QMediaPresentation,
    artist: string = '',
    artwork?: image.PixelMap | string
  ): void {
    let nextTitle = '';
    let nextArtist = '';
    let nextAlbum = this.album;
    let nextPrevAssetId = this.previousAssetId;
    let nextNextAssetId = this.nextAssetId;
    let nextPixelMap: image.PixelMap | undefined = undefined;
    let nextArtworkUrl = '';
    let hasExplicitFavorite = false;
    let nextFavorite = false;

    if (typeof titleOrPresentation === 'string') {
      nextTitle = titleOrPresentation;
      nextArtist = artist;
      if (typeof artwork === 'string') {
        nextArtworkUrl = artwork.trim();
      } else {
        nextPixelMap = artwork;
      }
    } else {
      nextTitle = titleOrPresentation.title;
      nextArtist = titleOrPresentation.artist ?? '';
      nextAlbum = titleOrPresentation.album ?? '';
      nextPrevAssetId = titleOrPresentation.previousAssetId ?? '';
      nextNextAssetId = titleOrPresentation.nextAssetId ?? '';
      if (titleOrPresentation.artworkUrl !== undefined) {
        nextArtworkUrl = titleOrPresentation.artworkUrl.trim();
      } else if (typeof titleOrPresentation.artwork === 'string') {
        nextArtworkUrl = titleOrPresentation.artwork.trim();
      }
      if (titleOrPresentation.artwork && typeof titleOrPresentation.artwork !== 'string') {
        nextPixelMap = titleOrPresentation.artwork;
      }
      if (titleOrPresentation.isFavorite !== undefined) {
        hasExplicitFavorite = true;
        nextFavorite = titleOrPresentation.isFavorite;
      }
    }

    let textChanged = this.title !== nextTitle ||
      this.artist !== nextArtist ||
      this.album !== nextAlbum ||
      this.previousAssetId !== nextPrevAssetId ||
      this.nextAssetId !== nextNextAssetId;

    this.title = nextTitle;
    this.artist = nextArtist;
    this.album = nextAlbum;
    this.previousAssetId = nextPrevAssetId;
    this.nextAssetId = nextNextAssetId;

    let shouldTriggerAsyncCover = false;
    if (nextPixelMap) {
      this.cancelCoverDebounce();
      this.coverLoadSeq++;
      this.coverLoadingUrl = '';
      this.artworkUrl = '';
      if (this.artwork !== nextPixelMap) {
        this.artwork = nextPixelMap;
        this.artworkVersion++;
        textChanged = true;
      }
    } else if (nextArtworkUrl) {
      const sameCoverCached = Boolean(nextArtworkUrl === this.decodedCoverUrl && this.decodedCoverPixelMap);
      if (sameCoverCached && this.decodedCoverPixelMap) {
        this.cancelCoverDebounce();
        this.artworkUrl = nextArtworkUrl;
        if (this.artwork !== this.decodedCoverPixelMap) {
          this.artwork = this.decodedCoverPixelMap;
          this.artworkVersion++;
          textChanged = true;
        }
      } else {
        const urlChanged = this.artworkUrl !== nextArtworkUrl;
        this.artworkUrl = nextArtworkUrl;
        if (this.artwork !== undefined) {
          this.artwork = undefined;
          this.artworkVersion++;
          textChanged = true;
        }
        if (urlChanged) {
          this.cancelCoverDebounce();
          this.coverLoadSeq++;
          this.coverLoadingUrl = '';
          textChanged = true;
        }
        shouldTriggerAsyncCover = true;
      }
    } else {
      this.cancelCoverDebounce();
      this.coverLoadSeq++;
      this.coverLoadingUrl = '';
      if (this.artworkUrl !== '' || this.artwork !== undefined) {
        this.artworkUrl = '';
        this.artwork = undefined;
        this.artworkVersion++;
        textChanged = true;
      }
    }

    if (textChanged) {
      // Push text metadata immediately when async cover decode is pending so Dynamic Island /
      // Lock Screen never wait on network artwork fetches.
      this.queueMetadataPublish(shouldTriggerAsyncCover);
    }
    if (shouldTriggerAsyncCover &&
      QBackgroundPlayback.sharedSession &&
      QBackgroundPlayback.sharedSessionActive &&
      QBackgroundPlayback.activeOwner === this) {
      this.startAsyncCoverDecode(nextArtworkUrl);
    }
    if (hasExplicitFavorite) {
      this.setFavorite(nextFavorite);
    }
  }

  /**
   * Configures and propagates `isFavorite` on HarmonyOS `AVPlaybackState` (for music/podcast apps).
   */
  setFavorite(isFavorite: boolean): void {
    if (this.isFavorite === isFavorite) return;
    this.isFavorite = isFavorite;
    if (!QBackgroundPlayback.sharedSession || !QBackgroundPlayback.sharedSessionActive ||
      QBackgroundPlayback.activeOwner !== this || this.closed) {
      return;
    }
    QBackgroundPlayback.enqueue(async () => {
      if (QBackgroundPlayback.activeOwner === this && !this.closed) {
        await this.publishPlaybackState(this.playing);
      }
    });
  }

  /**
   * Sets an explicit AVSession playback state override (`'idle' | 'prepare' | 'play' | 'pause'`,
   * or `undefined` to resume deriving state from `playing`). Publishes immediately when active
   * while maintaining `speed > 0` per OpenHarmony `AVPlaybackState::IsValid()`.
   */
  setPlaybackStateOverride(override?: QBackgroundPlaybackStateKind): void {
    if (this.playbackStateOverride === override) return;
    this.playbackStateOverride = override;
    if (!QBackgroundPlayback.sharedSession || !QBackgroundPlayback.sharedSessionActive ||
      QBackgroundPlayback.activeOwner !== this || this.closed) {
      return;
    }
    QBackgroundPlayback.enqueue(async () => {
      if (QBackgroundPlayback.activeOwner === this && !this.closed) {
        await this.publishPlaybackState(this.playing);
      }
    });
  }

  /**
   * Convenience helper for audio players: `true` reports `PLAYBACK_STATE_PREPARE` (avoiding
   * `PLAYBACK_STATE_BUFFERING` rejected on HarmonyOS 7) and `false` clears the `'prepare'` override.
   */
  setBuffering(isBuffering: boolean): void {
    if (isBuffering) {
      this.setPlaybackStateOverride('prepare');
    } else if (this.playbackStateOverride === 'prepare') {
      this.setPlaybackStateOverride(undefined);
    }
  }

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1, isLive: boolean = false): void {
    if (!Number.isFinite(seconds) || seconds < 0) return;
    const now = Date.now();
    const durationMs = isLive
      ? 0
      : (Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) : this.durationMs);
    const normalizedSpeed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    const durationChanged = durationMs !== this.durationMs;
    const changed = durationChanged || normalizedSpeed !== this.speed;
    const positionMs = Math.round(seconds * 1000);
    // Compare against the wall-clock extrapolated AVSession position while playing so
    // normal 1.5-3s background/doze poll gaps are NOT misclassified as >= 2s seek jumps
    // (prevents periodic SetAVPlaybackState syncExecutor timeouts when screen is off).
    const expectedPosMs = (this.playing && this.lastPublishedStateAt > 0)
      ? this.lastPublishedStatePosMs +
        Math.round(Math.max(0, now - this.lastPublishedStateAt) * this.lastPublishedStateSpeed)
      : this.positionMs;
    const jump = Math.abs(positionMs - expectedPosMs) >= 2000;
    if (durationChanged) {
      const prevPublished = this.publishedDurationMs;
      this.durationMs = durationMs;
      if (prevPublished === 0 || durationMs === 0 || Math.abs(durationMs - prevPublished) >= LIVE_DURATION_METADATA_STEP_MS) {
        this.queueMetadataPublish();
      }
    }
    this.positionMs = durationMs > 0 ? Math.min(positionMs, durationMs) : positionMs;
    this.speed = normalizedSpeed;
    if (!QBackgroundPlayback.sharedSession || !QBackgroundPlayback.sharedSessionActive ||
      QBackgroundPlayback.activeOwner !== this || this.timelineQueued) {
      return;
    }
    const elapsedSinceLast = now - this.lastTimelineUpdate;
    // Throttle routine playback timeline IPC to >= 3000ms (2500ms when paused) to prevent
    // HarmonyOS AVSession syncExecutor timeouts during rapid startup/playback ticks.
    if (!this.playing) {
      if (!jump || elapsedSinceLast < 2500) return;
    } else {
      if (!changed && (!jump || elapsedSinceLast < 3000)) return;
      if (changed && !jump && elapsedSinceLast < 1200) return;
    }
    this.timelineQueued = true;
    QBackgroundPlayback.enqueue(async () => {
      this.timelineQueued = false;
      if (QBackgroundPlayback.activeOwner === this && !this.closed) {
        await this.publishPlaybackState(this.playing);
      }
    });
  }

  reportEnd(): void {
    if (this.durationMs) {
      this.reportTimeline(this.durationMs / 1000, 0, this.speed);
    }
  }

  update(
    playing: boolean,
    title: string,
    preserveAudioSessionOrOptions: boolean | QBackgroundPlaybackUpdateOptions = false
  ): Promise<void> {
    if (this.closed && playing) return QBackgroundPlayback.sessionQueue;
    let preserveAudioSession = false;
    let nextOverride: QBackgroundPlaybackStateKind | undefined = undefined;
    if (typeof preserveAudioSessionOrOptions === 'boolean') {
      preserveAudioSession = preserveAudioSessionOrOptions;
    } else if (preserveAudioSessionOrOptions) {
      preserveAudioSession = preserveAudioSessionOrOptions.preserveAudioSession === true;
      if (preserveAudioSessionOrOptions.playbackStateOverride !== undefined) {
        nextOverride = preserveAudioSessionOrOptions.playbackStateOverride;
      } else if (preserveAudioSessionOrOptions.isBuffering === true) {
        nextOverride = 'prepare';
      }
    }
    const overrideChanged = this.playbackStateOverride !== nextOverride;
    this.playbackStateOverride = nextOverride;

    if (title && this.title !== title) {
      this.title = title;
      this.queueMetadataPublish();
    }
    let wasPreserved = false;
    let wasPausedByFocus = false;
    if (playing) {
      this.pausedByFocus = false;
      this.preservedOnPause = false;
      QBackgroundPlayback.cancelPendingTeardown();
      QBackgroundPlayback.activeOwner = this;
      AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, true);
    } else if (QBackgroundPlayback.activeOwner === this) {
      if (preserveAudioSession) {
        this.pausedByFocus = false;
        QBackgroundPlayback.cancelPendingTeardown();
        this.preservedOnPause = true;
        QBackgroundPlayback.armHandoffExpiry(this, this.context);
      } else {
        wasPreserved = this.preservedOnPause;
        this.preservedOnPause = false;
        if (!this.applyingFocusPause && this.pausedByFocus) {
          wasPausedByFocus = true;
          this.pausedByFocus = false;
        }
        clearTimeout(QBackgroundPlayback.handoffExpiryTimer);
        QBackgroundPlayback.handoffExpiryTimer = -1;
        if (!this.pausedByFocus) {
          AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
        }
      }
    }
    if (this.playing === playing) {
      if (playing && QBackgroundPlayback.activeOwner === this &&
        (!QBackgroundPlayback.audioSessionActive || !QBackgroundPlayback.sharedSessionActive ||
          QBackgroundPlayback.activeTaskId === undefined)) {
        return QBackgroundPlayback.enqueue(() => this.apply(true, false));
      }
      if (!playing && !preserveAudioSession && QBackgroundPlayback.activeOwner === this &&
        ((!this.pausedByFocus && (wasPreserved || wasPausedByFocus || QBackgroundPlayback.audioSessionActive ||
          QBackgroundPlayback.activeTaskId !== undefined)) || (wasPreserved && this.pausedByFocus))) {
        return QBackgroundPlayback.enqueue(() => this.apply(false, false));
      }
      if (overrideChanged && QBackgroundPlayback.activeOwner === this && !this.closed) {
        return QBackgroundPlayback.enqueue(async () => {
          if (QBackgroundPlayback.activeOwner === this && !this.closed) {
            await this.publishPlaybackState(playing);
          }
        });
      }
      return QBackgroundPlayback.sessionQueue;
    }
    this.playing = playing;
    this.preservedOnPause = !playing && preserveAudioSession;
    return QBackgroundPlayback.enqueue(() => this.apply(playing, preserveAudioSession));
  }

  confirmPlayback(): void {
    if (this.closed || !this.playing ||
      (QBackgroundPlayback.sharedSession && QBackgroundPlayback.sharedSessionActive &&
        QBackgroundPlayback.audioSessionActive && QBackgroundPlayback.activeTaskId !== undefined) ||
      this.refreshQueued) {
      return;
    }
    this.refreshQueued = true;
    QBackgroundPlayback.enqueue(async () => {
      try {
        if (!this.closed && this.playing && QBackgroundPlayback.activeOwner === this &&
          (!QBackgroundPlayback.sharedSession || !QBackgroundPlayback.sharedSessionActive ||
            !QBackgroundPlayback.audioSessionActive || QBackgroundPlayback.activeTaskId === undefined)) {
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
    this.playbackStateOverride = undefined;
    this.lastPublishedAvState = undefined;
    this.pausedByFocus = false;
    this.preservedOnPause = false;
    this.cancelCoverDebounce();
    this.coverLoadSeq++;
    this.coverLoadingUrl = '';
    this.artwork = undefined;
    if (this.decodedCoverPixelMap) {
      QBackgroundPlayback.releaseArtworkDeferred(this.decodedCoverPixelMap);
      this.decodedCoverPixelMap = undefined;
      this.decodedCoverUrl = '';
    }
    if (this.metadataDebounceTimer !== -1) {
      clearTimeout(this.metadataDebounceTimer);
      this.metadataDebounceTimer = -1;
    }
    if (QBackgroundPlayback.activeOwner === this) {
      QBackgroundPlayback.activeOwner = undefined;
      QBackgroundPlayback.stopWakeLockWatchdog();
      QBackgroundPlayback.releaseCpuWakeLock();
      QBackgroundPlayback.unregisterContinuousTaskCancelListener();
      clearTimeout(QBackgroundPlayback.handoffExpiryTimer);
      QBackgroundPlayback.handoffExpiryTimer = -1;
      AppStorage.setOrCreate(QBackgroundPlayback.playbackActiveKey, false);
      QBackgroundPlayback.scheduleSessionTeardown(CLOSE_SESSION_GRACE_MS);
      QBackgroundPlayback.scheduleStopContinuousTask(this.context, CLOSE_TASK_GRACE_MS);
    }
  }

  /**
   * Builds a strict HarmonyOS AVMetadata object WITHOUT any explicit `undefined` properties.
   * HarmonyOS NAPI checks `napi_has_named_property("mediaImage")` and throws error 401
   * if `mediaImage` is present with value `undefined`.
   */
  private buildMetadataPayload(): avSession.AVMetadata {
    const title = this.title || QBackgroundPlayback.appName;
    const metadata: avSession.AVMetadata = { assetId: this.assetId, title };
    if (this.artist) metadata.artist = this.artist;
    if (this.album) metadata.album = this.album;
    if (this.previousAssetId) metadata.previousAssetId = this.previousAssetId;
    if (this.nextAssetId) metadata.nextAssetId = this.nextAssetId;
    if (this.durationMs > 0) metadata.duration = this.durationMs;
    if (this.artwork !== undefined) {
      metadata.mediaImage = this.artwork;
    }
    return metadata;
  }

  private async publishMetadata(): Promise<void> {
    const session = QBackgroundPlayback.sharedSession;
    if (!session || !QBackgroundPlayback.sharedSessionActive || QBackgroundPlayback.activeOwner !== this) return;
    const title = this.title || QBackgroundPlayback.appName;
    const hasPixelMapArtwork = this.artwork !== undefined;
    const sig = `${this.assetId}|${title}|${this.artist}|${this.album}|${this.previousAssetId}|${this.nextAssetId}|${this.durationMs}|${hasPixelMapArtwork ? this.artworkVersion : 'none'}`;
    if (sig === this.lastMetadataSignature) return;
    const metadata = this.buildMetadataPayload();
    this.publishedDurationMs = this.durationMs;
    this.lastMetadataSignature = sig;
    await session.setAVMetadata(metadata);
  }

  private resolveAvPlaybackState(playing: boolean): avSession.PlaybackState {
    const ov = this.playbackStateOverride;
    if (ov === 'idle') {
      return avSession.PlaybackState.PLAYBACK_STATE_IDLE;
    }
    if (ov === 'prepare') {
      return avSession.PlaybackState.PLAYBACK_STATE_PREPARE;
    }
    if (ov === 'play') {
      return avSession.PlaybackState.PLAYBACK_STATE_PLAY;
    }
    if (ov === 'pause') {
      return avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
    }
    return playing
      ? avSession.PlaybackState.PLAYBACK_STATE_PLAY
      : avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
  }

  private async publishPlaybackState(playing: boolean): Promise<void> {
    const session = QBackgroundPlayback.sharedSession;
    if (!session || !QBackgroundPlayback.sharedSessionActive || QBackgroundPlayback.activeOwner !== this) return;
    const now = Date.now();
    const speed = Number.isFinite(this.speed) && this.speed > 0 ? this.speed : 1.0;
    const posMs = Math.max(0, this.positionMs);
    const resolvedState = this.resolveAvPlaybackState(playing);
    if (this.lastPublishedAvState === resolvedState &&
      this.lastPublishedPlaying === playing &&
      this.lastPublishedStateDurationMs === this.durationMs &&
      this.lastPublishedStateSpeed === speed &&
      this.lastPublishedStateFavorite === this.isFavorite &&
      (now - this.lastPublishedStateAt) < 30000) {
      const expectedPos = resolvedState === avSession.PlaybackState.PLAYBACK_STATE_PLAY
        ? this.lastPublishedStatePosMs + Math.round((now - this.lastPublishedStateAt) * speed)
        : this.lastPublishedStatePosMs;
      if (Math.abs(posMs - expectedPos) < 2000) return;
    }
    this.lastTimelineUpdate = now;
    this.lastPublishedPlaying = playing;
    this.lastPublishedAvState = resolvedState;
    this.lastPublishedStateAt = now;
    this.lastPublishedStatePosMs = posMs;
    this.lastPublishedStateSpeed = speed;
    this.lastPublishedStateDurationMs = this.durationMs;
    this.lastPublishedStateFavorite = this.isFavorite;
    const state: avSession.AVPlaybackState = {
      state: resolvedState,
      position: { elapsedTime: posMs, updateTime: now },
      speed
    };
    if (this.durationMs > 0) state.duration = this.durationMs;
    if (this.isFavorite !== undefined) state.isFavorite = this.isFavorite;
    await session.setAVPlaybackState(state);
  }

  private async apply(playing: boolean, preserveAudioSession: boolean): Promise<void> {
    if (!playing) {
      if (QBackgroundPlayback.activeOwner === this) {
        await this.publishPlaybackState(false).catch(() => {});
        if (!preserveAudioSession) {
          QBackgroundPlayback.stopWakeLockWatchdog();
          QBackgroundPlayback.releaseCpuWakeLock();
        }
        if (!preserveAudioSession && !this.pausedByFocus) {
          QBackgroundPlayback.scheduleDeactivateAudioSession(this, PAUSE_AUDIO_SESSION_GRACE_MS);
        }
        if (!preserveAudioSession) {
          QBackgroundPlayback.scheduleStopContinuousTask(
            this.context,
            this.pausedByFocus ? 120000 : PAUSE_TASK_GRACE_MS,
            this.pausedByFocus ? this : undefined
          );
        }
      }
      return;
    }
    if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) return;
    await QBackgroundPlayback.ensureAudioSessionActive();
    if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) return;
    const agent = await QBackgroundPlayback.buildLaunchAgent(this.context);
    const isColdSession = !QBackgroundPlayback.sharedSession;
    const sessionReadyPromise = (async (): Promise<void> => {
      if (!QBackgroundPlayback.sharedSession) {
        const session = await avSession.createAVSession(
          this.context,
          QBackgroundPlayback.sessionTag,
          QBackgroundPlayback.sessionType
        );
        try {
          session.on('play', () => QBackgroundPlayback.activeOwner?.control(true));
          session.on('pause', () => QBackgroundPlayback.activeOwner?.control(false));
          session.on('stop', () => {
            const owner = QBackgroundPlayback.activeOwner;
            if (!owner) return;
            if (owner.onStopHandler) {
              owner.onStopHandler();
            } else {
              owner.control(false);
            }
          });
          session.on('seek', (milliseconds: number) => QBackgroundPlayback.activeOwner?.seekTo?.(milliseconds / 1000));
          session.on('playNext', () => QBackgroundPlayback.activeOwner?.nextHandler?.());
          session.on('playPrevious', () => QBackgroundPlayback.activeOwner?.previousHandler?.());
          this.syncOptionalSessionHandlers(session);
          await session.setLaunchAbility(agent).catch(() => {});
          if (deviceInfo.sdkApiVersion >= 24) {
            try {
              await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY);
            } catch (_) {}
          }
          await session.activate();
          QBackgroundPlayback.sharedSession = session;
          QBackgroundPlayback.sharedSessionActive = true;
          AppStorage.setOrCreate(QBackgroundPlayback.sessionPinKey, session);
        } catch (error) {
          QBackgroundPlayback.resetOptionalHandlerFlags();
          await session.destroy().catch(() => {});
          throw new Error(String(error));
        }
      } else {
        this.syncOptionalSessionHandlers(QBackgroundPlayback.sharedSession);
        if (!QBackgroundPlayback.sharedSessionActive) {
          try {
            await QBackgroundPlayback.sharedSession.activate();
            QBackgroundPlayback.sharedSessionActive = true;
          } catch (_) {}
        }
      }
      // Cancel any pending debounced metadata publish since we are publishing now,
      // and stamp lastTimelineUpdate before awaiting so concurrent reportTimeline() calls
      // do not queue a back-to-back SetAVPlaybackState IPC right behind this one.
      if (this.metadataDebounceTimer !== -1) {
        clearTimeout(this.metadataDebounceTimer);
        this.metadataDebounceTimer = -1;
      }
      this.lastTimelineUpdate = Date.now();
      await this.publishMetadata().catch(() => {});
      await this.publishPlaybackState(true).catch(() => {});
      if (this.artworkUrl && this.artworkUrl !== this.decodedCoverUrl) {
        this.startAsyncCoverDecode(this.artworkUrl);
      }
    })();

    if (isColdSession) {
      // Cold AVSession creation: serialize startContinuousTask strictly AFTER initial
      // activate + publishPlaybackState so HarmonyOS av_session never hits
      // SetAVPlaybackState syncExecutor timeout under concurrent backgroundTaskManager IPC.
      await sessionReadyPromise;
      if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) return;
      if (QBackgroundPlayback.holdCpuWakeLock) {
        QBackgroundPlayback.registerContinuousTaskCancelListener();
        await QBackgroundPlayback.ensureCpuWakeLockHeld();
        if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) {
          QBackgroundPlayback.stopWakeLockWatchdog();
          QBackgroundPlayback.releaseCpuWakeLock();
          return;
        }
        QBackgroundPlayback.startWakeLockWatchdog();
      }
      if (QBackgroundPlayback.activeTaskId === undefined) {
        try {
          await QBackgroundPlayback.startContinuousTask(this.context, agent);
        } catch (error) {
          hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'Cold background audio task failed code=%{public}s',
            String((error as BusinessError).code ?? error));
          if (this.playing && !this.closed && QBackgroundPlayback.activeOwner === this &&
            QBackgroundPlayback.activeTaskId === undefined) {
            await QBackgroundPlayback.startContinuousTask(this.context, agent).catch(() => {});
          }
        }
      }
    } else {
      // Warm AVSession reuse: launch continuous task in parallel with session refresh so
      // rapid foreground-to-background transitions never stall waiting for AVSession IPCs.
      if (QBackgroundPlayback.holdCpuWakeLock) {
        QBackgroundPlayback.registerContinuousTaskCancelListener();
      }
      const continuousTaskPromise = QBackgroundPlayback.startContinuousTask(this.context, agent)
        .catch((error: BusinessError) => {
          hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'Parallel background audio task failed code=%{public}s',
            String(error.code ?? error));
        });
      const wakeLockPromise = QBackgroundPlayback.holdCpuWakeLock
        ? QBackgroundPlayback.ensureCpuWakeLockHeld()
        : Promise.resolve();
      await Promise.all([continuousTaskPromise, sessionReadyPromise, wakeLockPromise]);
      if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) {
        if (QBackgroundPlayback.holdCpuWakeLock) {
          QBackgroundPlayback.stopWakeLockWatchdog();
          QBackgroundPlayback.releaseCpuWakeLock();
        }
        return;
      }
      if (QBackgroundPlayback.holdCpuWakeLock) {
        QBackgroundPlayback.startWakeLockWatchdog();
      }
      if (QBackgroundPlayback.activeTaskId === undefined) {
        await QBackgroundPlayback.startContinuousTask(this.context, agent);
      }
    }
  }
}
