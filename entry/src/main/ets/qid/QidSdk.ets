import { common, bundleManager, Want } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { tr } from '../i18n/UiLanguage';
import {
  QidJwk,
  decodeJwtPayload,
  generateRandomBase64Url,
  sha256Base64Url,
  verifyRs256JwtOffline,
} from './QidCrypto';

export const QMART_BROKER_BUNDLE = 'com.cex.qmart';
export const QMART_BROKER_ABILITY = 'QidSsoAbility';
export const QMART_BROKER_LINK = 'qmart://qid-sso';

export type QidCapability =
  | 'cap:push.realtime'
  | 'cap:push.voip_call'
  | 'cap:cloud.build_pool'
  | 'cap:cloud.sync_vault'
  | 'cap:ai.byok'
  | 'cap:ai.managed_quota'
  | 'cap:engine.local_turbo'
  | 'cap:relay.self_hosted'
  | 'cap:relay.managed_dedicated_ip'
  | 'cap:qodex.cloud_hours_10'
  | 'cap:qodex.cloud_hours_50'
  | 'cap:qmart.priority_bug';

export type QPassTier = 'free' | 'pro' | 'max';

export interface QidConfig {
  /** QID Issuer origin, defaults to https://account.qabc.net */
  issuer?: string;
  /** OAuth client_id registered on QID, e.g. qid_app_qly */
  clientId: string;
  /** Registered custom scheme redirect URI, e.g. qly://auth/callback */
  redirectUri: string;
  /** Requested scopes, defaults to "openid profile email offline_access entitlements" */
  scope?: string;
  /** Silently use Qmart one-tap Broker SSO when Qmart is installed (default true) */
  preferQmartBroker?: boolean;
}

export interface QidUser {
  sub: string;
  name?: string;
  email?: string;
  email_verified?: boolean;
  picture?: string;
}

export interface QidSession {
  accessToken: string;
  refreshToken: string;
  idToken: string;
  expiresAtMs: number;
  user: QidUser;
}

export interface QidEntitlementSummary {
  tier: string;
  qPass: boolean;
  qPassExpiresAt: string;
  entitlements: string[];
  capabilities: string[];
  verifiedOffline: boolean;
  expiresAtSec: number;
}

export interface QidNativePollHandle {
  transactionId: string;
  authorizationUrl: string;
  qrUrl: string;
  redirectUri: string;
  claimSecret: string;
  codeVerifier: string;
}

export interface QidQrInspectResult {
  transactionId: string;
  status: string;
  clientId: string;
  clientName: string;
  appSlug: string;
  scope: string;
  deviceName: string;
  expiresAt: string;
  approverName: string;
  approverEmail: string;
}

export interface QidQrConfirmResult {
  ok: boolean;
  status: string;
  transactionId: string;
  clientId: string;
  clientName: string;
}

export interface QidSignInResult {
  via: 'qmart_broker' | 'browser_poll';
  session?: QidSession;
  pollHandle?: QidNativePollHandle;
}

interface TokenResponseJson {
  access_token?: string;
  refresh_token?: string;
  id_token?: string;
  expires_in?: number;
  error?: string;
  error_description?: string;
}

interface NativeStartResponseJson {
  transaction_id?: string;
  authorization_url?: string;
  qr_url?: string;
  redirect_uri?: string;
  error?: string;
  error_description?: string;
}

interface NativePollResponseJson {
  status?: string;
  scanned?: boolean;
  code?: string;
  error?: string;
}

interface QrApproverJson {
  display_name?: string;
  primary_email?: string;
}

interface QrInspectResponseJson {
  transaction_id?: string;
  status?: string;
  client_id?: string;
  client_name?: string;
  app_slug?: string;
  scope?: string;
  device_name?: string;
  expires_at?: string;
  approver?: QrApproverJson;
  error?: string;
  error_description?: string;
}

interface QrConfirmResponseJson {
  ok?: boolean;
  status?: string;
  transaction_id?: string;
  client_id?: string;
  client_name?: string;
  error?: string;
  error_description?: string;
}

interface QrInspectBody {
  transaction_id: string;
}

interface QrConfirmBody {
  transaction_id: string;
  decision: string;
}

interface EntitlementsResponseJson {
  tier?: string;
  q_pass?: boolean;
  q_pass_expires_at?: string | null;
  entitlements?: string[];
  capabilities?: string[];
  entitlement_jwt?: string;
  error?: string;
}

interface JwksResponseJson {
  keys?: QidJwk[];
}

interface NativeStartBody {
  client_id: string;
  scope: string;
  code_challenge: string;
  code_challenge_method: string;
  claim_challenge: string;
  device_name?: string;
}

interface NativePollBody {
  transaction_id: string;
  claim_secret: string;
}

interface AuthCodeTokenBody {
  grant_type: string;
  client_id: string;
  code: string;
  redirect_uri: string;
  code_verifier: string;
}

interface RefreshTokenBody {
  grant_type: string;
  client_id: string;
  refresh_token: string;
}

interface RevokeTokenBody {
  client_id: string;
  token: string;
}

const PREF_NAME = 'qmart_qid_sdk_store';
const KEY_SESSION = 'qid_session_json';
const KEY_ENT_JWT = 'qid_entitlement_jwt';
const KEY_JWKS = 'qid_jwks_json';

export class QidSdk {
  private static appCtx: common.Context | null = null;
  private static cfg: QidConfig | null = null;
  private static issuerOrigin: string = 'https://account.qabc.net';
  private static sessionCache: QidSession | null = null;
  private static entitlementJwtCache: string = '';
  private static jwksCache: QidJwk[] = [];
  private static refreshInFlight: Promise<QidSession | null> | null = null;

  static async init(context: common.Context, config: QidConfig): Promise<void> {
    QidSdk.appCtx = context.getApplicationContext();
    QidSdk.cfg = config;
    QidSdk.issuerOrigin = (config.issuer || 'https://account.qabc.net').trim().replace(/\/+$/, '');
    await QidSdk.loadFromStorage();
  }

  private static requireConfig(): QidConfig {
    if (!QidSdk.cfg || !QidSdk.appCtx) {
      throw new Error('QidSdk.init() must be called before use');
    }
    return QidSdk.cfg;
  }

  private static async getPrefs(): Promise<preferences.Preferences> {
    if (!QidSdk.appCtx) {
      throw new Error('QidSdk context missing');
    }
    return await preferences.getPreferences(QidSdk.appCtx, PREF_NAME);
  }

  private static async loadFromStorage(): Promise<void> {
    try {
      const prefs = await QidSdk.getPrefs();
      const sRaw = String(await prefs.get(KEY_SESSION, ''));
      if (sRaw.length > 0) {
        QidSdk.sessionCache = JSON.parse(sRaw) as QidSession;
      }
      QidSdk.entitlementJwtCache = String(await prefs.get(KEY_ENT_JWT, ''));
      const jRaw = String(await prefs.get(KEY_JWKS, ''));
      if (jRaw.length > 0) {
        QidSdk.jwksCache = JSON.parse(jRaw) as QidJwk[];
      }
    } catch (_) {
      // ignore corrupted cache
    }
  }

  private static async saveSession(session: QidSession | null): Promise<void> {
    QidSdk.sessionCache = session;
    try {
      const prefs = await QidSdk.getPrefs();
      if (session) {
        await prefs.put(KEY_SESSION, JSON.stringify(session));
      } else {
        await prefs.delete(KEY_SESSION);
        await prefs.delete(KEY_ENT_JWT);
        QidSdk.entitlementJwtCache = '';
      }
      await prefs.flush();
    } catch (_) {}
  }

  static getSession(): QidSession | null {
    return QidSdk.sessionCache;
  }

  static async importSession(session: QidSession): Promise<void> {
    await QidSdk.saveSession(session);
    QidSdk.refreshEntitlements().catch(() => {});
  }

  static isSignedIn(): boolean {
    return QidSdk.sessionCache !== null && QidSdk.sessionCache.accessToken.length > 0;
  }

  /**
   * Silent check whether Qmart Broker SSO is available on this device.
   * Returns false cleanly when Qmart is not installed (100% AppGallery-safe).
   */
  static isQmartBrokerAvailable(): boolean {
    try {
      return bundleManager.canOpenLink(QMART_BROKER_LINK);
    } catch (_) {
      return false;
    }
  }

  /**
   * Primary sign-in entry point:
   * 1. If Qmart is installed and preferQmartBroker !== false, launches Qmart QidSsoAbility
   *    for one-tap PKCE-bound SSO and returns { via: 'qmart_broker', session }.
   * 2. Otherwise (not installed, user chose "switch account", or Qmart not signed in),
   *    transparently starts standard browser OIDC native poll and returns { via: 'browser_poll', pollHandle }.
   */
  static async signIn(uiContext: common.UIAbilityContext): Promise<QidSignInResult> {
    const cfg = QidSdk.requireConfig();
    const allowBroker = cfg.preferQmartBroker !== false;

    if (allowBroker && QidSdk.isQmartBrokerAvailable()) {
      const brokerSession = await QidSdk.tryQmartBrokerSignIn(uiContext);
      if (brokerSession) {
        return { via: 'qmart_broker', session: brokerSession };
      }
    }

    const pollHandle = await QidSdk.startNativePollLogin(uiContext);
    return { via: 'browser_poll', pollHandle };
  }

  private static async tryQmartBrokerSignIn(uiContext: common.UIAbilityContext): Promise<QidSession | null> {
    const cfg = QidSdk.requireConfig();
    try {
      const codeVerifier = await generateRandomBase64Url(32);
      const codeChallenge = await sha256Base64Url(codeVerifier);
      const state = await generateRandomBase64Url(16);
      const scope = cfg.scope || 'openid profile email offline_access entitlements';

      const want: Want = {
        bundleName: QMART_BROKER_BUNDLE,
        abilityName: QMART_BROKER_ABILITY,
        parameters: {
          qid_sso_version: '1',
          client_id: cfg.clientId,
          redirect_uri: cfg.redirectUri,
          scope: scope,
          state: state,
          code_challenge: codeChallenge,
          code_challenge_method: 'S256',
        },
      };

      const result = await uiContext.startAbilityForResult(want);
      if (result.resultCode !== 0 || !result.want || !result.want.parameters) {
        return null;
      }
      const params = result.want.parameters;
      if (params['fallback_browser'] === true) {
        return null;
      }
      const code = String(params['code'] || '').trim();
      const returnedState = String(params['state'] || '').trim();
      if (code.length === 0 || returnedState !== state) {
        return null;
      }

      return await QidSdk.exchangeCodeForSession(code, cfg.redirectUri, codeVerifier);
    } catch (_) {
      return null;
    }
  }

  static async startQrLogin(deviceName: string = ''): Promise<QidNativePollHandle> {
    const cfg = QidSdk.requireConfig();
    const codeVerifier = await generateRandomBase64Url(32);
    const codeChallenge = await sha256Base64Url(codeVerifier);
    const claimSecret = await generateRandomBase64Url(32);
    const claimChallenge = await sha256Base64Url(claimSecret);
    const scope = cfg.scope || 'openid profile email offline_access entitlements';

    const body: NativeStartBody = {
      client_id: cfg.clientId,
      scope: scope,
      code_challenge: codeChallenge,
      code_challenge_method: 'S256',
      claim_challenge: claimChallenge,
      device_name: deviceName.trim().length > 0 ? deviceName.trim() : undefined,
    };
    const started = await QidSdk.postJson<NativeStartResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/native/login/start`,
      body
    );
    if (!started.transaction_id || !started.authorization_url || !started.redirect_uri) {
      throw new Error(started.error_description || started.error || 'Failed to start QID login');
    }
    const qrUrl = started.qr_url && started.qr_url.length > 0
      ? started.qr_url
      : `${QidSdk.issuerOrigin}/qid/qr?tx=${encodeURIComponent(started.transaction_id)}`;

    return {
      transactionId: started.transaction_id,
      authorizationUrl: started.authorization_url,
      qrUrl: qrUrl,
      redirectUri: started.redirect_uri,
      claimSecret: claimSecret,
      codeVerifier: codeVerifier,
    };
  }

  static async startNativePollLogin(uiContext: common.UIAbilityContext): Promise<QidNativePollHandle> {
    const handle = await QidSdk.startQrLogin();
    await uiContext.startAbility({
      action: 'ohos.want.action.viewData',
      uri: handle.authorizationUrl,
    });
    return handle;
  }

  static parseQrLoginTxId(rawInput: string): string {
    const raw = (rawInput || '').trim();
    if (raw.length === 0 || raw.length > 2048) {
      return '';
    }
    const txRe = /^qid_tx_[A-Za-z0-9_-]{8,128}$/;
    if (txRe.test(raw)) {
      return raw;
    }
    const qIdx = raw.indexOf('?');
    if (qIdx < 0) {
      return '';
    }
    const query = raw.substring(qIdx + 1).split('#')[0];
    const pairs = query.split('&');
    for (let i = 0; i < pairs.length; i++) {
      const part = pairs[i];
      const eq = part.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key = part.substring(0, eq).trim();
      let val = part.substring(eq + 1).trim();
      try {
        val = decodeURIComponent(val.replace(/\+/g, '%20')).trim();
      } catch (_) {}
      if (key === 'tx' && txRe.test(val)) {
        return val;
      }
      if (key === 'redirect_uri' && val.startsWith('urn:qid:native:poll:')) {
        const candidate = val.substring('urn:qid:native:poll:'.length).trim();
        if (txRe.test(candidate)) {
          return candidate;
        }
      }
    }
    return '';
  }

  static async inspectQrLogin(txIdOrUrl: string): Promise<QidQrInspectResult> {
    QidSdk.requireConfig();
    const txId = QidSdk.parseQrLoginTxId(txIdOrUrl);
    if (txId.length === 0) {
      throw new Error(tr('未识别到有效的 QID 登录二维码'));
    }
    const token = await QidSdk.getBearerToken();
    if (!token) {
      throw new Error(tr('请先在当前设备登录 QID 后再扫码'));
    }
    const body: QrInspectBody = { transaction_id: txId };
    const data = await QidSdk.postJsonWithBearer<QrInspectResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/qr/login/inspect`,
      body,
      token
    );
    if (!data.transaction_id) {
      throw new Error(data.error_description || data.error || tr('无法解析二维码登录信息'));
    }
    return {
      transactionId: data.transaction_id,
      status: data.status || 'pending',
      clientId: data.client_id || '',
      clientName: data.client_name || tr('QID 应用'),
      appSlug: data.app_slug || '',
      scope: data.scope || '',
      deviceName: data.device_name || '',
      expiresAt: data.expires_at || '',
      approverName: data.approver?.display_name || '',
      approverEmail: data.approver?.primary_email || '',
    };
  }

  static async confirmQrLogin(txIdOrUrl: string, decision: 'approve' | 'deny'): Promise<QidQrConfirmResult> {
    QidSdk.requireConfig();
    const txId = QidSdk.parseQrLoginTxId(txIdOrUrl);
    if (txId.length === 0) {
      throw new Error(tr('未识别到有效的 QID 登录二维码'));
    }
    const token = await QidSdk.getBearerToken();
    if (!token) {
      throw new Error(tr('QID 登录会话已失效，请重新登录当前设备'));
    }
    const body: QrConfirmBody = { transaction_id: txId, decision: decision };
    const data = await QidSdk.postJsonWithBearer<QrConfirmResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/qr/login/confirm`,
      body,
      token
    );
    if (!data.ok) {
      throw new Error(data.error_description || data.error || tr('扫码确认失败'));
    }
    return {
      ok: true,
      status: data.status || (decision === 'approve' ? 'approved' : 'denied'),
      transactionId: data.transaction_id || txId,
      clientId: data.client_id || '',
      clientName: data.client_name || '',
    };
  }

  static async pollNativeLoginOnce(handle: QidNativePollHandle): Promise<QidSession | null> {
    const body: NativePollBody = {
      transaction_id: handle.transactionId,
      claim_secret: handle.claimSecret,
    };
    const poll = await QidSdk.postJson<NativePollResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/native/login/poll`,
      body
    );
    if (poll.status === 'complete' && poll.code) {
      return await QidSdk.exchangeCodeForSession(poll.code, handle.redirectUri, handle.codeVerifier);
    }
    if (poll.status === 'expired' || poll.status === 'error' || poll.status === 'failed') {
      throw new Error(poll.error || 'QID login session expired');
    }
    return null;
  }

  private static async exchangeCodeForSession(
    code: string,
    redirectUri: string,
    codeVerifier: string
  ): Promise<QidSession> {
    const cfg = QidSdk.requireConfig();
    const body: AuthCodeTokenBody = {
      grant_type: 'authorization_code',
      client_id: cfg.clientId,
      code: code,
      redirect_uri: redirectUri,
      code_verifier: codeVerifier,
    };
    const tok = await QidSdk.postJson<TokenResponseJson>(
      `${QidSdk.issuerOrigin}/oauth2/token`,
      body
    );
    if (!tok.access_token) {
      throw new Error(tok.error_description || tok.error || 'QID token exchange failed');
    }

    const user = await QidSdk.fetchUserInfo(tok.access_token);
    const session: QidSession = {
      accessToken: tok.access_token,
      refreshToken: tok.refresh_token || '',
      idToken: tok.id_token || '',
      expiresAtMs: Date.now() + Math.max(60, Number(tok.expires_in || 900)) * 1000,
      user,
    };
    await QidSdk.saveSession(session);
    // Warm entitlements + JWKS asynchronously
    QidSdk.refreshEntitlements().catch(() => {});
    return session;
  }

  /**
   * Single-flight Bearer token provider.
   * Directly compatible with @qmart/bug-sdk `authTokenProvider: () => QidSdk.getBearerToken()`.
   */
  static async getBearerToken(): Promise<string | null> {
    const s = QidSdk.sessionCache;
    if (!s) return null;
    if (Date.now() < s.expiresAtMs - 60_000) {
      return s.accessToken;
    }
    const refreshed = await QidSdk.refreshSessionSingleFlight();
    return refreshed ? refreshed.accessToken : null;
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

  static async forceRefreshSession(): Promise<QidSession | null> {
    return await QidSdk.refreshSessionSingleFlight();
  }

  private static async refreshSessionSingleFlight(): Promise<QidSession | null> {
    if (QidSdk.refreshInFlight) {
      return await QidSdk.refreshInFlight;
    }
    const run = QidSdk.doRefreshSession();
    QidSdk.refreshInFlight = run;
    try {
      return await run;
    } finally {
      QidSdk.refreshInFlight = null;
    }
  }

  private static async doRefreshSession(): Promise<QidSession | null> {
    const cfg = QidSdk.requireConfig();
    const cur = QidSdk.sessionCache;
    if (!cur || !cur.refreshToken) {
      return null;
    }
    try {
      const body: RefreshTokenBody = {
        grant_type: 'refresh_token',
        client_id: cfg.clientId,
        refresh_token: cur.refreshToken,
      };
      const tok = await QidSdk.postJson<TokenResponseJson>(
        `${QidSdk.issuerOrigin}/oauth2/token`,
        body
      );
      if (!tok.access_token) {
        const errCode = String(tok.error || '').toLowerCase();
        // Only wipe stored refresh token on explicit OAuth grant invalidation, never on transient 5xx/empty responses.
        if (errCode === 'invalid_grant' || errCode === 'invalid_token' || errCode === 'unauthorized_client') {
          await QidSdk.saveSession(null);
        }
        return null;
      }
      const next: QidSession = {
        accessToken: tok.access_token,
        refreshToken: tok.refresh_token || cur.refreshToken,
        idToken: tok.id_token || (QidSdk.isIdTokenFresh(cur.idToken) ? cur.idToken : ''),
        expiresAtMs: Date.now() + Math.max(60, Number(tok.expires_in || 900)) * 1000,
        user: cur.user,
      };
      await QidSdk.saveSession(next);
      return next;
    } catch (_) {
      return null;
    }
  }

  static async refreshEntitlements(): Promise<QidEntitlementSummary | null> {
    const token = await QidSdk.getBearerToken();
    if (!token) return null;

    if (QidSdk.jwksCache.length === 0) {
      await QidSdk.refreshJwks();
    }
    const resp = await QidSdk.getJson<EntitlementsResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/entitlements/me`,
      token
    );
    if (resp.entitlement_jwt) {
      QidSdk.entitlementJwtCache = resp.entitlement_jwt;
      try {
        const prefs = await QidSdk.getPrefs();
        await prefs.put(KEY_ENT_JWT, resp.entitlement_jwt);
        await prefs.flush();
      } catch (_) {}
    }
    return await QidSdk.getVerifiedEntitlementSummary();
  }

  static async refreshJwks(): Promise<void> {
    try {
      const jwksResp = await QidSdk.getJson<JwksResponseJson>(
        `${QidSdk.issuerOrigin}/.well-known/jwks.json`,
        ''
      );
      if (jwksResp.keys && jwksResp.keys.length > 0) {
        QidSdk.jwksCache = jwksResp.keys;
        const prefs = await QidSdk.getPrefs();
        await prefs.put(KEY_JWKS, JSON.stringify(jwksResp.keys));
        await prefs.flush();
      }
    } catch (_) {}
  }

  /**
   * Verifies cached RS256 entitlement_jwt offline (24h grace window bounded by JWT exp).
   */
  static async getVerifiedEntitlementSummary(): Promise<QidEntitlementSummary | null> {
    const cfg = QidSdk.requireConfig();
    if (!QidSdk.entitlementJwtCache || QidSdk.jwksCache.length === 0) {
      return null;
    }
    const verified = await verifyRs256JwtOffline(
      QidSdk.entitlementJwtCache,
      QidSdk.jwksCache,
      QidSdk.issuerOrigin,
      cfg.clientId
    );
    if (!verified) {
      return null;
    }
    const p = verified.payload;
    const ents = Array.isArray(p['entitlements']) ? (p['entitlements'] as string[]) : [];
    const caps = Array.isArray(p['capabilities']) ? (p['capabilities'] as string[]) : [];
    return {
      tier: String(p['tier'] || 'qid_verified'),
      qPass: Boolean(p['q_pass']),
      qPassExpiresAt: typeof p['q_pass_expires_at'] === 'string' ? (p['q_pass_expires_at'] as string) : '',
      entitlements: ents,
      capabilities: caps,
      verifiedOffline: true,
      expiresAtSec: Number(p['exp'] || 0),
    };
  }

  /**
   * Returns current verified Q Pass tier ('free' | 'pro' | 'max').
   */
  static async getQPassTier(): Promise<QPassTier> {
    const summary = await QidSdk.getVerifiedEntitlementSummary();
    if (!summary) return 'free';
    if (summary.tier === 'q_pass_max' || summary.entitlements.includes('q_pass_max')) {
      return 'max';
    }
    if (summary.tier === 'q_pass_pro' || summary.entitlements.includes('q_pass_pro') || summary.qPass) {
      return 'pro';
    }
    return 'free';
  }

  /**
   * Unified resource-capability gate for HarmonyOS apps.
   * Example: `await QidSdk.hasCapability('cap:push.realtime')`
   */
  static async hasCapability(capability: QidCapability): Promise<boolean> {
    const summary = await QidSdk.getVerifiedEntitlementSummary();
    if (!summary) return false;
    return summary.capabilities.includes(capability);
  }

  static async signOut(): Promise<void> {
    const cfg = QidSdk.requireConfig();
    const cur = QidSdk.sessionCache;
    if (cur && cur.refreshToken) {
      try {
        const body: RevokeTokenBody = {
          client_id: cfg.clientId,
          token: cur.refreshToken,
        };
        await QidSdk.postJson<Record<string, Object>>(`${QidSdk.issuerOrigin}/oauth2/revoke`, body);
      } catch (_) {}
    }
    await QidSdk.saveSession(null);
  }

  private static async fetchUserInfo(accessToken: string): Promise<QidUser> {
    return await QidSdk.getJson<QidUser>(`${QidSdk.issuerOrigin}/oauth2/userinfo`, accessToken);
  }

  private static async getJson<T>(url: string, bearer: string): Promise<T> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['Accept'] = 'application/json';
      if (bearer.length > 0) {
        headers['Authorization'] = `Bearer ${bearer}`;
      }
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 12000,
        readTimeout: 12000,
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode >= 500 || resp.responseCode === 429) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return JSON.parse(text || '{}') as T;
    } finally {
      req.destroy();
    }
  }

  private static async postJson<T>(url: string, payload: Object): Promise<T> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['Content-Type'] = 'application/json';
      headers['Accept'] = 'application/json';
      const resp = await req.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(payload),
        connectTimeout: 12000,
        readTimeout: 12000,
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode >= 500 || resp.responseCode === 429) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return JSON.parse(text || '{}') as T;
    } finally {
      req.destroy();
    }
  }

  private static async postJsonWithBearer<T>(url: string, payload: Object, bearer: string): Promise<T> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['Content-Type'] = 'application/json';
      headers['Accept'] = 'application/json';
      if (bearer.length > 0) {
        headers['Authorization'] = `Bearer ${bearer}`;
      }
      const resp = await req.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(payload),
        connectTimeout: 12000,
        readTimeout: 12000,
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      let parsed: Record<string, Object> = {};
      try {
        parsed = JSON.parse(text || '{}') as Record<string, Object>;
      } catch (_) {}
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const desc = typeof parsed['error_description'] === 'string' ? (parsed['error_description'] as string) : '';
        const err = typeof parsed['error'] === 'string' ? (parsed['error'] as string) : '';
        throw new Error(desc || err || `HTTP ${resp.responseCode}`);
      }
      return parsed as T;
    } finally {
      req.destroy();
    }
  }
}
