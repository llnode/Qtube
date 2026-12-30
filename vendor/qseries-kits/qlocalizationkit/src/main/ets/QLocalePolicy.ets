// @qseries/qlocalizationkit — Unified 24-Language Locale Normalization, RTL & Formatting Policy.
// Pure TypeScript (zero HarmonyOS runtime imports) for direct Node.js unit testing.

export class QAppLanguage {
  tag: string;
  name: string;
  country: string;

  constructor(tag: string, name: string, country: string = '') {
    this.tag = tag;
    this.name = name;
    this.country = country;
  }
}

/**
 * Unified Q-series 24-language roster (plus `'system'` auto-follow as first item).
 */
export const Q_SUPPORTED_LANGUAGES: QAppLanguage[] = [
  new QAppLanguage('system', 'Auto (Follow System)'),
  new QAppLanguage('zh-Hans', '简体中文（中国）', 'cn'),
  new QAppLanguage('zh-Hant', '繁體中文（港澳臺）', 'cn'),
  new QAppLanguage('en-US', 'English (US)', 'us'),
  new QAppLanguage('en-GB', 'English (UK)', 'gb'),
  new QAppLanguage('fr-FR', 'Français', 'fr'),
  new QAppLanguage('de-DE', 'Deutsch', 'de'),
  new QAppLanguage('ja-JP', '日本語', 'jp'),
  new QAppLanguage('ko-KR', '한국어', 'kr'),
  new QAppLanguage('it-IT', 'Italiano', 'it'),
  new QAppLanguage('nl-NL', 'Nederlands', 'nl'),
  new QAppLanguage('es-ES', 'Español', 'es'),
  new QAppLanguage('pt-PT', 'Português', 'pt'),
  new QAppLanguage('ar', 'العربية', 'sa'),
  new QAppLanguage('es-419', 'Español (Latinoamérica)', 'mx'),
  new QAppLanguage('id-ID', 'Bahasa Indonesia', 'id'),
  new QAppLanguage('pt-BR', 'Português (Brasil)', 'br'),
  new QAppLanguage('vi-VN', 'Tiếng Việt', 'vn'),
  new QAppLanguage('th-TH', 'ไทย', 'th'),
  new QAppLanguage('ms-MY', 'Bahasa Melayu', 'my'),
  new QAppLanguage('fil-PH', 'Filipino', 'ph'),
  new QAppLanguage('sw', 'Kiswahili', 'ke'),
  new QAppLanguage('tr-TR', 'Türkçe', 'tr'),
  new QAppLanguage('ru-RU', 'Русский', 'ru'),
  new QAppLanguage('pl-PL', 'Polski', 'pl'),
];

const LATAM_REGIONS: string[] = [
  '419', 'mx', 'ar', 'bo', 'cl', 'co', 'cr', 'cu', 'do', 'ec', 'sv', 'gt', 'hn', 'ni', 'pa', 'py', 'pe', 'pr', 'uy', 've', 'us', 'bz',
];

const TRADITIONAL_ZH_REGIONS: string[] = ['tw', 'hk', 'mo'];
const RTL_BASE_LANGS: string[] = ['ar', 'he', 'iw', 'fa', 'ur'];

const BASE_LANG_CODES: string[] = [
  'fr', 'de', 'ja', 'ko', 'it', 'nl', 'es', 'pt', 'ru', 'pl', 'id', 'vi', 'th', 'ms', 'tr'
];
const TARGET_LOCALES: string[] = [
  'fr-FR', 'de-DE', 'ja-JP', 'ko-KR', 'it-IT', 'nl-NL', 'es-ES', 'pt-PT',
  'ru-RU', 'pl-PL', 'id-ID', 'vi-VN', 'th-TH', 'ms-MY', 'tr-TR'
];

export function resolveAppLocale(language: string): string {
  const clean = (language || '').trim().replace(/_/g, '-').toLowerCase();
  if (!clean) {
    return 'en-US';
  }
  const parts = clean.split('-');
  const base = parts[0];
  if (base === 'zh') {
    let isHant = parts.includes('hant');
    if (!isHant && !parts.includes('hans')) {
      for (let i = 0; i < TRADITIONAL_ZH_REGIONS.length; i++) {
        if (parts.includes(TRADITIONAL_ZH_REGIONS[i])) {
          isHant = true;
          break;
        }
      }
    }
    return isHant ? 'zh-Hant' : 'zh-Hans';
  }
  if (base === 'en') {
    return parts.includes('gb') ? 'en-GB' : 'en-US';
  }
  if (base === 'es') {
    for (let i = 0; i < LATAM_REGIONS.length; i++) {
      if (parts.includes(LATAM_REGIONS[i])) {
        return 'es-419';
      }
    }
    return 'es-ES';
  }
  if (base === 'pt') {
    return parts.includes('br') ? 'pt-BR' : 'pt-PT';
  }
  if (base === 'ar') {
    return 'ar';
  }
  if (base === 'sw') {
    return 'sw';
  }
  if (base === 'fil' || base === 'tl') {
    return 'fil-PH';
  }
  if (base === 'in') {
    return 'id-ID';
  }
  const idx = BASE_LANG_CODES.indexOf(base);
  return idx >= 0 ? TARGET_LOCALES[idx] : 'en-US';
}

function isCanonicalLanguageTag(tag: string): boolean {
  for (let i = 0; i < Q_SUPPORTED_LANGUAGES.length; i++) {
    if (Q_SUPPORTED_LANGUAGES[i].tag === tag) {
      return true;
    }
  }
  return false;
}

export function validLanguageChoice(value: string): boolean {
  const clean = (value || '').trim();
  if (isCanonicalLanguageTag(clean)) {
    return true;
  }
  const lower = clean.replace(/_/g, '-').toLowerCase();
  return lower === 'ar-sa' || lower === 'tr' || lower === 'tr-tr';
}

export function normalizeLanguageChoice(raw: string): string {
  const clean = (raw || '').trim();
  if (!clean || clean.toLowerCase() === 'system' || clean.toLowerCase() === 'auto') {
    return 'system';
  }
  if (isCanonicalLanguageTag(clean)) {
    return clean;
  }
  const lower = clean.replace(/_/g, '-').toLowerCase();
  const base = lower.split('-')[0];
  if (base === 'ar') return 'ar';
  if (base === 'zh' || base === 'en' || base === 'es' || base === 'pt' ||
    base === 'sw' || base === 'fil' || base === 'tl' || base === 'in' ||
    BASE_LANG_CODES.indexOf(base) >= 0) {
    return resolveAppLocale(clean);
  }
  return 'system';
}

export function languageNativeName(value: string): string {
  const clean = normalizeLanguageChoice(value);
  for (let i = 0; i < Q_SUPPORTED_LANGUAGES.length; i++) {
    if (Q_SUPPORTED_LANGUAGES[i].tag === clean) {
      return Q_SUPPORTED_LANGUAGES[i].name;
    }
  }
  return Q_SUPPORTED_LANGUAGES[0].name;
}

export function isRtlLocale(locale: string): boolean {
  const clean = (locale || '').trim().replace(/_/g, '-').toLowerCase();
  if (!clean) {
    return false;
  }
  const base = clean.split('-')[0];
  return RTL_BASE_LANGS.includes(base) || resolveAppLocale(clean) === 'ar';
}

/**
 * Returns candidate locale filenames in lookup order, bridging legacy `ar-SA.json` vs `ar.json`
 * and letting regional variants (`es-419`, `pt-BR`, `en-GB`) fall back cleanly to sibling packs.
 */
export function localePackFileCandidates(locale: string): string[] {
  const resolved = resolveAppLocale(locale);
  if (resolved === 'ar') {
    return ['ar', 'ar-SA'];
  }
  if (resolved === 'es-419') {
    return ['es-419', 'es-ES'];
  }
  if (resolved === 'pt-BR') {
    return ['pt-BR', 'pt-PT'];
  }
  if (resolved === 'en-GB') {
    return ['en-GB', 'en-US'];
  }
  return [resolved];
}

function normalizeBcp47(tag: string): string {
  return (tag || '').trim().replace(/_/g, '-').toLowerCase();
}

function isTraditionalZhParts(parts: string[]): boolean {
  if (parts.length === 0 || parts[0] !== 'zh') {
    return false;
  }
  if (parts.includes('hant')) {
    return true;
  }
  if (parts.includes('hans')) {
    return false;
  }
  for (let i = 0; i < TRADITIONAL_ZH_REGIONS.length; i++) {
    if (parts.includes(TRADITIONAL_ZH_REGIONS[i])) {
      return true;
    }
  }
  return false;
}

function isSimplifiedZhParts(parts: string[]): boolean {
  if (parts.length === 0 || parts[0] !== 'zh') {
    return false;
  }
  if (parts.includes('hans')) {
    return true;
  }
  if (parts.includes('hant')) {
    return false;
  }
  return parts.includes('cn') || parts.includes('sg') || parts.includes('my');
}

/**
 * Resolves a target locale tag against the device's supported OS system languages
 * (e.g. `i18n.System.getSystemLanguages()`) before calling `ApplicationContext.setLanguage()`.
 * - Exact case-insensitive match returns the matched OS entry.
 * - `zh-Hant` / `zh-Hans` preserve script distinction (`zh-Hant` prefers `zh-Hant*`, then
 *   Traditional Chinese regional tags, and never maps to `zh-Hans`; symmetrically for `zh-Hans`).
 * - Other locales prefer same primary + region subtag when present, then primary prefix match
 *   (`lang === primary || lang.startsWith(primary + '-')`), else return `locale`.
 */
export function resolveSupportedSystemLanguage(
  locale: string,
  availableSystemLanguages: string[]
): string {
  const trimmed = (locale || '').trim();
  if (trimmed.length === 0 || !availableSystemLanguages || availableSystemLanguages.length === 0) {
    return trimmed;
  }
  const normTarget = normalizeBcp47(trimmed);
  if (normTarget.length === 0) {
    return trimmed;
  }

  for (let i = 0; i < availableSystemLanguages.length; i++) {
    const candidate = availableSystemLanguages[i];
    if (candidate && normalizeBcp47(candidate) === normTarget) {
      return candidate;
    }
  }

  const targetParts = normTarget.split('-');
  const primary = targetParts[0];

  if (primary === 'zh') {
    const wantsHant = isTraditionalZhParts(targetParts);
    const wantsHans = isSimplifiedZhParts(targetParts);
    if (wantsHant) {
      for (let i = 0; i < availableSystemLanguages.length; i++) {
        const candidate = availableSystemLanguages[i];
        const normCand = normalizeBcp47(candidate);
        if (normCand === 'zh-hant' || normCand.startsWith('zh-hant-')) {
          return candidate;
        }
      }
      for (let i = 0; i < availableSystemLanguages.length; i++) {
        const candidate = availableSystemLanguages[i];
        const candParts = normalizeBcp47(candidate).split('-');
        if (isTraditionalZhParts(candParts)) {
          return candidate;
        }
      }
      return trimmed;
    }
    if (wantsHans) {
      for (let i = 0; i < availableSystemLanguages.length; i++) {
        const candidate = availableSystemLanguages[i];
        const normCand = normalizeBcp47(candidate);
        if (normCand === 'zh-hans' || normCand.startsWith('zh-hans-')) {
          return candidate;
        }
      }
      for (let i = 0; i < availableSystemLanguages.length; i++) {
        const candidate = availableSystemLanguages[i];
        const candParts = normalizeBcp47(candidate).split('-');
        if (isSimplifiedZhParts(candParts) || (candParts.length === 1 && candParts[0] === 'zh')) {
          return candidate;
        }
      }
      return trimmed;
    }
  }

  if (targetParts.length >= 2) {
    const lastSubtag = targetParts[targetParts.length - 1];
    if (lastSubtag.length === 2 || lastSubtag.length === 3) {
      for (let i = 0; i < availableSystemLanguages.length; i++) {
        const candidate = availableSystemLanguages[i];
        const candParts = normalizeBcp47(candidate).split('-');
        if (candParts[0] === primary && candParts.length >= 2 && candParts.includes(lastSubtag)) {
          return candidate;
        }
      }
    }
  }

  const prefix = primary + '-';
  for (let i = 0; i < availableSystemLanguages.length; i++) {
    const candidate = availableSystemLanguages[i];
    const normCand = normalizeBcp47(candidate);
    if (normCand === primary || normCand.startsWith(prefix)) {
      return candidate;
    }
  }

  return trimmed;
}

/**
 * Formats `{0}`, `{1}`, `{2}`, ... positional placeholders in a single pass (preventing chained
 * placeholder expansion when an argument contains `{1}`). Optionally strips `::context`
 * disambiguation suffixes only when `stripContextSuffix` is true (source fallback literals).
 */
export function formatLocalizedString(
  template: string,
  p0?: string | number,
  p1?: string | number,
  p2?: string | number,
  extra?: Array<string | number>,
  stripContextSuffix: boolean = false
): string {
  let out = template;
  if (stripContextSuffix) {
    const ctxSep = out.indexOf('::');
    if (ctxSep > 0) {
      out = out.slice(0, ctxSep);
    }
  }
  const hasArgs = p0 !== undefined || p1 !== undefined || p2 !== undefined || (extra !== undefined && extra.length > 0);
  if (!hasArgs) {
    return out;
  }
  const values: Array<string | number | undefined> = [p0, p1, p2];
  if (extra && extra.length > 0) {
    for (let i = 0; i < extra.length; i++) {
      values.push(extra[i]);
    }
  }
  return out.replace(/\{(\d+)\}/g, (match: string, idxStr: string): string => {
    const idx = Number.parseInt(idxStr, 10);
    if (idx >= 0 && idx < values.length && values[idx] !== undefined) {
      return String(values[idx]);
    }
    return match;
  });
}

/**
 * Formats `{key}` named placeholders in a single pass (preventing chained placeholder expansion
 * when a parameter value itself contains `{otherKey}`). Preserves unmatched `{key}` tokens verbatim
 * and only consults own properties of `params` (ignoring inherited prototype keys).
 */
export function formatNamedLocalizedString(
  template: string,
  params: Record<string, string | number>
): string {
  const ownKeys: string[] = Object.keys(params);
  if (ownKeys.length === 0) {
    return template;
  }
  return template.replace(/\{([A-Za-z0-9_]+)\}/g, (match: string, key: string): string => {
    if (ownKeys.indexOf(key) >= 0) {
      const value = params[key];
      if (value !== undefined) {
        return String(value);
      }
    }
    return match;
  });
}
