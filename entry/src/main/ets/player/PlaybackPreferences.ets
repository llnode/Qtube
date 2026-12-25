import { url as arkUrl } from '@kit.ArkTS';
import { connection } from '@kit.NetworkKit';
import { i18n } from '@kit.LocalizationKit';

export interface SettingChoice {
  value: string;
  label: string;
}

export const DEFAULT_QUALITY = 'hd1080';
export const QUALITY_WIFI_KEY = 'qtubeQualityWifi';
export const QUALITY_CELLULAR_KEY = 'qtubeQualityCellular';
export const QUALITY_DEFAULT_KEY = 'qtubePlaybackQuality';
export const HIDE_SUB_SHORTS_KEY = 'qtubeHideSubShorts';
export const HOME_HIDE_WATCHED_KEY = 'qtubeHomeHideWatched';
export const SYNC_YT_HISTORY_KEY = 'qtubeSyncYtHistory';
export const AUTOPLAY_NEXT_KEY = 'qtubeAutoplayNext';
export const MINI_PLAYER_ENABLED_KEY = 'qtubeMiniPlayerEnabled';
export const AUTO_TRANSLATE_CAPTIONS_KEY = 'qtubeAutoTranslateCaptions';
export type GlassIntensity = 'strong' | 'balanced' | 'subtle' | 'off';
export const GLASS_INTENSITY_KEY = 'qtubeGlassIntensity';
export const DEFAULT_GLASS_INTENSITY: GlassIntensity = 'balanced';
export const GLASS_INTENSITY_CHOICES: SettingChoice[] = [
  { value: 'strong', label: '强' },
  { value: 'balanced', label: '均衡' },
  { value: 'subtle', label: '弱' },
  { value: 'off', label: '沉浸光感关闭' }
];

export function normalizeGlassIntensity(raw?: Object | null): GlassIntensity {
  if (raw === 'strong') {
    return 'strong';
  }
  if (raw === 'subtle') {
    return 'subtle';
  }
  if (raw === 'off') {
    return 'off';
  }
  return DEFAULT_GLASS_INTENSITY;
}
export const QUALITY_CHOICES: SettingChoice[] = [
  { value: 'highres', label: '8K · 4320p' },
  { value: 'hd2160', label: '4K · 2160p' },
  { value: 'hd1440', label: '2K · 1440p' },
  { value: 'hd1080', label: '高清 · 1080p' },
  { value: 'hd720', label: '720p' },
  { value: 'auto', label: '自动' }
];
export const NETWORK_QUALITY_CHOICES: SettingChoice[] = [
  { value: 'auto', label: '自动' },
  { value: 'hd2160', label: '4K · 2160p' },
  { value: 'hd1440', label: '2K · 1440p' },
  { value: 'hd1080', label: '高清 · 1080p' },
  { value: 'hd720', label: '720p' },
  { value: 'large', label: '480p' },
  { value: 'medium', label: '360p' }
];
export const STREAM_QUALITIES: SettingChoice[] = [
  { value: 'highres', label: '4320p' },
  { value: 'hd2160', label: '2160p' },
  { value: 'hd1440', label: '1440p' },
  { value: 'hd1080', label: '1080p' },
  { value: 'hd720', label: '720p' },
  { value: 'large', label: '480p' },
  { value: 'medium', label: '360p' },
  { value: 'small', label: '240p' },
  { value: 'tiny', label: '144p' }
];
export const CONTENT_LANGUAGES: SettingChoice[] = [
  { value: '', label: '默认' },
  { value: 'zh-CN', label: '简体中文' },
  { value: 'zh-TW', label: '繁體中文' },
  { value: 'en', label: 'English' },
  { value: 'en-GB', label: 'English (UK)' },
  { value: 'ja', label: '日本語' },
  { value: 'ko', label: '한국어' },
  { value: 'fr', label: 'Français' }, { value: 'de', label: 'Deutsch' },
  { value: 'it', label: 'Italiano' }, { value: 'nl', label: 'Nederlands' },
  { value: 'es', label: 'Español' }, { value: 'pt', label: 'Português' },
  { value: 'ru', label: 'Русский' }, { value: 'pl', label: 'Polski' },
  { value: 'tr', label: 'Türkçe' }, { value: 'ar', label: 'العربية' }
];
export const CONTENT_REGIONS: SettingChoice[] = [
  { value: '', label: '跟随系统' },
  { value: 'HK', label: '中国香港' },
  { value: 'TW', label: '中国台湾' },
  { value: 'US', label: '美国' },
  { value: 'JP', label: '日本' },
  { value: 'KR', label: '韩国' },
  { value: 'GB', label: '英国' },
  { value: 'DE', label: '德国' },
  { value: 'FR', label: '法国' },
  { value: 'IN', label: '印度' },
  { value: 'SG', label: '新加坡' },
  { value: 'AU', label: '澳大利亚' },
  { value: 'CA', label: '加拿大' },
  { value: 'CN', label: '中国' },
  { value: 'MO', label: '中国澳门' },
  { value: 'DK', label: '丹麦' }
];

export function qualityChoiceToMaxHeight(choice: string, fallbackHeight: number = 1080): number {
  const safeFallback = Number.isFinite(fallbackHeight) && fallbackHeight >= 144 ? Math.round(fallbackHeight) : 1080;
  if (choice === 'highres') return 2160;
  if (choice === 'hd2160') return 2160;
  if (choice === 'hd1440') return 1440;
  if (choice === 'hd1080') return 1080;
  if (choice === 'hd720') return 720;
  if (choice === 'large') return 480;
  if (choice === 'medium') return 360;
  if (choice === 'small') return 240;
  if (choice === 'tiny') return 144;
  return safeFallback;
}

export function detectNetworkKind(): 'wifi' | 'cellular' | 'unknown' {
  try {
    const net = connection.getDefaultNetSync();
    if (!net || net.netId === 0) {
      return 'unknown';
    }
    const caps = connection.getNetCapabilitiesSync(net);
    const bearers = caps?.bearerTypes ?? [];
    if (bearers.includes(connection.NetBearType.BEARER_WIFI) ||
      bearers.includes(connection.NetBearType.BEARER_ETHERNET)) {
      return 'wifi';
    }
    if (bearers.includes(connection.NetBearType.BEARER_CELLULAR)) {
      return 'cellular';
    }
    return 'unknown';
  } catch (_) {
    return 'unknown';
  }
}

export function resolvePreferredPlaybackHeight(fallbackHeight: number = 1080): number {
  const baseChoice = AppStorage.get<string>(QUALITY_DEFAULT_KEY) || DEFAULT_QUALITY;
  const baseHeight = qualityChoiceToMaxHeight(baseChoice, fallbackHeight);
  const kind = detectNetworkKind();
  if (kind === 'wifi') {
    const wifiChoice = AppStorage.get<string>(QUALITY_WIFI_KEY) || baseChoice;
    return qualityChoiceToMaxHeight(wifiChoice, baseHeight);
  }
  if (kind === 'cellular') {
    const cellChoice = AppStorage.get<string>(QUALITY_CELLULAR_KEY) || baseChoice;
    return qualityChoiceToMaxHeight(cellChoice, baseHeight);
  }
  return baseHeight;
}

export function uiLocaleToYouTubeHl(uiLocale: string): string {
  const raw = (uiLocale || '').trim().replace(/_/g, '-');
  if (!raw) {
    return 'en';
  }
  const low = raw.toLowerCase();
  if (low === 'zh-hant' || low === 'zh-tw' || low === 'zh-hk' || low === 'zh-mo' ||
    low.startsWith('zh-hant-')) {
    return 'zh-TW';
  }
  if (low.startsWith('zh')) {
    return 'zh-CN';
  }
  if (low === 'en-gb') {
    return 'en-GB';
  }
  if (low === 'en' || low.startsWith('en-')) {
    return 'en';
  }
  if (low === 'pt-pt') {
    return 'pt-PT';
  }
  const primary = low.split('-')[0];
  if (primary === 'de' || primary === 'es' || primary === 'fr' || primary === 'it' ||
    primary === 'ja' || primary === 'ko' || primary === 'nl' || primary === 'pl' ||
    primary === 'pt' || primary === 'ru' || primary === 'tr' || primary === 'ar') {
    return primary;
  }
  return 'en';
}

function readAppStorageString(key: string): string {
  try {
    return AppStorage.get<string>(key) || '';
  } catch (_) {
    return '';
  }
}

export function resolveSystemContentRegion(): string {
  try {
    const raw = (i18n.System.getSystemRegion() || '').trim().toUpperCase();
    // Preserve prior US fallback when system region is CN (explicit CN stays selectable in CONTENT_REGIONS).
    if (/^[A-Z]{2}$/.test(raw) && raw !== 'CN') {
      return raw;
    }
  } catch (_) {}
  return 'US';
}

export function effectiveContentRegion(): string {
  const explicit = readAppStorageString('qtubeContentRegion').trim().toUpperCase();
  if (/^[A-Z]{2}$/.test(explicit)) {
    return explicit;
  }
  return resolveSystemContentRegion();
}

export function effectiveYouTubeLanguage(): string {
  const explicit = readAppStorageString('qtubeContentLanguage');
  if (explicit) {
    return explicit;
  }
  const uiLocale = readAppStorageString('qtubeUiLocale');
  return uiLocaleToYouTubeHl(uiLocale);
}

export function youtubeLocaleParams(): string {
  const language = effectiveYouTubeLanguage();
  const explicitRegion = readAppStorageString('qtubeContentRegion');
  const query: string[] = [];
  if (language) {
    query.push('hl=' + encodeURIComponent(language));
  }
  if (explicitRegion) {
    query.push('gl=' + encodeURIComponent(explicitRegion));
  }
  return query.join('&');
}

export function youtubeLocalizedUrl(rawUrl: string): string {
  const language = effectiveYouTubeLanguage();
  const region = readAppStorageString('qtubeContentRegion');
  if (!language && !region) {
    return rawUrl;
  }
  try {
    const parsed = arkUrl.URL.parseURL(rawUrl);
    if (language) {
      parsed.params.set('hl', language);
    }
    if (region) {
      parsed.params.set('gl', region);
    }
    return parsed.toString();
  } catch (_) {
    const hashIndex = rawUrl.indexOf('#');
    const base = hashIndex >= 0 ? rawUrl.slice(0, hashIndex) : rawUrl;
    const hash = hashIndex >= 0 ? rawUrl.slice(hashIndex) : '';
    const query = youtubeLocaleParams();
    return query ? base + (base.includes('?') ? '&' : '?') + query + hash : rawUrl;
  }
}
