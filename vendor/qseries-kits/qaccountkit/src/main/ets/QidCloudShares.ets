import { http } from '@kit.NetworkKit';
import { isValidPublicHttpsUrl } from '@qseries/qnetworkkit';
import { QidSdk } from './QidSdk';
import { openCloudShareEnvelopeJson } from './QidShareCrypto';

export const QID_CLOUD_SHARES_DEFAULT_ISSUER: string = 'https://account.qabc.net';

export interface QidShareKeyPair {
  alg: string;
  keyVersion: number;
  privateSeedB64Url: string;
  publicKeyB64Url: string;
}

export interface QidCloudShareEnvelope {
  version: number;
  alg: string;
  granteeKeyVersion: number;
  ephemeralPubB64Url: string;
  ivB64Url: string;
  tagB64Url: string;
  ciphertextB64Url: string;
}

export interface QidIncomingCloudShare {
  id: string;
  ownerUserId: string;
  ownerName: string;
  ownerAvatarUrl: string;
  granteeUserId: string;
  appSlug: string;
  label: string;
  status: string;
  expiresAt: string;
  createdAt: string;
  envelope: QidCloudShareEnvelope | null;
}

export interface QidDecryptedCloudShare {
  grantId: string;
  appSlug: string;
  endpointUrl: string;
  guestToken: string;
  tenantId: string;
  ownerName: string;
  maxAccounts: number;
  allowCloudLogin: boolean;
  issuedAt: number;
  expiresAt: number;
}

interface RawErrorPayload {
  error?: string;
  description?: string;
  error_description?: string;
}

interface RawShareKeyResp {
  alg?: string;
  key_version?: number;
  private_seed_b64url?: string;
  public_key_b64url?: string;
}

interface RawEnvelope {
  version?: number;
  alg?: string;
  grantee_key_version?: number;
  ephemeral_pub_b64url?: string;
  iv_b64url?: string;
  tag_b64url?: string;
  ciphertext_b64url?: string;
}

interface RawIncomingShare {
  id?: string;
  owner_user_id?: string;
  owner_name?: string;
  owner_avatar_url?: string;
  grantee_user_id?: string;
  app_slug?: string;
  label?: string;
  status?: string;
  expires_at?: string;
  created_at?: string;
  envelope?: RawEnvelope;
}

interface RawIncomingListResp {
  shares?: RawIncomingShare[];
}

interface RawDecryptedPerms {
  max_accounts?: number;
  allow_cloud_login?: boolean;
}

interface RawDecryptedPayload {
  grant_id?: string;
  app_slug?: string;
  endpoint_url?: string;
  guest_token?: string;
  tenant_id?: string;
  owner_name?: string;
  permissions?: RawDecryptedPerms;
  issued_at?: number;
  expires_at?: number | null;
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
 * QID E2EE qCloud Service Sharing Helper for First-Party Q Studio HarmonyOS Apps.
 */
export class QidCloudShares {
  private static issuerBase: string = QID_CLOUD_SHARES_DEFAULT_ISSUER;

  static setIssuer(issuerUrl: string): void {
    const clean = issuerUrl.trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(clean)) {
      throw new Error('QidCloudShares issuer must be a valid public HTTPS URL');
    }
    QidCloudShares.issuerBase = clean;
  }

  static getIssuer(): string {
    return QidCloudShares.issuerBase;
  }

  private static async resolveBearer(bearerToken?: string): Promise<string> {
    if (bearerToken && bearerToken.trim().length > 0) return bearerToken.trim();
    const tok = await QidSdk.getBearerToken();
    if (!tok) throw new Error('请先登录 QID 账号');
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
      const res = await req.request(`${QidCloudShares.issuerBase}${path}`, {
        method,
        header: headers,
        extraData,
        connectTimeout: 15000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING,
      });
      const text = typeof res.result === 'string' ? res.result : '';
      if (res.responseCode < 200 || res.responseCode >= 300) {
        throw new Error(extractApiError(text, `HTTP ${res.responseCode}`));
      }
      return JSON.parse(text.length > 0 ? text : '{}') as T;
    } finally {
      req.destroy();
    }
  }

  static async fetchShareKey(bearerToken?: string): Promise<QidShareKeyPair> {
    const token = await QidCloudShares.resolveBearer(bearerToken);
    const raw = await QidCloudShares.requestJson<RawShareKeyResp>(
      http.RequestMethod.POST,
      '/qid/v1/friends/share-key',
      token,
      '{}'
    );
    return {
      alg: raw.alg || 'X25519',
      keyVersion: typeof raw.key_version === 'number' ? raw.key_version : 1,
      privateSeedB64Url: raw.private_seed_b64url || '',
      publicKeyB64Url: raw.public_key_b64url || '',
    };
  }

  static async listIncomingShares(appSlug: string = '', bearerToken?: string): Promise<QidIncomingCloudShare[]> {
    const token = await QidCloudShares.resolveBearer(bearerToken);
    const cleanSlug = appSlug.trim().toLowerCase();
    const qs = cleanSlug.length > 0 ? `?app_slug=${encodeURIComponent(cleanSlug)}` : '';
    const raw = await QidCloudShares.requestJson<RawIncomingListResp>(
      http.RequestMethod.GET,
      `/qid/v1/cloud-shares/incoming${qs}`,
      token,
      null
    );
    const rows = raw.shares || [];
    const out: QidIncomingCloudShare[] = [];
    for (let i = 0; i < rows.length; i++) {
      const s = rows[i];
      let env: QidCloudShareEnvelope | null = null;
      if (s.envelope && s.envelope.ciphertext_b64url) {
        env = {
          version: typeof s.envelope.version === 'number' ? s.envelope.version : 1,
          alg: s.envelope.alg || 'X25519-HKDF-SHA256-AES256GCM',
          granteeKeyVersion: typeof s.envelope.grantee_key_version === 'number' ? s.envelope.grantee_key_version : 1,
          ephemeralPubB64Url: s.envelope.ephemeral_pub_b64url || '',
          ivB64Url: s.envelope.iv_b64url || '',
          tagB64Url: s.envelope.tag_b64url || '',
          ciphertextB64Url: s.envelope.ciphertext_b64url || '',
        };
      }
      out.push({
        id: s.id || '',
        ownerUserId: s.owner_user_id || '',
        ownerName: s.owner_name || '',
        ownerAvatarUrl: s.owner_avatar_url || '',
        granteeUserId: s.grantee_user_id || '',
        appSlug: s.app_slug || '',
        label: s.label || '',
        status: s.status || 'active',
        expiresAt: s.expires_at || '',
        createdAt: s.created_at || '',
        envelope: env,
      });
    }
    return out;
  }

  static async decryptShare(
    share: QidIncomingCloudShare,
    bearerToken?: string
  ): Promise<QidDecryptedCloudShare> {
    if (!share.envelope || !share.envelope.ciphertextB64Url) {
      throw new Error('该分享授权已失效或缺少加密信封');
    }
    const keyPair = await QidCloudShares.fetchShareKey(bearerToken);
    if (!keyPair.privateSeedB64Url) {
      throw new Error('无法获取本地解密密钥');
    }
    if (keyPair.keyVersion !== share.envelope.granteeKeyVersion) {
      throw new Error(
        `share_key_version_mismatch (local=${keyPair.keyVersion}, envelope=${share.envelope.granteeKeyVersion})`
      );
    }
    const plainJson = await openCloudShareEnvelopeJson({
      grantId: share.id,
      ownerUserId: share.ownerUserId,
      granteeUserId: share.granteeUserId,
      appSlug: share.appSlug,
      granteePrivateSeedB64Url: keyPair.privateSeedB64Url,
      granteeKeyVersion: share.envelope.granteeKeyVersion,
      ephemeralPubB64Url: share.envelope.ephemeralPubB64Url,
      ivB64Url: share.envelope.ivB64Url,
      tagB64Url: share.envelope.tagB64Url,
      ciphertextB64Url: share.envelope.ciphertextB64Url,
    });
    const parsed = JSON.parse(plainJson) as RawDecryptedPayload;
    const perms = parsed.permissions;
    return {
      grantId: parsed.grant_id || share.id,
      appSlug: parsed.app_slug || share.appSlug,
      endpointUrl: (parsed.endpoint_url || '').trim(),
      guestToken: (parsed.guest_token || '').trim(),
      tenantId: parsed.tenant_id || '',
      ownerName: parsed.owner_name || share.ownerName || '',
      maxAccounts: perms && typeof perms.max_accounts === 'number' ? perms.max_accounts : 1,
      allowCloudLogin: Boolean(perms && perms.allow_cloud_login),
      issuedAt: typeof parsed.issued_at === 'number' ? parsed.issued_at : 0,
      expiresAt: typeof parsed.expires_at === 'number' ? parsed.expires_at : 0,
    };
  }
}
