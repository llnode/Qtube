import { http } from '@kit.NetworkKit';
import {
  QHttpMethod,
  QHttpPool,
  QHttpPoolOptions,
  QHttpRequestOptions
} from '@qseries/qnetworkkit';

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

function toQHttpMethod(method: http.RequestMethod): QHttpMethod {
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
    default: {
      const raw = String(method).toUpperCase();
      if (raw === 'PATCH') {
        return 'PATCH';
      }
      return 'GET';
    }
  }
}

/**
 * Persistent HTTP/2 + HTTP/3 connection pool delegated to `@qseries/qnetworkkit` (`QHttpPool`),
 * preserving per-pool concurrency caps and 0ms stale-socket recovery across InnerTube, Stream Solver,
 * Captions, and qCloud Bridge with transparent `@kit.NetworkKit` fallback.
 */
export class HttpPool {
  private static configured: boolean = false;

  private static ensureConfigured(): void {
    if (HttpPool.configured) {
      return;
    }
    HttpPool.configured = true;
    const youtubeOpts: QHttpPoolOptions = {
      maxConnectionsPerHost: 12,
      maxTotalConnections: 24,
      assumesHttp3Capable: true
    };
    const bridgeOpts: QHttpPoolOptions = {
      maxConnectionsPerHost: 8,
      maxTotalConnections: 16,
      assumesHttp3Capable: true
    };
    QHttpPool.configurePool('youtube', youtubeOpts);
    QHttpPool.configurePool('bridge', bridgeOpts);
  }

  static resetAll(): void {
    QHttpPool.resetAll();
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
    HttpPool.ensureConfigured();
    const opts: QHttpRequestOptions = {
      pool: kind,
      method: toQHttpMethod(method),
      headers: headers,
      body: body,
      connectTimeoutMs: connectTimeoutMs,
      readTimeoutMs: readTimeoutMs,
      maxLimitBytes: maxLimitBytes,
      retryStaleSocketOnNonIdempotent: true
    };
    const resp = await QHttpPool.requestText(url, opts);
    return {
      status: resp.status,
      body: resp.body,
      headers: resp.headers
    };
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
    HttpPool.ensureConfigured();
    const opts: QHttpRequestOptions = {
      pool: kind,
      method: toQHttpMethod(method),
      headers: headers,
      connectTimeoutMs: connectTimeoutMs,
      readTimeoutMs: readTimeoutMs,
      maxLimitBytes: maxLimitBytes,
      retryStaleSocketOnNonIdempotent: true
    };
    const resp = await QHttpPool.requestArrayBuffer(url, opts);
    return {
      status: resp.status,
      body: resp.body,
      headers: resp.headers
    };
  }
}
