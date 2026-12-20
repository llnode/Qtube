import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stageAndApplyOtaBundle } from '../src/otaUpdater.mjs';
import {
  buildMasterPlaylistContent,
  buildMasterPlaylistUrl,
  buildMediaProxyUrl,
  buildProxyOrigin,
  buildStreamPlayUrl,
  normalizeForwardedPrefix,
} from '../src/publicUrl.mjs';
import { rewriteHlsPlaylist } from '../src/mediaProxy.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');

test('normalizeForwardedPrefix handles single, trailing slash, comma-separated, and root prefixes', () => {
  assert.equal(normalizeForwardedPrefix('/qtube'), '/qtube');
  assert.equal(normalizeForwardedPrefix('/qtube/'), '/qtube');
  assert.equal(normalizeForwardedPrefix('qtube'), '/qtube');
  assert.equal(normalizeForwardedPrefix('/qtube, /other'), '/qtube');
  assert.equal(normalizeForwardedPrefix(['/qtube/']), '/qtube');
  assert.equal(normalizeForwardedPrefix('/'), '');
  assert.equal(normalizeForwardedPrefix('///'), '');
  assert.equal(normalizeForwardedPrefix(''), '');
  assert.equal(normalizeForwardedPrefix(undefined), '');
  assert.equal(normalizeForwardedPrefix('/qtube/../admin?x=1'), '/qtube/admin');
});

test('buildProxyOrigin prioritizes PUBLIC_BASE_URL over X-Forwarded-* headers', () => {
  const req = {
    headers: {
      host: 'internal:8788',
      'x-forwarded-proto': 'http',
      'x-forwarded-host': 'other.example.com',
      'x-forwarded-prefix': '/other',
    },
  };
  assert.equal(
    buildProxyOrigin(req, {
      publicBaseUrl: 'https://cloud.example.com/qtube/',
      bridgeDomain: 'cloud.example.com',
    }),
    'https://cloud.example.com/qtube'
  );
});

test('buildProxyOrigin combines X-Forwarded-Proto, X-Forwarded-Host, and X-Forwarded-Prefix when PUBLIC_BASE_URL is unset', () => {
  const req = {
    headers: {
      host: 'qtube-bridge:8788',
      'x-forwarded-proto': 'https',
      'x-forwarded-host': 'cloud.example.com',
      'x-forwarded-prefix': '/qtube',
    },
  };
  assert.equal(
    buildProxyOrigin(req, {
      publicBaseUrl: '',
      bridgeDomain: 'cloud.example.com',
    }),
    'https://cloud.example.com/qtube'
  );
  assert.equal(
    buildProxyOrigin(req, {
      publicBaseUrl: '',
      bridgeDomain: 'cloud.example.com',
      preferBridgeDomainWhenNoForwardedHost: true,
    }),
    'https://cloud.example.com/qtube'
  );
});

test('buildProxyOrigin remains 100% compatible with root-path requests and internal status calls', () => {
  const rootReq = {
    headers: {
      host: 'qtube-bridge:8788',
      'x-forwarded-proto': 'https',
      'x-forwarded-host': 'yt.example.com',
    },
  };
  assert.equal(
    buildProxyOrigin(rootReq, { publicBaseUrl: '', bridgeDomain: 'yt.example.com' }),
    'https://yt.example.com'
  );

  const cfVisitorReq = {
    headers: {
      host: 'cloud.example.com',
      'cf-visitor': '{"scheme":"https"}',
      'x-forwarded-prefix': '/qtube/',
    },
  };
  assert.equal(
    buildProxyOrigin(cfVisitorReq, { publicBaseUrl: '', bridgeDomain: '' }),
    'https://cloud.example.com/qtube'
  );

  const internalReq = {
    headers: {
      host: 'qtube-bridge:8788',
    },
  };
  assert.equal(
    buildProxyOrigin(internalReq, {
      publicBaseUrl: '',
      bridgeDomain: 'yt.example.com',
      preferBridgeDomainWhenNoForwardedHost: true,
    }),
    'https://yt.example.com'
  );
});

test('master.m3u8, media/proxy, and playUrl helpers embed /qtube subpath without double slashes', () => {
  const origin = 'https://cloud.example.com/qtube/';
  const token = 'qtb_test_token_0123456789';

  const masterUrl = buildMasterPlaylistUrl(origin, 'dQw4w9WgXcQ', 1080, token);
  assert.equal(
    masterUrl,
    'https://cloud.example.com/qtube/api/v1/stream/dQw4w9WgXcQ/master.m3u8?maxHeight=1080&token=qtb_test_token_0123456789'
  );

  const vodPlayUrl = buildStreamPlayUrl(
    origin,
    'dQw4w9WgXcQ',
    { videoIsHls: true, videoUrl: 'https://manifest.googlevideo.com/api/manifest/hls_playlist/foo.m3u8' },
    { maxHeight: 1080, token }
  );
  assert.equal(vodPlayUrl, masterUrl);

  const livePlayUrl = buildStreamPlayUrl(
    origin,
    'live1234567',
    { isLive: true, hlsUrl: 'https://manifest.googlevideo.com/api/manifest/hls_playlist/live.m3u8' },
    { maxHeight: 1080, token }
  );
  assert.ok(livePlayUrl.startsWith('https://cloud.example.com/qtube/api/v1/media/proxy?url='));

  const playlist = buildMasterPlaylistContent(
    origin,
    {
      videoIsHls: true,
      height: 1080,
      videoUrl: 'https://manifest.googlevideo.com/api/manifest/hls_playlist/video.m3u8',
      hlsAudioUrl: 'https://manifest.googlevideo.com/api/manifest/hls_playlist/audio.m3u8',
    },
    token
  );
  assert.ok(playlist.includes('URI="https://cloud.example.com/qtube/api/v1/media/proxy?url='));
  assert.ok(playlist.includes('\nhttps://cloud.example.com/qtube/api/v1/media/proxy?url='));
});

test('rewriteHlsPlaylist preserves /qtube subpath on segment, key, and map URIs', () => {
  const body = [
    '#EXTM3U',
    '#EXT-X-VERSION:6',
    '#EXT-X-MAP:URI="https://rr1---sn.googlevideo.com/init.mp4"',
    '#EXTINF:2.000,',
    'seg_001.ts',
    '#EXTINF:2.000,',
    'https://evil.example.net/ignore.ts',
  ].join('\n');

  const rewritten = rewriteHlsPlaylist(
    body,
    'https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8',
    'https://cloud.example.com/qtube/',
    'qtb_tok'
  );
  assert.ok(
    rewritten.includes('#EXT-X-MAP:URI="https://cloud.example.com/qtube/api/v1/media/proxy?url=https%3A%2F%2Frr1---sn.googlevideo.com%2Finit.mp4&token=qtb_tok"')
  );
  assert.ok(
    rewritten.includes('https://cloud.example.com/qtube/api/v1/media/proxy?url=https%3A%2F%2Fmanifest.googlevideo.com%2Fapi%2Fmanifest%2Fhls_playlist%2Fseg_001.ts&token=qtb_tok')
  );
  assert.ok(rewritten.includes('\nhttps://evil.example.net/ignore.ts'));

  const rootRewritten = rewriteHlsPlaylist(
    '#EXTM3U\nseg_001.ts',
    'https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8',
    'https://yt.example.com',
    'qtb_tok'
  );
  assert.ok(rootRewritten.includes('\nhttps://yt.example.com/api/v1/media/proxy?url='));
});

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

async function startBridgeProcess(extraEnv, { ownerQidSub = '' } = {}) {
  const dataDir = mkdtempSync(join(tmpdir(), 'qtube-bridge-test-'));
  if (ownerQidSub) {
    writeFileSync(
      join(dataDir, 'vault.json'),
      JSON.stringify({
        ownerQidSub,
        ownerQidName: 'Test Owner',
        ownerQidEmail: 'owner@example.com',
        ownerQidAvatar: '',
        boundAt: Date.now(),
        updatedAt: Date.now(),
        sourceDevice: 'test',
        proxyMedia: true,
        maxHeight: 1080,
        account: null,
        cookieEnc: '',
      }),
      'utf8'
    );
  }
  const token = 'qtb_integration_test_token_123456';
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
    const timer = setTimeout(() => {
      rejectUrl(new Error(`Server start timeout:\n${logs}`));
    }, 8000);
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
    async close() {
      child.kill('SIGTERM');
      await new Promise((r) => child.once('exit', r));
      rmSync(dataDir, { recursive: true, force: true });
    },
  };
}

test('server.mjs /health, /status, and /version honor X-Forwarded-Prefix when PUBLIC_BASE_URL is unset', async () => {
  const srv = await startBridgeProcess({
    BRIDGE_DOMAIN: 'cloud.example.com',
    PUBLIC_BASE_URL: '',
  });
  try {
    const fwdHeaders = {
      Authorization: `Bearer ${srv.token}`,
      'X-Forwarded-Proto': 'https',
      'X-Forwarded-Host': 'cloud.example.com',
      'X-Forwarded-Prefix': '/qtube',
    };

    const health = await (await fetch(`${srv.baseUrl}/api/v1/health`, { headers: fwdHeaders })).json();
    assert.equal(health.ok, true);
    assert.equal(health.publicBaseUrl, 'https://cloud.example.com/qtube');

    const status = await (await fetch(`${srv.baseUrl}/api/v1/status`, { headers: fwdHeaders })).json();
    assert.equal(status.ok, true);
    assert.equal(status.publicBaseUrl, 'https://cloud.example.com/qtube');
    assert.equal(status.httpsConfigured, true);
    assert.ok(Array.isArray(status.capabilities) && status.capabilities.includes('translate'));

    // /api/v1/translate requires auth and validates non-empty text/targetLang
    const unauthTr = await fetch(`${srv.baseUrl}/api/v1/translate`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hello', targetLang: 'zh-CN' }),
    });
    assert.equal(unauthTr.status, 401);

    const badTr = await fetch(`${srv.baseUrl}/api/v1/translate`, {
      method: 'POST',
      headers: { ...fwdHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: '   ', targetLang: 'zh-CN' }),
    });
    assert.equal(badTr.status, 400);

    const ver = await (await fetch(`${srv.baseUrl}/api/v1/version`, { headers: fwdHeaders })).json();
    assert.equal(ver.ok, true);
    assert.equal(ver.publicBaseUrl, 'https://cloud.example.com/qtube');

    // Root-path headers remain backward compatible without /qtube
    const rootStatus = await (await fetch(`${srv.baseUrl}/api/v1/status`, {
      headers: {
        Authorization: `Bearer ${srv.token}`,
        'X-Forwarded-Proto': 'https',
        'X-Forwarded-Host': 'cloud.example.com',
      },
    })).json();
    assert.equal(rootStatus.publicBaseUrl, 'https://cloud.example.com');
  } finally {
    await srv.close();
  }
});

test('server.mjs /status, /version, and /tokens prioritize configured PUBLIC_BASE_URL with subpath', async () => {
  const mockOidc = createServer((req, res) => {
    if (req.url === '/oauth2/userinfo') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ sub: 'qid_p_owner1', name: 'Owner', email: 'owner@example.com' }));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((r) => mockOidc.listen(0, '127.0.0.1', r));
  const oidcPort = mockOidc.address().port;

  const srv = await startBridgeProcess(
    {
      BRIDGE_DOMAIN: 'cloud.example.com',
      PUBLIC_BASE_URL: 'https://cloud.example.com/qtube/',
      QID_ISSUER: `http://127.0.0.1:${oidcPort}`,
    },
    { ownerQidSub: 'qid_p_owner1' }
  );
  try {
    const authHeaders = {
      Authorization: `Bearer ${srv.token}`,
      'X-QID-Access-Token': 'qid_access_mock_token',
    };
    const status = await (await fetch(`${srv.baseUrl}/api/v1/status`, { headers: authHeaders })).json();
    assert.equal(status.publicBaseUrl, 'https://cloud.example.com/qtube');

    const ver = await (await fetch(`${srv.baseUrl}/api/v1/version`, { headers: authHeaders })).json();
    assert.equal(ver.publicBaseUrl, 'https://cloud.example.com/qtube');

    const createdTok = await (
      await fetch(`${srv.baseUrl}/api/v1/tokens`, {
        method: 'POST',
        headers: { ...authHeaders, 'Content-Type': 'application/json' },
        body: JSON.stringify({ label: 'MatePad' }),
      })
    ).json();
    assert.equal(createdTok.ok, true);
    assert.equal(createdTok.serverUrl, 'https://cloud.example.com/qtube');
  } finally {
    await srv.close();
    await new Promise((r) => mockOidc.close(r));
  }
});

test('server.mjs POST /tokens returns X-Forwarded-Prefix subpath when PUBLIC_BASE_URL is unset', async () => {
  const mockOidc = createServer((req, res) => {
    if (req.url === '/oauth2/userinfo') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ sub: 'qid_p_owner1', name: 'Owner', email: 'owner@example.com' }));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((r) => mockOidc.listen(0, '127.0.0.1', r));
  const oidcPort = mockOidc.address().port;

  const srv = await startBridgeProcess(
    {
      BRIDGE_DOMAIN: 'cloud.example.com',
      PUBLIC_BASE_URL: '',
      QID_ISSUER: `http://127.0.0.1:${oidcPort}`,
    },
    { ownerQidSub: 'qid_p_owner1' }
  );
  try {
    const createdTok = await (
      await fetch(`${srv.baseUrl}/api/v1/tokens`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${srv.token}`,
          'X-QID-Access-Token': 'qid_access_mock_token',
          'X-Forwarded-Proto': 'https',
          'X-Forwarded-Host': 'cloud.example.com',
          'X-Forwarded-Prefix': '/qtube',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ label: 'Phone' }),
      })
    ).json();
    assert.equal(createdTok.ok, true);
    assert.equal(createdTok.serverUrl, 'https://cloud.example.com/qtube');
  } finally {
    await srv.close();
    await new Promise((r) => mockOidc.close(r));
  }
});

test('packed rawfile qtube-bridge.tar.gz passes legacy OTA stageAndApplyOtaBundle with bundled obfuscated v1.3.17', () => {
  const tarPath = resolve(BRIDGE_DIR, '..', 'entry/src/main/resources/rawfile/qtube-bridge.tar.gz');
  const bundleBuffer = readFileSync(tarPath);
  const tmpData = mkdtempSync(join(tmpdir(), 'qtube-ota-test-'));
  const bakedDir = mkdtempSync(join(tmpdir(), 'qtube-baked-test-'));
  try {
    writeFileSync(
      join(bakedDir, 'package.json'),
      JSON.stringify({ dependencies: { 'youtubei.js': '^13.4.0' } }),
      'utf8'
    );
    mkdirSync(join(bakedDir, 'node_modules'), { recursive: true });
    const res = stageAndApplyOtaBundle({ bundleBuffer, dataDir: tmpData, bakedDir });
    assert.equal(res.ok, true, res.error || 'OTA staging failed');
    assert.equal(res.toVersion, '1.3.17');
    assert.equal(existsSync(join(res.liveDir, 'src', 'server.mjs')), true);
    assert.equal(existsSync(join(res.liveDir, 'src', 'bootstrap.mjs')), true);
    // Bundled & obfuscated single-file build must NOT leak individual plaintext modules
    assert.equal(existsSync(join(res.liveDir, 'src', 'youtubeEngine.mjs')), false);
    assert.equal(existsSync(join(res.liveDir, 'src', 'fastTvSolver.mjs')), false);
    assert.equal(existsSync(join(res.liveDir, 'src', 'publicUrl.mjs')), false);
    assert.equal(existsSync(join(res.liveDir, 'src', 'captions.mjs')), false);
  } finally {
    rmSync(tmpData, { recursive: true, force: true });
    rmSync(bakedDir, { recursive: true, force: true });
  }
});
