// @qseries/qmediakit — Public API Barrel Export

export const QMEDIAKIT_VERSION: string = '1.5.1';

// 1. Unified Player Contract & Multi-Backend Controller (V1 + V2 Dual Ergonomics)
export {
  QMediaBackendKind,
  QMediaFitMode,
  QMediaCapabilities,
  QMediaTrackDescriptor,
  QMediaSource,
  QMediaRefreshedSource,
  QMediaStreamRefresher,
  QMediaSnapshot,
  createEmptyMediaSnapshot,
  QMediaPlaybackState,
  QMediaBackendCallbacks,
  IQMediaBackend,
  QMediaMpvSample,
  QMediaMpvBridge,
  QMediaNativeSnapshot,
  QMediaNativeEngineBridge
} from './src/main/ets/core/QMediaTypes';

export {
  QMediaSnapshotListener,
  QMediaControllerEvents,
  QMediaAudioDelaySource,
  QMediaPlayerController
} from './src/main/ets/core/QMediaPlayerController';

export {
  QAvPlayerOptions,
  QAvPlayerBackend
} from './src/main/ets/backends/QAvPlayerBackend';

export {
  QMpvBackendOptions,
  QMpvBackendAdapter
} from './src/main/ets/backends/QMpvBackendAdapter';

export {
  QNativeEngineOptions,
  QNativeEngineAdapter
} from './src/main/ets/backends/QNativeEngineAdapter';

// 2. Audio/Video Sync, Media Video Geometry, Gestures, Subtitles, Thermal & Surface Pool
export {
  QAudioRouteKind,
  QAudioDelayListener,
  QMediaDelayCallback,
  QAudioSyncConfig,
  classifyAudioRouteKind,
  computeAutoAudioDelayMs,
  QAudioSyncDelayAdapter,
  QAudioSyncManager
} from './src/main/ets/sync/QAudioSyncManager';

export {
  QVideoSurfaceRect,
  QEvenVideoSurfaceBox,
  computeVideoSurfaceRect,
  computeEvenVideoSurfaceBox
} from './src/main/ets/policy/QMediaVideoGeometry';

export {
  QVerticalGestureSide,
  QDoubleTapSeekSide,
  QSpeedHoldZone,
  QSpeedHoldReserves,
  QMEDIA_LEFT_BRIGHTNESS_ZONE_RATIO,
  QMEDIA_RIGHT_VOLUME_ZONE_RATIO,
  QMEDIA_DOUBLE_TAP_SEEK_SECONDS,
  QMEDIA_DOUBLE_TAP_BACK_ZONE_RATIO,
  QMEDIA_DOUBLE_TAP_FORWARD_ZONE_RATIO,
  QMEDIA_MIN_WINDOW_BRIGHTNESS,
  QMEDIA_MAX_WINDOW_BRIGHTNESS,
  QMEDIA_DEFAULT_BRIGHTNESS_START,
  QMEDIA_DEFAULT_SWIPE_COOLDOWN_MS,
  QMEDIA_DEFAULT_TAP_SLOP_VP,
  SIDE_SPEED_HOLD_EDGE_RATIO,
  SIDE_SPEED_HOLD_DURATION_MS,
  SIDE_SPEED_HOLD_RATE,
  classifyDoubleTapSeekZone,
  verticalGestureSpan,
  classifyVerticalGestureZone,
  computeBrightnessFromDrag,
  computeVolumeFromDrag,
  volumePercent,
  computeSpeedHoldReserves,
  resolveSideSpeedHoldZone,
  QSwipeTapGuard
} from './src/main/ets/policy/QPlayerGesturePolicy';

export {
  QSubtitleCue,
  QSubtitleTrackOption,
  QSubtitleFetchOptions,
  decodeSubtitleEntities,
  cleanSubtitleCueText,
  parseTtmlXml,
  parseSubtitleText,
  lookupActiveCueText,
  selectBestSubtitleTrack,
  decodeSubtitleBytes,
  fetchSubtitleCues
} from './src/main/ets/subtitle/QSubtitleEngine';

export {
  QThermalTier,
  QThermalListener,
  QThermalBudgetSource,
  mapThermalLevelToTier,
  QThermalGuard
} from './src/main/ets/policy/QThermalGuard';

export {
  QFeedPoolDelegate,
  QPlayerPoolConfig,
  QPlayerPoolCoordinator
} from './src/main/ets/policy/QPlayerPoolCoordinator';

// 3. Adaptive Preloader & Watch/Listen Progress Store
export {
  QNetworkTier,
  QPreloadProfile,
  QDiskIndexEntry,
  baseProfileForNetwork,
  applyThermalBudgetToPreload,
  sanitizePreloadCacheKey,
  isValidIsoBmffHeader,
  selectLruEvictions
} from './src/main/ets/preload/QPreloadPolicy';

export {
  QMediaPreloadItem,
  QMediaPreloadCacheStats,
  QMediaPreloadPrioritizeOptions,
  QMediaPreloaderConfig,
  QMediaPreloader
} from './src/main/ets/preload/QMediaPreloader';

export {
  QSavedProgressEntry,
  QProgressStoreOptions,
  QPlaybackProgressStore
} from './src/main/ets/storage/QPlaybackProgressStore';

// 4. Video & Audio Media Session & Background Playback
export {
  QBackgroundPlaybackConfig,
  QBackgroundPlaybackHandlers,
  QBackgroundPlaybackStateKind,
  QBackgroundPlaybackUpdateOptions,
  QMediaPresentation,
  QBackgroundPlayback
} from './src/main/ets/session/QBackgroundPlayback';

// 5. Token-Authenticated Loopback HTTP/1.1 Range Media Proxy
export {
  QProxyHttpRequestHead,
  QByteRangeSpec,
  QResolvedByteRange,
  QProxyResponseHeaderOptions,
  QLocalMediaProxyRoute,
  QRegisteredStreamEntry,
  QParsedStreamRequestTarget,
  QProxyRouteLookupResult,
  constantTimeEquals,
  isLoopbackOrSelfProxyHost,
  isAllowedUpstreamProxyUrl,
  isSameHttpOrigin,
  stripSensitiveCrossOriginHeaders,
  parseHttpRequestHead,
  parseByteRangeHeader,
  resolveByteRange,
  clampUpstreamRangeHeader,
  parseContentRangeTotal,
  httpStatusReason,
  buildHttpResponseHeader,
  parseStreamRequestTarget,
  QLocalMediaProxyRegistry
} from './src/main/ets/proxy/QLocalMediaProxyCodec';

export {
  QLocalMediaProxyOptions,
  QLocalMediaProxy
} from './src/main/ets/proxy/QLocalMediaProxy';
