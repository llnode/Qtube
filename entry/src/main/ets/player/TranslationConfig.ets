// Pure TypeScript translation configuration & protocol helpers (no HarmonyOS imports).
// Safe to unit-test directly under Node.js.

export type TranslationProvider = 'google' | 'bing' | 'openai_compatible';

export interface TranslationLanguageOption {
  code: string;
  name: string;
}

export interface TranslationConfig {
  provider: TranslationProvider;
  targetLang: string;
  aiBaseUrl: string;
  aiModel: string;
  aiApiKey: string;
  aiSystemPrompt: string;
}

export interface OpenAiChatMessage {
  role: 'system' | 'user';
  content: string;
}

export interface OpenAiChatPayload {
  model: string;
  temperature: number;
  messages: OpenAiChatMessage[];
}

export interface BingTranslatorSession {
  origin: string;
  ig: string;
  iid: string;
  key: string;
  token: string;
  expiresAtMs: number;
  cookieHeader: string;
}

export interface OpenAiUrlCheckResult {
  ok: boolean;
  url: string;
  errorCode: string;
}

const BING_DEFAULT_ORIGIN = 'https://www.bing.com';
const BING_DEFAULT_IID = 'translator.5023';
const BING_MIN_TTL_MS = 5 * 60_000;
const BING_MAX_TTL_MS = 45 * 60_000;
const BING_FALLBACK_TTL_MS = 15 * 60_000;

export const DEFAULT_OPENAI_BASE_PLACEHOLDER: string = 'https://api.openai.com/v1';
export const DEFAULT_OPENAI_MODEL_PLACEHOLDER: string = 'gpt-4o-mini';

export const TRANSLATION_TARGET_LANGUAGES: TranslationLanguageOption[] = [
  { code: 'auto', name: '跟随应用语言（默认）' },
  { code: 'zh-Hans', name: '简体中文' },
  { code: 'zh-Hant', name: '繁體中文' },
  { code: 'en', name: 'English' },
  { code: 'ja', name: '日本語' },
  { code: 'ko', name: '한국어' },
  { code: 'es', name: 'Español' },
  { code: 'fr', name: 'Français' },
  { code: 'de', name: 'Deutsch' },
  { code: 'ru', name: 'Русский' },
  { code: 'ar', name: 'العربية' },
  { code: 'pt', name: 'Português' },
  { code: 'vi', name: 'Tiếng Việt' },
  { code: 'th', name: 'ภาษาไทย' },
  { code: 'id', name: 'Bahasa Indonesia' }
];

export function defaultTranslationConfig(): TranslationConfig {
  return {
    provider: 'google',
    targetLang: 'auto',
    aiBaseUrl: '',
    aiModel: '',
    aiApiKey: '',
    aiSystemPrompt: ''
  };
}

export function normalizeTranslationProvider(raw: string): TranslationProvider {
  const clean = (raw || '').trim().toLowerCase();
  if (clean === 'bing' || clean === 'microsoft') {
    return 'bing';
  }
  if (clean === 'openai_compatible' || clean === 'openai' || clean === 'ai') {
    return 'openai_compatible';
  }
  return 'google';
}

export function normalizeTranslationTargetPref(raw: string): string {
  const clean = (raw || '').trim();
  if (!clean || clean === 'auto') {
    return 'auto';
  }
  for (let i = 0; i < TRANSLATION_TARGET_LANGUAGES.length; i++) {
    if (TRANSLATION_TARGET_LANGUAGES[i].code === clean) {
      return clean;
    }
  }
  return 'auto';
}

export function resolveTranslationTargetCode(prefTarget: string, appLocale: string): string {
  const cleanPref = normalizeTranslationTargetPref(prefTarget);
  if (cleanPref !== 'auto') {
    return cleanPref;
  }
  const loc = (appLocale || 'zh-Hans').trim();
  if (!loc) {
    return 'zh-Hans';
  }
  const lower = loc.toLowerCase();
  if (lower.startsWith('zh-hant') || lower.includes('tw') || lower.includes('hk') || lower.includes('mo')) {
    return 'zh-Hant';
  }
  if (lower.startsWith('zh')) {
    return 'zh-Hans';
  }
  const dash = loc.indexOf('-');
  const base = dash > 0 ? loc.slice(0, dash).toLowerCase() : lower;
  for (let i = 0; i < TRANSLATION_TARGET_LANGUAGES.length; i++) {
    if (TRANSLATION_TARGET_LANGUAGES[i].code.toLowerCase() === base) {
      return TRANSLATION_TARGET_LANGUAGES[i].code;
    }
  }
  return 'en';
}

export function toGoogleTranslateCode(targetCode: string): string {
  if (targetCode === 'zh-Hans') return 'zh-CN';
  if (targetCode === 'zh-Hant') return 'zh-TW';
  if (targetCode === 'en') return 'en';
  return targetCode || 'zh-CN';
}

export function toBingTranslateCode(targetCode: string): string {
  if (targetCode === 'zh-Hans') return 'zh-Hans';
  if (targetCode === 'zh-Hant') return 'zh-Hant';
  if (targetCode === 'en') return 'en';
  return targetCode || 'zh-Hans';
}

export function translationTargetDisplayName(targetCode: string): string {
  for (let i = 0; i < TRANSLATION_TARGET_LANGUAGES.length; i++) {
    if (TRANSLATION_TARGET_LANGUAGES[i].code === targetCode) {
      return TRANSLATION_TARGET_LANGUAGES[i].name;
    }
  }
  return targetCode || '简体中文';
}

export function translationProviderLabel(provider: TranslationProvider): string {
  if (provider === 'bing') return 'Microsoft 翻译';
  if (provider === 'openai_compatible') return 'AI 翻译';
  return 'Google 翻译';
}

function isLoopbackOrLanHost(host: string): boolean {
  const h = (host || '').toLowerCase();
  if (h === 'localhost' || h === '127.0.0.1' || h === '[::1]' || h === '::1') {
    return true;
  }
  if (/^10\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(h)) {
    return true;
  }
  if (/^192\.168\.\d{1,3}\.\d{1,3}$/.test(h)) {
    return true;
  }
  const m172 = /^172\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/.exec(h);
  if (m172) {
    const second = Number(m172[1]);
    if (second >= 16 && second <= 31) {
      return true;
    }
  }
  return false;
}

export function normalizeOpenAiCompletionsUrl(rawBaseUrl: string): string {
  let clean = (rawBaseUrl || '').trim();
  if (!clean) {
    return '';
  }
  if (!/^https?:\/\//i.test(clean)) {
    clean = 'https://' + clean;
  }
  while (clean.endsWith('/')) {
    clean = clean.slice(0, -1);
  }
  if (/\/chat\/completions$/i.test(clean)) {
    return clean;
  }
  return clean + '/chat/completions';
}

export function validateOpenAiCompletionsUrl(rawBaseUrl: string): OpenAiUrlCheckResult {
  const url = normalizeOpenAiCompletionsUrl(rawBaseUrl);
  if (!url) {
    return { ok: false, url: '', errorCode: 'empty_url' };
  }
  const m = /^(https?):\/\/([^/?#]+)(\/[^?#]*)?(?:[?#].*)?$/i.exec(url);
  if (!m) {
    return { ok: false, url: '', errorCode: 'invalid_url' };
  }
  const scheme = m[1].toLowerCase();
  const authority = m[2];
  if (authority.indexOf('@') >= 0) {
    return { ok: false, url: '', errorCode: 'embedded_credentials' };
  }
  let host = authority;
  if (authority.startsWith('[')) {
    const endBracket = authority.indexOf(']');
    if (endBracket < 0) {
      return { ok: false, url: '', errorCode: 'invalid_url' };
    }
    host = authority.slice(0, endBracket + 1);
  } else {
    const colon = authority.lastIndexOf(':');
    if (colon >= 0) {
      host = authority.slice(0, colon);
    }
  }
  if (!host) {
    return { ok: false, url: '', errorCode: 'invalid_url' };
  }
  if (scheme === 'http' && !isLoopbackOrLanHost(host)) {
    return { ok: false, url: '', errorCode: 'https_required' };
  }
  return { ok: true, url, errorCode: '' };
}

export function buildOpenAiTranslationPayload(
  text: string,
  targetCode: string,
  model: string,
  customPrompt: string = ''
): OpenAiChatPayload {
  const targetName = translationTargetDisplayName(targetCode);
  const sysPrompt = (customPrompt || '').trim() ||
    ('You are a precise social-media translator. Translate the user\'s YouTube comment naturally into ' +
      targetName + ' (' + targetCode +
      '), preserving tone, slang, timestamps, emoji placeholders, @mentions, and #hashtags. ' +
      'Output ONLY the translated text without explanations or surrounding quotes.');
  return {
    model: (model || '').trim(),
    temperature: 0.2,
    messages: [
      { role: 'system', content: sysPrompt },
      { role: 'user', content: text }
    ]
  };
}

export function parseOpenAiTranslationResponse(rawText: string): string {
  const trimmed = (rawText || '').trim();
  if (!trimmed || !trimmed.startsWith('{')) {
    return '';
  }
  try {
    const root = JSON.parse(trimmed) as Record<string, Object | null | undefined>;
    const choices = root['choices'];
    if (!Array.isArray(choices) || choices.length === 0) {
      return '';
    }
    const first = choices[0] as Record<string, Object | null | undefined>;
    if (!first || typeof first !== 'object') {
      return '';
    }
    const msg = first['message'] as Record<string, Object | null | undefined>;
    if (!msg || typeof msg !== 'object') {
      return '';
    }
    const content = msg['content'];
    if (typeof content === 'string') {
      return content.trim();
    }
    if (Array.isArray(content)) {
      const parts: string[] = [];
      for (let i = 0; i < content.length; i++) {
        const block = content[i] as Record<string, Object | null | undefined>;
        if (block && typeof block['text'] === 'string') {
          parts.push(block['text'] as string);
        }
      }
      return parts.join('').trim();
    }
    return '';
  } catch (_) {
    return '';
  }
}

export function parseBingTranslateJson(rawText: string): string {
  const trimmed = (rawText || '').trim();
  if (!trimmed || !trimmed.startsWith('[')) {
    return '';
  }
  try {
    const parsed = JSON.parse(trimmed) as Object;
    if (!Array.isArray(parsed) || parsed.length === 0) {
      return '';
    }
    const first = (parsed as Object[])[0] as Record<string, Object | null | undefined>;
    if (!first || typeof first !== 'object') {
      return '';
    }
    const list = first['translations'];
    if (!Array.isArray(list) || list.length === 0) {
      return '';
    }
    const tr0 = (list as Object[])[0] as Record<string, Object | null | undefined>;
    if (!tr0 || typeof tr0['text'] !== 'string') {
      return '';
    }
    return (tr0['text'] as string).trim();
  } catch (_) {
    return '';
  }
}

export function normalizeBingOrigin(rawOriginOrUrl: string): string {
  const clean = (rawOriginOrUrl || '').trim();
  const m = /^(https:\/\/(?:www\.|global\.|cn\.)?bing\.com)(?:[/:?#]|$)/i.exec(clean);
  if (m && m[1]) {
    return m[1].toLowerCase();
  }
  return BING_DEFAULT_ORIGIN;
}

export function extractBingCookieHeader(
  existingCookieHeader: string,
  headerObj: Object | null | undefined
): string {
  const cookies: Map<string, string> = new Map<string, string>();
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
  if (headerObj && typeof headerObj === 'object') {
    const map = headerObj as Record<string, Object | null | undefined>;
    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() !== 'set-cookie') {
        continue;
      }
      const raw = map[keys[i]];
      const lines: string[] = [];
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
      for (let j = 0; j < lines.length; j++) {
        const pair = lines[j].split(';')[0].trim();
        const eq = pair.indexOf('=');
        if (eq <= 0) {
          continue;
        }
        const name = pair.slice(0, eq).trim();
        const val = pair.slice(eq + 1).trim();
        if (!name || !val || val === '""' || val.toLowerCase() === 'deleted') {
          if (name) {
            cookies.delete(name);
          }
          continue;
        }
        cookies.set(name, val);
      }
    }
  }
  const out: string[] = [];
  cookies.forEach((v: string, k: string) => {
    out.push(k + '=' + v);
  });
  return out.join('; ');
}

export function parseBingTranslatorSessionHtml(
  html: string,
  origin: string,
  nowMs: number,
  cookieHeader: string = ''
): BingTranslatorSession | null {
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
    iid: iidMatch && iidMatch[1] ? iidMatch[1] : BING_DEFAULT_IID,
    key: paramsMatch[1],
    token: paramsMatch[2],
    expiresAtMs: nowMs + ttlMs,
    cookieHeader
  };
}

export function buildBingTranslateUrl(session: BingTranslatorSession, reqSeq: number): string {
  const seq = Math.max(1, Math.min(999, Math.floor(reqSeq || 1)));
  return normalizeBingOrigin(session.origin) +
    '/ttranslatev3?isVertical=1&&IG=' + encodeURIComponent(session.ig) +
    '&IID=' + encodeURIComponent(session.iid) + '.' + seq.toString();
}

export function buildBingTranslateFormBody(text: string, targetCode: string, session: BingTranslatorSession): string {
  const to = toBingTranslateCode(targetCode);
  return 'fromLang=auto-detect&to=' + encodeURIComponent(to) +
    '&text=' + encodeURIComponent(text) +
    '&key=' + encodeURIComponent(session.key) +
    '&token=' + encodeURIComponent(session.token) +
    '&tryFetchingGenderDebiasedTranslations=true';
}

export function isBingSessionErrorResponse(rawText: string): boolean {
  const trimmed = (rawText || '').trim();
  if (!trimmed.startsWith('{')) {
    return false;
  }
  try {
    const obj = JSON.parse(trimmed) as Record<string, Object | null | undefined>;
    if (!obj || typeof obj !== 'object') {
      return false;
    }
    if (obj['ShowCaptcha'] === true || obj['showCaptcha'] === true) {
      return false;
    }
    const sc = Number(obj['statusCode'] ?? obj['StatusCode'] ?? 0);
    return sc === 205 || sc === 400 || sc === 401 || sc === 403;
  } catch (_) {
    return false;
  }
}

export function isBingCaptchaResponse(rawText: string): boolean {
  const trimmed = (rawText || '').trim();
  if (!trimmed.startsWith('{')) {
    return false;
  }
  try {
    const obj = JSON.parse(trimmed) as Record<string, Object | null | undefined>;
    return Boolean(obj && (obj['ShowCaptcha'] === true || obj['showCaptcha'] === true));
  } catch (_) {
    return false;
  }
}

export function maskTranslationSecret(raw: string): string {
  let msg = String(raw || '');
  msg = msg.replace(/\bsk-[A-Za-z0-9_-]{6,}\b/g, 'sk-***');
  msg = msg.replace(/\bBearer\s+[A-Za-z0-9._\-+=/]{6,}/gi, 'Bearer ***');
  msg = msg.replace(/([?&](?:api[_-]?key|key|token)=)[^&\s]+/gi, '$1***');
  return msg.slice(0, 180);
}

export function buildTranslationCacheTag(cfg: TranslationConfig, appLocale: string): string {
  const target = resolveTranslationTargetCode(cfg.targetLang, appLocale);
  if (cfg.provider === 'google' && cfg.targetLang === 'auto') {
    // Preserve exact legacy cache-key format for default users.
    return target;
  }
  if (cfg.provider === 'openai_compatible') {
    const pHash = hashQuick(cfg.aiBaseUrl + '|' + cfg.aiModel + '|' + cfg.aiSystemPrompt);
    return target + '|ai|' + pHash;
  }
  return target + '|' + cfg.provider;
}

function hashQuick(input: string): string {
  let h = 2166136261;
  for (let i = 0; i < input.length; i++) {
    h ^= input.charCodeAt(i);
    h = Math.imul(h, 16777619) >>> 0;
  }
  return h.toString(16);
}
