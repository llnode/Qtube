import { rcp } from '@kit.RemoteCommunicationKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'QtubeHttpPool';

export type HttpPoolKind = 'youtube' | 'bridge';

export interface PooledTextResponse {
  status: number;
  body: string;
  headers: Record<string, string>;
}

export interface PooledBufferResponse {
  status: number;
  body: ArrayBuffer;
  headers: Record<string, string>;
}

function toRcpMethod(method: http.RequestMethod): rcp.HttpMethod {
  switch (method) {
    case http.RequestMethod.POST:
      return 'POST';
    case http.RequestMethod.HEAD:
      return 'HEAD';
    case http.RequestMethod.PUT:
      return 'PUT';
    case http.RequestMethod.DELETE:
      return 'DELETE';
    case http.RequestMethod.OPTIONS:
      return 'OPTIONS';
    default:
      return 'GET';
  }
}

function normalizeResponseHeaders(raw: Object | undefined): Record<string, string> {
  const out: Record<string, string> = {};
  if (!raw || typeof raw !== 'object') {
    return out;
  }
  const rec = raw as Record<string, Object | null | undefined>;
  const keys = Object.keys(rec);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const v = rec[k];
    if (typeof v === 'string') {
      out[k.toLowerCase()] = v;
    } else if (Array.isArray(v)) {
      out[k.toLowerCase()] = (v as Object[]).map((x: Object) => String(x)).join(', ');
    } else if (v !== undefined && v !== null) {
      out[k.toLowerCase()] = String(v);
    }
  }
  return out;
}

function toRcpHeaders(headers?: Record<string, string>): rcp.RequestHeaders {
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
      const lower = key.toLowerCase();
      if (lower === 'accept-encoding') {
        hasAcceptEncoding = true;
      }
      out[key] = val;
    }
  }
  if (!hasAcceptEncoding) {
    out['accept-encoding'] = 'gzip, deflate';
  }
  return out;
}

function isRcpUnavailableError(err: Object | null | undefined): boolean {
  if (!err || typeof err !== 'object') {
    return false;
  }
  const code = (err as Record<string, Object | undefined>)['code'];
  // 801 = SysCap not supported; 1007900993 = Session is closed; 1007900002 = Failed initialization.
  return code === 801 || code === 1007900993 || code === 1007900002;
}

/**
 * Persistent HTTP/2 + HTTP/3 connection pool backed by HarmonyOS Remote Communication Kit (`rcp`),
 * eliminating per-request TCP + TLS handshakes across InnerTube, Stream Solver, Captions, and qCloud Bridge.
 * Transparently falls back to `@ohos.net.http` if RCP is unavailable on an older device build.
 */
export class HttpPool {
  private static youtubeSession?: rcp.Session;
  private static bridgeSession?: rcp.Session;
  private static rcpDisabled: boolean = false;

  private static getSession(kind: HttpPoolKind): rcp.Session | undefined {
    if (HttpPool.rcpDisabled) {
      return undefined;
    }
    if (kind === 'youtube' && HttpPool.youtubeSession) {
      return HttpPool.youtubeSession;
    }
    if (kind === 'bridge' && HttpPool.bridgeSession) {
      return HttpPool.bridgeSession;
    }
    try {
      const cfg: rcp.SessionConfiguration = {
        requestConfiguration: {
          transfer: {
            autoRedirect: true,
            maxAutoRedirects: 5,
            assumesHTTP3Capable: true
          }
        },
        connectionConfiguration: {
          maxConnectionsPerHost: kind === 'youtube' ? 12 : 8,
          maxTotalConnections: kind === 'youtube' ? 24 : 16
        }
      };
      const session = rcp.createSession(cfg);
      if (kind === 'youtube') {
        HttpPool.youtubeSession = session;
      } else {
        HttpPool.bridgeSession = session;
      }
      return session;
    } catch (err) {
      HttpPool.rcpDisabled = true;
      hilog.warn(0x0, TAG, 'RCP session init unavailable; using @ohos.net.http fallback: %{public}s',
        String((err as Error)?.message || err));
      return undefined;
    }
  }

  private static resetSession(kind: HttpPoolKind): void {
    const target = kind === 'youtube' ? HttpPool.youtubeSession : HttpPool.bridgeSession;
    if (kind === 'youtube') {
      HttpPool.youtubeSession = undefined;
    } else {
      HttpPool.bridgeSession = undefined;
    }
    if (target) {
      try {
        target.close();
      } catch (_) {}
    }
  }

  static resetAll(): void {
    HttpPool.resetSession('youtube');
    HttpPool.resetSession('bridge');
  }

  static async requestText(
    kind: HttpPoolKind,
    url: string,
    method: http.RequestMethod,
    headers?: Record<string, string>,
    body?: string | ArrayBuffer,
    connectTimeoutMs: number = 8000,
    readTimeoutMs: number = 15000,
    maxLimitBytes?: number
  ): Promise<PooledTextResponse> {
    const session = HttpPool.getSession(kind);
    if (session) {
      try {
        const reqCfg: rcp.Configuration = {
          transfer: {
            autoRedirect: true,
            maxAutoRedirects: 5,
            assumesHTTP3Capable: true,
            timeout: {
              connectMs: Math.max(1000, Math.round(connectTimeoutMs)),
              transferMs: Math.max(1500, Math.round(readTimeoutMs))
            }
          }
        };
        const req = new rcp.Request(
          url,
          toRcpMethod(method),
          toRcpHeaders(headers),
          body,
          undefined,
          undefined,
          reqCfg
        );
        const resp = await session.fetch(req);
        const text = resp.toString() ?? '';
        return {
          status: resp.statusCode,
          body: text,
          headers: normalizeResponseHeaders(resp.headers as Object)
        };
      } catch (err) {
        if (isRcpUnavailableError(err as Object)) {
          HttpPool.resetSession(kind);
          if ((err as Record<string, Object | undefined>)['code'] === 801) {
            HttpPool.rcpDisabled = true;
          }
        } else {
          throw err instanceof Error ? err : new Error(String((err as Record<string, Object | undefined>)?.['message'] || err));
        }
      }
    }

    const client = http.createHttp();
    try {
      const reqHeaders: Record<string, string> = {};
      if (headers) {
        const keys = Object.keys(headers);
        for (let i = 0; i < keys.length; i++) {
          reqHeaders[keys[i]] = headers[keys[i]];
        }
      }
      const opts: http.HttpRequestOptions = {
        method,
        header: reqHeaders,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: connectTimeoutMs,
        readTimeout: readTimeoutMs
      };
      if (maxLimitBytes && maxLimitBytes > 0) {
        opts.maxLimit = maxLimitBytes;
      }
      const resp = await client.request(url, opts);
      return {
        status: resp.responseCode,
        body: typeof resp.result === 'string' ? resp.result : '',
        headers: normalizeResponseHeaders(resp.header)
      };
    } finally {
      client.destroy();
    }
  }

  static async requestArrayBuffer(
    kind: HttpPoolKind,
    url: string,
    method: http.RequestMethod,
    headers?: Record<string, string>,
    connectTimeoutMs: number = 6000,
    readTimeoutMs: number = 10000,
    maxLimitBytes?: number
  ): Promise<PooledBufferResponse> {
    const session = HttpPool.getSession(kind);
    if (session) {
      try {
        const reqCfg: rcp.Configuration = {
          transfer: {
            autoRedirect: true,
            maxAutoRedirects: 5,
            assumesHTTP3Capable: true,
            timeout: {
              connectMs: Math.max(1000, Math.round(connectTimeoutMs)),
              transferMs: Math.max(1500, Math.round(readTimeoutMs))
            }
          }
        };
        const rcpHeaders: rcp.RequestHeaders = {};
        if (headers) {
          const keys = Object.keys(headers);
          for (let i = 0; i < keys.length; i++) {
            rcpHeaders[keys[i]] = headers[keys[i]];
          }
        }
        const req = new rcp.Request(
          url,
          toRcpMethod(method),
          rcpHeaders,
          undefined,
          undefined,
          undefined,
          reqCfg
        );
        const resp = await session.fetch(req);
        const buf = resp.body ? resp.body : new ArrayBuffer(0);
        if (maxLimitBytes && maxLimitBytes > 0 && buf.byteLength > maxLimitBytes) {
          return {
            status: 413,
            body: new ArrayBuffer(0),
            headers: normalizeResponseHeaders(resp.headers as Object)
          };
        }
        return {
          status: resp.statusCode,
          body: buf,
          headers: normalizeResponseHeaders(resp.headers as Object)
        };
      } catch (err) {
        if (isRcpUnavailableError(err as Object)) {
          HttpPool.resetSession(kind);
          if ((err as Record<string, Object | undefined>)['code'] === 801) {
            HttpPool.rcpDisabled = true;
          }
        } else {
          throw err instanceof Error ? err : new Error(String((err as Record<string, Object | undefined>)?.['message'] || err));
        }
      }
    }

    const client = http.createHttp();
    try {
      const opts: http.HttpRequestOptions = {
        method,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: connectTimeoutMs,
        readTimeout: readTimeoutMs
      };
      if (maxLimitBytes && maxLimitBytes > 0) {
        opts.maxLimit = maxLimitBytes;
      }
      const resp = await client.request(url, opts);
      const buf = resp.result instanceof ArrayBuffer ? resp.result : new ArrayBuffer(0);
      return {
        status: resp.responseCode,
        body: buf,
        headers: normalizeResponseHeaders(resp.header)
      };
    } finally {
      client.destroy();
    }
  }
}
