import { http } from '@kit.NetworkKit';
import { isValidPublicHttpsUrl } from '@qseries/qnetworkkit';
import { QidSdk } from './QidSdk';

export const QID_FRIENDS_DEFAULT_ISSUER: string = 'https://account.qabc.net';

export interface QidFriendQrInfo {
  qrUrl: string;
  code: string;
  allowEmailInvite: boolean;
  isActive: boolean;
  rotatedAt: string;
}

export interface QidFriendQrInspectResult {
  code: string;
  isSelf: boolean;
  displayName: string;
  avatarUrl: string;
  alreadyFriend: boolean;
  pendingDirection: string;
}

export interface QidFriendRequestItem {
  id: string;
  source: string;
  note: string;
  status: string;
  requesterUserId: string;
  requesterName: string;
  requesterAvatarUrl: string;
  requesterEmailMasked: string;
  recipientUserId: string;
  recipientName: string;
  recipientAvatarUrl: string;
  recipientEmailMasked: string;
  createdAt: string;
  expiresAt: string;
}

export interface QidFriendRequestsResult {
  incoming: QidFriendRequestItem[];
  outgoing: QidFriendRequestItem[];
}

export interface QidFriendSummary {
  userId: string;
  displayName: string;
  avatarUrl: string;
  emailMasked: string;
  alias: string;
  shareKeyAlg: string;
  sharePublicKey: string;
  shareKeyVersion: number;
  createdAt: string;
}

interface RawErrorPayload {
  error?: string;
  description?: string;
  error_description?: string;
}

interface RawQrResp {
  qr_url?: string;
  code?: string;
  allow_email_invite?: boolean;
  is_active?: boolean;
  rotated_at?: string;
}

interface RawInspectResp {
  code?: string;
  is_self?: boolean;
  display_name?: string;
  avatar_url?: string;
  already_friend?: boolean;
  pending_direction?: string;
}

interface RawReqRow {
  id?: string;
  source?: string;
  note?: string;
  status?: string;
  requester_user_id?: string;
  requester_name?: string;
  requester_avatar_url?: string;
  requester_email_masked?: string;
  recipient_user_id?: string;
  recipient_name?: string;
  recipient_avatar_url?: string;
  recipient_email_masked?: string;
  created_at?: string;
  expires_at?: string;
}

interface RawReqsResp {
  incoming?: RawReqRow[];
  outgoing?: RawReqRow[];
}

interface RawFriendRow {
  user_id?: string;
  display_name?: string;
  avatar_url?: string;
  email_masked?: string;
  alias?: string;
  share_key_alg?: string;
  share_public_key?: string;
  share_key_version?: number;
  created_at?: string;
}

interface RawFriendsResp {
  friends?: RawFriendRow[];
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

function mapRequestRow(r: RawReqRow): QidFriendRequestItem {
  return {
    id: r.id || '',
    source: r.source || 'qr',
    note: r.note || '',
    status: r.status || 'pending',
    requesterUserId: r.requester_user_id || '',
    requesterName: r.requester_name || '',
    requesterAvatarUrl: r.requester_avatar_url || '',
    requesterEmailMasked: r.requester_email_masked || '',
    recipientUserId: r.recipient_user_id || '',
    recipientName: r.recipient_name || '',
    recipientAvatarUrl: r.recipient_avatar_url || '',
    recipientEmailMasked: r.recipient_email_masked || '',
    createdAt: r.created_at || '',
    expiresAt: r.expires_at || '',
  };
}

export class QidFriends {
  private static issuerBase: string = QID_FRIENDS_DEFAULT_ISSUER;

  static setIssuer(issuerUrl: string): void {
    const clean = issuerUrl.trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(clean)) {
      throw new Error('QidFriends issuer must be a valid public HTTPS URL');
    }
    QidFriends.issuerBase = clean;
  }

  static getIssuer(): string {
    return QidFriends.issuerBase;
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
      const res = await req.request(`${QidFriends.issuerBase}${path}`, {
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

  static async getMyQr(bearerToken?: string): Promise<QidFriendQrInfo> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const raw = await QidFriends.requestJson<RawQrResp>(http.RequestMethod.GET, '/qid/v1/friends/qr', token, null);
    return {
      qrUrl: raw.qr_url || '',
      code: raw.code || '',
      allowEmailInvite: raw.allow_email_invite !== false,
      isActive: raw.is_active !== false,
      rotatedAt: raw.rotated_at || '',
    };
  }

  static async rotateMyQr(bearerToken?: string): Promise<QidFriendQrInfo> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const raw = await QidFriends.requestJson<RawQrResp>(http.RequestMethod.POST, '/qid/v1/friends/qr/rotate', token, '{}');
    return {
      qrUrl: raw.qr_url || '',
      code: raw.code || '',
      allowEmailInvite: raw.allow_email_invite !== false,
      isActive: raw.is_active !== false,
      rotatedAt: raw.rotated_at || '',
    };
  }

  static async inspectQr(codeOrUrl: string, bearerToken?: string): Promise<QidFriendQrInspectResult> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const body: Record<string, string> = { 'code': codeOrUrl.trim() };
    const raw = await QidFriends.requestJson<RawInspectResp>(
      http.RequestMethod.POST,
      '/qid/v1/friends/qr/inspect',
      token,
      JSON.stringify(body)
    );
    return {
      code: raw.code || '',
      isSelf: Boolean(raw.is_self),
      displayName: raw.display_name || '',
      avatarUrl: raw.avatar_url || '',
      alreadyFriend: Boolean(raw.already_friend),
      pendingDirection: raw.pending_direction || '',
    };
  }

  static async sendQrRequest(codeOrUrl: string, note: string = '', bearerToken?: string): Promise<void> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const body: Record<string, string> = {
      'source': 'qr',
      'code': codeOrUrl.trim(),
      'note': note.trim(),
    };
    await QidFriends.requestJson<Record<string, Object>>(
      http.RequestMethod.POST,
      '/qid/v1/friends/requests',
      token,
      JSON.stringify(body)
    );
  }

  static async sendEmailRequest(email: string, note: string = '', bearerToken?: string): Promise<void> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const body: Record<string, string> = {
      'source': 'email',
      'email': email.trim(),
      'note': note.trim(),
    };
    await QidFriends.requestJson<Record<string, Object>>(
      http.RequestMethod.POST,
      '/qid/v1/friends/requests',
      token,
      JSON.stringify(body)
    );
  }

  static async listRequests(bearerToken?: string): Promise<QidFriendRequestsResult> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const raw = await QidFriends.requestJson<RawReqsResp>(http.RequestMethod.GET, '/qid/v1/friends/requests', token, null);
    const incoming: QidFriendRequestItem[] = [];
    const outgoing: QidFriendRequestItem[] = [];
    const rawIn = raw.incoming || [];
    for (let i = 0; i < rawIn.length; i++) incoming.push(mapRequestRow(rawIn[i]));
    const rawOut = raw.outgoing || [];
    for (let i = 0; i < rawOut.length; i++) outgoing.push(mapRequestRow(rawOut[i]));
    return { incoming, outgoing };
  }

  static async respondRequest(requestId: string, accept: boolean, bearerToken?: string): Promise<void> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const body: Record<string, string> = { 'action': accept ? 'accept' : 'reject' };
    await QidFriends.requestJson<Record<string, Object>>(
      http.RequestMethod.POST,
      `/qid/v1/friends/requests/${encodeURIComponent(requestId)}/respond`,
      token,
      JSON.stringify(body)
    );
  }

  static async listFriends(bearerToken?: string): Promise<QidFriendSummary[]> {
    const token = await QidFriends.resolveBearer(bearerToken);
    const raw = await QidFriends.requestJson<RawFriendsResp>(http.RequestMethod.GET, '/qid/v1/friends', token, null);
    const rows = raw.friends || [];
    const out: QidFriendSummary[] = [];
    for (let i = 0; i < rows.length; i++) {
      const f = rows[i];
      out.push({
        userId: f.user_id || '',
        displayName: f.display_name || '',
        avatarUrl: f.avatar_url || '',
        emailMasked: f.email_masked || '',
        alias: f.alias || '',
        shareKeyAlg: f.share_key_alg || 'X25519',
        sharePublicKey: f.share_public_key || '',
        shareKeyVersion: typeof f.share_key_version === 'number' ? f.share_key_version : 1,
        createdAt: f.created_at || '',
      });
    }
    return out;
  }

  static async removeFriend(friendUserId: string, bearerToken?: string): Promise<void> {
    const token = await QidFriends.resolveBearer(bearerToken);
    await QidFriends.requestJson<Record<string, Object>>(
      http.RequestMethod.DELETE,
      `/qid/v1/friends/${encodeURIComponent(friendUserId)}`,
      token,
      null
    );
  }
}
