// @qseries/qnetworkkit — Public API Barrel Export

export const QNETWORKKIT_VERSION: string = '1.3.0';

export {
  QParsedHttpUrl,
  parseStrictHttpUrl,
  resolveSafeHttpUrl,
  extractDisplayHost,
  isNonCanonicalNumericHost,
  parseCanonicalIpv4,
  isForbiddenIpv4,
  parseIpv6Hextets,
  isForbiddenIpv6,
  isFakeIpAddress,
  isValidPublicHttpsUrl,
  resolveRedirectUrl,
  normalizeHeaders,
  getHeaderCaseInsensitive,
  splitSetCookieHeaders,
  redactSecretsInText,
  redactUrlForLog
} from './src/main/ets/QUrlUtils';

export {
  QRetryConfig,
  QCooldownReason,
  QCooldownEntry,
  QCooldownPolicy,
  QNET_DEFAULT_RETRY_STATUSES,
  isIdempotentHttpMethod,
  isRetryableHttpStatus,
  parseRetryAfterMs,
  computeBackoffDelayMs,
  isTimeoutErrorMessage,
  QCooldownTracker
} from './src/main/ets/QRetryPolicy';

export {
  QHttpMethod,
  QHttpProxyConfigurer,
  QHttpPoolOptions,
  QHttpRequestOptions,
  QHttpTextResponse,
  QHttpBufferResponse,
  QHttpTraceEvent,
  QHttpTraceListener,
  QHttpPool
} from './src/main/ets/QHttpPool';

export {
  QDiskCacheEntry,
  QDiskCacheStats,
  QDiskLruCacheConfig,
  sanitizeDiskCacheKey,
  isValidImageMagic,
  selectDiskLruEvictions,
  QDiskLruCache
} from './src/main/ets/QDiskLruCache';

export {
  QNetworkTier,
  QNetworkStatus,
  QNetworkChangeListener,
  QNetMonitor
} from './src/main/ets/QNetMonitor';
