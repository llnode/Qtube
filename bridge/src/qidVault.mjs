import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { atomicWriteFileSync } from './atomicFile.mjs';

const QID_ISSUER = (process.env.QID_ISSUER || 'https://account.qabc.net').trim().replace(/\/+$/, '');
const ALLOWED_QID_CLIENTS = new Set(
  (process.env.QID_ALLOWED_CLIENTS || 'qid_app_qflick,qid_app_qtube,qid_app_qmart,qid_app_qwitter,qid_app_qly')
    .split(',')
    .map(s => s.trim())
    .filter(Boolean)
);
const JWKS_TTL_MS = 10 * 60_000;
const USERINFO_CACHE_TTL_MS = Math.max(0, Number(process.env.QID_USERINFO_CACHE_TTL_MS ?? 300_000) || 0);
const USERINFO_STALE_MAX_MS = 15 * 60_000;
const VERIFIED_JWT_CACHE_MAX = 64;

function base64UrlDecode(str) {
  let s = String(str || '').replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4 !== 0) s += '=';
  return Buffer.from(s, 'base64');
}

function decodeJwtUnverified(jwt) {
  const parts = String(jwt || '').trim().split('.');
  if (parts.length !== 3) return null;
  try {
    const header = JSON.parse(base64UrlDecode(parts[0]).toString('utf8'));
    const payload = JSON.parse(base64UrlDecode(parts[1]).toString('utf8'));
    return { header, payload, signingInput: `${parts[0]}.${parts[1]}`, signature: base64UrlDecode(parts[2]) };
  } catch (_) {
    return null;
  }
}

export class QidVault {
  constructor(dataDir, bridgeToken) {
    this.dataDir = dataDir;
    this.vaultPath = path.join(dataDir, 'vault.json');
    this.encKey = crypto.createHash('sha256').update(`qtube-vault-v1:${bridgeToken}`).digest();
    this.jwksCache = { at: 0, keys: [] };
    this.jwksInFlight = null;
    this.jwksKeyCache = new Map(); // kid -> KeyObject
    this.verifiedJwtCache = new Map(); // sha256(jwt) -> { user, expiresAt }
    this.userInfoCache = new Map();
    this.userInfoInFlight = new Map();
    this.data = this._load();
  }

  _load() {
    try {
      if (fs.existsSync(this.vaultPath)) {
        const parsed = JSON.parse(fs.readFileSync(this.vaultPath, 'utf8'));
        if (parsed && typeof parsed === 'object') {
          return parsed;
        }
      }
    } catch (_) {}
    return {
      ownerQidSub: '',
      ownerQidName: '',
      ownerQidEmail: '',
      ownerQidAvatar: '',
      boundAt: 0,
      updatedAt: 0,
      sourceDevice: '',
      proxyMedia: true,
      maxHeight: 1080,
      account: null,
      cookieEnc: ''
    };
  }

  _persist() {
    atomicWriteFileSync(this.vaultPath, JSON.stringify(this.data, null, 2), 0o600);
  }

  _encrypt(plaintext) {
    if (!plaintext) return '';
    const iv = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv('aes-256-gcm', this.encKey, iv);
    const enc = Buffer.concat([cipher.update(plaintext, 'utf8'), cipher.final()]);
    const tag = cipher.getAuthTag();
    return Buffer.concat([iv, tag, enc]).toString('base64');
  }

  _decrypt(ciphertext) {
    if (!ciphertext) return '';
    try {
      const raw = Buffer.from(ciphertext, 'base64');
      if (raw.length < 28) return '';
      const iv = raw.subarray(0, 12);
      const tag = raw.subarray(12, 28);
      const enc = raw.subarray(28);
      const decipher = crypto.createDecipheriv('aes-256-gcm', this.encKey, iv);
      decipher.setAuthTag(tag);
      return Buffer.concat([decipher.update(enc), decipher.final()]).toString('utf8');
    } catch (_) {
      return '';
    }
  }

  async _getJwks(force = false) {
    if (!force && this.jwksCache.keys.length > 0 && Date.now() - this.jwksCache.at < JWKS_TTL_MS) {
      return this.jwksCache.keys;
    }
    if (!force && this.jwksInFlight) {
      return await this.jwksInFlight;
    }
    const task = (async () => {
      const resp = await fetch(`${QID_ISSUER}/.well-known/jwks.json`, {
        headers: { Accept: 'application/json' },
        signal: AbortSignal.timeout(10_000)
      });
      if (!resp.ok) {
        try { await resp.body?.cancel(); } catch (_) {}
        throw new Error(`QID JWKS fetch failed (${resp.status})`);
      }
      const json = await resp.json();
      const keys = Array.isArray(json?.keys) ? json.keys : [];
      this.jwksCache = { at: Date.now(), keys };
      this.jwksKeyCache.clear();
      return keys;
    })().finally(() => {
      if (this.jwksInFlight === task) {
        this.jwksInFlight = null;
      }
    });
    this.jwksInFlight = task;
    return await task;
  }

  async _verifyJwtSignature(decoded) {
    const alg = String(decoded.header?.alg || '');
    const kid = String(decoded.header?.kid || '');
    let keys = await this._getJwks(false);
    let jwk = keys.find(k => (!kid || k.kid === kid));
    if (!jwk) {
      keys = await this._getJwks(true);
      jwk = keys.find(k => (!kid || k.kid === kid));
    }
    if (!jwk) return false;

    const cacheKid = String(jwk.kid || kid || '_default');
    let pubKey = this.jwksKeyCache.get(cacheKid);
    if (!pubKey) {
      pubKey = crypto.createPublicKey({ key: jwk, format: 'jwk' });
      this.jwksKeyCache.set(cacheKid, pubKey);
    }
    const data = Buffer.from(decoded.signingInput, 'utf8');
    if (alg === 'RS256') {
      return crypto.verify('sha256', data, pubKey, decoded.signature);
    }
    if (alg === 'ES256') {
      return crypto.verify('sha256', data, { key: pubKey, dsaEncoding: 'ieee-p1363' }, decoded.signature);
    }
    if (alg === 'EdDSA') {
      return crypto.verify(null, data, pubKey, decoded.signature);
    }
    return false;
  }

  async _fetchUserInfo(accessToken) {
    const cleanToken = String(accessToken || '').trim();
    const tokenHash = crypto.createHash('sha256').update(cleanToken, 'utf8').digest('hex');
    const now = Date.now();
    const cached = USERINFO_CACHE_TTL_MS > 0 ? this.userInfoCache.get(tokenHash) : null;
    if (cached && cached.expiresAt > now) {
      return cached.user;
    }
    const pending = this.userInfoInFlight.get(tokenHash);
    if (pending) {
      return await pending;
    }

    const task = (async () => {
      try {
        const resp = await fetch(`${QID_ISSUER}/oauth2/userinfo`, {
          headers: {
            Authorization: `Bearer ${cleanToken}`,
            Accept: 'application/json'
          },
          signal: AbortSignal.timeout(10_000)
        });
        if (!resp.ok) {
          try { await resp.body?.cancel(); } catch (_) {}
          if (resp.status >= 500 && cached && cached.staleUntil > Date.now()) {
            return cached.user;
          }
          if (resp.status === 401 || resp.status === 403) {
            this.userInfoCache.delete(tokenHash);
          }
          throw new Error(`QID userinfo rejected (${resp.status})`);
        }
        const u = await resp.json();
        const sub = String(u?.sub || '').trim();
        if (!sub) {
          throw new Error('QID userinfo missing sub');
        }
        const user = {
          sub,
          name: String(u?.name || u?.preferred_username || '').trim(),
          email: String(u?.email || '').trim(),
          picture: String(u?.picture || '').trim()
        };
        if (USERINFO_CACHE_TTL_MS > 0) {
          const tNow = Date.now();
          let expiresAt = tNow + USERINFO_CACHE_TTL_MS;
          let staleUntil = tNow + USERINFO_STALE_MAX_MS;
          const decoded = decodeJwtUnverified(cleanToken);
          const expSec = Number(decoded?.payload?.exp || 0);
          if (Number.isFinite(expSec) && expSec > 0) {
            expiresAt = Math.min(expiresAt, expSec * 1000);
            staleUntil = Math.min(staleUntil, expSec * 1000);
          }
          if (expiresAt > tNow) {
            this.userInfoCache.delete(tokenHash);
            this.userInfoCache.set(tokenHash, { user, expiresAt, staleUntil });
            while (this.userInfoCache.size > 64) {
              const oldest = this.userInfoCache.keys().next().value;
              if (oldest === undefined) break;
              this.userInfoCache.delete(oldest);
            }
          }
        }
        return user;
      } catch (err) {
        if (cached && cached.staleUntil > Date.now() && !/rejected \(4\d\d\)/.test(String(err?.message || ''))) {
          return cached.user;
        }
        throw err;
      }
    })().finally(() => {
      if (this.userInfoInFlight.get(tokenHash) === task) {
        this.userInfoInFlight.delete(tokenHash);
      }
    });
    this.userInfoInFlight.set(tokenHash, task);
    return await task;
  }

  /**
   * Cryptographically verifies a QID id_token (JWT) or access_token (at+jwt) from https://account.qabc.net.
   */
  async verifyQidToken(idToken = '', accessToken = '') {
    const rawId = String(idToken || '').trim();
    const rawAccess = String(accessToken || '').trim();
    const nowSec = Math.floor(Date.now() / 1000);
    let rejectedAsIdToken = false;

    // 1. Prefer id_token verification via JWKS (stateless, fast, checks aud against allowed QID clients)
    if (rawId) {
      const jwtHash = crypto.createHash('sha256').update(rawId, 'utf8').digest('hex');
      const cachedJwt = this.verifiedJwtCache.get(jwtHash);
      if (cachedJwt) {
        if (cachedJwt.expiresAt > Date.now()) {
          return cachedJwt.user;
        }
        this.verifiedJwtCache.delete(jwtHash);
      }
      const decoded = decodeJwtUnverified(rawId);
      if (decoded && decoded.payload) {
        const typ = String(decoded.header?.typ || '');
        const iss = String(decoded.payload.iss || '').replace(/\/+$/, '');
        const aud = Array.isArray(decoded.payload.aud) ? decoded.payload.aud : [decoded.payload.aud];
        const exp = Number(decoded.payload.exp || 0);
        const sub = String(decoded.payload.sub || '').trim();
        const audOk = aud.some(a => ALLOWED_QID_CLIENTS.has(String(a || '')));
        if (iss === QID_ISSUER && sub && exp > nowSec - 30 && (typ === 'JWT' || typ === '') && audOk) {
          let sigOk = false;
          try {
            sigOk = await this._verifyJwtSignature(decoded);
          } catch (err) {
            if (!rawAccess || rawAccess === rawId) {
              throw err;
            }
          }
          if (sigOk) {
            const user = {
              sub,
              name: String(decoded.payload.name || '').trim(),
              email: String(decoded.payload.email || '').trim(),
              picture: String(decoded.payload.picture || '').trim()
            };
            const expMs = Math.min(Date.now() + 5 * 60_000, exp * 1000);
            if (expMs > Date.now()) {
              this.verifiedJwtCache.set(jwtHash, { user, expiresAt: expMs });
              while (this.verifiedJwtCache.size > VERIFIED_JWT_CACHE_MAX) {
                const oldest = this.verifiedJwtCache.keys().next().value;
                if (oldest === undefined) break;
                this.verifiedJwtCache.delete(oldest);
              }
            }
            return user;
          }
          rejectedAsIdToken = true;
        } else if (typ === 'JWT' || (iss === QID_ISSUER && audOk && (typ === 'JWT' || typ === ''))) {
          rejectedAsIdToken = true;
        }
      }
    }

    // 2. Fall back to verifying access_token via QID /oauth2/userinfo (handles at+jwt and refreshed sessions)
    const tokenForUserInfo = rawAccess || (!rejectedAsIdToken ? rawId : '');
    if (tokenForUserInfo && !(rejectedAsIdToken && tokenForUserInfo === rawId)) {
      return await this._fetchUserInfo(tokenForUserInfo);
    }

    throw new Error(rejectedAsIdToken ? 'Invalid or expired QID id_token' : 'Missing QID token');
  }

  getPublicSummary(fallbackSignedIn = false) {
    const hasCookie = Boolean(this.data.cookieEnc) || Boolean(fallbackSignedIn);
    return {
      qidBound: Boolean(this.data.ownerQidSub),
      qidSub: this.data.ownerQidSub || '',
      qidName: this.data.ownerQidName || '',
      qidEmail: this.data.ownerQidEmail || '',
      qidAvatar: this.data.ownerQidAvatar || '',
      boundAt: this.data.boundAt || 0,
      hasCookie,
      account: this.data.account || null,
      proxyMedia: this.data.proxyMedia !== false,
      maxHeight: Number(this.data.maxHeight || 1080),
      updatedAt: this.data.updatedAt || 0,
      sourceDevice: this.data.sourceDevice || ''
    };
  }

  listCloudAccounts(signedIn = false) {
    const acct = this.data.account;
    const hasSigned = Boolean(signedIn || this.data.cookieEnc);
    if (!hasSigned && !acct) {
      return { defaultAccountId: '', accounts: [] };
    }
    const handle = String(acct?.handle || '').replace(/^@+/, '').trim();
    const name = String(acct?.name || handle || 'YouTube').trim();
    const avatar = String(acct?.avatar || '').trim();
    const accountId = (handle || name || 'primary').toLowerCase().replace(/[^a-z0-9_.-]/g, '') || 'primary';
    return {
      defaultAccountId: accountId,
      accounts: [
        {
          accountId,
          handle,
          name,
          avatar,
          signedIn: hasSigned
        }
      ]
    };
  }

  /**
   * Verifies a QID OAuth2 Bearer / ID token against the VPS's bound owner QID `sub`.
   * Matches Qwitter's `verifyQidOwnerToken` semantics & structured error codes for `GET /api/v1/qid/accounts`.
   */
  async verifyOwnerQidToken({ qidIdToken = '', qidAccessToken = '' } = {}) {
    if (!this.data.ownerQidSub) {
      return {
        ok: false,
        status: 403,
        error: 'qid_not_bound_on_vps',
        message: '该私人服务器尚未绑定 QID，请先在已登录设备上上传凭据以绑定 QID。'
      };
    }
    if (!qidIdToken && !qidAccessToken) {
      return {
        ok: false,
        status: 401,
        error: 'invalid_qid_token',
        message: '缺少有效的 QID 登录令牌。'
      };
    }
    let verified;
    try {
      verified = await this.verifyQidToken(qidIdToken, qidAccessToken);
    } catch (err) {
      return {
        ok: false,
        status: 401,
        error: 'invalid_qid_token',
        message: `QID 令牌校验失败：${err?.message || err}`
      };
    }
    if (!verified || verified.sub !== this.data.ownerQidSub) {
      return {
        ok: false,
        status: 403,
        error: 'qid_sub_mismatch',
        message: '当前 QID 账号与该私人服务器绑定的所有者不一致，已拒绝访问。'
      };
    }
    return {
      ok: true,
      status: 200,
      sub: verified.sub,
      name: verified.name || this.data.ownerQidName || '',
      email: verified.email || this.data.ownerQidEmail || '',
      picture: verified.picture || this.data.ownerQidAvatar || ''
    };
  }

  saveCredentials({ qidUser = null, cookie = undefined, account = undefined, proxyMedia = undefined, maxHeight = undefined, sourceDevice = undefined }) {
    if (qidUser && qidUser.sub) {
      this.data.ownerQidSub = qidUser.sub;
      if (qidUser.name) this.data.ownerQidName = qidUser.name;
      if (qidUser.email) this.data.ownerQidEmail = qidUser.email;
      if (qidUser.picture) this.data.ownerQidAvatar = qidUser.picture;
      if (!this.data.boundAt) this.data.boundAt = Date.now();
    }
    if (typeof cookie === 'string') {
      this.data.cookieEnc = cookie ? this._encrypt(cookie) : '';
    }
    if (account !== undefined) {
      this.data.account = account;
    }
    if (typeof proxyMedia === 'boolean') {
      this.data.proxyMedia = proxyMedia;
    }
    if (Number.isFinite(Number(maxHeight)) && Number(maxHeight) >= 360 && Number(maxHeight) <= 2160) {
      this.data.maxHeight = Number(maxHeight);
    }
    if (typeof sourceDevice === 'string' && sourceDevice.trim()) {
      this.data.sourceDevice = sourceDevice.trim().slice(0, 80);
    }
    this.data.updatedAt = Date.now();
    this._persist();
    return this.getPublicSummary(Boolean(cookie));
  }

  clearCookie(clearQidBinding = false) {
    this.data.cookieEnc = '';
    this.data.account = null;
    if (clearQidBinding) {
      this.data.ownerQidSub = '';
      this.data.ownerQidName = '';
      this.data.ownerQidEmail = '';
      this.data.ownerQidAvatar = '';
      this.data.boundAt = 0;
    }
    this.data.updatedAt = Date.now();
    this._persist();
    return this.getPublicSummary(false);
  }

  unbindQid() {
    this.data.ownerQidSub = '';
    this.data.ownerQidName = '';
    this.data.ownerQidEmail = '';
    this.data.ownerQidAvatar = '';
    this.data.boundAt = 0;
    this.data.updatedAt = Date.now();
    this._persist();
    return this.getPublicSummary(Boolean(this.data.cookieEnc));
  }

  getDecryptedCookie(fallbackCookie = '') {
    const dec = this._decrypt(this.data.cookieEnc);
    return dec || String(fallbackCookie || '');
  }

  async authorizeAndPull({ hasBridgeToken, qidIdToken = '', qidAccessToken = '', bridgeToken = '', fallbackCookie = '' }) {
    let authorizedBy = '';
    let verifiedQid = null;

    if (qidIdToken || qidAccessToken) {
      try {
        verifiedQid = await this.verifyQidToken(qidIdToken, qidAccessToken);
      } catch (err) {
        if (!hasBridgeToken) {
          return {
            status: 401,
            payload: {
              ok: false,
              code: 'invalid_qid_token',
              error: `QID 令牌校验失败：${err?.message || err}`
            }
          };
        }
      }
    }

    if (hasBridgeToken) {
      authorizedBy = verifiedQid ? 'bridge_token+qid' : 'bridge_token';
      // If bridge token is valid and server wasn't bound to any QID yet, opportunistically bind verified QID
      if (verifiedQid && !this.data.ownerQidSub) {
        this.saveCredentials({ qidUser: verifiedQid });
      }
    } else if (verifiedQid) {
      if (!this.data.ownerQidSub) {
        return {
          status: 403,
          payload: {
            ok: false,
            code: 'qid_not_bound_on_vps',
            error: '该私人服务器尚未绑定 QID，请先在已登录设备上上传凭据以绑定 QID。'
          }
        };
      }
      if (verifiedQid.sub !== this.data.ownerQidSub) {
        return {
          status: 403,
          payload: {
            ok: false,
            code: 'qid_sub_mismatch',
            error: '当前 QID 账号与该私人服务器绑定的所有者不一致，已拒绝拉取。'
          }
        };
      }
      authorizedBy = 'qid';
    } else {
      return { status: 401, payload: { ok: false, code: 'unauthorized', error: 'Unauthorized: provide BRIDGE_TOKEN or verified QID token' } };
    }

    const cookie = this.getDecryptedCookie(fallbackCookie);
    return {
      status: 200,
      payload: {
        ok: true,
        exists: Boolean(cookie || this.data.ownerQidSub),
        signedIn: Boolean(cookie),
        authorizedBy,
        bridgeToken,
        cookie,
        account: this.data.account || null,
        proxyMedia: this.data.proxyMedia !== false,
        maxHeight: Number(this.data.maxHeight || 1080),
        updatedAt: this.data.updatedAt || 0,
        sourceDevice: this.data.sourceDevice || '',
        vault: this.getPublicSummary(Boolean(cookie))
      }
    };
  }
}
