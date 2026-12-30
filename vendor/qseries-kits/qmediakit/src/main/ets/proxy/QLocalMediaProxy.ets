// @qseries/qmediakit — HarmonyOS Loopback (`127.0.0.1`) HTTP/1.1 Media Proxy Server.
// Forwards authenticated local player requests to upstream media URLs via `@qseries/qnetworkkit`'s
// `QHttpPool` with `autoRedirect: false` + manual cross-origin credential-stripping redirects,
// exact HTTP/1.1 200 vs 206 Range semantics, per-connection UTF-8 decoders & header timeouts,
// and active client socket tracking for leak-free shutdown.

import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  getHeaderCaseInsensitive,
  QHttpBufferResponse,
  QHttpPool,
  redactUrlForLog,
  resolveRedirectUrl
} from '@qseries/qnetworkkit';
import {
  buildHttpResponseHeader,
  clampUpstreamRangeHeader,
  httpStatusReason,
  isAllowedUpstreamProxyUrl,
  isSameHttpOrigin,
  parseByteRangeHeader,
  parseContentRangeTotal,
  parseHttpRequestHead,
  QLocalMediaProxyRegistry,
  QLocalMediaProxyRoute,
  resolveByteRange,
  stripSensitiveCrossOriginHeaders
} from './QLocalMediaProxyCodec';

const DOMAIN = 0xD010;
const TAG = 'QLocalMediaProxy';
const DEFAULT_MAX_CHUNK_BYTES = 2 * 1024 * 1024;
const DEFAULT_MAX_HEADER_BYTES = 16384;
const DEFAULT_HEADER_READ_TIMEOUT_MS = 5000;
const MAX_UPSTREAM_REDIRECTS = 3;
const SOCKET_WRITE_CHUNK_BYTES = 128 * 1024;

export interface QLocalMediaProxyOptions {
  maxRoutes?: number;
  maxChunkBytes?: number;
  defaultPool?: string;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
  maxHeaderBytes?: number;
  headerReadTimeoutMs?: number;
}

interface ActiveProxyConnection {
  conn: socket.TCPSocketConnection;
  decoder: util.TextDecoder;
  rawBytesReceived: number;
  buf: string;
  handled: boolean;
  closed: boolean;
  headerTimer: number;
}

function generateSessionToken(): string {
  return util.generateRandomUUID(true).replace(/-/g, '');
}

function isRedirectStatus(status: number): boolean {
  return status === 301 || status === 302 || status === 303 || status === 307 || status === 308;
}

export class QLocalMediaProxy {
  private readonly maxChunkBytes: number;
  private readonly defaultPool: string;
  private readonly connectTimeoutMs: number;
  private readonly readTimeoutMs: number;
  private readonly maxHeaderBytes: number;
  private readonly headerReadTimeoutMs: number;
  private readonly registry: QLocalMediaProxyRegistry;
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private readonly activeConnections: Set<ActiveProxyConnection> = new Set();

  private server: socket.TCPSocketServer | null = null;
  private startPromise: Promise<number> | null = null;
  private listenPort: number = 0;

  constructor(options?: QLocalMediaProxyOptions) {
    this.maxChunkBytes = Math.max(65536, options?.maxChunkBytes ?? DEFAULT_MAX_CHUNK_BYTES);
    this.defaultPool = (options?.defaultPool || 'qmedia-proxy').trim() || 'qmedia-proxy';
    this.connectTimeoutMs = options?.connectTimeoutMs ?? 10000;
    this.readTimeoutMs = options?.readTimeoutMs ?? 15000;
    this.maxHeaderBytes = Math.max(2048, options?.maxHeaderBytes ?? DEFAULT_MAX_HEADER_BYTES);
    this.headerReadTimeoutMs = Math.max(100, options?.headerReadTimeoutMs ?? DEFAULT_HEADER_READ_TIMEOUT_MS);
    this.registry = new QLocalMediaProxyRegistry(generateSessionToken(), options?.maxRoutes ?? 512);
  }

  isRunning(): boolean {
    return this.server !== null && this.listenPort > 0;
  }

  getPort(): number {
    return this.listenPort;
  }

  getRegisteredCount(): number {
    return this.registry.size();
  }

  getActiveConnectionCount(): number {
    return this.activeConnections.size;
  }

  /**
   * Starts the local `127.0.0.1` loopback TCP server on an OS-assigned ephemeral port.
   * Safe to call concurrently; deduplicates in-flight startup.
   */
  async start(): Promise<number> {
    if (this.server && this.listenPort > 0) {
      return this.listenPort;
    }
    if (this.startPromise) {
      return this.startPromise;
    }
    this.startPromise = this.startInternal();
    try {
      return await this.startPromise;
    } finally {
      this.startPromise = null;
    }
  }

  private async startInternal(): Promise<number> {
    const srv = socket.constructTCPSocketServerInstance();
    srv.on('connect', (conn: socket.TCPSocketConnection) => {
      this.handleConnection(conn);
    });
    try {
      srv.on('error', () => {
        if (this.server === srv) {
          this.server = null;
          this.listenPort = 0;
          this.registry.setPort(0);
        }
        try { srv.off('connect'); } catch (_) {}
        try { srv.close().catch(() => {}); } catch (_) {}
      });
    } catch (_) {}

    try {
      await srv.listen({ address: '127.0.0.1', family: 1, port: 0 });
      const addr = await srv.getLocalAddress();
      const port = addr.port ?? 0;
      if (port <= 0) {
        throw new Error('QLocalMediaProxy failed to bind loopback port');
      }
      this.server = srv;
      this.listenPort = port;
      this.registry.setPort(port);
      hilog.info(DOMAIN, TAG, 'Loopback media proxy listening on 127.0.0.1:%{public}d', port);
      return port;
    } catch (err) {
      try { srv.off('connect'); } catch (_) {}
      try { srv.close().catch(() => {}); } catch (_) {}
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  /**
   * Registers an upstream stream and returns its token-authenticated loopback URL:
   * `http://127.0.0.1:<port>/stream/<id>?t=<token>`.
   */
  registerStream(route: QLocalMediaProxyRoute): string {
    return this.registry.registerStream(route);
  }

  unregisterStream(streamId: string): boolean {
    return this.registry.unregisterStream(streamId);
  }

  clearRoutes(): void {
    this.registry.clear();
  }

  async stop(): Promise<void> {
    const srv = this.server;
    this.server = null;
    this.listenPort = 0;
    this.registry.setPort(0);
    this.registry.clear();

    // Force-close all active client connections and clear pending header timers.
    const clients: ActiveProxyConnection[] = [];
    this.activeConnections.forEach((st: ActiveProxyConnection) => {
      clients.push(st);
    });
    for (let i = 0; i < clients.length; i++) {
      this.closeConnectionNow(clients[i]);
    }
    this.activeConnections.clear();

    if (srv) {
      try { srv.off('connect'); } catch (_) {}
      try { srv.off('error'); } catch (_) {}
      try { await srv.close(); } catch (_) {}
    }
  }

  private clearHeaderTimer(st: ActiveProxyConnection): void {
    if (st.headerTimer >= 0) {
      clearTimeout(st.headerTimer);
      st.headerTimer = -1;
    }
  }

  private cleanupConnection(st: ActiveProxyConnection): void {
    st.closed = true;
    this.clearHeaderTimer(st);
    this.activeConnections.delete(st);
    // Do NOT call st.conn.off('message' | 'close' | 'error') before or after close:
    // HarmonyOS NetStack destroys the client TCPSocketConnection event manager during close
    // and crashes if conn.off(...) is invoked.
  }

  private closeConnectionNow(st: ActiveProxyConnection): void {
    if (st.closed) return;
    const conn = st.conn;
    this.cleanupConnection(st);
    try { conn.close().catch(() => {}); } catch (_) {}
  }

  private handleConnection(conn: socket.TCPSocketConnection): void {
    const st: ActiveProxyConnection = {
      conn,
      decoder: util.TextDecoder.create('utf-8'),
      rawBytesReceived: 0,
      buf: '',
      handled: false,
      closed: false,
      headerTimer: -1
    };
    this.activeConnections.add(st);

    st.headerTimer = setTimeout(() => {
      st.headerTimer = -1;
      if (!st.handled && !st.closed) {
        st.handled = true;
        this.sendErrorAndClose(st, 408);
      }
    }, this.headerReadTimeoutMs);

    conn.on('message', (msg: socket.SocketMessageInfo) => {
      if (st.handled || st.closed) return;
      try {
        const rawLen = msg.message ? msg.message.byteLength : 0;
        st.rawBytesReceived += rawLen;
        if (st.rawBytesReceived > this.maxHeaderBytes) {
          st.handled = true;
          this.clearHeaderTimer(st);
          this.sendErrorAndClose(st, 400);
          return;
        }
        const chunk = st.decoder.decodeToString(new Uint8Array(msg.message));
        st.buf += chunk;
        const hdrEnd = st.buf.indexOf('\r\n\r\n');
        if (hdrEnd < 0) {
          if (st.buf.length > this.maxHeaderBytes) {
            st.handled = true;
            this.clearHeaderTimer(st);
            this.sendErrorAndClose(st, 400);
          }
          return;
        }
        st.handled = true;
        this.clearHeaderTimer(st);
        const headText = st.buf.slice(0, hdrEnd);
        this.processHttpRequest(st, headText).catch(() => {
          if (!st.closed) {
            this.sendErrorAndClose(st, 502);
          }
        });
      } catch (_) {
        st.handled = true;
        this.clearHeaderTimer(st);
        if (!st.closed) {
          this.sendErrorAndClose(st, 400);
        }
      }
    });

    conn.on('close', () => {
      this.cleanupConnection(st);
    });

    conn.on('error', () => {
      this.closeConnectionNow(st);
    });
  }

  private async fetchWithManualRedirects(
    initialUrl: string,
    method: 'GET' | 'HEAD',
    initialHeaders: Record<string, string>,
    poolName: string,
    st: ActiveProxyConnection
  ): Promise<QHttpBufferResponse | null> {
    let currentUrl = initialUrl;
    let currentHeaders: Record<string, string> = {};
    const initKeys = Object.keys(initialHeaders);
    for (let i = 0; i < initKeys.length; i++) {
      currentHeaders[initKeys[i]] = initialHeaders[initKeys[i]];
    }

    for (let hop = 0; hop <= MAX_UPSTREAM_REDIRECTS; hop++) {
      if (st.closed) return null;
      if (!isAllowedUpstreamProxyUrl(currentUrl)) {
        return null;
      }
      const resp = await QHttpPool.requestArrayBuffer(currentUrl, {
        pool: poolName,
        method,
        headers: currentHeaders,
        autoRedirect: false,
        connectTimeoutMs: this.connectTimeoutMs,
        readTimeoutMs: this.readTimeoutMs,
        maxLimitBytes: this.maxChunkBytes + 512 * 1024
      });
      if (st.closed) return null;

      if (isRedirectStatus(resp.status)) {
        if (hop >= MAX_UPSTREAM_REDIRECTS) {
          return null;
        }
        const rawLoc = getHeaderCaseInsensitive(resp.headers, 'location').trim();
        const nextUrl = resolveRedirectUrl(currentUrl, rawLoc);
        if (!nextUrl || !isAllowedUpstreamProxyUrl(nextUrl)) {
          return null;
        }
        if (!isSameHttpOrigin(currentUrl, nextUrl)) {
          currentHeaders = stripSensitiveCrossOriginHeaders(currentHeaders);
        }
        currentUrl = nextUrl;
        continue;
      }
      return resp;
    }
    return null;
  }

  private async processHttpRequest(st: ActiveProxyConnection, headText: string): Promise<void> {
    const req = parseHttpRequestHead(headText);
    if (!req) {
      this.sendErrorAndClose(st, 400);
      return;
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      this.sendErrorAndClose(st, 405);
      return;
    }

    const lookup = this.registry.authenticateAndResolve(req);
    if (lookup.status !== 200 || !lookup.entry) {
      this.sendErrorAndClose(st, lookup.status);
      return;
    }

    const entry = lookup.entry;
    const route = entry.route;
    const rawRange = req.headers['range'] || '';
    const parsedRange = rawRange ? parseByteRangeHeader(rawRange) : null;
    if (rawRange && !parsedRange) {
      const total = route.totalLength && route.totalLength > 0 ? String(route.totalLength) : '*';
      this.sendErrorAndClose(st, 416, `bytes */${total}`);
      return;
    }
    if (parsedRange && route.totalLength && route.totalLength > 0) {
      const check = resolveByteRange(parsedRange, route.totalLength);
      if (!check.satisfiable) {
        this.sendErrorAndClose(st, 416, check.contentRange);
        return;
      }
    }

    // Strict HTTP/1.1 Range compliance:
    // Only send an upstream Range header (and reply 206) when the client actually requested a Range!
    const hasClientRange = parsedRange !== null;
    const upstreamRange = (req.method === 'GET' && parsedRange !== null)
      ? clampUpstreamRangeHeader(parsedRange, this.maxChunkBytes)
      : '';

    let activeUrl = route.upstreamUrl;
    const poolName = route.pool || this.defaultPool;
    const method: 'GET' | 'HEAD' = req.method === 'HEAD' ? 'HEAD' : 'GET';

    for (let attempt = 0; attempt < 2; attempt++) {
      if (st.closed) return;

      const forwardHeaders: Record<string, string> = {};
      if (route.headers) {
        const keys = Object.keys(route.headers);
        for (let i = 0; i < keys.length; i++) {
          forwardHeaders[keys[i]] = route.headers[keys[i]];
        }
      }
      if (upstreamRange) {
        forwardHeaders['Range'] = upstreamRange;
      }

      try {
        const resp = await this.fetchWithManualRedirects(activeUrl, method, forwardHeaders, poolName, st);
        if (st.closed) return;
        if (!resp) {
          this.sendErrorAndClose(st, 502);
          return;
        }

        if ((resp.status === 401 || resp.status === 403 || resp.status === 410) &&
          attempt === 0 && route.refreshUrl) {
          const freshUrl = await route.refreshUrl(activeUrl).catch(() => null);
          if (st.closed) return;
          if (freshUrl && isAllowedUpstreamProxyUrl(freshUrl) && freshUrl !== activeUrl) {
            activeUrl = freshUrl;
            route.upstreamUrl = freshUrl;
            continue;
          }
        }

        if (resp.status === 416) {
          const upstreamCr = getHeaderCaseInsensitive(resp.headers, 'content-range') || 'bytes */*';
          this.sendErrorAndClose(st, 416, upstreamCr);
          return;
        }
        if (resp.status === 404) {
          this.sendErrorAndClose(st, 404);
          return;
        }
        if (resp.status < 200 || resp.status >= 300) {
          this.sendErrorAndClose(st, 502);
          return;
        }

        const ct = getHeaderCaseInsensitive(resp.headers, 'content-type') ||
          route.contentType ||
          'application/octet-stream';
        const cr = getHeaderCaseInsensitive(resp.headers, 'content-range');
        const cl = getHeaderCaseInsensitive(resp.headers, 'content-length');
        const parsedTotal = parseContentRangeTotal(cr);
        if (parsedTotal > 0) {
          route.totalLength = parsedTotal;
        } else if ((method === 'HEAD' || resp.status === 200) && cl) {
          const parsedCl = Number.parseInt(cl, 10);
          if (Number.isFinite(parsedCl) && parsedCl > 0) {
            route.totalLength = parsedCl;
          }
        }

        const bodyBytes = method === 'HEAD' ? new Uint8Array(0) : new Uint8Array(resp.body);
        const contentLen = method === 'HEAD'
          ? (Number.parseInt(cl, 10) || (route.totalLength ?? 0))
          : bodyBytes.byteLength;

        const responseStatus = (hasClientRange && resp.status === 206) ? 206 : 200;
        const headerText = buildHttpResponseHeader({
          status: responseStatus,
          contentType: ct,
          contentLength: contentLen,
          contentRange: responseStatus === 206 ? (cr || undefined) : undefined,
          acceptRanges: 'bytes'
        });

        await this.sendResponseAndClose(st, headerText, bodyBytes);
        return;
      } catch (err) {
        hilog.warn(
          DOMAIN,
          TAG,
          'Upstream fetch failed for %{public}s: %{public}s',
          redactUrlForLog(activeUrl),
          String(err)
        );
        if (!st.closed) {
          this.sendErrorAndClose(st, 502);
        }
        return;
      }
    }

    if (!st.closed) {
      this.sendErrorAndClose(st, 502);
    }
  }

  private async sendResponseAndClose(
    st: ActiveProxyConnection,
    headerText: string,
    body: Uint8Array
  ): Promise<void> {
    const conn = st.conn;
    try {
      const headBytes = this.encoder.encodeInto(headerText);
      await conn.send({
        data: headBytes.buffer.slice(headBytes.byteOffset, headBytes.byteOffset + headBytes.byteLength)
      });
      for (let off = 0; off < body.byteLength; off += SOCKET_WRITE_CHUNK_BYTES) {
        if (st.closed) break;
        const end = Math.min(body.byteLength, off + SOCKET_WRITE_CHUNK_BYTES);
        const slice = body.buffer.slice(body.byteOffset + off, body.byteOffset + end);
        await conn.send({ data: slice });
      }
    } catch (_) {
    } finally {
      this.cleanupConnection(st);
      try { await conn.close(); } catch (_) {}
    }
  }

  private sendErrorAndClose(st: ActiveProxyConnection, status: number, contentRange?: string): void {
    const conn = st.conn;
    const reason = httpStatusReason(status);
    const headerText = buildHttpResponseHeader({
      status,
      reasonPhrase: reason,
      contentType: 'text/plain; charset=utf-8',
      contentLength: reason.length,
      contentRange
    });
    const payload = this.encoder.encodeInto(`${headerText}${reason}`);
    conn.send({
      data: payload.buffer.slice(payload.byteOffset, payload.byteOffset + payload.byteLength)
    }).catch(() => {}).finally(() => {
      this.cleanupConnection(st);
      try { conn.close().catch(() => {}); } catch (_) {}
    });
  }
}
