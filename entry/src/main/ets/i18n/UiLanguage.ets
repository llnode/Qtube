import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { QidSdk } from '@qseries/qaccountkit';
import {
  formatLocalizedString,
  isRtlLocale as isKitRtlLocale,
  QRuntimeI18n,
  QRuntimeI18nConfig,
  resolveAppLocale
} from '@qseries/qlocalizationkit';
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

const ZH_HANS_DISPLAY: Record<string, string> = {
  '订阅频道': '订阅',
  '下载视频': '下载',
  '频道卡片': '频道',
  '播放列表卡片': '播放列表',
  '沉浸光感关闭': '关闭'
};

const I18N_CONFIG: QRuntimeI18nConfig = {
  sourceLocale: 'zh-Hans',
  rawfileDir: 'ui-locales',
  choiceStorageKey: 'qtubeUiLanguage',
  localeStorageKey: 'qtubeUiLocale',
  syncOsLanguage: false,
  sourceDisplayOverrides: ZH_HANS_DISPLAY,
  onLocaleChanged: (resolvedLocale: string, _isRtl: boolean): void => {
    QidSdk.setLocale(resolvedLocale);
  }
};

const runtimeI18n: QRuntimeI18n = new QRuntimeI18n(I18N_CONFIG);

let locale: string = '';
let choice: string = 'system';
let generation: number = 0;
let updatingSystemLanguage: boolean = false;

function mapAppLocaleToQtubeLocale(appLocale: string): string {
  if (appLocale === 'ar') {
    return 'ar-SA';
  }
  if (appLocale === 'es-419') {
    return 'es-ES';
  }
  if (appLocale === 'pt-BR') {
    return 'pt-PT';
  }
  for (let i = 0; i < UI_LANGUAGES.length; i++) {
    const val = UI_LANGUAGES[i].value;
    if (val !== 'system' && val === appLocale) {
      return val;
    }
  }
  return 'en-US';
}

export function resolveUiLocale(tag: string): string {
  return mapAppLocaleToQtubeLocale(resolveAppLocale(tag));
}

export function resolveSystemUiLocale(): string {
  return mapAppLocaleToQtubeLocale(runtimeI18n.deviceLocale());
}

export function isRtlLocale(tag?: string): boolean {
  const target = (tag && tag.length > 0) ? tag : getActiveUiLocale();
  return isKitRtlLocale(target);
}

export function getActiveUiLocale(): string {
  return locale || resolveSystemUiLocale();
}

export function tr(source: string, _locale: string = ''): string {
  return runtimeI18n.t(source);
}

export function trf(source: string, args: string[], _locale: string = ''): string {
  const template = tr(source, _locale);
  if (args.length === 0) {
    return template;
  }
  let extra: Array<string | number> | undefined = undefined;
  if (args.length > 3) {
    extra = [];
    for (let i = 3; i < args.length; i++) {
      extra.push(args[i] ?? '');
    }
  }
  return formatLocalizedString(
    template,
    args[0] ?? '',
    args.length > 1 ? (args[1] ?? '') : undefined,
    args.length > 2 ? (args[2] ?? '') : undefined,
    extra,
    false
  );
}

export async function setUiLanguage(context: common.UIAbilityContext, language: string,
  persist: boolean = false): Promise<void> {
  const selectedChoice = language === 'system' ? 'system' : resolveUiLocale(language);
  const nextLocale = selectedChoice === 'system' ? resolveSystemUiLocale() : selectedChoice;
  if (locale === nextLocale && choice === selectedChoice && !persist) {
    return;
  }
  const revision = ++generation;
  if (persist) {
    const store = await preferences.getPreferences(context, { name: 'qtube-language' });
    if (revision !== generation) {
      return;
    }
    await store.put('language', selectedChoice);
    await store.flush();
    if (revision !== generation) {
      return;
    }
  }
  runtimeI18n.applyLanguage(
    context,
    selectedChoice,
    false,
    selectedChoice === 'system' ? nextLocale : undefined,
    false
  );
  locale = nextLocale;
  choice = selectedChoice;
  // Preserve Qtube's exact 17-option tags (notably 'ar-SA') in AppStorage so Settings selection matches UI_LANGUAGES.
  AppStorage.setOrCreate<string>('qtubeUiLanguage', selectedChoice);
  AppStorage.setOrCreate<string>('qtubeUiLocale', nextLocale);
  QidSdk.setLocale(nextLocale);
}

export async function initializeUiLanguage(context: common.UIAbilityContext): Promise<void> {
  const store = await preferences.getPreferences(context, { name: 'qtube-language' });
  const saved = await store.get('language', 'system');
  const selected = typeof saved === 'string' &&
    UI_LANGUAGES.some((option: SettingChoice) => option.value === saved) ? saved : 'system';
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
