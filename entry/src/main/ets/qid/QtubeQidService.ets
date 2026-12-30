import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { webview } from '@kit.ArkWeb';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { WebPowerCoordinator } from '../player/WebPowerCoordinator';
import { decodeJwtPayload, QidNativePollHandle, QidSdk, QidSession } from '@qseries/qaccountkit';
import { getActiveUiLocale } from '../i18n/UiLanguage';

const COOKIE_MIRROR_STORE = 'qtube-yt-cookie-mirror';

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
  private static initDone: boolean = false;
  private static initPromise?: Promise<void>;
  private static activePollCancel: boolean = false;
  private static appContext?: common.Context;
  private static cookieMirrorStore?: preferences.Preferences;
  private static mirroredYouTubeCookie: string = '';
  private static cookieMirrorMigrated: boolean = false;
  private static pendingWebCookiePush: boolean = false;
  private static pendingWebCookieClear: boolean = false;

  private static async ensureCookieMirrorStore(context?: common.Context): Promise<preferences.Preferences | undefined> {
    if (QtubeQidService.cookieMirrorStore) {
      return QtubeQidService.cookieMirrorStore;
    }
    const ctx = context ?? QtubeQidService.appContext;
    if (!ctx) {
      return undefined;
    }
    try {
      QtubeQidService.cookieMirrorStore = await preferences.getPreferences(ctx, { name: COOKIE_MIRROR_STORE });
      return QtubeQidService.cookieMirrorStore;
    } catch (_) {
      return undefined;
    }
  }

  private static persistCookieMirrorAsync(cookieStr: string, migrated: boolean): void {
    QtubeQidService.ensureCookieMirrorStore().then(async (store) => {
      if (!store) {
        return;
      }
      await store.put('cookie', cookieStr);
      await store.put('migrated', migrated);
      await store.put('migratedV2', migrated);
      await store.flush();
    }).catch(() => {});
  }

  private static hasLegacyWebCookieDb(): boolean {
    const ctx = QtubeQidService.appContext;
    if (!ctx) {
      return false;
    }
    const candidates: string[] = [
      ctx.cacheDir + '/web/Network/Cookies',
      ctx.cacheDir + '/web/Cookies',
      ctx.cacheDir + '/web',
      ctx.filesDir + '/web/Network/Cookies',
      ctx.filesDir + '/web/Cookies',
      '/data/storage/el2/base/cache/web/Network/Cookies',
      '/data/storage/el2/base/cache/web/Cookies',
      '/data/storage/el2/base/cache/web'
    ];
    for (let i = 0; i < candidates.length; i++) {
      try {
        if (fs.accessSync(candidates[i])) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  static async init(context: common.Context): Promise<void> {
    QtubeQidService.appContext = context;
    if (!QtubeQidService.initialized) {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, false);
      AppStorage.setOrCreate(QID_SUB_KEY, '');
      AppStorage.setOrCreate(QID_NAME_KEY, '');
      AppStorage.setOrCreate(QID_EMAIL_KEY, '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, '');
      QtubeQidService.initialized = true;
    }
    if (QtubeQidService.initDone) {
      return;
    }
    if (QtubeQidService.initPromise) {
      return await QtubeQidService.initPromise;
    }
    const task = (async (): Promise<void> => {
      const mirrorJob = (async (): Promise<void> => {
        try {
          const store = await QtubeQidService.ensureCookieMirrorStore(context);
          if (store) {
            const all = (await store.getAll()) as Record<string, Object | null | undefined>;
            const savedCookie = typeof all['cookie'] === 'string' ? (all['cookie'] as string).trim() : '';
            const migratedV2 = all['migratedV2'] === true;
            if (!QtubeQidService.pendingWebCookieClear && savedCookie && !QtubeQidService.mirroredYouTubeCookie) {
              QtubeQidService.mirroredYouTubeCookie = savedCookie;
            }
            if (migratedV2 || savedCookie.length > 0) {
              QtubeQidService.cookieMirrorMigrated = true;
            }
          }
        } catch (_) {}
      })();
      const sdkJob = (async (): Promise<void> => {
        try {
          QidSdk.setLocale(getActiveUiLocale());
          await QidSdk.init(context, {
            issuer: QID_ISSUER,
            clientId: QID_CLIENT_ID,
            redirectUri: QID_REDIRECT_URI,
            preferQmartBroker: true
          });
        } catch (_) {}
      })();
      await Promise.all([mirrorJob, sdkJob]);
      QtubeQidService.initDone = true;
      QtubeQidService.syncStorageFromSdk();
      if (QidSdk.isSignedIn()) {
        // Defer non-critical QID profile refresh past first paint so cold start stays fast.
        setTimeout(() => {
          if (QidSdk.isSignedIn()) {
            QtubeQidService.refreshUserProfile().catch(() => {});
          }
        }, 1500);
      }
    })();
    QtubeQidService.initPromise = task;
    try {
      await task;
    } finally {
      if (QtubeQidService.initPromise === task) {
        QtubeQidService.initPromise = undefined;
      }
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

  private static isIdTokenFresh(rawJwt: string): boolean {
    if (!rawJwt) {
      return false;
    }
    const decoded = decodeJwtPayload(rawJwt);
    if (!decoded) {
      return false;
    }
    const exp = Number(decoded.payload['exp'] || 0);
    return Number.isFinite(exp) && exp > Math.floor(Date.now() / 1000) + 30;
  }

  static async getValidTokens(): Promise<QidTokenBundle | null> {
    const access = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (!sess || !sess.user || !sess.user.sub) {
      return null;
    }
    const rawId = sess.idToken || '';
    const idToken = QtubeQidService.isIdTokenFresh(rawId) ? rawId : '';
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

  static async forceRefreshTokens(): Promise<QidTokenBundle | null> {
    const sess = await QidSdk.forceRefreshSession();
    if (!sess || !sess.user || !sess.user.sub) {
      QtubeQidService.syncStorageFromSdk();
      return null;
    }
    QtubeQidService.syncStorageFromSdk();
    const rawId = sess.idToken || '';
    const idToken = QtubeQidService.isIdTokenFresh(rawId) ? rawId : '';
    const accessToken = sess.accessToken || '';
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
   * Injects YouTube session cookies pulled from the private server into the zero-WebView cookie mirror,
   * and into ArkWeb CookieManager only when ArkWeb is already initialized (otherwise deferred lazily).
   */
  private static pushCookieStringToArkWeb(clean: string): number {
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

  static applyPulledYouTubeCookies(cookieStr: string): number {
    const clean = (cookieStr || '').trim();
    if (!clean) {
      return 0;
    }
    QtubeQidService.mirroredYouTubeCookie = clean;
    QtubeQidService.cookieMirrorMigrated = true;
    QtubeQidService.pendingWebCookieClear = false;
    QtubeQidService.persistCookieMirrorAsync(clean, true);
    if (!WebPowerCoordinator.isWebInitialized() && !QtubeQidService.webEngineCookieWarmed) {
      QtubeQidService.pendingWebCookiePush = true;
      let pairCount = 0;
      const parts = clean.split(';');
      for (let i = 0; i < parts.length; i++) {
        const pair = parts[i].trim();
        const eq = pair.indexOf('=');
        if (eq > 0 && pair.slice(0, eq).trim() && pair.slice(eq + 1).trim()) {
          pairCount++;
        }
      }
      return pairCount;
    }
    QtubeQidService.pendingWebCookiePush = false;
    return QtubeQidService.pushCookieStringToArkWeb(clean);
  }

  /**
   * Synchronizes cookies between the Preferences mirror and ArkWeb when a visible `<Web>` page opens/closes.
   */
  static flushMirroredCookiesToWebView(): void {
    if (!WebPowerCoordinator.isWebInitialized() && !QtubeQidService.webEngineCookieWarmed) {
      return;
    }
    if (QtubeQidService.pendingWebCookieClear) {
      QtubeQidService.pendingWebCookieClear = false;
      try {
        webview.WebCookieManager.clearAllCookiesSync();
        webview.WebCookieManager.clearSessionCookieSync();
        webview.WebCookieManager.saveCookieAsync().catch(() => {});
      } catch (_) {}
    }
    if (QtubeQidService.pendingWebCookiePush && QtubeQidService.mirroredYouTubeCookie) {
      QtubeQidService.pendingWebCookiePush = false;
      QtubeQidService.pushCookieStringToArkWeb(QtubeQidService.mirroredYouTubeCookie);
    }
  }

  static syncCookiesFromWebView(): string {
    try {
      const www = webview.WebCookieManager.fetchCookieSync('https://www.youtube.com') || '';
      const chosen = (www && /(?:SAPISID|__Secure-3PAPISID|SID)=/.test(www))
        ? www
        : ((webview.WebCookieManager.fetchCookieSync('https://m.youtube.com') || '') || www);
      const clean = chosen.trim();
      QtubeQidService.mirroredYouTubeCookie = clean;
      QtubeQidService.cookieMirrorMigrated = true;
      QtubeQidService.pendingWebCookiePush = false;
      QtubeQidService.pendingWebCookieClear = false;
      QtubeQidService.persistCookieMirrorAsync(clean, true);
      return clean;
    } catch (_) {
      return QtubeQidService.mirroredYouTubeCookie;
    }
  }

  private static webEngineCookieWarmed: boolean = false;

  static async clearLocalYouTubeCookies(): Promise<void> {
    QtubeQidService.mirroredYouTubeCookie = '';
    QtubeQidService.cookieMirrorMigrated = true;
    QtubeQidService.pendingWebCookiePush = false;
    QtubeQidService.persistCookieMirrorAsync('', true);
    if (!WebPowerCoordinator.isWebInitialized() && !QtubeQidService.webEngineCookieWarmed) {
      QtubeQidService.pendingWebCookieClear = true;
      return;
    }
    QtubeQidService.pendingWebCookieClear = false;
    try {
      webview.WebCookieManager.clearAllCookiesSync();
    } catch (_) {}
    try {
      webview.WebCookieManager.clearSessionCookieSync();
    } catch (_) {}
    await webview.WebCookieManager.saveCookieAsync().catch(() => {});
  }

  static readLocalYouTubeCookies(): string {
    if (WebPowerCoordinator.isWebInitialized() || QtubeQidService.webEngineCookieWarmed) {
      QtubeQidService.flushMirroredCookiesToWebView();
      return QtubeQidService.syncCookiesFromWebView();
    }
    if (QtubeQidService.cookieMirrorMigrated || QtubeQidService.mirroredYouTubeCookie.length > 0) {
      return QtubeQidService.mirroredYouTubeCookie;
    }
    if (!QtubeQidService.hasLegacyWebCookieDb()) {
      QtubeQidService.cookieMirrorMigrated = true;
      QtubeQidService.persistCookieMirrorAsync('', true);
      return '';
    }
    // One-time migration for upgrades from earlier versions whose YouTube cookies exist only in ArkWeb SQLite.
    QtubeQidService.webEngineCookieWarmed = true;
    try {
      webview.WebviewController.initializeWebEngine();
      return QtubeQidService.syncCookiesFromWebView();
    } catch (_) {
      QtubeQidService.cookieMirrorMigrated = true;
      QtubeQidService.persistCookieMirrorAsync('', true);
      return '';
    }
  }
}
