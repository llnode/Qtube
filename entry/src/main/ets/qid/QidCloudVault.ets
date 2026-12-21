import { http } from '@kit.NetworkKit';
import { QidSdk } from './QidSdk';
import { tr, trf } from '../i18n/UiLanguage';

export const QID_CLOUD_VAULT_DEFAULT_ISSUER = 'https://account.qabc.net';

export interface QidDeployedAppInfo {
  appSlug: string;
  pathPrefix: string;
  endpointUrl: string;
  legacyRootUrl: string;
  version: string;
  port: number;
  status: string;
  deployedAt: string;
  hasToken: boolean;
}

export interface QidCloudServerSummary {
  id: string;
  name: string;
  domain: string;
  sshHost: string;
  sshPort: number;
  sshUsername: string;
  authType: string;
  hasPassword: boolean;
  hasPrivateKey: boolean;
  hubClientId: string;
  hubOwnerSub: string;
  hubUrl: string;
  isDefault: boolean;
  legacyCompatUntil: string;
  deployedApps: Record<string, QidDeployedAppInfo>;
  createdAt: string;
  updatedAt: string;
}

export interface QidCloudHubOidc {
  issuer: string;
  clientId: string;
  ownerSub: string;
  redirectUri: string;
}

export interface QidCloudServerCredentials {
  server: QidCloudServerSummary;
  sshHost: string;
  sshPort: number;
  sshUsername: string;
  sshPassword: string;
  sshPrivateKey: string;
  hubAdminSecret: string;
  appTokens: Record<string, string>;
  hubOidc: QidCloudHubOidc | null;
}

export interface QidCloudServerSaveInput {
  id?: string;
  name?: string;
  domain?: string;
  sshHost: string;
  sshPort?: number;
  sshUsername?: string;
  sshPassword?: string;
  sshPrivateKey?: string;
  isDefault?: boolean;
  upsertByDomain?: boolean;
}

export interface QidDeployedAppReport {
  pathPrefix?: string;
  endpointUrl?: string;
  legacyRootUrl?: string;
  version?: string;
  port?: number;
  status?: string;
  bridgeToken?: string;
  legacyCompatUntil?: string;
}

interface RawDeployedApp {
  app_slug?: string;
  path_prefix?: string;
  endpoint_url?: string;
  legacy_root_url?: string;
  version?: string;
  port?: number;
  status?: string;
  deployed_at?: string;
  has_token?: boolean;
}

interface RawServer {
  id?: string;
  name?: string;
  domain?: string;
  ssh_host?: string;
  ssh_port?: number;
  ssh_username?: string;
  auth_type?: string;
  has_password?: boolean;
  has_private_key?: boolean;
  hub_client_id?: string;
  hub_owner_sub?: string;
  hub_url?: string;
  is_default?: boolean;
  legacy_compat_until?: string;
  deployed_apps?: Record<string, RawDeployedApp>;
  created_at?: string;
  updated_at?: string;
}

interface RawListResponse {
  servers?: RawServer[];
}

interface RawSaveResponse {
  server?: RawServer;
}

interface RawCredentialsPayload {
  ssh_host?: string;
  ssh_port?: number;
  ssh_username?: string;
  ssh_password?: string;
  ssh_private_key?: string;
  hub_admin_secret?: string;
  app_tokens?: Record<string, string>;
}

interface RawHubOidcPayload {
  issuer?: string;
  client_id?: string;
  owner_sub?: string;
  redirect_uri?: string;
}

interface RawDecryptResponse {
  server?: RawServer;
  credentials?: RawCredentialsPayload;
  hub_oidc?: RawHubOidcPayload | null;
}

interface RawErrorPayload {
  error?: string;
  description?: string;
  error_description?: string;
}

function mapServer(raw: RawServer | undefined): QidCloudServerSummary {
  const r: RawServer = raw || {};
  const appsOut: Record<string, QidDeployedAppInfo> = {};
  if (r.deployed_apps) {
    const keys = Object.keys(r.deployed_apps);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      const item = r.deployed_apps[k];
      if (!item) continue;
      appsOut[k] = {
        appSlug: item.app_slug || k,
        pathPrefix: item.path_prefix || `/${k}`,
        endpointUrl: item.endpoint_url || '',
        legacyRootUrl: item.legacy_root_url || '',
        version: item.version || '',
        port: typeof item.port === 'number' ? item.port : 0,
        status: item.status || 'active',
        deployedAt: item.deployed_at || '',
        hasToken: Boolean(item.has_token),
      };
    }
  }
  return {
    id: r.id || '',
    name: r.name || r.domain || r.ssh_host || '',
    domain: r.domain || '',
    sshHost: r.ssh_host || '',
    sshPort: typeof r.ssh_port === 'number' && r.ssh_port > 0 ? r.ssh_port : 22,
    sshUsername: r.ssh_username || 'root',
    authType: r.auth_type || 'password',
    hasPassword: Boolean(r.has_password),
    hasPrivateKey: Boolean(r.has_private_key),
    hubClientId: r.hub_client_id || '',
    hubOwnerSub: r.hub_owner_sub || '',
    hubUrl: r.hub_url || '',
    isDefault: Boolean(r.is_default),
    legacyCompatUntil: r.legacy_compat_until || '',
    deployedApps: appsOut,
    createdAt: r.created_at || '',
    updatedAt: r.updated_at || '',
  };
}

function extractApiError(bodyText: string, fallback: string): string {
  try {
    const parsed = JSON.parse(bodyText) as RawErrorPayload;
    if (parsed.description && parsed.description.trim().length > 0) return parsed.description.trim();
    if (parsed.error_description && parsed.error_description.trim().length > 0) return parsed.error_description.trim();
    if (parsed.error && parsed.error.trim().length > 0) return parsed.error.trim();
  } catch (_) {}
  return fallback;
}

/**
 * QID Encrypted Cloud Server Vault Helper for Q-Series HarmonyOS Apps.
 *
 * Allows first-party Q Studio apps (Qwitter, Qtube, Qly, Qodex, etc.) to:
 * - Store user VPS credentials once in QID (encrypted at rest via AES-256-GCM)
 * - Share a single domain across apps (`https://domain.com/qwitter/`, `/qtube/`, `/qly/`)
 * - Retrieve owner-locked QID OIDC credentials for the user's `https://domain.com/` Web Admin Console
 * - Report deployed app endpoints & encrypted bridge tokens for cross-device / cross-app discovery
 */
export class QidCloudVault {
  private static issuerBase: string = QID_CLOUD_VAULT_DEFAULT_ISSUER;

  static setIssuer(issuerUrl: string): void {
    const clean = issuerUrl.trim().replace(/\/+$/, '');
    if (clean.length > 0) {
      QidCloudVault.issuerBase = clean;
    }
  }

  static getIssuer(): string {
    return QidCloudVault.issuerBase;
  }

  static normalizeDomain(rawDomain: string): string {
    let d = rawDomain.trim().toLowerCase();
    d = d.replace(/^https?:\/\//, '');
    const slashIdx = d.indexOf('/');
    if (slashIdx >= 0) d = d.slice(0, slashIdx);
    const colonIdx = d.indexOf(':');
    if (colonIdx >= 0) d = d.slice(0, colonIdx);
    return d.replace(/\.+$/, '');
  }

  static buildSharedAppUrl(domain: string, appSlug: string): string {
    const cleanDomain = QidCloudVault.normalizeDomain(domain);
    const cleanSlug = appSlug.trim().toLowerCase().replace(/^\/+|\/+$/g, '');
    if (cleanDomain.length === 0 || cleanSlug.length === 0) return '';
    return `https://${cleanDomain}/${cleanSlug}`;
  }

  private static async resolveBearer(bearerToken?: string): Promise<string> {
    if (bearerToken && bearerToken.trim().length > 0) {
      return bearerToken.trim();
    }
    const tok = await QidSdk.getBearerToken();
    if (!tok) {
      throw new Error(tr('请先登录 QID 账号后再访问加密服务器配置'));
    }
    return tok;
  }

  private static async requestJson<T>(
    method: http.RequestMethod,
    path: string,
    token: string,
    bodyJson: string | null
  ): Promise<T> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'Authorization': `Bearer ${token}`,
      };
      let extraData: string | undefined = undefined;
      if (bodyJson !== null) {
        headers['Content-Type'] = 'application/json';
        extraData = bodyJson;
      }
      const res = await req.request(`${QidCloudVault.issuerBase}${path}`, {
        method,
        header: headers,
        extraData,
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING,
      });
      const text = typeof res.result === 'string' ? res.result : '';
      if (res.responseCode < 200 || res.responseCode >= 300) {
        throw new Error(extractApiError(text, trf('QID Cloud Vault 请求失败 (HTTP {0})', [res.responseCode.toString()])));
      }
      return JSON.parse(text.length > 0 ? text : '{}') as T;
    } finally {
      req.destroy();
    }
  }

  static async listServers(bearerToken?: string): Promise<QidCloudServerSummary[]> {
    const token = await QidCloudVault.resolveBearer(bearerToken);
    const res = await QidCloudVault.requestJson<RawListResponse>(
      http.RequestMethod.GET,
      '/qid/v1/cloud-servers',
      token,
      null
    );
    const rawList = res.servers || [];
    const out: QidCloudServerSummary[] = [];
    for (let i = 0; i < rawList.length; i++) {
      out.push(mapServer(rawList[i]));
    }
    return out;
  }

  static async getDefaultServer(bearerToken?: string): Promise<QidCloudServerSummary | null> {
    const list = await QidCloudVault.listServers(bearerToken);
    if (list.length === 0) return null;
    for (let i = 0; i < list.length; i++) {
      if (list[i].isDefault) return list[i];
    }
    return list[0];
  }

  static async saveServer(
    input: QidCloudServerSaveInput,
    bearerToken?: string
  ): Promise<QidCloudServerSummary> {
    const token = await QidCloudVault.resolveBearer(bearerToken);
    const payload: Record<string, string | number | boolean> = {
      'ssh_host': input.sshHost.trim(),
      'ssh_port': typeof input.sshPort === 'number' && input.sshPort > 0 ? input.sshPort : 22,
      'ssh_username': (input.sshUsername || 'root').trim(),
      'upsert_by_domain': input.upsertByDomain !== false,
    };
    if (input.id && input.id.trim().length > 0) payload['id'] = input.id.trim();
    if (input.name !== undefined) payload['name'] = input.name.trim();
    if (input.domain !== undefined) payload['domain'] = QidCloudVault.normalizeDomain(input.domain);
    if (input.sshPassword !== undefined) payload['ssh_password'] = input.sshPassword;
    if (input.sshPrivateKey !== undefined) payload['ssh_private_key'] = input.sshPrivateKey;
    if (input.isDefault !== undefined) payload['is_default'] = input.isDefault;

    const res = await QidCloudVault.requestJson<RawSaveResponse>(
      http.RequestMethod.POST,
      '/qid/v1/cloud-servers',
      token,
      JSON.stringify(payload)
    );
    return mapServer(res.server);
  }

  static async decryptServer(
    serverId: string,
    bearerToken?: string
  ): Promise<QidCloudServerCredentials> {
    const token = await QidCloudVault.resolveBearer(bearerToken);
    const res = await QidCloudVault.requestJson<RawDecryptResponse>(
      http.RequestMethod.POST,
      `/qid/v1/cloud-servers/${encodeURIComponent(serverId)}/decrypt`,
      token,
      '{}'
    );
    const creds: RawCredentialsPayload = res.credentials || {};
    const appTokensOut: Record<string, string> = {};
    if (creds.app_tokens) {
      const keys = Object.keys(creds.app_tokens);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = creds.app_tokens[k];
        if (typeof v === 'string') appTokensOut[k] = v;
      }
    }
    let hubOidc: QidCloudHubOidc | null = null;
    if (res.hub_oidc && res.hub_oidc.client_id && res.hub_oidc.owner_sub) {
      hubOidc = {
        issuer: res.hub_oidc.issuer || QidCloudVault.issuerBase,
        clientId: res.hub_oidc.client_id,
        ownerSub: res.hub_oidc.owner_sub,
        redirectUri: res.hub_oidc.redirect_uri || '',
      };
    }
    return {
      server: mapServer(res.server),
      sshHost: creds.ssh_host || '',
      sshPort: typeof creds.ssh_port === 'number' && creds.ssh_port > 0 ? creds.ssh_port : 22,
      sshUsername: creds.ssh_username || 'root',
      sshPassword: creds.ssh_password || '',
      sshPrivateKey: creds.ssh_private_key || '',
      hubAdminSecret: creds.hub_admin_secret || '',
      appTokens: appTokensOut,
      hubOidc,
    };
  }

  static async reportDeployedApp(
    serverId: string,
    appSlug: string,
    report: QidDeployedAppReport,
    bearerToken?: string
  ): Promise<QidCloudServerSummary> {
    const token = await QidCloudVault.resolveBearer(bearerToken);
    const cleanSlug = appSlug.trim().toLowerCase();
    const payload: Record<string, string | number | boolean> = {};
    if (report.pathPrefix !== undefined) payload['path_prefix'] = report.pathPrefix;
    if (report.endpointUrl !== undefined) payload['endpoint_url'] = report.endpointUrl;
    if (report.legacyRootUrl !== undefined) payload['legacy_root_url'] = report.legacyRootUrl;
    if (report.version !== undefined) payload['version'] = report.version;
    if (report.port !== undefined) payload['port'] = report.port;
    if (report.status !== undefined) payload['status'] = report.status;
    if (report.bridgeToken !== undefined) payload['bridge_token'] = report.bridgeToken;
    if (report.legacyCompatUntil !== undefined) payload['legacy_compat_until'] = report.legacyCompatUntil;

    const res = await QidCloudVault.requestJson<RawSaveResponse>(
      http.RequestMethod.POST,
      `/qid/v1/cloud-servers/${encodeURIComponent(serverId)}/apps/${encodeURIComponent(cleanSlug)}`,
      token,
      JSON.stringify(payload)
    );
    return mapServer(res.server);
  }

  static async deleteServer(serverId: string, bearerToken?: string): Promise<void> {
    const token = await QidCloudVault.resolveBearer(bearerToken);
    await QidCloudVault.requestJson<Record<string, Object>>(
      http.RequestMethod.DELETE,
      `/qid/v1/cloud-servers/${encodeURIComponent(serverId)}`,
      token,
      null
    );
  }
}
