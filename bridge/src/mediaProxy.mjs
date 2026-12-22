import { Readable } from 'node:stream';
import { buildMediaProxyUrl } from './publicUrl.mjs';

const ALLOWED_HOST_SUFFIXES = [
  '.googlevideo.com',
  '.ytimg.com',
  '.ggpht.com',
  '.googleusercontent.com'
];

const ALLOWED_EXACT_HOSTS = new Set([
  'i.ytimg.com',
  'i1.ytimg.com',
  'i2.ytimg.com',
  'i3.ytimg.com',
  'i4.ytimg.com',
  'i9.ytimg.com',
  's.ytimg.com',
  'yt3.ggpht.com',
  'yt3.googleusercontent.com',
  'lh3.googleusercontent.com',
  'www.gstatic.com',
  'fonts.gstatic.com',
  'manifest.googlevideo.com'
]);

const VIDEO_FIRST_CHUNK_BYTES = 512 * 1024;      // 512 KiB first chunk for fast TTFB + MP4 moov probe
const VIDEO_STREAM_CHUNK_BYTES = 2 * 1024 * 1024; // 2 MiB steady-state video chunk (fast transfer, zero idle-upstream stall)
const AUDIO_FIRST_CHUNK_BYTES = 256 * 1024;       // 256 KiB first audio chunk (~16s of 128kbps AAC)
const AUDIO_STREAM_CHUNK_BYTES = 512 * 1024;      // 512 KiB steady-state audio chunk (~32s, prevents multi-minute upstream stall)
const SMALL_STREAM_THRESHOLD_BYTES = 16 * 1024 * 1024;
const MAX_CHUNK_RETRIES = 3;
const UPSTREAM_CONNECT_TIMEOUT_MS = 8_000;
const UPSTREAM_READ_STALL_TIMEOUT_MS = 12_000;
const WARM_HEAD_BYTES = 512 * 1024;         // Default 512 KiB pre-warmed RAM head
const WARM_HEAD_MAX_BYTES = 2 * 1024 * 1024; // Up to 2 MiB per Short for instant zero-stall swipe playback
const HEAD_CACHE_MAX_MB = Math.max(8, Math.min(256, Number(process.env.HEAD_CACHE_MAX_MB) || 64));
const HEAD_CACHE_MAX_BYTES = HEAD_CACHE_MAX_MB * 1024 * 1024;
const HEAD_CACHE_MAX_ENTRIES = Math.max(20, Math.min(160, Math.round(HEAD_CACHE_MAX_MB * 1.25)));
const HEAD_CACHE_TTL_MS = 12 * 60_000;

const headCache = new Map(); // key -> { at, totalSize, contentType, data: Buffer }
let headCacheBytes = 0;
const warmingKeys = new Set();

export function selectChunkSize(targetUrl, totalSize, isFirstChunk) {
  const raw = String(targetUrl || '').toLowerCase();
  const isAudioHint = raw.includes('mime=audio') || raw.includes('mime%3daudio');
  const isSmallStream = isAudioHint || (Number(totalSize) > 0 && Number(totalSize) <= SMALL_STREAM_THRESHOLD_BYTES);
  if (isSmallStream) {
    return isFirstChunk ? AUDIO_FIRST_CHUNK_BYTES : AUDIO_STREAM_CHUNK_BYTES;
  }
  return isFirstChunk ? VIDEO_FIRST_CHUNK_BYTES : VIDEO_STREAM_CHUNK_BYTES;
}

export function isAllowedMediaUrl(rawUrl) {
  let parsed;
  try {
    parsed = new URL(String(rawUrl || '').trim());
  } catch (_) {
    return false;
  }
  if (parsed.protocol !== 'https:') {
    return false;
  }
  const host = parsed.hostname.toLowerCase();
  if (host === 'www.youtube.com' && parsed.pathname.startsWith('/s/gaming/emoji/')) {
    return true;
  }
  if (ALLOWED_EXACT_HOSTS.has(host)) {
    return true;
  }
  return ALLOWED_HOST_SUFFIXES.some(suffix => host.endsWith(suffix) && host.length > suffix.length);
}

function hasYouTubeClientTag(rawUrl, clientName) {
  const u = String(rawUrl || '');
  return new RegExp(`(?:[/?&]|%2[fF]|%3[fF]|%26)c(?:=|/|%3[dD]|%2[fF])${clientName}(?=[/?&#]|%2[fF]|%3[fF]|%26|$)`, 'i').test(u);
}

export function buildUpstreamHeaders(targetUrl, cookieHeader) {
  const isVisionOs = hasYouTubeClientTag(targetUrl, 'VISIONOS');
  const isIosStream = hasYouTubeClientTag(targetUrl, 'IOS');
  const isAndroidVr = hasYouTubeClientTag(targetUrl, 'ANDROID_VR');
  const isTvStream = hasYouTubeClientTag(targetUrl, 'TVHTML5');
  if (isVisionOs) {
    // VISIONOS 1.02 uses Safari/visionOS UA and must NOT receive Web Cookie / Origin / Referer.
    return {
      'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15',
      'Accept': '*/*',
      'Accept-Encoding': 'identity'
    };
  }
  if (isIosStream) {
    // Native Apple client streams MUST NOT receive Web Cookie / Origin / Referer or Google returns 403.
    return {
      'User-Agent': 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      'Accept': '*/*',
      'Accept-Encoding': 'identity'
    };
  }
  if (isAndroidVr) {
    return {
      'User-Agent': 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
      'Accept': '*/*',
      'Accept-Encoding': 'identity'
    };
  }
  if (isTvStream) {
    return {
      'User-Agent': 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version',
      'Accept': '*/*',
      'Accept-Encoding': 'identity'
    };
  }
  const headers = {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36',
    'Accept': '*/*',
    'Accept-Encoding': 'identity',
    'Origin': 'https://www.youtube.com',
    'Referer': 'https://www.youtube.com/'
  };
  if (cookieHeader && targetUrl.includes('googlevideo.com')) {
    headers['Cookie'] = cookieHeader;
  }
  return headers;
}

function parseClientRange(rangeHeader) {
  if (!rangeHeader) return null;
  const m = /^bytes=(\d+)-(\d*)$/i.exec(String(rangeHeader).trim());
  if (!m) return null;
  const start = Number(m[1]);
  const end = m[2] ? Number(m[2]) : null;
  if (!Number.isFinite(start) || start < 0) return null;
  if (end !== null && (!Number.isFinite(end) || end < start)) return null;
  return { start, end };
}

function parseTotalFromContentRange(cr) {
  if (!cr) return 0;
  const m = /\/(\d+)$/.exec(String(cr).trim());
  return m ? Number(m[1]) : 0;
}

function parseClenFromUrl(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const clen = Number(u.searchParams.get('clen') || 0);
    return Number.isFinite(clen) && clen > 0 ? clen : 0;
  } catch (_) {
    return 0;
  }
}

function headCacheKeyFor(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const id = u.searchParams.get('id') || '';
    const itag = u.searchParams.get('itag') || '';
    const ei = u.searchParams.get('ei') || '';
    if (id && itag) return `${id}|${itag}|${ei}`;
  } catch (_) {}
  return '';
}

let activeWarmCount = 0;
const warmWaitQueue = [];
const MAX_CONCURRENT_WARMS = 4;

async function acquireWarmSlot() {
  if (activeWarmCount >= MAX_CONCURRENT_WARMS) {
    await new Promise((r) => warmWaitQueue.push(r));
  }
  activeWarmCount += 1;
}

function releaseWarmSlot() {
  activeWarmCount = Math.max(0, activeWarmCount - 1);
  const next = warmWaitQueue.shift();
  if (next) next();
}

function putHeadCache(key, entry) {
  if (!key || !entry?.data?.length || entry.data.length > HEAD_CACHE_MAX_BYTES) return;
  const prev = headCache.get(key);
  if (prev) {
    headCacheBytes = Math.max(0, headCacheBytes - (prev.data?.length || 0));
    headCache.delete(key);
  }
  headCache.set(key, entry);
  headCacheBytes += entry.data.length;
  while (headCache.size > HEAD_CACHE_MAX_ENTRIES || headCacheBytes > HEAD_CACHE_MAX_BYTES) {
    const oldestKey = headCache.keys().next().value;
    const oldest = headCache.get(oldestKey);
    headCacheBytes = Math.max(0, headCacheBytes - (oldest?.data?.length || 0));
    headCache.delete(oldestKey);
  }
}

export function sweepExpiredHeadCache(now = Date.now()) {
  let evicted = 0;
  for (const [key, entry] of Array.from(headCache.entries())) {
    if (!entry || now - entry.at >= HEAD_CACHE_TTL_MS) {
      headCacheBytes = Math.max(0, headCacheBytes - (entry?.data?.length || 0));
      headCache.delete(key);
      evicted++;
    }
  }
  return evicted;
}

export function getHeadCacheStats() {
  return {
    headCacheEntries: headCache.size,
    headCacheMb: Math.round((headCacheBytes / (1024 * 1024)) * 10) / 10,
    headCacheMaxMb: HEAD_CACHE_MAX_MB
  };
}

export async function warmMediaHead(targetUrl, cookieHeader = '', maxBytes = WARM_HEAD_BYTES) {
  if (!targetUrl || !isAllowedMediaUrl(targetUrl)) return false;
  if (!targetUrl.includes('googlevideo.com') || targetUrl.includes('.m3u8') || targetUrl.includes('hls_playlist')) {
    return false;
  }
  const cacheKey = headCacheKeyFor(targetUrl);
  if (!cacheKey) return false;
  const targetBytes = Math.max(128 * 1024, Math.min(WARM_HEAD_MAX_BYTES, Number(maxBytes) || WARM_HEAD_BYTES));
  const clen = parseClenFromUrl(targetUrl);
  const desiredBytes = clen > 0 ? Math.min(clen, targetBytes) : targetBytes;
  const existing = headCache.get(cacheKey);
  if (existing && (Date.now() - existing.at < HEAD_CACHE_TTL_MS)) {
    const coveredAll = existing.totalSize > 0 && existing.data.length >= existing.totalSize;
    if (coveredAll || existing.data.length >= desiredBytes) {
      return true;
    }
  }
  if (warmingKeys.has(cacheKey)) {
    return false;
  }
  warmingKeys.add(cacheKey);
  await acquireWarmSlot();
  try {
    const endByte = clen > 0 ? Math.min(clen - 1, desiredBytes - 1) : (desiredBytes - 1);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 10000);
    if (timer.unref) timer.unref();
    try {
      const resp = await fetch(targetUrl, {
        method: 'GET',
        headers: { ...buildUpstreamHeaders(targetUrl, cookieHeader), Range: `bytes=0-${endByte}` },
        redirect: 'follow',
        signal: controller.signal
      });
      if (!resp.ok && resp.status !== 206) {
        try { await resp.body?.cancel(); } catch (_) {}
        return false;
      }
      const crTotal = parseTotalFromContentRange(resp.headers.get('content-range'));
      const clHdr = Number(resp.headers.get('content-length') || 0);
      const totalSize = crTotal > 0 ? crTotal : (resp.status === 200 && clHdr > 0 ? clHdr : clen);
      const contentType = resp.headers.get('content-type') || 'video/mp4';
      // Stream-read strictly up to desiredBytes (guards against HTTP 200 full-video OOM!)
      let buf;
      if (resp.body && typeof resp.body.getReader === 'function') {
        const reader = resp.body.getReader();
        const chunks = [];
        let got = 0;
        try {
          while (got < desiredBytes) {
            const { done, value } = await reader.read();
            if (done) break;
            if (!value || value.byteLength === 0) continue;
            const take = Math.min(value.byteLength, desiredBytes - got);
            chunks.push(Buffer.from(value.buffer, value.byteOffset, take));
            got += take;
            if (got >= desiredBytes) {
              await reader.cancel().catch(() => {});
              break;
            }
          }
        } finally {
          try { reader.releaseLock(); } catch {}
        }
        buf = Buffer.concat(chunks);
      } else {
        if (clHdr > desiredBytes * 2) return false;
        const rawBuf = Buffer.from(await resp.arrayBuffer());
        buf = rawBuf.length > desiredBytes ? rawBuf.subarray(0, desiredBytes) : rawBuf;
      }
      if (buf.length > 0 && buf.length <= WARM_HEAD_MAX_BYTES) {
        putHeadCache(cacheKey, { at: Date.now(), totalSize, contentType, data: buf });
        return true;
      }
      return false;
    } finally {
      clearTimeout(timer);
    }
  } catch (_) {
    return false;
  } finally {
    releaseWarmSlot();
    warmingKeys.delete(cacheKey);
  }
}

const MAX_LIVE_HLS_SEGMENTS = 18;

function trimLiveDvrPlaylist(lines) {
  const hasEndlist = lines.some(l => l.trim().startsWith('#EXT-X-ENDLIST'));
  const extinfIndices = [];
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].trim().startsWith('#EXTINF:')) {
      extinfIndices.push(i);
    }
  }
  if (hasEndlist || extinfIndices.length <= MAX_LIVE_HLS_SEGMENTS + 6) {
    return lines;
  }
  // Keep only the latest MAX_LIVE_HLS_SEGMENTS segments so 4-hour DVR live playlists shrink from ~5 MB to ~25 KB.
  const firstSegLine = extinfIndices[0];
  const keepFromSeg = extinfIndices.length - MAX_LIVE_HLS_SEGMENTS;
  let keepFromLine = extinfIndices[keepFromSeg];
  // Include any per-segment tags immediately preceding the kept #EXTINF (e.g., #EXT-X-PROGRAM-DATE-TIME / #EXT-X-DISCONTINUITY)
  while (keepFromLine > firstSegLine) {
    const prev = lines[keepFromLine - 1].trim();
    if (prev.startsWith('#EXT-X-PROGRAM-DATE-TIME:') || prev.startsWith('#EXT-X-DISCONTINUITY') || prev.startsWith('#EXT-X-KEY:')) {
      keepFromLine--;
    } else {
      break;
    }
  }

  let droppedDiscontinuities = 0;
  let lastInitMapLine = '';
  let lastKeyLine = '';
  for (let i = firstSegLine; i < keepFromLine; i++) {
    const t = lines[i].trim();
    if (t === '#EXT-X-DISCONTINUITY') {
      droppedDiscontinuities++;
    } else if (t.startsWith('#EXT-X-MAP:')) {
      lastInitMapLine = lines[i];
    } else if (t.startsWith('#EXT-X-KEY:')) {
      lastKeyLine = lines[i];
    }
  }

  const headerLines = [];
  let hasDiscSeq = false;
  for (let i = 0; i < firstSegLine; i++) {
    const line = lines[i];
    const t = line.trim();
    if (t.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      const baseSeq = Number.parseInt(t.slice('#EXT-X-MEDIA-SEQUENCE:'.length), 10) || 0;
      headerLines.push(`#EXT-X-MEDIA-SEQUENCE:${baseSeq + keepFromSeg}`);
    } else if (t.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE:')) {
      hasDiscSeq = true;
      const baseDisc = Number.parseInt(t.slice('#EXT-X-DISCONTINUITY-SEQUENCE:'.length), 10) || 0;
      headerLines.push(`#EXT-X-DISCONTINUITY-SEQUENCE:${baseDisc + droppedDiscontinuities}`);
    } else if (t.startsWith('#EXT-X-PROGRAM-DATE-TIME:') || t === '#EXT-X-DISCONTINUITY') {
      // Skip initial-segment tags belonging to dropped segments
      if (t === '#EXT-X-DISCONTINUITY') droppedDiscontinuities++;
    } else {
      headerLines.push(line);
    }
  }
  if (!hasDiscSeq && droppedDiscontinuities > 0) {
    headerLines.push(`#EXT-X-DISCONTINUITY-SEQUENCE:${droppedDiscontinuities}`);
  }
  if (lastInitMapLine && !headerLines.some(l => l.trim().startsWith('#EXT-X-MAP:'))) {
    headerLines.push(lastInitMapLine);
  }
  if (lastKeyLine && !lines.slice(keepFromLine, keepFromLine + 3).some(l => l.trim().startsWith('#EXT-X-KEY:'))) {
    headerLines.push(lastKeyLine);
  }
  return headerLines.concat(lines.slice(keepFromLine));
}

export function rewriteHlsPlaylist(body, baseUrl, proxyOrigin, token) {
  const wrap = (rawRef) => {
    let resolved;
    try {
      resolved = new URL(rawRef.trim(), baseUrl).toString();
    } catch (_) {
      return rawRef;
    }
    if (!isAllowedMediaUrl(resolved)) {
      return rawRef;
    }
    return buildMediaProxyUrl(proxyOrigin, resolved, token);
  };
  const trimmedLines = trimLiveDvrPlaylist(body.split(/\r?\n/));
  return trimmedLines
    .map((line) => {
      const trimmed = line.trim();
      if (!trimmed) return line;
      if (trimmed.startsWith('#')) {
        return line.replace(/URI="([^"]+)"/g, (_match, uri) => `URI="${wrap(uri)}"`);
      }
      return wrap(trimmed);
    })
    .join('\n');
}

async function writeChunkWithBackpressure(res, buf) {
  if (res.destroyed || res.writableEnded) return false;
  if (!res.write(buf)) {
    await new Promise((resolve) => {
      const done = () => {
        res.off('drain', done);
        res.off('close', done);
        res.off('error', done);
        resolve();
      };
      res.once('drain', done);
      res.once('close', done);
      res.once('error', done);
    });
  }
  return !res.destroyed && !res.writableEnded;
}

async function readWithTimeout(reader, timeoutMs, abortCtrl) {
  let timer = null;
  try {
    return await Promise.race([
      reader.read(),
      new Promise((_, reject) => {
        timer = setTimeout(() => {
          try { abortCtrl.abort(); } catch (_) {}
          reject(new Error(`Upstream read stalled > ${timeoutMs}ms`));
        }, timeoutMs);
      })
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

function delayMs(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Transparently turns open-ended Range (bytes=0-) or large Range requests into YouTube-accepted
 * bounded byte-range chunks (adaptive for audio vs video) with mid-stream upstream retry and
 * stall watchdogs so libmpv/ffmpeg NEVER freezes when Google drops an idle or paused connection.
 */
async function handleChunkedVideoPlayback(req, res, targetUrl, baseHeaders, fetchImpl = fetch) {
  const clientRange = parseClientRange(req.headers.range);
  const start = clientRange ? clientRange.start : 0;
  let totalSize = parseClenFromUrl(targetUrl);

  let clientClosed = false;
  let activeUpstreamCtrl = null;
  const onDisconnect = () => {
    if (res.writableEnded) return;
    clientClosed = true;
    try { activeUpstreamCtrl?.abort(); } catch (_) {}
  };
  res.on('close', onDisconnect);
  req.on('aborted', onDisconnect);

  const cacheKey = headCacheKeyFor(targetUrl);
  const cachedHead = cacheKey ? headCache.get(cacheKey) : null;
  const headValid = cachedHead && (Date.now() - cachedHead.at < HEAD_CACHE_TTL_MS);

  // HEAD probe: serve instantly from RAM head cache when valid; otherwise do a 1-byte bounded fetch.
  if (req.method === 'HEAD') {
    if (headValid && cachedHead.totalSize > 0) {
      res.writeHead(200, {
        'Content-Type': cachedHead.contentType || 'video/mp4',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'private, max-age=300',
        'Content-Length': String(cachedHead.totalSize)
      });
      res.end();
      res.off('close', onDisconnect);
      req.off('aborted', onDisconnect);
      return;
    }
    const ctrl = new AbortController();
    activeUpstreamCtrl = ctrl;
    const timer = setTimeout(() => ctrl.abort(), UPSTREAM_CONNECT_TIMEOUT_MS);
    try {
      const probe = await fetchImpl(targetUrl, {
        method: 'GET',
        headers: { ...baseHeaders, Range: 'bytes=0-0' },
        redirect: 'follow',
        signal: ctrl.signal
      });
      if (!probe.ok && probe.status !== 206) {
        try { await probe.body?.cancel(); } catch (_) {}
        res.writeHead(probe.status, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end();
        return;
      }
      const crTotal = parseTotalFromContentRange(probe.headers.get('content-range'));
      if (crTotal > 0) totalSize = crTotal;
      try { await probe.body?.cancel(); } catch (_) {}
      const outHeaders = {
        'Content-Type': probe.headers.get('content-type') || 'video/mp4',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'private, max-age=300'
      };
      if (totalSize > 0) outHeaders['Content-Length'] = String(totalSize);
      res.writeHead(200, outHeaders);
      res.end();
    } catch (_) {
      if (!res.headersSent) {
        res.writeHead(502);
        res.end();
      }
    } finally {
      clearTimeout(timer);
      activeUpstreamCtrl = null;
      res.off('close', onDisconnect);
      req.off('aborted', onDisconnect);
    }
    return;
  }

  let pos = start;
  let reqEnd = clientRange && clientRange.end !== null
    ? clientRange.end
    : (totalSize > 0 ? totalSize - 1 : -1);
  let headersWritten = false;
  let isFirstChunk = true;
  let consecutiveFailures = 0;
  let prefetchedNext = null;

  try {
    // Serve initial bytes instantly from RAM head cache if available (cuts ffmpeg re-probe to <1ms!)
    // and pipeline the next upstream Range request in parallel to hide the first RTT.
    if (headValid && start < cachedHead.data.length) {
      if (cachedHead.totalSize > 0) {
        totalSize = cachedHead.totalSize;
        if (reqEnd < 0 || reqEnd >= totalSize) reqEnd = totalSize - 1;
      }
      const sliceEnd = Math.min(cachedHead.data.length - 1, reqEnd >= 0 ? reqEnd : cachedHead.data.length - 1);
      const outHeaders = {
        'Content-Type': cachedHead.contentType || 'video/mp4',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'private, max-age=300'
      };
      if (totalSize > 0) {
        const length = reqEnd - start + 1;
        outHeaders['Content-Length'] = String(length);
        if (clientRange) {
          outHeaders['Content-Range'] = `bytes ${start}-${reqEnd}/${totalSize}`;
        }
      }
      res.writeHead(clientRange ? 206 : 200, outHeaders);
      headersWritten = true;
      isFirstChunk = false;
      const nextPos = sliceEnd + 1;
      const moreNeeded = (reqEnd < 0 || nextPos <= reqEnd) && !(totalSize > 0 && nextPos >= totalSize);
      if (moreNeeded && !clientClosed && !res.destroyed) {
        const nextChunkSize = selectChunkSize(targetUrl, totalSize, false);
        let nextChunkEnd = nextPos + nextChunkSize - 1;
        if (reqEnd >= 0 && nextChunkEnd > reqEnd) {
          nextChunkEnd = reqEnd;
        } else if (totalSize > 0 && nextChunkEnd >= totalSize) {
          nextChunkEnd = totalSize - 1;
        }
        const nextCtrl = new AbortController();
        const nextTimer = setTimeout(() => nextCtrl.abort(), UPSTREAM_CONNECT_TIMEOUT_MS);
        if (nextTimer.unref) nextTimer.unref();
        activeUpstreamCtrl = nextCtrl;
        const nextPromise = Promise.resolve().then(() => fetchImpl(targetUrl, {
          method: 'GET',
          headers: { ...baseHeaders, Range: `bytes=${nextPos}-${nextChunkEnd}` },
          redirect: 'follow',
          signal: nextCtrl.signal
        })).then(
          (resp) => {
            if (clientClosed || res.destroyed) {
              try { resp?.body?.cancel?.(); } catch (_) {}
            }
            return { ok: true, resp };
          },
          (err) => ({ ok: false, err })
        ).finally(() => clearTimeout(nextTimer));
        prefetchedNext = { chunkStartPos: nextPos, chunkEnd: nextChunkEnd, ctrl: nextCtrl, promise: nextPromise };
      }
      const ok = await writeChunkWithBackpressure(res, cachedHead.data.subarray(start, sliceEnd + 1));
      if (!ok) {
        try { prefetchedNext?.ctrl.abort(); } catch (_) {}
        prefetchedNext = null;
        return;
      }
      pos = nextPos;
      if (reqEnd >= 0 && pos > reqEnd) {
        try { prefetchedNext?.ctrl.abort(); } catch (_) {}
        prefetchedNext = null;
        res.end();
        return;
      }
    }

    while (!clientClosed && !res.destroyed) {
      if (reqEnd >= 0 && pos > reqEnd) {
        break;
      }
      const chunkSize = selectChunkSize(targetUrl, totalSize, isFirstChunk);
      let chunkEnd = pos + chunkSize - 1;
      if (reqEnd >= 0 && chunkEnd > reqEnd) {
        chunkEnd = reqEnd;
      } else if (totalSize > 0 && chunkEnd >= totalSize) {
        chunkEnd = totalSize - 1;
      }

      const chunkStartPos = pos;
      let chunkCtrl;
      let upstream;
      if (prefetchedNext && prefetchedNext.chunkStartPos === chunkStartPos && prefetchedNext.chunkEnd === chunkEnd) {
        const p = prefetchedNext;
        prefetchedNext = null;
        chunkCtrl = p.ctrl;
        activeUpstreamCtrl = chunkCtrl;
        const settled = await p.promise;
        if (!settled.ok) {
          activeUpstreamCtrl = null;
          if (clientClosed || res.destroyed) return;
          consecutiveFailures++;
          if (consecutiveFailures <= MAX_CHUNK_RETRIES) {
            await delayMs(250 * consecutiveFailures);
            continue;
          }
          throw settled.err;
        }
        upstream = settled.resp;
      } else {
        if (prefetchedNext) {
          try { prefetchedNext.ctrl.abort(); } catch (_) {}
          prefetchedNext = null;
        }
        chunkCtrl = new AbortController();
        activeUpstreamCtrl = chunkCtrl;
        const connectTimer = setTimeout(() => chunkCtrl.abort(), UPSTREAM_CONNECT_TIMEOUT_MS);

        try {
          upstream = await fetchImpl(targetUrl, {
            method: 'GET',
            headers: { ...baseHeaders, Range: `bytes=${chunkStartPos}-${chunkEnd}` },
            redirect: 'follow',
            signal: chunkCtrl.signal
          });
        } catch (fetchErr) {
          clearTimeout(connectTimer);
          activeUpstreamCtrl = null;
          if (clientClosed || res.destroyed) return;
          consecutiveFailures++;
          if (consecutiveFailures <= MAX_CHUNK_RETRIES) {
            await delayMs(250 * consecutiveFailures);
            continue;
          }
          throw fetchErr;
        }
        clearTimeout(connectTimer);
      }

      if (!upstream.ok && upstream.status !== 206) {
        try { await upstream.body?.cancel(); } catch (_) {}
        activeUpstreamCtrl = null;
        const retryableStatus = upstream.status === 429 || upstream.status >= 500;
        if (retryableStatus && consecutiveFailures < MAX_CHUNK_RETRIES && !clientClosed && !res.destroyed) {
          consecutiveFailures++;
          await delayMs(300 * consecutiveFailures);
          continue;
        }
        if (!headersWritten) {
          res.writeHead(upstream.status, { 'Content-Type': 'application/json; charset=utf-8' });
          res.end(JSON.stringify({ ok: false, error: `Upstream returned ${upstream.status}` }));
        } else {
          console.warn(`[MEDIA_PROXY] Mid-stream upstream HTTP ${upstream.status} at byte ${chunkStartPos}/${totalSize}`);
          res.destroy();
        }
        return;
      }

      const contentType = upstream.headers.get('content-type') || 'video/mp4';
      const crTotal = parseTotalFromContentRange(upstream.headers.get('content-range'));
      if (crTotal > 0) {
        totalSize = crTotal;
        if (reqEnd < 0 || reqEnd >= totalSize) {
          reqEnd = totalSize - 1;
        }
      }

      if (!headersWritten) {
        if (totalSize > 0 && start >= totalSize) {
          try { await upstream.body?.cancel(); } catch (_) {}
          res.writeHead(416, { 'Content-Range': `bytes */${totalSize}` });
          res.end();
          return;
        }
        const outHeaders = {
          'Content-Type': contentType,
          'Accept-Ranges': 'bytes',
          'Cache-Control': 'private, max-age=300'
        };
        if (totalSize > 0 && reqEnd >= start) {
          outHeaders['Content-Length'] = String(reqEnd - start + 1);
          if (clientRange) {
            outHeaders['Content-Range'] = `bytes ${start}-${reqEnd}/${totalSize}`;
          }
        }
        res.writeHead(clientRange ? 206 : 200, outHeaders);
        headersWritten = true;
      }

      if (!upstream.body) {
        activeUpstreamCtrl = null;
        break;
      }
      const reader = upstream.body.getReader();
      const shouldCacheHead = isFirstChunk && chunkStartPos === 0 && cacheKey && !headValid;
      const headChunks = shouldCacheHead ? [] : null;
      let headBytes = 0;
      let chunkReceived = 0;
      let midChunkErrored = false;

      try {
        while (!clientClosed && !res.destroyed) {
          const { done, value } = await readWithTimeout(reader, UPSTREAM_READ_STALL_TIMEOUT_MS, chunkCtrl);
          if (done) break;
          if (value && value.byteLength > 0) {
            const buf = Buffer.from(value.buffer, value.byteOffset, value.byteLength);
            chunkReceived += buf.length;
            pos += buf.length;
            consecutiveFailures = 0; // Progress made — reset retry budget!
            if (headChunks && headBytes + buf.length <= VIDEO_FIRST_CHUNK_BYTES) {
              headChunks.push(buf);
              headBytes += buf.length;
            }
            const ok = await writeChunkWithBackpressure(res, buf);
            if (!ok) {
              try { await reader.cancel(); } catch (_) {}
              return;
            }
          }
        }
      } catch (readErr) {
        try { await reader.cancel(); } catch (_) {}
        if (clientClosed || res.destroyed) return;
        midChunkErrored = true;
        consecutiveFailures++;
        if (consecutiveFailures <= MAX_CHUNK_RETRIES) {
          console.warn(`[MEDIA_PROXY] Recovering upstream drop at byte ${pos}/${totalSize} (attempt ${consecutiveFailures}/${MAX_CHUNK_RETRIES}): ${readErr?.message || readErr}`);
          await delayMs(250 * consecutiveFailures);
        } else {
          throw readErr;
        }
      } finally {
        activeUpstreamCtrl = null;
      }

      if (headChunks && headBytes > 0 && !midChunkErrored && chunkReceived === (chunkEnd - chunkStartPos + 1)) {
        putHeadCache(cacheKey, {
          at: Date.now(),
          totalSize,
          contentType,
          data: Buffer.concat(headChunks)
        });
      }

      if (midChunkErrored) {
        // Retry seamlessly from the updated `pos` without tearing down `res`!
        isFirstChunk = false;
        continue;
      }

      if (chunkReceived === 0) {
        if (totalSize > 0 && pos < totalSize && consecutiveFailures < MAX_CHUNK_RETRIES) {
          consecutiveFailures++;
          await delayMs(250 * consecutiveFailures);
          continue;
        }
        break;
      }
      isFirstChunk = false;
      if (totalSize > 0 && pos >= totalSize) break;
      // Guard against infinite re-fetch loop if upstream ignored Range (HTTP 200 without Content-Range & clen=0)
      if (totalSize === 0 && upstream?.status === 200) break;
    }

    if (!res.destroyed && !res.writableEnded) {
      res.end();
    }
  } catch (err) {
    if (!clientClosed && !res.headersSent) {
      res.writeHead(502, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: `Chunk proxy failed: ${err?.message || 'unknown'}` }));
    } else if (!res.destroyed && !res.writableEnded) {
      res.destroy();
    }
  } finally {
    if (prefetchedNext) {
      try { prefetchedNext.ctrl.abort(); } catch (_) {}
      prefetchedNext = null;
    }
    res.off('close', onDisconnect);
    req.off('aborted', onDisconnect);
  }
}

export async function handleMediaProxy(req, res, targetUrl, token, proxyOrigin, cookieHeader = '', options = {}) {
  if (!isAllowedMediaUrl(targetUrl)) {
    res.writeHead(403, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ ok: false, error: 'Host not allowed' }));
    return;
  }

  const fetchImpl = typeof options.fetchImpl === 'function' ? options.fetchImpl : fetch;
  const baseHeaders = buildUpstreamHeaders(targetUrl, cookieHeader);

  // Use transparent bounded chunked-range streaming ONLY for VOD googlevideo.com /videoplayback? URLs
  // (NOT live HLS .ts/.m3u8 segments whose path is /videoplayback/id/.../file/seg.ts or manifest.googlevideo.com).
  const lowerTarget = targetUrl.toLowerCase();
  const isLiveHlsAsset = lowerTarget.includes('/file/seg.') ||
    lowerTarget.includes('/playlist/index.m3u8') ||
    lowerTarget.includes('/hls_playlist/') ||
    lowerTarget.includes('/hls_variant/') ||
    lowerTarget.includes('/source/yt_live_broadcast/') ||
    lowerTarget.includes('manifest.googlevideo.com') ||
    lowerTarget.includes('.m3u8');
  if (lowerTarget.includes('googlevideo.com/videoplayback?') && !isLiveHlsAsset) {
    return await handleChunkedVideoPlayback(req, res, targetUrl, baseHeaders, fetchImpl);
  }

  const headers = { ...baseHeaders };
  if (req.headers.range) {
    headers['Range'] = String(req.headers.range);
  }

  let clientClosed = false;
  let controller = new AbortController();
  let nodeStream = null;
  let streamWatchdog = null;
  const clearWatchdog = () => {
    if (streamWatchdog) {
      clearTimeout(streamWatchdog);
      streamWatchdog = null;
    }
  };
  const onClose = () => {
    clientClosed = true;
    clearWatchdog();
    if (!res.writableEnded) {
      try { controller.abort(); } catch {}
      try { nodeStream?.destroy(); } catch {}
    }
  };
  res.on('close', onClose);
  req.on('aborted', onClose);

  const maxFetchAttempts = isLiveHlsAsset ? 3 : 1;
  let upstream = null;
  let lastFetchErr = null;
  for (let attempt = 0; attempt < maxFetchAttempts && !clientClosed; attempt++) {
    controller = new AbortController();
    const connectTimer = setTimeout(() => controller.abort(), UPSTREAM_CONNECT_TIMEOUT_MS);
    try {
      upstream = await fetchImpl(targetUrl, {
        method: req.method === 'HEAD' ? 'HEAD' : 'GET',
        headers,
        redirect: 'follow',
        signal: controller.signal
      });
      clearTimeout(connectTimer);
      lastFetchErr = null;
      const retryableStatus = isLiveHlsAsset && (upstream.status === 429 || upstream.status >= 500);
      if (retryableStatus && attempt + 1 < maxFetchAttempts && !clientClosed) {
        try { await upstream.body?.cancel(); } catch (_) {}
        upstream = null;
        await delayMs(250 * (attempt + 1));
        continue;
      }
      break;
    } catch (err) {
      clearTimeout(connectTimer);
      lastFetchErr = err;
      if (clientClosed || attempt + 1 >= maxFetchAttempts) {
        break;
      }
      await delayMs(250 * (attempt + 1));
    }
  }
  if (!upstream) {
    res.off('close', onClose);
    req.off('aborted', onClose);
    if (!clientClosed && !res.headersSent) {
      res.writeHead(502, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: `Upstream fetch failed: ${lastFetchErr?.message || 'unknown'}` }));
    }
    return;
  }

  const contentType = upstream.headers.get('content-type') || 'application/octet-stream';
  const lowCt = contentType.toLowerCase();
  const isHls = lowCt.includes('mpegurl') ||
    lowerTarget.includes('.m3u8') ||
    lowerTarget.includes('/playlist/index.m3u8') ||
    lowerTarget.includes('/hls_playlist/') ||
    lowerTarget.includes('/hls_variant/');

  if (isHls && upstream.ok && req.method !== 'HEAD') {
    const hlsTimer = setTimeout(() => controller.abort(), 18_000);
    try {
      const MAX_HLS_BYTES = 24 * 1024 * 1024;
      let text;
      if (upstream.body && typeof upstream.body.getReader === 'function') {
        const reader = upstream.body.getReader();
        const chunks = [];
        let got = 0;
        try {
          while (true) {
            const { done, value } = await reader.read();
            if (done) break;
            if (!value) continue;
            got += value.byteLength;
            if (got > MAX_HLS_BYTES) {
              await reader.cancel().catch(() => {});
              throw new Error('hls_playlist_too_large');
            }
            chunks.push(Buffer.from(value.buffer, value.byteOffset, value.byteLength));
          }
        } finally {
          try { reader.releaseLock(); } catch {}
        }
        text = Buffer.concat(chunks).toString('utf8');
      } else {
        text = await upstream.text();
        if (text.length > MAX_HLS_BYTES) throw new Error('hls_playlist_too_large');
      }
      if (!text.trimStart().startsWith('#EXTM3U')) {
        throw new Error('hls_playlist_invalid');
      }
      const rewritten = rewriteHlsPlaylist(text, upstream.url || targetUrl, proxyOrigin, token);
      const buf = Buffer.from(rewritten, 'utf8');
      res.writeHead(200, {
        'Content-Type': 'application/vnd.apple.mpegurl; charset=utf-8',
        'Content-Length': String(buf.length),
        'Cache-Control': 'no-cache'
      });
      res.end(buf);
    } catch (err) {
      if (!res.headersSent) {
        res.writeHead(502, { 'Content-Type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ ok: false, error: `HLS rewrite failed: ${err?.message || 'unknown'}` }));
      }
    } finally {
      clearTimeout(hlsTimer);
      res.off('close', onClose);
      req.off('aborted', onClose);
    }
    return;
  }

  const outHeaders = {
    'Content-Type': contentType,
    'Accept-Ranges': upstream.headers.get('accept-ranges') || 'bytes',
    'Cache-Control': targetUrl.includes('ytimg.com') || targetUrl.includes('ggpht.com') || targetUrl.includes('gstatic.com')
      ? 'public, max-age=86400'
      : 'private, max-age=300'
  };
  const contentLength = upstream.headers.get('content-length');
  if (contentLength) outHeaders['Content-Length'] = contentLength;
  const contentRange = upstream.headers.get('content-range');
  if (contentRange) outHeaders['Content-Range'] = contentRange;

  res.writeHead(upstream.status, outHeaders);
  if (req.method === 'HEAD' || !upstream.body) {
    try { await upstream.body?.cancel(); } catch (_) {}
    res.off('close', onClose);
    req.off('aborted', onClose);
    res.end();
    return;
  }

  nodeStream = Readable.fromWeb(upstream.body);
  const armStreamWatchdog = () => {
    clearWatchdog();
    streamWatchdog = setTimeout(() => {
      try { controller.abort(); } catch {}
      try { nodeStream?.destroy(new Error('upstream_read_stall')); } catch {}
    }, UPSTREAM_READ_STALL_TIMEOUT_MS);
    if (streamWatchdog.unref) streamWatchdog.unref();
  };
  armStreamWatchdog();
  nodeStream.on('data', armStreamWatchdog);
  const cleanup = () => {
    clearWatchdog();
    res.off('close', onClose);
    req.off('aborted', onClose);
  };
  nodeStream.on('error', () => {
    cleanup();
    try { res.destroy(); } catch (_) {}
  });
  nodeStream.once('end', cleanup);
  res.once('finish', cleanup);
  nodeStream.pipe(res);
}
