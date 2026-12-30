// @qseries/qmediakit — Pure-TS HTTP/1.1 Loopback Media Proxy Codec & Token-Authenticated Route Registry.
// Zero HarmonyOS runtime imports so all HTTP parsing, Range math, response header formatting,
// SSRF/header validation, and bearer-token route authorization are 100% unit-testable in Node.js.

import {
  isNonCanonicalNumericHost,
  parseCanonicalIpv4,
  parseIpv6Hextets,
  parseStrictHttpUrl
} from '@qseries/qnetworkkit';

export interface QProxyHttpRequestHead {
  method: string;
  rawTarget: string;
  path: string;
  query: Record<string, string>;
  httpVersion: string;
  headers: Record<string, string>;
}

export interface QByteRangeSpec {
  /** Inclusive start byte offset, or -1 for suffix byte ranges (`bytes=-500`). */
  start: number;
  /** Inclusive end byte offset, or -1 for open-ended ranges (`bytes=500-`). */
  end: number;
  /** Suffix length when `start === -1`, otherwise 0. */
  suffixLength: number;
}

export interface QResolvedByteRange {
  satisfiable: boolean;
  start: number;
  end: number;
  length: number;
  totalLength: number;
  contentRange: string;
}

export interface QProxyResponseHeaderOptions {
  status: number;
  reasonPhrase?: string;
  contentType?: string;
  contentLength?: number;
  contentRange?: string;
  acceptRanges?: string;
  cacheControl?: string;
  connection?: string;
  extraHeaders?: Record<string, string>;
}

export interface QLocalMediaProxyRoute {
  /** Optional explicit stream ID; auto-generated if omitted. */
  id?: string;
  /** Upstream HTTP or HTTPS stream URL (loopback self-proxy targets and control chars are rejected). */
  upstreamUrl: string;
  /** Optional headers injected when forwarding to upstream (Cookie, Referer, Authorization, User-Agent). */
  headers?: Record<string, string>;
  /** Fallback MIME type when upstream omits Content-Type. */
  contentType?: string;
  /** Optional known total media size in bytes for immediate 416 validation. */
  totalLength?: number;
  /** Optional QHttpPool pool name (default `'qmedia-proxy'`). */
  pool?: string;
  /** Optional expired-URL refresher called once on upstream 401/403/410. */
  refreshUrl?: (failedUrl: string) => Promise<string | null>;
}

export interface QRegisteredStreamEntry {
  id: string;
  route: QLocalMediaProxyRoute;
  registeredAtMs: number;
}

export interface QParsedStreamRequestTarget {
  streamId: string;
  token: string;
  validPath: boolean;
}

export interface QProxyRouteLookupResult {
  status: number;
  entry?: QRegisteredStreamEntry;
}

const STREAM_PATH_PREFIX = '/stream/';
const MAX_SAFE_BYTE_OFFSET = 9007199254740991; // Number.MAX_SAFE_INTEGER

function sanitizeHeaderValue(value: string): string {
  return (value || '').replace(/[\r\n\0]/g, '').trim();
}

function hasDisallowedHeaderValueChars(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const c = value.charCodeAt(i);
    if (c === 0x00 || c === 0x0A || c === 0x0D || c === 0x7F || (c < 0x20 && c !== 0x09)) {
      return true;
    }
  }
  return false;
}

function hasControlChars(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const c = value.charCodeAt(i);
    if (c < 0x20 || c === 0x7F) {
      return true;
    }
  }
  return false;
}

function isForbiddenObjectKey(name: string): boolean {
  return name === '__proto__' || name === 'constructor' || name === 'prototype';
}

function sanitizeStreamId(raw: string): string {
  return (raw || '').trim().replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 96);
}

/**
 * Detects loopback / self-proxy hosts (`localhost`, `*.localhost`, `127.0.0.0/8`, `0.0.0.0/8`,
 * non-canonical numeric IPv4 literals like `2130706433`/`127.1`/`0x7f000001`, IPv6 `::1`/`::`,
 * and IPv4-mapped `::ffff:127.x.x.x` / `::ffff:0.x.x.x`).
 */
export function isLoopbackOrSelfProxyHost(host: string): boolean {
  const canonical = (host || '').trim().toLowerCase().replace(/\.+$/, '');
  if (!canonical) {
    return true;
  }
  if (canonical === 'localhost' || canonical.endsWith('.localhost')) {
    return true;
  }
  if (canonical.includes(':')) {
    const s = parseIpv6Hextets(canonical);
    if (!s) {
      return true;
    }
    // :: (unspecified) or ::1 (loopback)
    if (s[0] === 0 && s[1] === 0 && s[2] === 0 && s[3] === 0 && s[4] === 0 && s[5] === 0 && s[6] === 0 &&
      (s[7] === 0 || s[7] === 1)) {
      return true;
    }
    // ::ffff:0:0/96 IPv4-mapped loopback/unspecified
    if (s[0] === 0 && s[1] === 0 && s[2] === 0 && s[3] === 0 && s[4] === 0 && s[5] === 0xffff) {
      const a = (s[6] >> 8) & 0xff;
      if (a === 127 || a === 0) {
        return true;
      }
    }
    return false;
  }
  if (isNonCanonicalNumericHost(canonical)) {
    return true;
  }
  const v4 = parseCanonicalIpv4(canonical);
  if (v4) {
    return v4[0] === 127 || v4[0] === 0;
  }
  return false;
}

/**
 * Validates that an upstream proxy URL is a strict `http://` or `https://` URL without control
 * characters, backslashes, or loopback self-proxy targets (`127.0.0.1`, `localhost`, `::1`, etc.).
 */
export function isAllowedUpstreamProxyUrl(rawUrl: string): boolean {
  const parsed = parseStrictHttpUrl(rawUrl);
  if (!parsed) {
    return false;
  }
  return !isLoopbackOrSelfProxyHost(parsed.host);
}

/**
 * Compares two strict HTTP(S) URLs for RFC 6454 origin equality (scheme, host, effective port).
 */
export function isSameHttpOrigin(urlA: string, urlB: string): boolean {
  const a = parseStrictHttpUrl(urlA);
  const b = parseStrictHttpUrl(urlB);
  if (!a || !b) {
    return false;
  }
  return a.scheme === b.scheme && a.host === b.host && a.port === b.port;
}

/**
 * Returns a copy of `headers` with credential-bearing headers (`Authorization`, `Cookie`,
 * `Proxy-Authorization`) stripped for cross-origin redirects.
 */
export function stripSensitiveCrossOriginHeaders(headers: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  const keys = Object.keys(headers);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const lower = k.toLowerCase();
    if (lower === 'authorization' || lower === 'cookie' || lower === 'proxy-authorization') {
      continue;
    }
    out[k] = headers[k];
  }
  return out;
}

/**
 * Constant-time string comparison for loopback bearer tokens (`?t=<token>`).
 */
export function constantTimeEquals(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

/**
 * Strictly parses an HTTP/1.1 request head (`METHOD /path?query HTTP/1.1\r\nHeader: Value...`).
 * Rejects bare `\n` / `\r`, blank header lines, malformed request lines, invalid percent-encoding,
 * unsafe control chars, and prototype-pollution keys (`__proto__`, `constructor`, `prototype`).
 */
export function parseHttpRequestHead(headText: string): QProxyHttpRequestHead | null {
  if (!headText) {
    return null;
  }
  const trimmed = headText.endsWith('\r\n\r\n') ? headText.slice(0, headText.length - 4) : headText;
  if (!trimmed) {
    return null;
  }

  // Split ONLY on strict CRLF and reject any bare `\n` or `\r` inside lines.
  const lines = trimmed.split('\r\n');
  if (lines.length === 0 || !lines[0]) {
    return null;
  }
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].includes('\n') || lines[i].includes('\r')) {
      return null;
    }
  }

  const requestLine = lines[0];
  if (requestLine !== requestLine.trim()) {
    return null;
  }
  const reqParts = requestLine.split(' ');
  if (reqParts.length !== 3) {
    return null;
  }
  const method = reqParts[0].toUpperCase();
  const rawTarget = reqParts[1];
  const httpVersion = reqParts[2].toUpperCase();

  if (!/^[A-Z]+$/.test(method) || !rawTarget.startsWith('/') || !/^HTTP\/1\.[01]$/.test(httpVersion)) {
    return null;
  }
  if (hasControlChars(rawTarget)) {
    return null;
  }

  const qIdx = rawTarget.indexOf('?');
  const path = qIdx >= 0 ? rawTarget.slice(0, qIdx) : rawTarget;
  const queryStr = qIdx >= 0 ? rawTarget.slice(qIdx + 1) : '';
  const query: Record<string, string> = {};

  if (queryStr.length > 0) {
    const pairs = queryStr.split('&');
    for (let i = 0; i < pairs.length; i++) {
      const pair = pairs[i];
      if (!pair) continue;
      const eqIdx = pair.indexOf('=');
      const rawKey = eqIdx >= 0 ? pair.slice(0, eqIdx) : pair;
      const rawVal = eqIdx >= 0 ? pair.slice(eqIdx + 1) : '';
      try {
        const key = decodeURIComponent(rawKey);
        const val = decodeURIComponent(rawVal);
        if (!key) continue;
        if (isForbiddenObjectKey(key) || hasControlChars(key) || hasControlChars(val)) {
          return null;
        }
        query[key] = val;
      } catch (_) {
        return null;
      }
    }
  }

  const headers: Record<string, string> = {};
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i];
    // Reject blank lines inside the header block
    if (line.length === 0) {
      return null;
    }
    const colonIdx = line.indexOf(':');
    if (colonIdx <= 0) {
      return null;
    }
    const rawName = line.slice(0, colonIdx);
    // RFC 9112: no whitespace allowed between field-name and colon
    if (rawName !== rawName.trim()) {
      return null;
    }
    const name = rawName.toLowerCase();
    const val = line.slice(colonIdx + 1).trim();
    if (!name || !/^[a-z0-9-]+$/.test(name) || isForbiddenObjectKey(name) || hasDisallowedHeaderValueChars(val)) {
      return null;
    }
    headers[name] = val;
  }

  return {
    method,
    rawTarget,
    path,
    query,
    httpVersion,
    headers
  };
}

/**
 * Parses a single RFC 9110 `Range: bytes=...` header value:
 * - `bytes=0-1023` -> `{ start: 0, end: 1023, suffixLength: 0 }`
 * - `bytes=500-` -> `{ start: 500, end: -1, suffixLength: 0 }`
 * - `bytes=-500` -> `{ start: -1, end: -1, suffixLength: 500 }`
 * Rejects multi-range specs, non-byte units, negative/overflow values, and inverted ranges.
 */
export function parseByteRangeHeader(rangeHeader: string): QByteRangeSpec | null {
  const clean = (rangeHeader || '').trim();
  if (!clean) {
    return null;
  }
  const m = /^bytes=(\d*)-(\d*)$/i.exec(clean);
  if (!m) {
    return null;
  }
  const rawStart = m[1];
  const rawEnd = m[2];
  if (!rawStart && !rawEnd) {
    return null;
  }
  if (!rawStart && rawEnd) {
    const suffixLength = Number.parseInt(rawEnd, 10);
    if (!Number.isFinite(suffixLength) || suffixLength <= 0 || suffixLength > MAX_SAFE_BYTE_OFFSET) {
      return null;
    }
    return { start: -1, end: -1, suffixLength };
  }
  const start = Number.parseInt(rawStart, 10);
  if (!Number.isFinite(start) || start < 0 || start > MAX_SAFE_BYTE_OFFSET) {
    return null;
  }
  if (!rawEnd) {
    return { start, end: -1, suffixLength: 0 };
  }
  const end = Number.parseInt(rawEnd, 10);
  if (!Number.isFinite(end) || end < start || end > MAX_SAFE_BYTE_OFFSET) {
    return null;
  }
  return { start, end, suffixLength: 0 };
}

/**
 * Resolves a parsed byte range against a known resource `totalLength` and builds
 * the canonical RFC 9110 `Content-Range` header (`bytes start-end/total` or `bytes *\/total`).
 */
export function resolveByteRange(spec: QByteRangeSpec, totalLength: number): QResolvedByteRange {
  const safeTotal = Number.isFinite(totalLength) && totalLength > 0 ? Math.floor(totalLength) : 0;
  if (safeTotal <= 0) {
    return {
      satisfiable: false,
      start: 0,
      end: 0,
      length: 0,
      totalLength: 0,
      contentRange: 'bytes */0'
    };
  }
  if (spec.start === -1) {
    if (spec.suffixLength <= 0) {
      return {
        satisfiable: false,
        start: 0,
        end: 0,
        length: 0,
        totalLength: safeTotal,
        contentRange: `bytes */${safeTotal}`
      };
    }
    const len = Math.min(spec.suffixLength, safeTotal);
    const start = safeTotal - len;
    const end = safeTotal - 1;
    return {
      satisfiable: true,
      start,
      end,
      length: len,
      totalLength: safeTotal,
      contentRange: `bytes ${start}-${end}/${safeTotal}`
    };
  }
  if (spec.start >= safeTotal) {
    return {
      satisfiable: false,
      start: 0,
      end: 0,
      length: 0,
      totalLength: safeTotal,
      contentRange: `bytes */${safeTotal}`
    };
  }
  const end = spec.end >= 0 ? Math.min(spec.end, safeTotal - 1) : (safeTotal - 1);
  if (end < spec.start) {
    return {
      satisfiable: false,
      start: 0,
      end: 0,
      length: 0,
      totalLength: safeTotal,
      contentRange: `bytes */${safeTotal}`
    };
  }
  return {
    satisfiable: true,
    start: spec.start,
    end,
    length: end - spec.start + 1,
    totalLength: safeTotal,
    contentRange: `bytes ${spec.start}-${end}/${safeTotal}`
  };
}

/**
 * Caps an upstream byte range to `maxChunkBytes` for bounded-RAM streaming and fast start.
 */
export function clampUpstreamRangeHeader(spec: QByteRangeSpec | null, maxChunkBytes: number): string {
  const chunk = Math.max(65536, Math.floor(maxChunkBytes));
  if (!spec) {
    return `bytes=0-${chunk - 1}`;
  }
  if (spec.start === -1) {
    const suffix = Math.min(spec.suffixLength, chunk);
    return `bytes=-${suffix}`;
  }
  const maxEnd = spec.start + chunk - 1;
  const effEnd = (spec.end >= 0 && spec.end < maxEnd) ? spec.end : maxEnd;
  return `bytes=${spec.start}-${effEnd}`;
}

/**
 * Extracts total entity length from an upstream `Content-Range: bytes X-Y/TOTAL` header.
 * Returns -1 if absent or wildcard (`*`).
 */
export function parseContentRangeTotal(contentRangeHeader: string): number {
  const m = /\/(\d+)$/.exec((contentRangeHeader || '').trim());
  if (!m) return -1;
  const total = Number.parseInt(m[1], 10);
  return Number.isFinite(total) && total >= 0 ? total : -1;
}

export function httpStatusReason(status: number): string {
  switch (status) {
    case 200:
      return 'OK';
    case 206:
      return 'Partial Content';
    case 400:
      return 'Bad Request';
    case 401:
      return 'Unauthorized';
    case 403:
      return 'Forbidden';
    case 404:
      return 'Not Found';
    case 405:
      return 'Method Not Allowed';
    case 408:
      return 'Request Timeout';
    case 416:
      return 'Range Not Satisfiable';
    case 502:
      return 'Bad Gateway';
    case 503:
      return 'Service Unavailable';
    default:
      return 'Error';
  }
}

/**
 * Builds an RFC 9112 HTTP/1.1 response header block terminated with `\r\n\r\n`.
 * Supports `200`, `206`, `400`, `403`, `404`, `405`, `408`, `416`, `502`, and arbitrary extra headers.
 */
export function buildHttpResponseHeader(options: QProxyResponseHeaderOptions): string {
  const status = Math.floor(options.status);
  const reason = sanitizeHeaderValue(options.reasonPhrase || httpStatusReason(status));
  const defaultCt = (status === 200 || status === 206)
    ? 'application/octet-stream'
    : 'text/plain; charset=utf-8';
  const contentType = sanitizeHeaderValue(options.contentType || defaultCt);
  const cacheControl = sanitizeHeaderValue(options.cacheControl || 'private, no-store');
  const connection = sanitizeHeaderValue(options.connection || 'close');

  let out = `HTTP/1.1 ${status} ${reason}\r\n`;
  out += `Content-Type: ${contentType}\r\n`;
  if (options.contentLength !== undefined && Number.isFinite(options.contentLength) && options.contentLength >= 0) {
    out += `Content-Length: ${Math.floor(options.contentLength)}\r\n`;
  }
  const acceptRanges = options.acceptRanges !== undefined
    ? sanitizeHeaderValue(options.acceptRanges)
    : ((status === 200 || status === 206) ? 'bytes' : '');
  if (acceptRanges) {
    out += `Accept-Ranges: ${acceptRanges}\r\n`;
  }
  if (options.contentRange) {
    const cleanRange = sanitizeHeaderValue(options.contentRange);
    if (cleanRange) {
      out += `Content-Range: ${cleanRange}\r\n`;
    }
  }
  out += `Cache-Control: ${cacheControl}\r\n`;
  out += `Connection: ${connection}\r\n`;

  if (options.extraHeaders) {
    const keys = Object.keys(options.extraHeaders);
    for (let i = 0; i < keys.length; i++) {
      const k = sanitizeHeaderValue(keys[i]);
      const v = sanitizeHeaderValue(options.extraHeaders[keys[i]]);
      if (k && /^[A-Za-z0-9-]+$/.test(k)) {
        out += `${k}: ${v}\r\n`;
      }
    }
  }
  out += '\r\n';
  return out;
}

/**
 * Extracts `<id>` and bearer token `t` from `/stream/<id>?t=<token>` (or `Authorization: Bearer <token>`).
 */
export function parseStreamRequestTarget(req: QProxyHttpRequestHead): QParsedStreamRequestTarget {
  if (!req.path.startsWith(STREAM_PATH_PREFIX)) {
    return { streamId: '', token: '', validPath: false };
  }
  const streamId = req.path.slice(STREAM_PATH_PREFIX.length);
  if (!streamId || !/^[A-Za-z0-9_-]{1,96}$/.test(streamId)) {
    return { streamId: '', token: '', validPath: false };
  }
  let token = req.query['t'] || '';
  if (!token) {
    const auth = req.headers['authorization'] || '';
    if (auth.toLowerCase().startsWith('bearer ')) {
      token = auth.slice(7).trim();
    }
  }
  return { streamId, token, validPath: true };
}

/**
 * Loopback token-authenticated route registry mapping stream IDs -> upstream routes and
 * minting `http://127.0.0.1:<port>/stream/<id>?t=<token>` URLs.
 */
export class QLocalMediaProxyRegistry {
  private readonly token: string;
  private readonly maxEntries: number;
  private readonly entries: Map<string, QRegisteredStreamEntry> = new Map();
  private port: number = 0;
  private seq: number = 0;

  constructor(token: string, maxEntries: number = 512) {
    const cleanToken = (token || '').trim();
    if (!cleanToken || cleanToken.length < 8) {
      throw new Error('QLocalMediaProxyRegistry requires a bearer token of at least 8 characters');
    }
    this.token = cleanToken;
    this.maxEntries = Math.max(1, Math.floor(maxEntries));
  }

  getToken(): string {
    return this.token;
  }

  setPort(port: number): void {
    this.port = Number.isFinite(port) && port > 0 ? Math.floor(port) : 0;
  }

  getPort(): number {
    return this.port;
  }

  size(): number {
    return this.entries.size;
  }

  buildStreamUrl(streamId: string): string {
    const encodedToken = encodeURIComponent(this.token);
    if (this.port > 0) {
      return `http://127.0.0.1:${this.port}${STREAM_PATH_PREFIX}${streamId}?t=${encodedToken}`;
    }
    return `http://127.0.0.1:0${STREAM_PATH_PREFIX}${streamId}?t=${encodedToken}`;
  }

  registerStream(route: QLocalMediaProxyRoute): string {
    const cleanUrl = (route.upstreamUrl || '').trim();
    if (!isAllowedUpstreamProxyUrl(cleanUrl)) {
      throw new Error('QLocalMediaProxy route requires a valid non-loopback http(s) upstreamUrl without control chars');
    }
    const id = route.id ? sanitizeStreamId(route.id) : `s${++this.seq}`;
    if (!id) {
      throw new Error('QLocalMediaProxy route id is empty after sanitization');
    }

    let clonedHeaders: Record<string, string> | undefined = undefined;
    if (route.headers) {
      clonedHeaders = {};
      const keys = Object.keys(route.headers);
      for (let i = 0; i < keys.length; i++) {
        const key = keys[i];
        const val = route.headers[key];
        if (!key || !/^[A-Za-z0-9-]+$/.test(key) || isForbiddenObjectKey(key.toLowerCase())) {
          throw new Error(`QLocalMediaProxy invalid header name: ${key}`);
        }
        if (typeof val !== 'string' || hasDisallowedHeaderValueChars(val)) {
          throw new Error(`QLocalMediaProxy invalid header value for: ${key}`);
        }
        clonedHeaders[key] = val;
      }
    }

    if (this.entries.has(id)) {
      this.entries.delete(id);
    } else if (this.entries.size >= this.maxEntries) {
      const oldestKey = this.entries.keys().next().value as string | undefined;
      if (oldestKey) {
        this.entries.delete(oldestKey);
      }
    }

    const storedRoute: QLocalMediaProxyRoute = {
      id,
      upstreamUrl: cleanUrl,
      headers: clonedHeaders,
      contentType: route.contentType,
      totalLength: route.totalLength,
      pool: route.pool,
      refreshUrl: route.refreshUrl
    };

    this.entries.set(id, {
      id,
      route: storedRoute,
      registeredAtMs: Date.now()
    });
    return this.buildStreamUrl(id);
  }

  unregisterStream(streamId: string): boolean {
    return this.entries.delete(streamId);
  }

  getStream(streamId: string): QRegisteredStreamEntry | undefined {
    return this.entries.get(streamId);
  }

  clear(): void {
    this.entries.clear();
  }

  /**
   * Authorizes and resolves an incoming HTTP request against the session bearer token and registry.
   * Returns status `200` + `entry` on success, `403` on missing/invalid token, or `404` on absent path/stream.
   */
  authenticateAndResolve(req: QProxyHttpRequestHead): QProxyRouteLookupResult {
    const target = parseStreamRequestTarget(req);
    if (!target.validPath) {
      return { status: 404 };
    }
    if (!constantTimeEquals(target.token, this.token)) {
      return { status: 403 };
    }
    const entry = this.entries.get(target.streamId);
    if (!entry) {
      return { status: 404 };
    }
    // Promote LRU order on active stream hit
    this.entries.delete(target.streamId);
    this.entries.set(target.streamId, entry);
    return { status: 200, entry };
  }
}
