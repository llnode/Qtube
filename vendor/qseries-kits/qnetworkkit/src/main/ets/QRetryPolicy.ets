// @qseries/qnetworkkit — Retry, Backoff, Retry-After & Race-Safe Cooldown State Machine.
// Pure TypeScript (zero HarmonyOS runtime imports) for direct Node.js unit testing.

export interface QRetryConfig {
  maxAttempts?: number;
  baseDelayMs?: number;
  maxDelayMs?: number;
  maxRetryAfterMs?: number;
  jitterRatio?: number;
  retryOnStatuses?: number[];
  /** Explicit opt-in to retry non-idempotent methods like POST/PATCH (default false). */
  retryNonIdempotent?: boolean;
}

export type QCooldownReason = 'none' | 'rate_limit' | 'quota' | 'timeout';

export interface QCooldownEntry {
  cooldownUntilMs: number;
  recordedAtMs: number;
  consecutiveRateLimits: number;
  quotaExhausted: boolean;
  lastReason: QCooldownReason;
}

export interface QCooldownPolicy {
  rateLimitBaseMs?: number;
  rateLimitMaxMs?: number;
  quotaCooldownMs?: number;
  timeoutCooldownMs?: number;
}

export const QNET_DEFAULT_RETRY_STATUSES: number[] = [408, 425, 429, 500, 502, 503, 504];

export function isIdempotentHttpMethod(method: string): boolean {
  const upper = (method || 'GET').toUpperCase();
  return upper === 'GET' || upper === 'HEAD' || upper === 'OPTIONS' || upper === 'PUT' || upper === 'DELETE';
}

export function isRetryableHttpStatus(status: number, allowed?: number[]): boolean {
  const list = allowed && allowed.length > 0 ? allowed : QNET_DEFAULT_RETRY_STATUSES;
  for (let i = 0; i < list.length; i++) {
    if (list[i] === status) {
      return true;
    }
  }
  return false;
}

/**
 * Parses an HTTP `Retry-After` header (either integer delay seconds or RFC 7231 HTTP-date)
 * into milliseconds clamped to `[0, maxMs]`.
 */
export function parseRetryAfterMs(
  headerValue: string,
  nowMs: number = Date.now(),
  maxMs: number = 10 * 60 * 1000
): number {
  const clean = (headerValue || '').trim();
  if (!clean) {
    return 0;
  }
  if (/^\d+$/.test(clean)) {
    const secs = Number.parseInt(clean, 10);
    if (!Number.isFinite(secs) || secs <= 0) {
      return 0;
    }
    return Math.min(maxMs, secs * 1000);
  }
  const parsedDate = Date.parse(clean);
  if (Number.isFinite(parsedDate)) {
    const delta = parsedDate - nowMs;
    if (delta > 0) {
      return Math.min(maxMs, Math.round(delta));
    }
  }
  return 0;
}

/**
 * Computes exponential backoff with optional symmetric jitter, honoring server `retryAfterMs`
 * strictly bounded by `config.maxRetryAfterMs ?? config.maxDelayMs`.
 */
export function computeBackoffDelayMs(
  attemptIndex: number,
  config?: QRetryConfig,
  retryAfterMs: number = 0,
  randomSample: number = Math.random()
): number {
  const base = Math.max(50, config?.baseDelayMs ?? 400);
  const cap = Math.max(base, config?.maxDelayMs ?? 15000);
  const retryAfterCap = Math.max(cap, config?.maxRetryAfterMs ?? cap);
  const jitter = Math.max(0, Math.min(0.5, config?.jitterRatio ?? 0.2));
  const safeAttempt = Math.max(0, Math.min(12, Math.floor(attemptIndex)));
  const rawExp = Math.min(cap, base * Math.pow(2, safeAttempt));
  const clampedRand = Number.isFinite(randomSample) ? Math.max(0, Math.min(1, randomSample)) : 0.5;
  const factor = 1 - jitter + (clampedRand * 2 * jitter);
  const jittered = Math.round(Math.min(cap, rawExp * factor));
  if (retryAfterMs > 0) {
    const clampedRetryAfter = Math.min(retryAfterCap, Math.round(retryAfterMs));
    return Math.max(jittered, clampedRetryAfter);
  }
  return jittered;
}

export function isTimeoutErrorMessage(message: string): boolean {
  const lower = (message || '').toLowerCase();
  return lower.includes('timeout') ||
    lower.includes('timed out') ||
    lower.includes('1007900028') ||
    lower.includes('2300028') ||
    lower.includes('etimedout');
}

/**
 * Reusable per-key cooldown state machine for rate limits (HTTP 429), quota exhaustion,
 * and transient timeouts — with race-safe `recordedAtMs` and per-key epoch protection.
 */
export class QCooldownTracker {
  private readonly rateLimitBaseMs: number;
  private readonly rateLimitMaxMs: number;
  private readonly quotaCooldownMs: number;
  private readonly timeoutCooldownMs: number;
  private readonly states: Map<string, QCooldownEntry> = new Map();
  private epoch: number = 0;

  constructor(policy?: QCooldownPolicy) {
    this.rateLimitBaseMs = Math.max(1000, policy?.rateLimitBaseMs ?? 30 * 1000);
    this.rateLimitMaxMs = Math.max(this.rateLimitBaseMs, policy?.rateLimitMaxMs ?? 5 * 60 * 1000);
    this.quotaCooldownMs = Math.max(1000, policy?.quotaCooldownMs ?? 30 * 60 * 1000);
    this.timeoutCooldownMs = Math.max(1000, policy?.timeoutCooldownMs ?? 15 * 1000);
  }

  getEpoch(): number {
    return this.epoch;
  }

  clearAll(): void {
    this.states.clear();
    this.epoch++;
  }

  clear(key: string): void {
    this.states.delete(key);
    this.epoch++;
  }

  private getActiveEntry(key: string, nowMs: number): QCooldownEntry | undefined {
    const entry = this.states.get(key);
    if (!entry) {
      return undefined;
    }
    if (entry.cooldownUntilMs <= nowMs) {
      this.states.delete(key);
      return undefined;
    }
    return entry;
  }

  getRemainingMs(key: string, nowMs: number = Date.now()): number {
    const entry = this.getActiveEntry(key, nowMs);
    return entry ? entry.cooldownUntilMs - nowMs : 0;
  }

  isCoolingDown(key: string, nowMs: number = Date.now()): boolean {
    return this.getRemainingMs(key, nowMs) > 0;
  }

  getState(key: string, nowMs: number = Date.now()): QCooldownEntry | null {
    const existing = this.getActiveEntry(key, nowMs);
    if (!existing) {
      return null;
    }
    return {
      cooldownUntilMs: existing.cooldownUntilMs,
      recordedAtMs: existing.recordedAtMs,
      consecutiveRateLimits: existing.consecutiveRateLimits,
      quotaExhausted: existing.quotaExhausted,
      lastReason: existing.lastReason
    };
  }

  /**
   * Clears cooldown on success ONLY when the request started at or after the active cooldown
   * was recorded (or when `forceClear` is true, e.g. explicit manual probe). Prevents an older
   * concurrent request completing late from erasing a freshly recorded 429/quota cooldown.
   */
  recordSuccess(
    key: string,
    requestEpoch?: number,
    requestStartMs?: number,
    forceClear: boolean = false
  ): void {
    if (requestEpoch !== undefined && requestEpoch !== this.epoch) {
      return;
    }
    const existing = this.states.get(key);
    if (!existing) {
      return;
    }
    if (!forceClear && requestStartMs !== undefined && existing.recordedAtMs > requestStartMs) {
      return;
    }
    this.states.delete(key);
  }

  recordRateLimit(
    key: string,
    retryAfterMs: number = 0,
    nowMs: number = Date.now(),
    requestEpoch?: number
  ): number {
    if (requestEpoch !== undefined && requestEpoch !== this.epoch) {
      return 0;
    }
    const prev = this.getActiveEntry(key, nowMs);
    const nextCount = prev ? prev.consecutiveRateLimits + 1 : 1;
    const expMs = Math.min(this.rateLimitMaxMs, this.rateLimitBaseMs * Math.pow(2, Math.min(6, nextCount - 1)));
    const waitMs = Math.max(expMs, Math.min(this.rateLimitMaxMs, Math.max(0, retryAfterMs)));
    this.states.set(key, {
      cooldownUntilMs: nowMs + waitMs,
      recordedAtMs: nowMs,
      consecutiveRateLimits: nextCount,
      quotaExhausted: false,
      lastReason: 'rate_limit'
    });
    return waitMs;
  }

  recordQuotaExhausted(
    key: string,
    nowMs: number = Date.now(),
    requestEpoch?: number
  ): number {
    if (requestEpoch !== undefined && requestEpoch !== this.epoch) {
      return 0;
    }
    const prev = this.getActiveEntry(key, nowMs);
    this.states.set(key, {
      cooldownUntilMs: nowMs + this.quotaCooldownMs,
      recordedAtMs: nowMs,
      consecutiveRateLimits: prev ? prev.consecutiveRateLimits + 1 : 1,
      quotaExhausted: true,
      lastReason: 'quota'
    });
    return this.quotaCooldownMs;
  }

  recordTimeout(
    key: string,
    nowMs: number = Date.now(),
    requestEpoch?: number
  ): number {
    if (requestEpoch !== undefined && requestEpoch !== this.epoch) {
      return 0;
    }
    const prev = this.getActiveEntry(key, nowMs);
    const nextUntil = Math.max(prev ? prev.cooldownUntilMs : 0, nowMs + this.timeoutCooldownMs);
    this.states.set(key, {
      cooldownUntilMs: nextUntil,
      recordedAtMs: nowMs,
      consecutiveRateLimits: prev ? prev.consecutiveRateLimits : 0,
      quotaExhausted: prev ? prev.quotaExhausted : false,
      lastReason: 'timeout'
    });
    return nextUntil - nowMs;
  }
}
