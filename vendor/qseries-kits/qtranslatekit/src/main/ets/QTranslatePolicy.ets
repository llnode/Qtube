// @qseries/qtranslatekit — Pure TypeScript translation policy, normalization, skip guard,
// chunking, dual FNV-1a cache keying, strict Bing host validation, and provider response parsers.
// Zero @kit.* imports so every function is directly unit-testable in Node.js.

import { resolveAppLocale } from '@qseries/qlocalizationkit';
import {
  parseCanonicalIpv4,
  parseIpv6Hextets,
  parseStrictHttpUrl,
  redactSecretsInText
} from '@qseries/qnetworkkit';
import {
  QBingSession,
  QOpenAiChatPayload,
  QOpenAiUrlValidationResult,
  QParsedBingTranslation,
  QParsedGoogleTranslation,
  QParsedMyMemoryTranslation,
  QTranslateChunk,
  QTranslateProvider,
  QTranslateTargetLanguage,
  QTRANSLATE_DEFAULT_OPENAI_MODEL,
  QTRANSLATE_TARGET_LANGUAGES
} from './QTranslateTypes';

const BING_DEFAULT_ORIGIN: string = 'https://www.bing.com';
const BING_DEFAULT_IID: string = 'translator.5023';
const BING_MIN_TTL_MS: number = 5 * 60 * 1000;
const BING_MAX_TTL_MS: number = 45 * 60 * 1000;
const BING_FALLBACK_TTL_MS: number = 15 * 60 * 1000;

const VALID_BASE_LANGS: string[] = [
  'zh', 'en', 'fr', 'de', 'ja', 'ko', 'it', 'nl', 'es', 'pt',
  'ar', 'id', 'vi', 'th', 'ms', 'fil', 'tl', 'in', 'sw', 'ru', 'pl', 'tr'
];

function findTargetLanguageEntry(locale: string): QTranslateTargetLanguage | null {
  const resolved = resolveAppLocale(locale);
  for (let i = 0; i < QTRANSLATE_TARGET_LANGUAGES.length; i++) {
    if (QTRANSLATE_TARGET_LANGUAGES[i].code === resolved) {
      return QTRANSLATE_TARGET_LANGUAGES[i];
    }
  }
  return null;
}

export function normalizeTranslateTarget(raw: string): string {
  const clean = (raw || '').trim();
  if (clean.length === 0 || clean.toLowerCase() === 'auto' || clean.toLowerCase() === 'system') {
    return 'auto';
  }
  const base = clean.replace(/_/g, '-').toLowerCase().split('-')[0];
  if (VALID_BASE_LANGS.indexOf(base) < 0) {
    return 'auto';
  }
  const resolved = resolveAppLocale(clean);
  return findTargetLanguageEntry(resolved) !== null ? resolved : 'auto';
}

export function resolveTargetLocale(prefTarget: string, uiLocale: string = 'en-US'): string {
  const norm = normalizeTranslateTarget(prefTarget);
  if (norm !== 'auto') {
    return norm;
  }
  return resolveAppLocale(uiLocale || 'en-US');
}

export function toGoogleLangCode(locale: string): string {
  const clean = (locale || '').trim();
  if (clean.length === 0) {
    return 'en';
  }
  const low = clean.replace(/_/g, '-').toLowerCase();
  if (low === 'zh-cn' || low === 'zh-hans') return 'zh-CN';
  if (low === 'zh-tw' || low === 'zh-hant' || low === 'zh-hk' || low === 'zh-mo') return 'zh-TW';
  if (low === 'fil' || low === 'fil-ph' || low === 'tl') return 'tl';
  const base = low.split('-')[0];
  if (VALID_BASE_LANGS.indexOf(base) >= 0) {
    const entry = findTargetLanguageEntry(clean);
    if (entry !== null) {
      return entry.googleCode;
    }
  }
  return base.length > 0 ? base : 'en';
}

export function toBingLangCode(locale: string): string {
  const clean = (locale || '').trim();
  if (clean.length === 0) {
    return 'en';
  }
  const low = clean.replace(/_/g, '-').toLowerCase();
  if (low === 'zh-cn' || low === 'zh-hans') return 'zh-Hans';
  if (low === 'zh-tw' || low === 'zh-hant' || low === 'zh-hk' || low === 'zh-mo') return 'zh-Hant';
  if (low === 'fil' || low === 'fil-ph' || low === 'tl') return 'fil';
  const base = low.split('-')[0];
  if (VALID_BASE_LANGS.indexOf(base) >= 0) {
    const entry = findTargetLanguageEntry(clean);
    if (entry !== null) {
      return entry.bingCode;
    }
  }
  return base.length > 0 ? base : 'en';
}

export function toMyMemoryLangCode(localeOrCode: string): string {
  const clean = (localeOrCode || '').trim();
  if (clean.length === 0) {
    return 'en';
  }
  const low = clean.replace(/_/g, '-').toLowerCase();
  if (low === 'zh-cn' || low === 'zh-hans') return 'zh-CN';
  if (low === 'zh-tw' || low === 'zh-hant' || low === 'zh-hk' || low === 'zh-mo') return 'zh-TW';
  if (low === 'en-gb') return 'en-GB';
  if (low === 'en' || low === 'en-us') return 'en';
  if (low === 'pt-br') return 'pt-BR';
  if (low === 'pt' || low === 'pt-pt') return 'pt';
  if (low === 'fil' || low === 'fil-ph' || low === 'tl') return 'tl';
  if (low === 'ar' || low.startsWith('ar-')) return 'ar';

  const base = low.split('-')[0];
  if (VALID_BASE_LANGS.indexOf(base) >= 0) {
    const entry = findTargetLanguageEntry(clean);
    if (entry !== null) {
      return entry.myMemoryCode;
    }
  }
  return base.length > 0 ? base : 'en';
}

export function languagePromptName(locale: string): string {
  const entry = findTargetLanguageEntry(locale);
  return entry !== null ? entry.promptName : 'English';
}

function normalizeLangPrimary(code: string): string {
  const base = (code || '').trim().replace(/_/g, '-').toLowerCase().split('-')[0];
  if (base === 'fil') {
    return 'tl';
  }
  if (base === 'in') {
    return 'id';
  }
  if (base === 'iw') {
    return 'he';
  }
  return base;
}

function isTraditionalChineseTag(code: string): boolean {
  const parts = (code || '').trim().replace(/_/g, '-').toLowerCase().split('-');
  for (let i = 1; i < parts.length; i++) {
    const p = parts[i];
    if (p === 'hant' || p === 'tw' || p === 'hk' || p === 'mo') {
      return true;
    }
  }
  return false;
}

/**
 * Checks whether `sourceLang` and `targetLang` represent the same language, matching normalized
 * primary language subtags while strictly distinguishing Simplified (`zh-Hans`/`zh-CN`) from
 * Traditional (`zh-Hant`/`zh-TW`/`zh-HK`/`zh-MO`) Chinese.
 */
export function isSameLanguagePair(sourceLang: string, targetLang: string): boolean {
  const src = (sourceLang || '').trim().replace(/_/g, '-').toLowerCase();
  const dst = (targetLang || '').trim().replace(/_/g, '-').toLowerCase();
  if (
    src.length === 0 ||
    dst.length === 0 ||
    src === 'auto' ||
    dst === 'auto' ||
    src === 'auto-detect' ||
    dst === 'auto-detect'
  ) {
    return false;
  }
  if (src === dst) {
    return true;
  }
  const srcBase = normalizeLangPrimary(src);
  const dstBase = normalizeLangPrimary(dst);
  if (srcBase.length === 0 || dstBase.length === 0 || srcBase !== dstBase) {
    return false;
  }
  if (srcBase === 'zh') {
    return isTraditionalChineseTag(src) === isTraditionalChineseTag(dst);
  }
  return true;
}

function stripSocialTokensForLangDetect(text: string): string {
  return (text || '')
    .replace(/https?:\/\/\S+/gi, ' ')
    .replace(/(^|[\s\u3000])[@#][\p{L}\p{N}_-]+/gu, '$1')
    .trim();
}

/**
 * Decides whether a piece of text can safely bypass translation:
 * - Strips URLs (`https?://...`), `@mentions`, and `#hashtags` before letter/script counting so
 *   URL-only or mention-only posts skip cleanly and CJK posts containing URLs are not misclassified.
 * - Skips empty/whitespace-only strings and pure digits/emoji/punctuation strings using
 *   Unicode `/\p{L}/u` so Hindi/Greek/Hebrew/Indic/Bengali/Tamil/Georgian/Vietnamese-extended
 *   scripts are NEVER falsely skipped.
 * - Honors explicit `sourceLangHint` via `isSameLanguagePair` (skipping matching hints, never
 *   falsely skipping explicit non-matching hints like `zh-CN` -> `zh-Hant` or `fr` -> `en-US`).
 * - Applies script-ratio skip guards for `zh-Hans`/`zh-Hant` (never falsely skipping Japanese
 *   Hiragana/Katakana or Korean Hangul), `ja` (kana >= 15%), `ko` (hangul >= 35%), and `en`
 *   (ASCII latin >= 85% with zero CJK/kana/hangul).
 */
export function shouldSkipTranslationForText(
  text: string,
  targetLocale: string,
  sourceLangHint: string = ''
): boolean {
  const trimmed = (text || '').trim();
  if (trimmed.length === 0) {
    return true;
  }
  const cleaned = stripSocialTokensForLangDetect(trimmed);
  if (cleaned.length === 0) {
    return true;
  }
  // Must contain at least one Unicode letter across any world script
  const letters = cleaned.match(/\p{L}/gu);
  if (!letters || letters.length === 0) {
    return true;
  }

  const target = resolveAppLocale(targetLocale);
  const srcNorm = (sourceLangHint || '').trim().replace(/_/g, '-').toLowerCase();
  const hasExplicitSrc = srcNorm.length > 0 && srcNorm !== 'auto' && srcNorm !== 'auto-detect';
  if (hasExplicitSrc) {
    return isSameLanguagePair(srcNorm, target);
  }

  let cjk = 0;
  let kana = 0;
  let hangul = 0;
  let latin = 0;
  const totalLetters = letters.length;
  for (let i = 0; i < totalLetters; i++) {
    const cp = letters[i].codePointAt(0);
    if (cp === undefined) {
      continue;
    }
    if (
      (cp >= 0x4E00 && cp <= 0x9FFF) ||
      (cp >= 0x3400 && cp <= 0x4DBF) ||
      (cp >= 0xF900 && cp <= 0xFAFF) ||
      (cp >= 0x20000 && cp <= 0x2EBEF)
    ) {
      cjk += 1;
    } else if ((cp >= 0x3040 && cp <= 0x309F) || (cp >= 0x30A0 && cp <= 0x30FF)) {
      kana += 1;
    } else if (
      (cp >= 0xAC00 && cp <= 0xD7AF) ||
      (cp >= 0x1100 && cp <= 0x11FF) ||
      (cp >= 0x3130 && cp <= 0x318F)
    ) {
      hangul += 1;
    } else if ((cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A)) {
      latin += 1;
    }
  }

  // Script-level guard for Chinese targets: NEVER falsely skip Japanese (Hiragana/Katakana) or Korean (Hangul)
  if (target === 'zh-Hans' || target === 'zh-Hant') {
    if (kana > 0 || hangul > 0) {
      return false;
    }
    const otherLetters = totalLetters - cjk;
    if (cjk >= 4 && cjk > otherLetters) {
      return true;
    }
    return false;
  }

  const targetBase = normalizeLangPrimary(target);
  if (targetBase === 'ja') {
    return kana / totalLetters >= 0.15;
  }
  if (targetBase === 'ko') {
    return hangul / totalLetters >= 0.35;
  }
  if (targetBase === 'en') {
    return latin / totalLetters >= 0.85 && cjk === 0 && kana === 0 && hangul === 0;
  }

  return false;
}

export function fnv1aHashHex(input: string): string {
  let hash = 0x811c9dc5;
  const s = input || '';
  for (let i = 0; i < s.length; i++) {
    hash ^= s.charCodeAt(i);
    hash = (hash + ((hash << 1) + (hash << 4) + (hash << 7) + (hash << 8) + (hash << 24))) >>> 0;
  }
  return hash.toString(16).padStart(8, '0');
}

export function fnv1aHashHexAlt(input: string): string {
  let hash = 0x9e3779b9;
  const s = input || '';
  for (let i = s.length - 1; i >= 0; i--) {
    hash ^= (s.charCodeAt(i) ^ ((i + 1) * 31)) & 0xffff;
    hash = (hash + ((hash << 1) + (hash << 4) + (hash << 7) + (hash << 8) + (hash << 24))) >>> 0;
  }
  return hash.toString(16).padStart(8, '0');
}

/**
 * Dual independent 32-bit FNV-1a hashes + exact UTF-16 length (64-bit hash + length),
 * preventing 32-bit birthday collisions in large persistent translation caches.
 */
export function dualHashHex(input: string): string {
  const s = input || '';
  return `${fnv1aHashHex(s)}_${fnv1aHashHexAlt(s)}_${s.length}`;
}

export function hashTextList(texts: string[]): string {
  return dualHashHex(texts.join('\u001e'));
}

export function buildTranslateCacheKey(
  text: string,
  targetLocale: string,
  providers: QTranslateProvider[],
  openaiModel: string = '',
  openaiBaseUrl: string = '',
  sourceLangHint: string = '',
  openaiPrompt: string = '',
  openaiTemperature: number = 0.1
): string {
  const trimmed = (text || '').trim();
  const target = resolveAppLocale(targetLocale);
  const provKey = providers.length > 0 ? providers.join(',') : 'default';
  const hasOpenAi = providers.indexOf('openai_compatible') >= 0;
  let modelPart = 'builtin';
  if (hasOpenAi) {
    const cleanModel = (openaiModel || '').trim() || QTRANSLATE_DEFAULT_OPENAI_MODEL;
    const urlHash = dualHashHex(normalizeOpenAiCompletionsUrl(openaiBaseUrl, true));
    const promptHash = dualHashHex((openaiPrompt || '').trim());
    const tempTag = Number.isFinite(openaiTemperature) ? Math.round(openaiTemperature * 100) : 10;
    modelPart = `${cleanModel}@${urlHash}@${promptHash}@t${tempTag}`;
  }
  const hintPart = (sourceLangHint || '').trim().toLowerCase() || 'auto';
  const contentHash = dualHashHex(trimmed);
  return `qt2|${target}|${provKey}|${modelPart}|${hintPart}|${contentHash}`;
}

export function sanitizeForBatch(text: string): string {
  return (text || '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .replace(/\n+/g, ' ')
    .replace(/[ \t]{2,}/g, ' ')
    .trim();
}

export function chunkTextsForTranslation(
  texts: string[],
  maxChars: number = 1400,
  maxItems: number = 10
): QTranslateChunk[] {
  const safeMaxChars = Math.max(100, Math.floor(maxChars));
  const safeMaxItems = Math.max(1, Math.floor(maxItems));
  const chunks: QTranslateChunk[] = [];
  let curIndices: number[] = [];
  let curTexts: string[] = [];
  let curChars = 0;

  for (let i = 0; i < texts.length; i++) {
    const t = texts[i];
    const len = t.length + 2;
    if (curIndices.length > 0 && (curChars + len > safeMaxChars || curIndices.length >= safeMaxItems)) {
      chunks.push({ indices: curIndices, texts: curTexts });
      curIndices = [];
      curTexts = [];
      curChars = 0;
    }
    curIndices.push(i);
    curTexts.push(t);
    curChars += len;
  }
  if (curIndices.length > 0) {
    chunks.push({ indices: curIndices, texts: curTexts });
  }
  return chunks;
}

export function splitTranslatedBatch(translatedJoined: string, expectedCount: number): string[] | undefined {
  if (expectedCount <= 0) {
    return [];
  }
  if (expectedCount === 1) {
    const single = (translatedJoined || '').trim();
    return single.length > 0 ? [single] : undefined;
  }
  const normalized = (translatedJoined || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').trim();
  if (normalized.length === 0) {
    return undefined;
  }
  const byDouble = normalized.split(/\n{2,}/)
    .map((s: string) => s.trim())
    .filter((s: string) => s.length > 0);
  if (byDouble.length === expectedCount) {
    return byDouble;
  }
  const bySingle = normalized.split(/\n+/)
    .map((s: string) => s.trim())
    .filter((s: string) => s.length > 0);
  if (bySingle.length === expectedCount) {
    return bySingle;
  }
  return undefined;
}

export function splitLongTextForMyMemory(text: string, maxChars: number = 380): string[] {
  const safeMax = Math.max(80, Math.floor(maxChars));
  const clean = sanitizeForBatch(text);
  if (clean.length <= safeMax) {
    return clean.length > 0 ? [clean] : [];
  }
  const parts: string[] = [];
  let remaining = clean;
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

export function parseGoogleGtxResponse(rawJson: string): QParsedGoogleTranslation {
  if (!rawJson || rawJson.trim().length === 0) {
    return { text: '', detectedLang: '' };
  }
  try {
    const parsed = JSON.parse(rawJson) as Object[];
    if (!Array.isArray(parsed) || !Array.isArray(parsed[0])) {
      return { text: '', detectedLang: '' };
    }
    const segs = parsed[0] as Object[];
    let out = '';
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (Array.isArray(seg) && (seg as Object[]).length > 0 && typeof (seg as Object[])[0] === 'string') {
        out += (seg as Object[])[0] as string;
      }
    }
    const detected = typeof parsed[2] === 'string' ? (parsed[2] as string) : '';
    return { text: out.trim(), detectedLang: detected };
  } catch (_) {
    return { text: '', detectedLang: '' };
  }
}

function looksLikeLangCode(val: string): boolean {
  const clean = (val || '').trim();
  return /^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})?$/i.test(clean);
}

/**
 * Parses Google `clients5.google.com/translate_a/t` responses for single or multi-`q=` batch
 * requests, returning aligned per-item `{ text, detectedLang }` entries while preserving
 * intra-item newlines.
 */
export function parseGoogleClients5BatchResponse(
  rawJson: string,
  expectedCount: number
): QParsedGoogleTranslation[] | undefined {
  const trimmed = (rawJson || '').trim();
  if (trimmed.length === 0 || expectedCount <= 0) {
    return undefined;
  }
  try {
    const parsed = JSON.parse(trimmed) as Object;
    if (Array.isArray(parsed)) {
      const outer = parsed as Object[];
      if (outer.length === 0) {
        return undefined;
      }
      if (expectedCount === 1 && Array.isArray(outer[0]) && Array.isArray((outer[0] as Object[])[0])) {
        const gtx = parseGoogleGtxResponse(trimmed);
        return gtx.text.length > 0 ? [gtx] : undefined;
      }
      if (Array.isArray(outer[0])) {
        if (outer.length !== expectedCount) {
          return undefined;
        }
        const out: QParsedGoogleTranslation[] = [];
        for (let i = 0; i < expectedCount; i++) {
          const item = outer[i];
          if (Array.isArray(item)) {
            const pair = item as Object[];
            const txt = typeof pair[0] === 'string' ? (pair[0] as string).trim() : '';
            const lang = typeof pair[1] === 'string' ? (pair[1] as string).trim() : '';
            if (txt.length === 0) {
              return undefined;
            }
            out.push({ text: txt, detectedLang: lang });
          } else if (typeof item === 'string') {
            const txt = (item as string).trim();
            if (txt.length === 0) {
              return undefined;
            }
            out.push({ text: txt, detectedLang: '' });
          } else {
            return undefined;
          }
        }
        return out;
      }
      if (typeof outer[0] === 'string') {
        if (expectedCount === 1) {
          const firstStr = (outer[0] as string).trim();
          if (firstStr.length === 0) {
            return undefined;
          }
          if (outer.length === 2 && typeof outer[1] === 'string' && looksLikeLangCode(outer[1] as string)) {
            return [{ text: firstStr, detectedLang: (outer[1] as string).trim() }];
          }
          if (outer.length === 1) {
            return [{ text: firstStr, detectedLang: '' }];
          }
          return undefined;
        }
        if (outer.length === expectedCount) {
          const out: QParsedGoogleTranslation[] = [];
          for (let i = 0; i < expectedCount; i++) {
            if (typeof outer[i] !== 'string') {
              return undefined;
            }
            const txt = (outer[i] as string).trim();
            if (txt.length === 0) {
              return undefined;
            }
            out.push({ text: txt, detectedLang: '' });
          }
          return out;
        }
      }
      return undefined;
    }
    if (expectedCount === 1 && parsed && typeof parsed === 'object') {
      const single = parseGoogleClients5Response(trimmed);
      return single.text.length > 0 ? [single] : undefined;
    }
    return undefined;
  } catch (_) {
    return undefined;
  }
}

export function parseGoogleClients5Response(rawJson: string): QParsedGoogleTranslation {
  const trimmed = (rawJson || '').trim();
  if (trimmed.length === 0) {
    return { text: '', detectedLang: '' };
  }
  try {
    const parsed = JSON.parse(trimmed) as Object;
    if (Array.isArray(parsed)) {
      const outer = parsed as Object[];
      if (outer.length === 0) {
        return { text: '', detectedLang: '' };
      }
      if (Array.isArray(outer[0]) && Array.isArray((outer[0] as Object[])[0])) {
        return parseGoogleGtxResponse(trimmed);
      }
      if (Array.isArray(outer[0])) {
        const parts: string[] = [];
        let detected = '';
        for (let i = 0; i < outer.length; i++) {
          const item = outer[i];
          if (Array.isArray(item)) {
            const pair = item as Object[];
            if (typeof pair[0] === 'string') {
              parts.push(pair[0] as string);
            }
            if (detected.length === 0 && typeof pair[1] === 'string') {
              detected = pair[1] as string;
            }
          }
        }
        return { text: parts.join('\n').trim(), detectedLang: detected };
      }
      if (typeof outer[0] === 'string') {
        if (outer.length === 2 && typeof outer[1] === 'string' && looksLikeLangCode(outer[1] as string)) {
          return { text: (outer[0] as string).trim(), detectedLang: (outer[1] as string).trim() };
        }
        const parts: string[] = [];
        for (let i = 0; i < outer.length; i++) {
          if (typeof outer[i] === 'string') {
            parts.push(outer[i] as string);
          }
        }
        return { text: parts.join('\n').trim(), detectedLang: '' };
      }
      return { text: '', detectedLang: '' };
    }
    if (parsed && typeof parsed === 'object') {
      const obj = parsed as Record<string, Object | null | undefined>;
      const sentences = obj['sentences'];
      if (Array.isArray(sentences)) {
        const arr = sentences as Object[];
        let out = '';
        for (let i = 0; i < arr.length; i++) {
          const s = arr[i] as Record<string, Object | null | undefined>;
          if (s && typeof s['trans'] === 'string') {
            out += s['trans'] as string;
          }
        }
        const src = typeof obj['src'] === 'string' ? (obj['src'] as string) : '';
        return { text: out.trim(), detectedLang: src };
      }
    }
    return { text: '', detectedLang: '' };
  } catch (_) {
    return { text: '', detectedLang: '' };
  }
}

/**
 * Single-pass HTML entity decoder supporting named entities (`&nbsp;`, `&quot;`, `&apos;`,
 * `&lt;`, `&gt;`, `&amp;`) plus decimal (`&#123;`) and hex (`&#x1F600;`) numeric character references.
 */
export function decodeBasicHtmlEntities(s: string): string {
  return (s || '').replace(/&(?:#x([0-9a-fA-F]+)|#(\d+)|(quot|apos|lt|gt|amp|nbsp));/gi, (
    match: string,
    hexStr: string,
    decStr: string,
    named: string
  ): string => {
    if (hexStr) {
      const code = Number.parseInt(hexStr, 16);
      if (Number.isFinite(code) && code > 0 && code <= 0x10FFFF) {
        try {
          return String.fromCodePoint(code);
        } catch (_) {
          return match;
        }
      }
      return match;
    }
    if (decStr) {
      const code = Number.parseInt(decStr, 10);
      if (Number.isFinite(code) && code > 0 && code <= 0x10FFFF) {
        try {
          return String.fromCodePoint(code);
        } catch (_) {
          return match;
        }
      }
      return match;
    }
    const low = (named || '').toLowerCase();
    if (low === 'quot') return '"';
    if (low === 'apos') return '\'';
    if (low === 'lt') return '<';
    if (low === 'gt') return '>';
    if (low === 'amp') return '&';
    if (low === 'nbsp') return ' ';
    return match;
  });
}

export function parseMyMemoryResponse(rawJson: string): QParsedMyMemoryTranslation {
  if (!rawJson || rawJson.trim().length === 0) {
    return { ok: false, text: '', quotaFinished: false, error: 'Empty translation response' };
  }
  try {
    const obj = JSON.parse(rawJson) as Record<string, Object | null | undefined>;
    const status = Number(obj['responseStatus'] || 0);
    const quotaFinished = obj['quotaFinished'] === true;
    const details = typeof obj['responseDetails'] === 'string' ? (obj['responseDetails'] as string) : '';
    const rd = obj['responseData'] as Record<string, Object | null | undefined> | undefined;
    const rawTxt = rd && typeof rd['translatedText'] === 'string' ? (rd['translatedText'] as string).trim() : '';
    const txt = decodeBasicHtmlEntities(rawTxt).trim();
    const isQuotaWarning = quotaFinished ||
      status === 429 ||
      txt.toUpperCase().indexOf('MYMEMORY WARNING') >= 0 ||
      details.toUpperCase().indexOf('MYMEMORY WARNING') >= 0;
    if (isQuotaWarning) {
      return { ok: false, text: '', quotaFinished: true, error: 'MyMemory quota exhausted' };
    }
    if (status !== 200 || txt.length === 0) {
      return { ok: false, text: '', quotaFinished: false, error: details || 'MyMemory service unavailable' };
    }
    return { ok: true, text: txt, quotaFinished: false, error: '' };
  } catch (_) {
    return { ok: false, text: '', quotaFinished: false, error: 'Failed to parse MyMemory response' };
  }
}

/**
 * Strictly validates that `rawUrl` is an HTTPS `bing.com` or `*.bing.com` URL without
 * userinfo (`@`), backslashes (`\`), or control chars — blocking `https://www.bing.com:443@evil.com`.
 */
export function isBingHostUrl(rawUrl: string): boolean {
  const parsed = parseStrictHttpUrl(rawUrl);
  if (!parsed || parsed.scheme !== 'https' || parsed.hasUserinfo) {
    return false;
  }
  const host = parsed.host;
  return host === 'bing.com' || host.endsWith('.bing.com');
}

export function normalizeBingOrigin(rawOriginOrUrl: string): string {
  const parsed = parseStrictHttpUrl(rawOriginOrUrl);
  if (!parsed || parsed.scheme !== 'https' || parsed.hasUserinfo) {
    return BING_DEFAULT_ORIGIN;
  }
  const host = parsed.host;
  if (host !== 'bing.com' && !host.endsWith('.bing.com')) {
    return BING_DEFAULT_ORIGIN;
  }
  return parsed.port === 443 ? `https://${host}` : `https://${host}:${parsed.port}`;
}

function isCookieExpiredOrCleared(val: string, attrParts: string[]): boolean {
  if (!val || val === '""' || val.toLowerCase() === 'deleted') {
    return true;
  }
  for (let i = 1; i < attrParts.length; i++) {
    const attr = attrParts[i].trim();
    const eq = attr.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const attrName = attr.slice(0, eq).trim().toLowerCase();
    const attrVal = attr.slice(eq + 1).trim();
    if (attrName === 'max-age') {
      const secs = Number(attrVal);
      if (Number.isFinite(secs) && secs <= 0) {
        return true;
      }
    }
  }
  return false;
}

/**
 * Merges incoming `Set-Cookie` headers (`string[]`, `string`, or header record) into an existing
 * `Cookie` header string, removing cookies whose value is empty/`""`/`deleted` or `Max-Age=0`.
 */
export function extractBingCookieHeader(
  existingCookieHeader: string,
  setCookiesOrHeaders: string[] | string | Object | null | undefined
): string {
  const cookies: Map<string, string> = new Map();
  if (existingCookieHeader) {
    const prevParts = existingCookieHeader.split(';');
    for (let i = 0; i < prevParts.length; i++) {
      const p = prevParts[i].trim();
      const eq = p.indexOf('=');
      if (eq > 0) {
        const k = p.slice(0, eq).trim();
        const v = p.slice(eq + 1).trim();
        if (k && v) {
          cookies.set(k, v);
        }
      }
    }
  }

  const lines: string[] = [];
  if (Array.isArray(setCookiesOrHeaders)) {
    const arr = setCookiesOrHeaders as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (typeof arr[i] === 'string' && (arr[i] as string).length > 0) {
        lines.push(arr[i] as string);
      }
    }
  } else if (typeof setCookiesOrHeaders === 'string') {
    if (setCookiesOrHeaders.length > 0) {
      const split = setCookiesOrHeaders.split(/,(?=\s*[A-Za-z0-9_.-]+=)/);
      for (let s = 0; s < split.length; s++) {
        lines.push(split[s]);
      }
    }
  } else if (setCookiesOrHeaders && typeof setCookiesOrHeaders === 'object') {
    const map = setCookiesOrHeaders as Record<string, Object | null | undefined>;
    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() !== 'set-cookie') {
        continue;
      }
      const raw = map[keys[i]];
      if (typeof raw === 'string') {
        const split = raw.split(/,(?=\s*[A-Za-z0-9_.-]+=)/);
        for (let s = 0; s < split.length; s++) {
          lines.push(split[s]);
        }
      } else if (Array.isArray(raw)) {
        const arr = raw as Object[];
        for (let a = 0; a < arr.length; a++) {
          if (typeof arr[a] === 'string') {
            lines.push(arr[a] as string);
          }
        }
      }
    }
  }

  for (let j = 0; j < lines.length; j++) {
    const attrParts = lines[j].split(';');
    const pair = attrParts[0].trim();
    const eq = pair.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const name = pair.slice(0, eq).trim();
    const val = pair.slice(eq + 1).trim();
    if (!name) {
      continue;
    }
    if (isCookieExpiredOrCleared(val, attrParts)) {
      cookies.delete(name);
      continue;
    }
    cookies.set(name, val);
  }

  const outParts: string[] = [];
  cookies.forEach((v: string, k: string) => {
    outParts.push(`${k}=${v}`);
  });
  return outParts.join('; ');
}

export function parseBingSessionHtml(
  html: string,
  origin: string = BING_DEFAULT_ORIGIN,
  nowMs: number = Date.now(),
  cookieHeader: string = ''
): QBingSession | null {
  const src = html || '';
  if (src.length < 200) {
    return null;
  }
  const igMatch = /IG\s*:\s*["']([A-Za-z0-9_-]{16,64})["']/.exec(src);
  const paramsMatch = /params_AbusePreventionHelper\s*=\s*\[\s*(\d+)\s*,\s*["']([^"']+)["']\s*,\s*(\d+)\s*\]/.exec(src);
  if (!igMatch || !igMatch[1] || !paramsMatch || !paramsMatch[1] || !paramsMatch[2]) {
    return null;
  }
  const iidMatch = /data-iid\s*=\s*["']([A-Za-z0-9._-]+)["']/i.exec(src);
  const rawTtl = Number(paramsMatch[3]);
  const ttlMs = Number.isFinite(rawTtl) && rawTtl > 0
    ? Math.max(BING_MIN_TTL_MS, Math.min(BING_MAX_TTL_MS, Math.floor(rawTtl * 0.85)))
    : BING_FALLBACK_TTL_MS;
  return {
    origin: normalizeBingOrigin(origin),
    ig: igMatch[1],
    iid: (iidMatch && iidMatch[1]) ? iidMatch[1] : BING_DEFAULT_IID,
    key: paramsMatch[1],
    token: paramsMatch[2],
    expiresAtMs: nowMs + ttlMs,
    cookieHeader: cookieHeader || ''
  };
}

export function buildBingTranslateUrl(session: QBingSession, seq: number = 1): string {
  const origin = normalizeBingOrigin(session.origin);
  const safeSeq = Math.max(1, Math.floor(seq));
  return `${origin}/ttranslatev3?isVertical=1&&IG=${encodeURIComponent(session.ig)}&IID=${encodeURIComponent(session.iid)}.${safeSeq}`;
}

export function buildBingTranslateFormBody(
  text: string,
  targetLocale: string,
  session: QBingSession,
  sourceLangHint: string = ''
): string {
  const to = toBingLangCode(targetLocale);
  const cleanHint = (sourceLangHint || '').trim();
  const fromLang = (cleanHint.length > 0 && cleanHint.toLowerCase() !== 'auto')
    ? toBingLangCode(cleanHint)
    : 'auto-detect';
  return `fromLang=${encodeURIComponent(fromLang)}&to=${encodeURIComponent(to)}&text=${encodeURIComponent(text)}&key=${encodeURIComponent(session.key)}&token=${encodeURIComponent(session.token)}&tryFetchingGenderDebiasedTranslations=true`;
}

export function parseBingTranslateResponse(rawJson: string): QParsedBingTranslation {
  const trimmed = (rawJson || '').trim();
  if (trimmed.length === 0) {
    return { text: '', detectedLang: '', isSessionError: false, captchaRequired: false };
  }
  try {
    const parsed = JSON.parse(trimmed) as Object;
    if (Array.isArray(parsed) && parsed.length > 0) {
      const first = (parsed as Object[])[0] as Record<string, Object | null | undefined>;
      if (!first || typeof first !== 'object') {
        return { text: '', detectedLang: '', isSessionError: false, captchaRequired: false };
      }
      const detObj = first['detectedLanguage'] as Record<string, Object | null | undefined> | undefined;
      const detectedLang = detObj && typeof detObj['language'] === 'string' ? (detObj['language'] as string) : '';
      const list = first['translations'];
      if (!Array.isArray(list) || list.length === 0) {
        return { text: '', detectedLang: detectedLang, isSessionError: false, captchaRequired: false };
      }
      const tr0 = (list as Object[])[0] as Record<string, Object | null | undefined>;
      const txt = tr0 && typeof tr0['text'] === 'string' ? (tr0['text'] as string).trim() : '';
      return { text: txt, detectedLang: detectedLang, isSessionError: false, captchaRequired: false };
    }
    if (parsed && typeof parsed === 'object') {
      const obj = parsed as Record<string, Object | null | undefined>;
      if (obj['ShowCaptcha'] === true || obj['showCaptcha'] === true) {
        return { text: '', detectedLang: '', isSessionError: false, captchaRequired: true };
      }
      const sc = Number(obj['statusCode'] ?? obj['StatusCode'] ?? 0);
      const isSessErr = sc === 205 || sc === 400 || sc === 401 || sc === 403;
      return { text: '', detectedLang: '', isSessionError: isSessErr, captchaRequired: false };
    }
    return { text: '', detectedLang: '', isSessionError: false, captchaRequired: false };
  } catch (_) {
    return { text: '', detectedLang: '', isSessionError: false, captchaRequired: false };
  }
}

function isPrivateIpv4Octets(a: number, b: number, c: number): boolean {
  if (a === 0 || a === 10 || a === 127) {
    return true;
  }
  if (a === 169 && b === 254) {
    return true;
  }
  if (a === 172 && b >= 16 && b <= 31) {
    return true;
  }
  if (a === 192 && b === 0 && (c === 0 || c === 2)) {
    return true;
  }
  if (a === 192 && b === 168) {
    return true;
  }
  if (a === 198 && (b === 18 || b === 19)) {
    return true;
  }
  if (a === 198 && b === 51 && c === 100) {
    return true;
  }
  if (a === 203 && b === 0 && c === 113) {
    return true;
  }
  if (a === 100 && b >= 64 && b <= 127) {
    return true;
  }
  if (a >= 224) {
    return true;
  }
  return false;
}

function isPrivateIpv6Host(rawHost: string): boolean {
  const noZone = rawHost.indexOf('%') >= 0 ? rawHost.slice(0, rawHost.indexOf('%')) : rawHost;
  const s = parseIpv6Hextets(noZone);
  if (!s) {
    return false;
  }
  const s0 = s[0];
  const s1 = s[1];
  const s2 = s[2];
  const s3 = s[3];
  const s4 = s[4];
  const s5 = s[5];
  const s6 = s[6];
  const s7 = s[7];

  // Unspecified (::) and loopback (::1)
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0 && s6 === 0 && (s7 === 0 || s7 === 1)) {
    return true;
  }
  // IPv4-mapped IPv6 (::ffff:0:0/96)
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0xffff) {
    return isPrivateIpv4Octets((s6 >> 8) & 0xff, s6 & 0xff, (s7 >> 8) & 0xff);
  }
  // ULA (fc00::/7)
  if ((s0 & 0xfe00) === 0xfc00) {
    return true;
  }
  // Link-local (fe80::/10)
  if ((s0 & 0xffc0) === 0xfe80) {
    return true;
  }
  // Multicast (ff00::/8)
  if ((s0 & 0xff00) === 0xff00) {
    return true;
  }
  // NAT64 (64:ff9b::/32, covering well-known 64:ff9b::/96 and local-use 64:ff9b:1::/48)
  if (s0 === 0x0064 && s1 === 0xff9b) {
    return true;
  }
  // 6to4 (2002::/16)
  if (s0 === 0x2002) {
    return true;
  }
  // Teredo (2001:0::/32)
  if (s0 === 0x2001 && s1 === 0x0000) {
    return true;
  }
  // Documentation (RFC 3849: 2001:db8::/32)
  if (s0 === 0x2001 && s1 === 0x0db8) {
    return true;
  }
  return false;
}

/**
 * Checks whether a host is loopback, private/local/documentation IPv4 (`0.0.0.0/8`, `10.0.0.0/8`,
 * `100.64.0.0/10`, `127.0.0.0/8`, `169.254.0.0/16`, `172.16.0.0/12`, `192.0.0.0/24`,
 * `192.0.2.0/24`, `192.168.0.0/16`, `198.18.0.0/15`, `198.51.100.0/24`, `203.0.113.0/24`,
 * multicast/reserved `224+`), private/special/documentation IPv6 (`::`, `::1`, ULA `fc00::/7`,
 * link-local `fe80::/10`, multicast `ff00::/8`, NAT64 `64:ff9b::`, 6to4 `2002::`, Teredo
 * `2001:0::`, RFC 3849 `2001:db8::/32`, or private IPv4-mapped `::ffff:...`), or local/internal
 * hostname (`localhost`, `*.localhost`, `*.local`, `*.internal`, `*.lan`, `metadata.google.internal`).
 */
export function isPrivateLanHost(host: string): boolean {
  const raw = (host || '').trim().toLowerCase();
  if (raw.length === 0) {
    return false;
  }
  const unbracketed = raw.startsWith('[') && raw.endsWith(']')
    ? raw.slice(1, raw.length - 1)
    : raw;
  if (unbracketed.includes(':')) {
    return isPrivateIpv6Host(unbracketed);
  }
  const clean = unbracketed.replace(/\.+$/, '');
  if (
    clean === 'localhost' ||
    clean.endsWith('.localhost') ||
    clean.endsWith('.local') ||
    clean.endsWith('.internal') ||
    clean.endsWith('.lan') ||
    clean === 'metadata.google.internal'
  ) {
    return true;
  }
  const octets = parseCanonicalIpv4(clean);
  if (!octets) {
    return false;
  }
  return isPrivateIpv4Octets(octets[0], octets[1], octets[2]);
}

/**
 * Checks whether an endpoint URL (or schemeless host/authority) points to a loopback, private LAN,
 * internal cloud metadata, or special-use IPv4/IPv6 address that must not be routed via a public
 * cloud relay.
 */
export function isPrivateOrLocalEndpoint(rawUrl: string): boolean {
  const clean = (rawUrl || '').trim();
  if (clean.length === 0) {
    return false;
  }
  if (!clean.includes('/') && clean.includes(':') && !clean.startsWith('[') && !/^https?:/i.test(clean)) {
    if (parseIpv6Hextets(clean.indexOf('%') >= 0 ? clean.slice(0, clean.indexOf('%')) : clean) !== null) {
      return isPrivateLanHost(clean);
    }
  }
  let candidate = clean;
  if (!/^https?:\/\//i.test(candidate)) {
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(candidate)) {
      return false;
    }
    candidate = `https://${candidate}`;
  }
  const parsed = parseStrictHttpUrl(candidate);
  if (!parsed) {
    return false;
  }
  return isPrivateLanHost(parsed.host);
}

export function validateOpenAiCompletionsUrl(
  rawBaseUrl: string,
  allowLanHttp: boolean = true
): QOpenAiUrlValidationResult {
  const trimmed = (rawBaseUrl || '').trim();
  if (trimmed.length === 0) {
    return { ok: false, normalizedUrl: '', errorCode: 'empty_url' };
  }
  if (/[\x00-\x1f\x7f\s\\]/.test(trimmed)) {
    return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
  }

  let candidate = trimmed;
  if (!/^https?:\/\//i.test(candidate)) {
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(candidate)) {
      return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
    }
    if (!candidate.startsWith('[')) {
      const colonIdx = candidate.indexOf(':');
      const slashIdx = candidate.indexOf('/');
      if (colonIdx > 0 && (slashIdx < 0 || colonIdx < slashIdx)) {
        const afterColon = candidate.slice(colonIdx + 1, slashIdx >= 0 ? slashIdx : candidate.length);
        if (!/^\d{1,5}$/.test(afterColon)) {
          return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
        }
      }
    }
    const firstSep = candidate.search(/[/?#]/);
    const tentativeAuth = firstSep >= 0 ? candidate.slice(0, firstSep) : candidate;
    if (tentativeAuth.indexOf('@') >= 0) {
      return { ok: false, normalizedUrl: '', errorCode: 'embedded_credentials' };
    }
    const tentativeHostMatch = /^(\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)(?::(\d{1,5}))?$/.exec(tentativeAuth);
    if (!tentativeHostMatch) {
      return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
    }
    const tentativeHost = tentativeHostMatch[1].toLowerCase();
    const isTentativeLoopback = tentativeHost === 'localhost' || tentativeHost === '127.0.0.1' || tentativeHost === '[::1]';
    const useHttp = isTentativeLoopback || (allowLanHttp && isPrivateLanHost(tentativeHost));
    candidate = `${useHttp ? 'http' : 'https'}://${candidate}`;
  }

  const m = /^(https?):\/\/([^/?#]+)([^?#]*)$/i.exec(candidate);
  if (!m) {
    return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
  }
  const scheme = m[1].toLowerCase();
  const authority = m[2];
  const rawPath = m[3] || '';
  if (authority.indexOf('@') >= 0) {
    return { ok: false, normalizedUrl: '', errorCode: 'embedded_credentials' };
  }
  const hostMatch = /^(\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)(?::(\d{1,5}))?$/.exec(authority);
  if (!hostMatch) {
    return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
  }
  const host = hostMatch[1].toLowerCase();
  if (host.length === 0 || host.startsWith('.') || host.indexOf('..') >= 0) {
    return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
  }
  if (hostMatch[2] !== undefined) {
    const port = Number(hostMatch[2]);
    if (isNaN(port) || port < 1 || port > 65535) {
      return { ok: false, normalizedUrl: '', errorCode: 'invalid_url' };
    }
  }
  const isLoopback = host === 'localhost' || host === '127.0.0.1' || host === '[::1]';
  const httpPermitted = isLoopback || (allowLanHttp && isPrivateLanHost(host));
  if (scheme === 'http' && !httpPermitted) {
    return { ok: false, normalizedUrl: '', errorCode: 'https_required' };
  }
  const cleanPath = rawPath.replace(/\/+$/, '');
  const normalizedBase = `${scheme}://${authority}${cleanPath}`;
  const normalizedUrl = /\/chat\/completions$/i.test(normalizedBase)
    ? normalizedBase
    : `${normalizedBase}/chat/completions`;
  return { ok: true, normalizedUrl: normalizedUrl, errorCode: '' };
}

export function normalizeOpenAiCompletionsUrl(rawBaseUrl: string, allowLanHttp: boolean = false): string {
  const res = validateOpenAiCompletionsUrl(rawBaseUrl, allowLanHttp);
  return res.ok ? res.normalizedUrl : '';
}

export function isLoopbackOpenAiUrl(normalizedUrl: string): boolean {
  return /^https?:\/\/(?:localhost|127\.0\.0\.1|\[::1\])(?::\d{1,5})?(?:\/|$)/i.test((normalizedUrl || '').trim());
}

export function buildOpenAiSingleTextPayload(
  model: string,
  text: string,
  targetLang: string,
  customSystemPrompt: string = '',
  temperature: number = 0.2
): QOpenAiChatPayload {
  const resolvedTarget = resolveAppLocale(targetLang);
  const targetName = languagePromptName(resolvedTarget);
  const resolvedModel = (model || '').trim() || QTRANSLATE_DEFAULT_OPENAI_MODEL;
  const safeTemp = Number.isFinite(temperature) ? Math.max(0, Math.min(1.5, temperature)) : 0.2;
  const defaultPrompt =
    `You are a precise translator. Translate the user's text naturally into ${targetName} (${resolvedTarget}), ` +
    'preserving tone, proper nouns, numbers, timestamps, formatting, @mentions, and #hashtags. ' +
    'Output ONLY the translated text without explanations or surrounding quotes.';
  const sysPrompt = (customSystemPrompt || '').trim() || defaultPrompt;

  return {
    model: resolvedModel,
    temperature: safeTemp,
    messages: [
      { role: 'system', content: sysPrompt },
      { role: 'user', content: text }
    ]
  };
}

export function buildOpenAiBatchPayload(
  texts: string[],
  targetLocale: string,
  model: string = QTRANSLATE_DEFAULT_OPENAI_MODEL,
  customSystemPrompt: string = '',
  temperature: number = 0.1
): QOpenAiChatPayload {
  const targetName = languagePromptName(targetLocale);
  const resolvedModel = (model || '').trim() || QTRANSLATE_DEFAULT_OPENAI_MODEL;
  const safeTemp = Number.isFinite(temperature) ? Math.max(0, Math.min(1.5, temperature)) : 0.1;
  const defaultPrompt =
    `You are a professional translator. Translate every string in the input JSON array faithfully into ${targetName} (${resolveAppLocale(targetLocale)}). ` +
    'Preserve proper nouns, numbers, formatting, mentions, hashtags, and tone. ' +
    'Output ONLY a valid JSON array of translated strings with the exact same length and order as the input array.';
  const sysPrompt = (customSystemPrompt || '').trim() || defaultPrompt;

  return {
    model: resolvedModel,
    temperature: safeTemp,
    messages: [
      { role: 'system', content: sysPrompt },
      { role: 'user', content: JSON.stringify(texts) }
    ]
  };
}

export function stripThinkAndCodeFence(raw: string): string {
  const noThink = (raw || '').replace(/<think>[\s\S]*?<\/think>/gi, '').trim();
  const m = /^```(?:json)?\s*([\s\S]*?)\s*```$/i.exec(noThink);
  if (m) {
    return m[1].trim();
  }
  return noThink;
}

export function parseOpenAiSingleTextResponse(rawJson: string): string {
  if (!rawJson || rawJson.trim().length === 0) {
    return '';
  }
  try {
    const obj = JSON.parse(rawJson) as Record<string, Object | null | undefined>;
    const choices = obj['choices'] as Object[] | undefined;
    if (!Array.isArray(choices) || choices.length === 0) {
      return '';
    }
    const first = choices[0] as Record<string, Object | null | undefined>;
    const msg = first ? (first['message'] as Record<string, Object | null | undefined> | undefined) : undefined;
    const rawContent = msg ? msg['content'] : (first ? first['text'] : undefined);

    let contentStr = '';
    if (typeof rawContent === 'string') {
      contentStr = rawContent;
    } else if (Array.isArray(rawContent)) {
      const blocks = rawContent as Object[];
      const acc: string[] = [];
      for (let i = 0; i < blocks.length; i++) {
        const b = blocks[i] as Record<string, Object | null | undefined>;
        if (b && typeof b['text'] === 'string') {
          acc.push(b['text'] as string);
        }
      }
      contentStr = acc.join('');
    }
    return stripThinkAndCodeFence(contentStr);
  } catch (_) {
    return '';
  }
}

export function parseOpenAiBatchResponse(rawJson: string, expectedCount: number): string[] | undefined {
  if (!rawJson || expectedCount <= 0) {
    return undefined;
  }
  try {
    const obj = JSON.parse(rawJson) as Record<string, Object | null | undefined>;
    const choices = obj['choices'] as Object[] | undefined;
    if (!Array.isArray(choices) || choices.length === 0) {
      return undefined;
    }
    const first = choices[0] as Record<string, Object | null | undefined>;
    const msg = first ? (first['message'] as Record<string, Object | null | undefined> | undefined) : undefined;
    const rawContent = msg ? msg['content'] : (first ? first['text'] : undefined);

    let contentStr = '';
    if (typeof rawContent === 'string') {
      contentStr = rawContent;
    } else if (Array.isArray(rawContent)) {
      const blocks = rawContent as Object[];
      const acc: string[] = [];
      for (let i = 0; i < blocks.length; i++) {
        const b = blocks[i] as Record<string, Object | null | undefined>;
        if (b && typeof b['text'] === 'string') {
          acc.push(b['text'] as string);
        }
      }
      contentStr = acc.join('');
    }

    const content = stripThinkAndCodeFence(contentStr);
    if (content.length === 0) {
      return undefined;
    }

    let parsedContent: Object | undefined = undefined;
    try {
      parsedContent = JSON.parse(content) as Object;
    } catch (_) {
      if (expectedCount === 1) {
        return [content];
      }
      return undefined;
    }

    if (Array.isArray(parsedContent)) {
      const arr = parsedContent as Object[];
      if (arr.length !== expectedCount) {
        return undefined;
      }
      const out: string[] = [];
      for (let i = 0; i < arr.length; i++) {
        if (typeof arr[i] !== 'string') {
          return undefined;
        }
        const cleaned = (arr[i] as string).trim();
        if (cleaned.length === 0) {
          return undefined;
        }
        out.push(cleaned);
      }
      return out;
    }

    if (parsedContent && typeof parsedContent === 'object') {
      const asObj = parsedContent as Record<string, Object | null | undefined>;
      const maybeArr = asObj['translations'] as Object[] | undefined;
      if (Array.isArray(maybeArr) && maybeArr.length === expectedCount) {
        const out: string[] = [];
        for (let i = 0; i < maybeArr.length; i++) {
          if (typeof maybeArr[i] !== 'string') {
            return undefined;
          }
          const cleaned = (maybeArr[i] as string).trim();
          if (cleaned.length === 0) {
            return undefined;
          }
          out.push(cleaned);
        }
        return out;
      }
    }

    if (expectedCount === 1 && typeof parsedContent === 'string') {
      const single = (parsedContent as string).trim();
      return single.length > 0 ? [single] : undefined;
    }
    return undefined;
  } catch (_) {
    return undefined;
  }
}

export function extractOpenAiErrorMessage(rawJson: string): string {
  try {
    const obj = JSON.parse(rawJson) as Record<string, Object | null | undefined>;
    const err = obj['error'] as Record<string, Object | null | undefined> | undefined;
    if (err && typeof err['message'] === 'string') {
      return redactSecretsInText((err['message'] as string).trim()).slice(0, 140);
    }
  } catch (_) {}
  return '';
}

export function isOpenAiQuotaExhaustedBody(rawJson: string): boolean {
  const trimmed = (rawJson || '').trim();
  if (trimmed.length === 0) {
    return false;
  }
  try {
    const obj = JSON.parse(trimmed) as Record<string, Object | null | undefined>;
    const err = obj['error'] as Record<string, Object | null | undefined> | undefined;
    if (err && typeof err === 'object') {
      const code = typeof err['code'] === 'string' ? (err['code'] as string).toLowerCase() : '';
      const type = typeof err['type'] === 'string' ? (err['type'] as string).toLowerCase() : '';
      const msg = typeof err['message'] === 'string' ? (err['message'] as string).toLowerCase() : '';
      if (code === 'insufficient_quota' || type === 'insufficient_quota') {
        return true;
      }
      if (msg.indexOf('insufficient_quota') >= 0 || msg.indexOf('exceeded your current quota') >= 0) {
        return true;
      }
    }
  } catch (_) {}
  return trimmed.toLowerCase().indexOf('insufficient_quota') >= 0;
}
