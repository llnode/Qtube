import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { execFileSync } from 'node:child_process';

import { atomicWriteFileSync } from '../src/atomicFile.mjs';
import { handleMediaProxy } from '../src/mediaProxy.mjs';
import { stageAndApplyOtaBundle } from '../src/otaUpdater.mjs';
import { QidVault } from '../src/qidVault.mjs';

test('Phase 0: atomicWriteFileSync writes atomically with 0600 permissions and leaves no temp files', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-atomic-'));
  try {
    const target = path.join(dir, 'vault.json');
    atomicWriteFileSync(target, JSON.stringify({ ok: true }), 0o600);
    assert.equal(JSON.parse(fs.readFileSync(target, 'utf8')).ok, true);
    const mode = fs.statSync(target).mode & 0o777;
    assert.equal(mode, 0o600);
    const leftover = fs.readdirSync(dir).filter(f => f.includes('.tmp.'));
    assert.equal(leftover.length, 0);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Phase 0: handleMediaProxy rejects unexpected HTTP 200 on mid-stream non-zero offset instead of corrupting data', async () => {
  const total = 900 * 1024;
  const fullBuf = Buffer.alloc(total, 0x41);
  fullBuf.fill(0x42, 512 * 1024);

  let callCount = 0;
  const mockFetch = async (_url, opts) => {
    callCount++;
    const range = String(opts?.headers?.Range || '');
    const m = range.match(/^bytes=(\d+)-(\d+)$/);
    const start = m ? Number(m[1]) : 0;
    const end = m ? Number(m[2]) : (total - 1);
    if (start === 0) {
      const slice = fullBuf.subarray(start, end + 1);
      return new Response(slice, {
        status: 206,
        headers: {
          'content-type': 'video/mp4',
          'content-range': `bytes ${start}-${end}/${total}`,
          'content-length': String(slice.length)
        }
      });
    }
    // Simulate broken upstream ignoring Range and returning HTTP 200 from byte 0
    return new Response(fullBuf.subarray(0, 64 * 1024), {
      status: 200,
      headers: {
        'content-type': 'video/mp4',
        'content-length': String(64 * 1024)
      }
    });
  };

  const server = http.createServer((req, res) => {
    handleMediaProxy(
      req,
      res,
      `https://rr1---sn-test.googlevideo.com/videoplayback?id=corrupt001&itag=299&ei=p0&clen=${total}&mime=video%2Fmp4&c=VISIONOS`,
      'tok',
      'http://127.0.0.1',
      '',
      { fetchImpl: mockFetch }
    );
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  try {
    let erroredOrTruncated = false;
    let received = 0;
    try {
      const resp = await fetch(`http://127.0.0.1:${port}/`, {
        headers: { Range: `bytes=0-${total - 1}` }
      });
      const buf = Buffer.from(await resp.arrayBuffer());
      received = buf.length;
      if (received < total) erroredOrTruncated = true;
    } catch (_) {
      erroredOrTruncated = true;
    }
    assert.equal(erroredOrTruncated, true, 'Mid-stream HTTP 200 MUST abort rather than splicing byte 0 into offset 512 KiB');
    assert.ok(callCount >= 2);
  } finally {
    server.close();
  }
});

test('Phase 0: stageAndApplyOtaBundle rejects tarballs containing symlinks (tar-slip defense)', () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-ota-sym-'));
  try {
    const src = path.join(work, 'payload');
    fs.mkdirSync(path.join(src, 'src'), { recursive: true });
    fs.writeFileSync(path.join(src, 'package.json'), JSON.stringify({ version: '1.3.99', dependencies: {} }));
    fs.writeFileSync(path.join(src, 'src', 'server.mjs'), 'export const ok = true;\n');
    fs.symlinkSync('/etc/passwd', path.join(src, 'src', 'escape.mjs'));
    const tarPath = path.join(work, 'evil.tar.gz');
    execFileSync('tar', ['-czf', tarPath, '-C', src, 'package.json', 'src']);
    const dataDir = path.join(work, 'data');
    const bakedDir = path.join(work, 'baked');
    fs.mkdirSync(bakedDir, { recursive: true });
    fs.writeFileSync(path.join(bakedDir, 'package.json'), JSON.stringify({ version: '1.3.20', dependencies: {} }));
    const res = stageAndApplyOtaBundle({
      bundleBuffer: fs.readFileSync(tarPath),
      dataDir,
      bakedDir
    });
    assert.equal(res.ok, false);
    assert.match(String(res.error || ''), /unsafe_tar/i);
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});

test('Phase 0: QidVault persists vault.json atomically with 0600 permissions and youtubeEngine removes resting cookies.txt', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-vault-sec-'));
  try {
    const vault = new QidVault(dir, 'bridge-secret-token-test');
    vault.data.maxHeight = 1080;
    vault._persist();
    const vaultPath = path.join(dir, 'vault.json');
    assert.equal(fs.existsSync(vaultPath), true);
    assert.equal(fs.statSync(vaultPath).mode & 0o777, 0o600);
    const leftover = fs.readdirSync(dir).filter(f => f.includes('.tmp.'));
    assert.equal(leftover.length, 0);

    const ytEngineSrc = fs.readFileSync(new URL('../src/youtubeEngine.mjs', import.meta.url), 'utf8');
    assert.ok(ytEngineSrc.includes('atomicWriteFileSync(this.cookieJsonPath'));
    assert.ok(ytEngineSrc.includes('qtube-ytdlp-'), 'yt-dlp cookies.txt should be ephemeral 0600 temp file');
    assert.equal(ytEngineSrc.includes('fs.writeFileSync(this.cookieTxtPath'), false, 'Plaintext cookies.txt must not be written persistently');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
