// @qseries/qtranslatekit — Bing Translator session bootstrapper & cache via QHttpPool.
// Enforces manual redirect validation (`autoRedirect: false`) with strict `*.bing.com` host checks,
// preserves multi-valued `Set-Cookie` arrays (`resp.setCookies`), and guards session invalidation
// with `expected` session identity + monotonic `sessionEpoch` to prevent stale 401 clobbering.

import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  getHeaderCaseInsensitive,
  QHttpPool,
  QHttpProxyConfigurer,
  resolveRedirectUrl
} from '@qseries/qnetworkkit';
import {
  extractBingCookieHeader,
  isBingHostUrl,
  normalizeBingOrigin,
  parseBingSessionHtml
} from './QTranslatePolicy';
import { QBingSession } from './QTranslateTypes';

const DOMAIN: number = 0xD040;
const TAG: string = 'QBingSession';
const BING_TRANSLATOR_PAGE_URL: string = 'https://www.bing.com/translator';
export const BING_DESKTOP_USER_AGENT: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36';

export class QBingSessionManager {
  private session: QBingSession | null = null;
  private reqSeq: number = 0;
  private sessionEpoch: number = 0;
  private inFlight: Promise<QBingSession | null> | null = null;
  private readonly defaultPoolName: string;
  private readonly nowFn: () => number;
  private httpProxyConfigurer?: QHttpProxyConfigurer;

  constructor(poolName: string = 'qtranslate', clock?: () => number, applyHttpProxy?: QHttpProxyConfigurer) {
    this.defaultPoolName = (poolName || 'qtranslate').trim() || 'qtranslate';
    this.nowFn = clock || ((): number => Date.now());
    this.httpProxyConfigurer = applyHttpProxy;
  }

  setHttpProxyConfigurer(configurer?: QHttpProxyConfigurer): void {
    this.httpProxyConfigurer = configurer;
  }

  getSessionEpoch(): number {
    return this.sessionEpoch;
  }

  getCachedSession(): QBingSession | null {
    if (this.session && this.nowFn() < this.session.expiresAtMs) {
      return this.session;
    }
    return null;
  }

  /**
   * Invalidates the cached Bing session. When `expected` is provided, invalidation is a no-op
   * if a newer session has already replaced `expected` (preventing stale 401s from clobbering
   * freshly bootstrapped sessions).
   */
  invalidate(expected?: QBingSession): void {
    if (expected !== undefined && this.session !== expected) {
      return;
    }
    this.session = null;
    this.reqSeq = 0;
    this.sessionEpoch += 1;
  }

  nextRequestSeq(): number {
    this.reqSeq = this.reqSeq >= 999 ? 1 : this.reqSeq + 1;
    return this.reqSeq;
  }

  updateCookies(expected: QBingSession | null, setCookies: string[] | string): void {
    if (this.session === null) {
      return;
    }
    if (expected !== null && this.session !== expected) {
      return;
    }
    if (Array.isArray(setCookies) && setCookies.length === 0) {
      return;
    }
    if (typeof setCookies === 'string' && setCookies.length === 0) {
      return;
    }
    this.session.cookieHeader = extractBingCookieHeader(this.session.cookieHeader, setCookies);
  }

  async getSession(
    forceFresh: boolean = false,
    poolName?: string,
    connectTimeoutMs: number = 8000,
    readTimeoutMs: number = 10000,
    applyHttpProxy?: QHttpProxyConfigurer
  ): Promise<QBingSession | null> {
    if (!forceFresh) {
      const cached = this.getCachedSession();
      if (cached !== null) {
        return cached;
      }
      if (this.inFlight !== null) {
        return await this.inFlight;
      }
    } else {
      this.invalidate();
    }

    const pool = (poolName || this.defaultPoolName).trim() || this.defaultPoolName;
    const startEpoch = this.sessionEpoch;
    const effectiveProxy = applyHttpProxy ?? this.httpProxyConfigurer;
    const task = this.fetchFreshSession(pool, connectTimeoutMs, readTimeoutMs, startEpoch, effectiveProxy);
    this.inFlight = task;
    try {
      return await task;
    } finally {
      if (this.inFlight === task) {
        this.inFlight = null;
      }
    }
  }

  private async fetchFreshSession(
    pool: string,
    connectTimeoutMs: number,
    readTimeoutMs: number,
    startEpoch: number,
    applyHttpProxy?: QHttpProxyConfigurer
  ): Promise<QBingSession | null> {
    let currentUrl = BING_TRANSLATOR_PAGE_URL;
    let cookieHeader = '';

    for (let hop = 0; hop < 3; hop++) {
      try {
        const reqHeaders: Record<string, string> = {
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9',
          'User-Agent': BING_DESKTOP_USER_AGENT
        };
        if (cookieHeader.length > 0) {
          reqHeaders['Cookie'] = cookieHeader;
        }
        const resp = await QHttpPool.requestText(currentUrl, {
          pool: pool,
          method: 'GET',
          headers: reqHeaders,
          autoRedirect: false,
          connectTimeoutMs: connectTimeoutMs,
          readTimeoutMs: readTimeoutMs,
          applyHttpProxy: applyHttpProxy
        });
        if (resp.setCookies && resp.setCookies.length > 0) {
          cookieHeader = extractBingCookieHeader(cookieHeader, resp.setCookies);
        }

        if (resp.status >= 300 && resp.status < 400) {
          const loc = getHeaderCaseInsensitive(resp.headers, 'location');
          if (loc.length > 0) {
            const nextUrl = resolveRedirectUrl(currentUrl, loc);
            if (nextUrl.length > 0 && isBingHostUrl(nextUrl)) {
              currentUrl = nextUrl;
              continue;
            }
          }
          hilog.warn(DOMAIN, TAG, 'Bing session redirect rejected status=%{public}d hop=%{public}d', resp.status, hop);
          return null;
        }

        if (resp.status >= 200 && resp.status < 300 && resp.body.length >= 200) {
          const finalUrl = (resp.effectiveUrl && isBingHostUrl(resp.effectiveUrl))
            ? resp.effectiveUrl
            : currentUrl;
          if (!isBingHostUrl(finalUrl)) {
            hilog.warn(DOMAIN, TAG, 'Bing session final URL outside bing.com');
            return null;
          }
          const origin = normalizeBingOrigin(finalUrl);
          const parsed = parseBingSessionHtml(resp.body, origin, this.nowFn(), cookieHeader);
          if (parsed !== null) {
            // Only publish if no newer invalidation/refresh overtook this fetch
            if (startEpoch === this.sessionEpoch) {
              this.session = parsed;
              this.reqSeq = 0;
              this.sessionEpoch += 1;
            }
            return parsed;
          }
          hilog.warn(DOMAIN, TAG, 'Bing page missing IG/AbusePreventionHelper tokens len=%{public}d', resp.body.length);
          return null;
        }
        hilog.warn(DOMAIN, TAG, 'Bing session HTTP %{public}d bodyLen=%{public}d transport=%{public}s',
          resp.status, resp.body.length, resp.transport);
        return null;
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'Bing session fetch error hop=%{public}d: %{public}s',
          hop, err instanceof Error ? err.message : String(err));
        return null;
      }
    }
    return null;
  }
}
