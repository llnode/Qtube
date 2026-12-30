// @qseries/qaccountkit — Parameterized QID App Session, Cloud Discovery & Q Push Status Helper.
// Consolidates duplicated *QidService.ets boilerplate across first-party Q-series HarmonyOS apps.

import { common } from '@kit.AbilityKit';
import { isValidPublicHttpsUrl, parseStrictHttpUrl, QHttpPool } from '@qseries/qnetworkkit';
import {
  QidCloudServerCredentials,
  QidCloudServerSaveInput,
  QidCloudServerSummary,
  QidCloudVault,
  QidDeployedAppInfo,
} from './QidCloudVault';
import {
  QidNativePollHandle,
  QidSdk,
  QidSession,
  QidSignInResult,
} from './QidSdk';

export const QID_DEFAULT_ISSUER: string = 'https://account.qabc.net';
export const QID_DEFAULT_QPUSH_BASE: string = 'https://push.qabc.net';
export const QID_DEFAULT_SCOPE: string = 'openid profile email offline_access entitlements';

/**
 * UI-safe profile snapshot (intentionally omits raw bearer/access tokens so AppStorage/UI state
 * never caches raw credentials; fetch tokens on demand via `getBearerToken()`).
 */
export interface QidProfileSnapshot {
  signedIn: boolean;
  sub: string;
  name: string;
  email: string;
  avatar: string;
  activeClientId: string;
}

export interface QidProfileFallback {
  sub?: string;
  name?: string;
  email?: string;
  avatar?: string;
  defaultName?: string;
}

export interface QidDiscoveredCloud {
  serverId: string;
  name: string;
  domain: string;
  sshHost: string;
  sshPort: number;
  sshUsername: string;
  hasSshCreds: boolean;
  deployedAppSlugs: string[];
  endpointUrl: string;
  token: string;
  hasVaultEntry: boolean;
  version: string;
  port: number;
  server: QidCloudServerSummary;
}

export interface QPushDeviceStatus {
  ok: boolean;
  statusCode: number;
  deviceCount: number;
  appEnabled: boolean;
  message: string;
}

export interface QidDiscoverCloudOptions {
  decryptTokens?: boolean;
  bearerToken?: string;
  issuer?: string;
}

export interface QidAppSessionConfig {
  appSlug: string;
  primaryClientId: string;
  fallbackClientId?: string;
  fallbackRedirectScheme?: string;
  legacyClientIds?: string[];
  redirectScheme: string;
  redirectPath?: string;
  issuer?: string;
  qpushBaseUrl?: string;
  scope?: string;
  preferQmartBroker?: boolean;
  readSavedClientId?: () => string;
  saveProfileSnapshot?: (snapshot: QidProfileSnapshot) => void | Promise<void>;
  clearProfileSnapshot?: () => void | Promise<void>;
}

interface ProbeErrorJson {
  error?: string;
}

interface ProbeStartBody {
  client_id: string;
  scope: string;
  code_challenge: string;
  code_challenge_method: string;
  claim_challenge: string;
}

type JsonRecord = Record<string, Object | null | undefined>;

const resolvedClientIdCache: Map<string, string> = new Map<string, string>();

/**
 * Clears the in-memory `resolveWorkingClientId()` probe cache (for tests or issuer changes).
 */
export function clearResolvedClientIdCache(): void {
  resolvedClientIdCache.clear();
}

function asJsonRecord(v: Object | null | undefined): JsonRecord | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) {
    return null;
  }
  return v as JsonRecord;
}

/**
 * Pure helper: builds a normalized custom-scheme OAuth redirect URI (e.g., `qgram://auth/callback`).
 */
export function buildAppRedirectUri(redirectScheme: string, redirectPath: string = 'auth/callback'): string {
  const rawScheme = (redirectScheme || '').trim();
  if (!rawScheme) {
    throw new Error('redirectScheme must not be empty');
  }
  const cleanPath = (redirectPath || 'auth/callback').trim().replace(/^\/+/, '');
  const sepIdx = rawScheme.indexOf('://');
  if (sepIdx > 0) {
    const schemePart = rawScheme.slice(0, sepIdx).toLowerCase();
    const restPart = rawScheme.slice(sepIdx + 3).replace(/^\/+/, '');
    if (!/^[a-z][a-z0-9+.-]*$/.test(schemePart)) {
      throw new Error(`Invalid redirect scheme: ${rawScheme}`);
    }
    return restPart.length > 0 ? `${schemePart}://${restPart}` : `${schemePart}://${cleanPath}`;
  }
  const normalizedScheme = rawScheme.replace(/:+$/, '').replace(/\/+$/, '').toLowerCase();
  if (!/^[a-z][a-z0-9+.-]*$/.test(normalizedScheme)) {
    throw new Error(`Invalid redirect scheme: ${rawScheme}`);
  }
  return `${normalizedScheme}://${cleanPath}`;
}

/**
 * Pure helper: locates the deployed app metadata entry matching `appSlug` on a QID Cloud Vault server.
 */
export function matchDeployedAppEndpoint(
  server: QidCloudServerSummary | null | undefined,
  appSlug: string
): QidDeployedAppInfo | null {
  if (!server || !server.deployedApps) {
    return null;
  }
  const cleanSlug = (appSlug || '').trim().toLowerCase().replace(/^\/+|\/+$/g, '');
  if (!cleanSlug) {
    return null;
  }
  const direct = server.deployedApps[cleanSlug];
  if (direct) {
    return direct;
  }
  const keys = Object.keys(server.deployedApps);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const info = server.deployedApps[k];
    if (!info) {
      continue;
    }
    const infoSlug = (info.appSlug || k).trim().toLowerCase().replace(/^\/+|\/+$/g, '');
    const infoPrefix = (info.pathPrefix || '').trim().toLowerCase().replace(/^\/+|\/+$/g, '');
    if (infoSlug === cleanSlug || infoPrefix === cleanSlug) {
      return info;
    }
  }
  return null;
}

/**
 * Pure helper: normalizes a QID profile avatar URL.
 * - Resolves root-relative paths (`/avatars/...`) against the HTTPS `issuer` origin.
 * - Accepts explicit HTTPS URLs (without embedded userinfo or control chars).
 * - Rejects protocol-relative URLs (`//...`) and non-HTTPS schemes (`http:`, `javascript:`, `data:`, etc.).
 */
export function normalizeQidAvatarUrl(
  rawUrl: string,
  issuer: string = QID_DEFAULT_ISSUER
): string {
  const clean = (rawUrl || '').trim();
  if (clean.length === 0 || /[\x00-\x1f\x7f\s\\]/.test(clean)) {
    return '';
  }
  if (clean.startsWith('/')) {
    if (clean.startsWith('//')) {
      return '';
    }
    const parsedIssuer = parseStrictHttpUrl((issuer || QID_DEFAULT_ISSUER).trim());
    if (!parsedIssuer || parsedIssuer.scheme !== 'https' || parsedIssuer.hasUserinfo) {
      return '';
    }
    const hostOut = parsedIssuer.host.includes(':') ? `[${parsedIssuer.host}]` : parsedIssuer.host;
    const portSuffix = parsedIssuer.port === 443 ? '' : `:${parsedIssuer.port}`;
    return `https://${hostOut}${portSuffix}${clean}`;
  }
  const parsedAvatar = parseStrictHttpUrl(clean);
  if (!parsedAvatar || parsedAvatar.scheme !== 'https' || parsedAvatar.hasUserinfo) {
    return '';
  }
  if (clean.startsWith('https://')) {
    return clean;
  }
  return `https://${clean.slice(8)}`;
}

/**
 * Pure helper: derives a UI-safe profile snapshot (zero raw tokens) from a QID session and optional cached fallback fields.
 */
export function extractProfileSnapshot(
  session: QidSession | null | undefined,
  activeClientId: string,
  fallback?: QidProfileFallback,
  issuer: string = QID_DEFAULT_ISSUER
): QidProfileSnapshot {
  const clientId = (activeClientId || '').trim();
  if (!session || !session.accessToken || session.accessToken.trim().length === 0) {
    return {
      signedIn: false,
      sub: '',
      name: '',
      email: '',
      avatar: '',
      activeClientId: clientId,
    };
  }
  const userSub = session.user && typeof session.user.sub === 'string' ? session.user.sub.trim() : '';
  const userName = session.user && typeof session.user.name === 'string' ? session.user.name.trim() : '';
  const userEmail = session.user && typeof session.user.email === 'string' ? session.user.email.trim() : '';
  const userAvatar = session.user && typeof session.user.picture === 'string'
    ? normalizeQidAvatarUrl(session.user.picture, issuer)
    : '';

  const fbSub = fallback && fallback.sub ? fallback.sub.trim() : '';
  const fbName = fallback && fallback.name ? fallback.name.trim() : '';
  const fbEmail = fallback && fallback.email ? fallback.email.trim() : '';
  const fbAvatar = fallback && fallback.avatar ? normalizeQidAvatarUrl(fallback.avatar, issuer) : '';
  const defaultName = fallback && fallback.defaultName ? fallback.defaultName.trim() : 'QID User';

  const resolvedEmail = userEmail || fbEmail;
  const resolvedName = userName || fbName || resolvedEmail || defaultName;

  return {
    signedIn: true,
    sub: userSub || fbSub,
    name: resolvedName,
    email: resolvedEmail,
    avatar: userAvatar || fbAvatar,
    activeClientId: clientId,
  };
}

/**
 * Pure helper: checks whether a previously persisted client ID belongs to the legacy list needing migration.
 */
export function isLegacyClientId(savedClientId: string, legacyClientIds?: string[]): boolean {
  const clean = (savedClientId || '').trim();
  if (!clean || !legacyClientIds || legacyClientIds.length === 0) {
    return false;
  }
  for (let i = 0; i < legacyClientIds.length; i++) {
    if ((legacyClientIds[i] || '').trim() === clean) {
      return true;
    }
  }
  return false;
}

/**
 * Pure helper: returns a sorted copy of QID Cloud Vault servers prioritizing those with `appSlug` deployed,
 * then the user's default server.
 */
export function sortServersForApp(servers: QidCloudServerSummary[], appSlug: string): QidCloudServerSummary[] {
  const copy: QidCloudServerSummary[] = [];
  for (let i = 0; i < servers.length; i++) {
    copy.push(servers[i]);
  }
  copy.sort((a: QidCloudServerSummary, b: QidCloudServerSummary): number => {
    const aHas = matchDeployedAppEndpoint(a, appSlug) !== null ? 1 : 0;
    const bHas = matchDeployedAppEndpoint(b, appSlug) !== null ? 1 : 0;
    if (bHas !== aHas) {
      return bHas - aHas;
    }
    const aDef = a.isDefault ? 1 : 0;
    const bDef = b.isDefault ? 1 : 0;
    return bDef - aDef;
  });
  return copy;
}

/**
 * Pure helper: parses Q Push `/api/v1/qid/me` HTTP responses into a structured `QPushDeviceStatus`.
 * Supports BOTH structured `apps: Array<{ client_id?: string, enabled?: boolean }>` (matching `clientId`
 * or `appSlug`) AND legacy `enabled_apps: string[]` (matching `appSlug`).
 */
export function parseQPushStatusResponse(
  statusCode: number,
  bodyText: string,
  appSlug?: string,
  clientId?: string
): QPushDeviceStatus {
  if (statusCode === 200) {
    let parsed: JsonRecord | null = null;
    try {
      parsed = asJsonRecord(JSON.parse(bodyText || '{}') as Object);
    } catch (_) {
      return {
        ok: false,
        statusCode: 200,
        deviceCount: 0,
        appEnabled: false,
        message: 'Invalid JSON response from Q Push',
      };
    }
    const devices = parsed && Array.isArray(parsed['devices']) ? (parsed['devices'] as Object[]) : [];
    const cleanSlug = (appSlug || '').trim().toLowerCase();
    const cleanClientId = (clientId || '').trim().toLowerCase();
    const rawApps = parsed ? parsed['apps'] : undefined;
    const rawEnabledApps = parsed ? parsed['enabled_apps'] : undefined;
    const hasApps = Array.isArray(rawApps);
    const hasEnabledApps = Array.isArray(rawEnabledApps);

    let appEnabled = false;
    if (hasApps || hasEnabledApps) {
      let matchedInApps = false;
      if (hasApps) {
        const appsList = rawApps as Object[];
        if (cleanClientId.length > 0 || cleanSlug.length > 0) {
          for (let i = 0; i < appsList.length; i++) {
            const entry = asJsonRecord(appsList[i]);
            if (!entry) {
              continue;
            }
            const entryClientId = typeof entry['client_id'] === 'string'
              ? (entry['client_id'] as string).trim().toLowerCase()
              : '';
            const entrySlugRaw = typeof entry['app_slug'] === 'string'
              ? (entry['app_slug'] as string)
              : (typeof entry['slug'] === 'string' ? (entry['slug'] as string) : '');
            const entrySlug = entrySlugRaw.trim().toLowerCase();
            let isMatch = false;
            if (cleanClientId.length > 0) {
              if (entryClientId === cleanClientId) {
                isMatch = true;
              } else if (entryClientId.length === 0 && cleanSlug.length > 0 && entrySlug === cleanSlug) {
                isMatch = true;
              }
            } else if (cleanSlug.length > 0) {
              if (
                entrySlug === cleanSlug ||
                entryClientId === cleanSlug ||
                entryClientId === `qid_app_${cleanSlug}`
              ) {
                isMatch = true;
              }
            }
            if (isMatch) {
              matchedInApps = true;
              const rawEnabled = entry['enabled'];
              appEnabled = rawEnabled === true || rawEnabled === undefined;
              break;
            }
          }
        } else {
          for (let i = 0; i < appsList.length; i++) {
            const entry = asJsonRecord(appsList[i]);
            if (entry && (entry['enabled'] === true || entry['enabled'] === undefined)) {
              matchedInApps = true;
              appEnabled = true;
              break;
            }
          }
        }
      }

      if (!matchedInApps && hasEnabledApps) {
        const list = rawEnabledApps as Object[];
        if (cleanSlug.length > 0 || cleanClientId.length > 0) {
          for (let i = 0; i < list.length; i++) {
            const val = String(list[i] || '').trim().toLowerCase();
            if (val.length === 0) {
              continue;
            }
            if (
              (cleanSlug.length > 0 && val === cleanSlug) ||
              (cleanClientId.length > 0 && val === cleanClientId)
            ) {
              appEnabled = true;
              break;
            }
          }
        } else {
          appEnabled = list.length > 0;
        }
      }
    } else {
      appEnabled = devices.length > 0;
    }

    return {
      ok: devices.length > 0 && appEnabled,
      statusCode: 200,
      deviceCount: devices.length,
      appEnabled: appEnabled,
      message: devices.length > 0
        ? (appEnabled
          ? `Q Push connected (${devices.length} device${devices.length === 1 ? '' : 's'})`
          : 'Q Push notifications are disabled for this app in Q Push')
        : 'No HarmonyOS device registered on Q Push for this QID account',
    };
  }
  if (statusCode === 404) {
    return {
      ok: false,
      statusCode: 404,
      deviceCount: 0,
      appEnabled: false,
      message: 'No Q Push registration found for this QID account',
    };
  }
  if (statusCode === 401 || statusCode === 403) {
    return {
      ok: false,
      statusCode: statusCode,
      deviceCount: 0,
      appEnabled: false,
      message: 'QID session expired or unauthorized for Q Push',
    };
  }
  return {
    ok: false,
    statusCode: statusCode,
    deviceCount: 0,
    appEnabled: false,
    message: statusCode > 0 ? `Q Push status check failed (HTTP ${statusCode})` : 'Unable to reach Q Push service',
  };
}

/**
 * Probes the QID issuer to verify whether `primaryClientId` is registered, caching the result in memory.
 * Only falls back to `fallbackClientId` on explicit `invalid_client` or HTTP 400/401/404 responses
 * (never on transient 5xx, 429, or network outages).
 */
export async function resolveWorkingClientId(
  primaryClientId: string,
  fallbackClientId?: string,
  issuer: string = QID_DEFAULT_ISSUER
): Promise<string> {
  const cleanPrimary = (primaryClientId || '').trim();
  const cleanFallback = (fallbackClientId || '').trim();
  if (!cleanPrimary) {
    throw new Error('primaryClientId must not be empty');
  }
  if (!cleanFallback || cleanFallback === cleanPrimary) {
    return cleanPrimary;
  }
  const cleanIssuer = (issuer || QID_DEFAULT_ISSUER).trim().replace(/\/+$/, '');
  if (!isValidPublicHttpsUrl(cleanIssuer)) {
    throw new Error('QID issuer must be a valid public HTTPS URL');
  }

  const cacheKey = `${cleanIssuer}|${cleanPrimary}|${cleanFallback}`;
  const cached = resolvedClientIdCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const payload: ProbeStartBody = {
    client_id: cleanPrimary,
    scope: QID_DEFAULT_SCOPE,
    code_challenge: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    code_challenge_method: 'S256',
    claim_challenge: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
  };
  try {
    const resp = await QHttpPool.requestText(`${cleanIssuer}/qid/v1/native/login/start`, {
      pool: 'qid_auth',
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: JSON.stringify(payload),
      connectTimeoutMs: 5000,
      readTimeoutMs: 5000,
    });
    if (resp.status >= 200 && resp.status < 300) {
      resolvedClientIdCache.set(cacheKey, cleanPrimary);
      return cleanPrimary;
    }
    let errCode = '';
    try {
      const errObj = JSON.parse(resp.body || '{}') as ProbeErrorJson;
      errCode = (errObj.error || '').trim().toLowerCase();
    } catch (_) {}

    if (errCode === 'invalid_client' || resp.status === 400 || resp.status === 401 || resp.status === 404) {
      resolvedClientIdCache.set(cacheKey, cleanFallback);
      return cleanFallback;
    }
  } catch (_) {
    // Transient network error: do not switch away from primary or poison cache
  }
  return cleanPrimary;
}

/**
 * Discovers all QID Cloud Vault servers structured for `appSlug`, prioritizing servers where `appSlug`
 * is already deployed and optionally decrypting app bridge tokens.
 */
export async function discoverCloudServers(
  appSlug: string,
  options?: QidDiscoverCloudOptions
): Promise<QidDiscoveredCloud[]> {
  const cleanSlug = (appSlug || '').trim().toLowerCase().replace(/^\/+|\/+$/g, '');
  if (!cleanSlug) {
    return [];
  }
  const bearerOverride = options && options.bearerToken ? options.bearerToken.trim() : '';
  if (!bearerOverride && !QidSdk.isSignedIn()) {
    return [];
  }
  if (options && options.issuer && options.issuer.trim().length > 0) {
    QidCloudVault.setIssuer(options.issuer.trim());
  }
  const decryptTokens = options?.decryptTokens === true;
  const rawServers = await QidCloudVault.listServers(bearerOverride || undefined);
  const sorted = sortServersForApp(rawServers, cleanSlug);
  const results: QidDiscoveredCloud[] = [];

  for (let i = 0; i < sorted.length; i++) {
    const server = sorted[i];
    const appInfo = matchDeployedAppEndpoint(server, cleanSlug);
    let endpointUrl = appInfo && appInfo.endpointUrl ? appInfo.endpointUrl.trim() : '';
    if (!endpointUrl && server.domain) {
      endpointUrl = QidCloudVault.buildSharedAppUrl(server.domain, cleanSlug);
    }
    let token = '';
    if (decryptTokens && (appInfo !== null || i === 0)) {
      try {
        const creds: QidCloudServerCredentials = await QidCloudVault.decryptServer(
          server.id,
          bearerOverride || undefined
        );
        if (creds.appTokens) {
          token = creds.appTokens[cleanSlug] || '';
        }
      } catch (_) {}
    }
    const slugs = server.deployedApps ? Object.keys(server.deployedApps) : [];
    results.push({
      serverId: server.id,
      name: server.name || server.domain || server.sshHost,
      domain: server.domain,
      sshHost: server.sshHost,
      sshPort: server.sshPort > 0 ? server.sshPort : 22,
      sshUsername: server.sshUsername || 'root',
      hasSshCreds: Boolean(server.hasPassword || server.hasPrivateKey),
      deployedAppSlugs: slugs,
      endpointUrl: endpointUrl,
      token: token,
      hasVaultEntry: appInfo !== null,
      version: appInfo ? appInfo.version : '',
      port: appInfo ? appInfo.port : 0,
      server: server,
    });
  }
  return results;
}

/**
 * Queries Q Push (`GET https://push.qabc.net/api/v1/qid/me`) to check registered HarmonyOS devices
 * and push readiness for the given app and bearer token.
 */
export async function checkQPushStatus(
  appSlug: string,
  bearerToken?: string,
  qpushBaseUrl: string = QID_DEFAULT_QPUSH_BASE,
  clientId?: string
): Promise<QPushDeviceStatus> {
  const cleanBase = (qpushBaseUrl || QID_DEFAULT_QPUSH_BASE).trim().replace(/\/+$/, '');
  if (!isValidPublicHttpsUrl(cleanBase)) {
    throw new Error('qpushBaseUrl must be a valid public HTTPS URL');
  }

  const cleanBearer = (bearerToken || '').trim();
  let effectiveBearer = cleanBearer;
  if (!effectiveBearer) {
    const sess = QidSdk.getSession();
    if (
      sess &&
      sess.idToken &&
      sess.idToken.length > 0 &&
      Date.now() < sess.expiresAtMs - 30_000 &&
      QidSdk.isIdTokenFresh(sess.idToken)
    ) {
      effectiveBearer = sess.idToken;
    } else {
      const access = (await QidSdk.getBearerToken()) || '';
      const refreshedSess = QidSdk.getSession();
      if (
        refreshedSess &&
        refreshedSess.idToken &&
        refreshedSess.idToken.length > 0 &&
        Date.now() < refreshedSess.expiresAtMs - 30_000 &&
        QidSdk.isIdTokenFresh(refreshedSess.idToken)
      ) {
        effectiveBearer = refreshedSess.idToken;
      } else {
        effectiveBearer = access;
      }
    }
  }
  if (!effectiveBearer) {
    return {
      ok: false,
      statusCode: 401,
      deviceCount: 0,
      appEnabled: false,
      message: 'QID sign-in required before checking Q Push status',
    };
  }
  const cleanSlug = (appSlug || 'qapp').trim();
  const uaApp = cleanSlug.length > 0 ? cleanSlug : 'QApp';
  try {
    const resp = await QHttpPool.requestText(`${cleanBase}/api/v1/qid/me`, {
      pool: 'qpush',
      method: 'GET',
      headers: {
        'Authorization': `Bearer ${effectiveBearer}`,
        'Accept': 'application/json',
        'User-Agent': `${uaApp}/1.0 (HarmonyOS)`,
      },
      connectTimeoutMs: 10000,
      readTimeoutMs: 12000,
    });
    return parseQPushStatusResponse(resp.status, resp.body, cleanSlug, clientId);
  } catch (_) {
    return {
      ok: false,
      statusCode: 0,
      deviceCount: 0,
      appEnabled: false,
      message: 'Unable to reach Q Push service',
    };
  }
}

/**
 * Parameterized per-app QID session controller that replaces app-specific `*QidService.ets` boilerplate.
 */
export class QidAppSessionHelper {
  private readonly config: QidAppSessionConfig;
  private readonly issuer: string;
  private readonly qpushBaseUrl: string;
  private readonly scope: string;
  private appCtx: common.Context | null = null;
  private activeClientId: string;
  private initialized: boolean = false;
  private initPromise: Promise<void> | null = null;
  private activePollHandle: QidNativePollHandle | null = null;

  constructor(config: QidAppSessionConfig) {
    if (!config.appSlug || !config.appSlug.trim()) {
      throw new Error('QidAppSessionConfig.appSlug must not be empty');
    }
    if (!config.primaryClientId || !config.primaryClientId.trim()) {
      throw new Error('QidAppSessionConfig.primaryClientId must not be empty');
    }
    if (!config.redirectScheme || !config.redirectScheme.trim()) {
      throw new Error('QidAppSessionConfig.redirectScheme must not be empty');
    }
    const cleanIssuer = (config.issuer || QID_DEFAULT_ISSUER).trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(cleanIssuer)) {
      throw new Error('QidAppSessionConfig.issuer must be a valid public HTTPS URL');
    }
    const cleanQPush = (config.qpushBaseUrl || QID_DEFAULT_QPUSH_BASE).trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(cleanQPush)) {
      throw new Error('QidAppSessionConfig.qpushBaseUrl must be a valid public HTTPS URL');
    }
    this.config = config;
    this.issuer = cleanIssuer;
    this.qpushBaseUrl = cleanQPush;
    this.scope = (config.scope || QID_DEFAULT_SCOPE).trim() || QID_DEFAULT_SCOPE;
    this.activeClientId = config.primaryClientId.trim();
  }

  getActiveClientId(): string {
    return this.activeClientId;
  }

  isInitialized(): boolean {
    return this.initialized;
  }

  getRedirectUriForClient(clientId: string): string {
    const cleanClient = (clientId || '').trim();
    const fallbackId = (this.config.fallbackClientId || '').trim();
    if (fallbackId.length > 0 && cleanClient === fallbackId) {
      if (this.config.fallbackRedirectScheme && this.config.fallbackRedirectScheme.trim().length > 0) {
        return buildAppRedirectUri(this.config.fallbackRedirectScheme, this.config.redirectPath);
      }
      if (fallbackId === 'qid_app_qpush') {
        return buildAppRedirectUri('qpush', this.config.redirectPath);
      }
    }
    return buildAppRedirectUri(this.config.redirectScheme, this.config.redirectPath);
  }

  async whenReady(): Promise<void> {
    if (this.initialized) {
      return;
    }
    if (this.initPromise) {
      try {
        await this.initPromise;
      } catch (_) {}
    }
  }

  async init(context: common.Context): Promise<void> {
    this.appCtx = context.getApplicationContext();
    if (this.initialized) {
      return;
    }
    if (this.initPromise) {
      return await this.initPromise;
    }
    const run = this.runInit();
    this.initPromise = run;
    try {
      await run;
    } finally {
      if (this.initPromise === run) {
        this.initPromise = null;
      }
    }
  }

  private async runInit(): Promise<void> {
    const explicitSaved = this.config.readSavedClientId ? (this.config.readSavedClientId() || '').trim() : '';
    const savedClient = explicitSaved.length > 0
      ? explicitSaved
      : (this.appCtx ? await QidSdk.peekSavedClientId(this.appCtx) : '');
    const isLegacy = isLegacyClientId(savedClient, this.config.legacyClientIds);
    const primaryClient = this.config.primaryClientId.trim();

    if (isLegacy) {
      // Initialize with savedClient first so /oauth2/revoke receives the matching legacy client_id,
      // then re-initialize cleanly with primaryClientId.
      await QidSdk.init(this.appCtx!, {
        issuer: this.issuer,
        clientId: savedClient,
        redirectUri: this.getRedirectUriForClient(savedClient),
        scope: this.scope,
        preferQmartBroker: this.config.preferQmartBroker !== false,
      });
      try {
        await QidSdk.signOut();
      } catch (_) {}
      this.activeClientId = primaryClient;
      await QidSdk.init(this.appCtx!, {
        issuer: this.issuer,
        clientId: primaryClient,
        redirectUri: this.getRedirectUriForClient(primaryClient),
        scope: this.scope,
        preferQmartBroker: this.config.preferQmartBroker !== false,
      });
      QidCloudVault.setIssuer(this.issuer);
      this.initialized = true;
      if (this.config.clearProfileSnapshot) {
        await this.config.clearProfileSnapshot();
      }
      return;
    }

    const effectiveClient = savedClient.length > 0 ? savedClient : primaryClient;
    this.activeClientId = effectiveClient;

    await QidSdk.init(this.appCtx!, {
      issuer: this.issuer,
      clientId: effectiveClient,
      redirectUri: this.getRedirectUriForClient(effectiveClient),
      scope: this.scope,
      preferQmartBroker: this.config.preferQmartBroker !== false,
    });
    QidCloudVault.setIssuer(this.issuer);
    this.initialized = true;
    await this.syncSessionSnapshot();
  }

  isQmartInstalled(): boolean {
    return QidSdk.isQmartBrokerAvailable();
  }

  async resolveWorkingClientId(): Promise<string> {
    return await resolveWorkingClientId(
      this.config.primaryClientId,
      this.config.fallbackClientId,
      this.issuer
    );
  }

  getProfile(fallback?: QidProfileFallback): QidProfileSnapshot {
    return extractProfileSnapshot(QidSdk.getSession(), this.activeClientId, fallback, this.issuer);
  }

  async getBearerToken(forceRefresh: boolean = false): Promise<string | null> {
    try {
      return await QidSdk.getBearerToken(forceRefresh);
    } catch (_) {
      return null;
    }
  }

  async getValidQPushBearer(): Promise<string> {
    const access = await this.getBearerToken();
    const sess = QidSdk.getSession();
    if (
      sess &&
      sess.idToken &&
      sess.idToken.length > 0 &&
      Date.now() < sess.expiresAtMs - 30_000 &&
      QidSdk.isIdTokenFresh(sess.idToken)
    ) {
      return sess.idToken;
    }
    return access || '';
  }

  /**
   * Validates the current session and saves a UI-safe profile snapshot (zero raw tokens).
   * Re-reads `QidSdk.getSession()` AFTER `getBearerToken()` so a failed/cleared refresh never
   * persists a stale `signedIn: true` snapshot.
   */
  async syncSessionSnapshot(): Promise<QidProfileSnapshot | null> {
    const before = QidSdk.getSession();
    if (!before || !before.accessToken) {
      return null;
    }
    const freshToken = await this.getBearerToken();
    const latest = QidSdk.getSession();
    if (!freshToken || !latest || !latest.accessToken) {
      if (!latest && this.config.clearProfileSnapshot) {
        await this.config.clearProfileSnapshot();
      }
      return null;
    }
    const snap = extractProfileSnapshot(latest, this.activeClientId, undefined, this.issuer);
    if (this.config.saveProfileSnapshot) {
      await this.config.saveProfileSnapshot(snap);
    }
    return snap;
  }

  async startSignIn(uiContext: common.UIAbilityContext): Promise<QidSignInResult> {
    const clientId = await this.resolveWorkingClientId();
    this.activeClientId = clientId;
    await QidSdk.init(uiContext, {
      issuer: this.issuer,
      clientId: clientId,
      redirectUri: this.getRedirectUriForClient(clientId),
      scope: this.scope,
      preferQmartBroker: this.config.preferQmartBroker !== false,
    });
    QidCloudVault.setIssuer(this.issuer);
    this.initialized = true;

    const result = await QidSdk.signIn(uiContext);
    if (result.session) {
      this.activePollHandle = null;
      await this.syncSessionSnapshot();
    } else if (result.pollHandle) {
      this.activePollHandle = result.pollHandle;
    }
    return result;
  }

  getActivePollHandle(): QidNativePollHandle | null {
    return this.activePollHandle;
  }

  cancelPendingPoll(): void {
    this.activePollHandle = null;
  }

  async pollPendingLoginOnce(): Promise<QidSession | null> {
    const handle = this.activePollHandle;
    if (!handle) {
      return null;
    }
    const sess = await QidSdk.pollNativeLoginOnce(handle);
    if (sess) {
      this.activePollHandle = null;
      await this.syncSessionSnapshot();
    }
    return sess;
  }

  async signOut(): Promise<void> {
    this.activePollHandle = null;
    try {
      await QidSdk.signOut();
    } catch (_) {}
    if (this.config.clearProfileSnapshot) {
      await this.config.clearProfileSnapshot();
    }
  }

  async listVaultServers(bearerToken?: string): Promise<QidCloudServerSummary[]> {
    if (!bearerToken && !QidSdk.isSignedIn()) {
      return [];
    }
    QidCloudVault.setIssuer(this.issuer);
    try {
      const list = await QidCloudVault.listServers(bearerToken);
      return sortServersForApp(list, this.config.appSlug);
    } catch (_) {
      return [];
    }
  }

  async saveServerToVault(
    input: QidCloudServerSaveInput,
    bearerToken?: string
  ): Promise<QidCloudServerSummary | null> {
    if (!bearerToken && !QidSdk.isSignedIn()) {
      return null;
    }
    QidCloudVault.setIssuer(this.issuer);
    try {
      return await QidCloudVault.saveServer(input, bearerToken);
    } catch (_) {
      return null;
    }
  }

  async discoverCloudServers(
    appSlug?: string,
    options?: QidDiscoverCloudOptions
  ): Promise<QidDiscoveredCloud[]> {
    const slug = (appSlug || this.config.appSlug).trim();
    const mergedOpts: QidDiscoverCloudOptions = {
      decryptTokens: options?.decryptTokens === true,
      bearerToken: options?.bearerToken,
      issuer: options?.issuer || this.issuer,
    };
    return await discoverCloudServers(slug, mergedOpts);
  }

  async discoverPrimaryCloudServer(
    appSlug?: string,
    options?: QidDiscoverCloudOptions
  ): Promise<QidDiscoveredCloud | null> {
    const list = await this.discoverCloudServers(appSlug, {
      decryptTokens: options?.decryptTokens !== false,
      bearerToken: options?.bearerToken,
      issuer: options?.issuer || this.issuer,
    });
    if (list.length === 0) {
      return null;
    }
    for (let i = 0; i < list.length; i++) {
      if (list[i].endpointUrl && list[i].token.length >= 16) {
        return list[i];
      }
    }
    return list[0];
  }

  async checkQPushStatus(appSlug?: string, bearerToken?: string, clientId?: string): Promise<QPushDeviceStatus> {
    const slug = (appSlug || this.config.appSlug).trim();
    const effectiveBearer = bearerToken && bearerToken.trim().length > 0
      ? bearerToken.trim()
      : await this.getValidQPushBearer();
    const effectiveClientId = (clientId || this.activeClientId || this.config.primaryClientId || '').trim();
    return await checkQPushStatus(slug, effectiveBearer, this.qpushBaseUrl, effectiveClientId);
  }
}
