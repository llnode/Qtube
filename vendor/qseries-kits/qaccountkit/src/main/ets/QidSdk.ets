import { common, bundleManager, Want } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { isValidPublicHttpsUrl } from '@qseries/qnetworkkit';
import {
  QidJwk,
  decodeJwtPayload,
  generateRandomBase64Url,
  sha256Base64Url,
  verifyRs256JwtOffline,
} from './QidCrypto';
import { qidT, setQidSdkLocale } from './QidI18n';
import { QHuksSealedVault, QSealedBox } from './QSecureVault';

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
  /** Explicit opt-in ONLY for preview/test environments without HUKS; production defaults to fail-closed */
  allowUnencryptedSessionFallback?: boolean;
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

export interface QidAppPrfResult {
  version: number;
  alg: string;
  clientId: string;
  purpose: string;
  salt: string;
  keyVersion: number;
  outputBase64Url: string;
}

interface HttpJsonResponse<T> {
  status: number;
  data: T;
}

interface RawAppPrfResponse {
  version?: number;
  alg?: string;
  client_id?: string;
  purpose?: string;
  salt?: string;
  key_version?: number;
  output_b64url?: string;
}

interface AppPrfRequestBody {
  salt: string;
  purpose: string;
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
const KEY_CLIENT_ID = 'qid_client_id';
const SESSION_HUKS_KEY_ALIAS = 'com.qseries.qid.session.aes256gcm.v1';
const SESSION_HUKS_AAD = 'qseries-qid-session-v1';
const SESSION_ENC_PREFIX = 'enc_v1:';

function isTerminalRefreshError(status: number, oauthError: string): boolean {
  if (status !== 400 && status !== 401) {
    return false;
  }
  const clean = (oauthError || '').trim().toLowerCase();
  return clean === 'invalid_grant' || clean === 'invalid_token' || clean === 'unauthorized_client';
}

export class QidSdk {
  private static appCtx: common.Context | null = null;
  private static cfg: QidConfig | null = null;
  private static issuerOrigin: string = 'https://account.qabc.net';
  private static sessionCache: QidSession | null = null;
  private static savedClientId: string = '';
  private static entitlementJwtCache: string = '';
  private static jwksCache: QidJwk[] = [];
  private static initPromise: Promise<void> | null = null;
  private static refreshInFlight: Promise<QidSession | null> | null = null;
  private static sessionVault: QHuksSealedVault = new QHuksSealedVault(
    SESSION_HUKS_KEY_ALIAS,
    SESSION_HUKS_AAD
  );

  static setLocale(locale: string): void {
    setQidSdkLocale(locale);
  }

  static async init(context: common.Context, config: QidConfig): Promise<void> {
    const candidateIssuer = (config.issuer || 'https://account.qabc.net').trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(candidateIssuer)) {
      throw new Error('QID issuer must be a valid public HTTPS URL');
    }
    QidSdk.appCtx = context.getApplicationContext();
    QidSdk.cfg = config;
    QidSdk.issuerOrigin = candidateIssuer;
    const p = QidSdk.loadFromStorage();
    QidSdk.initPromise = p;
    await p;
  }

  /**
   * Awaits any in-flight `QidSdk.init()` storage hydration so fire-and-forget startup
   * calls in `EntryAbility.onCreate()` never race subsequent session or token reads.
   */
  static async waitReady(): Promise<void> {
    if (QidSdk.initPromise !== null) {
      try {
        await QidSdk.initPromise;
      } catch (_) {}
    }
  }

  /**
   * Returns the persisted `qid_client_id` hydrated by `QidSdk.init()` (or updated on session save).
   * Allows callers to recover which OAuth `client_id` minted an existing session before refreshing.
   */
  static getSavedClientId(): string {
    return QidSdk.savedClientId;
  }

  /**
   * Reads the persisted `'qid_client_id'` directly from `qmart_qid_sdk_store` preferences
   * BEFORE `QidSdk.init()` is called, so callers can initialize with the matching `clientId`
   * and avoid `unauthorized_client` session wipes.
   */
  static async peekSavedClientId(context: common.Context): Promise<string> {
    try {
      const appCtx = context.getApplicationContext();
      const prefs = await preferences.getPreferences(appCtx, PREF_NAME);
      return String((await prefs.get(KEY_CLIENT_ID, '')) || '').trim();
    } catch (_) {
      return '';
    }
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
      QidSdk.savedClientId = String((await prefs.get(KEY_CLIENT_ID, '')) || '').trim();
      const sRaw = String(await prefs.get(KEY_SESSION, ''));
      if (sRaw.startsWith(SESSION_ENC_PREFIX)) {
        const boxJson = sRaw.slice(SESSION_ENC_PREFIX.length);
        const box = JSON.parse(boxJson) as QSealedBox;
        const plain = await QidSdk.sessionVault.unseal(box.ciphertextB64, box.ivB64);
        QidSdk.sessionCache = JSON.parse(plain) as QidSession;
      } else if (sRaw.length > 0) {
        // Transparent one-time migration of legacy plaintext session into HUKS-sealed envelope
        const legacy = JSON.parse(sRaw) as QidSession;
        QidSdk.sessionCache = legacy;
        try {
          const sealed = await QidSdk.sessionVault.seal(JSON.stringify(legacy));
          await prefs.put(KEY_SESSION, `${SESSION_ENC_PREFIX}${JSON.stringify(sealed)}`);
          await prefs.flush();
        } catch (_) {
          // Keep in-memory session usable; do not overwrite with new plaintext
        }
      } else {
        QidSdk.sessionCache = null;
      }
      QidSdk.entitlementJwtCache = String(await prefs.get(KEY_ENT_JWT, ''));
      const jRaw = String(await prefs.get(KEY_JWKS, ''));
      if (jRaw.length > 0) {
        QidSdk.jwksCache = JSON.parse(jRaw) as QidJwk[];
      }
    } catch (_) {
      // Fail closed on corrupted or undecryptable cache
      QidSdk.sessionCache = null;
    }
  }

  private static async saveSession(session: QidSession | null): Promise<void> {
    QidSdk.sessionCache = session;
    if (!session) {
      QidSdk.entitlementJwtCache = '';
      QidSdk.savedClientId = '';
    }
    try {
      const prefs = await QidSdk.getPrefs();
      if (session) {
        const rawJson = JSON.stringify(session);
        let persisted = false;
        try {
          const box = await QidSdk.sessionVault.seal(rawJson);
          await prefs.put(KEY_SESSION, `${SESSION_ENC_PREFIX}${JSON.stringify(box)}`);
          persisted = true;
        } catch (_) {
          if (QidSdk.cfg && QidSdk.cfg.allowUnencryptedSessionFallback === true) {
            await prefs.put(KEY_SESSION, rawJson);
            persisted = true;
          }
        }
        if (persisted) {
          const activeClientId = QidSdk.cfg && QidSdk.cfg.clientId ? QidSdk.cfg.clientId.trim() : '';
          if (activeClientId.length > 0) {
            QidSdk.savedClientId = activeClientId;
            await prefs.put(KEY_CLIENT_ID, activeClientId);
          }
          await prefs.flush();
        }
      } else {
        await prefs.delete(KEY_SESSION);
        await prefs.delete(KEY_ENT_JWT);
        await prefs.delete(KEY_CLIENT_ID);
        await prefs.flush();
      }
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
    const startedResp = await QidSdk.postJson<NativeStartResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/native/login/start`,
      body
    );
    const started = startedResp.data;
    if (startedResp.status < 200 || startedResp.status >= 300 || !started.transaction_id || !started.authorization_url || !started.redirect_uri) {
      throw new Error(started.error_description || started.error || 'Failed to start QID login');
    }
    if (!isValidPublicHttpsUrl(started.authorization_url)) {
      throw new Error('QID authorization_url must be a valid public HTTPS URL');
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
    if (!isValidPublicHttpsUrl(handle.authorizationUrl)) {
      throw new Error('Refusing to launch non-HTTPS QID authorization URL');
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: handle.authorizationUrl,
    };
    await uiContext.startAbility(want);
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
      throw new Error(qidT('qr_invalid'));
    }
    const token = await QidSdk.getBearerToken();
    if (!token) {
      throw new Error(qidT('qr_login_before_scan'));
    }
    const body: QrInspectBody = { transaction_id: txId };
    const data = await QidSdk.postJsonWithBearer<QrInspectResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/qr/login/inspect`,
      body,
      token
    );
    if (!data.transaction_id) {
      throw new Error(data.error_description || data.error || qidT('qr_parse_failed'));
    }
    return {
      transactionId: data.transaction_id,
      status: data.status || 'pending',
      clientId: data.client_id || '',
      clientName: data.client_name || qidT('qr_default_app_name'),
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
      throw new Error(qidT('qr_invalid'));
    }
    const token = await QidSdk.getBearerToken();
    if (!token) {
      throw new Error(qidT('qr_session_expired'));
    }
    const body: QrConfirmBody = { transaction_id: txId, decision: decision };
    const data = await QidSdk.postJsonWithBearer<QrConfirmResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/qr/login/confirm`,
      body,
      token
    );
    if (!data.ok) {
      throw new Error(data.error_description || data.error || qidT('qr_confirm_failed'));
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
    const pollResp = await QidSdk.postJson<NativePollResponseJson>(
      `${QidSdk.issuerOrigin}/qid/v1/native/login/poll`,
      body
    );
    const poll = pollResp.data;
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
    const tokResp = await QidSdk.postJson<TokenResponseJson>(
      `${QidSdk.issuerOrigin}/oauth2/token`,
      body
    );
    const tok = tokResp.data;
    if (tokResp.status < 200 || tokResp.status >= 300 || !tok.access_token) {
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

  private static isJwtShaped(token: string): boolean {
    const clean = (token || '').trim();
    return clean.length > 0 && clean.split('.').length === 3;
  }

  /**
   * Checks JWT `exp` freshness when `token` is 3-part JWT-shaped.
   * For opaque non-JWT access tokens, returns `true` so callers rely on `expiresAtMs`.
   */
  private static isJwtFresh(token: string, leewaySec: number = 60): boolean {
    const clean = (token || '').trim();
    if (clean.length === 0) {
      return false;
    }
    if (!QidSdk.isJwtShaped(clean)) {
      return true;
    }
    const decoded = decodeJwtPayload(clean);
    if (!decoded || !decoded.payload) {
      return false;
    }
    const rawExp = decoded.payload['exp'];
    if (typeof rawExp !== 'number') {
      return false;
    }
    const exp = rawExp as number;
    if (!Number.isFinite(exp) || exp <= 0) {
      return false;
    }
    const safeLeeway = Number.isFinite(leewaySec) && leewaySec >= 0 ? leewaySec : 60;
    return exp > Math.floor(Date.now() / 1000) + safeLeeway;
  }

  /**
   * Single-flight Bearer token provider.
   * Directly compatible with @qmart/bug-sdk `authTokenProvider: () => QidSdk.getBearerToken()`.
   */
  static async getBearerToken(forceRefresh: boolean = false): Promise<string | null> {
    await QidSdk.waitReady();
    const s = QidSdk.sessionCache;
    if (!s) return null;
    if (
      !forceRefresh &&
      s.accessToken.length > 0 &&
      Date.now() < s.expiresAtMs - 60_000 &&
      QidSdk.isJwtFresh(s.accessToken, 60)
    ) {
      return s.accessToken;
    }
    const refreshed = await QidSdk.refreshSessionSingleFlight();
    if (refreshed && refreshed.accessToken.length > 0) {
      return refreshed.accessToken;
    }
    const latest = QidSdk.sessionCache;
    if (!forceRefresh && latest && latest.accessToken.length > 0) {
      const stillValid = QidSdk.isJwtShaped(latest.accessToken)
        ? QidSdk.isJwtFresh(latest.accessToken, 15)
        : Date.now() < latest.expiresAtMs - 15_000;
      if (stillValid) {
        return latest.accessToken;
      }
    }
    return null;
  }

  /**
   * Single-flight OIDC ID token provider (`aud == clientId`) with automatic refresh when
   * missing, expiring, or when `forceRefresh` is requested.
   * Returns `null` when no fresh ID token is available (e.g. expired and evicted on refresh).
   */
  static async getIdToken(forceRefresh: boolean = false): Promise<string | null> {
    await QidSdk.waitReady();
    const s = QidSdk.sessionCache;
    if (!s) return null;
    if (!forceRefresh && s.idToken.length > 0 && QidSdk.isIdTokenFresh(s.idToken, 60)) {
      return s.idToken;
    }
    const refreshed = await QidSdk.refreshSessionSingleFlight();
    if (refreshed) {
      if (refreshed.idToken.length > 0 && QidSdk.isIdTokenFresh(refreshed.idToken, 30)) {
        return refreshed.idToken;
      }
      return null;
    }
    const latest = QidSdk.sessionCache;
    if (!forceRefresh && latest && latest.idToken.length > 0 && QidSdk.isIdTokenFresh(latest.idToken, 15)) {
      return latest.idToken;
    }
    return null;
  }

  /**
   * Decodes a JWT payload and checks whether its numeric `exp` claim is still valid
   * with at least a `leewaySec`-second safety margin (default 30s).
   */
  static isIdTokenFresh(rawJwt: string, leewaySec: number = 30): boolean {
    if (!rawJwt) {
      return false;
    }
    const decoded = decodeJwtPayload(rawJwt);
    if (!decoded || !decoded.payload) {
      return false;
    }
    const rawExp = decoded.payload['exp'];
    if (typeof rawExp !== 'number') {
      return false;
    }
    const exp = rawExp as number;
    const safeLeeway = Number.isFinite(leewaySec) && leewaySec >= 0 ? leewaySec : 30;
    return Number.isFinite(exp) && exp > Math.floor(Date.now() / 1000) + safeLeeway;
  }

  /**
   * Forces a single-flight OAuth2 refresh regardless of the cached `expiresAtMs`.
   */
  static async forceRefreshSession(): Promise<QidSession | null> {
    await QidSdk.waitReady();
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
      const tokResp = await QidSdk.postJson<TokenResponseJson>(
        `${QidSdk.issuerOrigin}/oauth2/token`,
        body
      );
      const tok = tokResp.data;
      if (tokResp.status >= 200 && tokResp.status < 300 && tok.access_token) {
        const nextIdToken = tok.id_token || (QidSdk.isIdTokenFresh(cur.idToken) ? cur.idToken : '');
        let nextUser: QidUser = cur.user;
        if (tok.id_token && (!cur.user.email || !cur.user.name)) {
          const decoded = decodeJwtPayload(tok.id_token);
          if (decoded && decoded.payload) {
            const rawEmail = decoded.payload['email'];
            const rawName = decoded.payload['name'];
            const claimEmail = typeof rawEmail === 'string' ? (rawEmail as string).trim() : '';
            const claimName = typeof rawName === 'string' ? (rawName as string).trim() : '';
            const resolvedEmail = cur.user.email || (claimEmail.length > 0 ? claimEmail : undefined);
            const resolvedName = cur.user.name || (claimName.length > 0 ? claimName : undefined);
            if (resolvedEmail !== cur.user.email || resolvedName !== cur.user.name) {
              nextUser = {
                sub: cur.user.sub,
                name: resolvedName,
                email: resolvedEmail,
                email_verified: cur.user.email_verified,
                picture: cur.user.picture,
              };
            }
          }
        }
        const next: QidSession = {
          accessToken: tok.access_token,
          refreshToken: tok.refresh_token || cur.refreshToken,
          idToken: nextIdToken,
          expiresAtMs: Date.now() + Math.max(60, Number(tok.expires_in || 900)) * 1000,
          user: nextUser,
        };
        await QidSdk.saveSession(next);
        return next;
      }
      // Only wipe local session on explicit terminal OAuth 400/401 revocation errors;
      // preserve refresh token across transient 5xx / 429 / outage responses!
      if (isTerminalRefreshError(tokResp.status, tok.error || '')) {
        await QidSdk.saveSession(null);
      }
      return null;
    } catch (_) {
      // Preserve session on network outage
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
    if (resp.status >= 200 && resp.status < 300 && resp.data.entitlement_jwt) {
      QidSdk.entitlementJwtCache = resp.data.entitlement_jwt;
      try {
        const prefs = await QidSdk.getPrefs();
        await prefs.put(KEY_ENT_JWT, resp.data.entitlement_jwt);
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
      if (jwksResp.status >= 200 && jwksResp.status < 300 && jwksResp.data.keys && jwksResp.data.keys.length > 0) {
        QidSdk.jwksCache = jwksResp.data.keys;
        const prefs = await QidSdk.getPrefs();
        await prefs.put(KEY_JWKS, JSON.stringify(jwksResp.data.keys));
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

  /**
   * Universal client-isolated deterministic 256-bit App-PRF derivation (`POST /qid/v1/app-prf`).
   */
  static async deriveAppPrf(salt: string, purpose: string = 'e2ee'): Promise<QidAppPrfResult> {
    const cleanSalt = (salt || '').trim();
    const cleanPurpose = (purpose || 'e2ee').trim().toLowerCase() || 'e2ee';
    if (cleanSalt.length < 4 || cleanSalt.length > 128) {
      throw new Error('invalid_prf_salt');
    }
    const bearer = await QidSdk.getBearerToken();
    if (!bearer) {
      throw new Error('qid_not_signed_in');
    }
    const body: AppPrfRequestBody = {
      salt: cleanSalt,
      purpose: cleanPurpose,
    };
    const raw = await QidSdk.postJsonWithBearer<RawAppPrfResponse>(
      `${QidSdk.issuerOrigin}/qid/v1/app-prf`,
      body,
      bearer
    );
    const out = typeof raw.output_b64url === 'string' ? raw.output_b64url : '';
    if (out.length < 32) {
      throw new Error('invalid_prf_response');
    }
    return {
      version: typeof raw.version === 'number' ? raw.version : 1,
      alg: typeof raw.alg === 'string' ? raw.alg : 'HKDF-SHA256',
      clientId: typeof raw.client_id === 'string' ? raw.client_id : '',
      purpose: typeof raw.purpose === 'string' ? raw.purpose : cleanPurpose,
      salt: typeof raw.salt === 'string' ? raw.salt : cleanSalt,
      keyVersion: typeof raw.key_version === 'number' ? raw.key_version : 1,
      outputBase64Url: out,
    };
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
    const resp = await QidSdk.getJson<QidUser>(`${QidSdk.issuerOrigin}/oauth2/userinfo`, accessToken);
    return resp.data;
  }

  private static async getJson<T>(url: string, bearer: string): Promise<HttpJsonResponse<T>> {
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
      let data: T;
      try {
        data = JSON.parse(text || '{}') as T;
      } catch (_) {
        data = JSON.parse('{}') as T;
      }
      return { status: resp.responseCode, data: data };
    } finally {
      req.destroy();
    }
  }

  private static async postJson<T>(url: string, payload: Object): Promise<HttpJsonResponse<T>> {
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
      let data: T;
      try {
        data = JSON.parse(text || '{}') as T;
      } catch (_) {
        data = JSON.parse('{}') as T;
      }
      return { status: resp.responseCode, data: data };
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
