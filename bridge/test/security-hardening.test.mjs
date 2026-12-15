import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { spawn, execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');

const YOUTUBEI_MOCK_IMPORT =
  'data:text/javascript,' +
  encodeURIComponent(
    `import { registerHooks } from 'node:module';
const mockSrc = 'export class Innertube { static async create() { return {}; } } export const Log = { Level: { NONE: 0 }, setLevel() {} };';
registerHooks({
  resolve(specifier, ctx, next) {
    if (specifier === 'youtubei.js') {
      return { shortCircuit: true, url: 'data:text/javascript,' + encodeURIComponent(mockSrc) };
    }
    return next(specifier, ctx);
  }
});`
  );

function b64url(input) {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(String(input), 'utf8');
  return buf.toString('base64').replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_');
}

function createRsaIdTokenIssuer() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = publicKey.export({ format: 'jwk' });
  jwk.kid = 'test-qid-key-1';
  jwk.use = 'sig';
  jwk.alg = 'RS256';
  return {
    jwk,
    signJwt({ sub, iss, aud = 'qid_app_qtube', expOffsetSec = 600, name = 'Test User', email = 'user@example.com', typ = 'JWT' }) {
      const header = b64url(JSON.stringify({ alg: 'RS256', typ, kid: jwk.kid }));
      const now = Math.floor(Date.now() / 1000);
      const payload = b64url(
        JSON.stringify({
          iss,
          sub,
          aud,
          name,
          email,
          iat: now,
          exp: now + expOffsetSec,
        })
      );
      const signingInput = `${header}.${payload}`;
      const sig = crypto.sign('sha256', Buffer.from(signingInput, 'utf8'), privateKey);
      return `${signingInput}.${b64url(sig)}`;
    },
  };
}

async function startMockOidc(jwk, tokenToSub = {}) {
  const userinfoCalls = [];
  let srv;
  srv = createServer((req, res) => {
    const urlPath = (req.url || '/').split('?')[0];
    if (urlPath === '/.well-known/jwks.json') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ keys: [jwk] }));
      return;
    }
    if (urlPath === '/oauth2/userinfo') {
      const auth = String(req.headers.authorization || '');
      const tok = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
      userinfoCalls.push(tok);
      const mapped = tokenToSub[tok];
      if (!mapped) {
        res.writeHead(401, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'invalid_token' }));
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(mapped));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  const port = srv.address().port;
  return {
    issuer: `http://127.0.0.1:${port}`,
    userinfoCalls,
    async close() {
      await new Promise((r) => srv.close(r));
    },
  };
}

async function startBridgeServer(extraEnv = {}, { ownerQidSub = '', clientTokens = null } = {}) {
  const dataDir = mkdtempSync(join(tmpdir(), 'qtube-sec-test-'));
  if (ownerQidSub) {
    writeFileSync(
      join(dataDir, 'vault.json'),
      JSON.stringify({
        ownerQidSub,
        ownerQidName: 'Owner',
        ownerQidEmail: 'owner@example.com',
        ownerQidAvatar: '',
        boundAt: Date.now(),
        updatedAt: Date.now(),
        sourceDevice: 'test',
        proxyMedia: true,
        maxHeight: 1080,
        account: { name: 'YT Owner', handle: '@ytowner', avatar: '' },
        cookieEnc: '',
      }),
      'utf8'
    );
  }
  if (Array.isArray(clientTokens)) {
    writeFileSync(
      join(dataDir, 'client-tokens.json'),
      JSON.stringify({ version: 1, tokens: clientTokens }),
      'utf8'
    );
  }

  const token = 'qtb_security_hardening_master_token_123456';
  const child = spawn(process.execPath, ['--import', YOUTUBEI_MOCK_IMPORT, 'src/server.mjs'], {
    cwd: BRIDGE_DIR,
    env: {
      ...process.env,
      PORT: '0',
      BIND_HOST: '127.0.0.1',
      DATA_DIR: dataDir,
      BRIDGE_TOKEN: token,
      ...extraEnv,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });

  const baseUrl = await new Promise((resolveUrl, rejectUrl) => {
    let logs = '';
    const timer = setTimeout(() => rejectUrl(new Error(`Server start timeout:\n${logs}`)), 8000);
    const onData = (chunk) => {
      logs += chunk.toString('utf8');
      const m = /listening on (http:\/\/[^\s]+)/.exec(logs);
      if (m) {
        clearTimeout(timer);
        resolveUrl(m[1]);
      }
    };
    child.stdout.on('data', onData);
    child.stderr.on('data', onData);
    child.once('exit', (code) => {
      clearTimeout(timer);
      rejectUrl(new Error(`Server exited early (${code}):\n${logs}`));
    });
  });

  return {
    baseUrl,
    token,
    dataDir,
    async close() {
      child.kill('SIGTERM');
      await new Promise((r) => child.once('exit', r));
      rmSync(dataDir, { recursive: true, force: true });
    },
  };
}

function sha256Hex(raw) {
  return crypto.createHash('sha256').update(String(raw || ''), 'utf8').digest('hex');
}

test('Gap 1: JSON /api/v1/* endpoints reject URL ?token= by default while media/proxy and master.m3u8 allow it', async () => {
  const srv = await startBridgeServer();
  try {
    const q = encodeURIComponent(srv.token);

    // JSON endpoints MUST reject ?token= when no Authorization / X-Bridge-Token header is sent
    const jsonEndpoints = [
      { method: 'GET', path: `/api/v1/status?token=${q}` },
      { method: 'GET', path: `/api/v1/version?token=${q}` },
      { method: 'GET', path: `/api/v1/feed/home?token=${q}` },
      { method: 'GET', path: `/api/v1/stream/dQw4w9WgXcQ?token=${q}` },
      { method: 'POST', path: `/api/v1/stream/preload?token=${q}`, body: '{}' },
      { method: 'POST', path: `/api/v1/session/pull?token=${q}`, body: '{}' },
      { method: 'GET', path: `/api/v1/vault/credentials?token=${q}` },
      { method: 'GET', path: `/api/v1/tokens?token=${q}` },
    ];
    for (const ep of jsonEndpoints) {
      const resp = await fetch(`${srv.baseUrl}${ep.path}`, {
        method: ep.method,
        headers: ep.body ? { 'Content-Type': 'application/json' } : undefined,
        body: ep.body,
      });
      assert.equal(resp.status, 401, `Expected 401 for query token on ${ep.method} ${ep.path}, got ${resp.status}`);
    }

    const qidAccountsUnbound = await fetch(`${srv.baseUrl}/api/v1/qid/accounts?token=${q}`);
    assert.equal(qidAccountsUnbound.status, 403, 'Expected 403 qid_not_bound_on_vps for query token on /api/v1/qid/accounts');

    // Header auth (Authorization: Bearer and X-Bridge-Token) continues working 100%
    const bearerStatus = await fetch(`${srv.baseUrl}/api/v1/status`, {
      headers: { Authorization: `Bearer ${srv.token}` },
    });
    assert.equal(bearerStatus.status, 200);

    const xBridgeStatus = await fetch(`${srv.baseUrl}/api/v1/status`, {
      headers: { 'X-Bridge-Token': srv.token },
    });
    assert.equal(xBridgeStatus.status, 200);

    const pullHeader = await fetch(`${srv.baseUrl}/api/v1/session/pull`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${srv.token}`, 'Content-Type': 'application/json' },
      body: '{}',
    });
    assert.equal(pullHeader.status, 200);

    // Media proxy route MUST still accept ?token= (returns 403 Host not allowed for evil.example, proving auth succeeded!)
    const mediaBlockedHost = await fetch(
      `${srv.baseUrl}/api/v1/media/proxy?url=${encodeURIComponent('https://evil.example.com/a.mp4')}&token=${q}`
    );
    assert.equal(mediaBlockedHost.status, 403);
    const mediaBody = await mediaBlockedHost.json();
    assert.equal(mediaBody.error, 'Host not allowed');

    const mediaBadTok = await fetch(
      `${srv.baseUrl}/api/v1/media/proxy?url=${encodeURIComponent('https://evil.example.com/a.mp4')}&token=wrong_token`
    );
    assert.equal(mediaBadTok.status, 401);

    // master.m3u8 route MUST also accept ?token= (passes auth; returns 502/404 from mocked engine rather than 401)
    const masterRes = await fetch(`${srv.baseUrl}/api/v1/stream/dQw4w9WgXcQ/master.m3u8?maxHeight=1080&token=${q}`);
    assert.notEqual(masterRes.status, 401, 'master.m3u8 must allow query ?token= for libmpv/AVPlayer');
    const masterHeadRes = await fetch(`${srv.baseUrl}/api/v1/stream/dQw4w9WgXcQ/master.m3u8?maxHeight=1080&token=${q}`, {
      method: 'HEAD',
    });
    assert.notEqual(masterHeadRes.status, 401, 'HEAD master.m3u8 must allow query ?token=');
  } finally {
    await srv.close();
  }

  // With QID bound on vault, /api/v1/qid/accounts?token=... MUST reject with 401
  const srvBound = await startBridgeServer({}, { ownerQidSub: 'qid_owner_1' });
  try {
    const q = encodeURIComponent(srvBound.token);
    const qidAccountsBound = await fetch(`${srvBound.baseUrl}/api/v1/qid/accounts?token=${q}`);
    assert.equal(qidAccountsBound.status, 401);
  } finally {
    await srvBound.close();
  }
});

test('Gap 1 compat: ALLOW_LEGACY_QUERY_TOKEN=1 preserves query ?token= compatibility for legacy clients', async () => {
  const srv = await startBridgeServer({ ALLOW_LEGACY_QUERY_TOKEN: '1' });
  try {
    const q = encodeURIComponent(srv.token);
    const statusRes = await fetch(`${srv.baseUrl}/api/v1/status?token=${q}`);
    assert.equal(statusRes.status, 200);
    const pullRes = await fetch(`${srv.baseUrl}/api/v1/session/pull?token=${q}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{}',
    });
    assert.equal(pullRes.status, 200);
  } finally {
    await srv.close();
  }
});

test('Gap 2: CORS removes global wildcard *, allows only PUBLIC_BASE_URL / BRIDGE_DOMAIN / CORS_ALLOW_ORIGIN', async () => {
  // 2a. Default (no PUBLIC_BASE_URL, no BRIDGE_DOMAIN, no CORS_ALLOW_ORIGIN)
  const srvDefault = await startBridgeServer({ PUBLIC_BASE_URL: '', BRIDGE_DOMAIN: '', CORS_ALLOW_ORIGIN: '' });
  try {
    const noOrigin = await fetch(`${srvDefault.baseUrl}/api/v1/health`);
    assert.equal(noOrigin.status, 200);
    assert.equal(noOrigin.headers.get('access-control-allow-origin'), null);

    const evilGet = await fetch(`${srvDefault.baseUrl}/api/v1/health`, {
      headers: { Origin: 'https://evil.example' },
    });
    assert.equal(evilGet.status, 200);
    assert.equal(evilGet.headers.get('access-control-allow-origin'), null);

    const evilOpts = await fetch(`${srvDefault.baseUrl}/api/v1/status`, {
      method: 'OPTIONS',
      headers: { Origin: 'https://evil.example' },
    });
    assert.equal(evilOpts.status, 403);
    assert.equal(evilOpts.headers.get('access-control-allow-origin'), null);
  } finally {
    await srvDefault.close();
  }

  // 2b. PUBLIC_BASE_URL + explicit CORS_ALLOW_ORIGIN reflect exact allowed origin with Vary: Origin
  const srvScoped = await startBridgeServer({
    PUBLIC_BASE_URL: 'https://cloud.example.com/qtube',
    BRIDGE_DOMAIN: 'cloud.example.com',
    CORS_ALLOW_ORIGIN: 'https://console.example.org',
  });
  try {
    const sameOrigin = await fetch(`${srvScoped.baseUrl}/api/v1/health`, {
      headers: { Origin: 'https://cloud.example.com' },
    });
    assert.equal(sameOrigin.status, 200);
    assert.equal(sameOrigin.headers.get('access-control-allow-origin'), 'https://cloud.example.com');
    assert.match(String(sameOrigin.headers.get('vary') || ''), /Origin/i);

    const explicitOrigin = await fetch(`${srvScoped.baseUrl}/api/v1/status`, {
      method: 'OPTIONS',
      headers: { Origin: 'https://console.example.org' },
    });
    assert.equal(explicitOrigin.status, 204);
    assert.equal(explicitOrigin.headers.get('access-control-allow-origin'), 'https://console.example.org');

    const crossOrigin = await fetch(`${srvScoped.baseUrl}/api/v1/health`, {
      headers: { Origin: 'https://attacker.example' },
    });
    assert.equal(crossOrigin.headers.get('access-control-allow-origin'), null);
  } finally {
    await srvScoped.close();
  }
});

test('Gap 3: Secondary client tokens verify X-QID-Token continuously, preserve activated transition, and enforce strict mode when enabled', async () => {
  const issuerTool = createRsaIdTokenIssuer();
  const oidc = await startMockOidc(issuerTool.jwk, {
    acc_owner: { sub: 'qid_owner_1', name: 'Owner', email: 'owner@example.com' },
    acc_other: { sub: 'qid_other_2', name: 'Other', email: 'other@example.com' },
  });

  const ownerJwt = issuerTool.signJwt({ sub: 'qid_owner_1', iss: oidc.issuer });
  const otherJwt = issuerTool.signJwt({ sub: 'qid_other_2', iss: oidc.issuer });
  const expiredOwnerJwt = issuerTool.signJwt({ sub: 'qid_owner_1', iss: oidc.issuer, expOffsetSec: -120 });

  // Pre-seed a legacy activated client token with lastQidVerifiedAt=0 (simulating existing activated client before upgrade)
  const legacyRawTok = 'qtc_' + 'a'.repeat(48);
  const legacyRecord = {
    id: 'tok_legacy01',
    label: 'Legacy Activated Pad',
    prefix: 'qtc_aaaa…aaaa',
    hash: sha256Hex(legacyRawTok),
    ownerQidSub: 'qid_owner_1',
    activated: true,
    activatedAt: Date.now() - 86400_000,
    activatedDevice: 'MatePad Legacy',
    createdAt: Date.now() - 86400_000,
    lastUsedAt: Date.now() - 3600_000,
    createdBy: 'Phone',
  };

  // 3a. Smooth transition mode (default REQUIRE_CLIENT_QID_REVERIFY=0)
  const srv = await startBridgeServer(
    {
      QID_ISSUER: oidc.issuer,
      QID_USERINFO_CACHE_TTL_MS: '0',
    },
    { ownerQidSub: 'qid_owner_1', clientTokens: [legacyRecord] }
  );
  try {
    // Issue a brand new client token with Master BRIDGE_TOKEN + Owner QID
    const created = await (
      await fetch(`${srv.baseUrl}/api/v1/tokens`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${srv.token}`,
          'X-QID-Token': ownerJwt,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ label: 'New Phone' }),
      })
    ).json();
    assert.equal(created.ok, true);
    assert.ok(created.token.startsWith('qtc_'));
    const newClientTok = created.token;

    // Unactivated token cannot call /version without QID activation
    const unactivatedRes = await fetch(`${srv.baseUrl}/api/v1/version`, {
      headers: { Authorization: `Bearer ${newClientTok}` },
    });
    assert.equal(unactivatedRes.status, 403);

    // Activate via /api/v1/tokens/activate with matching X-QID-Token (RSA JWT verified via JWKS, 0 userinfo calls!)
    const callsBeforeActivate = oidc.userinfoCalls.length;
    const actRes = await fetch(`${srv.baseUrl}/api/v1/tokens/activate`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${newClientTok}`,
        'X-QID-Token': ownerJwt,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ deviceName: 'Mate 70' }),
    });
    assert.equal(actRes.status, 200);
    const actJson = await actRes.json();
    assert.equal(actJson.activated, true);
    assert.ok(actJson.item.lastQidVerifiedAt > 0);
    assert.equal(oidc.userinfoCalls.length, callsBeforeActivate, 'RSA id_token in X-QID-Token should verify via JWKS without userinfo');

    // Activated token with valid matching X-QID-Token succeeds on /version, /status, and /qid/accounts
    for (const ep of ['/api/v1/version', '/api/v1/status', '/api/v1/qid/accounts']) {
      const okRes = await fetch(`${srv.baseUrl}${ep}`, {
        headers: {
          Authorization: `Bearer ${newClientTok}`,
          'X-QID-Token': ownerJwt,
        },
      });
      assert.equal(okRes.status, 200, `Expected 200 on ${ep} with matching X-QID-Token`);
    }

    // Activated token with MISMATCHED QID in X-QID-Token MUST BE REJECTED across all routes!
    for (const ep of ['/api/v1/version', '/api/v1/status', '/api/v1/qid/accounts']) {
      const mismatchJwtRes = await fetch(`${srv.baseUrl}${ep}`, {
        headers: {
          Authorization: `Bearer ${newClientTok}`,
          'X-QID-Token': otherJwt,
        },
      });
      assert.equal(mismatchJwtRes.status, 403, `Expected 403 on ${ep} with mismatched QID JWT`);

      const mismatchAccRes = await fetch(`${srv.baseUrl}${ep}`, {
        headers: {
          Authorization: `Bearer ${newClientTok}`,
          'X-QID-Token': 'acc_other',
        },
      });
      assert.equal(mismatchAccRes.status, 403, `Expected 403 on ${ep} with mismatched QID access token`);

      const invalidRes = await fetch(`${srv.baseUrl}${ep}`, {
        headers: {
          Authorization: `Bearer ${newClientTok}`,
          'X-QID-Token': 'invalid_qid_tok',
        },
      });
      assert.equal(invalidRes.status, 401, `Expected 401 on ${ep} with invalid X-QID-Token`);
    }

    // Expired id_token alone is rejected, while expired id_token + valid access_token falls back seamlessly
    const expiredOnly = await fetch(`${srv.baseUrl}/api/v1/version`, {
      headers: {
        Authorization: `Bearer ${newClientTok}`,
        'X-QID-Token': expiredOwnerJwt,
      },
    });
    assert.equal(expiredOnly.status, 401);

    const fallbackOk = await fetch(`${srv.baseUrl}/api/v1/version`, {
      headers: {
        Authorization: `Bearer ${newClientTok}`,
        'X-QID-Id-Token': expiredOwnerJwt,
        'X-QID-Token': 'acc_owner',
      },
    });
    assert.equal(fallbackOk.status, 200);

    // Smooth transition: existing already-activated device omitting X-QID-Token stays connected!
    const legacyOk = await fetch(`${srv.baseUrl}/api/v1/version`, {
      headers: { Authorization: `Bearer ${legacyRawTok}` },
    });
    assert.equal(legacyOk.status, 200);
    const legacyAccts = await fetch(`${srv.baseUrl}/api/v1/qid/accounts`, {
      headers: { Authorization: `Bearer ${legacyRawTok}` },
    });
    assert.equal(legacyAccts.status, 200);
  } finally {
    await srv.close();
  }

  // 3b. Strict mode (REQUIRE_CLIENT_QID_REVERIFY=1)
  const verifiedRecord = {
    ...legacyRecord,
    id: 'tok_verified01',
    lastQidVerifiedAt: Date.now(),
  };
  const srvStrict = await startBridgeServer(
    {
      QID_ISSUER: oidc.issuer,
      REQUIRE_CLIENT_QID_REVERIFY: '1',
      QID_USERINFO_CACHE_TTL_MS: '0',
    },
    { ownerQidSub: 'qid_owner_1', clientTokens: [verifiedRecord] }
  );
  try {
    // Master BRIDGE_TOKEN still works 100% without X-QID-Token
    const masterOk = await fetch(`${srvStrict.baseUrl}/api/v1/status`, {
      headers: { Authorization: `Bearer ${srvStrict.token}` },
    });
    assert.equal(masterOk.status, 200);
    const masterJson = await masterOk.json();
    assert.equal(masterJson.qidReverifyRequired, true);

    // Secondary token WITHOUT X-QID-Token is rejected on JSON routes
    for (const ep of ['/api/v1/version', '/api/v1/status', '/api/v1/qid/accounts']) {
      const noQidRes = await fetch(`${srvStrict.baseUrl}${ep}`, {
        headers: { Authorization: `Bearer ${legacyRawTok}` },
      });
      assert.equal(noQidRes.status, 403);
      const errBody = await noQidRes.json();
      assert.equal(errBody.error, 'qid_reverify_required');
    }

    // Secondary token WITH valid X-QID-Token succeeds on JSON routes
    const withQidOk = await fetch(`${srvStrict.baseUrl}/api/v1/version`, {
      headers: {
        Authorization: `Bearer ${legacyRawTok}`,
        'X-QID-Token': ownerJwt,
      },
    });
    assert.equal(withQidOk.status, 200);

    // Media proxy URL ?token=<verified client token> continues working for Image()/libmpv
    const mediaRes = await fetch(
      `${srvStrict.baseUrl}/api/v1/media/proxy?url=${encodeURIComponent('https://evil.example.com/a.mp4')}&token=${encodeURIComponent(legacyRawTok)}`
    );
    assert.equal(mediaRes.status, 403);
    assert.equal((await mediaRes.json()).error, 'Host not allowed');
  } finally {
    await srvStrict.close();
    await oidc.close();
  }
});

test('Gap 4: docker-compose.yml, .env.example, and install.sh converge shared-gateway BRIDGE_BIND_ADDR=127.0.0.1 while retaining 0.0.0.0 for standalone IP mode', () => {
  const composeText = readFileSync(join(BRIDGE_DIR, 'docker-compose.yml'), 'utf8');
  assert.match(composeText, /\$\{BRIDGE_BIND_ADDR:-0\.0\.0\.0\}:\$\{BRIDGE_PORT:-8788\}:8788/);
  assert.match(composeText, /CORS_ALLOW_ORIGIN=\$\{CORS_ALLOW_ORIGIN:-\}/);
  assert.match(composeText, /ALLOW_LEGACY_QUERY_TOKEN=\$\{ALLOW_LEGACY_QUERY_TOKEN:-0\}/);
  assert.match(composeText, /REQUIRE_CLIENT_QID_REVERIFY=\$\{REQUIRE_CLIENT_QID_REVERIFY:-0\}/);

  const envExample = readFileSync(join(BRIDGE_DIR, '.env.example'), 'utf8');
  assert.match(envExample, /^BRIDGE_BIND_ADDR=0\.0\.0\.0$/m);
  assert.match(envExample, /^CORS_ALLOW_ORIGIN=$/m);
  assert.match(envExample, /^ALLOW_LEGACY_QUERY_TOKEN=0$/m);
  assert.match(envExample, /^REQUIRE_CLIENT_QID_REVERIFY=0$/m);

  // Verify install.sh syntax is clean
  execFileSync('bash', ['-n', join(BRIDGE_DIR, 'install.sh')], { stdio: 'pipe' });

  const installText = readFileSync(join(BRIDGE_DIR, 'install.sh'), 'utf8');
  assert.match(installText, /if \[ "\$SHARED_GATEWAY" = "1" \]; then[\s\S]*?upsert_env "BRIDGE_BIND_ADDR" "127\.0\.0\.1"/);
  assert.match(installText, /upsert_env "BRIDGE_BIND_ADDR" "0\.0\.0\.0"/);
});
