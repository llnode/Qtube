import dns from 'node:dns';
import http from 'node:http';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { YouTubeEngine } from './youtubeEngine.mjs';
import {
  handleMediaProxy,
  getHeadCacheStats,
  warmMediaHead,
  isMemoryPressureHigh,
  hasHeadCacheHeadroom
} from './mediaProxy.mjs';
import { QidVault } from './qidVault.mjs';
import { ClientTokenStore, MAX_ISSUED_CLIENT_TOKENS } from './tokenStore.mjs';
import {
  MAX_OTA_BUNDLE_BYTES,
  OTA_RELOAD_EXIT_CODE,
  stageAndApplyOtaBundle,
} from './otaUpdater.mjs';
import {
  buildMasterPlaylistContent,
  buildProxyOrigin,
  buildStreamPlayUrl,
} from './publicUrl.mjs';

try {
  dns.setDefaultResultOrder('ipv4first');
} catch {}

// Configure persistent HTTP/1.1 keep-alive connection pool & optional UPSTREAM_PROXY for global fetch() (undici)
void (async () => {
  try {
    const undici = await import('undici');
    if (typeof undici?.setGlobalDispatcher === 'function') {
      const proxyUrl = (process.env.UPSTREAM_PROXY || '').trim();
      const poolOpts = {
        keepAliveTimeout: 30_000,
        keepAliveMaxTimeout: 60_000,
        connections: 32,
        pipelining: 1,
      };
      if (proxyUrl && typeof undici.ProxyAgent === 'function') {
        undici.setGlobalDispatcher(new undici.ProxyAgent({ uri: proxyUrl, ...poolOpts }));
      } else if (typeof undici.Agent === 'function') {
        undici.setGlobalDispatcher(new undici.Agent(poolOpts));
      }
    }
  } catch (_) {}
})();

const __dirname = dirname(fileURLToPath(import.meta.url));
export const BRIDGE_VERSION = '1.3.26';
const PORT = process.env.PORT !== undefined && process.env.PORT !== '' ? Number(process.env.PORT) : 8788;
const BIND_HOST = process.env.BIND_HOST || '0.0.0.0';
const DATA_DIR = process.env.DATA_DIR || './data';
const BAKED_DIR = resolve(process.env.QTUBE_BAKED_DIR || resolve(__dirname, '..'));
const OTA_CAPABLE = process.env.QTUBE_OTA_SUPERVISED === '1';
const OTA_ACTIVE = process.env.QTUBE_OTA_ACTIVE === '1';
const BRIDGE_TOKEN = (process.env.BRIDGE_TOKEN || '').trim();
const BRIDGE_DOMAIN = (process.env.BRIDGE_DOMAIN || '').trim().replace(/^https?:\/\//i, '').replace(/\/+$/, '');
const PUBLIC_BASE_URL = (process.env.PUBLIC_BASE_URL || '').trim().replace(/\/+$/, '');
const CORS_ALLOW_ORIGIN = (process.env.CORS_ALLOW_ORIGIN || '').trim();
const ALLOW_LEGACY_QUERY_TOKEN = process.env.ALLOW_LEGACY_QUERY_TOKEN === '1' || process.env.ALLOW_LEGACY_QUERY_TOKEN === 'true';
const REQUIRE_CLIENT_QID_REVERIFY = process.env.REQUIRE_CLIENT_QID_REVERIFY === '1' || process.env.REQUIRE_CLIENT_QID_REVERIFY === 'true';
let otaUpgradeInProgress = false;

if (!BRIDGE_TOKEN || BRIDGE_TOKEN.length < 16) {
  console.error('FATAL: BRIDGE_TOKEN must be set (>= 16 characters).');
  process.exit(1);
}

const startedAt = Date.now();
const engine = new YouTubeEngine(DATA_DIR);
const vault = new QidVault(DATA_DIR, BRIDGE_TOKEN);
const tokenStore = new ClientTokenStore(DATA_DIR);

function safeTokenEqual(provided) {
  if (typeof provided !== 'string' || !provided) return false;
  const a = Buffer.from(provided, 'utf8');
  const b = Buffer.from(BRIDGE_TOKEN, 'utf8');
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function extractBearerToken(req) {
  const authHeader = String(req.headers.authorization || '');
  if (authHeader.startsWith('Bearer ')) {
    return authHeader.slice(7).trim();
  }
  return '';
}

function parseOriginSafe(rawUrl) {
  const raw = String(rawUrl || '').trim();
  if (!raw) return '';
  try {
    const u = new URL(raw);
    if (u.protocol === 'http:' || u.protocol === 'https:') {
      return u.origin.toLowerCase();
    }
  } catch (_) {}
  return '';
}

function buildCorsConfig() {
  let allowWildcard = false;
  const allowedOrigins = new Set();
  if (CORS_ALLOW_ORIGIN) {
    for (const part of CORS_ALLOW_ORIGIN.split(',')) {
      const item = part.trim();
      if (!item) continue;
      if (item === '*') {
        allowWildcard = true;
        continue;
      }
      const parsed = parseOriginSafe(item);
      if (parsed) allowedOrigins.add(parsed);
    }
  }
  const pubOrigin = parseOriginSafe(PUBLIC_BASE_URL);
  if (pubOrigin) allowedOrigins.add(pubOrigin);
  if (BRIDGE_DOMAIN) {
    const domOrigin = parseOriginSafe(`https://${BRIDGE_DOMAIN}`);
    if (domOrigin) allowedOrigins.add(domOrigin);
  }
  return { allowWildcard, allowedOrigins };
}

const CORS_CONFIG = buildCorsConfig();
const CORS_ALLOW_HEADERS = 'Authorization, Content-Type, X-Bridge-Token, X-QID-Token, X-QID-Id-Token, X-QID-Access-Token, X-Qtube-Device';
const CORS_ALLOW_METHODS = 'GET, POST, PUT, DELETE, HEAD, OPTIONS';

function applyCorsHeaders(req, res) {
  if (CORS_CONFIG.allowWildcard) {
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Headers', CORS_ALLOW_HEADERS);
    res.setHeader('Access-Control-Allow-Methods', CORS_ALLOW_METHODS);
    return true;
  }
  const rawOrigin = String(req.headers.origin || '').trim();
  if (!rawOrigin) {
    return false;
  }
  res.setHeader('Vary', 'Origin');
  const parsedOrigin = parseOriginSafe(rawOrigin);
  if (parsedOrigin && CORS_CONFIG.allowedOrigins.has(parsedOrigin)) {
    res.setHeader('Access-Control-Allow-Origin', parsedOrigin);
    res.setHeader('Access-Control-Allow-Headers', CORS_ALLOW_HEADERS);
    res.setHeader('Access-Control-Allow-Methods', CORS_ALLOW_METHODS);
    return true;
  }
  return false;
}

function isMediaStreamQueryAuthRoute(method, pathname) {
  const m = String(method || '').toUpperCase();
  if (m !== 'GET' && m !== 'HEAD') return false;
  if (pathname === '/api/v1/media/proxy') return true;
  return /^\/api\/v1\/stream\/[A-Za-z0-9_-]{11}\/master\.m3u8$/.test(pathname);
}

function authenticateRequest(req, parsedUrl, allowQueryToken = false) {
  const candidates = [];
  const seen = new Set();
  const pushCandidate = (tok, source) => {
    const clean = String(tok || '').trim();
    if (!clean || seen.has(clean)) return;
    seen.add(clean);
    candidates.push({ token: clean, source });
  };
  pushCandidate(extractBearerToken(req), 'header');
  pushCandidate(req.headers['x-bridge-token'], 'header');
  if (allowQueryToken) {
    pushCandidate(parsedUrl.searchParams.get('token'), 'query');
  }

  for (const candidate of candidates) {
    if (safeTokenEqual(candidate.token)) {
      return {
        ok: true,
        role: 'admin',
        isAdmin: true,
        activated: true,
        token: candidate.token,
        authSource: candidate.source,
        record: null
      };
    }
  }
  for (const candidate of candidates) {
    const record = tokenStore.findByRawToken(candidate.token);
    if (record) {
      if (!vault.data.ownerQidSub || record.ownerQidSub !== vault.data.ownerQidSub) {
        return {
          ok: false,
          status: 401,
          error: 'token_owner_mismatch',
          message: '该终端令牌绑定的 QID 已变更或解绑，请重新签发。'
        };
      }
      return {
        ok: true,
        role: 'client',
        isAdmin: false,
        activated: Boolean(record.activated),
        token: candidate.token,
        authSource: candidate.source,
        record
      };
    }
  }
  return { ok: false, status: 401, error: 'Unauthorized', message: '访问令牌无效或已撤销。' };
}

function looksLikeIdJwt(raw) {
  const parts = String(raw || '').trim().split('.');
  if (parts.length !== 3) return false;
  try {
    let b64 = parts[0].replace(/-/g, '+').replace(/_/g, '/');
    while (b64.length % 4 !== 0) b64 += '=';
    const header = JSON.parse(Buffer.from(b64, 'base64').toString('utf8'));
    const typ = String(header?.typ || '');
    return typ === 'JWT' || typ === '';
  } catch (_) {
    return false;
  }
}

function extractQidTokensFromReq(req, body = null) {
  const b = body && typeof body === 'object' ? body : {};
  const qidTokenHeader = String(req.headers['x-qid-token'] || '').trim();
  const explicitIdToken = String(b.qidIdToken || req.headers['x-qid-id-token'] || '').trim();
  const qidIdToken = explicitIdToken || (qidTokenHeader && looksLikeIdJwt(qidTokenHeader) ? qidTokenHeader : '');
  const qidAccessToken = String(b.qidAccessToken || req.headers['x-qid-access-token'] || qidTokenHeader).trim();
  return { qidIdToken, qidAccessToken };
}

const qidTransitionWarned = new Map();
const QID_TRANSITION_WARN_INTERVAL_MS = 30 * 60_000;

async function verifyClientQidReauth(req, auth, pathname, { allowActivateOnVerify = false, allowMediaActivatedFallback = false } = {}) {
  if (!auth || auth.role !== 'client') {
    return { ok: true };
  }
  const rec = auth.record;
  if (!rec || !vault.data.ownerQidSub || rec.ownerQidSub !== vault.data.ownerQidSub) {
    return {
      ok: false,
      status: 401,
      error: 'token_owner_mismatch',
      message: '该终端令牌绑定的 QID 已变更或解绑，请重新签发。'
    };
  }
  const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req);
  if (qidIdToken || qidAccessToken) {
    const verified = await vault.verifyOwnerQidToken({ qidIdToken, qidAccessToken });
    if (!verified.ok) {
      return {
        ok: false,
        status: verified.status || 403,
        error: verified.error || 'qid_verification_failed',
        message: verified.message || 'QID 令牌校验失败，请重新登录 QID。'
      };
    }
    if (verified.sub !== rec.ownerQidSub) {
      return {
        ok: false,
        status: 403,
        error: 'qid_sub_mismatch',
        message: '当前终端登录的 QID 与签发令牌的 QID 不一致，必须使用同一个 QID 才能连接成功。'
      };
    }
    if (!rec.activated) {
      if (allowActivateOnVerify) {
        tokenStore.activateToken(rec, {
          verifiedSub: verified.sub,
          deviceName: String(req.headers['x-qtube-device'] || '').trim()
        });
      } else {
        return {
          ok: false,
          status: 403,
          error: 'qid_activation_required',
          message: '该终端令牌须在登录相同 QID 的 Qtube 上激活验证后方可使用。'
        };
      }
    }
    tokenStore.markQidVerified(rec);
    return { ok: true, qidVerified: true, sub: verified.sub };
  }

  if (!rec.activated) {
    return {
      ok: false,
      status: 403,
      error: 'qid_activation_required',
      message: '该终端令牌尚未通过同 QID 验证，请先在当前 Qtube 登录相同的 QID 账号后再测试连接。'
    };
  }

  if (allowMediaActivatedFallback) {
    if (REQUIRE_CLIENT_QID_REVERIFY && !(Number(rec.lastQidVerifiedAt || 0) > 0)) {
      return {
        ok: false,
        status: 403,
        error: 'qid_reverify_required',
        message: '服务端已要求同 QID 持续校验，请先在 Qtube 客户端刷新或升级客户端。'
      };
    }
    return { ok: true, qidVerified: false };
  }

  if (REQUIRE_CLIENT_QID_REVERIFY) {
    return {
      ok: false,
      status: 403,
      error: 'qid_reverify_required',
      message: '服务端已开启副令牌持续 QID 校验，请升级 Qtube 客户端并登录相同 QID 后重试。'
    };
  }

  const lastWarn = qidTransitionWarned.get(rec.id) || 0;
  if (Date.now() - lastWarn >= QID_TRANSITION_WARN_INTERVAL_MS) {
    if (qidTransitionWarned.size >= 128) qidTransitionWarned.clear();
    qidTransitionWarned.set(rec.id, Date.now());
    console.warn(`[QID_REVERIFY] Activated client token ${rec.id} called ${req.method} ${pathname} without X-QID-Token (allowed in transition mode).`);
  }
  return { ok: true, qidVerified: false };
}

function readRawBody(req, maxBytes = MAX_OTA_BUNDLE_BYTES, timeoutMs = 60_000) {
  return new Promise((resolveBuf, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      req.off('data', onData);
      req.off('end', onEnd);
      req.off('error', onErr);
      req.off('aborted', onAbort);
      req.off('close', onClose);
      if (err) reject(err);
      else resolveBuf(val);
    };
    const timer = setTimeout(() => finish(new Error('request_body_timeout')), timeoutMs);
    const onData = (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        req.pause();
        finish(new Error('payload_too_large'));
        return;
      }
      chunks.push(chunk);
    };
    const onEnd = () => finish(null, Buffer.concat(chunks));
    const onErr = (err) => finish(err);
    const onAbort = () => finish(new Error('client_aborted'));
    const onClose = () => { if (!req.complete) onAbort(); };
    req.on('data', onData);
    req.on('end', onEnd);
    req.on('error', onErr);
    req.on('aborted', onAbort);
    req.on('close', onClose);
  });
}

const GZIP_MIN_BYTES = 2048;

function sendJson(res, status, payload) {
  if (res.headersSent || res.destroyed) return;
  const raw = Buffer.from(JSON.stringify(payload), 'utf8');
  const headers = {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store'
  };
  if (raw.length >= GZIP_MIN_BYTES && res._qtubeAcceptGzip === true) {
    const compressed = zlib.gzipSync(raw, { level: 4 });
    const existingVary = String(res.getHeader('Vary') || '').trim();
    if (!existingVary) {
      res.setHeader('Vary', 'Accept-Encoding');
    } else if (!/\bAccept-Encoding\b/i.test(existingVary)) {
      res.setHeader('Vary', `${existingVary}, Accept-Encoding`);
    }
    headers['Content-Encoding'] = 'gzip';
    headers['Content-Length'] = String(compressed.length);
    res.writeHead(status, headers);
    res.end(compressed);
    return;
  }
  headers['Content-Length'] = String(raw.length);
  res.writeHead(status, headers);
  res.end(raw);
}

async function readJsonBody(req, maxBytes = 256 * 1024, timeoutMs = 15_000) {
  const buf = await readRawBody(req, maxBytes, timeoutMs);
  if (buf.length === 0) return {};
  try {
    return JSON.parse(buf.toString('utf8'));
  } catch {
    throw new Error('Invalid JSON');
  }
}

function proxyOriginFor(req) {
  return buildProxyOrigin(req, {
    publicBaseUrl: PUBLIC_BASE_URL,
    bridgeDomain: BRIDGE_DOMAIN,
    bindHost: BIND_HOST,
    port: PORT,
    preferBridgeDomainWhenNoForwardedHost: false,
  });
}

function publicBaseUrlFor(req) {
  return buildProxyOrigin(req, {
    publicBaseUrl: PUBLIC_BASE_URL,
    bridgeDomain: BRIDGE_DOMAIN,
    bindHost: BIND_HOST,
    port: PORT,
    preferBridgeDomainWhenNoForwardedHost: true,
  });
}

const server = http.createServer(async (req, res) => {
  try {
    res._qtubeAcceptGzip = /\bgzip\b/i.test(String(req.headers['accept-encoding'] || ''));
    const reqStart = Date.now();
    let parsedUrl;
    try {
      parsedUrl = new URL(req.url || '/', 'http://localhost');
    } catch {
      return sendJson(res, 400, { ok: false, error: 'invalid_url' });
    }
    const pathname = parsedUrl.pathname;
  const corsAllowed = applyCorsHeaders(req, res);
  if (req.method === 'OPTIONS') {
    if (req.headers.origin && !corsAllowed) {
      return sendJson(res, 403, { ok: false, error: 'cors_origin_not_allowed' });
    }
    res.writeHead(204);
    res.end();
    return;
  }
  res.on('finish', () => {
    if (pathname !== '/api/v1/media/proxy' || res.statusCode >= 400) {
      console.log(`[REQ] ${req.method} ${pathname} ${res.statusCode} ${Date.now() - reqStart}ms`);
    }
  });

  // Public health endpoint (exposes version & OTA supervisor capability for upgrade checks — aligned with Qwitter)
  if ((req.method === 'GET' || req.method === 'HEAD') && (pathname === '/health' || pathname === '/api/v1/health')) {
    const resolvedPublicUrl = (PUBLIC_BASE_URL || req.headers['x-forwarded-host'] || req.headers['x-forwarded-prefix'] || BRIDGE_DOMAIN)
      ? publicBaseUrlFor(req)
      : '';
    return sendJson(res, 200, {
      ok: true,
      service: 'qtube-bridge',
      version: BRIDGE_VERSION,
      otaCapable: OTA_CAPABLE,
      otaActive: OTA_ACTIVE,
      domain: BRIDGE_DOMAIN,
      publicBaseUrl: resolvedPublicUrl,
      httpsConfigured: Boolean(BRIDGE_DOMAIN || PUBLIC_BASE_URL.startsWith('https://') || proxyOriginFor(req).startsWith('https://')),
      uptimeSec: Math.floor((Date.now() - startedAt) / 1000)
    });
  }

  // QID-authenticated Cloud Account Read API (aligned with Qwitter `GET /api/v1/qid/accounts`):
  // Allows QID-signed-in clients to inspect synced cloud account metadata WITHOUT manual Bridge Token!
  if (req.method === 'GET' && pathname === '/api/v1/qid/accounts') {
    try {
      const list = vault.listCloudAccounts(engine.signedIn);
      const vaultSummary = vault.getPublicSummary(engine.signedIn);
      const acctAuth = authenticateRequest(req, parsedUrl, false);
      if (acctAuth.ok) {
        if (acctAuth.role === 'client') {
          const qidCheck = await verifyClientQidReauth(req, acctAuth, pathname, { allowActivateOnVerify: false });
          if (!qidCheck.ok) {
            return sendJson(res, qidCheck.status || 403, {
              ok: false,
              error: qidCheck.error || 'qid_verification_failed',
              message: qidCheck.message || ''
            });
          }
          tokenStore.touchUsage(acctAuth.record);
        }
        return sendJson(res, 200, {
          ok: true,
          authMethod: acctAuth.isAdmin ? 'bridge_token' : 'client_token',
          qidSub: vaultSummary.qidSub,
          qidEmail: vaultSummary.qidEmail,
          qidName: vaultSummary.qidName,
          signedIn: engine.signedIn,
          account: vaultSummary.account,
          vault: vaultSummary,
          ...list
        });
      }
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req);
      const bearerCandidate = extractBearerToken(req);
      const verified = await vault.verifyOwnerQidToken({
        qidIdToken: qidIdToken || (looksLikeIdJwt(bearerCandidate) ? bearerCandidate : ''),
        qidAccessToken: qidAccessToken || bearerCandidate
      });
      if (!verified.ok) {
        return sendJson(res, verified.status || 401, {
          ok: false,
          error: verified.error || 'unauthorized',
          message: verified.message || ''
        });
      }
      return sendJson(res, 200, {
        ok: true,
        authMethod: 'qid',
        qidSub: verified.sub,
        qidEmail: verified.email,
        qidName: verified.name,
        signedIn: engine.signedIn,
        account: vaultSummary.account,
        vault: vaultSummary,
        ...list
      });
    } catch (err) {
      return sendJson(res, 502, { ok: false, error: String(err?.message || 'QID accounts read failed') });
    }
  }

  // QID-authenticated credential pull endpoint: accepts EITHER BRIDGE_TOKEN OR verified QID token matching bound owner!
  if ((req.method === 'POST' && pathname === '/api/v1/session/pull') ||
      (req.method === 'GET' && pathname === '/api/v1/vault/credentials')) {
    try {
      const body = req.method === 'POST' ? await readJsonBody(req) : {};
      const pullAuth = authenticateRequest(req, parsedUrl, ALLOW_LEGACY_QUERY_TOKEN);
      if (pullAuth.ok && pullAuth.authSource === 'query') {
        console.warn(`[AUTH_COMPAT] Deprecated URL query ?token= accepted on ${req.method} ${pathname} (ALLOW_LEGACY_QUERY_TOKEN=1).`);
      }
      const hasBridgeToken = pullAuth.ok && pullAuth.isAdmin;
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req, body);
      const bearerCandidate = !pullAuth.ok ? extractBearerToken(req) : '';
      const result = await vault.authorizeAndPull({
        hasBridgeToken,
        qidIdToken: qidIdToken || (looksLikeIdJwt(bearerCandidate) ? bearerCandidate : ''),
        qidAccessToken: qidAccessToken || bearerCandidate,
        bridgeToken: BRIDGE_TOKEN,
        fallbackCookie: engine.getCookieHeader()
      });
      return sendJson(res, result.status, result.payload);
    } catch (err) {
      return sendJson(res, 502, { ok: false, error: String(err?.message || 'Vault pull failed') });
    }
  }

  // All other /api/v1/* routes require either Admin BRIDGE_TOKEN or an issued Same-QID Client Token.
  // URL ?token= is strictly restricted to media streaming routes (/api/v1/media/proxy and master.m3u8) unless ALLOW_LEGACY_QUERY_TOKEN=1.
  const isMediaRoute = isMediaStreamQueryAuthRoute(req.method, pathname);
  const auth = authenticateRequest(req, parsedUrl, isMediaRoute || ALLOW_LEGACY_QUERY_TOKEN);
  if (!auth.ok) {
    if (!isMediaRoute && !ALLOW_LEGACY_QUERY_TOKEN && parsedUrl.searchParams.has('token')) {
      console.warn(`[AUTH] Rejected URL query ?token= on JSON route ${req.method} ${pathname}; use Authorization Bearer or X-Bridge-Token header.`);
    }
    return sendJson(res, auth.status || 401, {
      ok: false,
      error: auth.error || 'Unauthorized',
      message: auth.message || ''
    });
  }
  if (!isMediaRoute && auth.authSource === 'query') {
    console.warn(`[AUTH_COMPAT] Deprecated URL query ?token= accepted on JSON route ${req.method} ${pathname} (ALLOW_LEGACY_QUERY_TOKEN=1).`);
  }

  try {
    // Activate a newly issued terminal token on another Qtube device (MUST verify identical QID!)
    if (req.method === 'POST' && pathname === '/api/v1/tokens/activate') {
      const body = await readJsonBody(req);
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req, body);
      const verified = await vault.verifyOwnerQidToken({ qidIdToken, qidAccessToken });
      if (!verified.ok) {
        return sendJson(res, verified.status || 403, {
          ok: false,
          error: verified.error || 'qid_verification_failed',
          message: verified.message || '请先在当前终端登录相同的 QID 账号。'
        });
      }
      if (auth.isAdmin) {
        return sendJson(res, 200, {
          ok: true,
          activated: true,
          role: 'admin',
          qidSub: verified.sub,
          vault: vault.getPublicSummary(engine.signedIn)
        });
      }
      const deviceName = String(body.deviceName || req.headers['x-qtube-device'] || '').trim();
      const act = tokenStore.activateToken(auth.record, { verifiedSub: verified.sub, deviceName });
      if (!act.ok) {
        return sendJson(res, act.status || 403, { ok: false, error: act.error, message: act.message });
      }
      return sendJson(res, 200, {
        ok: true,
        activated: true,
        role: 'client',
        qidSub: verified.sub,
        item: act.item,
        vault: vault.getPublicSummary(engine.signedIn)
      });
    }

    // Status (for client tokens: verifies QID headers when supplied, auto-activates on matching QID, enforces continuous QID re-verification when REQUIRE_CLIENT_QID_REVERIFY=1)
    if (req.method === 'GET' && pathname === '/api/v1/status') {
      if (auth.role === 'client') {
        const qidCheck = await verifyClientQidReauth(req, auth, pathname, { allowActivateOnVerify: true });
        if (!qidCheck.ok) {
          return sendJson(res, qidCheck.status || 403, {
            ok: false,
            error: qidCheck.error || 'qid_verification_failed',
            message: qidCheck.message || ''
          });
        }
        tokenStore.touchUsage(auth.record);
      }
      const st = engine.getStatus();
      const acctList = vault.listCloudAccounts(st.signedIn);
      return sendJson(res, 200, {
        ok: true,
        service: 'qtube-bridge',
        version: BRIDGE_VERSION,
        otaCapable: OTA_CAPABLE,
        otaActive: OTA_ACTIVE,
        domain: BRIDGE_DOMAIN,
        publicBaseUrl: publicBaseUrlFor(req),
        httpsConfigured: Boolean(BRIDGE_DOMAIN || PUBLIC_BASE_URL.startsWith('https://') || proxyOriginFor(req).startsWith('https://')),
        uptimeSec: Math.floor((Date.now() - startedAt) / 1000),
        nodeRssMb: Math.round(process.memoryUsage().rss / (1024 * 1024)),
        tokenRole: auth.role,
        activeTokenLabel: auth.record?.label || '',
        clientTokenCount: tokenStore.count(vault.data.ownerQidSub),
        qidReverifyRequired: REQUIRE_CLIENT_QID_REVERIFY,
        capabilities: ['home', 'shorts', 'search', 'browse', 'watch', 'captions', 'translate', 'stream', 'stream_preload', 'fast_tv_solver', 'comments', 'replies', 'interact', 'qid_vault', 'qid_accounts', 'https_domain', 'auto_upgrade', 'ota_upgrade', 'app_managed_deploy', 'bounded_caches', 'client_tokens', 'qid_bound_tokens', 'qid_continuous_reverify', 'strict_cors'],
        vault: vault.getPublicSummary(st.signedIn),
        defaultAccountId: acctList.defaultAccountId,
        accountCount: acctList.accounts.length,
        accounts: acctList.accounts,
        ...getHeadCacheStats(),
        ...st
      });
    }

    // All remaining routes require activated client tokens and re-verify QID headers when supplied (or strictly when REQUIRE_CLIENT_QID_REVERIFY=1)
    if (auth.role === 'client') {
      const qidCheck = await verifyClientQidReauth(req, auth, pathname, {
        allowActivateOnVerify: false,
        allowMediaActivatedFallback: isMediaRoute
      });
      if (!qidCheck.ok) {
        return sendJson(res, qidCheck.status || 403, {
          ok: false,
          error: qidCheck.error || 'qid_verification_failed',
          message: qidCheck.message || ''
        });
      }
      tokenStore.touchUsage(auth.record);
    }

    // Multi-terminal token management (Admin BRIDGE_TOKEN + Verified Same QID required)
    if (pathname === '/api/v1/tokens' || pathname === '/api/v1/tokens/revoke' || /^\/api\/v1\/tokens\/tok_[a-f0-9]+$/.test(pathname)) {
      if (!auth.isAdmin) {
        return sendJson(res, 403, {
          ok: false,
          error: 'admin_token_required',
          message: '仅已配置主令牌的 Qtube 终端可签发或管理其他终端令牌。'
        });
      }
      const body = (req.method === 'POST' || req.method === 'DELETE')
        ? await readJsonBody(req).catch(() => ({}))
        : {};
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req, body);
      const verified = await vault.verifyOwnerQidToken({ qidIdToken, qidAccessToken });
      if (!verified.ok) {
        return sendJson(res, verified.status || 403, {
          ok: false,
          error: verified.error || 'qid_verification_failed',
          message: verified.message || '仅同一 QID 账号可签发或管理终端令牌。'
        });
      }
      if (req.method === 'GET' && pathname === '/api/v1/tokens') {
        return sendJson(res, 200, {
          ok: true,
          maxTokens: MAX_ISSUED_CLIENT_TOKENS,
          ownerQidSub: verified.sub,
          tokens: tokenStore.listTokens(verified.sub)
        });
      }
      if (req.method === 'POST' && pathname === '/api/v1/tokens') {
        const created = tokenStore.issueToken({
          ownerQidSub: verified.sub,
          label: typeof body.label === 'string' ? body.label : '',
          createdBy: typeof body.createdBy === 'string' ? body.createdBy : String(req.headers['x-qtube-device'] || '')
        });
        if (!created.ok) {
          return sendJson(res, created.status || 400, { ok: false, error: created.error, message: created.message });
        }
        return sendJson(res, 201, {
          ok: true,
          token: created.token,
          serverUrl: publicBaseUrlFor(req),
          ownerQidSub: verified.sub,
          item: created.item
        });
      }
      if (req.method === 'POST' && pathname === '/api/v1/tokens/revoke') {
        const rev = tokenStore.revokeToken(String(body.id || ''), verified.sub);
        if (!rev.ok) {
          return sendJson(res, rev.status || 404, { ok: false, error: rev.error, message: rev.message });
        }
        return sendJson(res, 200, rev);
      }
      const delMatch = /^\/api\/v1\/tokens\/(tok_[a-f0-9]+)$/.exec(pathname);
      if (req.method === 'DELETE' && delMatch) {
        const rev = tokenStore.revokeToken(delMatch[1], verified.sub);
        if (!rev.ok) {
          return sendJson(res, rev.status || 404, { ok: false, error: rev.error, message: rev.message });
        }
        return sendJson(res, 200, rev);
      }
      return sendJson(res, 405, { ok: false, error: 'Method not allowed' });
    }

    // Cloud API Self-Upgrade (OTA Hot-Reload, Admin BRIDGE_TOKEN only)
    if (req.method === 'POST' && pathname === '/api/v1/system/upgrade') {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可执行服务端升级。' });
      }
      if (!OTA_CAPABLE) {
        return sendJson(res, 409, {
          ok: false,
          requiresDockerRebuild: true,
          error: 'ota_supervisor_not_active',
        });
      }
      if (otaUpgradeInProgress) {
        return sendJson(res, 409, { ok: false, error: 'upgrade_already_in_progress' });
      }
      otaUpgradeInProgress = true;
      try {
        const contentType = String(req.headers['content-type'] || '').toLowerCase();
        let bundleBuffer = null;
        if (contentType.includes('application/gzip') || contentType.includes('application/octet-stream')) {
          bundleBuffer = await readRawBody(req, MAX_OTA_BUNDLE_BYTES);
        } else {
          const body = await readJsonBody(req, MAX_OTA_BUNDLE_BYTES);
          if (typeof body.bundleBase64 === 'string' && body.bundleBase64.trim().length > 0) {
            bundleBuffer = Buffer.from(body.bundleBase64.trim(), 'base64');
          } else {
            otaUpgradeInProgress = false;
            return sendJson(res, 400, {
              ok: false,
              error: 'missing_upgrade_bundle',
              message: '请通过 Qtube App 下发升级包完成热更新。',
            });
          }
        }

        const applied = stageAndApplyOtaBundle({
          bundleBuffer,
          dataDir: resolve(DATA_DIR),
          bakedDir: BAKED_DIR,
        });
        if (!applied.ok) {
          otaUpgradeInProgress = false;
          const status = applied.requiresDockerRebuild ? 409 : 400;
          return sendJson(res, status, {
            ok: false,
            requiresDockerRebuild: Boolean(applied.requiresDockerRebuild),
            error: applied.error || 'ota_apply_failed',
          });
        }

        console.log(`[qtube-bridge] OTA staged v${BRIDGE_VERSION} -> v${applied.toVersion}; hot-reloading…`);
        let exited = false;
        const finishExit = () => {
          if (exited) return;
          exited = true;
          tokenStore.flush();
          engine.shutdown();
          try { server.closeIdleConnections?.(); } catch (_) {}
          server.close(() => {
            process.exit(OTA_RELOAD_EXIT_CODE);
          });
          setTimeout(() => process.exit(OTA_RELOAD_EXIT_CODE), 400).unref();
        };
        res.once('finish', () => {
          setTimeout(finishExit, 80).unref();
        });
        setTimeout(finishExit, 1500).unref();
        sendJson(res, 200, {
          ok: true,
          mode: 'ota',
          fromVersion: BRIDGE_VERSION,
          toVersion: applied.toVersion,
          restarting: true,
        });
        return;
      } catch (err) {
        otaUpgradeInProgress = false;
        const msg = err instanceof Error ? err.message : String(err);
        return sendJson(res, 500, { ok: false, error: msg || 'ota_upgrade_failed' });
      }
    }

    // Media proxy (streaming Range + HLS rewrite — always re-embeds caller's own token)
    if ((req.method === 'GET' || req.method === 'HEAD') && pathname === '/api/v1/media/proxy') {
      const targetUrl = parsedUrl.searchParams.get('url') || '';
      const token = auth.token;
      return await handleMediaProxy(req, res, targetUrl, token, proxyOriginFor(req), engine.getCookieHeader());
    }

    // Version & Upgrade info endpoint
    if (req.method === 'GET' && pathname === '/api/v1/version') {
      return sendJson(res, 200, {
        ok: true,
        service: 'qtube-bridge',
        version: BRIDGE_VERSION,
        otaCapable: OTA_CAPABLE,
        otaActive: OTA_ACTIVE,
        domain: BRIDGE_DOMAIN,
        publicBaseUrl: publicBaseUrlFor(req),
        httpsConfigured: Boolean(BRIDGE_DOMAIN || PUBLIC_BASE_URL.startsWith('https://') || proxyOriginFor(req).startsWith('https://')),
        appManagedOnly: true
      });
    }

    // Session cookie sync + optional QID owner binding / logout (Admin BRIDGE_TOKEN only)
    if (req.method === 'POST' && (pathname === '/api/v1/session/sync' || pathname === '/api/v1/vault/credentials')) {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可上传或同步云端凭据。' });
      }
      const body = await readJsonBody(req);
      let qidUser = null;
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req, body);
      if (qidIdToken || qidAccessToken) {
        try {
          qidUser = await vault.verifyQidToken(qidIdToken, qidAccessToken);
        } catch (err) {
          return sendJson(res, 401, { ok: false, error: `QID 验证失败：${err?.message || err}` });
        }
      }
      if (qidUser?.sub && vault.data.ownerQidSub && qidUser.sub !== vault.data.ownerQidSub) {
        tokenStore.revokeAll(qidUser.sub);
      }
      const cookieInput = typeof body.cookie === 'string' ? body.cookie : undefined;
      const syncRes = cookieInput !== undefined ? engine.syncSession(cookieInput) : { ok: true, signedIn: engine.signedIn };
      const account = syncRes.signedIn ? await engine.getAccountSummary() : null;
      const vaultSummary = vault.saveCredentials({
        qidUser,
        cookie: cookieInput,
        account,
        proxyMedia: typeof body.proxyMedia === 'boolean' ? body.proxyMedia : undefined,
        maxHeight: body.maxHeight !== undefined ? Number(body.maxHeight) : undefined,
        sourceDevice: typeof body.sourceDevice === 'string' ? body.sourceDevice : undefined
      });
      return sendJson(res, 200, { ...syncRes, account, vault: vaultSummary });
    }
    if (req.method === 'POST' && pathname === '/api/v1/vault/bind-qid') {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可绑定 QID。' });
      }
      const body = await readJsonBody(req);
      const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req, body);
      if (!qidIdToken && !qidAccessToken) {
        return sendJson(res, 400, { ok: false, error: 'Missing QID token' });
      }
      const qidUser = await vault.verifyQidToken(qidIdToken, qidAccessToken);
      if (qidUser?.sub && vault.data.ownerQidSub && qidUser.sub !== vault.data.ownerQidSub) {
        tokenStore.revokeAll(qidUser.sub);
      }
      const account = engine.signedIn ? await engine.getAccountSummary() : vault.data.account;
      const vaultSummary = vault.saveCredentials({
        qidUser,
        cookie: engine.getCookieHeader() || undefined,
        account,
        proxyMedia: typeof body.proxyMedia === 'boolean' ? body.proxyMedia : undefined,
        maxHeight: body.maxHeight !== undefined ? Number(body.maxHeight) : undefined,
        sourceDevice: typeof body.sourceDevice === 'string' ? body.sourceDevice : undefined
      });
      return sendJson(res, 200, { ok: true, signedIn: engine.signedIn, vault: vaultSummary });
    }
    if (req.method === 'POST' && pathname === '/api/v1/vault/unbind-qid') {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可解绑 QID。' });
      }
      tokenStore.revokeAll();
      return sendJson(res, 200, { ok: true, vault: vault.unbindQid() });
    }
    if (req.method === 'POST' && pathname === '/api/v1/session/logout') {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可执行云端退出登录。' });
      }
      const body = await readJsonBody(req).catch(() => ({}));
      const resLogout = engine.logout();
      if (body.clearQidBinding) {
        tokenStore.revokeAll();
      }
      const vaultSummary = vault.clearCookie(Boolean(body.clearQidBinding));
      return sendJson(res, 200, { ...resLogout, vault: vaultSummary });
    }

    // Home feed (supports category chips, pull-to-refresh, and infinite scroll pagination more=1)
    if (req.method === 'GET' && pathname === '/api/v1/feed/home') {
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const chip = parsedUrl.searchParams.get('chip') || '';
      const refresh = parsedUrl.searchParams.get('refresh') === '1';
      const more = parsedUrl.searchParams.get('more') === '1';
      const data = await engine.getHomeFeed({ hl, gl, chip, refresh, more });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Shorts feed (personalized from user's Home Shorts shelves + pagination more=1)
    if (req.method === 'GET' && pathname === '/api/v1/feed/shorts') {
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const refresh = parsedUrl.searchParams.get('refresh') === '1';
      const more = parsedUrl.searchParams.get('more') === '1';
      const data = await engine.getShortsFeed({ hl, gl, refresh, more });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Search autocomplete suggestions (cloud-proxied, works without VPN)
    if (req.method === 'GET' && pathname === '/api/v1/search/suggest') {
      const q = parsedUrl.searchParams.get('q') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const suggestions = await engine.suggest({ q, hl, gl });
      return sendJson(res, 200, { ok: true, suggestions });
    }

    // Search (supports type filter sp + pagination more=1)
    if (req.method === 'GET' && pathname === '/api/v1/search') {
      const q = parsedUrl.searchParams.get('q') || '';
      const sp = parsedUrl.searchParams.get('sp') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const more = parsedUrl.searchParams.get('more') === '1';
      const data = await engine.search({ q, sp, hl, gl, more });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Browse (channel, playlist, subscriptions, history, library + pagination more=1)
    if (req.method === 'GET' && pathname === '/api/v1/browse') {
      const browsePath = parsedUrl.searchParams.get('path') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const more = parsedUrl.searchParams.get('more') === '1';
      const data = await engine.browse({ browsePath, hl, gl, more });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Watch details & comments
    const watchMatch = /^\/api\/v1\/watch\/([A-Za-z0-9_-]{11})$/.exec(pathname);
    if (req.method === 'GET' && watchMatch) {
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const data = await engine.getWatchDetails({ id: watchMatch[1], hl, gl });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Native subtitle / caption tracks & auto-translation cues (zero-interruption CC)
    const captionCuesMatch = /^\/api\/v1\/captions\/([A-Za-z0-9_-]{11})\/cues$/.exec(pathname);
    if (req.method === 'GET' && captionCuesMatch) {
      const vssId = parsedUrl.searchParams.get('vssId') || '';
      const lang = parsedUrl.searchParams.get('lang') || '';
      const tlang = parsedUrl.searchParams.get('tlang') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'zh-CN';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const data = await engine.getCaptionCues({ id: captionCuesMatch[1], vssId, lang, tlang, hl, gl });
      return sendJson(res, 200, { ok: true, ...data });
    }

    const captionsMatch = /^\/api\/v1\/captions\/([A-Za-z0-9_-]{11})$/.exec(pathname);
    if (req.method === 'GET' && captionsMatch) {
      const hl = parsedUrl.searchParams.get('hl') || 'zh-CN';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const data = await engine.getCaptionCatalog({ id: captionsMatch[1], hl, gl });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Watch comments pagination
    const commentsMatch = /^\/api\/v1\/watch\/([A-Za-z0-9_-]{11})\/comments$/.exec(pathname);
    if (req.method === 'GET' && commentsMatch) {
      const continuation = parsedUrl.searchParams.get('continuation') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const data = await engine.getCommentsPage({ videoId: commentsMatch[1], continuation, hl, gl });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Watch comment replies pagination
    const repliesMatch = /^\/api\/v1\/watch\/([A-Za-z0-9_-]{11})\/replies$/.exec(pathname);
    if (req.method === 'GET' && repliesMatch) {
      const commentId = parsedUrl.searchParams.get('commentId') || '';
      const continuation = parsedUrl.searchParams.get('continuation') || '';
      const hl = parsedUrl.searchParams.get('hl') || 'en';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const data = await engine.getRepliesPage({ videoId: repliesMatch[1], commentId, continuation, hl, gl });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Comment / text translation (Google / Microsoft Translator relay for qCloud users)
    if (req.method === 'POST' && pathname === '/api/v1/translate') {
      const body = await readJsonBody(req);
      const text = String(body.text || '');
      const targetLang = String(body.targetLang || body.tl || '').trim();
      const sourceLang = String(body.sourceLang || body.sl || 'auto').trim() || 'auto';
      const provider = String(body.provider || 'google').trim().toLowerCase() || 'google';
      if (!text.trim() || !targetLang) {
        return sendJson(res, 400, { ok: false, error: 'Missing text or targetLang' });
      }
      if (text.length > 5000) {
        return sendJson(res, 400, { ok: false, error: 'Text exceeds maximum length (5000)' });
      }
      if (provider !== 'google' && provider !== 'bing' && provider !== 'microsoft') {
        return sendJson(res, 400, { ok: false, error: 'Unsupported translation provider' });
      }
      const data = await engine.translateText({ text, targetLang, sourceLang, provider });
      return sendJson(res, 200, { ok: true, targetLang, ...data });
    }

    // Bidirectional YouTube interactions (like/dislike/subscribe/comment/reply/comment-vote)
    if (req.method === 'POST' && pathname === '/api/v1/interact/rating') {
      const body = await readJsonBody(req);
      const data = await engine.interactRating({ videoId: String(body.videoId || ''), action: String(body.action || 'like') });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/subscribe') {
      const body = await readJsonBody(req);
      const data = await engine.interactSubscribe({
        channelId: String(body.channelId || ''),
        videoId: String(body.videoId || ''),
        channelPath: String(body.channelPath || ''),
        subscribed: body.subscribed !== false
      });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/comment') {
      const body = await readJsonBody(req);
      const data = await engine.interactComment({ videoId: String(body.videoId || ''), text: String(body.text || '') });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/comment/reply') {
      const body = await readJsonBody(req);
      const data = await engine.interactCommentReply({
        videoId: String(body.videoId || ''),
        commentId: String(body.commentId || ''),
        text: String(body.text || '')
      });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/comment/action') {
      const body = await readJsonBody(req);
      const data = await engine.interactCommentAction({
        videoId: String(body.videoId || ''),
        commentId: String(body.commentId || ''),
        action: String(body.action || 'like')
      });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/feedback') {
      const body = await readJsonBody(req);
      const data = await engine.interactFeedback({
        feedbackToken: String(body.feedbackToken || '')
      });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/interact/watchtime') {
      const body = await readJsonBody(req);
      const data = await engine.reportPlaybackStats({
        videoId: String(body.videoId || ''),
        trackingUrl: String(body.trackingUrl || ''),
        kind: String(body.kind || 'watchtime'),
        cpn: String(body.cpn || ''),
        st: Number(body.st || 0),
        et: Number(body.et || 0),
        cmt: Number(body.cmt || 0),
        duration: Number(body.duration || 0),
        state: String(body.state || 'playing'),
        final: body.final === true,
        hl: String(body.hl || 'en'),
        gl: String(body.gl || 'US')
      });
      return sendJson(res, 200, data);
    }

    // qCloud YouTube Notifications & Community Post Creation
    if (req.method === 'GET' && pathname === '/api/v1/notifications/unseen') {
      const hl = parsedUrl.searchParams.get('hl') || 'zh-CN';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const refresh = parsedUrl.searchParams.get('refresh') === '1';
      const data = await engine.getNotificationUnseenCount({ hl, gl, refresh });
      return sendJson(res, 200, { ok: true, ...data });
    }
    if (req.method === 'GET' && pathname === '/api/v1/notifications') {
      const hl = parsedUrl.searchParams.get('hl') || 'zh-CN';
      const gl = parsedUrl.searchParams.get('gl') || 'US';
      const refresh = parsedUrl.searchParams.get('refresh') === '1';
      const data = await engine.getNotifications({ hl, gl, refresh });
      return sendJson(res, 200, { ok: true, ...data });
    }
    if (req.method === 'POST' && pathname === '/api/v1/notifications/read') {
      const body = await readJsonBody(req);
      const data = await engine.markNotificationsRead({
        serializedInteraction: String(body.serializedInteraction || ''),
        markAll: body.markAll === true,
        hl: String(body.hl || 'zh-CN'),
        gl: String(body.gl || 'US')
      });
      return sendJson(res, 200, data);
    }
    if (req.method === 'POST' && pathname === '/api/v1/create/post') {
      const body = await readJsonBody(req);
      try {
        const data = await engine.createCommunityPost({
          text: String(body.text || ''),
          hl: String(body.hl || 'zh-CN'),
          gl: String(body.gl || 'US')
        });
        return sendJson(res, 200, data);
      } catch (postErr) {
        const code = String(postErr?.code || (postErr?.message === 'SIGN_IN_REQUIRED' ? 'SIGN_IN_REQUIRED' : 'POST_FAILED'));
        const statusCode = code === 'SIGN_IN_REQUIRED' ? 401 : (code === 'POST_NOT_AVAILABLE' ? 422 : 400);
        return sendJson(res, statusCode, {
          ok: false,
          code,
          error: postErr?.message || 'Failed to create post',
          webPostUrl: String(postErr?.webPostUrl || 'https://www.youtube.com/feed/you')
        });
      }
    }

    // Combined HLS master playlist (pairs HLS video + HLS audio into a single libmpv-playable .m3u8)
    const masterMatch = /^\/api\/v1\/stream\/([A-Za-z0-9_-]{11})\/master\.m3u8$/.exec(pathname);
    if ((req.method === 'GET' || req.method === 'HEAD') && masterMatch) {
      const maxHeight = Number(parsedUrl.searchParams.get('maxHeight') || 1080);
      const forceRefresh = parsedUrl.searchParams.get('refresh') === '1';
      const token = auth.token;
      const origin = proxyOriginFor(req);
      const data = await engine.resolveStream({ id: masterMatch[1], maxHeight, forceRefresh });
      const playlistText = buildMasterPlaylistContent(origin, data, token);
      if (!playlistText) {
        return sendJson(res, 404, { ok: false, error: 'No HLS stream available' });
      }
      const buf = Buffer.from(playlistText, 'utf8');
      res.writeHead(200, {
        'Content-Type': 'application/vnd.apple.mpegurl; charset=utf-8',
        'Content-Length': String(buf.length),
        'Cache-Control': 'no-cache'
      });
      res.end(req.method === 'HEAD' ? undefined : buf);
      return;
    }

    // Batch stream preload (resolves + RAM-warms 5-10 upcoming Shorts in parallel)
    if (req.method === 'POST' && pathname === '/api/v1/stream/preload') {
      const body = await readJsonBody(req);
      const ids = Array.isArray(body.ids) ? body.ids : [];
      const maxHeight = Number(body.maxHeight || 1080);
      const warmBytes = body.warmBytes !== undefined ? Number(body.warmBytes) : 1024 * 1024;
      const token = auth.token;
      const origin = proxyOriginFor(req);
      const { manifests, resolvedCount, warmedCount } = await engine.preloadStreams({ ids, maxHeight, warmBytes });
      const enriched = {};
      for (const [vid, data] of Object.entries(manifests)) {
        enriched[vid] = { ...data, playUrl: buildStreamPlayUrl(origin, vid, data, { maxHeight, token }) };
      }
      return sendJson(res, 200, { ok: true, manifests: enriched, resolvedCount, warmedCount, ...getHeadCacheStats() });
    }

    // Stream resolution (FastTvSolver + VISIONOS 1.02 + yt-dlp fallback + TTL cache)
    const streamMatch = /^\/api\/v1\/stream\/([A-Za-z0-9_-]{11})$/.exec(pathname);
    if (req.method === 'GET' && streamMatch) {
      const maxHeight = Number(parsedUrl.searchParams.get('maxHeight') || 1080);
      const forceRefresh = parsedUrl.searchParams.get('refresh') === '1';
      const token = auth.token;
      const origin = proxyOriginFor(req);
      const data = await engine.resolveStream({ id: streamMatch[1], maxHeight, forceRefresh });
      const playUrl = buildStreamPlayUrl(origin, streamMatch[1], data, { maxHeight, token });
      // Overlap VPS->Google TLS + byte-0 chunk fetch with the JSON response RTT to cut cold qCloud startup latency.
      // Strictly guarded by memory pressure & head-cache headroom so low-RAM nodes stay safe.
      if (!data.isLive && !data.fromCache && !isMemoryPressureHigh(0.75) && hasHeadCacheHeadroom(768 * 1024)) {
        const vTarget = data.videoUrl || data.muxedUrl;
        const aTarget = data.audioUrl;
        const cookieHdr = engine.getCookieHeader();
        setImmediate(() => {
          if (vTarget) warmMediaHead(vTarget, cookieHdr, 512 * 1024).catch(() => {});
          if (aTarget) warmMediaHead(aTarget, cookieHdr, 256 * 1024).catch(() => {});
        });
      }
      return sendJson(res, 200, { ok: true, ...data, playUrl });
    }

    return sendJson(res, 404, { ok: false, error: 'Not found' });
  } catch (err) {
    const msg = String(err?.message || err || 'Upstream error');
    if (msg === 'SIGN_IN_REQUIRED') {
      return sendJson(res, 401, { ok: false, code: 'SIGN_IN_REQUIRED', error: 'YouTube sign-in required on bridge server' });
    }
    const isClientBadReq = /^(Invalid video ID|Invalid JSON|Payload too large|Missing )/i.test(msg);
    if (isClientBadReq) {
      if (!res.headersSent && !res.destroyed) {
        return sendJson(res, 400, { ok: false, error: msg });
      }
      return;
    }
    engine.lastError = msg;
    if (!res.headersSent && !res.destroyed) {
      return sendJson(res, 502, { ok: false, error: msg });
    }
    try { res.destroy(); } catch {}
  }
  } catch (outerErr) {
    if (!res.headersSent && !res.destroyed) {
      sendJson(res, 500, { ok: false, error: String(outerErr?.message || outerErr || 'Internal error') });
    } else {
      try { res.destroy(); } catch {}
    }
  }
});

process.on('unhandledRejection', (err) => {
  console.error('[qtube-bridge] unhandledRejection:', err?.message || err);
});

// Never cut off long-running /api/v1/media/proxy video/audio Range streams after Node 22's default 5-min requestTimeout.
server.requestTimeout = 0;
server.timeout = 0;
server.keepAliveTimeout = 65_000;
server.headersTimeout = 66_000;

server.listen(PORT, BIND_HOST, () => {
  const addr = server.address();
  const actualPort = addr && typeof addr === 'object' ? addr.port : PORT;
  console.log(`[qtube-bridge] v${BRIDGE_VERSION} listening on http://${BIND_HOST}:${actualPort} (otaCapable=${OTA_CAPABLE}, otaActive=${OTA_ACTIVE})`);
});

function gracefulShutdown() {
  console.log('[qtube-bridge] shutting down...');
  tokenStore.flush();
  engine.shutdown();
  try { server.closeIdleConnections?.(); } catch (_) {}
  server.close(() => {
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on('SIGINT', gracefulShutdown);
process.on('SIGTERM', gracefulShutdown);
