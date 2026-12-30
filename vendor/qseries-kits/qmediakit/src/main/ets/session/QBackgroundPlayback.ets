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
import { BusinessError } from '@kit.BasicServicesKit';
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

export interface QBackgroundPlaybackConfig {
  /** Display app name fallback when media title is empty (e.g. 'Qflix', 'Qtube', 'Musique', 'Qast'). */
  appName: string;
  /** AVSession tag string (defaults to appName). */
  sessionTag?: string;
  /** Session media kind ('video' or 'audio', default 'video'). */
  sessionType?: avSession.AVSessionType;
  /** Launch UIAbility name for WantAgent (default 'EntryAbility'). */
  abilityName?: string;
  /** AppStorage boolean key tracking active background playback (e.g. 'qflixPlaybackActive'). */
  playbackActiveStorageKey?: string;
  /** AppStorage key pinning the live AVSession against GC. */
  sessionPinStorageKey?: string;
  /** Hilog tag (default 'QMediaBgPlay'). */
  logTag?: string;
}

export interface QBackgroundPlaybackHandlers {
  control: (playing: boolean) => void;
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
  private static abilityName: string = 'EntryAbility';
  private static playbackActiveKey: string = 'qmediaPlaybackActive';
  private static sessionPinKey: string = '__qmedia_avsession_pin';
  private static logTag: string = 'QMediaBgPlay';

  private static activeTaskId?: number;
  private static startingTask?: Promise<void>;
  private static activeOwner?: QBackgroundPlayback;
  private static stopTaskTimer: number = -1;
  private static teardownSessionTimer: number = -1;
  private static deactivateAudioTimer: number = -1;
  private static handoffExpiryTimer: number = -1;
  private static audioSessionManager?: audio.AudioSessionManager;
  private static audioSessionActive: boolean = false;
  private static audioListenersRegistered: boolean = false;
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

  private playing: boolean = false;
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
  private isFavorite?: boolean;
  private durationMs: number = 0;
  private publishedDurationMs: number = 0;
  private positionMs: number = 0;
  private speed: number = 1;
  private lastTimelineUpdate: number = 0;
  private lastPublishedPlaying?: boolean;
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
  }

  constructor(context: common.UIAbilityContext, assetId: string, handlers: QBackgroundPlaybackHandlers) {
    this.context = context;
    this.assetId = assetId;
    this.control = handlers.control;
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
  static async decodeCoverPixelMapSafe(url: string): Promise<image.PixelMap | undefined> {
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
          reqHeaders['Accept'] = 'image/jpeg, image/png, image/webp, image/gif';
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

  static shutdown(context: common.UIAbilityContext): void {
    QBackgroundPlayback.cancelPendingTeardown();
    const prevOwner = QBackgroundPlayback.activeOwner;
    QBackgroundPlayback.activeOwner = undefined;
    let ownerCoverPm: image.PixelMap | undefined = undefined;
    if (prevOwner) {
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
        manager.on('audioSessionStateChanged', QBackgroundPlayback.onAudioSessionStateChanged);
        QBackgroundPlayback.audioListenersRegistered = true;
      }
      if (alreadyActive) return;
      try {
        manager.setAudioSessionScene(audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA);
      } catch (_) {}
      const strategy: audio.AudioSessionStrategy = {
        concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT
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
    if (releaseListeners && QBackgroundPlayback.audioListenersRegistered) {
      try {
        manager.off('audioSessionDeactivated', QBackgroundPlayback.onAudioSessionDeactivated);
        manager.off('audioSessionStateChanged', QBackgroundPlayback.onAudioSessionStateChanged);
      } catch (_) {}
      QBackgroundPlayback.audioListenersRegistered = false;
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
    const seq = ++this.coverLoadSeq;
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
    this.assetId = assetId;
    this.title = title;
    this.artist = '';
    this.album = '';
    this.previousAssetId = '';
    this.nextAssetId = '';
    this.artwork = undefined;
    this.artworkUrl = '';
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
          this.coverLoadSeq++;
          this.coverLoadingUrl = '';
          textChanged = true;
        }
        shouldTriggerAsyncCover = true;
      }
    } else {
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

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1, isLive: boolean = false): void {
    if (!Number.isFinite(seconds) || seconds < 0) return;
    const durationMs = isLive
      ? 0
      : (Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) : this.durationMs);
    const normalizedSpeed = Number.isFinite(speed) && speed > 0 ? speed : 1;
    const durationChanged = durationMs !== this.durationMs;
    const changed = durationChanged || normalizedSpeed !== this.speed;
    const positionMs = Math.round(seconds * 1000);
    const jump = Math.abs(positionMs - this.positionMs) >= 2000;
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
    const now = Date.now();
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

  update(playing: boolean, title: string, preserveAudioSession: boolean = false): Promise<void> {
    if (this.closed && playing) return QBackgroundPlayback.sessionQueue;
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
    this.pausedByFocus = false;
    this.preservedOnPause = false;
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

  private async publishPlaybackState(playing: boolean): Promise<void> {
    const session = QBackgroundPlayback.sharedSession;
    if (!session || !QBackgroundPlayback.sharedSessionActive || QBackgroundPlayback.activeOwner !== this) return;
    const now = Date.now();
    const speed = Number.isFinite(this.speed) && this.speed > 0 ? this.speed : 1;
    const posMs = Math.max(0, this.positionMs);
    if (this.lastPublishedPlaying === playing &&
      this.lastPublishedStateDurationMs === this.durationMs &&
      this.lastPublishedStateSpeed === speed &&
      this.lastPublishedStateFavorite === this.isFavorite &&
      (now - this.lastPublishedStateAt) < 2500) {
      const expectedPos = playing
        ? this.lastPublishedStatePosMs + Math.round((now - this.lastPublishedStateAt) * speed)
        : this.lastPublishedStatePosMs;
      if (Math.abs(posMs - expectedPos) < 2000) return;
    }
    this.lastTimelineUpdate = now;
    this.lastPublishedPlaying = playing;
    this.lastPublishedStateAt = now;
    this.lastPublishedStatePosMs = posMs;
    this.lastPublishedStateSpeed = speed;
    this.lastPublishedStateDurationMs = this.durationMs;
    this.lastPublishedStateFavorite = this.isFavorite;
    const state: avSession.AVPlaybackState = {
      state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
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
          session.on('stop', () => QBackgroundPlayback.activeOwner?.control(false));
          session.on('seek', (milliseconds: number) => QBackgroundPlayback.activeOwner?.seekTo?.(milliseconds / 1000));
          session.on('playNext', () => QBackgroundPlayback.activeOwner?.nextHandler?.());
          session.on('playPrevious', () => QBackgroundPlayback.activeOwner?.previousHandler?.());
          this.syncOptionalSessionHandlers(session);
          await session.setLaunchAbility(agent).catch(() => {});
          await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY).catch(() => {});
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
      const continuousTaskPromise = QBackgroundPlayback.startContinuousTask(this.context, agent)
        .catch((error: BusinessError) => {
          hilog.warn(DOMAIN, QBackgroundPlayback.logTag, 'Parallel background audio task failed code=%{public}s',
            String(error.code ?? error));
        });
      await Promise.all([continuousTaskPromise, sessionReadyPromise]);
      if (!this.playing || this.closed || QBackgroundPlayback.activeOwner !== this) return;
      if (QBackgroundPlayback.activeTaskId === undefined) {
        await QBackgroundPlayback.startContinuousTask(this.context, agent);
      }
    }
  }
}
