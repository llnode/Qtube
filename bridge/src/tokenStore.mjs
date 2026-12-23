import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { atomicWriteFileSync } from './atomicFile.mjs';

const MAX_CLIENT_TOKENS = 32;
const USAGE_FLUSH_INTERVAL_MS = 60_000;

function hashToken(raw) {
  return crypto.createHash('sha256').update(String(raw || ''), 'utf8').digest('hex');
}

function maskToken(raw) {
  const s = String(raw || '');
  if (s.length <= 12) return 'qtc_****';
  return `${s.slice(0, 8)}…${s.slice(-4)}`;
}

function cleanText(raw, maxLen = 48) {
  return String(raw || '').replace(/[\r\n\t]/g, ' ').trim().slice(0, maxLen);
}

function toPublicItem(entry) {
  return {
    id: entry.id,
    label: entry.label,
    prefix: entry.prefix,
    ownerQidSub: entry.ownerQidSub,
    activated: Boolean(entry.activated),
    activatedAt: Number(entry.activatedAt || 0),
    activatedDevice: entry.activatedDevice || '',
    createdAt: Number(entry.createdAt || 0),
    lastUsedAt: Number(entry.lastUsedAt || 0),
    lastQidVerifiedAt: Number(entry.lastQidVerifiedAt || 0),
    createdBy: entry.createdBy || ''
  };
}

export class ClientTokenStore {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.filePath = path.join(dataDir, 'client-tokens.json');
    this.tokens = [];
    this.hashBuffers = new Map(); // id -> Buffer (pre-decoded 32-byte SHA-256)
    this.dirty = false;
    this.lastPersistAt = 0;
    this.asyncFlushing = false;
    fs.mkdirSync(dataDir, { recursive: true });
    this._load();
  }

  _rebuildHashBuffers() {
    this.hashBuffers.clear();
    for (const entry of this.tokens) {
      try {
        this.hashBuffers.set(entry.id, Buffer.from(entry.hash, 'hex'));
      } catch (_) {}
    }
  }

  _load() {
    try {
      if (!fs.existsSync(this.filePath)) {
        this.tokens = [];
        this.hashBuffers.clear();
        return;
      }
      const parsed = JSON.parse(fs.readFileSync(this.filePath, 'utf8'));
      const list = Array.isArray(parsed?.tokens) ? parsed.tokens : [];
      this.tokens = list.filter(
        t => t && typeof t.id === 'string' && typeof t.hash === 'string' && t.hash.length === 64 && typeof t.ownerQidSub === 'string' && t.ownerQidSub.length > 0
      );
      this._rebuildHashBuffers();
    } catch (_) {
      this.tokens = [];
      this.hashBuffers.clear();
    }
  }

  _persist() {
    const payload = JSON.stringify({ version: 1, tokens: this.tokens }, null, 2);
    atomicWriteFileSync(this.filePath, payload, 0o600);
    this.dirty = false;
    this.lastPersistAt = Date.now();
  }

  _flushAsync() {
    if (!this.dirty || this.asyncFlushing) return;
    this.asyncFlushing = true;
    this.dirty = false;
    this.lastPersistAt = Date.now();
    const payload = JSON.stringify({ version: 1, tokens: this.tokens }, null, 2);
    const tmpPath = `${this.filePath}.${process.pid}.${Date.now()}.tmp`;
    fs.promises.writeFile(tmpPath, payload, { encoding: 'utf8', mode: 0o600 })
      .then(() => fs.promises.rename(tmpPath, this.filePath))
      .catch(() => {
        this.dirty = true;
        return fs.promises.unlink(tmpPath).catch(() => {});
      })
      .finally(() => {
        this.asyncFlushing = false;
      });
  }

  flush() {
    if (this.dirty) {
      try {
        this._persist();
      } catch (_) {}
    }
  }

  count(ownerQidSub = '') {
    if (!ownerQidSub) return this.tokens.length;
    return this.tokens.filter(t => t.ownerQidSub === ownerQidSub).length;
  }

  listTokens(ownerQidSub = '') {
    const filtered = ownerQidSub
      ? this.tokens.filter(t => t.ownerQidSub === ownerQidSub)
      : this.tokens;
    return filtered
      .slice()
      .sort((a, b) => Number(b.createdAt || 0) - Number(a.createdAt || 0))
      .map(toPublicItem);
  }

  issueToken({ ownerQidSub, label = '', createdBy = '' }) {
    const cleanSub = String(ownerQidSub || '').trim();
    if (!cleanSub) {
      return { ok: false, status: 403, error: 'qid_not_bound_on_vps', message: '必须先绑定 QID 后才能为其他终端签发令牌。' };
    }
    if (this.tokens.length >= MAX_CLIENT_TOKENS) {
      return {
        ok: false,
        status: 409,
        error: 'max_tokens_reached',
        message: `已达到最多 ${MAX_CLIENT_TOKENS} 个终端令牌上限，请先撤销不再使用的令牌。`
      };
    }
    const rawToken = `qtc_${crypto.randomBytes(24).toString('hex')}`;
    const id = `tok_${crypto.randomBytes(6).toString('hex')}`;
    const now = Date.now();
    const record = {
      id,
      label: cleanText(label, 40) || 'Qtube 终端',
      prefix: maskToken(rawToken),
      hash: hashToken(rawToken),
      ownerQidSub: cleanSub,
      activated: false,
      activatedAt: 0,
      activatedDevice: '',
      createdAt: now,
      lastUsedAt: 0,
      lastQidVerifiedAt: 0,
      createdBy: cleanText(createdBy, 48)
    };
    this.tokens.push(record);
    this.hashBuffers.set(record.id, Buffer.from(record.hash, 'hex'));
    this._persist();
    return {
      ok: true,
      token: rawToken,
      item: toPublicItem(record)
    };
  }

  findByRawToken(rawToken) {
    if (typeof rawToken !== 'string' || !rawToken.startsWith('qtc_') || rawToken.length < 24) {
      return null;
    }
    const candidateBuf = crypto.createHash('sha256').update(rawToken, 'utf8').digest();
    for (const entry of this.tokens) {
      try {
        let storedBuf = this.hashBuffers.get(entry.id);
        if (!storedBuf) {
          storedBuf = Buffer.from(entry.hash, 'hex');
          this.hashBuffers.set(entry.id, storedBuf);
        }
        if (storedBuf.length === candidateBuf.length && crypto.timingSafeEqual(storedBuf, candidateBuf)) {
          return entry;
        }
      } catch (_) {}
    }
    return null;
  }

  activateToken(record, { verifiedSub, deviceName = '' }) {
    if (!record) {
      return { ok: false, status: 401, error: 'invalid_token', message: '令牌无效或已撤销。' };
    }
    const sub = String(verifiedSub || '').trim();
    if (!sub || sub !== record.ownerQidSub) {
      return {
        ok: false,
        status: 403,
        error: 'qid_sub_mismatch',
        message: '当前终端登录的 QID 与签发该令牌的 QID 不一致，必须使用同一个 QID 才能连接成功。'
      };
    }
    const now = Date.now();
    const cleanDev = cleanText(deviceName, 48);
    record.activated = true;
    if (!record.activatedAt) {
      record.activatedAt = now;
    }
    if (cleanDev) {
      record.activatedDevice = cleanDev;
    }
    record.lastUsedAt = now;
    record.lastQidVerifiedAt = now;
    this._persist();
    return {
      ok: true,
      item: toPublicItem(record)
    };
  }

  markQidVerified(record) {
    if (!record) return;
    const now = Date.now();
    const firstVerification = !(Number(record.lastQidVerifiedAt || 0) > 0);
    record.lastQidVerifiedAt = now;
    if (firstVerification) {
      this._persist();
      return;
    }
    this.dirty = true;
    if (now - this.lastPersistAt >= USAGE_FLUSH_INTERVAL_MS) {
      this._flushAsync();
    }
  }

  touchUsage(record) {
    if (!record) return;
    const now = Date.now();
    record.lastUsedAt = now;
    this.dirty = true;
    if (now - this.lastPersistAt >= USAGE_FLUSH_INTERVAL_MS) {
      this._flushAsync();
    }
  }

  revokeToken(id, ownerQidSub = '') {
    const cleanId = String(id || '').trim();
    if (!cleanId) {
      return { ok: false, status: 400, error: 'missing_token_id', message: '缺少要撤销的令牌 ID。' };
    }
    const idx = this.tokens.findIndex(t => t.id === cleanId && (!ownerQidSub || t.ownerQidSub === ownerQidSub));
    if (idx < 0) {
      return { ok: false, status: 404, error: 'token_not_found', message: '未找到该令牌或已被撤销。' };
    }
    this.tokens.splice(idx, 1);
    this.hashBuffers.delete(cleanId);
    this._persist();
    return {
      ok: true,
      revokedId: cleanId,
      remainingCount: this.count(ownerQidSub)
    };
  }

  revokeAll(exceptOwnerQidSub = '') {
    const before = this.tokens.length;
    if (exceptOwnerQidSub) {
      this.tokens = this.tokens.filter(t => t.ownerQidSub === exceptOwnerQidSub);
    } else {
      this.tokens = [];
    }
    const revoked = before - this.tokens.length;
    if (revoked > 0) {
      this._rebuildHashBuffers();
      this._persist();
    }
    return revoked;
  }
}

export const MAX_ISSUED_CLIENT_TOKENS = MAX_CLIENT_TOKENS;
