// @qseries/qtranslatekit — Public types, provider identifiers, cache store adapter & language roster.
// Pure TypeScript (zero @kit.* imports).

export type QTranslateProvider =
  'google_gtx'
  | 'google_clients5'
  | 'bing'
  | 'mymemory'
  | 'openai_compatible';

export type QTranslateProviderOrNone = QTranslateProvider | 'none';

export interface QTranslateTargetLanguage {
  code: string;
  nativeName: string;
  promptName: string;
  googleCode: string;
  bingCode: string;
  myMemoryCode: string;
}

export const QTRANSLATE_DEFAULT_OPENAI_MODEL: string = 'gpt-4o-mini';

export const QTRANSLATE_DEFAULT_PROVIDERS: QTranslateProvider[] = [
  'google_gtx',
  'bing',
  'mymemory'
];

export const QTRANSLATE_TARGET_LANGUAGES: QTranslateTargetLanguage[] = [
  { code: 'zh-Hans', nativeName: '简体中文', promptName: 'Simplified Chinese', googleCode: 'zh-CN', bingCode: 'zh-Hans', myMemoryCode: 'zh-CN' },
  { code: 'zh-Hant', nativeName: '繁體中文', promptName: 'Traditional Chinese', googleCode: 'zh-TW', bingCode: 'zh-Hant', myMemoryCode: 'zh-TW' },
  { code: 'en-US', nativeName: 'English (US)', promptName: 'American English', googleCode: 'en', bingCode: 'en', myMemoryCode: 'en' },
  { code: 'en-GB', nativeName: 'English (UK)', promptName: 'British English', googleCode: 'en', bingCode: 'en', myMemoryCode: 'en-GB' },
  { code: 'fr-FR', nativeName: 'Français', promptName: 'French', googleCode: 'fr', bingCode: 'fr', myMemoryCode: 'fr' },
  { code: 'de-DE', nativeName: 'Deutsch', promptName: 'German', googleCode: 'de', bingCode: 'de', myMemoryCode: 'de' },
  { code: 'ja-JP', nativeName: '日本語', promptName: 'Japanese', googleCode: 'ja', bingCode: 'ja', myMemoryCode: 'ja' },
  { code: 'ko-KR', nativeName: '한국어', promptName: 'Korean', googleCode: 'ko', bingCode: 'ko', myMemoryCode: 'ko' },
  { code: 'it-IT', nativeName: 'Italiano', promptName: 'Italian', googleCode: 'it', bingCode: 'it', myMemoryCode: 'it' },
  { code: 'nl-NL', nativeName: 'Nederlands', promptName: 'Dutch', googleCode: 'nl', bingCode: 'nl', myMemoryCode: 'nl' },
  { code: 'es-ES', nativeName: 'Español', promptName: 'Spanish', googleCode: 'es', bingCode: 'es', myMemoryCode: 'es' },
  { code: 'es-419', nativeName: 'Español (Latinoamérica)', promptName: 'Latin American Spanish', googleCode: 'es', bingCode: 'es', myMemoryCode: 'es' },
  { code: 'pt-PT', nativeName: 'Português', promptName: 'Portuguese', googleCode: 'pt', bingCode: 'pt-PT', myMemoryCode: 'pt' },
  { code: 'pt-BR', nativeName: 'Português (Brasil)', promptName: 'Brazilian Portuguese', googleCode: 'pt', bingCode: 'pt', myMemoryCode: 'pt-BR' },
  { code: 'ar', nativeName: 'العربية', promptName: 'Arabic', googleCode: 'ar', bingCode: 'ar', myMemoryCode: 'ar' },
  { code: 'id-ID', nativeName: 'Bahasa Indonesia', promptName: 'Indonesian', googleCode: 'id', bingCode: 'id', myMemoryCode: 'id' },
  { code: 'vi-VN', nativeName: 'Tiếng Việt', promptName: 'Vietnamese', googleCode: 'vi', bingCode: 'vi', myMemoryCode: 'vi' },
  { code: 'th-TH', nativeName: 'ไทย', promptName: 'Thai', googleCode: 'th', bingCode: 'th', myMemoryCode: 'th' },
  { code: 'ms-MY', nativeName: 'Bahasa Melayu', promptName: 'Malay', googleCode: 'ms', bingCode: 'ms', myMemoryCode: 'ms' },
  { code: 'fil-PH', nativeName: 'Filipino', promptName: 'Filipino', googleCode: 'tl', bingCode: 'fil', myMemoryCode: 'tl' },
  { code: 'sw', nativeName: 'Kiswahili', promptName: 'Swahili', googleCode: 'sw', bingCode: 'sw', myMemoryCode: 'sw' },
  { code: 'ru-RU', nativeName: 'Русский', promptName: 'Russian', googleCode: 'ru', bingCode: 'ru', myMemoryCode: 'ru' },
  { code: 'pl-PL', nativeName: 'Polski', promptName: 'Polish', googleCode: 'pl', bingCode: 'pl', myMemoryCode: 'pl' },
  { code: 'tr-TR', nativeName: 'Türkçe', promptName: 'Turkish', googleCode: 'tr', bingCode: 'tr', myMemoryCode: 'tr' }
];

export interface QOpenAiTranslateOptions {
  baseUrl: string;
  apiKey?: string;
  model?: string;
  systemPrompt?: string;
  temperature?: number;
  /** When true, permits plain HTTP to loopback / RFC 1918 / CGNAT / `.local` LAN endpoints (default `false`). */
  allowLanHttp?: boolean;
  /** When true, permits empty API key even on non-loopback endpoints (default `false`). */
  allowEmptyApiKey?: boolean;
  /** When true and translating a single text, sends a plain-text prompt instead of a JSON-array batch prompt. */
  plainSingleText?: boolean;
}

export interface QOpenAiUrlValidationResult {
  ok: boolean;
  normalizedUrl: string;
  errorCode: string;
}

export interface QTranslateConfig {
  /** Ordered provider fallback chain; defaults to `['google_gtx', 'bing', 'mymemory']`. */
  providers?: QTranslateProvider[];
  /** Target locale (e.g. 'zh-Hans', 'en-US', or 'auto' combined with `uiLocale`). */
  targetLocale: string;
  /** Optional UI locale used when `targetLocale` is `'auto'`. */
  uiLocale?: string;
  /** Optional source language hint (e.g. 'en', 'ja', 'fr', 'zh-CN'). */
  sourceLangHint?: string;
  /** OpenAI-compatible provider settings when `'openai_compatible'` is in `providers`. */
  openai?: QOpenAiTranslateOptions;
  /** Max characters per batch chunk (defaults to 2400 for OpenAI, 1400 for built-in). */
  maxChunkChars?: number;
  /** Max items per batch chunk (defaults to 14 for OpenAI, 10 for built-in). */
  maxChunkItems?: number;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
  openaiConnectTimeoutMs?: number;
  openaiReadTimeoutMs?: number;
  bypassCache?: boolean;
  /** When true, bypasses active cooldown checks (useful for manual "Test Connection" probes). */
  manualProbe?: boolean;
  /**
   * When true (default), applies `shouldSkipTranslationForText` to skip already-target-language
   * or non-letter strings. Set false to force explicit translation (e.g. Zh-Hans <-> Zh-Hant).
   */
  skipLanguageGuard?: boolean;
  /**
   * When true, preserves intra-item `\n` newlines rather than collapsing them to spaces.
   * Defaults to `true` for single-item requests and native multi-`q=` requests (`google_clients5`).
   */
  preserveNewlines?: boolean;
  httpPoolName?: string;
}

export type QTranslateRequestOptions = QTranslateConfig;

export interface QTranslateBatchItem {
  id?: string;
  text: string;
  sourceLangHint?: string;
}

export interface QTranslateSingleResult {
  ok: boolean;
  text: string;
  provider: QTranslateProviderOrNone;
  targetLocale: string;
  detectedSourceLang: string;
  sameLanguage?: boolean;
  fromCache: boolean;
  skipped: boolean;
  error: string;
  rateLimited: boolean;
  quotaExhausted: boolean;
  cooldownActive: boolean;
}

export interface QTranslateBatchItemResult {
  id?: string;
  original: string;
  translated: string;
  provider: QTranslateProviderOrNone;
  detectedSourceLang?: string;
  sameLanguage?: boolean;
  fromCache: boolean;
  skipped: boolean;
  ok: boolean;
}

export interface QTranslateBatchResult {
  ok: boolean;
  partial: boolean;
  provider: QTranslateProviderOrNone;
  targetLocale: string;
  items: QTranslateBatchItemResult[];
  translatedCount: number;
  skippedCount: number;
  cachedCount: number;
  failedCount: number;
  error: string;
  rateLimited: boolean;
  quotaExhausted: boolean;
  cooldownActive: boolean;
}

export interface QTranslateTestResult {
  ok: boolean;
  provider: QTranslateProviderOrNone;
  targetLocale: string;
  sampleSource: string;
  sampleTranslated: string;
  latencyMs: number;
  error: string;
}

/**
 * Optional persistent cache adapter (e.g. HarmonyOS preferences, SQLite, or QDiskLruCache)
 * layered behind `QTranslateClient`'s bounded in-memory LRU cache.
 */
export interface IQTranslateCacheStore {
  get(key: string): Promise<string | null> | string | null;
  set(key: string, value: string): Promise<void> | void;
  delete?(key: string): Promise<void> | void;
  clear?(): Promise<void> | void;
}

export interface QBingSession {
  origin: string;
  ig: string;
  iid: string;
  key: string;
  token: string;
  expiresAtMs: number;
  cookieHeader: string;
}

export interface QTranslateChunk {
  indices: number[];
  texts: string[];
}

export interface QParsedGoogleTranslation {
  text: string;
  detectedLang: string;
}

export interface QParsedBingTranslation {
  text: string;
  detectedLang: string;
  isSessionError: boolean;
  captchaRequired: boolean;
}

export interface QParsedMyMemoryTranslation {
  ok: boolean;
  text: string;
  quotaFinished: boolean;
  error: string;
}

export interface QOpenAiChatMessage {
  role: 'system' | 'user';
  content: string;
}

export interface QOpenAiChatPayload {
  model: string;
  temperature: number;
  messages: QOpenAiChatMessage[];
}
