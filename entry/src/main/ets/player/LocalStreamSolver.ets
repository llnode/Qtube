import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import * as liveSolver from 'libqtube_live_solver.so';
import { QtubeQidService } from '../qid/QtubeQidService';
import { buildYouTubeSapisidAuthHeader } from './LocalInnerTubeClient';
import { LocalMediaProxy } from './LocalMediaProxy';
import type { BridgeStreamFormat, BridgeStreamManifest } from './RemoteBridgeClient';

type JsonObj = Record<string, Object | null | undefined>;

const TAG = 'QtubeLocalStream';
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const STREAM_CACHE_TTL_MS = 25 * 60 * 1000;
const STREAM_CACHE_MAX = 48;
const CLIENT_COOLDOWN_MS = 10 * 60 * 1000;
const PLAYER_CACHE_TTL_MS = 24 * 60 * 60 * 1000;

const YT_ORIGIN = 'https://www.youtube.com';
const WEB_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
const IOS_UA = 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
const VISIONOS_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
const ANDROID_VR_UA = 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
const TV_UA = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';

interface CachedManifest {
  at: number;
  manifest: BridgeStreamManifest;
}

interface EjsPlayerState {
  version: string;
  jsPath: string;
  sts: number;
  savedAt: number;
}

interface StoredEjsDiskCache {
  version: string;
  jsPath: string;
  sts: number;
  preprocessed: string;
  savedAt: number;
}

interface SolverResponseItem {
  type?: string;
  data?: Record<string, string>;
}

interface SolverReply {
  type?: string;
  preprocessed_player?: string;
  responses?: SolverResponseItem[];
}

interface TrackProxyMeta {
  contentLength: number;
  mimeType: string;
}

interface ParsedFormatTrack {
  url: string;
  mimeType: string;
  vcodec: string;
  acodec: string;
  width: number;
  height: number;
  fps: number;
  bitrate: number;
  isVideo: boolean;
  isAudio: boolean;
  isMuxed: boolean;
}

interface SolverClientDef {
  name: string;
  clientId: string;
  clientVersion: string;
  userAgent: string;
  useCookie: boolean;
  needsEjs: boolean;
  sendWebOrigin: boolean;
}

const CLIENT_WEB_CREATOR: SolverClientDef = {
  name: 'WEB_CREATOR',
  clientId: '62',
  clientVersion: '1.20250401.01.00',
  userAgent: WEB_UA,
  useCookie: true,
  needsEjs: true,
  sendWebOrigin: true
};

const FALLBACK_CLIENTS: SolverClientDef[] = [
  { name: 'VISIONOS', clientId: '101', clientVersion: '1.02', userAgent: VISIONOS_UA, useCookie: false, needsEjs: false, sendWebOrigin: false },
  { name: 'TVHTML5', clientId: '7', clientVersion: '5.20260707', userAgent: TV_UA, useCookie: true, needsEjs: true, sendWebOrigin: false },
  { name: 'ANDROID_VR', clientId: '28', clientVersion: '1.65.10', userAgent: ANDROID_VR_UA, useCookie: false, needsEjs: false, sendWebOrigin: false },
  { name: 'IOS', clientId: '5', clientVersion: '21.26.4', userAgent: IOS_UA, useCookie: false, needsEjs: false, sendWebOrigin: false }
];

function asObj(v: Object | null | undefined): JsonObj | undefined {
  if (v && typeof v === 'object' && !Array.isArray(v)) {
    return v as JsonObj;
  }
  return undefined;
}

function asArr(v: Object | null | undefined): Object[] {
  return Array.isArray(v) ? (v as Object[]) : [];
}

function asStr(v: Object | null | undefined): string {
  return typeof v === 'string' ? v : '';
}

function asNum(v: Object | null | undefined): number {
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  if (typeof v === 'string' && v.trim()) {
    const n = Number(v);
    if (Number.isFinite(n)) return n;
  }
  return 0;
}

function asBool(v: Object | null | undefined): boolean {
  return v === true;
}

function isSignedInCookie(cookie: string): boolean {
  return Boolean(cookie && /(?:SAPISID|__Secure-3PAPISID|SID)=/.test(cookie));
}

function parseCodecs(mimeType: string): string {
  const m = /codecs="([^"]+)"/i.exec(mimeType || '');
  return m ? m[1] : '';
}

function isDirectPlayableUrl(url: string): boolean {
  const u = (url || '').trim();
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

function extractNChallenge(rawUrl: string): string {
  const m = /[/?&]n[/=]([^/?&#]+)/.exec(rawUrl || '');
  if (!m || !m[1]) return '';
  try {
    return decodeURIComponent(m[1]);
  } catch (_) {
    return m[1];
  }
}

function replaceNChallenge(rawUrl: string, solved: string): string {
  if (!rawUrl || !solved) return rawUrl;
  return rawUrl.replace(/([/?&]n[/=])[^/?&#]+/, '$1' + encodeURIComponent(solved));
}

function parseSignatureCipher(cipher: string): Record<string, string> {
  const out: Record<string, string> = {};
  const parts = (cipher || '').split('&');
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq <= 0) continue;
    const k = parts[i].slice(0, eq);
    const v = parts[i].slice(eq + 1);
    try {
      out[k] = decodeURIComponent(v.replace(/\+/g, ' '));
    } catch (_) {
      out[k] = v;
    }
  }
  return out;
}

function parseTrack(raw: Object | null | undefined, muxedHint: boolean): ParsedFormatTrack | undefined {
  const o = asObj(raw);
  if (!o) return undefined;
  const url = asStr(o['url']).trim();
  if (!isDirectPlayableUrl(url)) return undefined;
  const mimeType = asStr(o['mimeType']);
  const codecs = parseCodecs(mimeType);
  const lowMime = mimeType.toLowerCase();
  const isVideo = lowMime.startsWith('video/');
  const isAudio = lowMime.startsWith('audio/');
  if (!isVideo && !isAudio) return undefined;

  let vcodec = '';
  let acodec = '';
  if (muxedHint && isVideo) {
    const parts = codecs.split(',');
    vcodec = (parts[0] || '').trim();
    acodec = (parts[1] || '').trim();
  } else if (isVideo) {
    vcodec = codecs.trim();
  } else {
    acodec = codecs.trim();
  }

  return {
    url,
    mimeType,
    vcodec,
    acodec,
    width: asNum(o['width']),
    height: asNum(o['height']),
    fps: asNum(o['fps']) || 30,
    bitrate: asNum(o['bitrate']),
    isVideo,
    isAudio,
    isMuxed: muxedHint && isVideo && Boolean(acodec || asStr(o['audioQuality']))
  };
}

function scoreVideoCodec(vcodec: string, mimeType: string): number {
  const vc = (vcodec || '').toLowerCase();
  const mt = (mimeType || '').toLowerCase();
  // Prefer H.264/AVC MP4 for universal hardware decoding on HarmonyOS devices
  if (vc.includes('avc1') || vc.includes('h264')) return 40;
  if (vc.includes('hev1') || vc.includes('hvc1')) return 32;
  if (mt.startsWith('video/mp4')) return 25;
  if (vc.includes('vp9') || vc.includes('vp09')) return 20;
  if (vc.includes('av01')) return 12;
  return 10;
}

function scoreAudioTrack(t: ParsedFormatTrack): number {
  const ac = (t.acodec || '').toLowerCase();
  const mt = (t.mimeType || '').toLowerCase();
  let score = 0;
  if (mt.startsWith('audio/mp4') || ac.includes('mp4a')) score += 100000;
  else if (ac.includes('opus')) score += 50000;
  score += Math.min(320000, t.bitrate);
  return score;
}

export class LocalStreamSolver {
  private static cache: Map<string, CachedManifest> = new Map();
  private static inFlight: Map<string, Promise<BridgeStreamManifest>> = new Map();
  private static clientCooldownUntil: Map<string, number> = new Map();
  private static cacheDir: string = '';
  private static ejsState: EjsPlayerState | undefined = undefined;
  private static ejsInitPromise: Promise<EjsPlayerState | undefined> | undefined = undefined;
  private static visitorData: string = '';
  private static visitorDataAt: number = 0;

  private static async ensureVisitorData(forceRefresh: boolean = false): Promise<string> {
    if (!forceRefresh && LocalStreamSolver.visitorData && (Date.now() - LocalStreamSolver.visitorDataAt < 25 * 60 * 1000)) {
      return LocalStreamSolver.visitorData;
    }
    const client = http.createHttp();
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
          LocalStreamSolver.visitorData = m[1];
          LocalStreamSolver.visitorDataAt = Date.now();
          return m[1];
        }
      }
    } catch (_) {
    } finally {
      client.destroy();
    }
    return LocalStreamSolver.visitorData;
  }

  static initCacheDir(dir: string): void {
    if (dir) {
      LocalStreamSolver.cacheDir = dir;
    }
  }

  static prewarmInBackground(): void {
    const cookie = QtubeQidService.readLocalYouTubeCookies();
    if (!isSignedInCookie(cookie)) {
      return;
    }
    LocalStreamSolver.ensureEjsReady(false).catch(() => {});
  }

  static clearCaches(): void {
    LocalStreamSolver.cache.clear();
    LocalStreamSolver.clientCooldownUntil.clear();
    LocalMediaProxy.clearCache();
  }

  static getCachedManifest(videoId: string, maxHeight: number = 1080): BridgeStreamManifest | undefined {
    const key = videoId + '@' + Math.max(360, Math.min(2160, Math.round(maxHeight || 1080))).toString();
    const hit = LocalStreamSolver.cache.get(key);
    if (!hit) return undefined;
    if (Date.now() - hit.at >= STREAM_CACHE_TTL_MS) {
      LocalStreamSolver.cache.delete(key);
      return undefined;
    }
    return hit.manifest;
  }

  private static putCache(key: string, manifest: BridgeStreamManifest): void {
    if (LocalStreamSolver.cache.has(key)) {
      LocalStreamSolver.cache.delete(key);
    }
    const entry: CachedManifest = { at: Date.now(), manifest };
    LocalStreamSolver.cache.set(key, entry);
    while (LocalStreamSolver.cache.size > STREAM_CACHE_MAX) {
      const oldest = LocalStreamSolver.cache.keys().next().value as string | undefined;
      if (oldest === undefined) break;
      LocalStreamSolver.cache.delete(oldest);
    }
  }

  private static isClientCooledDown(name: string): boolean {
    const until = LocalStreamSolver.clientCooldownUntil.get(name) ?? 0;
    return Date.now() < until;
  }

  private static coolDownClient(name: string, reason: string): void {
    LocalStreamSolver.clientCooldownUntil.set(name, Date.now() + CLIENT_COOLDOWN_MS);
    hilog.warn(0, TAG, 'Cooldown client=%{public}s reason=%{public}s', name, reason);
  }

  private static ejsCacheFilePath(): string {
    return LocalStreamSolver.cacheDir ? (LocalStreamSolver.cacheDir + '/yt_ejs_player_v2.json') : '';
  }

  private static async discoverTvPlayerPath(client: http.HttpRequest): Promise<string> {
    try {
      const tvHdrs: Record<string, string> = {};
      tvHdrs['User-Agent'] = TV_UA;
      tvHdrs['Accept-Language'] = 'en-US,en;q=0.9';
      const tvResp = await client.request(YT_ORIGIN + '/tv', {
        method: http.RequestMethod.GET,
        header: tvHdrs,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 6000,
        readTimeout: 8000
      });
      if (tvResp.responseCode === 200 && typeof tvResp.result === 'string') {
        const m = /(\/s\/player\/[0-9a-f]{8}\/[^"'<> ]*tv-player[^"'<> ]*\.js)/.exec(tvResp.result) ??
          /(\/s\/player\/[0-9a-f]{8}\/[^"'<> ]+\.js)/.exec(tvResp.result);
        if (m && m[1]) {
          return m[1];
        }
      }
    } catch (_) {}
    try {
      const apiHdrs: Record<string, string> = {};
      apiHdrs['User-Agent'] = WEB_UA;
      const apiResp = await client.request(YT_ORIGIN + '/iframe_api', {
        method: http.RequestMethod.GET,
        header: apiHdrs,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 6000,
        readTimeout: 8000
      });
      if (apiResp.responseCode === 200 && typeof apiResp.result === 'string') {
        const m2 = /\/s\/player\/([0-9a-f]{8})\//.exec(apiResp.result) ??
          /([0-9a-f]{8})\/www-widgetapi/.exec(apiResp.result);
        if (m2 && m2[1]) {
          return '/s/player/' + m2[1] + '/tv-player-ias.vflset/tv-player-ias.js';
        }
      }
    } catch (_) {}
    return '';
  }

  private static async ensureEjsReady(forceRefresh: boolean = false): Promise<EjsPlayerState | undefined> {
    if (!forceRefresh && LocalStreamSolver.ejsState && Date.now() - LocalStreamSolver.ejsState.savedAt < PLAYER_CACHE_TTL_MS) {
      return LocalStreamSolver.ejsState;
    }
    if (LocalStreamSolver.ejsInitPromise) {
      return await LocalStreamSolver.ejsInitPromise;
    }
    const task = (async (): Promise<EjsPlayerState | undefined> => {
      const t0 = Date.now();
      const diskPath = LocalStreamSolver.ejsCacheFilePath();
      if (!forceRefresh && diskPath) {
        try {
          const raw = fs.readTextSync(diskPath);
          const parsed = JSON.parse(raw) as StoredEjsDiskCache;
          if (parsed && parsed.version && parsed.preprocessed && Date.now() - parsed.savedAt < PLAYER_CACHE_TTL_MS) {
            const prep = await liveSolver.preparePlayer(parsed.version, parsed.preprocessed);
            if (prep.prepared) {
              const st: EjsPlayerState = {
                version: parsed.version,
                jsPath: parsed.jsPath,
                sts: parsed.sts,
                savedAt: parsed.savedAt
              };
              LocalStreamSolver.ejsState = st;
              hilog.warn(0, TAG, 'EJS loaded cached player %{public}s sts=%{public}d in %{public}dms',
                st.version, st.sts, Date.now() - t0);
              return st;
            }
          }
        } catch (_) {}
      }

      const client = http.createHttp();
      try {
        const jsPath = await LocalStreamSolver.discoverTvPlayerPath(client);
        const verMatch = /\/s\/player\/([0-9a-f]{8})\//.exec(jsPath);
        if (!jsPath || !verMatch || !verMatch[1]) {
          return undefined;
        }
        const version = verMatch[1];
        const hdrs: Record<string, string> = {};
        hdrs['User-Agent'] = TV_UA;
        hdrs['Accept-Language'] = 'en-US,en;q=0.9';
        const jsResp = await client.request(YT_ORIGIN + jsPath, {
          method: http.RequestMethod.GET,
          header: hdrs,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 6000,
          readTimeout: 10000
        });
        if (jsResp.responseCode !== 200 || typeof jsResp.result !== 'string') {
          return undefined;
        }
        const stsMatch = /signatureTimestamp:(\d+)/.exec(jsResp.result);
        const sts = stsMatch ? (Number.parseInt(stsMatch[1], 10) || 0) : 0;
        const preReply = JSON.parse(await liveSolver.preprocessPlayer(jsResp.result)) as SolverReply;
        if (preReply.type !== 'result' || !preReply.preprocessed_player) {
          return undefined;
        }
        const prep = await liveSolver.preparePlayer(version, preReply.preprocessed_player);
        if (!prep.prepared) {
          return undefined;
        }
        const now = Date.now();
        const st: EjsPlayerState = { version, jsPath, sts, savedAt: now };
        LocalStreamSolver.ejsState = st;
        if (diskPath) {
          try {
            const diskObj: StoredEjsDiskCache = {
              version,
              jsPath,
              sts,
              preprocessed: preReply.preprocessed_player,
              savedAt: now
            };
            const file = fs.openSync(diskPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
            try {
              fs.writeSync(file.fd, JSON.stringify(diskObj));
            } finally {
              fs.closeSync(file);
            }
          } catch (_) {}
        }
        hilog.warn(0, TAG, 'EJS preprocessed tv player %{public}s sts=%{public}d in %{public}dms',
          version, sts, Date.now() - t0);
        return st;
      } catch (err) {
        hilog.warn(0, TAG, 'EJS bootstrap failed: %{public}s', String((err as Error)?.message || err));
        return undefined;
      } finally {
        client.destroy();
      }
    })();

    LocalStreamSolver.ejsInitPromise = task;
    try {
      return await task;
    } finally {
      if (LocalStreamSolver.ejsInitPromise === task) {
        LocalStreamSolver.ejsInitPromise = undefined;
      }
    }
  }

  private static async decipherStreamingData(data: JsonObj, ejsState: EjsPlayerState): Promise<void> {
    const sd = asObj(data['streamingData']);
    if (!sd) return;

    const sigSet = new Set<string>();
    const nSet = new Set<string>();
    const rawHls = asStr(sd['hlsManifestUrl']).trim();
    if (rawHls) {
      const hn = extractNChallenge(rawHls);
      if (hn) nSet.add(hn);
    }

    const lists: Object[][] = [asArr(sd['adaptiveFormats']), asArr(sd['formats'])];
    for (let li = 0; li < lists.length; li++) {
      const arr = lists[li];
      for (let i = 0; i < arr.length; i++) {
        const o = asObj(arr[i]);
        if (!o) continue;
        let u = asStr(o['url']).trim();
        if (!u) {
          const sc = asStr(o['signatureCipher']).trim();
          if (sc) {
            const parsed = parseSignatureCipher(sc);
            u = parsed['url'] || '';
            if (parsed['s']) sigSet.add(parsed['s']);
          }
        }
        if (u) {
          const nc = extractNChallenge(u);
          if (nc) nSet.add(nc);
        }
      }
    }

    if (sigSet.size === 0 && nSet.size === 0) {
      return;
    }

    const sigs = Array.from(sigSet);
    const nTokens = Array.from(nSet);
    const reply = JSON.parse(await liveSolver.decodeBatch(ejsState.version, sigs, nTokens)) as SolverReply;
    const sigMap = new Map<string, string>();
    const nMap = new Map<string, string>();
    const responses = reply.responses ?? [];
    for (let i = 0; i < responses.length; i++) {
      const item = responses[i];
      if (item.type !== 'result' || !item.data) continue;
      const keys = Object.keys(item.data);
      for (let k = 0; k < keys.length; k++) {
        const key = keys[k];
        const val = item.data[key];
        if (!val || val === key || !/^[\x21-\x7e]+$/.test(val)) continue;
        if (sigSet.has(key)) sigMap.set(key, val);
        if (nSet.has(key)) nMap.set(key, val);
      }
    }

    if (rawHls) {
      const hn = extractNChallenge(rawHls);
      const solvedHlsN = hn ? (nMap.get(hn) || '') : '';
      if (solvedHlsN) {
        sd['hlsManifestUrl'] = replaceNChallenge(rawHls, solvedHlsN);
      }
    }

    for (let li = 0; li < lists.length; li++) {
      const arr = lists[li];
      for (let i = 0; i < arr.length; i++) {
        const o = asObj(arr[i]);
        if (!o) continue;
        let u = asStr(o['url']).trim();
        if (!u) {
          const sc = asStr(o['signatureCipher']).trim();
          if (sc) {
            const parsed = parseSignatureCipher(sc);
            const baseUrl = parsed['url'] || '';
            const rawSig = parsed['s'] || '';
            const sp = parsed['sp'] || 'sig';
            const solvedSig = rawSig ? (sigMap.get(rawSig) || '') : '';
            if (baseUrl && (!rawSig || solvedSig)) {
              u = rawSig
                ? (baseUrl + (baseUrl.includes('?') ? '&' : '?') + encodeURIComponent(sp) + '=' + encodeURIComponent(solvedSig))
                : baseUrl;
            }
          }
        }
        if (u) {
          const nc = extractNChallenge(u);
          const solvedN = nc ? (nMap.get(nc) || '') : '';
          if (solvedN) {
            u = replaceNChallenge(u, solvedN);
          }
          o['url'] = u;
        }
      }
    }
  }

  private static async callPlayerEndpoint(
    def: SolverClientDef,
    videoId: string,
    cookie: string,
    sts: number = 0,
    visitorData: string = ''
  ): Promise<JsonObj> {
    const clientObj: Record<string, Object> = {};
    clientObj['clientName'] = def.name;
    clientObj['clientVersion'] = def.clientVersion;
    clientObj['hl'] = 'en';
    clientObj['gl'] = 'US';
    if (!def.useCookie && visitorData) {
      clientObj['visitorData'] = visitorData;
    }
    if (def.name === 'IOS') {
      clientObj['deviceMake'] = 'Apple';
      clientObj['deviceModel'] = 'iPhone16,2';
      clientObj['osName'] = 'iPhone';
      clientObj['osVersion'] = '18.3.2.22D82';
    } else if (def.name === 'VISIONOS') {
      clientObj['deviceMake'] = 'Apple';
      clientObj['deviceModel'] = 'RealityDevice17,1';
      clientObj['osName'] = 'visionOS';
      clientObj['osVersion'] = '26.5.23O471';
    } else if (def.name === 'ANDROID_VR') {
      clientObj['deviceMake'] = 'Oculus';
      clientObj['deviceModel'] = 'Quest 3';
      clientObj['osName'] = 'Android';
      clientObj['osVersion'] = '12L';
      clientObj['androidSdkVersion'] = 32;
    }

    const ctxObj: Record<string, Object> = {};
    ctxObj['client'] = clientObj;

    const payload: Record<string, Object> = {};
    payload['context'] = ctxObj;
    payload['videoId'] = videoId;
    payload['contentCheckOk'] = true;
    payload['racyCheckOk'] = true;
    if (sts > 0 && def.needsEjs) {
      const cpc: Record<string, Object> = {};
      cpc['signatureTimestamp'] = sts;
      const pbc: Record<string, Object> = {};
      pbc['contentPlaybackContext'] = cpc;
      payload['playbackContext'] = pbc;
    }

    const headers: Record<string, string> = {};
    headers['Content-Type'] = 'application/json';
    headers['Accept'] = 'application/json';
    headers['User-Agent'] = def.userAgent;
    headers['X-YouTube-Client-Name'] = def.clientId;
    headers['X-YouTube-Client-Version'] = def.clientVersion;
    if (!def.useCookie && visitorData) {
      headers['X-Goog-Visitor-Id'] = visitorData;
    }
    if (def.useCookie && cookie) {
      headers['Origin'] = YT_ORIGIN;
      headers['Referer'] = def.name === 'TVHTML5' ? (YT_ORIGIN + '/tv') : (YT_ORIGIN + '/');
      headers['X-Origin'] = YT_ORIGIN;
      headers['Cookie'] = cookie;
      headers['X-Goog-AuthUser'] = '0';
      const auth = await buildYouTubeSapisidAuthHeader(cookie, YT_ORIGIN);
      if (auth) {
        headers['Authorization'] = auth;
      }
    }

    const client = http.createHttp();
    try {
      const resp = await client.request(YT_ORIGIN + '/youtubei/v1/player?prettyPrint=false', {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 6000,
        readTimeout: 9000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300 || typeof resp.result !== 'string') {
        throw new Error(def.name + ' HTTP ' + resp.responseCode.toString());
      }
      return JSON.parse(resp.result) as JsonObj;
    } finally {
      client.destroy();
    }
  }

  private static buildManifestFromPlayerJson(
    videoId: string,
    maxHeight: number,
    data: JsonObj
  ): BridgeStreamManifest | undefined {
    const playability = asObj(data['playabilityStatus']);
    const status = asStr(playability?.['status']).toUpperCase();
    if (status && status !== 'OK') {
      return undefined;
    }
    const sd = asObj(data['streamingData']);
    if (!sd) return undefined;

    const vd = asObj(data['videoDetails']);
    const title = asStr(vd?.['title']);
    const channel = asStr(vd?.['author']);
    const durationSec = asNum(vd?.['lengthSeconds']);
    const isLive = asBool(vd?.['isLive']) || (asBool(vd?.['isLiveContent']) && durationSec === 0);
    const rawHls = asStr(sd['hlsManifestUrl']).trim();
    const hlsUrl = isDirectPlayableUrl(rawHls) ? rawHls : '';

    const muxedTracks: ParsedFormatTrack[] = [];
    const rawMuxed = asArr(sd['formats']);
    for (let i = 0; i < rawMuxed.length; i++) {
      const t = parseTrack(rawMuxed[i], true);
      if (t) muxedTracks.push(t);
    }

    const videoTracks: ParsedFormatTrack[] = [];
    const audioTracks: ParsedFormatTrack[] = [];
    const rawAdaptive = asArr(sd['adaptiveFormats']);
    for (let i = 0; i < rawAdaptive.length; i++) {
      const t = parseTrack(rawAdaptive[i], false);
      if (!t) continue;
      if (t.isVideo) videoTracks.push(t);
      else if (t.isAudio) audioTracks.push(t);
    }

    if (isLive && hlsUrl) {
      return {
        id: videoId,
        title,
        channel,
        durationSec: 0,
        isLive: true,
        hlsUrl,
        videoUrl: '',
        audioUrl: '',
        muxedUrl: '',
        playUrl: hlsUrl,
        height: 1080,
        aspect: 16 / 9,
        formats: [],
        fromCache: false
      };
    }

    let bestAudio: ParsedFormatTrack | undefined = undefined;
    let bestAudioScore = -1;
    for (let i = 0; i < audioTracks.length; i++) {
      const sc = scoreAudioTrack(audioTracks[i]);
      if (sc > bestAudioScore) {
        bestAudioScore = sc;
        bestAudio = audioTracks[i];
      }
    }

    const byHeight = new Map<number, ParsedFormatTrack>();
    for (let i = 0; i < videoTracks.length; i++) {
      const t = videoTracks[i];
      if (t.height <= 0) continue;
      const existing = byHeight.get(t.height);
      if (!existing) {
        byHeight.set(t.height, t);
      } else {
        const sNew = scoreVideoCodec(t.vcodec, t.mimeType) * 1000 + t.fps * 10;
        const sOld = scoreVideoCodec(existing.vcodec, existing.mimeType) * 1000 + existing.fps * 10;
        if (sNew > sOld) {
          byHeight.set(t.height, t);
        }
      }
    }

    const formats: BridgeStreamFormat[] = [];
    const heights = Array.from(byHeight.keys()).sort((a: number, b: number) => b - a);
    if (bestAudio) {
      for (let i = 0; i < heights.length; i++) {
        const h = heights[i];
        const vt = byHeight.get(h);
        if (!vt) continue;
        const fpsLabel = vt.fps >= 48 ? (Math.round(vt.fps).toString()) : '';
        formats.push({
          height: h,
          fps: vt.fps,
          label: h.toString() + 'p' + fpsLabel,
          videoUrl: vt.url,
          audioUrl: bestAudio.url,
          vcodec: vt.vcodec,
          acodec: bestAudio.acodec
        });
      }
    }

    let bestMuxed: ParsedFormatTrack | undefined = undefined;
    for (let i = 0; i < muxedTracks.length; i++) {
      const m = muxedTracks[i];
      if (!bestMuxed || m.height > bestMuxed.height) {
        bestMuxed = m;
      }
    }
    if (formats.length === 0 && bestMuxed) {
      formats.push({
        height: bestMuxed.height || 360,
        fps: bestMuxed.fps,
        label: (bestMuxed.height || 360).toString() + 'p',
        videoUrl: bestMuxed.url,
        audioUrl: '',
        vcodec: bestMuxed.vcodec,
        acodec: bestMuxed.acodec
      });
    }

    let selectedFmt: BridgeStreamFormat | undefined = undefined;
    for (let i = 0; i < formats.length; i++) {
      if (formats[i].height <= maxHeight) {
        selectedFmt = formats[i];
        break;
      }
    }
    if (!selectedFmt && formats.length > 0) {
      selectedFmt = formats[formats.length - 1];
    }

    const videoUrl = selectedFmt?.videoUrl || '';
    const audioUrl = selectedFmt?.audioUrl || '';
    const muxedUrl = bestMuxed?.url || '';
    const playUrl = videoUrl || muxedUrl || hlsUrl;
    const height = selectedFmt?.height || bestMuxed?.height || 0;
    let aspect = 16 / 9;

    const pickedTrack = height > 0 ? (byHeight.get(height) ?? bestMuxed) : bestMuxed;
    if (pickedTrack && pickedTrack.width > 0 && pickedTrack.height > 0) {
      aspect = pickedTrack.width / pickedTrack.height;
    }

    if (!playUrl) {
      return undefined;
    }

    return {
      id: videoId,
      title,
      channel,
      durationSec,
      isLive: false,
      hlsUrl,
      videoUrl,
      audioUrl,
      muxedUrl,
      playUrl,
      height: height || 720,
      aspect,
      formats,
      fromCache: false
    };
  }

  private static collectUrlMeta(data: JsonObj): Map<string, TrackProxyMeta> {
    const out = new Map<string, TrackProxyMeta>();
    const sd = asObj(data['streamingData']);
    if (!sd) return out;
    const lists: Object[][] = [asArr(sd['adaptiveFormats']), asArr(sd['formats'])];
    for (let li = 0; li < lists.length; li++) {
      const arr = lists[li];
      for (let i = 0; i < arr.length; i++) {
        const o = asObj(arr[i]);
        if (!o) continue;
        const url = asStr(o['url']).trim();
        if (!url) continue;
        const meta: TrackProxyMeta = {
          contentLength: asNum(o['contentLength']),
          mimeType: asStr(o['mimeType'])
        };
        out.set(url, meta);
      }
    }
    return out;
  }

  private static async wrapManifestViaProxy(
    manifest: BridgeStreamManifest,
    def: SolverClientDef,
    cookieHeader: string,
    metaMap: Map<string, TrackProxyMeta>
  ): Promise<BridgeStreamManifest> {
    if (manifest.isLive && manifest.hlsUrl) {
      const hlsProxyUrl = await LocalMediaProxy.registerHlsStream(
        manifest.hlsUrl,
        def.userAgent,
        def.sendWebOrigin ? cookieHeader : '',
        def.sendWebOrigin
      );
      return {
        id: manifest.id,
        title: manifest.title,
        channel: manifest.channel,
        durationSec: 0,
        isLive: true,
        hlsUrl: hlsProxyUrl,
        videoUrl: '',
        audioUrl: '',
        muxedUrl: '',
        playUrl: hlsProxyUrl,
        height: manifest.height,
        aspect: manifest.aspect,
        formats: [],
        fromCache: manifest.fromCache
      };
    }
    const wrapUrl = async (rawUrl: string): Promise<string> => {
      if (!rawUrl || !rawUrl.startsWith('https://')) {
        return rawUrl;
      }
      const meta = metaMap.get(rawUrl);
      return await LocalMediaProxy.registerStream(
        rawUrl,
        def.userAgent,
        meta?.contentLength ?? 0,
        meta?.mimeType ?? '',
        def.sendWebOrigin ? cookieHeader : '',
        def.sendWebOrigin
      );
    };
    const wrappedFormats: BridgeStreamFormat[] = [];
    for (let i = 0; i < manifest.formats.length; i++) {
      const f = manifest.formats[i];
      const vUrl = await wrapUrl(f.videoUrl);
      const aUrl = await wrapUrl(f.audioUrl);
      wrappedFormats.push({
        height: f.height,
        fps: f.fps,
        label: f.label,
        videoUrl: vUrl,
        audioUrl: aUrl,
        vcodec: f.vcodec,
        acodec: f.acodec
      });
    }
    const videoUrl = await wrapUrl(manifest.videoUrl);
    const audioUrl = await wrapUrl(manifest.audioUrl);
    const muxedUrl = await wrapUrl(manifest.muxedUrl);
    const playUrl = videoUrl || muxedUrl || manifest.hlsUrl;
    return {
      id: manifest.id,
      title: manifest.title,
      channel: manifest.channel,
      durationSec: manifest.durationSec,
      isLive: false,
      hlsUrl: manifest.hlsUrl,
      videoUrl,
      audioUrl,
      muxedUrl,
      playUrl,
      height: manifest.height,
      aspect: manifest.aspect,
      formats: wrappedFormats,
      fromCache: manifest.fromCache
    };
  }

  static async resolveStream(
    videoId: string,
    maxHeight: number = 1080,
    forceRefresh: boolean = false
  ): Promise<BridgeStreamManifest> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanHeight = Math.max(360, Math.min(2160, Math.round(maxHeight || 1080)));
    const cacheKey = videoId + '@' + cleanHeight.toString();

    if (!forceRefresh) {
      const cached = LocalStreamSolver.cache.get(cacheKey);
      if (cached && Date.now() - cached.at < STREAM_CACHE_TTL_MS) {
        const hit: BridgeStreamManifest = {
          id: cached.manifest.id,
          title: cached.manifest.title,
          channel: cached.manifest.channel,
          durationSec: cached.manifest.durationSec,
          isLive: cached.manifest.isLive,
          hlsUrl: cached.manifest.hlsUrl,
          videoUrl: cached.manifest.videoUrl,
          audioUrl: cached.manifest.audioUrl,
          muxedUrl: cached.manifest.muxedUrl,
          playUrl: cached.manifest.playUrl,
          height: cached.manifest.height,
          aspect: cached.manifest.aspect,
          formats: cached.manifest.formats,
          fromCache: true
        };
        return hit;
      }
      const existing = LocalStreamSolver.inFlight.get(cacheKey);
      if (existing) {
        return await existing;
      }
    }

    const task = (async (): Promise<BridgeStreamManifest> => {
      const cookie = QtubeQidService.readLocalYouTubeCookies();
      const signedIn = isSignedInCookie(cookie);
      const candidates: SolverClientDef[] = [];
      if (signedIn) {
        // Primary ultra-fast authenticated path (~100-180ms): bypasses shared-IP bot checks
        candidates.push(CLIENT_WEB_CREATOR);
      }
      for (let i = 0; i < FALLBACK_CLIENTS.length; i++) {
        const c = FALLBACK_CLIENTS[i];
        if (c.useCookie && !signedIn) continue;
        candidates.push(c);
      }

      let lastErr = 'No direct stream available';
      const t0 = Date.now();
      for (let i = 0; i < candidates.length; i++) {
        const def = candidates[i];
        if (LocalStreamSolver.isClientCooledDown(def.name)) {
          continue;
        }
        try {
          let ejsState: EjsPlayerState | undefined = undefined;
          if (def.needsEjs) {
            ejsState = await LocalStreamSolver.ensureEjsReady(false);
            if (!ejsState) {
              lastErr = def.name + ': EJS solver unavailable';
              continue;
            }
          }
          const vd = !def.useCookie ? await LocalStreamSolver.ensureVisitorData(false) : '';
          const data = await LocalStreamSolver.callPlayerEndpoint(def, videoId, cookie, ejsState?.sts ?? 0, vd);
          const playability = asObj(data['playabilityStatus']);
          const status = asStr(playability?.['status']).toUpperCase();
          const reason = asStr(playability?.['reason']);
          if ((status === 'LOGIN_REQUIRED' || status === 'UNPLAYABLE') &&
            /bot|sign in to confirm|page needs to be reloaded/i.test(reason)) {
            LocalStreamSolver.coolDownClient(def.name, reason || status);
            lastErr = def.name + ': ' + reason;
            continue;
          }
          if (def.needsEjs && ejsState) {
            await LocalStreamSolver.decipherStreamingData(data, ejsState);
          }
          const rawManifest = LocalStreamSolver.buildManifestFromPlayerJson(videoId, cleanHeight, data);
          if (rawManifest) {
            const metaMap = LocalStreamSolver.collectUrlMeta(data);
            const manifest = await LocalStreamSolver.wrapManifestViaProxy(rawManifest, def, cookie, metaMap);
            LocalStreamSolver.putCache(cacheKey, manifest);
            hilog.warn(0, TAG, 'Solved id=%{public}s via=%{public}s %{public}dp live=%{public}s fmts=%{public}d in %{public}dms',
              videoId, def.name, manifest.height, manifest.isLive ? '1' : '0', manifest.formats.length, Date.now() - t0);
            return manifest;
          }
          lastErr = def.name + ': ' + (reason || status || 'empty streamingData');
        } catch (err) {
          lastErr = def.name + ': ' + String((err as Error)?.message || err);
        }
      }
      throw new Error('LocalStreamSolver failed: ' + lastErr);
    })();

    LocalStreamSolver.inFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (LocalStreamSolver.inFlight.get(cacheKey) === task) {
        LocalStreamSolver.inFlight.delete(cacheKey);
      }
    }
  }

  static async preloadBatch(
    ids: string[],
    maxHeight: number = 1080
  ): Promise<Record<string, BridgeStreamManifest>> {
    const cleanIds: string[] = [];
    for (let i = 0; i < ids.length && cleanIds.length < 10; i++) {
      const id = ids[i];
      if (VIDEO_ID_RE.test(id) && !cleanIds.includes(id)) {
        cleanIds.push(id);
      }
    }
    const out: Record<string, BridgeStreamManifest> = {};
    if (cleanIds.length === 0) {
      return out;
    }
    let idx = 0;
    const workerCount = Math.min(3, cleanIds.length);
    const workers: Promise<void>[] = [];
    for (let w = 0; w < workerCount; w++) {
      workers.push((async () => {
        while (idx < cleanIds.length) {
          const myPos = idx++;
          const vid = cleanIds[myPos];
          try {
            const m = await LocalStreamSolver.resolveStream(vid, maxHeight, false);
            out[vid] = m;
            if (myPos < 2 && !m.isLive) {
              if (m.videoUrl && m.videoUrl.startsWith('http://127.0.0.1:')) {
                LocalMediaProxy.warmHeadByProxyUrl(m.videoUrl, 262144).catch(() => {});
              }
              if (m.audioUrl && m.audioUrl.startsWith('http://127.0.0.1:')) {
                LocalMediaProxy.warmHeadByProxyUrl(m.audioUrl, 131072).catch(() => {});
              }
            }
          } catch (_) {}
        }
      })());
    }
    await Promise.all(workers);
    return out;
  }
}
