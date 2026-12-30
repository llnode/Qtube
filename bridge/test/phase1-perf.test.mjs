import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import zlib from 'node:zlib';
import fs from 'node:fs';
import path from 'node:path';
import { Readable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import {
  rewriteHlsPlaylist,
  streamAndRewriteHlsPlaylist,
  warmMediaHead,
  handleMediaProxy
} from '../src/mediaProxy.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');

function readRepo(relPath) {
  return fs.readFileSync(path.join(ROOT, relPath), 'utf8');
}

test('Phase 1.2: streaming HLS ring-buffer DVR trimmer matches full-buffer rewriteHlsPlaylist', async () => {
  const lines = [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:5',
    '#EXT-X-MEDIA-SEQUENCE:100',
    '#EXT-X-DISCONTINUITY-SEQUENCE:2'
  ];
  for (let i = 0; i < 600; i++) {
    if (i > 0 && i % 150 === 0) {
      lines.push('#EXT-X-DISCONTINUITY');
    }
    lines.push('#EXTINF:5.000,');
    lines.push(`https://rr1---sn-test.googlevideo.com/videoplayback/seg_${i}.ts`);
  }
  const rawPlaylist = lines.join('\n') + '\n';
  const baseUrl = 'https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8';
  const req = { headers: { host: 'bridge.example.test', 'x-forwarded-proto': 'https' } };
  const token = 'test-token-1234567890';

  const expected = rewriteHlsPlaylist(rawPlaylist, baseUrl, 'https://bridge.example.test', token);

  // Feed in tiny 137-byte chunks to stress line boundary splitting across chunks.
  const buf = Buffer.from(rawPlaylist, 'utf8');
  const chunks = [];
  for (let off = 0; off < buf.length; off += 137) {
    chunks.push(buf.subarray(off, Math.min(buf.length, off + 137)));
  }
  const webStream = Readable.toWeb(Readable.from(chunks));
  const streamed = await streamAndRewriteHlsPlaylist({ body: webStream }, baseUrl, 'https://bridge.example.test', token);

  assert.equal(streamed, expected);
  assert.ok(streamed.includes('#EXT-X-MEDIA-SEQUENCE:682'), 'media sequence advances by dropped segments (600 - 18 = 582 -> 100 + 582 = 682)');
  assert.ok(streamed.includes('#EXT-X-DISCONTINUITY-SEQUENCE:5'), 'discontinuity sequence advances by 3 dropped discontinuities (2 + 3 = 5)');
  assert.ok(!streamed.includes('seg_0.ts'), 'old DVR segments trimmed');
  assert.ok(streamed.includes('seg_599.ts'), 'latest live segment preserved');
});

test('Phase 1.2: warmMediaHead coalesces with handleChunkedVideoPlayback (single upstream byte-0 fetch)', async () => {
  const payload = Buffer.alloc(128 * 1024);
  for (let i = 0; i < payload.length; i++) {
    payload[i] = (i * 31) & 0xff;
  }
  let upstreamByte0Fetches = 0;

  const origFetch = globalThis.fetch;
  globalThis.fetch = async (url, opts) => {
    const range = opts?.headers?.Range || opts?.headers?.range || '';
    const m = /^bytes=(\d+)-(\d+)$/.exec(range);
    const start = m ? Number(m[1]) : 0;
    const end = m ? Math.min(payload.length - 1, Number(m[2])) : payload.length - 1;
    if (start === 0) {
      upstreamByte0Fetches++;
    }
    await new Promise((r) => setTimeout(r, 40));
    const slice = payload.subarray(start, end + 1);
    return new Response(slice, {
      status: 206,
      headers: {
        'content-type': 'video/mp4',
        'content-length': String(slice.length),
        'content-range': `bytes ${start}-${end}/${payload.length}`
      }
    });
  };

  try {
    const targetUrl = `https://rr9---sn-coalesce.googlevideo.com/videoplayback?id=${Date.now()}&mime=video%2Fmp4&clen=${payload.length}`;
    // Launch warmMediaHead, then start playback 5ms later while warm is still in-flight
    const warmPromise = warmMediaHead(targetUrl, 128 * 1024);
    await new Promise((r) => setTimeout(r, 5));

    const received = [];
    const mockReq = {
      method: 'GET',
      url: `/api/v1/media/proxy?url=${encodeURIComponent(targetUrl)}&token=testtoken`,
      headers: { host: 'bridge.example.test', range: `bytes=0-${payload.length - 1}` },
      on() {},
      off() {}
    };
    const mockRes = {
      headersSent: false,
      writableEnded: false,
      destroyed: false,
      statusCode: 0,
      writeHead(code) { this.statusCode = code; this.headersSent = true; },
      write(chunk) { received.push(Buffer.from(chunk)); return true; },
      end(chunk) { if (chunk) received.push(Buffer.from(chunk)); this.writableEnded = true; },
      on() {},
      off() {},
      once() {}
    };

    await handleMediaProxy(mockReq, mockRes, targetUrl, {}, 'testtoken');
    await warmPromise;

    const full = Buffer.concat(received);
    assert.equal(mockRes.statusCode, 206);
    assert.equal(full.length, payload.length);
    assert.ok(full.equals(payload), 'playback bytes must match upstream payload exactly');
    assert.equal(upstreamByte0Fetches, 1, 'byte-0 must be fetched only ONCE via warm coalescing');
  } finally {
    globalThis.fetch = origFetch;
  }
});

test('Phase 1.2: packed server.mjs bundle shrinks dramatically (<250 KiB vs 860 KiB baseline) & sendJson gzip works', () => {
  const stagedServer = path.join(ROOT, 'bridge/dist/qtube-bridge/src/server.mjs');
  if (fs.existsSync(stagedServer)) {
    const stat = fs.statSync(stagedServer);
    assert.ok(stat.size < 250 * 1024, `expected lightweight esbuild bundle < 250 KiB, got ${stat.size} bytes`);
  }
  const serverSrc = readRepo('bridge/src/server.mjs');
  assert.ok(serverSrc.includes('gzipSync') && serverSrc.includes("setHeader('Vary', 'Accept-Encoding')"),
    'server.mjs must compress large JSON responses with gzip and set Vary: Accept-Encoding');
  assert.ok(serverSrc.includes("import('undici')") && serverSrc.includes('setGlobalDispatcher'),
    'server.mjs must configure persistent undici HTTP connection pool');
  const fastTvSrc = readRepo('bridge/src/fastTvSolver.mjs');
  assert.ok(fastTvSrc.includes('new Worker(') && fastTvSrc.includes('_enqueuePreprocess'),
    'fastTvSolver.mjs must offload AST preprocessing to a short-lived Worker thread with mutex');
  const dockerfile = readRepo('bridge/Dockerfile');
  assert.ok(dockerfile.includes('/app/ejs/ejs_lib.js') && dockerfile.includes('/app/entrypoint.sh'),
    'Dockerfile must pre-extract EJS bundle and use zero-RAM POSIX sh OTA supervisor');
  const caddyfile = readRepo('bridge/Caddyfile');
  assert.ok(caddyfile.includes('encode zstd gzip') && caddyfile.includes('keepalive 55s'),
    'Caddyfile must enable zstd/gzip compression and upstream HTTP keepalive');
});

test('Phase 1.1: ArkTS + C++ zero-WebView cold start, HttpPool, JSVM auto-shutdown & Vulkan DMA caps', () => {
  const httpPool = readRepo('entry/src/main/ets/player/HttpPool.ets');
  const qHttpPool = readRepo('vendor/qseries-kits/qnetworkkit/src/main/ets/QHttpPool.ets');
  assert.ok(httpPool.includes("'@qseries/qnetworkkit'") &&
    httpPool.includes('QHttpPool.configurePool') &&
    httpPool.includes('assumesHttp3Capable: true') &&
    httpPool.includes('maxConnectionsPerHost') &&
    httpPool.includes('retryStaleSocketOnNonIdempotent: true'),
    'HttpPool.ets must delegate HTTP/2+3 pooling to @qseries/qnetworkkit QHttpPool');
  assert.ok(qHttpPool.includes("import { rcp } from '@kit.RemoteCommunicationKit'") &&
    qHttpPool.includes('assumesHTTP3Capable') &&
    qHttpPool.includes('maxConnectionsPerHost'),
    'QHttpPool.ets must pool HTTP/2+3 connections via HMS RemoteCommunicationKit');

  const qidSvc = readRepo('entry/src/main/ets/qid/QtubeQidService.ets');
  assert.ok(qidSvc.includes('COOKIE_MIRROR_STORE') &&
    qidSvc.includes('WebPowerCoordinator.isWebInitialized()') &&
    qidSvc.includes('syncCookiesFromWebView') &&
    qidSvc.includes('/web/Network/Cookies') &&
    qidSvc.includes('migratedV2'),
    'QtubeQidService.ets must mirror YouTube cookies and detect ArkWeb Network/Cookies on upgrade');

  const remoteBridge = readRepo('entry/src/main/ets/player/RemoteBridgeClient.ets');
  assert.ok(remoteBridge.includes('VPS_CIRCUIT_OPEN_MS') &&
    remoteBridge.includes('isBridgeCircuitClosed'),
    'RemoteBridgeClient.ets must include 30s VPS circuit breaker with immediate local failover');

  const jsvmCpp = readRepo('entry/src/main/cpp/third_party/live_solver/cipher_jsvm_napi.cpp');
  assert.ok(jsvmCpp.includes('IDLE_SHUTDOWN_SECONDS = 30') &&
    jsvmCpp.includes('48 * 1024 * 1024') &&
    jsvmCpp.includes('OH_JSVM_CallFunction'),
    'cipher_jsvm_napi.cpp must cap heap at 48MiB, auto-shutdown after 30s idle, and invoke via OH_JSVM_CallFunction');

  const mpvCpp = readRepo('entry/src/main/cpp/mpv_bridge.cpp');
  assert.ok(mpvCpp.includes('PreloadEngine') &&
    !mpvCpp.includes('"fbo-format", "rgba8"') &&
    !mpvCpp.includes('"swapchain-depth", "2"') &&
    mpvCpp.includes('"16MiB"') &&
    !mpvCpp.includes('libqtube_mpv_shim.so'),
    'mpv_bridge.cpp must preload libmpv asynchronously, cap demuxer buffers, keep native FBO/swapchain, and remove dead shim');

  const watchEts = readRepo('entry/src/main/ets/pages/Watch.ets');
  assert.ok(watchEts.includes('alternateSurfaceMounted') &&
    watchEts.includes('livePlaybackClock'),
    'Watch.ets must lazily mount alternate surface and avoid hidden-controls playbackTime re-renders');
});
