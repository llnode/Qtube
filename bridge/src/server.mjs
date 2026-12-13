import http from 'node:http';
import crypto from 'node:crypto';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { YouTubeEngine } from './youtubeEngine.mjs';
import { handleMediaProxy, getHeadCacheStats } from './mediaProxy.mjs';
import { QidVault } from './qidVault.mjs';
import { ClientTokenStore, MAX_ISSUED_CLIENT_TOKENS } from './tokenStore.mjs';
import {
  MAX_OTA_BUNDLE_BYTES,
  OTA_RELOAD_EXIT_CODE,
  downloadGithubBridgeArchive,
  stageAndApplyOtaBundle,
} from './otaUpdater.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
export const BRIDGE_VERSION = '1.3.4';
const PORT = Number(process.env.PORT || 8788);
const BIND_HOST = process.env.BIND_HOST || '0.0.0.0';
const DATA_DIR = process.env.DATA_DIR || './data';
const BAKED_DIR = resolve(process.env.QTUBE_BAKED_DIR || resolve(__dirname, '..'));
const OTA_CAPABLE = process.env.QTUBE_OTA_SUPERVISED === '1';
const OTA_ACTIVE = process.env.QTUBE_OTA_ACTIVE === '1';
const BRIDGE_TOKEN = (process.env.BRIDGE_TOKEN || '').trim();
const BRIDGE_DOMAIN = (process.env.BRIDGE_DOMAIN || '').trim().replace(/^https?:\/\//i, '').replace(/\/+$/, '');
const PUBLIC_BASE_URL = (process.env.PUBLIC_BASE_URL || '').trim().replace(/\/+$/, '');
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

function authenticateRequest(req, parsedUrl, allowQueryToken = true) {
  const candidates = [];
  const bearer = extractBearerToken(req);
  if (bearer) candidates.push(bearer);
  const headerToken = String(req.headers['x-bridge-token'] || '').trim();
  if (headerToken && !candidates.includes(headerToken)) candidates.push(headerToken);
  if (allowQueryToken) {
    const queryToken = (parsedUrl.searchParams.get('token') || '').trim();
    if (queryToken && !candidates.includes(queryToken)) candidates.push(queryToken);
  }

  for (const candidate of candidates) {
    if (safeTokenEqual(candidate)) {
      return { ok: true, role: 'admin', isAdmin: true, activated: true, token: candidate, record: null };
    }
  }
  for (const candidate of candidates) {
    const record = tokenStore.findByRawToken(candidate);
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
        token: candidate,
        record
      };
    }
  }
  return { ok: false, status: 401, error: 'Unauthorized', message: '访问令牌无效或已撤销。' };
}

function extractQidTokensFromReq(req, body = null) {
  const b = body && typeof body === 'object' ? body : {};
  const qidIdToken = String(b.qidIdToken || req.headers['x-qid-id-token'] || '').trim();
  const qidAccessToken = String(b.qidAccessToken || req.headers['x-qid-access-token'] || req.headers['x-qid-token'] || '').trim();
  return { qidIdToken, qidAccessToken };
}

function readRawBody(req, maxBytes = MAX_OTA_BUNDLE_BYTES) {
  return new Promise((resolveBuf, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('payload_too_large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolveBuf(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function sendJson(res, status, payload) {
  const body = Buffer.from(JSON.stringify(payload), 'utf8');
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': String(body.length),
    'Cache-Control': 'no-store'
  });
  res.end(body);
}

async function readJsonBody(req, maxBytes = 256 * 1024) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('Body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (chunks.length === 0) {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch (err) {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', reject);
  });
}

function proxyOriginFor(req) {
  if (PUBLIC_BASE_URL) {
    return PUBLIC_BASE_URL;
  }
  const cfVisitor = String(req.headers['cf-visitor'] || '');
  const forwardedProto = String(req.headers['x-forwarded-proto'] || '').split(',')[0].trim();
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || `${BIND_HOST}:${PORT}`).split(',')[0].trim();
  let proto = forwardedProto;
  if (!proto && cfVisitor.includes('"https"')) proto = 'https';
  if (!proto && BRIDGE_DOMAIN && host.toLowerCase() === BRIDGE_DOMAIN.toLowerCase()) proto = 'https';
  if (!proto) proto = 'http';
  return `${proto}://${host}`;
}

const server = http.createServer(async (req, res) => {
  const reqStart = Date.now();
  const parsedUrl = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  const pathname = parsedUrl.pathname;
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type, X-Bridge-Token, X-QID-Token, X-QID-Id-Token, X-QID-Access-Token, X-Qtube-Device');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, HEAD, OPTIONS');
  if (req.method === 'OPTIONS') {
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
    return sendJson(res, 200, {
      ok: true,
      service: 'qtube-bridge',
      version: BRIDGE_VERSION,
      otaCapable: OTA_CAPABLE,
      otaActive: OTA_ACTIVE,
      domain: BRIDGE_DOMAIN,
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
      if (acctAuth.ok && acctAuth.activated) {
        if (acctAuth.role === 'client') tokenStore.touchUsage(acctAuth.record);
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
      const qidIdToken = String(req.headers['x-qid-id-token'] || '').trim();
      const qidAccessToken = String(req.headers['x-qid-access-token'] || req.headers['x-qid-token'] || '').trim();
      const bearerCandidate = extractBearerToken(req);
      const verified = await vault.verifyOwnerQidToken({
        qidIdToken: qidIdToken || (bearerCandidate.split('.').length === 3 ? bearerCandidate : ''),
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
      const pullAuth = authenticateRequest(req, parsedUrl, true);
      const hasBridgeToken = pullAuth.ok && pullAuth.isAdmin;
      const qidIdToken = String(body.qidIdToken || req.headers['x-qid-id-token'] || '').trim();
      const qidAccessToken = String(body.qidAccessToken || req.headers['x-qid-access-token'] || req.headers['x-qid-token'] || '').trim();
      const bearerCandidate = !pullAuth.ok ? extractBearerToken(req) : '';
      const result = await vault.authorizeAndPull({
        hasBridgeToken,
        qidIdToken: qidIdToken || (bearerCandidate.split('.').length === 3 ? bearerCandidate : ''),
        qidAccessToken: qidAccessToken || bearerCandidate,
        bridgeToken: BRIDGE_TOKEN,
        fallbackCookie: engine.getCookieHeader()
      });
      return sendJson(res, result.status, result.payload);
    } catch (err) {
      return sendJson(res, 502, { ok: false, error: String(err?.message || 'Vault pull failed') });
    }
  }

  // All other /api/v1/* routes require either Admin BRIDGE_TOKEN or an issued Same-QID Client Token
  const auth = authenticateRequest(req, parsedUrl, true);
  if (!auth.ok) {
    return sendJson(res, auth.status || 401, {
      ok: false,
      error: auth.error || 'Unauthorized',
      message: auth.message || ''
    });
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

    // Status (for client tokens: verifies QID headers when supplied, auto-activates on matching QID, blocks unactivated tokens)
    if (req.method === 'GET' && pathname === '/api/v1/status') {
      if (auth.role === 'client') {
        const { qidIdToken, qidAccessToken } = extractQidTokensFromReq(req);
        if (qidIdToken || qidAccessToken) {
          const verified = await vault.verifyOwnerQidToken({ qidIdToken, qidAccessToken });
          if (!verified.ok) {
            return sendJson(res, verified.status || 403, {
              ok: false,
              error: verified.error || 'qid_verification_failed',
              message: verified.message || ''
            });
          }
          if (verified.sub !== auth.record.ownerQidSub) {
            return sendJson(res, 403, {
              ok: false,
              error: 'qid_sub_mismatch',
              message: '当前终端登录的 QID 与签发令牌的 QID 不一致，必须使用同一个 QID 才能连接成功。'
            });
          }
          if (!auth.record.activated) {
            tokenStore.activateToken(auth.record, {
              verifiedSub: verified.sub,
              deviceName: String(req.headers['x-qtube-device'] || '').trim()
            });
          }
        } else if (!auth.record.activated) {
          return sendJson(res, 403, {
            ok: false,
            error: 'qid_activation_required',
            message: '该终端令牌尚未通过同 QID 验证，请先在当前 Qtube 登录相同的 QID 账号后再测试连接。'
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
        publicBaseUrl: PUBLIC_BASE_URL || (BRIDGE_DOMAIN ? `https://${BRIDGE_DOMAIN}` : proxyOriginFor(req)),
        httpsConfigured: Boolean(BRIDGE_DOMAIN || PUBLIC_BASE_URL.startsWith('https://') || proxyOriginFor(req).startsWith('https://')),
        uptimeSec: Math.floor((Date.now() - startedAt) / 1000),
        nodeRssMb: Math.round(process.memoryUsage().rss / (1024 * 1024)),
        tokenRole: auth.role,
        activeTokenLabel: auth.record?.label || '',
        clientTokenCount: tokenStore.count(vault.data.ownerQidSub),
        capabilities: ['home', 'shorts', 'search', 'browse', 'watch', 'stream', 'stream_preload', 'fast_tv_solver', 'comments', 'replies', 'interact', 'qid_vault', 'qid_accounts', 'https_domain', 'auto_upgrade', 'ota_upgrade', 'bounded_caches', 'client_tokens', 'qid_bound_tokens'],
        vault: vault.getPublicSummary(st.signedIn),
        defaultAccountId: acctList.defaultAccountId,
        accountCount: acctList.accounts.length,
        accounts: acctList.accounts,
        ...getHeadCacheStats(),
        ...st
      });
    }

    // All remaining routes require activated tokens when using an issued client token
    if (auth.role === 'client') {
      if (!auth.record?.activated) {
        return sendJson(res, 403, {
          ok: false,
          error: 'qid_activation_required',
          message: '该终端令牌须在登录相同 QID 的 Qtube 上激活验证后方可使用。'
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
          serverUrl: PUBLIC_BASE_URL || (BRIDGE_DOMAIN ? `https://${BRIDGE_DOMAIN}` : proxyOriginFor(req)),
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
          } else if (body.source === 'github' || Object.keys(body).length === 0) {
            bundleBuffer = await downloadGithubBridgeArchive();
          } else {
            otaUpgradeInProgress = false;
            return sendJson(res, 400, { ok: false, error: 'missing_upgrade_bundle' });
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
        sendJson(res, 200, {
          ok: true,
          mode: 'ota',
          fromVersion: BRIDGE_VERSION,
          toVersion: applied.toVersion,
          restarting: true,
        });

        setTimeout(() => {
          tokenStore.flush();
          engine.shutdown();
          server.close(() => {});
          process.exit(OTA_RELOAD_EXIT_CODE);
        }, 250);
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
        publicBaseUrl: PUBLIC_BASE_URL || (BRIDGE_DOMAIN ? `https://${BRIDGE_DOMAIN}` : proxyOriginFor(req)),
        httpsConfigured: Boolean(BRIDGE_DOMAIN || PUBLIC_BASE_URL.startsWith('https://') || proxyOriginFor(req).startsWith('https://')),
        upgradeCommand: 'curl -fsSL https://raw.githubusercontent.com/llnode/Qtube/main/bridge/install.sh | sudo bash -s -- --upgrade-service'
      });
    }

    // Session cookie sync + optional QID owner binding / logout (Admin BRIDGE_TOKEN only)
    if (req.method === 'POST' && (pathname === '/api/v1/session/sync' || pathname === '/api/v1/vault/credentials')) {
      if (!auth.isAdmin) {
        return sendJson(res, 403, { ok: false, error: 'admin_token_required', message: '仅主令牌可上传或同步云端凭据。' });
      }
      const body = await readJsonBody(req);
      let qidUser = null;
      const qidIdToken = String(body.qidIdToken || req.headers['x-qid-id-token'] || '').trim();
      const qidAccessToken = String(body.qidAccessToken || req.headers['x-qid-access-token'] || req.headers['x-qid-token'] || '').trim();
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
      const qidIdToken = String(body.qidIdToken || req.headers['x-qid-id-token'] || '').trim();
      const qidAccessToken = String(body.qidAccessToken || req.headers['x-qid-access-token'] || req.headers['x-qid-token'] || '').trim();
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

    // Combined HLS master playlist (pairs HLS video + HLS audio into a single libmpv-playable .m3u8)
    const masterMatch = /^\/api\/v1\/stream\/([A-Za-z0-9_-]{11})\/master\.m3u8$/.exec(pathname);
    if ((req.method === 'GET' || req.method === 'HEAD') && masterMatch) {
      const maxHeight = Number(parsedUrl.searchParams.get('maxHeight') || 1080);
      const token = auth.token;
      const origin = proxyOriginFor(req);
      const data = await engine.resolveStream({ id: masterMatch[1], maxHeight });
      const proxyWrap = (u) => `${origin}/api/v1/media/proxy?url=${encodeURIComponent(u)}&token=${encodeURIComponent(token)}`;
      const lines = ['#EXTM3U', '#EXT-X-VERSION:3'];
      if (data.videoIsHls && data.videoUrl) {
        if (data.hlsAudioUrl) {
          lines.push(`#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Default",DEFAULT=YES,AUTOSELECT=YES,URI="${proxyWrap(data.hlsAudioUrl)}"`);
          lines.push(`#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x${data.height || 1080},AUDIO="aud"`);
        } else {
          lines.push(`#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x${data.height || 1080}`);
        }
        lines.push(proxyWrap(data.videoUrl));
      } else if (data.hlsUrl) {
        lines.push('#EXT-X-STREAM-INF:BANDWIDTH=4000000');
        lines.push(proxyWrap(data.hlsUrl));
      } else {
        return sendJson(res, 404, { ok: false, error: 'No HLS stream available' });
      }
      const buf = Buffer.from(lines.join('\n') + '\n', 'utf8');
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
        let playUrl = '';
        if (data.isLive && data.hlsUrl) {
          playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.hlsUrl)}&token=${encodeURIComponent(token)}`;
        } else if (data.videoIsHls && data.videoUrl) {
          playUrl = `${origin}/api/v1/stream/${vid}/master.m3u8?maxHeight=${maxHeight}&token=${encodeURIComponent(token)}`;
        } else if (data.muxedUrl) {
          playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.muxedUrl)}&token=${encodeURIComponent(token)}`;
        } else if (data.videoUrl) {
          playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.videoUrl)}&token=${encodeURIComponent(token)}`;
        }
        enriched[vid] = { ...data, playUrl };
      }
      return sendJson(res, 200, { ok: true, manifests: enriched, resolvedCount, warmedCount, ...getHeadCacheStats() });
    }

    // Stream resolution (yt-dlp + TTL cache)
    const streamMatch = /^\/api\/v1\/stream\/([A-Za-z0-9_-]{11})$/.exec(pathname);
    if (req.method === 'GET' && streamMatch) {
      const maxHeight = Number(parsedUrl.searchParams.get('maxHeight') || 1080);
      const token = auth.token;
      const origin = proxyOriginFor(req);
      const data = await engine.resolveStream({ id: streamMatch[1], maxHeight });
      let playUrl = '';
      if (data.isLive && data.hlsUrl) {
        playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.hlsUrl)}&token=${encodeURIComponent(token)}`;
      } else if (data.videoIsHls && data.videoUrl) {
        playUrl = `${origin}/api/v1/stream/${streamMatch[1]}/master.m3u8?maxHeight=${maxHeight}&token=${encodeURIComponent(token)}`;
      } else if (data.muxedUrl) {
        playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.muxedUrl)}&token=${encodeURIComponent(token)}`;
      } else if (data.videoUrl) {
        playUrl = `${origin}/api/v1/media/proxy?url=${encodeURIComponent(data.videoUrl)}&token=${encodeURIComponent(token)}`;
      }
      return sendJson(res, 200, { ok: true, ...data, playUrl });
    }

    return sendJson(res, 404, { ok: false, error: 'Not found' });
  } catch (err) {
    const msg = String(err?.message || err || 'Upstream error');
    if (msg === 'SIGN_IN_REQUIRED') {
      return sendJson(res, 401, { ok: false, code: 'SIGN_IN_REQUIRED', error: 'YouTube sign-in required on bridge server' });
    }
    engine.lastError = msg;
    return sendJson(res, 502, { ok: false, error: msg });
  }
});

server.listen(PORT, BIND_HOST, () => {
  console.log(`[qtube-bridge] v${BRIDGE_VERSION} listening on http://${BIND_HOST}:${PORT} (otaCapable=${OTA_CAPABLE}, otaActive=${OTA_ACTIVE})`);
});

function gracefulShutdown() {
  console.log('[qtube-bridge] shutting down...');
  tokenStore.flush();
  engine.shutdown();
  server.close(() => {
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on('SIGINT', gracefulShutdown);
process.on('SIGTERM', gracefulShutdown);
