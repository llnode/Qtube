import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  buildUpstreamHeaders,
  handleMediaProxy,
  selectChunkSize
} from '../src/mediaProxy.mjs';
import { FastTvSolver, VISIONOS_UA, IOS_UA } from '../src/fastTvSolver.mjs';

test('selectChunkSize uses compact chunks for audio/small streams and 512K->2M for video', () => {
  const audioUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=140&mime=audio%2Fmp4&clen=5079985';
  assert.equal(selectChunkSize(audioUrl, 5079985, true), 256 * 1024);
  assert.equal(selectChunkSize(audioUrl, 5079985, false), 512 * 1024);

  const smallVideoUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=134&mime=video%2Fmp4&clen=8000000';
  assert.equal(selectChunkSize(smallVideoUrl, 8000000, true), 256 * 1024);
  assert.equal(selectChunkSize(smallVideoUrl, 8000000, false), 512 * 1024);

  const hdVideoUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=299&mime=video%2Fmp4&clen=165950262';
  assert.equal(selectChunkSize(hdVideoUrl, 165950262, true), 512 * 1024);
  assert.equal(selectChunkSize(hdVideoUrl, 165950262, false), 2 * 1024 * 1024);
});

test('buildUpstreamHeaders emits VISIONOS 1.02 Safari UA and strips web cookies for native clients', () => {
  const vis = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=VISIONOS&itag=140', 'SID=secret');
  assert.equal(vis['User-Agent'], VISIONOS_UA);
  assert.equal(vis['Cookie'], undefined);
  assert.equal(vis['Origin'], undefined);

  const ios = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=IOS&itag=140', 'SID=secret');
  assert.equal(ios['User-Agent'], IOS_UA);
  assert.equal(ios['Cookie'], undefined);

  const web = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=WEB_CREATOR&itag=140', 'SID=secret');
  assert.equal(web['Cookie'], 'SID=secret');
  assert.equal(web['Origin'], 'https://www.youtube.com');

  // Live HLS manifests and .ts segments encode client tag as path segments (/c/IOS/, /c/VISIONOS/, /c/TVHTML5/)
  const iosLive = buildUpstreamHeaders(
    'https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1/source/yt_live_broadcast/c/IOS/file/index.m3u8',
    'SID=secret'
  );
  assert.equal(iosLive['User-Agent'], IOS_UA);
  assert.equal(iosLive['Cookie'], undefined);
  assert.equal(iosLive['Origin'], undefined);

  const visLive = buildUpstreamHeaders(
    'https://rr2---sn.googlevideo.com/videoplayback/id/abc/c/VISIONOS/file/seg.ts',
    'SID=secret'
  );
  assert.equal(visLive['User-Agent'], VISIONOS_UA);
  assert.equal(visLive['Cookie'], undefined);

  const tvLive = buildUpstreamHeaders(
    'https://manifest.googlevideo.com/api/manifest/hls_playlist/source/yt_live_broadcast/c/TVHTML5/file/index.m3u8',
    'SID=secret'
  );
  assert.match(tvLive['User-Agent'], /Cobalt/);
  assert.equal(tvLive['Cookie'], undefined);
});

test('FastTvSolver._buildStreamResult detects isLiveNow and rejects live responses without hlsManifestUrl', () => {
  const dir = mkdtempSync(join(tmpdir(), 'qtube-live-solver-test-'));
  try {
    const solver = new FastTvSolver(dir);
    // Live response without hlsManifestUrl must return null so cascade tries the next client
    const missingHls = solver._buildStreamResult(
      'live1234567',
      {
        videoDetails: { title: 'Test Live', author: 'Chan', isLive: true, lengthSeconds: '0' },
        streamingData: {
          adaptiveFormats: [{ url: 'https://rr1.googlevideo.com/videoplayback?itag=136', mimeType: 'video/mp4', height: 720 }]
        }
      },
      1080,
      'test',
      null
    );
    assert.equal(missingHls, null);

    // microformat liveBroadcastDetails.isLiveNow=true with hlsManifestUrl must resolve as live HLS
    const withHls = solver._buildStreamResult(
      'live1234567',
      {
        videoDetails: { title: 'Live Now', author: 'Chan', isLive: false, lengthSeconds: '123' },
        microformat: { playerMicroformatRenderer: { liveBroadcastDetails: { isLiveNow: true } } },
        streamingData: { hlsManifestUrl: 'https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/c/IOS/file/index.m3u8' }
      },
      1080,
      'test',
      null
    );
    assert.ok(withHls?.result);
    assert.equal(withHls.result.isLive, true);
    assert.equal(withHls.result.hlsUrl, 'https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/c/IOS/file/index.m3u8');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('handleMediaProxy seamlessly recovers from mid-chunk upstream reset and transient 503 without dropping response', async () => {
  const totalLen = 900 * 1024; // 900 KiB audio stream (triggers multiple 256K/512K chunks)
  const payload = Buffer.alloc(totalLen);
  for (let i = 0; i < totalLen; i++) {
    payload[i] = (i * 31) & 0xff;
  }

  let fetchCount = 0;
  let injectedReset = false;
  let injected503 = false;
  const mockFetch = async (_url, opts) => {
    fetchCount++;
    const m = /^bytes=(\d+)-(\d+)$/.exec(String(opts?.headers?.Range || ''));
    assert.ok(m, `Expected bounded Range header, got ${opts?.headers?.Range}`);
    const start = Number(m[1]);
    const end = Math.min(totalLen - 1, Number(m[2]));

    // Inject transient 503 on second chunk request
    if (start > 0 && !injected503) {
      injected503 = true;
      return new Response('busy', { status: 503 });
    }

    // Inject mid-chunk socket reset after delivering first 64 KiB of the second chunk
    if (start > 0 && !injectedReset) {
      injectedReset = true;
      const partial = payload.subarray(start, Math.min(end + 1, start + 64 * 1024));
      const stream = new ReadableStream({
        start(controller) {
          controller.enqueue(new Uint8Array(partial));
          controller.error(new TypeError('terminated: simulated upstream reset'));
        }
      });
      return new Response(stream, {
        status: 206,
        headers: {
          'Content-Type': 'audio/mp4',
          'Content-Range': `bytes ${start}-${end}/${totalLen}`
        }
      });
    }

    const slice = payload.subarray(start, end + 1);
    return new Response(slice, {
      status: 206,
      headers: {
        'Content-Type': 'audio/mp4',
        'Content-Length': String(slice.length),
        'Content-Range': `bytes ${start}-${end}/${totalLen}`
      }
    });
  };

  const targetUrl = `https://rr1---sn-test.googlevideo.com/videoplayback?id=retrytest1&itag=140&mime=audio%2Fmp4&clen=${totalLen}&c=VISIONOS`;
  const srv = http.createServer(async (req, res) => {
    await handleMediaProxy(req, res, targetUrl, 'qtb_tok', 'http://127.0.0.1', '', { fetchImpl: mockFetch });
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  try {
    const port = srv.address().port;
    const resp = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy`, {
      headers: { Range: 'bytes=0-' }
    });
    assert.equal(resp.status, 206);
    assert.equal(Number(resp.headers.get('content-length')), totalLen);
    const received = Buffer.from(await resp.arrayBuffer());
    assert.equal(received.length, totalLen);
    assert.equal(Buffer.compare(received, payload), 0, 'Recovered byte stream must match original payload bit-for-bit');
    assert.equal(injected503, true);
    assert.equal(injectedReset, true);
    assert.ok(fetchCount >= 5, `Expected retries + chunks, saw ${fetchCount} fetches`);
  } finally {
    await new Promise((r) => srv.close(r));
  }
});

test('FastTvSolver._verifyVodPastCutoff rejects 60s-cutoff 403 clients and swaps blocked audio track', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'qtube-solver-test-'));
  try {
    const solver = new FastTvSolver(dir);
    const vidUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=299&clen=100000000&c=IOS';
    const badAudioUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=140&clen=5000000&c=IOS';
    const goodAudioUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=251&clen=5000000&c=TVHTML5';

    // Case 1: Video returns 403 past 65s -> reject entire client
    solver._probeSingleByte = async (url) => (url === vidUrl ? 403 : 206);
    const rejected = await solver._verifyVodPastCutoff(
      {
        result: { isLive: false, durationSec: 300, videoUrl: vidUrl, audioUrl: badAudioUrl, formats: [{ videoUrl: vidUrl, audioUrl: badAudioUrl }] },
        audioCandidates: [{ itag: 140, url: badAudioUrl, mimeType: 'audio/mp4' }]
      },
      { key: 'IOS', ua: IOS_UA },
      ''
    );
    assert.equal(rejected, false);

    // Case 2: Video returns 206, primary audio returns 403, alternate audio returns 206 -> swap audio cleanly!
    solver._probeSingleByte = async (url) => (url === badAudioUrl ? 403 : 206);
    const built = {
      result: {
        isLive: false,
        durationSec: 300,
        videoUrl: vidUrl,
        audioUrl: badAudioUrl,
        formats: [{ videoUrl: vidUrl, audioUrl: badAudioUrl, acodec: 'audio/mp4' }]
      },
      audioCandidates: [
        { itag: 140, url: badAudioUrl, mimeType: 'audio/mp4' },
        { itag: 251, url: goodAudioUrl, mimeType: 'audio/webm; codecs="opus"' }
      ]
    };
    const swapped = await solver._verifyVodPastCutoff(built, { key: 'TV_SAMSUNG', ua: VISIONOS_UA }, '');
    assert.equal(swapped, true);
    assert.equal(built.result.audioUrl, goodAudioUrl);
    assert.equal(built.result.formats[0].audioUrl, goodAudioUrl);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('handleMediaProxy serves HEAD from headCache and pipelines next chunk on GET headCache hit', async () => {
  const totalLen = 700 * 1024;
  const payload = Buffer.alloc(totalLen);
  for (let i = 0; i < totalLen; i++) payload[i] = (i * 17 + 3) & 0xff;
  const targetUrl = `https://rr2---sn-test.googlevideo.com/videoplayback?id=headpipet1&itag=299&mime=video%2Fmp4&clen=${totalLen}&c=VISIONOS`;

  const ranges = [];
  const mockFetch = async (_url, opts) => {
    const rangeHdr = String(opts?.headers?.Range || opts?.headers?.range || '');
    ranges.push(rangeHdr);
    const m = /^bytes=(\d+)-(\d+)$/.exec(rangeHdr);
    assert.ok(m, `Expected bounded Range, got: ${rangeHdr}`);
    const start = Number(m[1]);
    const end = Math.min(totalLen - 1, Number(m[2]));
    const slice = payload.subarray(start, end + 1);
    return new Response(slice, {
      status: 206,
      headers: {
        'Content-Type': 'video/mp4',
        'Content-Length': String(slice.length),
        'Content-Range': `bytes ${start}-${end}/${totalLen}`
      }
    });
  };

  const srv = http.createServer(async (req, res) => {
    await handleMediaProxy(req, res, targetUrl, 'qtb_tok', 'http://127.0.0.1', '', { fetchImpl: mockFetch });
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  try {
    const port = srv.address().port;
    // 1. Cold GET populates 512 KiB headCache and streams full 700 KiB payload.
    const r1 = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy`, { headers: { Range: 'bytes=0-' } });
    assert.equal(r1.status, 206);
    const b1 = Buffer.from(await r1.arrayBuffer());
    assert.equal(Buffer.compare(b1, payload), 0);

    // 2. Warm HEAD must hit headCache with ZERO additional upstream fetches.
    const beforeHead = ranges.length;
    const rh = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy`, { method: 'HEAD' });
    assert.equal(rh.status, 200);
    assert.equal(Number(rh.headers.get('content-length')), totalLen);
    assert.equal(ranges.length, beforeHead, 'HEAD should be served directly from headCache');

    // 3. Warm GET must skip 0..256KiB (small-stream first chunk) upstream and fetch only bytes=262144-(totalLen-1).
    const beforeWarmGet = ranges.length;
    const r2 = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy`, { headers: { Range: 'bytes=0-' } });
    assert.equal(r2.status, 206);
    const b2 = Buffer.from(await r2.arrayBuffer());
    assert.equal(Buffer.compare(b2, payload), 0);
    assert.deepEqual(ranges.slice(beforeWarmGet), [`bytes=${256 * 1024}-${totalLen - 1}`]);
  } finally {
    await new Promise((r) => srv.close(r));
  }
});

test('FastTvSolver.resolve records visionOsTried and cools down TV_DOWNGRADED on late-byte 403', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'qtube-solver-cd-'));
  try {
    const solver = new FastTvSolver(dir);
    solver._ensureVisitorData = async () => 'CgTestVisitorData1234567890';
    solver._ensureReady = async () => ({ sts: 20000, preprocessedPlayer: 'ok' });

    const triedKeys = [];
    solver._tryInnerTubeClient = async (cfg) => {
      triedKeys.push(cfg.key);
      if (cfg.key === 'TV_DOWNGRADED' && cfg.cooldownOnLate403) {
        solver._coolDownClient(cfg.key, 'GVS 403 past 60s cutoff');
        return null;
      }
      return null;
    };

    const meta = { visionOsTried: false };
    await solver.resolve('dQw4w9WgXcQ', 1080, 'SAPISID=abc', meta);
    assert.equal(meta.visionOsTried, true);
    assert.equal(solver._isClientCooledDown('TV_DOWNGRADED'), true);
    assert.equal(triedKeys[0], 'TV_DOWNGRADED');
    assert.ok(triedKeys.includes('VISIONOS'));

    // Next resolve skips cooled-down TV_DOWNGRADED and goes straight to VISIONOS.
    triedKeys.length = 0;
    const meta2 = { visionOsTried: false };
    await solver.resolve('dQw4w9WgXcQ', 1080, 'SAPISID=abc', meta2);
    assert.equal(triedKeys[0], 'VISIONOS');
    assert.equal(meta2.visionOsTried, true);
    assert.ok(triedKeys.includes('WEB_SAFARI'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('FastTvSolver live HLS skips unused adaptiveFormat decipher, validates manifest, and rescues via WEB_SAFARI', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'qtube-live-hls-test-'));
  const origFetch = globalThis.fetch;
  try {
    const solver = new FastTvSolver(dir);
    solver._decipherFormats = (rawFormats) => {
      if (Array.isArray(rawFormats) && rawFormats.length > 0) {
        throw new Error('Should not decipher adaptiveFormats for live HLS');
      }
      return [];
    };
    const liveUrl = 'https://manifest.googlevideo.com/api/manifest/hls_variant/id/live123/c/WEB/file/index.m3u8';
    const built = solver._buildStreamResult(
      'live1234567',
      {
        videoDetails: { title: 'Live Talk', author: 'Chan', isLive: true, lengthSeconds: '0' },
        streamingData: {
          hlsManifestUrl: liveUrl,
          adaptiveFormats: [{ signatureCipher: 's=abc&url=https://rr1.googlevideo.com/videoplayback' }]
        }
      },
      1080,
      'test',
      null
    );
    assert.equal(built?.result?.isLive, true);
    assert.equal(built?.result?.hlsUrl, liveUrl);

    // Promote HTTPS hlsManifestUrl when adaptive/muxed formats are empty even if isLive flag is omitted
    const promoted = solver._buildStreamResult(
      'live1234567',
      {
        videoDetails: { title: 'Edge Live', author: 'Chan', isLive: false, lengthSeconds: '10' },
        streamingData: { hlsManifestUrl: liveUrl, adaptiveFormats: [], formats: [] }
      },
      1080,
      'test',
      null
    );
    assert.equal(promoted?.result?.isLive, true);
    assert.equal(promoted?.result?.hlsUrl, liveUrl);

    // _verifyLiveHlsManifest rejects HTTP 403, HTML body, encrypted manifest, accepts valid #EXTM3U
    globalThis.fetch = async () => new Response('Forbidden', { status: 403 });
    assert.equal(await solver._verifyLiveHlsManifest(liveUrl, { key: 'IOS', ua: IOS_UA }, ''), false);

    globalThis.fetch = async () => new Response('<html>bot check</html>', { status: 200 });
    assert.equal(await solver._verifyLiveHlsManifest(liveUrl, { key: 'IOS', ua: IOS_UA }, ''), false);

    globalThis.fetch = async () => new Response('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="https://example.com/k"\n', { status: 200 });
    assert.equal(await solver._verifyLiveHlsManifest(liveUrl, { key: 'IOS', ua: IOS_UA }, ''), false);

    globalThis.fetch = async () => new Response('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nhttps://manifest.googlevideo.com/api/manifest/hls_playlist/x/index.m3u8\n', { status: 200 });
    assert.equal(await solver._verifyLiveHlsManifest(liveUrl, { key: 'WEB_SAFARI', ua: VISIONOS_UA, sendWebOrigin: true, useCookie: true }, 'SID=1'), true);
  } finally {
    globalThis.fetch = origFetch;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('handleMediaProxy retries transient live HLS playlist/segment errors and rejects non-EXTM3U 200', async () => {
  const segBody = Buffer.from([0x47, 0x00, 0x11, 0x22, 0x33]);
  let playlistCalls = 0;
  let segCalls = 0;
  const mockFetch = async (url) => {
    if (String(url).includes('bad.m3u8')) {
      return new Response('<html>oops</html>', {
        status: 200,
        headers: { 'Content-Type': 'application/vnd.apple.mpegurl' }
      });
    }
    if (String(url).includes('index.m3u8')) {
      playlistCalls++;
      if (playlistCalls === 1) return new Response('err', { status: 503 });
      if (playlistCalls === 2) throw new TypeError('simulated reset');
      return new Response(
        '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\nhttps://rr1---sn.googlevideo.com/videoplayback/id/a/file/seg.ts\n',
        { status: 200, headers: { 'Content-Type': 'application/vnd.apple.mpegurl' } }
      );
    }
    segCalls++;
    if (segCalls === 1) return new Response('busy', { status: 429 });
    return new Response(segBody, { status: 200, headers: { 'Content-Type': 'video/mp2t' } });
  };

  const srv = http.createServer(async (req, res) => {
    const reqUrl = new URL(req.url, 'http://127.0.0.1');
    await handleMediaProxy(req, res, reqUrl.searchParams.get('url'), 'tok', 'http://127.0.0.1', '', { fetchImpl: mockFetch });
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  try {
    const port = srv.address().port;
    const plResp = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy?url=${encodeURIComponent('https://manifest.googlevideo.com/api/manifest/hls_playlist/id/a/file/index.m3u8')}`);
    assert.equal(plResp.status, 200);
    const plText = await plResp.text();
    assert.ok(plText.startsWith('#EXTM3U'));
    assert.equal(playlistCalls, 3);

    const segResp = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy?url=${encodeURIComponent('https://rr1---sn.googlevideo.com/videoplayback/id/a/file/seg.ts')}`);
    assert.equal(segResp.status, 200);
    assert.equal(Buffer.compare(Buffer.from(await segResp.arrayBuffer()), segBody), 0);
    assert.equal(segCalls, 2);

    const badResp = await fetch(`http://127.0.0.1:${port}/api/v1/media/proxy?url=${encodeURIComponent('https://manifest.googlevideo.com/api/manifest/hls_playlist/id/a/file/bad.m3u8')}`);
    assert.equal(badResp.status, 502);
  } finally {
    await new Promise((r) => srv.close(r));
  }
});
