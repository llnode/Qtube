// @qseries/qclouddeploykit — Authenticated qCloud Bridge HTTP Client built on @qseries/qnetworkkit QHttpPool.
// Supports dual-header authentication (QID Bearer JWT + X-Bridge-Token) and structured 401/403 detection.

import { QHttpPool, QRetryConfig } from '@qseries/qnetworkkit';
import { normalizeEndpointOrigin } from './QCloudDeployPolicy';

export class QCloudBridgeError extends Error {
  readonly status: number;
  readonly errorCode: string;
  readonly rawBody: string;

  constructor(message: string, status: number = 0, errorCode: string = '', rawBody: string = '') {
    super(message);
    this.name = 'QCloudBridgeError';
    this.status = status;
    this.errorCode = errorCode;
    this.rawBody = rawBody;
  }
}

export interface QCloudBridgeClientConfig {
  baseUrl: string;
  bridgeToken?: string;
  qidBearerProvider?: () => Promise<string | null> | string | null;
  bridgeTokenHeaderName?: string;
  poolName?: string;
  userAgent?: string;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
  retry?: QRetryConfig;
}

export interface QCloudBridgeRequestOptions {
  headers?: Record<string, string>;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
  retry?: QRetryConfig;
  qidBearerOverride?: string;
  bridgeTokenOverride?: string;
}

export interface QCloudHealthResult {
  ok: boolean;
  status: number;
  version: string;
  service: string;
  latencyMs: number;
  raw: Record<string, Object>;
  error: string;
}

interface RawBridgeErrorJson {
  error?: string;
  detail?: string;
  message?: string;
  code?: string;
}

type JsonMap = Record<string, Object | null | undefined>;

function asJsonMap(v: Object | null | undefined): JsonMap | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) {
    return null;
  }
  return v as JsonMap;
}

function parseErrorPayload(bodyText: string, status: number): QCloudBridgeError {
  let msg = `HTTP ${status}`;
  let code = '';
  try {
    const parsed = JSON.parse(bodyText || '{}') as RawBridgeErrorJson;
    if (typeof parsed.code === 'string' && parsed.code.trim().length > 0) {
      code = parsed.code.trim();
    } else if (typeof parsed.error === 'string' && parsed.error.trim().length > 0) {
      code = parsed.error.trim();
    }
    if (typeof parsed.detail === 'string' && parsed.detail.trim().length > 0) {
      msg = parsed.detail.trim();
    } else if (typeof parsed.message === 'string' && parsed.message.trim().length > 0) {
      msg = parsed.message.trim();
    } else if (typeof parsed.error === 'string' && parsed.error.trim().length > 0) {
      msg = parsed.error.trim();
    }
  } catch (_) {}
  return new QCloudBridgeError(msg, status, code, bodyText);
}

/**
 * Detects whether an error indicates an unauthorized / expired bridge or QID auth session (HTTP 401/403).
 */
export function isUnauthorizedAuthError(err: Object | null | undefined): boolean {
  if (!err) {
    return false;
  }
  if (err instanceof QCloudBridgeError) {
    if (err.status === 401 || err.status === 403) {
      return true;
    }
    const lowerCode = (err.errorCode || '').toLowerCase();
    if (
      lowerCode === 'unauthorized' ||
      lowerCode === 'forbidden' ||
      lowerCode === 'invalid_token' ||
      lowerCode === 'token_expired' ||
      lowerCode === 'bridge_token_invalid'
    ) {
      return true;
    }
  }
  if (typeof err === 'object') {
    const rec = err as Record<string, Object | undefined>;
    const status = Number(rec['status'] ?? rec['responseCode'] ?? 0);
    if (status === 401 || status === 403) {
      return true;
    }
  }
  const msg = (err instanceof Error ? err.message : String(err)).toLowerCase();
  return (
    msg.includes('http 401') ||
    msg.includes('http 403') ||
    msg.includes('401 unauthorized') ||
    msg.includes('403 forbidden') ||
    msg.includes('unauthorized') ||
    msg.includes('invalid_token') ||
    msg.includes('invalid bridge token') ||
    msg.includes('token expired') ||
    msg.includes('jwt expired') ||
    msg.includes('auth required')
  );
}

/**
 * Reusable authenticated qCloud bridge HTTP client powered by `@qseries/qnetworkkit`'s `QHttpPool`.
 */
export class QCloudBridgeClient {
  private readonly baseUrl: string;
  private bridgeToken: string;
  private qidBearerProvider?: () => Promise<string | null> | string | null;
  private readonly bridgeTokenHeaderName: string;
  private readonly poolName: string;
  private readonly userAgent: string;
  private readonly connectTimeoutMs: number;
  private readonly readTimeoutMs: number;
  private readonly defaultRetry?: QRetryConfig;

  constructor(config: QCloudBridgeClientConfig) {
    const normalized = normalizeEndpointOrigin(config.baseUrl);
    if (!normalized) {
      throw new Error(`Invalid qCloud bridge baseUrl: ${config.baseUrl}`);
    }
    this.baseUrl = normalized;
    this.bridgeToken = (config.bridgeToken || '').trim();
    this.qidBearerProvider = config.qidBearerProvider;
    this.bridgeTokenHeaderName = (config.bridgeTokenHeaderName || 'X-Bridge-Token').trim() || 'X-Bridge-Token';
    this.poolName = (config.poolName || 'qcloud_bridge').trim() || 'qcloud_bridge';
    this.userAgent = (config.userAgent || '').trim();
    this.connectTimeoutMs = config.connectTimeoutMs ?? 8000;
    this.readTimeoutMs = config.readTimeoutMs ?? 20000;
    this.defaultRetry = config.retry;
  }

  getBaseUrl(): string {
    return this.baseUrl;
  }

  setBridgeToken(token: string): void {
    this.bridgeToken = (token || '').trim();
  }

  setQidBearerProvider(provider?: () => Promise<string | null> | string | null): void {
    this.qidBearerProvider = provider;
  }

  resolvePathUrl(path: string): string {
    const clean = (path || '').trim();
    if (!clean) {
      return this.baseUrl;
    }
    if (clean.startsWith('/')) {
      return `${this.baseUrl}${clean}`;
    }
    return `${this.baseUrl}/${clean}`;
  }

  private async buildHeaders(
    options?: QCloudBridgeRequestOptions,
    hasJsonBody: boolean = false
  ): Promise<Record<string, string>> {
    const headers: Record<string, string> = {
      'Accept': 'application/json',
    };
    if (hasJsonBody) {
      headers['Content-Type'] = 'application/json';
    }
    if (this.userAgent.length > 0) {
      headers['User-Agent'] = this.userAgent;
    }

    let qidBearer = '';
    if (options && typeof options.qidBearerOverride === 'string') {
      qidBearer = options.qidBearerOverride.trim();
    } else if (this.qidBearerProvider) {
      try {
        const provided = await this.qidBearerProvider();
        qidBearer = provided ? provided.trim() : '';
      } catch (_) {
        qidBearer = '';
      }
    }

    const effectiveBridgeToken = options && typeof options.bridgeTokenOverride === 'string'
      ? options.bridgeTokenOverride.trim()
      : this.bridgeToken;

    if (qidBearer.length > 0) {
      headers['Authorization'] = `Bearer ${qidBearer}`;
    }
    if (effectiveBridgeToken.length > 0) {
      headers[this.bridgeTokenHeaderName] = effectiveBridgeToken;
      if (qidBearer.length === 0) {
        headers['Authorization'] = `Bearer ${effectiveBridgeToken}`;
      }
    }

    if (options && options.headers) {
      const keys = Object.keys(options.headers);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = options.headers[k];
        if (k && v !== undefined && v !== null) {
          headers[k] = v;
        }
      }
    }
    return headers;
  }

  async getJson<T>(path: string, options?: QCloudBridgeRequestOptions): Promise<T> {
    const headers = await this.buildHeaders(options, false);
    const resp = await QHttpPool.requestText(this.resolvePathUrl(path), {
      pool: this.poolName,
      method: 'GET',
      headers: headers,
      connectTimeoutMs: options?.connectTimeoutMs ?? this.connectTimeoutMs,
      readTimeoutMs: options?.readTimeoutMs ?? this.readTimeoutMs,
      retry: options?.retry ?? this.defaultRetry,
    });
    if (resp.status < 200 || resp.status >= 300) {
      throw parseErrorPayload(resp.body, resp.status);
    }
    try {
      return JSON.parse(resp.body.length > 0 ? resp.body : '{}') as T;
    } catch (_) {
      throw new QCloudBridgeError(`Bridge returned non-JSON response (HTTP ${resp.status})`, resp.status, 'invalid_json', resp.body);
    }
  }

  async postJson<T>(
    path: string,
    payload?: Object | null,
    options?: QCloudBridgeRequestOptions
  ): Promise<T> {
    const hasBody = payload !== undefined && payload !== null;
    const headers = await this.buildHeaders(options, hasBody);
    const resp = await QHttpPool.requestText(this.resolvePathUrl(path), {
      pool: this.poolName,
      method: 'POST',
      headers: headers,
      body: hasBody ? JSON.stringify(payload) : undefined,
      connectTimeoutMs: options?.connectTimeoutMs ?? this.connectTimeoutMs,
      readTimeoutMs: options?.readTimeoutMs ?? this.readTimeoutMs,
      retry: options?.retry ?? this.defaultRetry,
    });
    if (resp.status < 200 || resp.status >= 300) {
      throw parseErrorPayload(resp.body, resp.status);
    }
    try {
      return JSON.parse(resp.body.length > 0 ? resp.body : '{}') as T;
    } catch (_) {
      throw new QCloudBridgeError(`Bridge returned non-JSON response (HTTP ${resp.status})`, resp.status, 'invalid_json', resp.body);
    }
  }

  async checkHealth(
    healthPath: string = '/health',
    options?: QCloudBridgeRequestOptions
  ): Promise<QCloudHealthResult> {
    const startMs = Date.now();
    try {
      const headers = await this.buildHeaders(options, false);
      const resp = await QHttpPool.requestText(this.resolvePathUrl(healthPath), {
        pool: this.poolName,
        method: 'GET',
        headers: headers,
        connectTimeoutMs: options?.connectTimeoutMs ?? 5000,
        readTimeoutMs: options?.readTimeoutMs ?? 8000,
      });
      const latencyMs = Math.max(0, Date.now() - startMs);
      let rawMap: Record<string, Object> = {};
      let parsedObj: JsonMap | null = null;
      try {
        parsedObj = asJsonMap(JSON.parse(resp.body || '{}') as Object);
        if (parsedObj) {
          rawMap = parsedObj as Record<string, Object>;
        }
      } catch (_) {}

      const version = parsedObj
        ? String(parsedObj['version'] ?? parsedObj['server_version'] ?? parsedObj['app_version'] ?? '').trim()
        : '';
      const service = parsedObj
        ? String(parsedObj['service'] ?? parsedObj['name'] ?? '').trim()
        : '';
      const bodyOk = parsedObj && typeof parsedObj['ok'] === 'boolean' ? Boolean(parsedObj['ok']) : true;

      if (resp.status >= 200 && resp.status < 300 && bodyOk) {
        return {
          ok: true,
          status: resp.status,
          version: version,
          service: service,
          latencyMs: latencyMs,
          raw: rawMap,
          error: '',
        };
      }
      const errObj = parseErrorPayload(resp.body, resp.status);
      return {
        ok: false,
        status: resp.status,
        version: version,
        service: service,
        latencyMs: latencyMs,
        raw: rawMap,
        error: errObj.message,
      };
    } catch (err) {
      return {
        ok: false,
        status: 0,
        version: '',
        service: '',
        latencyMs: Math.max(0, Date.now() - startMs),
        raw: {},
        error: err instanceof Error ? err.message : String(err),
      };
    }
  }

  async fetchVersion(
    versionPath: string = '/health',
    options?: QCloudBridgeRequestOptions
  ): Promise<string> {
    const health = await this.checkHealth(versionPath, options);
    return health.version;
  }
}
