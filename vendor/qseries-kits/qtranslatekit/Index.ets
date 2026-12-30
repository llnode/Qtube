// @qseries/qtranslatekit — Public API Barrel Export

export const QTRANSLATEKIT_VERSION: string = '1.2.1';

export {
  QTranslateProvider,
  QTranslateProviderOrNone,
  QTranslateTargetLanguage,
  QTRANSLATE_DEFAULT_OPENAI_MODEL,
  QTRANSLATE_DEFAULT_PROVIDERS,
  QTRANSLATE_TARGET_LANGUAGES,
  QOpenAiTranslateOptions,
  QOpenAiUrlValidationResult,
  QTranslateConfig,
  QTranslateRequestOptions,
  QTranslateBatchItem,
  QTranslateSingleResult,
  QTranslateBatchItemResult,
  QTranslateBatchResult,
  QTranslateTestResult,
  IQTranslateCacheStore,
  QBingSession,
  QTranslateChunk,
  QParsedGoogleTranslation,
  QParsedBingTranslation,
  QParsedMyMemoryTranslation,
  QOpenAiChatMessage,
  QOpenAiChatPayload
} from './src/main/ets/QTranslateTypes';

export {
  normalizeTranslateTarget,
  resolveTargetLocale,
  toGoogleLangCode,
  toBingLangCode,
  toMyMemoryLangCode,
  languagePromptName,
  isSameLanguagePair,
  shouldSkipTranslationForText,
  fnv1aHashHex,
  fnv1aHashHexAlt,
  dualHashHex,
  hashTextList,
  buildTranslateCacheKey,
  sanitizeForBatch,
  chunkTextsForTranslation,
  splitTranslatedBatch,
  splitLongTextForMyMemory,
  parseGoogleGtxResponse,
  parseGoogleClients5BatchResponse,
  parseGoogleClients5Response,
  decodeBasicHtmlEntities,
  parseMyMemoryResponse,
  normalizeBingOrigin,
  isBingHostUrl,
  extractBingCookieHeader,
  parseBingSessionHtml,
  buildBingTranslateUrl,
  buildBingTranslateFormBody,
  parseBingTranslateResponse,
  isPrivateLanHost,
  isPrivateOrLocalEndpoint,
  validateOpenAiCompletionsUrl,
  normalizeOpenAiCompletionsUrl,
  isLoopbackOpenAiUrl,
  buildOpenAiSingleTextPayload,
  buildOpenAiBatchPayload,
  stripThinkAndCodeFence,
  parseOpenAiSingleTextResponse,
  parseOpenAiBatchResponse,
  extractOpenAiErrorMessage,
  isOpenAiQuotaExhaustedBody
} from './src/main/ets/QTranslatePolicy';

export {
  BING_DESKTOP_USER_AGENT,
  QBingSessionManager
} from './src/main/ets/QBingSessionManager';

export {
  QTranslateClientOptions,
  QTranslateClient
} from './src/main/ets/QTranslateClient';
