import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stageAndApplyOtaBundle } from '../src/otaUpdater.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');
const REPO_ROOT = resolve(BRIDGE_DIR, '..');
const TAR_PATH = join(REPO_ROOT, 'entry/src/main/resources/rawfile/qtube-bridge.tar.gz');

async function getFreePort() {
  return new Promise((resolvePort, rejectPort) => {
    const srv = createServer();
    srv.unref();
    srv.on('error', rejectPort);
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address();
      const port = typeof addr === 'object' && addr ? addr.port : 0;
      srv.close(() => resolvePort(port));
    });
  });
}

test('install.sh enforces App-managed --bundle mode, ephemeral build cleanup, and zero GitHub downloads', () => {
  const installPath = join(BRIDGE_DIR, 'install.sh');
  execFileSync('bash', ['-n', installPath], { stdio: 'pipe' });

  const installText = readFileSync(installPath, 'utf8');
  assert.doesNotMatch(installText, /raw\.githubusercontent\.com\/llnode\/Qtube/i);
  assert.doesNotMatch(installText, /github\.com\/llnode\/Qtube\/archive/i);
  assert.doesNotMatch(installText, /REPO_ARCHIVE_URL/);
  assert.match(installText, /cleanup_ephemeral\(\)/);
  assert.match(installText, /trap cleanup_ephemeral EXIT/);
  assert.match(installText, /docker build --network=host -t "\$IMAGE_TAG" "\$STAGE_ROOT"/);
  assert.match(installText, /up -d --no-build --force-recreate/);

  const dockerfileText = readFileSync(join(BRIDGE_DIR, 'Dockerfile'), 'utf8');
  assert.match(dockerfileText, /--dns-result-order=ipv4first/);
  assert.match(dockerfileText, /registry\.npmmirror\.com/);
  assert.match(dockerfileText, /curl -4 -fsSL/);
  assert.match(installText, /run_compose_up\(\)/);
  assert.match(installText, /"\$INSTALL_DIR\/src"/);
  assert.match(installText, /"\$INSTALL_DIR\/Dockerfile"/);
  assert.match(installText, /"\$INSTALL_DIR\/install\.sh"/);
  assert.match(installText, /"\$INSTALL_DIR\/data\/live-app"/);

  // Direct standalone terminal invocation MUST be rejected
  const direct = spawnSync('bash', [installPath], { encoding: 'utf8' });
  assert.notEqual(direct.status, 0);
  assert.match(direct.stderr + direct.stdout, /仅支持通过 Qtube App/);

  // --app-managed without --bundle MUST be rejected
  const noBundle = spawnSync('bash', [installPath, '--app-managed'], { encoding: 'utf8' });
  assert.notEqual(noBundle.status, 0);
  assert.match(noBundle.stderr + noBundle.stdout, /仅支持通过 Qtube App/);

  // --bundle without --app-managed MUST be rejected AND must not delete the passed file
  const dummyDir = mkdtempSync(join(tmpdir(), 'qtube-dummy-bundle-'));
  const dummyBundle = join(dummyDir, 'dummy.tar.gz');
  writeFileSync(dummyBundle, 'dummy');
  try {
    const noFlag = spawnSync('bash', [installPath, '--bundle', dummyBundle], { encoding: 'utf8' });
    assert.notEqual(noFlag.status, 0);
    assert.match(noFlag.stderr + noFlag.stdout, /仅支持通过 Qtube App/);
    assert.equal(existsSync(dummyBundle), true, 'Rejected invocation must not delete arbitrary --bundle path');
  } finally {
    rmSync(dummyDir, { recursive: true, force: true });
  }

  // docker-compose.yml uses prebuilt image, avoids 1-vCPU-breaking cpus cap, and uses lightweight curl healthcheck
  const composeText = readFileSync(join(BRIDGE_DIR, 'docker-compose.yml'), 'utf8');
  assert.match(composeText, /image:\s*qtube-bridge:local/);
  assert.doesNotMatch(composeText, /^\s*build:/m);
  assert.doesNotMatch(composeText, /^\s*cpus:/m);
  assert.doesNotMatch(composeText, /REPO_ARCHIVE_URL/);
  assert.match(composeText, /pids_limit:\s*256/);
  assert.match(composeText, /"curl",\s*"-fsS"/);

  const httpsComposeText = readFileSync(join(BRIDGE_DIR, 'docker-compose.https.yml'), 'utf8');
  assert.doesNotMatch(httpsComposeText, /^\s*cpus:/m);
  assert.match(httpsComposeText, /pids_limit:\s*256/);
});

test('HarmonyOS App removes standalone terminal install/upgrade flows and passes --app-managed', () => {
  const deploySvc = readFileSync(join(REPO_ROOT, 'entry/src/main/ets/player/VpsDeployService.ets'), 'utf8');
  const wizard = readFileSync(join(REPO_ROOT, 'entry/src/main/ets/components/VpsInstallerWizard.ets'), 'utf8');
  const indexPage = readFileSync(join(REPO_ROOT, 'entry/src/main/ets/pages/Index.ets'), 'utf8');

  assert.match(deploySvc, /BUNDLED_BRIDGE_API_VERSION:\s*string\s*=\s*'1\.3\.23'/);
  assert.match(deploySvc, /'--app-managed'/);
  for (const text of [deploySvc, wizard, indexPage]) {
    assert.doesNotMatch(text, /raw\.githubusercontent\.com\/llnode\/Qtube/i);
    assert.doesNotMatch(text, /buildStandaloneInstallCommand/);
    assert.doesNotMatch(text, /buildStandaloneUpgradeCommand/);
    assert.doesNotMatch(text, /copyStandaloneUpgradeCmd/);
  }
});

test('packed obfuscated qtube-bridge.tar.gz boots via obfuscated bootstrap.mjs, rejects GitHub OTA, and completes live Zero-SSH OTA reload', async () => {
  assert.equal(existsSync(TAR_PATH), true, 'Packed rawfile/qtube-bridge.tar.gz must exist');
  const entries = execFileSync('tar', ['-tzf', TAR_PATH], { encoding: 'utf8' })
    .split(/\r?\n/)
    .filter(Boolean)
    .map((e) => e.replace(/^\.\//, ''));

  assert.deepEqual(
    entries.slice().sort(),
    [
      '.env.example',
      'Caddyfile',
      'Dockerfile',
      'docker-compose.https.yml',
      'docker-compose.yml',
      'install.sh',
      'package.json',
      'src/bootstrap.mjs',
      'src/server.mjs',
    ].sort()
  );

  const bakedDir = mkdtempSync(join(tmpdir(), 'qtube-obf-baked-'));
  const dataDir = mkdtempSync(join(tmpdir(), 'qtube-obf-data-'));
  const mockDir = mkdtempSync(join(tmpdir(), 'qtube-obf-mock-'));
  let child = null;

  try {
    execFileSync('tar', ['-xzf', TAR_PATH, '-C', bakedDir]);
    mkdirSync(join(bakedDir, 'node_modules'), { recursive: true });

    // Confirm obfuscation hid class declarations & internal solver symbols while preserving OTA version regex
    const obfuscatedServer = readFileSync(join(bakedDir, 'src', 'server.mjs'), 'utf8');
    assert.equal(obfuscatedServer.includes('class YouTubeEngine'), false);
    assert.equal(obfuscatedServer.includes('class FastTvSolver'), false);
    assert.equal(obfuscatedServer.includes('WEB_CREATOR'), false);
    assert.equal(obfuscatedServer.includes('downloadGithubBridgeArchive'), false);
    const verMatch = obfuscatedServer.match(/BRIDGE_VERSION\s*=\s*['"]([0-9]+\.[0-9]+\.[0-9]+)['"]/);
    assert.equal(verMatch?.[1], '1.3.23');

    // Confirm legacy OTA staging compatibility
    const bundleBuffer = readFileSync(TAR_PATH);
    const legacyStageData = mkdtempSync(join(tmpdir(), 'qtube-legacy-ota-'));
    try {
      const staged = stageAndApplyOtaBundle({ bundleBuffer, dataDir: legacyStageData, bakedDir });
      assert.equal(staged.ok, true, staged.error || 'Legacy OTA stage failed');
      assert.equal(staged.toVersion, '1.3.23');
    } finally {
      rmSync(legacyStageData, { recursive: true, force: true });
    }

    // Create tiny ESM mock hook so both obfuscated bootstrap.mjs and its child server.mjs resolve youtubei.js
    const mockHookPath = join(mockDir, 'mock-youtubei.mjs');
    writeFileSync(
      mockHookPath,
      `import { registerHooks } from 'node:module';
const mockSrc = 'export class Innertube { static async create() { return {}; } } export const Log = { Level: { NONE: 0 }, setLevel() {} };';
registerHooks({
  resolve(specifier, ctx, next) {
    if (specifier === 'youtubei.js') {
      return { shortCircuit: true, url: 'data:text/javascript,' + encodeURIComponent(mockSrc) };
    }
    return next(specifier, ctx);
  }
});
`,
      'utf8'
    );

    const port = await getFreePort();
    const token = 'qtb_app_managed_e2e_token_1234567890';
    const baseUrl = `http://127.0.0.1:${port}`;

    child = spawn(process.execPath, [join(bakedDir, 'src', 'bootstrap.mjs')], {
      cwd: bakedDir,
      env: {
        ...process.env,
        NODE_OPTIONS: `--import=${mockHookPath}`,
        PORT: String(port),
        BIND_HOST: '127.0.0.1',
        DATA_DIR: dataDir,
        BRIDGE_TOKEN: token,
      },
      stdio: ['ignore', 'pipe', 'pipe'],
    });

    let logs = '';
    child.stdout.on('data', (c) => { logs += c.toString('utf8'); });
    child.stderr.on('data', (c) => { logs += c.toString('utf8'); });

    async function waitForHealth(predicate, timeoutMs = 10_000) {
      const deadline = Date.now() + timeoutMs;
      while (Date.now() < deadline) {
        try {
          const r = await fetch(`${baseUrl}/api/v1/health`);
          if (r.ok) {
            const j = await r.json();
            if (predicate(j)) return j;
          }
        } catch {}
        await new Promise((r) => setTimeout(r, 150));
      }
      throw new Error(`Health predicate timeout:\n${logs}`);
    }

    const h1 = await waitForHealth((j) => j.ok === true && j.version === '1.3.23');
    assert.equal(h1.otaCapable, true);
    assert.equal(h1.otaActive, false);

    // /version omits upgradeCommand and advertises appManagedOnly
    const vRes = await fetch(`${baseUrl}/api/v1/version`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    assert.equal(vRes.status, 200);
    const vJson = await vRes.json();
    assert.equal(vJson.version, '1.3.23');
    assert.equal(vJson.appManagedOnly, true);
    assert.equal('upgradeCommand' in vJson, false);

    // /status respects X-Forwarded-Prefix and includes app_managed_deploy capability
    const stRes = await fetch(`${baseUrl}/api/v1/status`, {
      headers: {
        Authorization: `Bearer ${token}`,
        'X-Forwarded-Proto': 'https',
        'X-Forwarded-Host': 'cloud.example.com',
        'X-Forwarded-Prefix': '/qtube',
      },
    });
    assert.equal(stRes.status, 200);
    const stJson = await stRes.json();
    assert.equal(stJson.publicBaseUrl, 'https://cloud.example.com/qtube');
    assert.ok(Array.isArray(stJson.capabilities) && stJson.capabilities.includes('app_managed_deploy'));

    // POST /api/v1/system/upgrade with { source: 'github' } or {} MUST fail with 400 missing_upgrade_bundle
    for (const payload of [{ source: 'github' }, {}]) {
      const rejectRes = await fetch(`${baseUrl}/api/v1/system/upgrade`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${token}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(payload),
      });
      assert.equal(rejectRes.status, 400);
      const rejectJson = await rejectRes.json();
      assert.equal(rejectJson.error, 'missing_upgrade_bundle');
    }

    // Live Zero-SSH OTA hot-reload with uploaded gzip bundle!
    const otaRes = await fetch(`${baseUrl}/api/v1/system/upgrade`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/gzip',
      },
      body: bundleBuffer,
    });
    assert.equal(otaRes.status, 200);
    const otaJson = await otaRes.json();
    assert.equal(otaJson.ok, true);
    assert.equal(otaJson.mode, 'ota');
    assert.equal(otaJson.toVersion, '1.3.23');
    assert.equal(otaJson.restarting, true);

    // Verify bootstrap.mjs catches exit code 75 and reloads from /data/live-app
    const h2 = await waitForHealth((j) => j.ok === true && j.otaActive === true, 12_000);
    assert.equal(h2.version, '1.3.23');
    assert.equal(h2.otaCapable, true);
    assert.equal(h2.otaActive, true);
  } finally {
    if (child && !child.killed) {
      child.kill('SIGTERM');
      await new Promise((r) => setTimeout(r, 300));
    }
    rmSync(bakedDir, { recursive: true, force: true });
    rmSync(dataDir, { recursive: true, force: true });
    rmSync(mockDir, { recursive: true, force: true });
  }
});
