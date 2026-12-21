import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { i18n } from '@kit.LocalizationKit';
import { SettingChoice } from '../player/PlaybackPreferences';

export const UI_LANGUAGES: SettingChoice[] = [
  { value: 'system', label: '跟随系统' },
  { value: 'zh-Hans', label: '简体中文' }, { value: 'zh-Hant', label: '繁體中文' },
  { value: 'en-US', label: 'English (US)' }, { value: 'en-GB', label: 'English (UK)' },
  { value: 'de-DE', label: 'Deutsch' }, { value: 'es-ES', label: 'Español' },
  { value: 'fr-FR', label: 'Français' }, { value: 'it-IT', label: 'Italiano' },
  { value: 'ja-JP', label: '日本語' }, { value: 'ko-KR', label: '한국어' },
  { value: 'nl-NL', label: 'Nederlands' }, { value: 'pl-PL', label: 'Polski' },
  { value: 'pt-PT', label: 'Português' }, { value: 'ru-RU', label: 'Русский' },
  { value: 'tr-TR', label: 'Türkçe' }, { value: 'ar-SA', label: 'العربية' }
];

let dictionary: Record<string, string> = {};
let enFallbackDictionary: Record<string, string> = {};
let enFallbackLoaded: boolean = false;
let locale = '';
let choice = 'system';
let generation = 0;
let updatingSystemLanguage = false;

export function resolveUiLocale(tag: string): string {
  const raw = (tag || '').trim();
  if (!raw) {
    return 'en-US';
  }
  const parts = raw.toLowerCase().replace(/_/g, '-').split('-');
  if (parts[0] === 'zh') {
    return parts.includes('hant') || (!parts.includes('hans') &&
      parts.some(part => ['hk', 'mo', 'tw'].includes(part))) ? 'zh-Hant' : 'zh-Hans';
  }
  if (parts[0] === 'en') {
    return parts.includes('gb') ? 'en-GB' : 'en-US';
  }
  if (parts[0] === 'ar') {
    return 'ar-SA';
  }
  return UI_LANGUAGES.find(option => option.value.startsWith(parts[0] + '-'))?.value ?? 'en-US';
}

export function resolveSystemUiLocale(): string {
  try {
    return resolveUiLocale(i18n.System.getSystemLanguage());
  } catch (_) {
    return 'en-US';
  }
}

export function isRtlLocale(tag?: string): boolean {
  const target = (tag && tag.length > 0) ? tag : (locale || resolveSystemUiLocale());
  return resolveUiLocale(target) === 'ar-SA';
}

export function getActiveUiLocale(): string {
  return locale || resolveSystemUiLocale();
}

const ZH_HANS_DISPLAY: Record<string, string> = {
  '订阅频道': '订阅',
  '下载视频': '下载',
  '频道卡片': '频道',
  '播放列表卡片': '播放列表',
  '沉浸光感关闭': '关闭'
};

export function tr(source: string, _locale: string = ''): string {
  const effectiveLocale = locale || resolveSystemUiLocale();
  if (effectiveLocale === 'zh-Hans') {
    return ZH_HANS_DISPLAY[source] || source;
  }
  const hit = dictionary[source];
  if (hit && hit.length > 0) {
    return hit;
  }
  const fallback = enFallbackDictionary[source];
  if (fallback && fallback.length > 0) {
    return fallback;
  }
  return source;
}

export function trf(source: string, args: string[], _locale: string = ''): string {
  let text = tr(source, _locale);
  for (let i = 0; i < args.length; i++) {
    const token = '{' + i.toString() + '}';
    text = text.split(token).join(args[i] ?? '');
  }
  return text;
}

export async function setUiLanguage(context: common.UIAbilityContext, language: string,
  persist: boolean = false): Promise<void> {
  const nextLocale = language === 'system' ? resolveSystemUiLocale() : resolveUiLocale(language);
  if (locale === nextLocale && choice === language && !persist) {
    return;
  }
  const revision = ++generation;
  let next: Record<string, string> = {};
  if (nextLocale !== 'zh-Hans') {
    const bytes = await context.resourceManager.getRawFileContent('ui-locales/' + nextLocale + '.json');
    next = JSON.parse(new util.TextDecoder('utf-8').decodeWithStream(bytes)) as Record<string, string>;
    if (nextLocale === 'en-US') {
      enFallbackDictionary = next;
      enFallbackLoaded = true;
    } else if (!enFallbackLoaded) {
      try {
        const enBytes = await context.resourceManager.getRawFileContent('ui-locales/en-US.json');
        enFallbackDictionary = JSON.parse(new util.TextDecoder('utf-8').decodeWithStream(enBytes)) as Record<string, string>;
        enFallbackLoaded = true;
      } catch (_) {}
    }
  }
  if (revision !== generation) return;
  if (persist) {
    const store = await preferences.getPreferences(context, { name: 'qtube-language' });
    if (revision !== generation) return;
    await store.put('language', language);
    await store.flush();
  }
  if (revision !== generation) return;
  locale = nextLocale;
  choice = language;
  dictionary = next;
  AppStorage.setOrCreate('qtubeUiLanguage', language);
  AppStorage.setOrCreate('qtubeUiLocale', nextLocale);
}

export async function initializeUiLanguage(context: common.UIAbilityContext): Promise<void> {
  const store = await preferences.getPreferences(context, { name: 'qtube-language' });
  const saved = await store.get('language', 'system');
  const selected = typeof saved === 'string' && UI_LANGUAGES.some(option => option.value === saved) ? saved : 'system';
  await setUiLanguage(context, selected);
}

export function updateSystemUiLanguage(context: common.UIAbilityContext): void {
  if (updatingSystemLanguage || !locale || choice !== 'system') {
    return;
  }
  updatingSystemLanguage = true;
  setUiLanguage(context, 'system')
    .catch(() => {})
    .finally(() => {
      updatingSystemLanguage = false;
    });
}
