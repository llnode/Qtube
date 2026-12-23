import { http, socket } from '@kit.NetworkKit';
import { url as arkUrl, util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  buildUpstreamMediaHeaders,
  isHlsMediaContentType,
  isLiveHlsPlaylistUrl,
  parseClenFromUrl,
  selectLocalChunkSize
} from './LocalApiHelpers';

const TAG = 'QtubeLocalProxy';
const MAX_ENTRIES = 1024;
const MAX_LIVE_SEGMENT_ENTRIES = 512;
const ENTRY_TTL_MS = 35 * 60 * 1000;
const MAX_CONNECTIONS = 32;
const MAX_CHUNK_RETRIES = 3;
const MAX_LIVE_RETRIES = 2;
const MAX_HLS_BYTES = 24 * 1024 * 1024;
const MAX_CONCURRENT_WARMS = 4;
const MAX_HEAD_CACHE_PER_ENTRY = 1024 * 1024;
const MAX_TOTAL_HEAD_CACHE_BYTES = 20 * 1024 * 1024;
const HEADER_IDLE_TIMEOUT_MS = 10000;
const MAX_LIVE_HLS_SEGMENTS = 18;

interface LocalProxyEntry {
  token: string;
  upstreamUrl: string;
  userAgent: string;
  cookieHeader: string;
  sendWebOrigin: boolean;
  isHls: boolean;
  isSegment: boolean;
  contentLength: number;
  mimeType: string;
  createdAt: number;
  headBytes?: Uint8Array;
}

interface ParsedRange {
  hasRange: boolean;
  start: number;
  end: number; // -1 means open-ended
  rawRange: string;
}

interface ParsedHttpReq {
  method: string;
  token: string;
  range: ParsedRange;
}

interface PrefetchedLocalChunk {
  chunkStart: number;
  chunkEnd: number;
  client: http.HttpRequest;
  buffers: ArrayBuffer[];
  badContent: boolean;
  threwErr: boolean;
  httpStatus: number;
  onData?: (chunk: ArrayBuffer) => void;
  donePromise: Promise<void>;
}

function decodeAscii(bytes: Uint8Array): string {
  let out = '';
  const step = 1024;
  for (let i = 0; i < bytes.length; i += step) {
    const end = Math.min(bytes.length, i + step);
    let piece = '';
    for (let j = i; j < end; j++) {
      piece += String.fromCharCode(bytes[j]);
    }
    out += piece;
  }
  return out;
}

function parseRangeHeader(raw: string): ParsedRange {
  const m = /bytes=(\d*)-(\d*)/i.exec(raw || '');
  if (!m) {
    return { hasRange: false, start: 0, end: -1, rawRange: '' };
  }
  const s = m[1] ? Number.parseInt(m[1], 10) : 0;
  const e = m[2] ? Number.parseInt(m[2], 10) : -1;
  if (!Number.isFinite(s) || s < 0) {
    return { hasRange: false, start: 0, end: -1, rawRange: '' };
  }
  return {
    hasRange: true,
    start: s,
    end: Number.isFinite(e) && e >= s ? e : -1,
    rawRange: (raw || '').trim()
  };
}

function parseHttpRequest(rawHeader: string): ParsedHttpReq | undefined {
  const lines = rawHeader.split('\r\n');
  if (lines.length === 0) return undefined;
  const first = lines[0].trim().split(' ');
  if (first.length < 2) return undefined;
  const method = first[0].toUpperCase();
  const target = first[1];
  let token = '';
  const qIdx = target.indexOf('?');
  if (qIdx >= 0) {
    const qs = target.slice(qIdx + 1).split('&');
    for (let i = 0; i < qs.length; i++) {
      const kv = qs[i];
      const eq = kv.indexOf('=');
      if (eq > 0 && kv.slice(0, eq) === 'k') {
        token = decodeURIComponent(kv.slice(eq + 1));
        break;
      }
    }
  }
  let rangeRaw = '';
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i];
    const colon = line.indexOf(':');
    if (colon <= 0) continue;
    if (line.slice(0, colon).trim().toLowerCase() === 'range') {
      rangeRaw = line.slice(colon + 1).trim();
      break;
    }
  }
  return {
    method,
    token,
    range: parseRangeHeader(rangeRaw)
  };
}

function parseTotalFromHeaders(headers: Object | undefined): number {
  if (!headers || typeof headers !== 'object') return 0;
  const rec = headers as Record<string, Object | null | undefined>;
  const keys = Object.keys(rec);
  let contentRange = '';
  let contentLength = '';
  for (let i = 0; i < keys.length; i++) {
    const low = keys[i].toLowerCase();
    const val = rec[keys[i]];
    const strVal = typeof val === 'string' ? val : (Array.isArray(val) && val.length > 0 ? String(val[0]) : '');
    if (low === 'content-range') {
      contentRange = strVal;
    } else if (low === 'content-length') {
      contentLength = strVal;
    }
  }
  if (contentRange) {
    const m = /\/(\d+)\s*$/.exec(contentRange);
    if (m) {
      const n = Number.parseInt(m[1], 10);
      if (Number.isFinite(n) && n > 0) return n;
    }
  }
  if (contentLength) {
    const n = Number.parseInt(contentLength, 10);
    if (Number.isFinite(n) && n > 0) return n;
  }
  return 0;
}

function getHeaderValue(headers: Object | undefined, targetName: string): string {
  if (!headers || typeof headers !== 'object') return '';
  const rec = headers as Record<string, Object | null | undefined>;
  const keys = Object.keys(rec);
  const want = targetName.toLowerCase();
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === want) {
      const val = rec[keys[i]];
      return typeof val === 'string' ? val : (Array.isArray(val) && val.length > 0 ? String(val[0]) : '');
    }
  }
  return '';
}

function cleanLiveSegmentContentType(raw: string, upstreamUrl: string): string {
  const semi = (raw || '').indexOf(';');
  const base = (semi >= 0 ? raw.slice(0, semi) : raw || '').trim().toLowerCase();
  if (base.startsWith('video/') || base.startsWith('audio/') || base === 'application/mp4' ||
    base === 'application/octet-stream') {
    return base;
  }
  const lowUrl = (upstreamUrl || '').toLowerCase();
  if (lowUrl.includes('.m4s') || lowUrl.includes('.mp4') || lowUrl.includes('mime=video%2fmp4') ||
    lowUrl.includes('mime=audio%2fmp4')) {
    return 'video/mp4';
  }
  return 'video/mp2t';
}

function concatByteChunks(chunks: Uint8Array[], totalLen: number): Uint8Array {
  const merged = new Uint8Array(totalLen);
  let off = 0;
  for (let i = 0; i < chunks.length; i++) {
    merged.set(chunks[i], off);
    off += chunks[i].byteLength;
  }
  return merged;
}

function cleanMimeType(raw: string): string {
  const semi = (raw || '').indexOf(';');
  const base = (semi >= 0 ? raw.slice(0, semi) : raw || '').trim().toLowerCase();
  if (base.startsWith('video/') || base.startsWith('audio/')) {
    return base;
  }
  return 'application/octet-stream';
}

function isAllowedGoogleVideoHost(rawUrl: string): boolean {
  const u = (rawUrl || '').trim();
  if (!u.startsWith('https://')) return false;
  const slash = u.indexOf('/', 8);
  if (slash <= 8) return false;
  let host = u.slice(8, slash);
  const colon = host.indexOf(':');
  if (colon >= 0) {
    const port = host.slice(colon + 1);
    if (!/^\d+$/.test(port)) return false;
    host = host.slice(0, colon);
  }
  host = host.toLowerCase();
  if (!host || host.startsWith('.') || host.includes('..') || !/^[a-z0-9.-]+$/.test(host)) {
    return false;
  }
  return host.endsWith('.googlevideo.com') && host.length > '.googlevideo.com'.length;
}

function delayMs(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => resolve(), ms);
  });
}

function buildEntryHeaders(entry: LocalProxyEntry, rangeValue: string = ''): Record<string, string> {
  return buildUpstreamMediaHeaders(
    entry.upstreamUrl,
    entry.userAgent,
    entry.cookieHeader,
    entry.sendWebOrigin,
    rangeValue
  );
}

function trimLiveDvrLines(lines: string[]): string[] {
  let hasEndlist = false;
  const extinfIndices: number[] = [];
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (t.startsWith('#EXT-X-ENDLIST')) hasEndlist = true;
    else if (t.startsWith('#EXTINF:')) extinfIndices.push(i);
  }
  if (hasEndlist || extinfIndices.length <= MAX_LIVE_HLS_SEGMENTS + 6) {
    return lines;
  }
  const firstSegLine = extinfIndices[0];
  const keepFromSeg = extinfIndices.length - MAX_LIVE_HLS_SEGMENTS;
  let keepFromLine = extinfIndices[keepFromSeg];
  while (keepFromLine > firstSegLine) {
    const prev = lines[keepFromLine - 1].trim();
    if (prev.startsWith('#EXT-X-PROGRAM-DATE-TIME:') || prev.startsWith('#EXT-X-DISCONTINUITY') || prev.startsWith('#EXT-X-KEY:')) {
      keepFromLine--;
    } else {
      break;
    }
  }

  let droppedDisc = 0;
  let lastInitMap = '';
  let lastKey = '';
  for (let i = firstSegLine; i < keepFromLine; i++) {
    const t = lines[i].trim();
    if (t === '#EXT-X-DISCONTINUITY') droppedDisc++;
    else if (t.startsWith('#EXT-X-MAP:')) lastInitMap = lines[i];
    else if (t.startsWith('#EXT-X-KEY:')) lastKey = lines[i];
  }

  for (let i = 0; i < firstSegLine; i++) {
    if (lines[i].trim() === '#EXT-X-DISCONTINUITY') {
      droppedDisc++;
    }
  }
  const headerLines: string[] = [];
  let hasDiscSeq = false;
  for (let i = 0; i < firstSegLine; i++) {
    const line = lines[i];
    const t = line.trim();
    if (t.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      const baseSeq = Number.parseInt(t.slice('#EXT-X-MEDIA-SEQUENCE:'.length), 10) || 0;
      headerLines.push('#EXT-X-MEDIA-SEQUENCE:' + (baseSeq + keepFromSeg).toString());
    } else if (t.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE:')) {
      hasDiscSeq = true;
      const baseDisc = Number.parseInt(t.slice('#EXT-X-DISCONTINUITY-SEQUENCE:'.length), 10) || 0;
      headerLines.push('#EXT-X-DISCONTINUITY-SEQUENCE:' + (baseDisc + droppedDisc).toString());
    } else if (t.startsWith('#EXT-X-PROGRAM-DATE-TIME:') || t === '#EXT-X-DISCONTINUITY') {
      // Already counted before header emission.
    } else {
      headerLines.push(line);
    }
  }
  if (!hasDiscSeq && droppedDisc > 0) {
    headerLines.push('#EXT-X-DISCONTINUITY-SEQUENCE:' + droppedDisc.toString());
  }
  if (lastInitMap && !headerLines.some(l => l.trim().startsWith('#EXT-X-MAP:'))) {
    headerLines.push(lastInitMap);
  }
  if (lastKey && !lines.slice(keepFromLine, keepFromLine + 3).some(l => l.trim().startsWith('#EXT-X-KEY:'))) {
    headerLines.push(lastKey);
  }
  return headerLines.concat(lines.slice(keepFromLine));
}

/**
 * Local loopback HTTP/1.1 proxy for direct YouTube googlevideo.com streams (VOD & Live HLS).
 *
 * - VOD MP4/M4A: translates libmpv's open-ended `Range: bytes=0-` into bounded 512 KB -> 2 MB
 *   chunks with client-matched User-Agent / Cookie / Origin and a bounded 12 MB RAM head cache.
 * - Live HLS: trims 4-hour DVR playlists to the latest 18 segments (~25 KB vs ~4.7 MB) and
 *   streams `.ts` segments cleanly without Range headers.
 */
export class LocalMediaProxy {
  private static server?: socket.TCPSocketServer;
  private static port: number = 0;
  private static listenPromise?: Promise<number>;
  private static encoder: util.TextEncoder = new util.TextEncoder();
  private static decoder: util.TextDecoder = new util.TextDecoder();
  private static entries: Map<string, LocalProxyEntry> = new Map();
  private static segmentEntries: Map<string, LocalProxyEntry> = new Map();
  private static urlToToken: Map<string, string> = new Map();
  private static segmentUrlToToken: Map<string, string> = new Map();
  private static tokenSeq: number = 0;
  private static activeConnections: number = 0;
  private static totalHeadBytes: number = 0;
  private static activeWarmCount: number = 0;
  private static warmWaitQueue: Array<() => void> = [];
  private static warmingTokens: Set<string> = new Set();
  private static warmingPromises: Map<string, Promise<void>> = new Map();
  private static lastEvictSweepAt: number = 0;

  static clearCache(): void {
    LocalMediaProxy.entries.clear();
    LocalMediaProxy.segmentEntries.clear();
    LocalMediaProxy.urlToToken.clear();
    LocalMediaProxy.segmentUrlToToken.clear();
    LocalMediaProxy.warmingTokens.clear();
    LocalMediaProxy.warmingPromises.clear();
    LocalMediaProxy.totalHeadBytes = 0;
  }

  private static touchEntry(token: string, entry: LocalProxyEntry): void {
    const map = entry.isSegment ? LocalMediaProxy.segmentEntries : LocalMediaProxy.entries;
    map.delete(token);
    map.set(token, entry);
  }

  private static lookupEntry(token: string, touchLru: boolean = true): LocalProxyEntry | undefined {
    const vod = LocalMediaProxy.entries.get(token);
    if (vod) {
      if (Date.now() - vod.createdAt >= ENTRY_TTL_MS) {
        LocalMediaProxy.deleteEntry(token);
        return undefined;
      }
      if (touchLru) {
        LocalMediaProxy.touchEntry(token, vod);
      }
      return vod;
    }
    const seg = LocalMediaProxy.segmentEntries.get(token);
    if (seg) {
      if (Date.now() - seg.createdAt >= ENTRY_TTL_MS) {
        LocalMediaProxy.deleteEntry(token);
        return undefined;
      }
      if (touchLru) {
        LocalMediaProxy.touchEntry(token, seg);
      }
      return seg;
    }
    return undefined;
  }

  /**
   * Checks whether a local proxy URL (`http://127.0.0.1:<port>/yt?k=...`) still maps to a live,
   * unexpired token (refreshing its LRU recency so active manifests keep audio & video paired).
   */
  static hasProxyUrl(proxyUrl: string): boolean {
    if (!proxyUrl || !proxyUrl.startsWith('http://127.0.0.1:')) {
      return true;
    }
    const qIdx = proxyUrl.indexOf('?k=');
    if (qIdx < 0) {
      return false;
    }
    const token = decodeURIComponent(proxyUrl.slice(qIdx + 3).split('&')[0]);
    if (!token) {
      return false;
    }
    return LocalMediaProxy.lookupEntry(token, true) !== undefined;
  }

  private static async acquireWarmSlot(): Promise<void> {
    if (LocalMediaProxy.activeWarmCount >= MAX_CONCURRENT_WARMS) {
      await new Promise<void>((resolve) => {
        LocalMediaProxy.warmWaitQueue.push(resolve);
      });
    }
    LocalMediaProxy.activeWarmCount += 1;
  }

  private static releaseWarmSlot(): void {
    LocalMediaProxy.activeWarmCount = Math.max(0, LocalMediaProxy.activeWarmCount - 1);
    const next = LocalMediaProxy.warmWaitQueue.shift();
    if (next) {
      next();
    }
  }

  static async ensureListening(): Promise<number> {
    if (LocalMediaProxy.port > 0 && LocalMediaProxy.server) {
      return LocalMediaProxy.port;
    }
    if (!LocalMediaProxy.listenPromise) {
      LocalMediaProxy.listenPromise = (async (): Promise<number> => {
        const srv = socket.constructTCPSocketServerInstance();
        try {
          srv.on('connect', (conn: socket.TCPSocketConnection) => {
            LocalMediaProxy.handleConnection(conn);
          });
          await srv.listen({ address: '127.0.0.1', family: 1, port: 0 });
          const bound = await srv.getLocalAddress();
          const port = bound.port ?? 0;
          if (port <= 0) {
            throw new Error('LocalMediaProxy failed to bind loopback port');
          }
          LocalMediaProxy.server = srv;
          LocalMediaProxy.port = port;
          hilog.warn(0x0, TAG, 'Loopback media proxy listening on 127.0.0.1:%{public}d', port);
          return port;
        } catch (err) {
          srv.close().catch(() => {});
          throw err instanceof Error ? err : new Error(String(err));
        }
      })().catch((err: Error) => {
        LocalMediaProxy.listenPromise = undefined;
        LocalMediaProxy.server = undefined;
        LocalMediaProxy.port = 0;
        throw err;
      });
    }
    return await LocalMediaProxy.listenPromise;
  }

  private static registerInternal(
    port: number,
    upstreamUrl: string,
    userAgent: string,
    contentLength: number,
    mimeType: string,
    cookieHeader: string,
    sendWebOrigin: boolean,
    isHls: boolean,
    isSegment: boolean
  ): string {
    const resolvedLength = contentLength > 0 ? Math.floor(contentLength) : parseClenFromUrl(upstreamUrl);
    const urlMap = isSegment ? LocalMediaProxy.segmentUrlToToken : LocalMediaProxy.urlToToken;
    const entryMap = isSegment ? LocalMediaProxy.segmentEntries : LocalMediaProxy.entries;
    const existingTok = urlMap.get(upstreamUrl);
    if (existingTok) {
      const existing = entryMap.get(existingTok);
      if (existing && Date.now() - existing.createdAt < ENTRY_TTL_MS) {
        if (resolvedLength > 0 && existing.contentLength <= 0) {
          existing.contentLength = resolvedLength;
        }
        // Refresh LRU recency so shared audioUrl tokens are never evicted while sibling videoUrls remain alive.
        LocalMediaProxy.touchEntry(existingTok, existing);
        return 'http://127.0.0.1:' + port.toString() + '/yt?k=' + existingTok + (isHls ? '&hls=1' : '');
      }
      LocalMediaProxy.deleteEntry(existingTok);
    }

    const token = 'yt_' + (++LocalMediaProxy.tokenSeq).toString(36);
    const entry: LocalProxyEntry = {
      token,
      upstreamUrl,
      userAgent,
      cookieHeader,
      sendWebOrigin,
      isHls,
      isSegment,
      contentLength: resolvedLength,
      mimeType: isHls ? 'application/vnd.apple.mpegurl' : cleanMimeType(mimeType),
      createdAt: Date.now()
    };
    entryMap.set(token, entry);
    urlMap.set(upstreamUrl, token);
    LocalMediaProxy.evictEntriesIfNeeded();
    return 'http://127.0.0.1:' + port.toString() + '/yt?k=' + token + (isHls ? '&hls=1' : '');
  }

  static async registerStream(
    upstreamUrl: string,
    userAgent: string,
    contentLength: number = 0,
    mimeType: string = '',
    cookieHeader: string = '',
    sendWebOrigin: boolean = false
  ): Promise<string> {
    if (!upstreamUrl || !upstreamUrl.startsWith('https://')) {
      return upstreamUrl;
    }
    const port = await LocalMediaProxy.ensureListening();
    return LocalMediaProxy.registerInternal(
      port, upstreamUrl, userAgent, contentLength, mimeType, cookieHeader, sendWebOrigin, false, false
    );
  }

  static async registerHlsStream(
    upstreamUrl: string,
    userAgent: string,
    cookieHeader: string = '',
    sendWebOrigin: boolean = false
  ): Promise<string> {
    if (!upstreamUrl || !upstreamUrl.startsWith('https://')) {
      return upstreamUrl;
    }
    const port = await LocalMediaProxy.ensureListening();
    return LocalMediaProxy.registerInternal(
      port, upstreamUrl, userAgent, 0, 'application/vnd.apple.mpegurl', cookieHeader, sendWebOrigin, true, false
    );
  }

  static async warmHeadByProxyUrl(proxyUrl: string, bytes: number = 512 * 1024): Promise<void> {
    const qIdx = (proxyUrl || '').indexOf('?k=');
    if (qIdx < 0) return;
    const token = decodeURIComponent(proxyUrl.slice(qIdx + 3).split('&')[0]);
    const entry = LocalMediaProxy.lookupEntry(token, true);
    if (!entry || entry.isHls || entry.isSegment) {
      return;
    }
    const want = Math.max(65536, Math.min(MAX_HEAD_CACHE_PER_ENTRY, Math.round(bytes || 512 * 1024)));
    const desiredBytes = entry.contentLength > 0 ? Math.min(entry.contentLength, want) : want;
    if (entry.headBytes) {
      const coveredAll = entry.contentLength > 0 && entry.headBytes.byteLength >= entry.contentLength;
      if (coveredAll || entry.headBytes.byteLength >= desiredBytes) {
        return;
      }
    }
    const existingWarm = LocalMediaProxy.warmingPromises.get(token);
    if (existingWarm) {
      await existingWarm;
      return;
    }
    if (LocalMediaProxy.warmingTokens.has(token)) {
      return;
    }
    LocalMediaProxy.warmingTokens.add(token);
    const task = (async (): Promise<void> => {
      await LocalMediaProxy.acquireWarmSlot();
      const req = http.createHttp();
      try {
        const endByte = entry.contentLength > 0 ? Math.min(entry.contentLength - 1, desiredBytes - 1) : (desiredBytes - 1);
        const headers = buildEntryHeaders(entry, 'bytes=0-' + endByte.toString());
        const resp = await req.request(entry.upstreamUrl, {
          method: http.RequestMethod.GET,
          header: headers,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          usingCache: false,
          connectTimeout: 6000,
          readTimeout: 10000
        });
        if ((resp.responseCode === 206 || resp.responseCode === 200) && resp.result instanceof ArrayBuffer && resp.result.byteLength > 0) {
          if (entry.contentLength <= 0) {
            const total = parseTotalFromHeaders(resp.header);
            if (total > 0) entry.contentLength = total;
          }
          const capped = resp.result.byteLength > desiredBytes
            ? new Uint8Array(resp.result.slice(0, desiredBytes))
            : new Uint8Array(resp.result.slice(0));
          LocalMediaProxy.storeHeadBytes(entry, capped);
        }
      } catch (_) {
      } finally {
        req.destroy();
        LocalMediaProxy.releaseWarmSlot();
        LocalMediaProxy.warmingTokens.delete(token);
      }
    })();
    LocalMediaProxy.warmingPromises.set(token, task);
    try {
      await task;
    } finally {
      if (LocalMediaProxy.warmingPromises.get(token) === task) {
        LocalMediaProxy.warmingPromises.delete(token);
      }
    }
  }

  private static deleteEntry(token: string): void {
    const e = LocalMediaProxy.entries.get(token);
    if (e) {
      if (e.headBytes) {
        LocalMediaProxy.totalHeadBytes = Math.max(0, LocalMediaProxy.totalHeadBytes - e.headBytes.byteLength);
        e.headBytes = undefined;
      }
      LocalMediaProxy.entries.delete(token);
      if (LocalMediaProxy.urlToToken.get(e.upstreamUrl) === token) {
        LocalMediaProxy.urlToToken.delete(e.upstreamUrl);
      }
      return;
    }
    const seg = LocalMediaProxy.segmentEntries.get(token);
    if (seg) {
      LocalMediaProxy.segmentEntries.delete(token);
      if (LocalMediaProxy.segmentUrlToToken.get(seg.upstreamUrl) === token) {
        LocalMediaProxy.segmentUrlToToken.delete(seg.upstreamUrl);
      }
    }
  }

  private static evictEntriesIfNeeded(): void {
    const now = Date.now();
    const overCapacity = LocalMediaProxy.entries.size > MAX_ENTRIES ||
      LocalMediaProxy.segmentEntries.size > MAX_LIVE_SEGMENT_ENTRIES;
    if (!overCapacity && now - LocalMediaProxy.lastEvictSweepAt < 15000) {
      return;
    }
    LocalMediaProxy.lastEvictSweepAt = now;
    const expired: string[] = [];
    LocalMediaProxy.entries.forEach((e: LocalProxyEntry, tok: string) => {
      if (now - e.createdAt >= ENTRY_TTL_MS) {
        expired.push(tok);
      }
    });
    LocalMediaProxy.segmentEntries.forEach((e: LocalProxyEntry, tok: string) => {
      if (now - e.createdAt >= ENTRY_TTL_MS) {
        expired.push(tok);
      }
    });
    for (let i = 0; i < expired.length; i++) {
      LocalMediaProxy.deleteEntry(expired[i]);
    }
    while (LocalMediaProxy.entries.size > MAX_ENTRIES) {
      const oldest = LocalMediaProxy.entries.keys().next().value as string | undefined;
      if (!oldest) break;
      LocalMediaProxy.deleteEntry(oldest);
    }
    while (LocalMediaProxy.segmentEntries.size > MAX_LIVE_SEGMENT_ENTRIES) {
      const oldest = LocalMediaProxy.segmentEntries.keys().next().value as string | undefined;
      if (!oldest) break;
      LocalMediaProxy.deleteEntry(oldest);
    }
  }

  private static storeHeadBytes(entry: LocalProxyEntry, data: Uint8Array): void {
    if (data.byteLength <= 0 || data.byteLength > MAX_HEAD_CACHE_PER_ENTRY) {
      return;
    }
    // Guard against clearCache()/eviction races: never account bytes for an orphaned entry.
    if (LocalMediaProxy.entries.get(entry.token) !== entry) {
      return;
    }
    if (entry.headBytes) {
      if (entry.headBytes.byteLength >= data.byteLength) {
        return;
      }
      LocalMediaProxy.totalHeadBytes = Math.max(0, LocalMediaProxy.totalHeadBytes - entry.headBytes.byteLength);
    }
    if (LocalMediaProxy.totalHeadBytes + data.byteLength > MAX_TOTAL_HEAD_CACHE_BYTES) {
      LocalMediaProxy.entries.forEach((other: LocalProxyEntry) => {
        if (LocalMediaProxy.totalHeadBytes + data.byteLength <= MAX_TOTAL_HEAD_CACHE_BYTES) {
          return;
        }
        if (other !== entry && other.headBytes) {
          LocalMediaProxy.totalHeadBytes = Math.max(0, LocalMediaProxy.totalHeadBytes - other.headBytes.byteLength);
          other.headBytes = undefined;
        }
      });
    }
    entry.headBytes = data;
    LocalMediaProxy.totalHeadBytes += data.byteLength;
  }

  private static async probeEntryLength(
    entry: LocalProxyEntry,
    headOnly: boolean = false,
    setActiveHttp?: (req: http.HttpRequest | undefined) => void
  ): Promise<number> {
    if (entry.contentLength > 0) {
      return entry.contentLength;
    }
    const urlClen = parseClenFromUrl(entry.upstreamUrl);
    if (urlClen > 0) {
      entry.contentLength = urlClen;
      return urlClen;
    }
    const req = http.createHttp();
    setActiveHttp?.(req);
    try {
      const headers = buildEntryHeaders(entry, headOnly ? 'bytes=0-0' : 'bytes=0-65535');
      const resp = await req.request(entry.upstreamUrl, {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: 6000,
        readTimeout: 10000
      });
      if (resp.responseCode === 206 || resp.responseCode === 200) {
        const total = parseTotalFromHeaders(resp.header);
        if (total > 0) {
          entry.contentLength = total;
        }
        if (!headOnly && resp.result instanceof ArrayBuffer && resp.result.byteLength > 0) {
          const capped = resp.result.byteLength > MAX_HEAD_CACHE_PER_ENTRY
            ? new Uint8Array(resp.result.slice(0, MAX_HEAD_CACHE_PER_ENTRY))
            : new Uint8Array(resp.result.slice(0));
          LocalMediaProxy.storeHeadBytes(entry, capped);
        }
        return entry.contentLength;
      }
      hilog.warn(0x0, TAG, 'Probe HTTP %{public}d for token=%{public}s', resp.responseCode, entry.token);
      return 0;
    } catch (err) {
      hilog.warn(0x0, TAG, 'Probe error token=%{public}s: %{public}s', entry.token, String((err as Error)?.message || err));
      return 0;
    } finally {
      setActiveHttp?.(undefined);
      req.destroy();
    }
  }

  private static sendText(conn: socket.TCPSocketConnection, text: string): Promise<void> {
    const encoded = LocalMediaProxy.encoder.encodeInto(text);
    const buf = encoded.buffer.slice(encoded.byteOffset, encoded.byteOffset + encoded.byteLength);
    return conn.send({ data: buf });
  }

  private static handleConnection(conn: socket.TCPSocketConnection): void {
    if (LocalMediaProxy.activeConnections >= MAX_CONNECTIONS) {
      conn.close().catch(() => {});
      return;
    }
    LocalMediaProxy.activeConnections++;
    let headerBuf = '';
    let dispatched = false;
    let aborted = false;
    let cleaned = false;
    let activeHttp: http.HttpRequest | undefined = undefined;
    let headerTimer = -1;

    const clearHeaderTimer = (): void => {
      if (headerTimer >= 0) {
        clearTimeout(headerTimer);
        headerTimer = -1;
      }
    };

    const abortAndClose = (peerClosed: boolean = false): void => {
      aborted = true;
      if (activeHttp) {
        try {
          activeHttp.off('headersReceive');
          activeHttp.off('dataReceive');
          activeHttp.destroy();
        } catch (_) {}
        activeHttp = undefined;
      }
      if (!cleaned) {
        cleaned = true;
        clearHeaderTimer();
        LocalMediaProxy.activeConnections = Math.max(0, LocalMediaProxy.activeConnections - 1);
        // Do NOT call conn.off(...) before or after close: NetStack destroys the client event manager.
        if (!peerClosed) {
          conn.close().catch(() => {});
        }
      }
    };

    headerTimer = setTimeout(() => {
      if (!dispatched) {
        abortAndClose(false);
      }
    }, HEADER_IDLE_TIMEOUT_MS);

    // Attach 'message' BEFORE 'close'/'error' so fast loopback GET frames are never missed.
    conn.on('message', (value: socket.SocketMessageInfo) => {
      if (dispatched || aborted) {
        return;
      }
      if (value.message && value.message.byteLength > 0) {
        headerBuf += decodeAscii(new Uint8Array(value.message));
      }
      const sep = headerBuf.indexOf('\r\n\r\n');
      if (sep < 0) {
        if (headerBuf.length > 16384) {
          abortAndClose();
        }
        return;
      }
      dispatched = true;
      clearHeaderTimer();
      const parsed = parseHttpRequest(headerBuf.slice(0, sep));
      headerBuf = '';
      if (!parsed || !parsed.token || (parsed.method !== 'GET' && parsed.method !== 'HEAD')) {
        LocalMediaProxy.sendText(conn, 'HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
          .catch(() => {})
          .finally(() => abortAndClose());
        return;
      }
      const entry = LocalMediaProxy.lookupEntry(parsed.token, true);
      if (!entry) {
        hilog.warn(0x0, TAG, 'Missing or expired proxy token=%{public}s', parsed.token);
        LocalMediaProxy.sendText(conn, 'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
          .catch(() => {})
          .finally(() => abortAndClose());
        return;
      }

      const work = entry.isHls
        ? LocalMediaProxy.serveHlsPlaylist(conn, entry, parsed, () => aborted, (req) => { activeHttp = req; })
        : (entry.isSegment
          ? LocalMediaProxy.serveLiveSegment(conn, entry, parsed, () => aborted, (req) => { activeHttp = req; })
          : LocalMediaProxy.serveVodEntry(conn, entry, parsed, () => aborted, (req) => { activeHttp = req; }));

      work.catch((err: Error) => {
        if (!aborted) {
          hilog.warn(0x0, TAG, 'Serve error token=%{public}s: %{public}s', entry.token, String(err?.message || err));
        }
      }).finally(() => {
        abortAndClose(false);
      });
    });

    conn.on('close', () => {
      abortAndClose(true);
    });
    conn.on('error', () => {
      abortAndClose(false);
    });
  }

  private static async serveHlsPlaylist(
    conn: socket.TCPSocketConnection,
    entry: LocalProxyEntry,
    reqInfo: ParsedHttpReq,
    isAborted: () => boolean,
    setActiveHttp: (req: http.HttpRequest | undefined) => void
  ): Promise<void> {
    let lastStatus = 0;
    for (let attempt = 0; attempt <= MAX_LIVE_RETRIES && !isAborted(); attempt++) {
      const client = http.createHttp();
      setActiveHttp(client);
      const chunks: Uint8Array[] = [];
      let totalBytes = 0;
      let tooLarge = false;
      let threwErr = false;
      let httpStatus = 0;
      try {
        client.on('dataReceive', (data: ArrayBuffer) => {
          if (isAborted() || tooLarge || !data || data.byteLength === 0) {
            return;
          }
          if (totalBytes + data.byteLength > MAX_HLS_BYTES) {
            tooLarge = true;
            try {
              client.destroy();
            } catch (_) {}
            return;
          }
          chunks.push(new Uint8Array(data.slice(0)));
          totalBytes += data.byteLength;
        });
        const headers = buildEntryHeaders(entry);
        httpStatus = await client.requestInStream(entry.upstreamUrl, {
          method: http.RequestMethod.GET,
          header: headers,
          connectTimeout: 8000,
          readTimeout: 18000
        });
      } catch (err) {
        threwErr = true;
        if (!isAborted() && !tooLarge) {
          hilog.warn(0x0, TAG, 'HLS playlist err token=%{public}s attempt=%{public}d: %{public}s',
            entry.token, attempt + 1, String((err as Error)?.message || err));
        }
      } finally {
        setActiveHttp(undefined);
        try {
          client.off('dataReceive');
          client.destroy();
        } catch (_) {}
      }
      if (isAborted()) return;
      lastStatus = httpStatus;
      if (tooLarge) {
        hilog.warn(0x0, TAG, 'HLS playlist exceeded %{public}d bytes token=%{public}s', MAX_HLS_BYTES, entry.token);
        await LocalMediaProxy.sendText(conn, 'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
        return;
      }

      if (!threwErr && httpStatus >= 200 && httpStatus < 300 && totalBytes > 0) {
        const text = LocalMediaProxy.decoder.decodeToString(concatByteChunks(chunks, totalBytes));
        if (!text.trimStart().startsWith('#EXTM3U')) {
          hilog.warn(0x0, TAG, 'HLS playlist non-EXTM3U body token=%{public}s', entry.token);
          await LocalMediaProxy.sendText(conn, 'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
          return;
        }
        const port = LocalMediaProxy.port;
        const wrapRef = (rawRef: string): string => {
          let resolved = rawRef.trim();
          try {
            resolved = arkUrl.URL.parseURL(resolved, entry.upstreamUrl).href;
          } catch (_) {
            return rawRef;
          }
          if (!isAllowedGoogleVideoHost(resolved)) {
            return rawRef;
          }
          const childIsHls = isLiveHlsPlaylistUrl(resolved);
          return LocalMediaProxy.registerInternal(
            port,
            resolved,
            entry.userAgent,
            0,
            childIsHls ? 'application/vnd.apple.mpegurl' : 'video/mp2t',
            entry.cookieHeader,
            entry.sendWebOrigin,
            childIsHls,
            !childIsHls
          );
        };

        const rawLines = text.split(/\r?\n/);
        const trimmedLines = trimLiveDvrLines(rawLines);
        const outLines: string[] = [];
        for (let i = 0; i < trimmedLines.length; i++) {
          const line = trimmedLines[i];
          const t = line.trim();
          if (!t) {
            outLines.push(line);
          } else if (t.startsWith('#')) {
            outLines.push(line.replace(/URI="([^"]+)"/g, (_m: string, uri: string): string => 'URI="' + wrapRef(uri) + '"'));
          } else {
            outLines.push(wrapRef(t));
          }
        }
        const bodyStr = outLines.join('\n') + '\n';
        const bodyBytes = LocalMediaProxy.encoder.encodeInto(bodyStr);
        const headStr = 'HTTP/1.1 200 OK\r\n' +
          'Content-Type: application/vnd.apple.mpegurl; charset=utf-8\r\n' +
          'Content-Length: ' + bodyBytes.byteLength.toString() + '\r\n' +
          'Cache-Control: no-cache\r\n' +
          'Connection: close\r\n\r\n';
        await LocalMediaProxy.sendText(conn, headStr);
        if (reqInfo.method !== 'HEAD' && !isAborted()) {
          await conn.send({ data: bodyBytes.buffer.slice(bodyBytes.byteOffset, bodyBytes.byteOffset + bodyBytes.byteLength) });
        }
        return;
      }

      const nonRetryable = httpStatus === 400 || httpStatus === 401 || httpStatus === 403 ||
        httpStatus === 404 || httpStatus === 410;
      if (nonRetryable || attempt >= MAX_LIVE_RETRIES) {
        break;
      }
      await delayMs(250 * (attempt + 1));
    }
    if (!isAborted()) {
      hilog.warn(0x0, TAG, 'HLS playlist failed HTTP %{public}d token=%{public}s', lastStatus, entry.token);
      const errStatus = (lastStatus === 403 || lastStatus === 404 || lastStatus === 410)
        ? lastStatus.toString() + ' Error'
        : '502 Bad Gateway';
      await LocalMediaProxy.sendText(conn, 'HTTP/1.1 ' + errStatus + '\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
    }
  }

  private static async serveLiveSegment(
    conn: socket.TCPSocketConnection,
    entry: LocalProxyEntry,
    reqInfo: ParsedHttpReq,
    isAborted: () => boolean,
    setActiveHttp: (req: http.HttpRequest | undefined) => void
  ): Promise<void> {
    let lastStatus = 0;
    for (let attempt = 0; attempt <= MAX_LIVE_RETRIES && !isAborted(); attempt++) {
      const client = http.createHttp();
      setActiveHttp(client);
      let responseHeadSent = false;
      let sendFailed = false;
      let badContent = false;
      let isRedirectOrPlaylist = false;
      let upstreamContentType = '';
      let upstreamContentLength = '';
      let upstreamContentRange = '';
      let writeChain: Promise<void> = Promise.resolve();
      let sentBytes = 0;
      let threwErr = false;
      let httpStatus = 0;

      const buildRespHead = (): string => {
        const use206 = reqInfo.range.hasRange && upstreamContentRange.length > 0;
        const statusLine = use206 ? 'HTTP/1.1 206 Partial Content' : 'HTTP/1.1 200 OK';
        const mime = cleanLiveSegmentContentType(upstreamContentType, entry.upstreamUrl);
        let head = statusLine + '\r\n' +
          'Content-Type: ' + mime + '\r\n';
        if (upstreamContentRange) {
          head += 'Content-Range: ' + upstreamContentRange + '\r\n';
        }
        const lenNum = Number.parseInt(upstreamContentLength, 10);
        if (Number.isFinite(lenNum) && lenNum >= 0) {
          head += 'Content-Length: ' + lenNum.toString() + '\r\n';
        }
        head += 'Connection: close\r\n\r\n';
        return head;
      };

      try {
        client.on('headersReceive', (hdrs: Object) => {
          upstreamContentType = getHeaderValue(hdrs, 'content-type');
          upstreamContentLength = getHeaderValue(hdrs, 'content-length');
          upstreamContentRange = getHeaderValue(hdrs, 'content-range');
          const lowCt = upstreamContentType.toLowerCase();
          if (isHlsMediaContentType(lowCt)) {
            isRedirectOrPlaylist = true;
            badContent = true;
            try {
              client.destroy();
            } catch (_) {}
          } else if (lowCt.startsWith('text/html') || lowCt.startsWith('application/json') || lowCt.startsWith('application/xml') ||
            (lowCt.startsWith('text/') && Number.parseInt(upstreamContentLength, 10) > 0 && Number.parseInt(upstreamContentLength, 10) < 4096)) {
            badContent = true;
            try {
              client.destroy();
            } catch (_) {}
          }
        });
        client.on('dataReceive', (data: ArrayBuffer) => {
          if (isAborted() || sendFailed || badContent || reqInfo.method === 'HEAD' || !data || data.byteLength === 0) {
            return;
          }
          const copy = data.slice(0);
          sentBytes += copy.byteLength;
          const needHead = !responseHeadSent;
          if (needHead) {
            responseHeadSent = true;
          }
          const headSnap = needHead ? buildRespHead() : '';
          writeChain = writeChain.then((): Promise<void> => {
            if (isAborted() || sendFailed || badContent) {
              return Promise.resolve();
            }
            const sendPayload = (): Promise<void> => conn.send({ data: copy }).catch(() => {
              sendFailed = true;
            });
            if (needHead) {
              return LocalMediaProxy.sendText(conn, headSnap).then(sendPayload).catch(() => {
                sendFailed = true;
              });
            }
            return sendPayload();
          });
        });

        const headers = buildEntryHeaders(entry, reqInfo.range.hasRange ? reqInfo.range.rawRange : '');
        httpStatus = await client.requestInStream(entry.upstreamUrl, {
          method: reqInfo.method === 'HEAD' ? http.RequestMethod.HEAD : http.RequestMethod.GET,
          header: headers,
          connectTimeout: 8000,
          readTimeout: 15000
        });
      } catch (err) {
        threwErr = true;
        if (!isAborted() && !badContent) {
          hilog.warn(0x0, TAG, 'Live seg err token=%{public}s attempt=%{public}d: %{public}s',
            entry.token, attempt + 1, String((err as Error)?.message || err));
        }
      } finally {
        setActiveHttp(undefined);
        try {
          client.off('headersReceive');
          client.off('dataReceive');
          client.destroy();
        } catch (_) {}
      }

      await writeChain;
      if (isAborted() || sendFailed) {
        return;
      }
      if (isRedirectOrPlaylist) {
        if (entry.isSegment) {
          LocalMediaProxy.segmentEntries.delete(entry.token);
          if (LocalMediaProxy.segmentUrlToToken.get(entry.upstreamUrl) === entry.token) {
            LocalMediaProxy.segmentUrlToToken.delete(entry.upstreamUrl);
          }
          entry.isHls = true;
          entry.isSegment = false;
          entry.mimeType = 'application/vnd.apple.mpegurl';
          LocalMediaProxy.entries.set(entry.token, entry);
          LocalMediaProxy.urlToToken.set(entry.upstreamUrl, entry.token);
          LocalMediaProxy.evictEntriesIfNeeded();
        }
        await LocalMediaProxy.serveHlsPlaylist(conn, entry, reqInfo, isAborted, setActiveHttp);
        return;
      }
      lastStatus = httpStatus;
      if (!threwErr && !badContent && httpStatus >= 200 && httpStatus < 300) {
        if (!responseHeadSent) {
          await LocalMediaProxy.sendText(conn, buildRespHead()).catch(() => {});
        }
        return;
      }
      if (responseHeadSent || sentBytes > 0) {
        return;
      }
      const nonRetryable = badContent || httpStatus === 400 || httpStatus === 401 || httpStatus === 403 ||
        httpStatus === 404 || httpStatus === 410;
      if (nonRetryable || attempt >= MAX_LIVE_RETRIES) {
        break;
      }
      await delayMs(250 * (attempt + 1));
    }
    if (!isAborted()) {
      hilog.warn(0x0, TAG, 'Live seg HTTP %{public}d token=%{public}s', lastStatus, entry.token);
      const errStatus = (lastStatus === 403 || lastStatus === 404 || lastStatus === 410)
        ? lastStatus.toString() + ' Error'
        : '502 Bad Gateway';
      await LocalMediaProxy.sendText(conn, 'HTTP/1.1 ' + errStatus + '\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
    }
  }

  private static async serveVodEntry(
    conn: socket.TCPSocketConnection,
    entry: LocalProxyEntry,
    reqInfo: ParsedHttpReq,
    isAborted: () => boolean,
    setActiveHttp: (req: http.HttpRequest | undefined) => void
  ): Promise<void> {
    let totalSize = entry.contentLength;
    if (totalSize <= 0) {
      totalSize = await LocalMediaProxy.probeEntryLength(entry, reqInfo.method === 'HEAD', setActiveHttp);
    }
    if (isAborted()) return;

    if (totalSize <= 0) {
      await LocalMediaProxy.sendText(conn, 'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
      return;
    }

    const reqStart = reqInfo.range.hasRange ? reqInfo.range.start : 0;
    const reqEnd = reqInfo.range.hasRange && reqInfo.range.end >= 0
      ? Math.min(reqInfo.range.end, totalSize - 1)
      : (totalSize - 1);

    if (reqStart >= totalSize || reqStart > reqEnd) {
      await LocalMediaProxy.sendText(
        conn,
        'HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */' + totalSize.toString() + '\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
      ).catch(() => {});
      return;
    }

    const bodyLen = reqEnd - reqStart + 1;
    const statusLine = reqInfo.range.hasRange ? 'HTTP/1.1 206 Partial Content' : 'HTTP/1.1 200 OK';
    let respHead = statusLine + '\r\n' +
      'Content-Type: ' + entry.mimeType + '\r\n' +
      'Accept-Ranges: bytes\r\n' +
      'Content-Length: ' + bodyLen.toString() + '\r\n';
    if (reqInfo.range.hasRange) {
      respHead += 'Content-Range: bytes ' + reqStart.toString() + '-' + reqEnd.toString() + '/' + totalSize.toString() + '\r\n';
    }
    respHead += 'Connection: close\r\n\r\n';

    if (reqInfo.method === 'HEAD') {
      await LocalMediaProxy.sendText(conn, respHead).catch(() => {});
      return;
    }

    let responseHeadSent = false;
    let cursor = reqStart;
    const prefetchSlot: Array<PrefetchedLocalChunk | undefined> = [undefined];

    const cleanupPrefetched = (): void => {
      const p = prefetchSlot[0];
      if (p) {
        prefetchSlot[0] = undefined;
        p.onData = undefined;
        p.buffers.length = 0;
        try {
          p.client.off('headersReceive');
          p.client.off('dataReceive');
          p.client.destroy();
        } catch (_) {}
      }
    };

    const startPrefetchChunk = (nextPos: number, trackActiveHttp: boolean): void => {
      if (prefetchSlot[0] || nextPos > reqEnd || isAborted()) {
        return;
      }
      const nextChunkSize = selectLocalChunkSize(entry.upstreamUrl, entry.mimeType, totalSize, false);
      const nextChunkEnd = Math.min(reqEnd, nextPos + nextChunkSize - 1);
      const pClient = http.createHttp();
      const pChunk: PrefetchedLocalChunk = {
        chunkStart: nextPos,
        chunkEnd: nextChunkEnd,
        client: pClient,
        buffers: [],
        badContent: false,
        threwErr: false,
        httpStatus: 0,
        onData: undefined,
        donePromise: Promise.resolve()
      };
      if (trackActiveHttp) {
        setActiveHttp(pClient);
      }
      pClient.on('headersReceive', (hdrs: Object) => {
        if (!hdrs || typeof hdrs !== 'object') return;
        const rec = hdrs as Record<string, Object | null | undefined>;
        const keys = Object.keys(rec);
        for (let i = 0; i < keys.length; i++) {
          if (keys[i].toLowerCase() === 'content-type') {
            const v = String(rec[keys[i]] || '').toLowerCase();
            if (v.startsWith('text/html') || v.startsWith('application/json') || v.startsWith('application/xml')) {
              pChunk.badContent = true;
              try {
                pClient.destroy();
              } catch (_) {}
            }
            break;
          }
        }
      });
      pClient.on('dataReceive', (data: ArrayBuffer) => {
        if (isAborted() || pChunk.badContent || !data || data.byteLength === 0) {
          return;
        }
        const copy = data.slice(0);
        if (pChunk.onData) {
          pChunk.onData(copy);
        } else {
          pChunk.buffers.push(copy);
        }
      });
      const pHeaders = buildEntryHeaders(entry, 'bytes=' + nextPos.toString() + '-' + nextChunkEnd.toString());
      pChunk.donePromise = pClient.requestInStream(entry.upstreamUrl, {
        method: http.RequestMethod.GET,
        header: pHeaders,
        connectTimeout: 10000,
        readTimeout: 20000
      }).then((status: number) => {
        pChunk.httpStatus = status;
      }).catch((err: Error) => {
        pChunk.threwErr = true;
        if (!isAborted()) {
          hilog.warn(0x0, TAG, 'Pipelined chunk err token=%{public}s range=%{public}d-%{public}d: %{public}s',
            entry.token, nextPos, nextChunkEnd, String(err?.message || err));
        }
      }).finally(() => {
        try {
          pClient.off('headersReceive');
          pClient.off('dataReceive');
          pClient.destroy();
        } catch (_) {}
      });
      prefetchSlot[0] = pChunk;
    };

    try {
      // Coalesce with an in-flight head warm so byte-0 playback reuses the warm fetch instead of duplicating it.
      if (cursor === 0 && !entry.headBytes) {
        const inFlightWarm = LocalMediaProxy.warmingPromises.get(entry.token);
        if (inFlightWarm) {
          await Promise.race<void>([
            inFlightWarm.catch(() => {}),
            delayMs(1200)
          ]);
          if (isAborted()) {
            return;
          }
        }
      }
      // Snapshot headBytes into a local const BEFORE awaiting sendText so concurrent eviction/clearCache
      // can never turn entry.headBytes into undefined mid-response and crash with TypeError.
      const cachedHead = entry.headBytes;
      if (cachedHead && cursor < cachedHead.byteLength) {
        const availEnd = Math.min(reqEnd, cachedHead.byteLength - 1);
        const nextPos = availEnd + 1;
        // Pipeline next bounded upstream Range request concurrently while bursting cached headBytes
        // to loopback (matching Cloud `mediaProxy.mjs` v1.3.19 head-hit pipelining).
        startPrefetchChunk(nextPos, true);

        try {
          await LocalMediaProxy.sendText(conn, respHead);
          responseHeadSent = true;
        } catch (_) {
          cleanupPrefetched();
          setActiveHttp(undefined);
          return;
        }
        const slice = cachedHead.slice(cursor, availEnd + 1);
        try {
          await conn.send({ data: slice.buffer });
        } catch (_) {
          cleanupPrefetched();
          setActiveHttp(undefined);
          return;
        }
        cursor = availEnd + 1;
      }

      let isFirstChunk = !responseHeadSent;
      let consecutiveFailures = 0;
      let totalRetries = 0;
      const MAX_TOTAL_RETRIES = 6;
      while (cursor <= reqEnd && !isAborted()) {
        const chunkSize = selectLocalChunkSize(entry.upstreamUrl, entry.mimeType, totalSize, isFirstChunk);
        const chunkStart = cursor;
        const chunkEnd = Math.min(reqEnd, chunkStart + chunkSize - 1);
        const expectedChunkBytes = chunkEnd - chunkStart + 1;
        const captureHead = isFirstChunk && chunkStart === 0 && !entry.headBytes && expectedChunkBytes <= MAX_HEAD_CACHE_PER_ENTRY;
        const headChunks: Uint8Array[] = [];
        let headLen = 0;

        let sentInChunk = 0;
        let sendFailed = false;
        let badContent = false;
        let writeChain: Promise<void> = Promise.resolve();
        let httpStatus = 0;
        let threwErr = false;

        const enqueueData = (copy: ArrayBuffer): void => {
          if (isAborted() || sendFailed || badContent || copy.byteLength === 0) {
            return;
          }
          const remaining = reqEnd - (chunkStart + sentInChunk) + 1;
          if (remaining <= 0) {
            return;
          }
          const trimmed = copy.byteLength > remaining ? copy.slice(0, remaining) : copy;
          sentInChunk += trimmed.byteLength;
          // Continuous steady-state N+1 chunk pipelining: once chunk N is flowing smoothly (>= 64 KiB),
          // launch chunk N+1 ahead of EOF so chunk boundaries have 0ms inter-chunk TTFB stalls.
          if (!prefetchSlot[0] && consecutiveFailures === 0 && sentInChunk >= 65536 && chunkEnd < reqEnd) {
            startPrefetchChunk(chunkEnd + 1, false);
          }
          if (captureHead && headLen + trimmed.byteLength <= MAX_HEAD_CACHE_PER_ENTRY) {
            headChunks.push(new Uint8Array(trimmed));
            headLen += trimmed.byteLength;
          }
          const needHead = !responseHeadSent;
          if (needHead) {
            responseHeadSent = true;
          }
          writeChain = writeChain.then((): Promise<void> => {
            if (isAborted() || sendFailed || badContent) {
              return Promise.resolve();
            }
            const sendPayload = (): Promise<void> => conn.send({ data: trimmed }).catch(() => {
              sendFailed = true;
            });
            if (needHead) {
              return LocalMediaProxy.sendText(conn, respHead).then(sendPayload).catch(() => {
                sendFailed = true;
              });
            }
            return sendPayload();
          });
        };

        const readyPrefetch = prefetchSlot[0];
        if (readyPrefetch && readyPrefetch.chunkStart === chunkStart && readyPrefetch.chunkEnd === chunkEnd) {
          const p = readyPrefetch;
          prefetchSlot[0] = undefined;
          setActiveHttp(p.client);
          try {
            badContent = p.badContent;
            if (!badContent) {
              for (let b = 0; b < p.buffers.length; b++) {
                enqueueData(p.buffers[b]);
              }
            }
            p.buffers.length = 0;
            p.onData = (buf: ArrayBuffer): void => {
              if (p.badContent) {
                badContent = true;
                return;
              }
              enqueueData(buf);
            };
            await p.donePromise;
            httpStatus = p.httpStatus;
            threwErr = p.threwErr;
            if (p.badContent) {
              badContent = true;
            }
          } finally {
            p.onData = undefined;
            setActiveHttp(undefined);
          }
        } else {
          cleanupPrefetched();
          const client = http.createHttp();
          setActiveHttp(client);
          try {
            client.on('headersReceive', (hdrs: Object) => {
              if (!hdrs || typeof hdrs !== 'object') return;
              const rec = hdrs as Record<string, Object | null | undefined>;
              const keys = Object.keys(rec);
              for (let i = 0; i < keys.length; i++) {
                if (keys[i].toLowerCase() === 'content-type') {
                  const v = String(rec[keys[i]] || '').toLowerCase();
                  if (v.startsWith('text/html') || v.startsWith('application/json') || v.startsWith('application/xml')) {
                    badContent = true;
                    try {
                      client.destroy();
                    } catch (_) {}
                  }
                  break;
                }
              }
            });
            client.on('dataReceive', (data: ArrayBuffer) => {
              if (isAborted() || sendFailed || badContent || !data || data.byteLength === 0) {
                return;
              }
              enqueueData(data.slice(0));
            });

            const headers = buildEntryHeaders(entry, 'bytes=' + chunkStart.toString() + '-' + chunkEnd.toString());
            httpStatus = await client.requestInStream(entry.upstreamUrl, {
              method: http.RequestMethod.GET,
              header: headers,
              connectTimeout: 10000,
              readTimeout: 20000
            });
          } catch (err) {
            threwErr = true;
            if (!isAborted()) {
              hilog.warn(0x0, TAG, 'Chunk err token=%{public}s range=%{public}d-%{public}d sent=%{public}d: %{public}s',
                entry.token, chunkStart, chunkEnd, sentInChunk, String((err as Error)?.message || err));
            }
          } finally {
            setActiveHttp(undefined);
            try {
              client.off('headersReceive');
              client.off('dataReceive');
              client.destroy();
            } catch (_) {}
          }
        }

        await writeChain;
        if (isAborted() || sendFailed) {
          return;
        }

        if (sentInChunk > 0) {
          cursor += sentInChunk;
        }

        const statusOk = chunkStart > 0 ? httpStatus === 206 : (httpStatus === 206 || httpStatus === 200);
        const chunkSucceeded = !threwErr && !badContent && statusOk && sentInChunk > 0;
        if (chunkSucceeded) {
          consecutiveFailures = 0;
          if (captureHead && headLen > 0 && sentInChunk === expectedChunkBytes) {
            const merged = new Uint8Array(headLen);
            let off = 0;
            for (let i = 0; i < headChunks.length; i++) {
              merged.set(headChunks[i], off);
              off += headChunks[i].byteLength;
            }
            LocalMediaProxy.storeHeadBytes(entry, merged);
          }
          isFirstChunk = false;
          continue;
        }

        // Recover seamlessly from mid-chunk drops, network timeouts, HTTP 429, or 5xx without tearing down libmpv!
        const nonRetryableHttp = httpStatus === 403 || httpStatus === 404 || httpStatus === 410 || badContent;
        const retryable = !nonRetryableHttp && (threwErr || httpStatus === 0 || httpStatus === 429 || httpStatus >= 500 || sentInChunk > 0);
        if (retryable && consecutiveFailures < MAX_CHUNK_RETRIES && totalRetries < MAX_TOTAL_RETRIES) {
          totalRetries++;
          consecutiveFailures = sentInChunk > 0 ? 1 : (consecutiveFailures + 1);
          isFirstChunk = false;
          hilog.warn(0x0, TAG, 'Recovering upstream drop at byte %{public}d/%{public}d (attempt %{public}d/%{public}d, total %{public}d/%{public}d, http=%{public}d)',
            cursor, totalSize, consecutiveFailures, MAX_CHUNK_RETRIES, totalRetries, MAX_TOTAL_RETRIES, httpStatus);
          await delayMs(250 * consecutiveFailures);
          continue;
        }

        hilog.warn(0x0, TAG, 'Upstream chunk failed token=%{public}s http=%{public}d range=%{public}d-%{public}d sent=%{public}d',
          entry.token, httpStatus, chunkStart, chunkEnd, sentInChunk);
        if (!responseHeadSent) {
          const errCode = httpStatus === 403 ? '403 Forbidden' : '502 Bad Gateway';
          await LocalMediaProxy.sendText(conn, 'HTTP/1.1 ' + errCode + '\r\nContent-Length: 0\r\nConnection: close\r\n\r\n').catch(() => {});
        }
        return;
      }
    } finally {
      cleanupPrefetched();
      setActiveHttp(undefined);
    }
  }
}
