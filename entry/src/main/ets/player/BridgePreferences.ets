import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import {
  ANDROID_VR_UA,
  IOS_UA,
  TV_COBALT_UA,
  VISIONOS_UA,
  WEB_UA
} from './LocalApiHelpers';

const STORE = 'qtube-bridge';

export const BRIDGE_ENABLED_KEY = 'qtubeBridgeEnabled';
export const BRIDGE_URL_KEY = 'qtubeBridgeUrl';
export const BRIDGE_TOKEN_KEY = 'qtubeBridgeToken';
export const BRIDGE_PROXY_MEDIA_KEY = 'qtubeBridgeProxyMedia';
export const BRIDGE_MAX_HEIGHT_KEY = 'qtubeBridgeMaxHeight';
export const BRIDGE_ACTIVE_KEY = 'qtubeBridgeActive';
// Local-only VPS SSH info for automatic API upgrades (NEVER uploaded to cloud or QID vault)
export const BRIDGE_SSH_HOST_KEY = 'qtubeBridgeSshHost';
export const BRIDGE_SSH_USER_KEY = 'qtubeBridgeSshUser';
export const BRIDGE_SSH_PASSWORD_KEY = 'qtubeBridgeSshPassword';
export const BRIDGE_SSH_SAVE_CREDS_KEY = 'qtubeBridgeSshSaveCreds';
// Runtime Bridge API version & OTA capability tracking
export const BRIDGE_REMOTE_API_VERSION_KEY = 'qtubeBridgeRemoteApiVersion';
export const BRIDGE_API_UPDATE_AVAILABLE_KEY = 'qtubeBridgeApiUpdateAvailable';
export const BRIDGE_OTA_CAPABLE_KEY = 'qtubeBridgeOtaCapable';

export interface BridgeConfig {
  enabled: boolean;
  serverUrl: string;
  token: string;
  proxyMedia: boolean;
  maxHeight: number;
  sshHost?: string;
  sshUser?: string;
  sshPassword?: string;
  sshSaveCreds?: boolean;
}

export interface BridgeConfigPatch {
  enabled?: boolean;
  serverUrl?: string;
  token?: string;
  proxyMedia?: boolean;
  maxHeight?: number;
  sshHost?: string;
  sshUser?: string;
  sshPassword?: string;
  sshSaveCreds?: boolean;
}

const ALLOWED_MEDIA_SUFFIXES: string[] = [
  '.googlevideo.com',
  '.ytimg.com',
  '.ggpht.com',
  '.googleusercontent.com'
];

export function normalizeBridgeUrl(raw: string): string {
  const trimmed = (raw || '').trim();
  if (!trimmed || /[\s\r\n\t]/.test(trimmed)) {
    return '';
  }
  let candidate = trimmed;
  if (!/^https?:\/\//i.test(candidate)) {
    const bare = candidate.replace(/^\/+/, '');
    if (!bare) {
      return '';
    }
    const isLocalOrIp = /^(?:localhost|127\.0\.0\.1|\d{1,3}(?:\.\d{1,3}){3})(?::\d+)?(?:\/.*)?$/i.test(bare);
    const isDomain = /^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+(?::\d+)?(?:\/.*)?$/.test(bare);
    if (isLocalOrIp) {
      candidate = 'http://' + bare;
    } else if (isDomain) {
      candidate = 'https://' + bare;
    } else {
      return '';
    }
  }
  if (!/^https?:\/\/[^/\s]+/i.test(candidate)) {
    return '';
  }
  return candidate.replace(/\/+$/, '');
}

export function isBridgeConfigured(enabled: boolean, serverUrl: string, token: string): boolean {
  return enabled && normalizeBridgeUrl(serverUrl).length > 0 && (token || '').trim().length >= 16;
}

export function isAllowedYouTubeMediaUrl(rawUrl: string): boolean {
  const u = (rawUrl || '').trim();
  if (!u.startsWith('https://')) {
    return false;
  }
  const rest = u.slice('https://'.length);
  const slashIdx = rest.indexOf('/');
  const hostPort = (slashIdx >= 0 ? rest.slice(0, slashIdx) : rest).toLowerCase();
  const host = hostPort.split(':')[0];
  if (host === 'www.gstatic.com' || host === 'fonts.gstatic.com') {
    return true;
  }
  if (host === 'www.youtube.com' && slashIdx >= 0 && rest.slice(slashIdx).startsWith('/s/gaming/emoji/')) {
    return true;
  }
  for (let i = 0; i < ALLOWED_MEDIA_SUFFIXES.length; i++) {
    const suffix = ALLOWED_MEDIA_SUFFIXES[i];
    if (host.endsWith(suffix) && host.length > suffix.length) {
      return true;
    }
  }
  return false;
}

export function buildBridgeMediaProxyUrl(rawUrl: string, serverUrl: string, token: string, proxyMedia: boolean): string {
  if (!proxyMedia || !rawUrl) {
    return rawUrl;
  }
  const base = normalizeBridgeUrl(serverUrl);
  const tok = (token || '').trim();
  if (!base || !tok || !isAllowedYouTubeMediaUrl(rawUrl)) {
    return rawUrl;
  }
  return base + '/api/v1/media/proxy?url=' + encodeURIComponent(rawUrl) + '&token=' + encodeURIComponent(tok);
}

export function readBridgeConfigFromStorage(): BridgeConfig {
  const enabled = AppStorage.get<boolean>(BRIDGE_ENABLED_KEY) === true;
  const serverUrl = AppStorage.get<string>(BRIDGE_URL_KEY) ?? '';
  const token = AppStorage.get<string>(BRIDGE_TOKEN_KEY) ?? '';
  const proxyMedia = AppStorage.get<boolean>(BRIDGE_PROXY_MEDIA_KEY) !== false;
  const maxHeight = AppStorage.get<number>(BRIDGE_MAX_HEIGHT_KEY) ?? 1080;
  const sshHost = AppStorage.get<string>(BRIDGE_SSH_HOST_KEY) ?? '';
  const sshUser = AppStorage.get<string>(BRIDGE_SSH_USER_KEY) ?? 'root';
  const sshPassword = AppStorage.get<string>(BRIDGE_SSH_PASSWORD_KEY) ?? '';
  const sshSaveCreds = AppStorage.get<boolean>(BRIDGE_SSH_SAVE_CREDS_KEY) !== false;
  return { enabled, serverUrl, token, proxyMedia, maxHeight, sshHost, sshUser, sshPassword, sshSaveCreds };
}

export function isBridgeActiveNow(): boolean {
  const cfg = readBridgeConfigFromStorage();
  return isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token);
}

/**
 * True whenever the Zero-WebView native API fast-path should drive feeds, search, browse,
 * watch details, comments, interactions, direct stream resolution, and Shorts preloading:
 * - Cloud Bridge Mode (`isBridgeActiveNow() === true`): routes through private VPS `qtube-bridge`.
 * - Local Native Mode (`isBridgeActiveNow() === false`): routes directly via local ArkTS
 *   InnerTube HTTP + direct stream solver (0 hidden scraping WebViews, with automatic fallback).
 */
export function isNativeApiMode(): boolean {
  return true;
}

function hasYouTubeClientTag(rawUrl: string, clientName: string): boolean {
  const u = rawUrl || '';
  return new RegExp('(?:[/?&]|%2[fF]|%3[fF]|%26)c(?:=|/|%3[dD]|%2[fF])' + clientName + '(?=[/?&#]|%2[fF]|%3[fF]|%26|$)', 'i').test(u);
}

export function resolveDirectYouTubeUserAgent(rawUrl: string): string {
  const u = rawUrl || '';
  if (hasYouTubeClientTag(u, 'VISIONOS')) {
    return VISIONOS_UA;
  }
  if (hasYouTubeClientTag(u, 'IOS')) {
    return IOS_UA;
  }
  if (hasYouTubeClientTag(u, 'ANDROID_VR')) {
    return ANDROID_VR_UA;
  }
  if (hasYouTubeClientTag(u, 'TVHTML5')) {
    return TV_COBALT_UA;
  }
  return WEB_UA;
}

function publishConfigToStorage(cfg: BridgeConfig): void {
  AppStorage.setOrCreate(BRIDGE_ENABLED_KEY, cfg.enabled);
  AppStorage.setOrCreate(BRIDGE_URL_KEY, cfg.serverUrl);
  AppStorage.setOrCreate(BRIDGE_TOKEN_KEY, cfg.token);
  AppStorage.setOrCreate(BRIDGE_PROXY_MEDIA_KEY, cfg.proxyMedia);
  AppStorage.setOrCreate(BRIDGE_MAX_HEIGHT_KEY, cfg.maxHeight);
  AppStorage.setOrCreate(BRIDGE_ACTIVE_KEY, isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token));
  AppStorage.setOrCreate(BRIDGE_SSH_HOST_KEY, cfg.sshHost ?? '');
  AppStorage.setOrCreate(BRIDGE_SSH_USER_KEY, cfg.sshUser || 'root');
  AppStorage.setOrCreate(BRIDGE_SSH_PASSWORD_KEY, cfg.sshPassword ?? '');
  AppStorage.setOrCreate(BRIDGE_SSH_SAVE_CREDS_KEY, cfg.sshSaveCreds !== false);
  if (AppStorage.get<string>(BRIDGE_REMOTE_API_VERSION_KEY) === undefined) {
    AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, '');
  }
  if (AppStorage.get<boolean>(BRIDGE_API_UPDATE_AVAILABLE_KEY) === undefined) {
    AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, false);
  }
  if (AppStorage.get<boolean>(BRIDGE_OTA_CAPABLE_KEY) === undefined) {
    AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, false);
  }
}

export class BridgePreferences {
  private static store?: preferences.Preferences;
  private static loadedConfig?: BridgeConfig;
  private static loadPromise?: Promise<BridgeConfig>;

  private static async ensureStore(context: common.Context): Promise<preferences.Preferences> {
    if (!BridgePreferences.store) {
      BridgePreferences.store = await preferences.getPreferences(context, { name: STORE });
    }
    return BridgePreferences.store;
  }

  static async load(context: common.Context): Promise<BridgeConfig> {
    if (BridgePreferences.loadedConfig) {
      return BridgePreferences.loadedConfig;
    }
    if (BridgePreferences.loadPromise) {
      return await BridgePreferences.loadPromise;
    }
    const task = (async (): Promise<BridgeConfig> => {
      try {
        const store = await BridgePreferences.ensureStore(context);
        const all = (await store.getAll()) as Record<string, Object | null | undefined>;
        const enabled = all['enabled'] === true;
        const serverUrl = normalizeBridgeUrl(typeof all['serverUrl'] === 'string' ? all['serverUrl'] as string : '');
        const token = (typeof all['token'] === 'string' ? all['token'] as string : '').trim();
        const proxyMedia = all['proxyMedia'] !== false;
        const rawHeight = Number(all['maxHeight'] !== undefined ? all['maxHeight'] : 1080);
        const maxHeight = Number.isFinite(rawHeight) && rawHeight >= 360 && rawHeight <= 2160 ? rawHeight : 1080;
        const sshHost = (typeof all['sshHost'] === 'string' ? all['sshHost'] as string : '').trim();
        const rawUser = (typeof all['sshUser'] === 'string' ? all['sshUser'] as string : 'root').trim();
        const sshUser = rawUser || 'root';
        const sshPassword = typeof all['sshPassword'] === 'string' ? all['sshPassword'] as string : '';
        const sshSaveCreds = all['sshSaveCreds'] !== false;
        const cfg: BridgeConfig = {
          enabled, serverUrl, token, proxyMedia, maxHeight, sshHost, sshUser, sshPassword, sshSaveCreds
        };
        BridgePreferences.loadedConfig = cfg;
        publishConfigToStorage(cfg);
        return cfg;
      } catch (_) {
        const fallback: BridgeConfig = {
          enabled: false, serverUrl: '', token: '', proxyMedia: true, maxHeight: 1080,
          sshHost: '', sshUser: 'root', sshPassword: '', sshSaveCreds: true
        };
        publishConfigToStorage(fallback);
        return fallback;
      }
    })();
    BridgePreferences.loadPromise = task;
    try {
      return await task;
    } finally {
      if (BridgePreferences.loadPromise === task) {
        BridgePreferences.loadPromise = undefined;
      }
    }
  }

  static async save(context: common.Context, patch: BridgeConfigPatch): Promise<BridgeConfig> {
    const current = readBridgeConfigFromStorage();
    const next: BridgeConfig = {
      enabled: patch.enabled !== undefined ? patch.enabled : current.enabled,
      serverUrl: patch.serverUrl !== undefined ? normalizeBridgeUrl(patch.serverUrl) : current.serverUrl,
      token: patch.token !== undefined ? patch.token.trim() : current.token,
      proxyMedia: patch.proxyMedia !== undefined ? patch.proxyMedia : current.proxyMedia,
      maxHeight: patch.maxHeight !== undefined ? patch.maxHeight : current.maxHeight,
      sshHost: patch.sshHost !== undefined ? patch.sshHost.trim() : (current.sshHost ?? ''),
      sshUser: patch.sshUser !== undefined ? (patch.sshUser.trim() || 'root') : (current.sshUser || 'root'),
      sshPassword: patch.sshPassword !== undefined ? patch.sshPassword : (current.sshPassword ?? ''),
      sshSaveCreds: patch.sshSaveCreds !== undefined ? patch.sshSaveCreds : (current.sshSaveCreds !== false)
    };
    BridgePreferences.loadedConfig = next;
    publishConfigToStorage(next);
    try {
      const store = await BridgePreferences.ensureStore(context);
      await store.put('enabled', next.enabled);
      await store.put('serverUrl', next.serverUrl);
      await store.put('token', next.token);
      await store.put('proxyMedia', next.proxyMedia);
      await store.put('maxHeight', next.maxHeight);
      await store.put('sshHost', next.sshHost ?? '');
      await store.put('sshUser', next.sshUser || 'root');
      await store.put('sshPassword', next.sshPassword ?? '');
      await store.put('sshSaveCreds', next.sshSaveCreds !== false);
      await store.flush();
    } catch (_) {}
    return next;
  }

  static async clearSshCredentials(context: common.Context): Promise<BridgeConfig> {
    return await BridgePreferences.save(context, {
      sshHost: '',
      sshUser: 'root',
      sshPassword: ''
    });
  }
}
