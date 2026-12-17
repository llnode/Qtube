import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { buffer } from '@kit.ArkTS';
import { WEB_CLIENT_VERSION, WEB_UA, YT_ORIGIN } from './LocalApiHelpers';

const VISITOR_DATA_TTL_MS = 25 * 60 * 1000;

export function isSignedInYouTubeCookie(cookie: string): boolean {
  return /(?:^|;\s*)(?:SAPISID|__Secure-3PAPISID|SID)=/.test(cookie || '');
}

export function extractYouTubeCookieValue(cookie: string, name: string): string {
  const parts = (cookie || '').split(';');
  for (let i = 0; i < parts.length; i++) {
    const pair = parts[i].trim();
    const eq = pair.indexOf('=');
    if (eq <= 0) continue;
    if (pair.slice(0, eq).trim() === name) {
      return pair.slice(eq + 1).trim();
    }
  }
  return '';
}

async function sha1Hex(input: string): Promise<string> {
  try {
    const md = cryptoFramework.createMd('SHA1');
    const blob: cryptoFramework.DataBlob = {
      data: new Uint8Array(buffer.from(input, 'utf-8').buffer)
    };
    await md.update(blob);
    const digest = await md.digest();
    const bytes = digest.data;
    const hexChars = '0123456789abcdef';
    let out = '';
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      out += hexChars.charAt((b >> 4) & 0x0f) + hexChars.charAt(b & 0x0f);
    }
    return out;
  } catch (_) {
    return '';
  }
}

export async function buildYouTubeSapisidAuthHeader(cookieHeader: string, origin: string = YT_ORIGIN): Promise<string> {
  const sapisid = extractYouTubeCookieValue(cookieHeader, 'SAPISID');
  const p1 = extractYouTubeCookieValue(cookieHeader, '__Secure-1PAPISID');
  const p3 = extractYouTubeCookieValue(cookieHeader, '__Secure-3PAPISID');
  if (!sapisid && !p1 && !p3) {
    return '';
  }
  const ts = Math.floor(Date.now() / 1000).toString();
  const parts: string[] = [];
  const mainKey = sapisid || p3;
  if (mainKey) {
    const h = await sha1Hex(ts + ' ' + mainKey + ' ' + origin);
    if (h) parts.push('SAPISIDHASH ' + ts + '_' + h);
  }
  if (p1) {
    const h1 = await sha1Hex(ts + ' ' + p1 + ' ' + origin);
    if (h1) parts.push('SAPISID1PHASH ' + ts + '_' + h1);
  }
  if (p3) {
    const h3 = await sha1Hex(ts + ' ' + p3 + ' ' + origin);
    if (h3) parts.push('SAPISID3PHASH ' + ts + '_' + h3);
  }
  return parts.join(' ');
}

export class LocalYouTubeVisitor {
  private static visitorData: string = '';
  private static visitorDataAt: number = 0;
  private static inFlight?: Promise<string>;

  static clear(): void {
    LocalYouTubeVisitor.visitorData = '';
    LocalYouTubeVisitor.visitorDataAt = 0;
  }

  static peek(): string {
    if (LocalYouTubeVisitor.visitorData && (Date.now() - LocalYouTubeVisitor.visitorDataAt < VISITOR_DATA_TTL_MS)) {
      return LocalYouTubeVisitor.visitorData;
    }
    return '';
  }

  static update(vd: string): void {
    const clean = (vd || '').trim();
    if (clean) {
      LocalYouTubeVisitor.visitorData = clean;
      LocalYouTubeVisitor.visitorDataAt = Date.now();
    }
  }

  /**
   * Matches `bridge/src/fastTvSolver.mjs#_ensureVisitorData`:
   * tries `/sw.js_data` first, then falls back to `POST /youtubei/v1/visitor_id?prettyPrint=false`.
   */
  static async ensure(forceRefresh: boolean = false): Promise<string> {
    if (!forceRefresh && LocalYouTubeVisitor.visitorData &&
      (Date.now() - LocalYouTubeVisitor.visitorDataAt < VISITOR_DATA_TTL_MS)) {
      return LocalYouTubeVisitor.visitorData;
    }
    if (LocalYouTubeVisitor.inFlight && !forceRefresh) {
      return await LocalYouTubeVisitor.inFlight;
    }
    const task = (async (): Promise<string> => {
      const client = http.createHttp();
      try {
        try {
          const resp = await client.request(YT_ORIGIN + '/sw.js_data', {
            method: http.RequestMethod.GET,
            header: { 'User-Agent': WEB_UA },
            expectDataType: http.HttpDataType.STRING,
            usingCache: false,
            connectTimeout: 5000,
            readTimeout: 6000
          });
          if (resp.responseCode === 200 && typeof resp.result === 'string') {
            const m = /"(Cg[a-zA-Z0-9_%-]{20,})"/.exec(resp.result);
            if (m && m[1]) {
              LocalYouTubeVisitor.visitorData = m[1];
              LocalYouTubeVisitor.visitorDataAt = Date.now();
              return m[1];
            }
          }
        } catch (_) {}

        try {
          const headers: Record<string, string> = {};
          headers['Content-Type'] = 'application/json';
          headers['User-Agent'] = WEB_UA;
          headers['X-YouTube-Client-Name'] = '1';
          headers['X-YouTube-Client-Version'] = WEB_CLIENT_VERSION;
          const clientObj: Record<string, Object> = {};
          clientObj['clientName'] = 'WEB';
          clientObj['clientVersion'] = WEB_CLIENT_VERSION;
          clientObj['hl'] = 'en';
          clientObj['gl'] = 'US';
          const ctxObj: Record<string, Object> = {};
          ctxObj['client'] = clientObj;
          const payloadObj: Record<string, Object> = {};
          payloadObj['context'] = ctxObj;
          const payload = JSON.stringify(payloadObj);
          const resp2 = await client.request(YT_ORIGIN + '/youtubei/v1/visitor_id?prettyPrint=false', {
            method: http.RequestMethod.POST,
            header: headers,
            extraData: payload,
            expectDataType: http.HttpDataType.STRING,
            usingCache: false,
            connectTimeout: 5000,
            readTimeout: 6000
          });
          if (resp2.responseCode === 200 && typeof resp2.result === 'string') {
            const parsed = JSON.parse(resp2.result) as Record<string, Object | null | undefined>;
            const rc = parsed['responseContext'] as Record<string, Object | null | undefined> | undefined;
            const vd = typeof rc?.['visitorData'] === 'string' ? (rc['visitorData'] as string).trim() : '';
            if (vd) {
              LocalYouTubeVisitor.visitorData = vd;
              LocalYouTubeVisitor.visitorDataAt = Date.now();
              return vd;
            }
          }
        } catch (_) {}
      } finally {
        client.destroy();
      }
      return LocalYouTubeVisitor.visitorData;
    })();
    LocalYouTubeVisitor.inFlight = task;
    try {
      return await task;
    } finally {
      if (LocalYouTubeVisitor.inFlight === task) {
        LocalYouTubeVisitor.inFlight = undefined;
      }
    }
  }
}
