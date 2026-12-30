// @qseries/qnetworkkit — Persistent HTTP/2 + HTTP/3 Connection Pool (rcp) with kit.http fallback.
// Fixes from adversarial audit:
// - Respects pool & per-request `autoRedirect` / `maxAutoRedirects` / `assumesHttp3Capable`
// - Exposes `effectiveUrl` and `setCookies: string[]` so redirect/cookie callers (e.g. Bing) stay accurate
// - Enforces `maxLimitBytes` consistently on both RCP (text + buffer) and kit.http without retrying 413
// - Rejects `PATCH` on kit.http fallback instead of silently downgrading to `GET`
// - Drains in-flight requests before closing evicted RCP sessions (never aborts sibling requests)
// - Restricts automatic retries to idempotent methods & transient transport/status errors

import { rcp } from '@kit.RemoteCommunicationKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getHeaderCaseInsensitive, normalizeHeaders, redactUrlForLog, splitSetCookieHeaders } from './QUrlUtils';
import {
  computeBackoffDelayMs,
  isIdempotentHttpMethod,
  isRetryableHttpStatus,
  parseRetryAfterMs,
  QRetryConfig
} from './QRetryPolicy';

const DOMAIN = 0xD020;
const TAG = 'QHttpPool';

export type QHttpMethod = 'GET' | 'POST' | 'PUT' | 'DELETE' | 'HEAD' | 'PATCH' | 'OPTIONS';

/**
 * Optional callback to configure custom HTTP/SOCKS5 proxy options on `@kit.NetworkKit` requests.
 * Return `true` if a custom proxy was attached to `opts` (routes this request through `kit.http`
 * with those proxy settings); return `false` to keep the fast pooled `rcp` HTTP/2+3 path.
 */
export type QHttpProxyConfigurer = (opts: http.HttpRequestOptions, url: string) => boolean;

export interface QHttpPoolOptions {
  maxConnectionsPerHost?: number;
  maxTotalConnections?: number;
  assumesHttp3Capable?: boolean;
  autoRedirect?: boolean;
  maxAutoRedirects?: number;
}

export interface QHttpRequestOptions {
  pool?: string;
  method?: QHttpMethod;
  headers?: Record<string, string>;
  body?: string | ArrayBuffer;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
  maxLimitBytes?: number;
  /** Override pool's autoRedirect setting for this request (set false for manual redirect validation). */
  autoRedirect?: boolean;
  maxAutoRedirects?: number;
  retry?: QRetryConfig;
  /**
   * When true, permits an immediate (0ms) single inner RCP retry on a fast-fail stale pooled
   * socket (`hadSession && elapsed < 2500ms`) even for non-idempotent methods such as POST.
   */
  retryStaleSocketOnNonIdempotent?: boolean;
  /** Optional custom HTTP/SOCKS5 proxy configurer (routes through kit.http when returning true). */
  applyHttpProxy?: QHttpProxyConfigurer;
}

export interface QHttpTextResponse {
  status: number;
  body: string;
  headers: Record<string, string>;
  setCookies: string[];
  effectiveUrl: string;
  durationMs: number;
  transport: 'rcp' | 'http';
}

export interface QHttpBufferResponse {
  status: number;
  body: ArrayBuffer;
  headers: Record<string, string>;
  setCookies: string[];
  effectiveUrl: string;
  durationMs: number;
  transport: 'rcp' | 'http';
}

export interface QHttpTraceEvent {
  method: string;
  url: string;
  status: number;
  durationMs: number;
  transport: 'rcp' | 'http';
  note: string;
}

export type QHttpTraceListener = (event: QHttpTraceEvent) => void;

interface PooledSessionEntry {
  session: rcp.Session;
  inFlight: number;
  evicted: boolean;
}

function toKitHttpMethod(method: QHttpMethod): http.RequestMethod {
  switch (method) {
    case 'POST':
      return http.RequestMethod.POST;
    case 'PUT':
      return http.RequestMethod.PUT;
    case 'DELETE':
      return http.RequestMethod.DELETE;
    case 'HEAD':
      return http.RequestMethod.HEAD;
    case 'OPTIONS':
      return http.RequestMethod.OPTIONS;
    case 'GET':
      return http.RequestMethod.GET;
    default:
      throw new Error(`HTTP method ${method} is not supported by @kit.NetworkKit http fallback`);
  }
}

function toRcpMethod(method: QHttpMethod): rcp.HttpMethod {
  return method as rcp.HttpMethod;
}

function toRcpHeaders(headers?: Record<string, string>, addAcceptEncoding: boolean = true): rcp.RequestHeaders {
  const out: rcp.RequestHeaders = {};
  let hasAcceptEncoding = false;
  if (headers) {
    const keys = Object.keys(headers);
    for (let i = 0; i < keys.length; i++) {
      const key = keys[i];
      const val = headers[key];
      if (val === undefined || val === null) {
        continue;
      }
      if (key.toLowerCase() === 'accept-encoding') {
        hasAcceptEncoding = true;
      }
      out[key] = val;
    }
  }
  if (addAcceptEncoding && !hasAcceptEncoding) {
    out['accept-encoding'] = 'gzip, deflate';
  }
  return out;
}

function extractSetCookieList(rawHeaders: Object | undefined, rcpResp?: rcp.Response): string[] {
  const out: string[] = [];
  if (rawHeaders && typeof rawHeaders === 'object') {
    const rec = rawHeaders as Record<string, Object | null | undefined>;
    const keys = Object.keys(rec);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() !== 'set-cookie') {
        continue;
      }
      const v = rec[keys[i]];
      if (typeof v === 'string' && v.length > 0) {
        const split = splitSetCookieHeaders(v);
        for (let j = 0; j < split.length; j++) {
          out.push(split[j]);
        }
      } else if (Array.isArray(v)) {
        const arr = v as Object[];
        for (let j = 0; j < arr.length; j++) {
          const s = String(arr[j] ?? '');
          if (s.length > 0) {
            const split = splitSetCookieHeaders(s);
            for (let k = 0; k < split.length; k++) {
              out.push(split[k]);
            }
          }
        }
      }
    }
  }
  if (rcpResp && rcpResp.cookies && rcpResp.cookies.length > 0) {
    const seenLower: Set<string> = new Set<string>();
    const seenPairs: Set<string> = new Set<string>();
    for (let i = 0; i < out.length; i++) {
      const firstSeg = out[i].split(';')[0].trim();
      const eq = firstSeg.indexOf('=');
      if (eq > 0) {
        const nameLower = firstSeg.slice(0, eq).trim().toLowerCase();
        const valLower = firstSeg.slice(eq + 1).trim().toLowerCase();
        seenLower.add(nameLower);
        seenPairs.add(`${nameLower}=${valLower}`);
      }
    }
    for (let i = 0; i < rcpResp.cookies.length; i++) {
      const c = rcpResp.cookies[i];
      if (!c || !c.name) {
        continue;
      }
      const name = String(c.name).trim();
      if (!name) {
        continue;
      }
      const val = String(c.value ?? '');
      const lower = name.toLowerCase();
      const valLower = val.trim().toLowerCase();
      const pairKey = `${lower}=${valLower}`;
      if (seenPairs.has(pairKey)) {
        continue;
      }
      const isDeletion = valLower === '' || valLower === '""' || valLower === 'deleted';
      if (seenLower.has(lower) && !isDeletion) {
        continue;
      }
      seenLower.add(lower);
      seenPairs.add(pairKey);
      out.push(`${name}=${val}`);
    }
  }
  return out;
}

function isRcpUnavailableError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  const code = Number((err as Record<string, Object | undefined>)['code'] ?? 0);
  // 801 = SysCap not supported; 1007900002 = Failed initialization.
  // Do NOT include 1007900993 ("Session is closed") here so evicted sessions do not force kit.http replay.
  return code === 801 || code === 1007900002;
}

function isRcpSessionClosedError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  const code = Number((err as Record<string, Object | undefined>)['code'] ?? 0);
  return code === 1007900993;
}

function isRcpTransportError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  const rec = err as Record<string, Object | undefined>;
  const code = Number(rec['code'] ?? 0);
  if (code === 1007900006 || code === 1007900007 || code === 1007900028 ||
    code === 1007900035 || code === 1007900052 || code === 1007900055 || code === 1007900056) {
    return true;
  }
  const msg = String(rec['message'] ?? '').toLowerCase();
  return msg.includes('timeout') || msg.includes('timed out') || msg.includes('reset') ||
    msg.includes('broken pipe') || msg.includes('could not connect') ||
    msg.includes('srcipnotequal') || msg.includes('netidchange');
}

function isRetryableThrownError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  if (isRcpTransportError(err)) {
    return true;
  }
  const rec = err as Record<string, Object | undefined>;
  const code = Number(rec['code'] ?? 0);
  // kit.http transient transport codes (DNS, connect, timeout, recv/send reset)
  if (code === 2300006 || code === 2300007 || code === 2300028 ||
    code === 2300052 || code === 2300055 || code === 2300056) {
    return true;
  }
  const msg = String(rec['message'] ?? '').toLowerCase();
  return msg.includes('timeout') || msg.includes('timed out') ||
    msg.includes('connection reset') || msg.includes('broken pipe') ||
    msg.includes('could not resolve') || msg.includes('could not connect');
}

function isPayloadLimitError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  const rec = err as Record<string, Object | undefined>;
  const code = Number(rec['code'] ?? 0);
  if (code === 2300023 || code === 2300063) {
    return true;
  }
  const msg = String(rec['message'] ?? '').toLowerCase();
  return msg.includes('maxlimit') || msg.includes('maximum file size exceeded');
}

function decodeResponseTextSafe(resp: rcp.Response): string {
  try {
    const direct = resp.toString();
    if (direct !== null && direct !== undefined) {
      return direct;
    }
  } catch (_) {}
  if (resp.body && resp.body.byteLength > 0) {
    try {
      const dec = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      return dec.decodeToString(new Uint8Array(resp.body));
    } catch (_) {}
  }
  return '';
}

function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, Math.max(0, ms));
  });
}

export class QHttpPool {
  private static sessions: Map<string, PooledSessionEntry> = new Map();
  private static poolConfigs: Map<string, QHttpPoolOptions> = new Map();
  private static traceListeners: Set<QHttpTraceListener> = new Set();
  private static rcpDisabled: boolean = false;

  static configurePool(poolName: string, options: QHttpPoolOptions): void {
    const clean = (poolName || 'default').trim() || 'default';
    QHttpPool.poolConfigs.set(clean, options);
    QHttpPool.resetPool(clean);
  }

  static addTraceListener(listener: QHttpTraceListener): void {
    QHttpPool.traceListeners.add(listener);
  }

  static removeTraceListener(listener: QHttpTraceListener): void {
    QHttpPool.traceListeners.delete(listener);
  }

  private static emitTrace(
    method: string,
    url: string,
    status: number,
    durationMs: number,
    transport: 'rcp' | 'http',
    note: string = ''
  ): void {
    if (QHttpPool.traceListeners.size === 0) {
      return;
    }
    const event: QHttpTraceEvent = {
      method,
      url: redactUrlForLog(url),
      status,
      durationMs: Math.max(0, Math.round(durationMs)),
      transport,
      note
    };
    QHttpPool.traceListeners.forEach((fn: QHttpTraceListener) => {
      try {
        fn(event);
      } catch (_) {}
    });
  }

  private static acquireSession(poolName: string): PooledSessionEntry | undefined {
    if (QHttpPool.rcpDisabled) {
      return undefined;
    }
    const existing = QHttpPool.sessions.get(poolName);
    if (existing && !existing.evicted) {
      existing.inFlight += 1;
      return existing;
    }
    const opt = QHttpPool.poolConfigs.get(poolName);
    try {
      const poolAutoRedirect = opt?.autoRedirect !== false;
      const transferCfg: rcp.TransferConfiguration = {
        autoRedirect: poolAutoRedirect,
        assumesHTTP3Capable: opt?.assumesHttp3Capable !== false
      };
      if (poolAutoRedirect) {
        transferCfg.maxAutoRedirects = Math.max(1, Math.floor(opt?.maxAutoRedirects ?? 5));
      }
      const cfg: rcp.SessionConfiguration = {
        requestConfiguration: {
          transfer: transferCfg
        },
        connectionConfiguration: {
          maxConnectionsPerHost: opt?.maxConnectionsPerHost ?? 8,
          maxTotalConnections: opt?.maxTotalConnections ?? 20
        }
      };
      const entry: PooledSessionEntry = {
        session: rcp.createSession(cfg),
        inFlight: 1,
        evicted: false
      };
      QHttpPool.sessions.set(poolName, entry);
      return entry;
    } catch (err) {
      QHttpPool.rcpDisabled = true;
      hilog.warn(DOMAIN, TAG, 'RCP unavailable; falling back to kit.http: %{public}s', String(err));
      return undefined;
    }
  }

  private static releaseSession(entry: PooledSessionEntry): void {
    entry.inFlight = Math.max(0, entry.inFlight - 1);
    if (entry.evicted && entry.inFlight === 0) {
      try {
        entry.session.close();
      } catch (_) {}
    }
  }

  static resetPool(poolName: string, expected?: rcp.Session): void {
    const clean = (poolName || 'default').trim() || 'default';
    const target = QHttpPool.sessions.get(clean);
    if (!target || (expected !== undefined && target.session !== expected)) {
      return;
    }
    QHttpPool.sessions.delete(clean);
    target.evicted = true;
    if (target.inFlight === 0) {
      try {
        target.session.close();
      } catch (_) {}
    }
  }

  static resetAll(): void {
    const keys: string[] = [];
    QHttpPool.sessions.forEach((_s: PooledSessionEntry, k: string) => {
      keys.push(k);
    });
    for (let i = 0; i < keys.length; i++) {
      QHttpPool.resetPool(keys[i]);
    }
  }

  private static canRetryMethod(method: QHttpMethod, retry?: QRetryConfig): boolean {
    if (!retry || (retry.maxAttempts ?? 1) <= 1) {
      return false;
    }
    return isIdempotentHttpMethod(method) || retry.retryNonIdempotent === true;
  }

  static async requestText(url: string, options?: QHttpRequestOptions): Promise<QHttpTextResponse> {
    const method: QHttpMethod = options?.method ?? 'GET';
    const allowRetry = QHttpPool.canRetryMethod(method, options?.retry);
    const maxAttempts = allowRetry ? Math.max(1, Math.min(5, options?.retry?.maxAttempts ?? 1)) : 1;
    let lastError: Error | null = null;
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        const res = await QHttpPool.executeTextOnce(url, options);
        if (attempt + 1 < maxAttempts && res.status !== 413 &&
          isRetryableHttpStatus(res.status, options?.retry?.retryOnStatuses)) {
          const retryAfter = parseRetryAfterMs(getHeaderCaseInsensitive(res.headers, 'retry-after'));
          await sleepMs(computeBackoffDelayMs(attempt, options?.retry, retryAfter));
          continue;
        }
        return res;
      } catch (err) {
        lastError = err instanceof Error ? err : new Error(String(err));
        if (attempt + 1 < maxAttempts && isRetryableThrownError(err as Object)) {
          await sleepMs(computeBackoffDelayMs(attempt, options?.retry, 0));
          continue;
        }
        throw lastError;
      }
    }
    throw lastError ?? new Error('HTTP text request failed');
  }

  static async requestArrayBuffer(url: string, options?: QHttpRequestOptions): Promise<QHttpBufferResponse> {
    const method: QHttpMethod = options?.method ?? 'GET';
    const allowRetry = QHttpPool.canRetryMethod(method, options?.retry);
    const maxAttempts = allowRetry ? Math.max(1, Math.min(5, options?.retry?.maxAttempts ?? 1)) : 1;
    let lastError: Error | null = null;
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        const res = await QHttpPool.executeBufferOnce(url, options);
        if (attempt + 1 < maxAttempts && res.status !== 413 &&
          isRetryableHttpStatus(res.status, options?.retry?.retryOnStatuses)) {
          const retryAfter = parseRetryAfterMs(getHeaderCaseInsensitive(res.headers, 'retry-after'));
          await sleepMs(computeBackoffDelayMs(attempt, options?.retry, retryAfter));
          continue;
        }
        return res;
      } catch (err) {
        lastError = err instanceof Error ? err : new Error(String(err));
        if (attempt + 1 < maxAttempts && isRetryableThrownError(err as Object)) {
          await sleepMs(computeBackoffDelayMs(attempt, options?.retry, 0));
          continue;
        }
        throw lastError;
      }
    }
    throw lastError ?? new Error('HTTP binary request failed');
  }

  private static buildRcpRequestConfig(pool: string, options?: QHttpRequestOptions): rcp.Configuration {
    const poolOpt = QHttpPool.poolConfigs.get(pool);
    const autoRedirect = options?.autoRedirect !== undefined
      ? options.autoRedirect
      : (poolOpt?.autoRedirect !== false);
    const maxAutoRedirects = options?.maxAutoRedirects !== undefined
      ? options.maxAutoRedirects
      : (poolOpt?.maxAutoRedirects ?? 5);
    const assumesH3 = poolOpt?.assumesHttp3Capable !== false;
    const connectTimeoutMs = options?.connectTimeoutMs ?? 8000;
    const readTimeoutMs = options?.readTimeoutMs ?? 15000;
    // HarmonyOS RCP enforces maxAutoRedirects in [1, 2147483647] and rejects 0!
    // Omit maxAutoRedirects entirely whenever autoRedirect is false.
    const transfer: rcp.TransferConfiguration = {
      autoRedirect,
      assumesHTTP3Capable: assumesH3,
      timeout: {
        connectMs: Math.max(1000, Math.round(connectTimeoutMs)),
        transferMs: Math.max(1500, Math.round(readTimeoutMs))
      }
    };
    if (autoRedirect) {
      transfer.maxAutoRedirects = Math.max(1, Math.floor(maxAutoRedirects));
    }
    return { transfer };
  }

  private static async executeTextOnce(url: string, options?: QHttpRequestOptions): Promise<QHttpTextResponse> {
    const pool = (options?.pool || 'default').trim() || 'default';
    const method: QHttpMethod = options?.method ?? 'GET';
    const connectTimeoutMs = options?.connectTimeoutMs ?? 8000;
    const readTimeoutMs = options?.readTimeoutMs ?? 15000;
    const maxLimitBytes = options?.maxLimitBytes;
    const idempotent = isIdempotentHttpMethod(method);
    const allowStaleSocketRetry = idempotent ||
      options?.retryStaleSocketOnNonIdempotent === true ||
      options?.retry?.retryNonIdempotent === true;
    const startMs = Date.now();

    let kitProxyOpts: http.HttpRequestOptions | null = null;
    if (options?.applyHttpProxy) {
      const probeOpts: http.HttpRequestOptions = {
        method: toKitHttpMethod(method),
        usingCache: false
      };
      try {
        if (options.applyHttpProxy(probeOpts, url)) {
          kitProxyOpts = probeOpts;
        }
      } catch (_) {}
    }

    const hadSession = QHttpPool.sessions.has(pool);
    for (let rcpTry = 0; rcpTry < (kitProxyOpts ? 0 : 2); rcpTry++) {
      const entry = QHttpPool.acquireSession(pool);
      if (!entry) {
        break;
      }
      const tryStart = Date.now();
      let limitExceeded = false;
      try {
        const reqCfg = QHttpPool.buildRcpRequestConfig(pool, options);
        let reqRef: rcp.Request | undefined = undefined;
        if (maxLimitBytes && maxLimitBytes > 0) {
          // NEVER attach tracing.httpEventsHandler.onDataReceive here: HarmonyOS RCP
          // suppresses resp.body whenever onDataReceive is set, returning empty text!
          // Use onHeaderReceive + onDownloadProgress to abort oversized transfers early
          // while preserving native resp.body and gzip/deflate decoding.
          const abortIfOversized = (): void => {
            limitExceeded = true;
            if (reqRef) {
              try {
                entry.session.cancel(reqRef);
              } catch (_) {}
            }
          };
          reqCfg.tracing = {
            httpEventsHandler: {
              onHeaderReceive: (respHeaders: rcp.ResponseHeaders): void => {
                const rawLen = (respHeaders as Record<string, Object | undefined>)['content-length'] ??
                  (respHeaders as Record<string, Object | undefined>)['Content-Length'];
                const parsedLen = Number(Array.isArray(rawLen) ? rawLen[0] : rawLen);
                if (Number.isFinite(parsedLen) && parsedLen > maxLimitBytes) {
                  abortIfOversized();
                }
              },
              onDownloadProgress: (totalSize: number, transferredSize: number): void => {
                if ((totalSize > 0 && totalSize > maxLimitBytes) || transferredSize > maxLimitBytes) {
                  abortIfOversized();
                }
              }
            }
          };
        }
        const req = new rcp.Request(
          url,
          toRcpMethod(method),
          toRcpHeaders(options?.headers, true),
          options?.body,
          undefined,
          undefined,
          reqCfg
        );
        reqRef = req;
        const resp = await entry.session.fetch(req);
        const dur = Date.now() - startMs;
        const headers = normalizeHeaders(resp.headers as Object);
        const setCookies = extractSetCookieList(resp.headers as Object, resp);
        const effectiveUrl = resp.effectiveUrl ? String(resp.effectiveUrl) : url;
        if (limitExceeded || (maxLimitBytes && maxLimitBytes > 0 && resp.body && resp.body.byteLength > maxLimitBytes)) {
          QHttpPool.emitTrace(method, url, 413, dur, 'rcp', 'maxLimitBytes exceeded');
          return { status: 413, body: '', headers, setCookies, effectiveUrl, durationMs: dur, transport: 'rcp' };
        }
        const text = decodeResponseTextSafe(resp);
        if (maxLimitBytes && maxLimitBytes > 0 && text.length > maxLimitBytes) {
          QHttpPool.emitTrace(method, url, 413, dur, 'rcp', 'maxLimitBytes exceeded');
          return { status: 413, body: '', headers, setCookies, effectiveUrl, durationMs: dur, transport: 'rcp' };
        }
        QHttpPool.emitTrace(method, url, resp.statusCode, dur, 'rcp');
        return {
          status: resp.statusCode,
          body: text,
          headers,
          setCookies,
          effectiveUrl,
          durationMs: dur,
          transport: 'rcp'
        };
      } catch (err) {
        if (limitExceeded) {
          const dur = Date.now() - startMs;
          QHttpPool.emitTrace(method, url, 413, dur, 'rcp', 'maxLimitBytes exceeded');
          return { status: 413, body: '', headers: {}, setCookies: [], effectiveUrl: url, durationMs: dur, transport: 'rcp' };
        }
        if (isRcpUnavailableError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (Number((err as Record<string, Object | undefined>)['code'] ?? 0) === 801) {
            QHttpPool.rcpDisabled = true;
          }
          break;
        }
        if (isRcpSessionClosedError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (rcpTry === 0 && allowStaleSocketRetry) {
            continue;
          }
        }
        if (isRcpTransportError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (rcpTry === 0 && allowStaleSocketRetry && hadSession && (Date.now() - tryStart) < 2500) {
            continue;
          }
        }
        const errMsg = String((err as Record<string, Object | undefined>)?.['message'] || err);
        QHttpPool.emitTrace(method, url, 0, Date.now() - startMs, 'rcp', errMsg);
        throw err instanceof Error ? err : new Error(errMsg);
      } finally {
        QHttpPool.releaseSession(entry);
      }
    }

    const kitMethod = toKitHttpMethod(method);
    const client = http.createHttp();
    try {
      const reqHeaders: Record<string, string> = {};
      if (options?.headers) {
        const keys = Object.keys(options.headers);
        for (let i = 0; i < keys.length; i++) {
          reqHeaders[keys[i]] = options.headers[keys[i]];
        }
      }
      const opts: http.HttpRequestOptions = {
        method: kitMethod,
        header: reqHeaders,
        extraData: options?.body,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: connectTimeoutMs,
        readTimeout: readTimeoutMs
      };
      if (kitProxyOpts !== null) {
        if (kitProxyOpts.usingProxy !== undefined) {
          opts.usingProxy = kitProxyOpts.usingProxy;
        }
        if (kitProxyOpts.usingSocks5Proxy !== undefined) {
          opts.usingSocks5Proxy = kitProxyOpts.usingSocks5Proxy;
        }
      }
      if (maxLimitBytes && maxLimitBytes > 0) {
        opts.maxLimit = maxLimitBytes;
      }
      const poolOpt = QHttpPool.poolConfigs.get(pool);
      const effectiveAutoRedirect = options?.autoRedirect !== undefined
        ? options.autoRedirect
        : (poolOpt?.autoRedirect !== false);
      if (!effectiveAutoRedirect) {
        opts.maxRedirects = 0;
      }
      const resp = await client.request(url, opts);
      const dur = Date.now() - startMs;
      const headers = normalizeHeaders(resp.header);
      const setCookies = extractSetCookieList(resp.header);
      QHttpPool.emitTrace(method, url, resp.responseCode, dur, 'http');
      return {
        status: resp.responseCode,
        body: typeof resp.result === 'string' ? resp.result : '',
        headers,
        setCookies,
        effectiveUrl: url,
        durationMs: dur,
        transport: 'http'
      };
    } catch (err) {
      if (maxLimitBytes && maxLimitBytes > 0 && isPayloadLimitError(err as Object)) {
        const dur = Date.now() - startMs;
        QHttpPool.emitTrace(method, url, 413, dur, 'http', 'maxLimitBytes exceeded');
        return { status: 413, body: '', headers: {}, setCookies: [], effectiveUrl: url, durationMs: dur, transport: 'http' };
      }
      const errMsg = String((err as Record<string, Object | undefined>)?.['message'] || err);
      QHttpPool.emitTrace(method, url, 0, Date.now() - startMs, 'http', errMsg);
      throw err instanceof Error ? err : new Error(errMsg);
    } finally {
      try {
        client.destroy();
      } catch (_) {}
    }
  }

  private static async executeBufferOnce(url: string, options?: QHttpRequestOptions): Promise<QHttpBufferResponse> {
    const pool = (options?.pool || 'default').trim() || 'default';
    const method: QHttpMethod = options?.method ?? 'GET';
    const connectTimeoutMs = options?.connectTimeoutMs ?? 6000;
    const readTimeoutMs = options?.readTimeoutMs ?? 12000;
    const maxLimitBytes = options?.maxLimitBytes;
    const idempotent = isIdempotentHttpMethod(method);
    const allowStaleSocketRetry = idempotent ||
      options?.retryStaleSocketOnNonIdempotent === true ||
      options?.retry?.retryNonIdempotent === true;
    const startMs = Date.now();

    let kitProxyOpts: http.HttpRequestOptions | null = null;
    if (options?.applyHttpProxy) {
      const probeOpts: http.HttpRequestOptions = {
        method: toKitHttpMethod(method),
        usingCache: false
      };
      try {
        if (options.applyHttpProxy(probeOpts, url)) {
          kitProxyOpts = probeOpts;
        }
      } catch (_) {}
    }

    const hadSession = QHttpPool.sessions.has(pool);
    for (let rcpTry = 0; rcpTry < (kitProxyOpts ? 0 : 2); rcpTry++) {
      const entry = QHttpPool.acquireSession(pool);
      if (!entry) {
        break;
      }
      const tryStart = Date.now();
      let limitExceeded = false;
      try {
        const reqCfg = QHttpPool.buildRcpRequestConfig(pool, options);
        let reqRef: rcp.Request | undefined = undefined;
        if (maxLimitBytes && maxLimitBytes > 0) {
          // NEVER attach tracing.httpEventsHandler.onDataReceive here: HarmonyOS RCP
          // suppresses resp.body whenever onDataReceive is set, returning ArrayBuffer(0)!
          const abortIfOversized = (): void => {
            limitExceeded = true;
            if (reqRef) {
              try {
                entry.session.cancel(reqRef);
              } catch (_) {}
            }
          };
          reqCfg.tracing = {
            httpEventsHandler: {
              onHeaderReceive: (respHeaders: rcp.ResponseHeaders): void => {
                const rawLen = (respHeaders as Record<string, Object | undefined>)['content-length'] ??
                  (respHeaders as Record<string, Object | undefined>)['Content-Length'];
                const parsedLen = Number(Array.isArray(rawLen) ? rawLen[0] : rawLen);
                if (Number.isFinite(parsedLen) && parsedLen > maxLimitBytes) {
                  abortIfOversized();
                }
              },
              onDownloadProgress: (totalSize: number, transferredSize: number): void => {
                if ((totalSize > 0 && totalSize > maxLimitBytes) || transferredSize > maxLimitBytes) {
                  abortIfOversized();
                }
              }
            }
          };
        }
        const req = new rcp.Request(
          url,
          toRcpMethod(method),
          toRcpHeaders(options?.headers, false),
          options?.body,
          undefined,
          undefined,
          reqCfg
        );
        reqRef = req;
        const resp = await entry.session.fetch(req);
        const buf = resp.body ? resp.body : new ArrayBuffer(0);
        const dur = Date.now() - startMs;
        const headers = normalizeHeaders(resp.headers as Object);
        const setCookies = extractSetCookieList(resp.headers as Object, resp);
        const effectiveUrl = resp.effectiveUrl ? String(resp.effectiveUrl) : url;
        if (limitExceeded || (maxLimitBytes && maxLimitBytes > 0 && buf.byteLength > maxLimitBytes)) {
          QHttpPool.emitTrace(method, url, 413, dur, 'rcp', 'maxLimitBytes exceeded');
          return {
            status: 413,
            body: new ArrayBuffer(0),
            headers,
            setCookies,
            effectiveUrl,
            durationMs: dur,
            transport: 'rcp'
          };
        }
        QHttpPool.emitTrace(method, url, resp.statusCode, dur, 'rcp');
        return {
          status: resp.statusCode,
          body: buf,
          headers,
          setCookies,
          effectiveUrl,
          durationMs: dur,
          transport: 'rcp'
        };
      } catch (err) {
        if (limitExceeded) {
          const dur = Date.now() - startMs;
          QHttpPool.emitTrace(method, url, 413, dur, 'rcp', 'maxLimitBytes exceeded');
          return {
            status: 413,
            body: new ArrayBuffer(0),
            headers: {},
            setCookies: [],
            effectiveUrl: url,
            durationMs: dur,
            transport: 'rcp'
          };
        }
        if (isRcpUnavailableError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (Number((err as Record<string, Object | undefined>)['code'] ?? 0) === 801) {
            QHttpPool.rcpDisabled = true;
          }
          break;
        }
        if (isRcpSessionClosedError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (rcpTry === 0 && allowStaleSocketRetry) {
            continue;
          }
        }
        if (isRcpTransportError(err as Object)) {
          QHttpPool.resetPool(pool, entry.session);
          if (rcpTry === 0 && allowStaleSocketRetry && hadSession && (Date.now() - tryStart) < 2500) {
            continue;
          }
        }
        const errMsg = String((err as Record<string, Object | undefined>)?.['message'] || err);
        QHttpPool.emitTrace(method, url, 0, Date.now() - startMs, 'rcp', errMsg);
        throw err instanceof Error ? err : new Error(errMsg);
      } finally {
        QHttpPool.releaseSession(entry);
      }
    }

    const kitMethod = toKitHttpMethod(method);
    const client = http.createHttp();
    try {
      const opts: http.HttpRequestOptions = {
        method: kitMethod,
        header: options?.headers,
        extraData: options?.body,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: connectTimeoutMs,
        readTimeout: readTimeoutMs
      };
      if (kitProxyOpts !== null) {
        if (kitProxyOpts.usingProxy !== undefined) {
          opts.usingProxy = kitProxyOpts.usingProxy;
        }
        if (kitProxyOpts.usingSocks5Proxy !== undefined) {
          opts.usingSocks5Proxy = kitProxyOpts.usingSocks5Proxy;
        }
      }
      if (maxLimitBytes && maxLimitBytes > 0) {
        opts.maxLimit = maxLimitBytes;
      }
      const poolOpt = QHttpPool.poolConfigs.get(pool);
      const effectiveAutoRedirect = options?.autoRedirect !== undefined
        ? options.autoRedirect
        : (poolOpt?.autoRedirect !== false);
      if (!effectiveAutoRedirect) {
        opts.maxRedirects = 0;
      }
      const resp = await client.request(url, opts);
      const buf = resp.result instanceof ArrayBuffer ? resp.result : new ArrayBuffer(0);
      const dur = Date.now() - startMs;
      const headers = normalizeHeaders(resp.header);
      const setCookies = extractSetCookieList(resp.header);
      QHttpPool.emitTrace(method, url, resp.responseCode, dur, 'http');
      return {
        status: resp.responseCode,
        body: buf,
        headers,
        setCookies,
        effectiveUrl: url,
        durationMs: dur,
        transport: 'http'
      };
    } catch (err) {
      if (maxLimitBytes && maxLimitBytes > 0 && isPayloadLimitError(err as Object)) {
        const dur = Date.now() - startMs;
        QHttpPool.emitTrace(method, url, 413, dur, 'http', 'maxLimitBytes exceeded');
        return {
          status: 413,
          body: new ArrayBuffer(0),
          headers: {},
          setCookies: [],
          effectiveUrl: url,
          durationMs: dur,
          transport: 'http'
        };
      }
      const errMsg = String((err as Record<string, Object | undefined>)?.['message'] || err);
      QHttpPool.emitTrace(method, url, 0, Date.now() - startMs, 'http', errMsg);
      throw err instanceof Error ? err : new Error(errMsg);
    } finally {
      try {
        client.destroy();
      } catch (_) {}
    }
  }
}
