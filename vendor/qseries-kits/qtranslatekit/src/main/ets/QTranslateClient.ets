// @qseries/qtranslatekit — Production-hardened unified multi-provider translation client.
// Powered by QHttpPool + QCooldownTracker (@qseries/qnetworkkit) with race-safe BUG-000424
// protection, ordered provider fallback, bounded LRU + pluggable disk cache, and single-flight dedup.

import {
  getHeaderCaseInsensitive,
  isTimeoutErrorMessage,
  parseRetryAfterMs,
  QCooldownPolicy,
  QCooldownTracker,
  QHttpPool,
  QHttpProxyConfigurer,
  redactSecretsInText
} from '@qseries/qnetworkkit';
import { BING_DESKTOP_USER_AGENT, QBingSessionManager } from './QBingSessionManager';
import {
  buildBingTranslateFormBody,
  buildBingTranslateUrl,
  buildOpenAiBatchPayload,
  buildOpenAiSingleTextPayload,
  buildTranslateCacheKey,
  chunkTextsForTranslation,
  dualHashHex,
  extractOpenAiErrorMessage,
  hashTextList,
  isLoopbackOpenAiUrl,
  isOpenAiQuotaExhaustedBody,
  isSameLanguagePair,
  normalizeOpenAiCompletionsUrl,
  parseBingTranslateResponse,
  parseGoogleClients5BatchResponse,
  parseGoogleGtxResponse,
  parseMyMemoryResponse,
  parseOpenAiBatchResponse,
  parseOpenAiSingleTextResponse,
  resolveTargetLocale,
  sanitizeForBatch,
  shouldSkipTranslationForText,
  splitLongTextForMyMemory,
  splitTranslatedBatch,
  toGoogleLangCode,
  toMyMemoryLangCode
} from './QTranslatePolicy';
import {
  IQTranslateCacheStore,
  QParsedGoogleTranslation,
  QTranslateBatchItem,
  QTranslateBatchItemResult,
  QTranslateBatchResult,
  QTranslateConfig,
  QTranslateProvider,
  QTranslateProviderOrNone,
  QTranslateSingleResult,
  QTranslateTestResult,
  QTRANSLATE_DEFAULT_OPENAI_MODEL,
  QTRANSLATE_DEFAULT_PROVIDERS
} from './QTranslateTypes';

const GOOGLE_GTX_ENDPOINT: string = 'https://translate.googleapis.com/translate_a/single';
const GOOGLE_CLIENTS5_ENDPOINT: string = 'https://clients5.google.com/translate_a/t';
const MYMEMORY_ENDPOINT: string = 'https://api.mymemory.translated.net/get';

const DEFAULT_MAX_CACHE_ENTRIES: number = 1500;
const BING_MAX_TEXT_CHARS: number = 1000;
const DEFAULT_CONNECT_TIMEOUT_MS: number = 5000;
const DEFAULT_READ_TIMEOUT_MS: number = 8000;
const DEFAULT_OPENAI_CONNECT_TIMEOUT_MS: number = 10000;
const DEFAULT_OPENAI_READ_TIMEOUT_MS: number = 26000;
const DEFAULT_RATE_LIMIT_BASE_MS: number = 30 * 1000;
const DEFAULT_RATE_LIMIT_MAX_MS: number = 5 * 60 * 1000;
const DEFAULT_QUOTA_COOLDOWN_MS: number = 30 * 60 * 1000;
const DEFAULT_TIMEOUT_COOLDOWN_MS: number = 15 * 1000;

export interface QTranslateClientOptions {
  maxCacheEntries?: number;
  cacheStore?: IQTranslateCacheStore;
  cooldownPolicy?: QCooldownPolicy;
  httpPoolName?: string;
  bingSessionManager?: QBingSessionManager;
  applyHttpProxy?: QHttpProxyConfigurer;
  clock?: () => number;
}

interface ProviderBatchOutcome {
  ok: boolean;
  provider: QTranslateProviderOrNone;
  items: string[];
  detectedSourceLang: string;
  detectedSourceLangs?: string[];
  error: string;
  attempted: boolean;
  rateLimited: boolean;
  quotaExhausted: boolean;
  cooldownActive: boolean;
  abortRemainingChunks: boolean;
}

interface CachedTranslationEntry {
  text: string;
  detectedSourceLang: string;
}

interface BingSplitSegment {
  text: string;
  joinerBefore: string;
}

type PreserveNewlinesMode = 'auto' | 'always' | 'never';

function normalizeTextPreservingNewlines(text: string): string {
  return (text || '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .trim();
}

function splitOverlongLine(line: string, maxChars: number): string[] {
  const safeMax = Math.max(80, Math.floor(maxChars));
  if (line.length <= safeMax) {
    return [line];
  }
  const parts: string[] = [];
  let remaining = line;
  const puncts: string[] = ['. ', '! ', '? ', '。', '！', '？', '; ', '；', ', ', '，', ' '];
  while (remaining.length > safeMax) {
    let splitAt = -1;
    const windowStr = remaining.slice(0, safeMax);
    for (let p = 0; p < puncts.length; p++) {
      const idx = windowStr.lastIndexOf(puncts[p]);
      if (idx >= Math.floor(safeMax * 0.45)) {
        splitAt = idx + puncts[p].length;
        break;
      }
    }
    if (splitAt <= 0) {
      splitAt = safeMax;
    }
    const head = remaining.slice(0, splitAt).trim();
    if (head.length > 0) {
      parts.push(head);
    }
    remaining = remaining.slice(splitAt).trim();
  }
  if (remaining.length > 0) {
    parts.push(remaining);
  }
  return parts;
}

function splitTextForBing(text: string, maxChars: number, preserveNewlines: boolean): BingSplitSegment[] {
  const safeMax = Math.max(80, Math.floor(maxChars));
  const normalized = preserveNewlines ? normalizeTextPreservingNewlines(text) : sanitizeForBatch(text);
  if (normalized.length === 0) {
    return [];
  }
  if (normalized.length <= safeMax) {
    return [{ text: normalized, joinerBefore: '' }];
  }
  if (!preserveNewlines) {
    const pieces = splitOverlongLine(normalized, safeMax);
    const out: BingSplitSegment[] = [];
    for (let i = 0; i < pieces.length; i++) {
      out.push({ text: pieces[i], joinerBefore: i === 0 ? '' : ' ' });
    }
    return out;
  }

  const lines = normalized.split('\n');
  const out: BingSplitSegment[] = [];
  let buf = '';
  let bufJoinerBefore = '';
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.length <= safeMax) {
      if (buf.length === 0) {
        buf = line;
        bufJoinerBefore = out.length === 0 ? '' : '\n';
      } else if (buf.length + 1 + line.length <= safeMax) {
        buf = `${buf}\n${line}`;
      } else {
        out.push({ text: buf, joinerBefore: bufJoinerBefore });
        buf = line;
        bufJoinerBefore = '\n';
      }
    } else {
      if (buf.length > 0) {
        out.push({ text: buf, joinerBefore: bufJoinerBefore });
        buf = '';
      }
      const subParts = splitOverlongLine(line, safeMax);
      for (let s = 0; s < subParts.length; s++) {
        const joiner = s === 0 ? (out.length === 0 ? '' : '\n') : ' ';
        out.push({ text: subParts[s], joinerBefore: joiner });
      }
    }
  }
  if (buf.length > 0) {
    out.push({ text: buf, joinerBefore: bufJoinerBefore });
  }
  return out;
}

class ProviderRequestError extends Error {
  readonly rateLimited: boolean;
  readonly quotaExhausted: boolean;
  readonly retryAfterMs: number;
  readonly timedOut: boolean;

  constructor(
    message: string,
    rateLimited: boolean = false,
    quotaExhausted: boolean = false,
    retryAfterMs: number = 0,
    timedOut: boolean = false
  ) {
    super(message);
    this.name = 'ProviderRequestError';
    this.rateLimited = rateLimited;
    this.quotaExhausted = quotaExhausted;
    this.retryAfterMs = retryAfterMs;
    this.timedOut = timedOut;
  }
}

interface ResolvedRunConfig {
  providers: QTranslateProvider[];
  targetLocale: string;
  sourceLangHint: string;
  openaiBaseUrl: string;
  openaiApiKey: string;
  openaiModel: string;
  openaiPrompt: string;
  openaiTemperature: number;
  openaiAllowLanHttp: boolean;
  openaiAllowEmptyApiKey: boolean;
  openaiPlainSingleText: boolean;
  maxChunkChars: number;
  maxChunkItems: number;
  connectTimeoutMs: number;
  readTimeoutMs: number;
  openaiConnectTimeoutMs: number;
  openaiReadTimeoutMs: number;
  bypassCache: boolean;
  manualProbe: boolean;
  skipLanguageGuard: boolean;
  preserveNewlinesMode: PreserveNewlinesMode;
  httpPoolName: string;
}

interface PendingUniqueEntry {
  key: string;
  text: string;
  hint: string;
  itemIndices: number[];
}

interface HintGroup {
  hint: string;
  uniqueIndices: number[];
}

interface MyMemorySingleOutcome {
  text: string;
  madeRequest: boolean;
}

export class QTranslateClient {
  static readonly shared: QTranslateClient = new QTranslateClient();

  private readonly maxCacheEntries: number;
  private cacheStore: IQTranslateCacheStore | null;
  private readonly cooldowns: QCooldownTracker;
  private readonly memoryCache: Map<string, CachedTranslationEntry> = new Map();
  private readonly inFlightSingle: Map<string, Promise<QTranslateSingleResult>> = new Map();
  private readonly inFlightBatch: Map<string, Promise<QTranslateBatchResult>> = new Map();
  private readonly defaultPoolName: string;
  private readonly bingSessions: QBingSessionManager;
  private readonly nowFn: () => number;
  private httpProxyConfigurer?: QHttpProxyConfigurer;
  private cacheEpoch: number = 0;

  constructor(options?: QTranslateClientOptions) {
    this.maxCacheEntries = Math.max(16, Math.floor(options?.maxCacheEntries ?? DEFAULT_MAX_CACHE_ENTRIES));
    this.cacheStore = options?.cacheStore ?? null;
    this.defaultPoolName = (options?.httpPoolName || 'qtranslate').trim() || 'qtranslate';
    this.nowFn = options?.clock || ((): number => Date.now());
    this.httpProxyConfigurer = options?.applyHttpProxy;
    this.bingSessions = options?.bingSessionManager ??
      new QBingSessionManager(this.defaultPoolName, this.nowFn, this.httpProxyConfigurer);

    const policy: QCooldownPolicy = {
      rateLimitBaseMs: options?.cooldownPolicy?.rateLimitBaseMs ?? DEFAULT_RATE_LIMIT_BASE_MS,
      rateLimitMaxMs: options?.cooldownPolicy?.rateLimitMaxMs ?? DEFAULT_RATE_LIMIT_MAX_MS,
      quotaCooldownMs: options?.cooldownPolicy?.quotaCooldownMs ?? DEFAULT_QUOTA_COOLDOWN_MS,
      timeoutCooldownMs: options?.cooldownPolicy?.timeoutCooldownMs ?? DEFAULT_TIMEOUT_COOLDOWN_MS
    };
    this.cooldowns = new QCooldownTracker(policy);
  }

  setCacheStore(store: IQTranslateCacheStore | null): void {
    this.cacheStore = store;
  }

  setHttpProxyConfigurer(configurer?: QHttpProxyConfigurer): void {
    this.httpProxyConfigurer = configurer;
    this.bingSessions.setHttpProxyConfigurer(configurer);
  }

  getMemoryCacheSize(): number {
    return this.memoryCache.size;
  }

  getProviderCooldownMs(provider: QTranslateProvider): number {
    return this.cooldowns.getRemainingMs(provider, this.nowFn());
  }

  async clearCache(): Promise<void> {
    this.memoryCache.clear();
    this.inFlightSingle.clear();
    this.inFlightBatch.clear();
    this.cooldowns.clearAll();
    this.bingSessions.invalidate();
    this.cacheEpoch += 1;
    if (this.cacheStore && this.cacheStore.clear) {
      try {
        await this.cacheStore.clear();
      } catch (_) {}
    }
  }

  private resolveConfig(config: QTranslateConfig): ResolvedRunConfig {
    const rawProviders = config.providers && config.providers.length > 0
      ? config.providers
      : QTRANSLATE_DEFAULT_PROVIDERS;
    const dedupProviders: QTranslateProvider[] = [];
    for (let i = 0; i < rawProviders.length; i++) {
      const p = rawProviders[i];
      if (dedupProviders.indexOf(p) < 0) {
        dedupProviders.push(p);
      }
    }
    const isOnlyOpenAi = dedupProviders.length === 1 && dedupProviders[0] === 'openai_compatible';
    const targetLocale = resolveTargetLocale(config.targetLocale, config.uiLocale || 'en-US');
    return {
      providers: dedupProviders,
      targetLocale: targetLocale,
      sourceLangHint: (config.sourceLangHint || '').trim(),
      openaiBaseUrl: (config.openai?.baseUrl || '').trim(),
      openaiApiKey: (config.openai?.apiKey || '').trim(),
      openaiModel: (config.openai?.model || '').trim() || QTRANSLATE_DEFAULT_OPENAI_MODEL,
      openaiPrompt: (config.openai?.systemPrompt || '').trim(),
      openaiTemperature: config.openai?.temperature ?? (config.openai?.plainSingleText === true ? 0.2 : 0.1),
      openaiAllowLanHttp: config.openai?.allowLanHttp === true,
      openaiAllowEmptyApiKey: config.openai?.allowEmptyApiKey === true,
      openaiPlainSingleText: config.openai?.plainSingleText === true,
      maxChunkChars: config.maxChunkChars ?? (isOnlyOpenAi ? 2400 : 1400),
      maxChunkItems: config.maxChunkItems ?? (isOnlyOpenAi ? 14 : 10),
      connectTimeoutMs: config.connectTimeoutMs ?? DEFAULT_CONNECT_TIMEOUT_MS,
      readTimeoutMs: config.readTimeoutMs ?? DEFAULT_READ_TIMEOUT_MS,
      openaiConnectTimeoutMs: config.openaiConnectTimeoutMs ?? DEFAULT_OPENAI_CONNECT_TIMEOUT_MS,
      openaiReadTimeoutMs: config.openaiReadTimeoutMs ?? DEFAULT_OPENAI_READ_TIMEOUT_MS,
      bypassCache: config.bypassCache === true,
      manualProbe: config.manualProbe === true,
      skipLanguageGuard: config.skipLanguageGuard !== false,
      preserveNewlinesMode: config.preserveNewlines === true
        ? 'always'
        : (config.preserveNewlines === false ? 'never' : 'auto'),
      httpPoolName: (config.httpPoolName || this.defaultPoolName).trim() || this.defaultPoolName
    };
  }

  private getFromMemoryLru(key: string): CachedTranslationEntry | null {
    const hit = this.memoryCache.get(key);
    if (hit === undefined) {
      return null;
    }
    this.memoryCache.delete(key);
    this.memoryCache.set(key, hit);
    return hit;
  }

  private putInMemoryLru(key: string, entry: CachedTranslationEntry): void {
    if (entry.text.length === 0) {
      return;
    }
    if (this.memoryCache.has(key)) {
      this.memoryCache.delete(key);
    }
    this.memoryCache.set(key, entry);
    while (this.memoryCache.size > this.maxCacheEntries) {
      const oldest = this.memoryCache.keys().next();
      if (oldest.done) {
        break;
      }
      this.memoryCache.delete(oldest.value);
    }
  }

  private async readCache(key: string, reqEpoch: number): Promise<CachedTranslationEntry | null> {
    const memHit = this.getFromMemoryLru(key);
    if (memHit !== null) {
      return memHit;
    }
    if (this.cacheStore !== null) {
      try {
        const stored = await this.cacheStore.get(key);
        if (typeof stored === 'string' && stored.length > 0) {
          const entry: CachedTranslationEntry = { text: stored, detectedSourceLang: '' };
          if (reqEpoch === this.cacheEpoch) {
            this.putInMemoryLru(key, entry);
          }
          return entry;
        }
      } catch (_) {}
    }
    return null;
  }

  private async writeCache(
    key: string,
    value: string,
    reqEpoch: number,
    detectedSourceLang: string = ''
  ): Promise<void> {
    if (reqEpoch !== this.cacheEpoch || value.length === 0) {
      return;
    }
    this.putInMemoryLru(key, { text: value, detectedSourceLang: detectedSourceLang });
    if (this.cacheStore !== null) {
      try {
        await this.cacheStore.set(key, value);
      } catch (_) {}
    }
  }

  async translateText(text: string, config: QTranslateConfig): Promise<QTranslateSingleResult> {
    const cfg = this.resolveConfig(config);
    const trimmed = (text || '').trim();
    const skippedByGuard = trimmed.length > 0 &&
      cfg.skipLanguageGuard &&
      shouldSkipTranslationForText(trimmed, cfg.targetLocale, cfg.sourceLangHint);
    if (trimmed.length === 0 || skippedByGuard) {
      return {
        ok: true,
        text: trimmed,
        provider: 'none',
        targetLocale: cfg.targetLocale,
        detectedSourceLang: cfg.sourceLangHint,
        sameLanguage: skippedByGuard,
        fromCache: false,
        skipped: true,
        error: '',
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false
      };
    }

    const reqEpoch = this.cacheEpoch;
    const cacheKey = buildTranslateCacheKey(
      trimmed,
      cfg.targetLocale,
      cfg.providers,
      cfg.openaiModel,
      cfg.openaiBaseUrl,
      cfg.sourceLangHint,
      cfg.openaiPrompt,
      cfg.openaiTemperature
    );

    if (!cfg.bypassCache) {
      const cached = await this.readCache(cacheKey, reqEpoch);
      if (cached !== null) {
        return {
          ok: true,
          text: cached.text,
          provider: 'none',
          targetLocale: cfg.targetLocale,
          detectedSourceLang: cached.detectedSourceLang,
          sameLanguage: isSameLanguagePair(cached.detectedSourceLang, cfg.targetLocale),
          fromCache: true,
          skipped: false,
          error: '',
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false
        };
      }
      const existing = this.inFlightSingle.get(cacheKey);
      if (existing !== undefined) {
        return await existing;
      }
    }

    const task = (async (): Promise<QTranslateSingleResult> => {
      const outcome = await this.translateChunkWithFallback([trimmed], cfg.sourceLangHint, cfg, reqEpoch);
      if (!outcome.ok || outcome.items.length === 0) {
        return {
          ok: false,
          text: '',
          provider: 'none',
          targetLocale: cfg.targetLocale,
          detectedSourceLang: '',
          sameLanguage: false,
          fromCache: false,
          skipped: false,
          error: outcome.error || 'Translation failed',
          rateLimited: outcome.rateLimited,
          quotaExhausted: outcome.quotaExhausted,
          cooldownActive: outcome.cooldownActive
        };
      }
      const translated = outcome.items[0];
      const detectedLang = (outcome.detectedSourceLangs && outcome.detectedSourceLangs.length > 0)
        ? outcome.detectedSourceLangs[0]
        : outcome.detectedSourceLang;
      const sameLang = isSameLanguagePair(detectedLang, cfg.targetLocale);
      await this.writeCache(cacheKey, translated, reqEpoch, detectedLang);
      return {
        ok: true,
        text: translated,
        provider: outcome.provider,
        targetLocale: cfg.targetLocale,
        detectedSourceLang: detectedLang,
        sameLanguage: sameLang,
        fromCache: false,
        skipped: false,
        error: '',
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false
      };
    })();

    if (!cfg.bypassCache) {
      this.inFlightSingle.set(cacheKey, task);
    }
    try {
      return await task;
    } finally {
      if (!cfg.bypassCache && this.inFlightSingle.get(cacheKey) === task) {
        this.inFlightSingle.delete(cacheKey);
      }
    }
  }

  async translateBatch(
    rawItems: Array<string | QTranslateBatchItem>,
    config: QTranslateConfig
  ): Promise<QTranslateBatchResult> {
    const cfg = this.resolveConfig(config);
    const items: QTranslateBatchItem[] = [];
    const sigParts: string[] = [];
    for (let i = 0; i < rawItems.length; i++) {
      const raw = rawItems[i];
      if (typeof raw === 'string') {
        items.push({ text: raw });
        sigParts.push(`${cfg.sourceLangHint}:${raw}`);
      } else {
        items.push(raw);
        sigParts.push(`${raw.sourceLangHint || cfg.sourceLangHint}:${raw.text}`);
      }
    }

    if (items.length === 0) {
      return {
        ok: true,
        partial: false,
        provider: 'none',
        targetLocale: cfg.targetLocale,
        items: [],
        translatedCount: 0,
        skippedCount: 0,
        cachedCount: 0,
        failedCount: 0,
        error: '',
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false
      };
    }

    const aiSig = cfg.providers.indexOf('openai_compatible') >= 0
      ? `${cfg.openaiModel}@${dualHashHex(normalizeOpenAiCompletionsUrl(cfg.openaiBaseUrl, true))}@${dualHashHex(cfg.openaiPrompt)}@t${Math.round(cfg.openaiTemperature * 100)}@${cfg.openaiPlainSingleText ? 'p' : 'b'}`
      : 'builtin';
    const batchKey = `batch2|${cfg.targetLocale}|${cfg.providers.join(',')}|${aiSig}|c${cfg.maxChunkChars}x${cfg.maxChunkItems}|nl:${cfg.preserveNewlinesMode}|${hashTextList(sigParts)}`;
    if (!cfg.bypassCache) {
      const existing = this.inFlightBatch.get(batchKey);
      if (existing !== undefined) {
        return await existing;
      }
    }

    const task = this.executeBatch(items, cfg);
    if (!cfg.bypassCache) {
      this.inFlightBatch.set(batchKey, task);
    }
    try {
      return await task;
    } finally {
      if (!cfg.bypassCache && this.inFlightBatch.get(batchKey) === task) {
        this.inFlightBatch.delete(batchKey);
      }
    }
  }

  private async executeBatch(
    items: QTranslateBatchItem[],
    cfg: ResolvedRunConfig
  ): Promise<QTranslateBatchResult> {
    const reqEpoch = this.cacheEpoch;
    const results: QTranslateBatchItemResult[] = [];
    const uniquePending: PendingUniqueEntry[] = [];
    const pendingByKey: Map<string, number> = new Map();

    let skippedCount = 0;
    let cachedCount = 0;

    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      const trimmed = (item.text || '').trim();
      const hint = (item.sourceLangHint || cfg.sourceLangHint || '').trim();

      const skippedByGuard = trimmed.length > 0 &&
        cfg.skipLanguageGuard &&
        shouldSkipTranslationForText(trimmed, cfg.targetLocale, hint);
      if (trimmed.length === 0 || skippedByGuard) {
        skippedCount += 1;
        results.push({
          id: item.id,
          original: item.text,
          translated: trimmed,
          provider: 'none',
          detectedSourceLang: hint,
          sameLanguage: skippedByGuard,
          fromCache: false,
          skipped: true,
          ok: true
        });
        continue;
      }

      const key = buildTranslateCacheKey(
        trimmed,
        cfg.targetLocale,
        cfg.providers,
        cfg.openaiModel,
        cfg.openaiBaseUrl,
        hint,
        cfg.openaiPrompt,
        cfg.openaiTemperature
      );

      if (!cfg.bypassCache) {
        const cached = await this.readCache(key, reqEpoch);
        if (cached !== null) {
          cachedCount += 1;
          results.push({
            id: item.id,
            original: item.text,
            translated: cached.text,
            provider: 'none',
            detectedSourceLang: cached.detectedSourceLang,
            sameLanguage: isSameLanguagePair(cached.detectedSourceLang, cfg.targetLocale),
            fromCache: true,
            skipped: false,
            ok: true
          });
          continue;
        }
      }

      results.push({
        id: item.id,
        original: item.text,
        translated: '',
        provider: 'none',
        detectedSourceLang: '',
        sameLanguage: false,
        fromCache: false,
        skipped: false,
        ok: false
      });

      const existingUniqueIdx = pendingByKey.get(key);
      if (existingUniqueIdx !== undefined) {
        uniquePending[existingUniqueIdx].itemIndices.push(i);
      } else {
        const uIdx = uniquePending.length;
        pendingByKey.set(key, uIdx);
        uniquePending.push({
          key: key,
          text: trimmed,
          hint: hint,
          itemIndices: [i]
        });
      }
    }

    if (uniquePending.length === 0) {
      return {
        ok: true,
        partial: false,
        provider: 'none',
        targetLocale: cfg.targetLocale,
        items: results,
        translatedCount: 0,
        skippedCount: skippedCount,
        cachedCount: cachedCount,
        failedCount: 0,
        error: '',
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false
      };
    }

    const groupMap: Map<string, number[]> = new Map();
    for (let i = 0; i < uniquePending.length; i++) {
      const h = uniquePending[i].hint;
      const arr = groupMap.get(h);
      if (arr !== undefined) {
        arr.push(i);
      } else {
        groupMap.set(h, [i]);
      }
    }
    const groups: HintGroup[] = [];
    groupMap.forEach((idxs: number[], h: string) => {
      groups.push({ hint: h, uniqueIndices: idxs });
    });

    let lastProvider: QTranslateProviderOrNone = 'none';
    let translatedCount = 0;
    let firstError = '';
    let anyRateLimited = false;
    let anyQuotaExhausted = false;
    let anyCooldown = false;
    let aborted = false;

    for (let g = 0; g < groups.length && !aborted; g++) {
      const group = groups[g];
      const groupTexts: string[] = [];
      for (let i = 0; i < group.uniqueIndices.length; i++) {
        groupTexts.push(uniquePending[group.uniqueIndices[i]].text);
      }

      const chunks = chunkTextsForTranslation(groupTexts, cfg.maxChunkChars, cfg.maxChunkItems);
      for (let c = 0; c < chunks.length; c++) {
        if (reqEpoch !== this.cacheEpoch) {
          aborted = true;
          break;
        }
        const chunk = chunks[c];
        const outcome = await this.translateChunkWithFallback(chunk.texts, group.hint, cfg, reqEpoch);
        if (reqEpoch !== this.cacheEpoch) {
          aborted = true;
          break;
        }
        if (!outcome.ok) {
          if (firstError.length === 0 && outcome.error.length > 0) {
            firstError = outcome.error;
          }
          if (outcome.rateLimited) anyRateLimited = true;
          if (outcome.quotaExhausted) anyQuotaExhausted = true;
          if (outcome.cooldownActive) anyCooldown = true;
          if (outcome.abortRemainingChunks) {
            aborted = true;
            break;
          }
          continue;
        }
        lastProvider = outcome.provider;
        for (let j = 0; j < chunk.indices.length; j++) {
          const groupPos = chunk.indices[j];
          const uniqueIdx = group.uniqueIndices[groupPos];
          const entry = uniquePending[uniqueIdx];
          const translated = (outcome.items[j] || '').trim();
          if (translated.length === 0) {
            continue;
          }
          const itemDetected = (outcome.detectedSourceLangs && j < outcome.detectedSourceLangs.length)
            ? outcome.detectedSourceLangs[j]
            : outcome.detectedSourceLang;
          const itemSameLang = isSameLanguagePair(itemDetected, cfg.targetLocale);
          await this.writeCache(entry.key, translated, reqEpoch, itemDetected);
          for (let k = 0; k < entry.itemIndices.length; k++) {
            const origIdx = entry.itemIndices[k];
            results[origIdx].translated = translated;
            results[origIdx].provider = outcome.provider;
            results[origIdx].detectedSourceLang = itemDetected;
            results[origIdx].sameLanguage = itemSameLang;
            results[origIdx].ok = true;
            translatedCount += 1;
          }
        }
      }
    }

    let failedCount = 0;
    for (let i = 0; i < results.length; i++) {
      if (!results[i].ok) {
        failedCount += 1;
      }
    }

    const succeededAny = translatedCount > 0 || cachedCount > 0 || skippedCount > 0;
    const partial = failedCount > 0 && succeededAny;
    const ok = failedCount === 0 || (translatedCount > 0 && partial);

    return {
      ok: ok,
      partial: partial,
      provider: lastProvider,
      targetLocale: cfg.targetLocale,
      items: results,
      translatedCount: translatedCount,
      skippedCount: skippedCount,
      cachedCount: cachedCount,
      failedCount: failedCount,
      error: failedCount > 0 ? (firstError || 'Translation failed') : '',
      rateLimited: anyRateLimited,
      quotaExhausted: anyQuotaExhausted,
      cooldownActive: anyCooldown
    };
  }

  async testConnection(
    config: QTranslateConfig,
    sampleText?: string
  ): Promise<QTranslateTestResult> {
    const start = this.nowFn();
    const targetLocale = resolveTargetLocale(config.targetLocale, config.uiLocale || 'en-US');
    const useFrenchSample = targetLocale.indexOf('en') === 0;
    const sample = (sampleText || '').trim() || (
      useFrenchSample
        ? 'Les marchés européens ont ouvert en hausse ce matin.'
        : 'Global markets opened higher following central bank remarks.'
    );
    const hint = (sampleText && sampleText.trim().length > 0)
      ? (config.sourceLangHint || '')
      : (useFrenchSample ? 'fr' : 'en');

    const probeCfg: QTranslateConfig = {
      providers: config.providers,
      targetLocale: targetLocale,
      uiLocale: config.uiLocale,
      sourceLangHint: hint,
      openai: config.openai,
      maxChunkChars: config.maxChunkChars,
      maxChunkItems: config.maxChunkItems,
      connectTimeoutMs: config.connectTimeoutMs,
      readTimeoutMs: config.readTimeoutMs,
      openaiConnectTimeoutMs: config.openaiConnectTimeoutMs,
      openaiReadTimeoutMs: config.openaiReadTimeoutMs,
      bypassCache: true,
      manualProbe: true,
      skipLanguageGuard: config.skipLanguageGuard,
      preserveNewlines: config.preserveNewlines,
      httpPoolName: config.httpPoolName
    };

    const res = await this.translateText(sample, probeCfg);
    const latencyMs = Math.max(1, Math.round(this.nowFn() - start));
    return {
      ok: res.ok && res.text.length > 0,
      provider: res.provider,
      targetLocale: targetLocale,
      sampleSource: sample,
      sampleTranslated: res.text,
      latencyMs: latencyMs,
      error: res.ok ? '' : (res.error || 'Connection test failed')
    };
  }

  private buildCooldownOutcome(provider: QTranslateProvider): ProviderBatchOutcome {
    const state = this.cooldowns.getState(provider, this.nowFn());
    const isQuota = state !== null && (state.quotaExhausted || state.lastReason === 'quota');
    const isRate = isQuota || (state !== null && state.lastReason === 'rate_limit');
    const errMsg = isQuota
      ? `Provider ${provider} quota exhausted (cooling down)`
      : (isRate ? `Provider ${provider} rate limited (cooling down)` : `Provider ${provider} timed out (cooling down)`);
    return {
      ok: false,
      provider: 'none',
      items: [],
      detectedSourceLang: '',
      error: errMsg,
      attempted: false,
      rateLimited: isRate,
      quotaExhausted: isQuota,
      cooldownActive: true,
      abortRemainingChunks: true
    };
  }

  private async translateChunkWithFallback(
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number
  ): Promise<ProviderBatchOutcome> {
    let lastError = '';
    let anyAttempted = false;
    let allAbortedOrNoOp = true;
    let anyRateLimited = false;
    let anyQuotaExhausted = false;
    let anyCooldown = false;

    for (let i = 0; i < cfg.providers.length; i++) {
      if (reqEpoch !== this.cacheEpoch) {
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: 'Translation cancelled by cache reset',
          attempted: anyAttempted,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: true
        };
      }

      const provider = cfg.providers[i];
      const outcome = await this.translateChunkWithProvider(provider, texts, sourceLangHint, cfg, reqEpoch);

      if (outcome.ok) {
        if (outcome.attempted || texts.length === 0) {
          return outcome;
        }
        continue;
      }

      if (outcome.attempted) {
        anyAttempted = true;
      }
      if (outcome.rateLimited) {
        anyRateLimited = true;
      }
      if (outcome.quotaExhausted) {
        anyQuotaExhausted = true;
      }
      if (outcome.cooldownActive) {
        anyCooldown = true;
      }
      if (!outcome.abortRemainingChunks) {
        allAbortedOrNoOp = false;
      }
      if (outcome.error.length > 0) {
        lastError = outcome.error;
      }
    }

    return {
      ok: false,
      provider: 'none',
      items: [],
      detectedSourceLang: '',
      error: lastError || 'All translation providers failed',
      attempted: anyAttempted,
      rateLimited: anyRateLimited,
      quotaExhausted: anyQuotaExhausted,
      cooldownActive: anyCooldown,
      abortRemainingChunks: allAbortedOrNoOp && (anyRateLimited || anyQuotaExhausted || anyCooldown || cfg.providers.indexOf('openai_compatible') >= 0)
    };
  }

  private async translateChunkWithProvider(
    provider: QTranslateProvider,
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number
  ): Promise<ProviderBatchOutcome> {
    const cooldownEpoch = this.cooldowns.getEpoch();
    const reqStartMs = this.nowFn();
    if (!cfg.manualProbe && this.cooldowns.isCoolingDown(provider, reqStartMs)) {
      return this.buildCooldownOutcome(provider);
    }

    if (provider === 'google_gtx') {
      return await this.translateBatchGoogleGtx(texts, sourceLangHint, cfg, reqEpoch, cooldownEpoch, reqStartMs);
    }
    if (provider === 'google_clients5') {
      return await this.translateBatchGoogleClients5(texts, sourceLangHint, cfg, reqEpoch, cooldownEpoch, reqStartMs);
    }
    if (provider === 'bing') {
      return await this.translateBatchBing(texts, sourceLangHint, cfg, reqEpoch, cooldownEpoch, reqStartMs);
    }
    if (provider === 'mymemory') {
      return await this.translateBatchMyMemory(texts, sourceLangHint, cfg, reqEpoch, cooldownEpoch, reqStartMs);
    }
    return await this.translateBatchOpenAi(texts, cfg, reqEpoch, cooldownEpoch, reqStartMs, 0);
  }

  private handleProviderError(
    provider: QTranslateProvider,
    err: Object,
    cooldownEpoch: number
  ): ProviderBatchOutcome {
    if (err instanceof ProviderRequestError) {
      const safeErrMsg = redactSecretsInText(err.message);
      if (err.quotaExhausted) {
        this.cooldowns.recordQuotaExhausted(provider, this.nowFn(), cooldownEpoch);
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: safeErrMsg,
          attempted: true,
          rateLimited: true,
          quotaExhausted: true,
          cooldownActive: true,
          abortRemainingChunks: true
        };
      }
      if (err.rateLimited) {
        this.cooldowns.recordRateLimit(provider, err.retryAfterMs, this.nowFn(), cooldownEpoch);
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: safeErrMsg,
          attempted: true,
          rateLimited: true,
          quotaExhausted: false,
          cooldownActive: true,
          abortRemainingChunks: true
        };
      }
      if (err.timedOut) {
        this.cooldowns.recordTimeout(provider, this.nowFn(), cooldownEpoch);
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: safeErrMsg,
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: true,
          abortRemainingChunks: true
        };
      }
      return {
        ok: false,
        provider: 'none',
        items: [],
        detectedSourceLang: '',
        error: safeErrMsg,
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: false
      };
    }

    const rawMsg = err instanceof Error ? err.message : String(err);
    const msg = redactSecretsInText(rawMsg);
    if (isTimeoutErrorMessage(msg)) {
      this.cooldowns.recordTimeout(provider, this.nowFn(), cooldownEpoch);
      return {
        ok: false,
        provider: 'none',
        items: [],
        detectedSourceLang: '',
        error: msg || 'Request timed out',
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: true,
        abortRemainingChunks: true
      };
    }
    return {
      ok: false,
      provider: 'none',
      items: [],
      detectedSourceLang: '',
      error: msg || 'Translation request failed',
      attempted: true,
      rateLimited: false,
      quotaExhausted: false,
      cooldownActive: false,
      abortRemainingChunks: false
    };
  }

  private resolveGoogleSourceParam(sourceLangHint: string): string {
    const clean = (sourceLangHint || '').trim();
    if (clean.length === 0 || clean.toLowerCase() === 'auto') {
      return 'auto';
    }
    return toGoogleLangCode(clean);
  }

  private async translateSingleGoogleGtx(
    text: string,
    sourceLangHint: string,
    cfg: ResolvedRunConfig
  ): Promise<QParsedGoogleTranslation> {
    const sl = this.resolveGoogleSourceParam(sourceLangHint);
    const tl = toGoogleLangCode(cfg.targetLocale);
    const url = `${GOOGLE_GTX_ENDPOINT}?client=gtx&sl=${encodeURIComponent(sl)}&tl=${encodeURIComponent(tl)}&dt=t`;
    const body = `q=${encodeURIComponent(text)}`;
    const resp = await QHttpPool.requestText(url, {
      pool: cfg.httpPoolName,
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
        'Accept': 'application/json',
        'User-Agent': BING_DESKTOP_USER_AGENT
      },
      body: body,
      connectTimeoutMs: cfg.connectTimeoutMs,
      readTimeoutMs: cfg.readTimeoutMs,
      applyHttpProxy: this.httpProxyConfigurer
    });
    if (resp.status < 200 || resp.status >= 300) {
      const retryAfterMs = parseRetryAfterMs(getHeaderCaseInsensitive(resp.headers, 'retry-after'), this.nowFn());
      throw new ProviderRequestError(
        `Google GTX HTTP ${resp.status}`,
        resp.status === 429,
        false,
        retryAfterMs,
        resp.status === 408
      );
    }
    const parsed = parseGoogleGtxResponse(resp.body);
    if (parsed.text.length === 0) {
      throw new ProviderRequestError('Google GTX returned empty translation');
    }
    return parsed;
  }

  private async translateBatchGoogleGtx(
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    cooldownEpoch: number,
    reqStartMs: number
  ): Promise<ProviderBatchOutcome> {
    try {
      if (texts.length === 1) {
        const singleInput = cfg.preserveNewlinesMode !== 'never'
          ? normalizeTextPreservingNewlines(texts[0])
          : sanitizeForBatch(texts[0]);
        const one = await this.translateSingleGoogleGtx(singleInput, sourceLangHint, cfg);
        this.cooldowns.recordSuccess('google_gtx', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'google_gtx',
          items: [one.text],
          detectedSourceLang: one.detectedLang,
          detectedSourceLangs: [one.detectedLang],
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      let hasIntraNewline = false;
      if (cfg.preserveNewlinesMode === 'always') {
        for (let i = 0; i < texts.length; i++) {
          if (texts[i].indexOf('\n') >= 0 || texts[i].indexOf('\r') >= 0) {
            hasIntraNewline = true;
            break;
          }
        }
      }
      if (hasIntraNewline) {
        const singles: string[] = [];
        const langs: string[] = [];
        let firstDetected = '';
        for (let i = 0; i < texts.length; i++) {
          if (reqEpoch !== this.cacheEpoch) {
            throw new ProviderRequestError('Translation cancelled');
          }
          const one = await this.translateSingleGoogleGtx(normalizeTextPreservingNewlines(texts[i]), sourceLangHint, cfg);
          if (firstDetected.length === 0 && one.detectedLang.length > 0) {
            firstDetected = one.detectedLang;
          }
          singles.push(one.text);
          langs.push(one.detectedLang);
        }
        this.cooldowns.recordSuccess('google_gtx', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'google_gtx',
          items: singles,
          detectedSourceLang: firstDetected,
          detectedSourceLangs: langs,
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      const cleanItems: string[] = [];
      for (let i = 0; i < texts.length; i++) {
        cleanItems.push(sanitizeForBatch(texts[i]));
      }
      const joined = cleanItems.join('\n\n');
      const res = await this.translateSingleGoogleGtx(joined, sourceLangHint, cfg);
      const split = splitTranslatedBatch(res.text, cleanItems.length);
      if (split && split.length === cleanItems.length) {
        this.cooldowns.recordSuccess('google_gtx', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'google_gtx',
          items: split,
          detectedSourceLang: res.detectedLang,
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }
      const singles: string[] = [];
      const langs: string[] = [];
      let detected = res.detectedLang;
      for (let i = 0; i < cleanItems.length; i++) {
        if (reqEpoch !== this.cacheEpoch) {
          throw new ProviderRequestError('Translation cancelled');
        }
        const one = await this.translateSingleGoogleGtx(cleanItems[i], sourceLangHint, cfg);
        if (detected.length === 0 && one.detectedLang.length > 0) {
          detected = one.detectedLang;
        }
        singles.push(one.text);
        langs.push(one.detectedLang);
      }
      this.cooldowns.recordSuccess('google_gtx', cooldownEpoch, reqStartMs, cfg.manualProbe);
      return {
        ok: true,
        provider: 'google_gtx',
        items: singles,
        detectedSourceLang: detected,
        detectedSourceLangs: langs,
        error: '',
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: false
      };
    } catch (err) {
      return this.handleProviderError('google_gtx', err as Object, cooldownEpoch);
    }
  }

  private async requestGoogleClients5Multi(
    items: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig
  ): Promise<QParsedGoogleTranslation[] | undefined> {
    const sl = this.resolveGoogleSourceParam(sourceLangHint);
    const tl = toGoogleLangCode(cfg.targetLocale);
    const url = `${GOOGLE_CLIENTS5_ENDPOINT}?client=dict-chrome-ex&sl=${encodeURIComponent(sl)}&tl=${encodeURIComponent(tl)}`;
    const bodyParts: string[] = [];
    for (let i = 0; i < items.length; i++) {
      bodyParts.push(`q=${encodeURIComponent(items[i])}`);
    }
    const body = bodyParts.join('&');
    const resp = await QHttpPool.requestText(url, {
      pool: cfg.httpPoolName,
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
        'Accept': 'application/json',
        'User-Agent': BING_DESKTOP_USER_AGENT
      },
      body: body,
      connectTimeoutMs: cfg.connectTimeoutMs,
      readTimeoutMs: cfg.readTimeoutMs,
      applyHttpProxy: this.httpProxyConfigurer
    });
    if (resp.status < 200 || resp.status >= 300) {
      const retryAfterMs = parseRetryAfterMs(getHeaderCaseInsensitive(resp.headers, 'retry-after'), this.nowFn());
      throw new ProviderRequestError(
        `Google clients5 HTTP ${resp.status}`,
        resp.status === 429,
        false,
        retryAfterMs,
        resp.status === 408
      );
    }
    return parseGoogleClients5BatchResponse(resp.body, items.length);
  }

  private async translateSingleGoogleClients5(
    text: string,
    sourceLangHint: string,
    cfg: ResolvedRunConfig
  ): Promise<QParsedGoogleTranslation> {
    const parsedList = await this.requestGoogleClients5Multi([text], sourceLangHint, cfg);
    if (!parsedList || parsedList.length === 0 || parsedList[0].text.length === 0) {
      throw new ProviderRequestError('Google clients5 returned empty translation');
    }
    return parsedList[0];
  }

  private async translateBatchGoogleClients5(
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    cooldownEpoch: number,
    reqStartMs: number
  ): Promise<ProviderBatchOutcome> {
    const sendItems: string[] = [];
    const keepNewlines = cfg.preserveNewlinesMode !== 'never';
    for (let i = 0; i < texts.length; i++) {
      sendItems.push(keepNewlines ? normalizeTextPreservingNewlines(texts[i]) : sanitizeForBatch(texts[i]));
    }
    try {
      const batchParsed = await this.requestGoogleClients5Multi(sendItems, sourceLangHint, cfg);
      if (batchParsed && batchParsed.length === sendItems.length) {
        const outTexts: string[] = [];
        const outLangs: string[] = [];
        let firstDetected = '';
        for (let i = 0; i < batchParsed.length; i++) {
          outTexts.push(batchParsed[i].text);
          outLangs.push(batchParsed[i].detectedLang);
          if (firstDetected.length === 0 && batchParsed[i].detectedLang.length > 0) {
            firstDetected = batchParsed[i].detectedLang;
          }
        }
        this.cooldowns.recordSuccess('google_clients5', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'google_clients5',
          items: outTexts,
          detectedSourceLang: firstDetected,
          detectedSourceLangs: outLangs,
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }
      if (sendItems.length === 1) {
        throw new ProviderRequestError('Google clients5 returned empty translation');
      }
      const singles: string[] = [];
      const langs: string[] = [];
      let detected = '';
      for (let i = 0; i < sendItems.length; i++) {
        if (reqEpoch !== this.cacheEpoch) {
          throw new ProviderRequestError('Translation cancelled');
        }
        const one = await this.translateSingleGoogleClients5(sendItems[i], sourceLangHint, cfg);
        if (detected.length === 0 && one.detectedLang.length > 0) {
          detected = one.detectedLang;
        }
        singles.push(one.text);
        langs.push(one.detectedLang);
      }
      this.cooldowns.recordSuccess('google_clients5', cooldownEpoch, reqStartMs, cfg.manualProbe);
      return {
        ok: true,
        provider: 'google_clients5',
        items: singles,
        detectedSourceLang: detected,
        detectedSourceLangs: langs,
        error: '',
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: false
      };
    } catch (err) {
      return this.handleProviderError('google_clients5', err as Object, cooldownEpoch);
    }
  }

  private async translateSingleBingRaw(
    text: string,
    sourceLangHint: string,
    cfg: ResolvedRunConfig
  ): Promise<QParsedGoogleTranslation> {
    const cappedText = text.length > BING_MAX_TEXT_CHARS ? text.slice(0, BING_MAX_TEXT_CHARS) : text;
    for (let attempt = 0; attempt < 2; attempt++) {
      const session = await this.bingSessions.getSession(
        false,
        cfg.httpPoolName,
        cfg.connectTimeoutMs,
        cfg.readTimeoutMs
      );
      if (session === null) {
        throw new ProviderRequestError('Failed to obtain Bing Translator session');
      }
      const seq = this.bingSessions.nextRequestSeq();
      const url = buildBingTranslateUrl(session, seq);
      const formBody = buildBingTranslateFormBody(cappedText, cfg.targetLocale, session, sourceLangHint);
      const headers: Record<string, string> = {
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'Accept': 'application/json, text/plain, */*',
        'Origin': session.origin,
        'Referer': `${session.origin}/translator`,
        'User-Agent': BING_DESKTOP_USER_AGENT
      };
      if (session.cookieHeader.length > 0) {
        headers['Cookie'] = session.cookieHeader;
      }

      const resp = await QHttpPool.requestText(url, {
        pool: cfg.httpPoolName,
        method: 'POST',
        headers: headers,
        body: formBody,
        connectTimeoutMs: cfg.connectTimeoutMs,
        readTimeoutMs: cfg.readTimeoutMs,
        applyHttpProxy: this.httpProxyConfigurer
      });
      if (resp.setCookies && resp.setCookies.length > 0) {
        this.bingSessions.updateCookies(session, resp.setCookies);
      }

      if (resp.status >= 200 && resp.status < 300) {
        const parsed = parseBingTranslateResponse(resp.body);
        if (parsed.text.length > 0) {
          return { text: parsed.text, detectedLang: parsed.detectedLang };
        }
        if (parsed.captchaRequired) {
          throw new ProviderRequestError('Bing Translator captcha required', true, false, 0, false);
        }
        if (attempt === 0 && parsed.isSessionError) {
          this.bingSessions.invalidate(session);
          continue;
        }
        throw new ProviderRequestError('Bing Translator returned empty translation');
      }

      if (attempt === 0 && (resp.status === 400 || resp.status === 401 || resp.status === 403)) {
        this.bingSessions.invalidate(session);
        continue;
      }
      const retryAfterMs = parseRetryAfterMs(getHeaderCaseInsensitive(resp.headers, 'retry-after'), this.nowFn());
      throw new ProviderRequestError(
        `Bing Translator HTTP ${resp.status}`,
        resp.status === 429,
        false,
        retryAfterMs,
        resp.status === 408
      );
    }
    throw new ProviderRequestError('Bing Translator session refresh exhausted');
  }

  private async translateSingleBing(
    text: string,
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    preserveNewlines: boolean
  ): Promise<QParsedGoogleTranslation> {
    const segments = splitTextForBing(text, BING_MAX_TEXT_CHARS, preserveNewlines);
    if (segments.length === 0) {
      throw new ProviderRequestError('Bing Translator returned empty translation');
    }
    if (segments.length === 1) {
      return await this.translateSingleBingRaw(segments[0].text, sourceLangHint, cfg);
    }
    let combined = '';
    let detected = '';
    for (let i = 0; i < segments.length; i++) {
      if (reqEpoch !== this.cacheEpoch) {
        throw new ProviderRequestError('Translation cancelled');
      }
      const res = await this.translateSingleBingRaw(segments[i].text, sourceLangHint, cfg);
      if (detected.length === 0 && res.detectedLang.length > 0) {
        detected = res.detectedLang;
      }
      if (i > 0) {
        combined += segments[i].joinerBefore;
      }
      combined += res.text;
    }
    return { text: combined.trim(), detectedLang: detected };
  }

  private async translateBatchBing(
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    cooldownEpoch: number,
    reqStartMs: number
  ): Promise<ProviderBatchOutcome> {
    try {
      if (texts.length === 1) {
        const keepNewlines = cfg.preserveNewlinesMode !== 'never';
        const one = await this.translateSingleBing(texts[0], sourceLangHint, cfg, reqEpoch, keepNewlines);
        this.cooldowns.recordSuccess('bing', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'bing',
          items: [one.text],
          detectedSourceLang: one.detectedLang,
          detectedSourceLangs: [one.detectedLang],
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      if (cfg.preserveNewlinesMode === 'always') {
        const singles: string[] = [];
        const langs: string[] = [];
        let firstDetected = '';
        for (let i = 0; i < texts.length; i++) {
          if (reqEpoch !== this.cacheEpoch) {
            throw new ProviderRequestError('Translation cancelled');
          }
          const one = await this.translateSingleBing(texts[i], sourceLangHint, cfg, reqEpoch, true);
          if (firstDetected.length === 0 && one.detectedLang.length > 0) {
            firstDetected = one.detectedLang;
          }
          singles.push(one.text);
          langs.push(one.detectedLang);
        }
        this.cooldowns.recordSuccess('bing', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'bing',
          items: singles,
          detectedSourceLang: firstDetected,
          detectedSourceLangs: langs,
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      const cleanItems: string[] = [];
      for (let i = 0; i < texts.length; i++) {
        cleanItems.push(sanitizeForBatch(texts[i]));
      }
      const joined = cleanItems.join('\n\n');
      if (joined.length <= BING_MAX_TEXT_CHARS) {
        const res = await this.translateSingleBingRaw(joined, sourceLangHint, cfg);
        const split = splitTranslatedBatch(res.text, cleanItems.length);
        if (split && split.length === cleanItems.length) {
          this.cooldowns.recordSuccess('bing', cooldownEpoch, reqStartMs, cfg.manualProbe);
          return {
            ok: true,
            provider: 'bing',
            items: split,
            detectedSourceLang: res.detectedLang,
            error: '',
            attempted: true,
            rateLimited: false,
            quotaExhausted: false,
            cooldownActive: false,
            abortRemainingChunks: false
          };
        }
      }

      const singles: string[] = [];
      const langs: string[] = [];
      let detected = '';
      for (let i = 0; i < cleanItems.length; i++) {
        if (reqEpoch !== this.cacheEpoch) {
          throw new ProviderRequestError('Translation cancelled');
        }
        const one = await this.translateSingleBing(cleanItems[i], sourceLangHint, cfg, reqEpoch, false);
        if (detected.length === 0 && one.detectedLang.length > 0) {
          detected = one.detectedLang;
        }
        singles.push(one.text);
        langs.push(one.detectedLang);
      }
      this.cooldowns.recordSuccess('bing', cooldownEpoch, reqStartMs, cfg.manualProbe);
      return {
        ok: true,
        provider: 'bing',
        items: singles,
        detectedSourceLang: detected,
        detectedSourceLangs: langs,
        error: '',
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: false
      };
    } catch (err) {
      return this.handleProviderError('bing', err as Object, cooldownEpoch);
    }
  }

  private async translateSingleMyMemory(
    text: string,
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number
  ): Promise<MyMemorySingleOutcome> {
    const dst = toMyMemoryLangCode(cfg.targetLocale);
    const cleanHint = (sourceLangHint || '').trim();
    const hasExplicitHint = cleanHint.length > 0 && cleanHint.toLowerCase() !== 'auto';
    const src = hasExplicitHint ? toMyMemoryLangCode(cleanHint) : 'autodetect';
    if (hasExplicitHint && src === dst) {
      return { text: text, madeRequest: false };
    }
    const segments = splitLongTextForMyMemory(text, 380);
    const out: string[] = [];
    let madeRequest = false;
    for (let i = 0; i < segments.length; i++) {
      if (reqEpoch !== this.cacheEpoch) {
        throw new ProviderRequestError('Translation cancelled');
      }
      const seg = segments[i];
      const url = `${MYMEMORY_ENDPOINT}?q=${encodeURIComponent(seg)}&langpair=${encodeURIComponent(`${src}|${dst}`)}`;
      madeRequest = true;
      const resp = await QHttpPool.requestText(url, {
        pool: cfg.httpPoolName,
        method: 'GET',
        headers: { 'Accept': 'application/json' },
        connectTimeoutMs: cfg.connectTimeoutMs,
        readTimeoutMs: cfg.readTimeoutMs,
        applyHttpProxy: this.httpProxyConfigurer
      });
      if (resp.status < 200 || resp.status >= 300) {
        const retryAfterMs = parseRetryAfterMs(getHeaderCaseInsensitive(resp.headers, 'retry-after'), this.nowFn());
        throw new ProviderRequestError(
          `MyMemory HTTP ${resp.status}`,
          resp.status === 429,
          false,
          retryAfterMs,
          resp.status === 408
        );
      }
      const parsed = parseMyMemoryResponse(resp.body);
      if (!parsed.ok) {
        throw new ProviderRequestError(
          parsed.error || 'MyMemory service unavailable',
          parsed.quotaFinished,
          parsed.quotaFinished
        );
      }
      out.push(parsed.text);
    }
    return { text: out.join(' ').trim(), madeRequest: madeRequest };
  }

  private async translateBatchMyMemory(
    texts: string[],
    sourceLangHint: string,
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    cooldownEpoch: number,
    reqStartMs: number
  ): Promise<ProviderBatchOutcome> {
    const out: string[] = [];
    let madeHttpRequest = false;
    try {
      for (let i = 0; i < texts.length; i++) {
        if (reqEpoch !== this.cacheEpoch) {
          throw new ProviderRequestError('Translation cancelled');
        }
        const single = await this.translateSingleMyMemory(texts[i], sourceLangHint, cfg, reqEpoch);
        if (single.madeRequest) {
          madeHttpRequest = true;
        }
        out.push(single.text);
      }
      if (madeHttpRequest) {
        this.cooldowns.recordSuccess('mymemory', cooldownEpoch, reqStartMs, cfg.manualProbe);
      }
      return {
        ok: true,
        provider: 'mymemory',
        items: out,
        detectedSourceLang: sourceLangHint,
        error: '',
        attempted: madeHttpRequest,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: false
      };
    } catch (err) {
      return this.handleProviderError('mymemory', err as Object, cooldownEpoch);
    }
  }

  private async translateBatchOpenAi(
    texts: string[],
    cfg: ResolvedRunConfig,
    reqEpoch: number,
    cooldownEpoch: number,
    reqStartMs: number,
    depth: number
  ): Promise<ProviderBatchOutcome> {
    const endpoint = normalizeOpenAiCompletionsUrl(cfg.openaiBaseUrl, cfg.openaiAllowLanHttp);
    if (endpoint.length === 0) {
      return {
        ok: false,
        provider: 'none',
        items: [],
        detectedSourceLang: '',
        error: 'Invalid OpenAI-compatible API endpoint URL',
        attempted: false,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: true
      };
    }
    const isLoopback = isLoopbackOpenAiUrl(endpoint);
    if (cfg.openaiApiKey.length === 0 && !isLoopback && !cfg.openaiAllowEmptyApiKey) {
      return {
        ok: false,
        provider: 'none',
        items: [],
        detectedSourceLang: '',
        error: 'Missing OpenAI-compatible API key',
        attempted: false,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: true
      };
    }

    const usePlainSingle = cfg.openaiPlainSingleText && texts.length === 1;
    const payload = usePlainSingle
      ? buildOpenAiSingleTextPayload(
        cfg.openaiModel,
        texts[0],
        cfg.targetLocale,
        cfg.openaiPrompt,
        cfg.openaiTemperature
      )
      : buildOpenAiBatchPayload(
        texts,
        cfg.targetLocale,
        cfg.openaiModel,
        cfg.openaiPrompt,
        cfg.openaiTemperature
      );
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json'
    };
    if (cfg.openaiApiKey.length > 0) {
      headers['Authorization'] = `Bearer ${cfg.openaiApiKey}`;
    }

    try {
      const resp = await QHttpPool.requestText(endpoint, {
        pool: cfg.httpPoolName,
        method: 'POST',
        headers: headers,
        body: JSON.stringify(payload),
        connectTimeoutMs: cfg.openaiConnectTimeoutMs,
        readTimeoutMs: cfg.openaiReadTimeoutMs,
        applyHttpProxy: isLoopback ? undefined : this.httpProxyConfigurer
      });

      if (resp.status < 200 || resp.status >= 300) {
        const apiMsg = redactSecretsInText(extractOpenAiErrorMessage(resp.body));
        if (resp.status === 408) {
          this.cooldowns.recordTimeout('openai_compatible', this.nowFn(), cooldownEpoch);
          return {
            ok: false,
            provider: 'none',
            items: [],
            detectedSourceLang: '',
            error: apiMsg || 'OpenAI-compatible HTTP 408',
            attempted: true,
            rateLimited: false,
            quotaExhausted: false,
            cooldownActive: true,
            abortRemainingChunks: true
          };
        }
        if (resp.status === 429) {
          if (isOpenAiQuotaExhaustedBody(resp.body)) {
            this.cooldowns.recordQuotaExhausted('openai_compatible', this.nowFn(), cooldownEpoch);
            return {
              ok: false,
              provider: 'none',
              items: [],
              detectedSourceLang: '',
              error: apiMsg || 'OpenAI-compatible quota exhausted',
              attempted: true,
              rateLimited: true,
              quotaExhausted: true,
              cooldownActive: true,
              abortRemainingChunks: true
            };
          }
          const retryAfterMs = parseRetryAfterMs(getHeaderCaseInsensitive(resp.headers, 'retry-after'), this.nowFn());
          this.cooldowns.recordRateLimit('openai_compatible', retryAfterMs, this.nowFn(), cooldownEpoch);
          return {
            ok: false,
            provider: 'none',
            items: [],
            detectedSourceLang: '',
            error: apiMsg || 'OpenAI-compatible HTTP 429',
            attempted: true,
            rateLimited: true,
            quotaExhausted: false,
            cooldownActive: true,
            abortRemainingChunks: true
          };
        }
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: apiMsg || `OpenAI-compatible HTTP ${resp.status}`,
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: true
        };
      }

      if (usePlainSingle) {
        const singleOut = parseOpenAiSingleTextResponse(resp.body);
        if (singleOut.length > 0) {
          this.cooldowns.recordSuccess('openai_compatible', cooldownEpoch, reqStartMs, cfg.manualProbe);
          return {
            ok: true,
            provider: 'openai_compatible',
            items: [singleOut],
            detectedSourceLang: '',
            error: '',
            attempted: true,
            rateLimited: false,
            quotaExhausted: false,
            cooldownActive: false,
            abortRemainingChunks: false
          };
        }
        return {
          ok: false,
          provider: 'none',
          items: [],
          detectedSourceLang: '',
          error: 'Failed to parse OpenAI-compatible response',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: true
        };
      }

      const parsed = parseOpenAiBatchResponse(resp.body, texts.length);
      if (parsed && parsed.length === texts.length) {
        this.cooldowns.recordSuccess('openai_compatible', cooldownEpoch, reqStartMs, cfg.manualProbe);
        return {
          ok: true,
          provider: 'openai_compatible',
          items: parsed,
          detectedSourceLang: '',
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      // Split at most once on malformed batch output to avoid N-way amplification
      if (depth < 1 && texts.length > 1 && reqEpoch === this.cacheEpoch) {
        const mid = Math.floor(texts.length / 2);
        const left = await this.translateBatchOpenAi(texts.slice(0, mid), cfg, reqEpoch, cooldownEpoch, reqStartMs, depth + 1);
        if (!left.ok) {
          return left;
        }
        const right = await this.translateBatchOpenAi(texts.slice(mid), cfg, reqEpoch, cooldownEpoch, reqStartMs, depth + 1);
        if (!right.ok) {
          return right;
        }
        return {
          ok: true,
          provider: 'openai_compatible',
          items: left.items.concat(right.items),
          detectedSourceLang: '',
          error: '',
          attempted: true,
          rateLimited: false,
          quotaExhausted: false,
          cooldownActive: false,
          abortRemainingChunks: false
        };
      }

      return {
        ok: false,
        provider: 'none',
        items: [],
        detectedSourceLang: '',
        error: 'Failed to parse OpenAI-compatible batch response',
        attempted: true,
        rateLimited: false,
        quotaExhausted: false,
        cooldownActive: false,
        abortRemainingChunks: true
      };
    } catch (err) {
      const res = this.handleProviderError('openai_compatible', err as Object, cooldownEpoch);
      res.abortRemainingChunks = true;
      return res;
    }
  }
}
