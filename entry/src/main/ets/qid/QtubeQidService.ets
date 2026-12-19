import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { deviceInfo } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { QidNativePollHandle, QidSdk, QidSession } from './QidSdk';

export const QID_ISSUER = 'https://account.qabc.net';
export const QID_CLIENT_ID = 'qid_app_qflick';
export const QID_REDIRECT_URI = 'qflick://auth/callback';

export const QID_SIGNED_IN_KEY = 'qtubeQidSignedIn';
export const QID_SUB_KEY = 'qtubeQidSub';
export const QID_NAME_KEY = 'qtubeQidName';
export const QID_EMAIL_KEY = 'qtubeQidEmail';
export const QID_AVATAR_KEY = 'qtubeQidAvatar';

export interface QidTokenBundle {
  idToken: string;
  accessToken: string;
  sub: string;
  name: string;
  email: string;
  avatar: string;
}

export interface QidSignInOutcome {
  via: 'qmart_broker' | 'browser_poll';
  session?: QidSession;
  pollHandle?: QidNativePollHandle;
}

function normalizeAvatarUrl(raw: string): string {
  const s = (raw || '').trim();
  if (!s) return '';
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  if (s.startsWith('/')) return QID_ISSUER + s;
  return '';
}

export class QtubeQidService {
  private static initialized: boolean = false;
  private static activePollCancel: boolean = false;

  static async init(context: common.Context): Promise<void> {
    if (!QtubeQidService.initialized) {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, false);
      AppStorage.setOrCreate(QID_SUB_KEY, '');
      AppStorage.setOrCreate(QID_NAME_KEY, '');
      AppStorage.setOrCreate(QID_EMAIL_KEY, '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, '');
      QtubeQidService.initialized = true;
    }
    try {
      await QidSdk.init(context, {
        issuer: QID_ISSUER,
        clientId: QID_CLIENT_ID,
        redirectUri: QID_REDIRECT_URI,
        preferQmartBroker: true
      });
    } catch (_) {}
    QtubeQidService.syncStorageFromSdk();
    if (QidSdk.isSignedIn()) {
      QtubeQidService.refreshUserProfile().catch(() => {});
    }
  }

  static syncStorageFromSdk(): void {
    const sess = QidSdk.getSession();
    if (sess && sess.accessToken && sess.user && sess.user.sub) {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, true);
      AppStorage.setOrCreate(QID_SUB_KEY, sess.user.sub);
      AppStorage.setOrCreate(QID_NAME_KEY, sess.user.name || sess.user.email || 'QID');
      AppStorage.setOrCreate(QID_EMAIL_KEY, sess.user.email || '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, normalizeAvatarUrl(sess.user.picture || ''));
    } else {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, false);
      AppStorage.setOrCreate(QID_SUB_KEY, '');
      AppStorage.setOrCreate(QID_NAME_KEY, '');
      AppStorage.setOrCreate(QID_EMAIL_KEY, '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, '');
    }
  }

  static isSignedIn(): boolean {
    return AppStorage.get<boolean>(QID_SIGNED_IN_KEY) === true && QidSdk.isSignedIn();
  }

  static deviceLabel(): string {
    const market = (deviceInfo.marketName || '').trim();
    const model = (deviceInfo.productModel || '').trim();
    const dtype = (deviceInfo.deviceType || '').trim();
    if (market) return market;
    if (model) return model;
    return dtype ? 'HarmonyOS ' + dtype : 'HarmonyOS';
  }

  static async refreshUserProfile(): Promise<void> {
    const token = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (!token || !sess || !sess.user || !sess.user.sub) return;
    const req = http.createHttp();
    try {
      const resp = await req.request(QID_ISSUER + '/oauth2/userinfo', {
        method: http.RequestMethod.GET,
        header: {
          'Authorization': 'Bearer ' + token,
          'Accept': 'application/json'
        },
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 8000,
        readTimeout: 10000
      });
      if (resp.responseCode !== 200 || typeof resp.result !== 'string') return;
      const parsed = JSON.parse(resp.result) as Record<string, Object | null | undefined>;
      const rawPic = typeof parsed['picture'] === 'string' ? parsed['picture'] as string : '';
      const nextPic = normalizeAvatarUrl(rawPic);
      const nextName = typeof parsed['name'] === 'string' ? parsed['name'] as string : (sess.user.name || '');
      const nextEmail = typeof parsed['email'] === 'string' ? parsed['email'] as string : (sess.user.email || '');
      if (nextPic) AppStorage.setOrCreate(QID_AVATAR_KEY, nextPic);
      if (nextName) AppStorage.setOrCreate(QID_NAME_KEY, nextName);
      if (nextEmail) AppStorage.setOrCreate(QID_EMAIL_KEY, nextEmail);
      const updated: QidSession = {
        accessToken: sess.accessToken,
        refreshToken: sess.refreshToken,
        idToken: sess.idToken,
        expiresAtMs: sess.expiresAtMs,
        user: {
          sub: sess.user.sub,
          name: nextName || sess.user.name,
          email: nextEmail || sess.user.email,
          email_verified: sess.user.email_verified,
          picture: nextPic || sess.user.picture
        }
      };
      await QidSdk.importSession(updated);
    } catch (_) {
    } finally {
      req.destroy();
    }
  }

  static async beginSignIn(uiContext: common.UIAbilityContext): Promise<QidSignInOutcome> {
    QtubeQidService.activePollCancel = false;
    await QtubeQidService.init(uiContext);
    const res = await QidSdk.signIn(uiContext);
    if (res.via === 'qmart_broker' && res.session) {
      QtubeQidService.syncStorageFromSdk();
      QtubeQidService.refreshUserProfile().catch(() => {});
      return { via: 'qmart_broker', session: res.session };
    }
    return { via: 'browser_poll', pollHandle: res.pollHandle };
  }

  static async pollSignInOnce(handle: QidNativePollHandle): Promise<QidSession | null> {
    if (QtubeQidService.activePollCancel) {
      return null;
    }
    const sess = await QidSdk.pollNativeLoginOnce(handle);
    if (sess) {
      QtubeQidService.syncStorageFromSdk();
      QtubeQidService.refreshUserProfile().catch(() => {});
    }
    return sess;
  }

  static cancelPendingLogin(): void {
    QtubeQidService.activePollCancel = true;
  }

  static async getBearerToken(): Promise<string | null> {
    return await QidSdk.getBearerToken();
  }

  static async getValidTokens(): Promise<QidTokenBundle | null> {
    const access = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (!sess || !sess.user || !sess.user.sub) {
      return null;
    }
    const idToken = sess.idToken || '';
    const accessToken = access || sess.accessToken || '';
    if (!idToken && !accessToken) {
      return null;
    }
    return {
      idToken,
      accessToken,
      sub: sess.user.sub,
      name: sess.user.name || '',
      email: sess.user.email || '',
      avatar: normalizeAvatarUrl(sess.user.picture || '')
    };
  }

  static async signOut(): Promise<void> {
    QtubeQidService.activePollCancel = true;
    try {
      await QidSdk.signOut();
    } catch (_) {}
    QtubeQidService.syncStorageFromSdk();
  }

  /**
   * Injects YouTube session cookies pulled from the private server back into local ArkWeb CookieManager
   * so both VPS dual-engine and local playback fallback immediately share the signed-in account.
   */
  static applyPulledYouTubeCookies(cookieStr: string): number {
    const clean = (cookieStr || '').trim();
    if (!clean) {
      return 0;
    }
    const parts = clean.split(';');
    let applied = 0;
    for (let i = 0; i < parts.length; i++) {
      const pair = parts[i].trim();
      const eq = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key = pair.slice(0, eq).trim();
      const val = pair.slice(eq + 1).trim();
      if (!key || !val) {
        continue;
      }
      try {
        const securePrefix = key.startsWith('__Secure-') || key.startsWith('__Host-');
        const attrs = securePrefix
          ? '; Path=/; Domain=.youtube.com; Secure'
          : '; Path=/; Domain=.youtube.com';
        webview.WebCookieManager.configCookieSync('https://www.youtube.com', key + '=' + val + attrs);
        applied++;
      } catch (_) {}
    }
    if (applied > 0) {
      webview.WebCookieManager.saveCookieAsync().catch(() => {});
    }
    return applied;
  }

  private static webEngineCookieWarmed: boolean = false;

  static async clearLocalYouTubeCookies(): Promise<void> {
    const clearOnce = (): void => {
      try {
        webview.WebCookieManager.clearAllCookiesSync();
      } catch (_) {}
      try {
        webview.WebCookieManager.clearSessionCookieSync();
      } catch (_) {}
    };
    try {
      clearOnce();
    } catch (_) {
      if (!QtubeQidService.webEngineCookieWarmed) {
        QtubeQidService.webEngineCookieWarmed = true;
        try {
          webview.WebviewController.initializeWebEngine();
        } catch (_e2) {}
      }
      clearOnce();
    }
    await webview.WebCookieManager.saveCookieAsync().catch(() => {});
  }

  static readLocalYouTubeCookies(): string {
    const readOnce = (): string => {
      const www = webview.WebCookieManager.fetchCookieSync('https://www.youtube.com') || '';
      if (www && /(?:SAPISID|__Secure-3PAPISID|SID)=/.test(www)) {
        return www;
      }
      const mobile = webview.WebCookieManager.fetchCookieSync('https://m.youtube.com') || '';
      return mobile || www;
    };
    try {
      return readOnce();
    } catch (_) {
      if (!QtubeQidService.webEngineCookieWarmed) {
        QtubeQidService.webEngineCookieWarmed = true;
        try {
          webview.WebviewController.initializeWebEngine();
          return readOnce();
        } catch (_e2) {
          return '';
        }
      }
      return '';
    }
  }
}
