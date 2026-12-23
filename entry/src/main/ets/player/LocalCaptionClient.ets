import { http } from '@kit.NetworkKit';
import { HttpPool } from './HttpPool';
import { trf } from '../i18n/UiLanguage';
import { QtubeQidService } from '../qid/QtubeQidService';
import {
  ANDROID_CLIENT_VERSION,
  ANDROID_UA,
  IOS_CLIENT_VERSION,
  IOS_UA,
  isAllowedTimedTextUrl,
  parseVttCueBlocks,
  VISIONOS_CLIENT_VERSION,
  VISIONOS_UA,
  WEB_CLIENT_VERSION,
  WEB_UA,
  YT_ORIGIN
} from './LocalApiHelpers';
import {
  buildYouTubeSapisidAuthHeader,
  isSignedInYouTubeCookie,
  LocalYouTubeVisitor
} from './LocalYouTubeAuth';
import type {
  BridgeCaptionCatalog,
  BridgeCaptionCue,
  BridgeCaptionCuesResult,
  BridgeCaptionTrack,
  BridgeCaptionTranslationLang
} from './RemoteBridgeClient';

type JsonObj = Record<string, Object | null | undefined>;

const CATALOG_TTL_MS = 15 * 60 * 1000;
const MAX_LOCAL_CATALOGS = 40;
const TEXT_TRANSLATE_CACHE_TTL_MS = 30 * 60 * 1000;
const MAX_TEXT_TRANSLATE_CACHE = 500;
const TRANSLATE_BATCH_MAX_LINES = 36;
const TRANSLATE_BATCH_MAX_CHARS = 2000;
const TRANSLATE_CONCURRENCY = 3;

interface TranslateBatchEntry {
  index: number;
  line: string;
}

interface InternalCaptionTrack extends BridgeCaptionTrack {
  baseUrl: string;
}

interface CachedLocalCatalog {
  at: number;
  tracks: InternalCaptionTrack[];
  translationLanguages: BridgeCaptionTranslationLang[];
}

interface TextRunItem {
  text?: string;
}

interface TimedTextResult {
  ok: boolean;
  status: number;
  cues: BridgeCaptionCue[];
}

export interface LocalTextTranslateResult {
  translatedText: string;
  detectedSourceLang: string;
}

interface TimedTextTranslateResult {
  at: number;
  data: LocalTextTranslateResult;
}

interface HttpTextResult {
  status: number;
  body: string;
}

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

function asNum(v: Object | null | undefined, fallback: number = 0): number {
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback;
}

function textFromNode(v: Object | null | undefined): string {
  if (typeof v === 'string') {
    return v.trim();
  }
  const obj = asObj(v);
  if (!obj) {
    return '';
  }
  const simple = asStr(obj['simpleText']);
  if (simple) {
    return simple.trim();
  }
  const runs = asArr(obj['runs']);
  let out = '';
  for (let i = 0; i < runs.length; i++) {
    const r = runs[i] as TextRunItem;
    if (r && typeof r.text === 'string') {
      out += r.text;
    }
  }
  return out.trim();
}

function decodeHtmlEntities(input: string): string {
  return input
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&#x([0-9a-fA-F]+);/g, (_m: string, hex: string): string => {
      const code = Number.parseInt(hex, 16);
      return Number.isFinite(code) && code > 0 ? String.fromCodePoint(code) : '';
    })
    .replace(/&#(\d+);/g, (_m: string, dec: string): string => {
      const code = Number.parseInt(dec, 10);
      return Number.isFinite(code) && code > 0 ? String.fromCodePoint(code) : '';
    });
}

function cleanCueText(raw: string): string {
  const normalized = decodeHtmlEntities(raw)
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .replace(/\u200B/g, '');
  const parts = normalized.split('\n');
  const lines: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const line = parts[i].replace(/[ \t]+/g, ' ').trim();
    if (line.length > 0) {
      lines.push(line);
    }
  }
  return lines.join('\n').trim();
}

function normalizeGoogleLang(code: string): string {
  const c = code.trim();
  if (!c) {
    return '';
  }
  const lower = c.toLowerCase();
  if (lower === 'zh-hans' || lower === 'zh-cn' || lower === 'zh-sg' || lower === 'zh') {
    return 'zh-CN';
  }
  if (lower === 'zh-hant' || lower === 'zh-tw' || lower === 'zh-hk' || lower === 'zh-mo') {
    return 'zh-TW';
  }
  if (lower === 'he') {
    return 'iw';
  }
  if (lower === 'fil') {
    return 'tl';
  }
  if (lower === 'nb' || lower === 'nn') {
    return 'no';
  }
  return c;
}

function isSameLanguage(a: string, b: string): boolean {
  const na = normalizeGoogleLang(a).toLowerCase();
  const nb = normalizeGoogleLang(b).toLowerCase();
  if (!na || !nb) {
    return false;
  }
  if (na === nb) {
    return true;
  }
  if (na.startsWith('zh-') || nb.startsWith('zh-')) {
    return false;
  }
  return na.split('-')[0] === nb.split('-')[0];
}

function finalizeCues(rawCues: BridgeCaptionCue[]): BridgeCaptionCue[] {
  rawCues.sort((a: BridgeCaptionCue, b: BridgeCaptionCue): number => {
    const diff = a.startMs - b.startMs;
    return diff !== 0 ? diff : (a.endMs - b.endMs);
  });
  const out: BridgeCaptionCue[] = [];
  for (let i = 0; i < rawCues.length; i++) {
    const cue = rawCues[i];
    const prev = out.length > 0 ? out[out.length - 1] : undefined;
    if (prev && prev.startMs === cue.startMs && prev.text === cue.text) {
      if (cue.endMs > prev.endMs) {
        prev.endMs = cue.endMs;
      }
      continue;
    }
    out.push(cue);
  }
  return out;
}

function parseJson3Cues(raw: JsonObj): BridgeCaptionCue[] {
  const events = asArr(raw['events']);
  const cues: BridgeCaptionCue[] = [];
  for (let i = 0; i < events.length; i++) {
    const ev = asObj(events[i]);
    if (!ev) {
      continue;
    }
    const segs = asArr(ev['segs']);
    if (segs.length === 0) {
      continue;
    }
    const startRaw = ev['tStartMs'];
    if (typeof startRaw !== 'number' || !Number.isFinite(startRaw) || startRaw < 0) {
      continue;
    }
    let joined = '';
    for (let j = 0; j < segs.length; j++) {
      const seg = asObj(segs[j]);
      if (seg) {
        joined += asStr(seg['utf8']);
      }
    }
    const text = cleanCueText(joined);
    if (!text) {
      continue;
    }
    const durRaw = asNum(ev['dDurationMs'], 4000);
    const safeDur = durRaw > 0 ? Math.round(durRaw) : 4000;
    const startMs = Math.round(startRaw);
    cues.push({
      startMs,
      endMs: startMs + Math.max(250, Math.min(safeDur, 30000)),
      text
    });
  }
  return finalizeCues(cues);
}

function parseXmlCues(xml: string): BridgeCaptionCue[] {
  const cues: BridgeCaptionCue[] = [];
  const pRe = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;
  let m: RegExpExecArray | null = pRe.exec(xml);
  while (m !== null) {
    const attrs = m[1] || '';
    const tMatch = /\bt="(\d+)"/.exec(attrs);
    if (tMatch) {
      const dMatch = /\bd="(\d+)"/.exec(attrs);
      const startMs = Number.parseInt(tMatch[1], 10);
      const durMs = dMatch ? Number.parseInt(dMatch[1], 10) : 4000;
      const body = (m[2] || '').replace(/<[^>]+>/g, '');
      const text = cleanCueText(body);
      if (text && Number.isFinite(startMs) && startMs >= 0) {
        cues.push({
          startMs,
          endMs: startMs + Math.max(250, Math.min(durMs > 0 ? durMs : 4000, 30000)),
          text
        });
      }
    }
    m = pRe.exec(xml);
  }
  if (cues.length > 0) {
    return finalizeCues(cues);
  }
  const textRe = /<text\b([^>]*)>([\s\S]*?)<\/text>/gi;
  m = textRe.exec(xml);
  while (m !== null) {
    const attrs = m[1] || '';
    const sMatch = /\bstart="([\d.]+)"/.exec(attrs);
    if (sMatch) {
      const dMatch = /\bdur="([\d.]+)"/.exec(attrs);
      const startMs = Math.round(Number.parseFloat(sMatch[1]) * 1000);
      const durMs = dMatch ? Math.round(Number.parseFloat(dMatch[1]) * 1000) : 4000;
      const body = (m[2] || '').replace(/<[^>]+>/g, '');
      const text = cleanCueText(body);
      if (text && Number.isFinite(startMs) && startMs >= 0) {
        cues.push({
          startMs,
          endMs: startMs + Math.max(250, Math.min(durMs > 0 ? durMs : 4000, 30000)),
          text
        });
      }
    }
    m = textRe.exec(xml);
  }
  return finalizeCues(cues);
}

function appendQueryParam(rawUrl: string, key: string, value: string): string {
  const sep = rawUrl.includes('?') ? '&' : '?';
  return rawUrl + sep + encodeURIComponent(key) + '=' + encodeURIComponent(value);
}

export class LocalCaptionClient {
  private static catalogCache: Map<string, CachedLocalCatalog> = new Map();
  private static catalogInFlight: Map<string, Promise<CachedLocalCatalog>> = new Map();
  private static cuesInFlight: Map<string, Promise<BridgeCaptionCuesResult>> = new Map();
  private static textTranslateCache: Map<string, TimedTextTranslateResult> = new Map();

  static clearCaches(): void {
    LocalCaptionClient.catalogCache.clear();
    LocalCaptionClient.catalogInFlight.clear();
    LocalCaptionClient.cuesInFlight.clear();
    LocalCaptionClient.textTranslateCache.clear();
  }

  private static putTextTranslateCache(key: string, data: LocalTextTranslateResult): void {
    if (LocalCaptionClient.textTranslateCache.has(key)) {
      LocalCaptionClient.textTranslateCache.delete(key);
    }
    LocalCaptionClient.textTranslateCache.set(key, { at: Date.now(), data });
    while (LocalCaptionClient.textTranslateCache.size > MAX_TEXT_TRANSLATE_CACHE) {
      const first = LocalCaptionClient.textTranslateCache.keys().next();
      if (first.done) {
        break;
      }
      LocalCaptionClient.textTranslateCache.delete(first.value);
    }
  }

  private static async httpText(
    url: string,
    method: http.RequestMethod,
    headers: Record<string, string>,
    body?: string,
    timeoutMs: number = 12000
  ): Promise<HttpTextResult> {
    const resp = await HttpPool.requestText(
      'youtube',
      url,
      method,
      headers,
      body,
      Math.min(8000, timeoutMs),
      timeoutMs
    );
    return {
      status: resp.status,
      body: resp.body
    };
  }

  /**
   * Seeds the local caption catalog directly from a `/youtubei/v1/player` JSON response already fetched
   * by `LocalStreamSolver`, eliminating redundant caption-catalog `/player` POSTs on video start.
   */
  static seedCatalogFromPlayerJson(
    videoId: string,
    data: JsonObj,
    hl: string = 'zh-CN',
    gl: string = 'US'
  ): void {
    if (!videoId || !data) {
      return;
    }
    const playability = asObj(data['playabilityStatus']);
    if (asStr(playability?.['status']) !== 'OK') {
      return;
    }
    const cleanHl = (hl || 'zh-CN').trim() || 'zh-CN';
    const cleanGl = (gl || 'US').trim() || 'US';
    const catalog = LocalCaptionClient.parseCatalog(data, cleanHl);
    LocalCaptionClient.putCatalog(videoId + '|' + cleanHl + '|' + cleanGl, catalog);
    LocalCaptionClient.putCatalog(videoId + '|*|*', catalog);
  }

  private static putCatalog(key: string, entry: CachedLocalCatalog): void {
    if (LocalCaptionClient.catalogCache.has(key)) {
      LocalCaptionClient.catalogCache.delete(key);
    }
    LocalCaptionClient.catalogCache.set(key, entry);
    while (LocalCaptionClient.catalogCache.size > MAX_LOCAL_CATALOGS) {
      const first = LocalCaptionClient.catalogCache.keys().next();
      if (first.done) {
        break;
      }
      LocalCaptionClient.catalogCache.delete(first.value);
    }
  }

  private static parseCatalog(data: JsonObj, hl: string): CachedLocalCatalog {
    const captions = asObj(data['captions']);
    const renderer = asObj(captions?.['playerCaptionsTracklistRenderer']);
    const rawTracks = asArr(renderer?.['captionTracks']);
    const rawTrans = asArr(renderer?.['translationLanguages']);

    const seenTrack = new Set<string>();
    const tracks: InternalCaptionTrack[] = [];
    for (let i = 0; i < rawTracks.length; i++) {
      const item = asObj(rawTracks[i]);
      if (!item) {
        continue;
      }
      const baseUrl = asStr(item['baseUrl']).trim();
      const langCode = asStr(item['languageCode']).trim();
      if (!baseUrl || !langCode) {
        continue;
      }
      const kind = asStr(item['kind']) === 'asr' ? 'asr' : 'manual';
      const vssId = asStr(item['vssId']).trim() || ((kind === 'asr' ? 'a.' : '.') + langCode);
      if (seenTrack.has(vssId)) {
        continue;
      }
      seenTrack.add(vssId);
      tracks.push({
        vssId,
        langCode,
        name: textFromNode(item['name']) || langCode,
        kind,
        isAuto: kind === 'asr',
        isTranslatable: item['isTranslatable'] !== false,
        baseUrl
      });
    }

    const hlPrimary = (hl || 'en').toLowerCase().split('-')[0];
    tracks.sort((a: InternalCaptionTrack, b: InternalCaptionTrack): number => {
      if (a.isAuto !== b.isAuto) {
        return a.isAuto ? 1 : -1;
      }
      const aMatch = a.langCode.toLowerCase().startsWith(hlPrimary) ? 1 : 0;
      const bMatch = b.langCode.toLowerCase().startsWith(hlPrimary) ? 1 : 0;
      if (aMatch !== bMatch) {
        return bMatch - aMatch;
      }
      return a.name.localeCompare(b.name);
    });

    const seenLang = new Set<string>();
    const translationLanguages: BridgeCaptionTranslationLang[] = [];
    for (let i = 0; i < rawTrans.length; i++) {
      const lang = asObj(rawTrans[i]);
      if (!lang) {
        continue;
      }
      const langCode = asStr(lang['languageCode']).trim();
      if (!langCode || seenLang.has(langCode)) {
        continue;
      }
      seenLang.add(langCode);
      translationLanguages.push({
        langCode,
        name: textFromNode(lang['languageName']) || langCode
      });
    }

    return { at: Date.now(), tracks, translationLanguages };
  }

  private static async getInternalCatalog(
    videoId: string,
    hl: string,
    gl: string,
    forceRefresh: boolean = false
  ): Promise<CachedLocalCatalog> {
    const cleanHl = (hl || 'zh-CN').trim() || 'zh-CN';
    const cleanGl = (gl || 'US').trim() || 'US';
    const cacheKey = videoId + '|' + cleanHl + '|' + cleanGl;
    if (forceRefresh) {
      LocalCaptionClient.catalogCache.delete(cacheKey);
      LocalCaptionClient.catalogCache.delete(videoId + '|*|*');
    } else {
      const cached = LocalCaptionClient.catalogCache.get(cacheKey) ?? LocalCaptionClient.catalogCache.get(videoId + '|*|*');
      if (cached && Date.now() - cached.at < CATALOG_TTL_MS) {
        return cached;
      }
      const pending = LocalCaptionClient.catalogInFlight.get(cacheKey);
      if (pending) {
        return await pending;
      }
    }

    const task = (async (): Promise<CachedLocalCatalog> => {
      const vd = await LocalYouTubeVisitor.ensure(false).catch(() => '');
      const cookieHeader = QtubeQidService.readLocalYouTubeCookies();
      const signedIn = isSignedInYouTubeCookie(cookieHeader);
      let bestEmpty: CachedLocalCatalog | undefined = undefined;

      // 3-client cascade matching `bridge/src/captions.mjs` + authed WEB (SAPISIDHASH) rescue when signed in:
      // VISIONOS -> ANDROID (+Cookie) -> IOS (+Cookie) -> WEB (+SAPISIDHASH +Cookie)
      const attempts: number[] = signedIn ? [0, 1, 2, 3] : [0, 1, 2];
      for (let i = 0; i < attempts.length; i++) {
        const mode = attempts[i];
        try {
          const headers: Record<string, string> = {
            'Content-Type': 'application/json',
            'User-Agent': mode === 0 ? VISIONOS_UA : (mode === 1 ? ANDROID_UA : (mode === 2 ? IOS_UA : WEB_UA)),
            'X-YouTube-Client-Name': mode === 0 ? '101' : (mode === 1 ? '3' : (mode === 2 ? '5' : '1')),
            'X-YouTube-Client-Version': mode === 0 ? VISIONOS_CLIENT_VERSION : (mode === 1 ? ANDROID_CLIENT_VERSION : (mode === 2 ? IOS_CLIENT_VERSION : WEB_CLIENT_VERSION))
          };
          if (vd && mode !== 3) {
            headers['X-Goog-Visitor-Id'] = vd;
          }
          if (mode === 3) {
            headers['Origin'] = YT_ORIGIN;
            headers['Referer'] = YT_ORIGIN + '/watch?v=' + videoId;
            headers['X-Origin'] = YT_ORIGIN;
            headers['X-Goog-AuthUser'] = '0';
            if (cookieHeader) {
              headers['Cookie'] = cookieHeader;
              const auth = await buildYouTubeSapisidAuthHeader(cookieHeader, YT_ORIGIN);
              if (auth) {
                headers['Authorization'] = auth;
              }
            }
          } else if (cookieHeader && mode !== 0) {
            headers['Cookie'] = cookieHeader;
          }
          const clientObj: Record<string, Object> = {};
          if (mode === 0) {
            clientObj['clientName'] = 'VISIONOS';
            clientObj['clientVersion'] = VISIONOS_CLIENT_VERSION;
            clientObj['deviceMake'] = 'Apple';
            clientObj['deviceModel'] = 'RealityDevice17,1';
            clientObj['osName'] = 'visionOS';
            clientObj['osVersion'] = '26.5.23O471';
          } else if (mode === 1) {
            clientObj['clientName'] = 'ANDROID';
            clientObj['clientVersion'] = ANDROID_CLIENT_VERSION;
            clientObj['androidSdkVersion'] = 34;
          } else if (mode === 2) {
            clientObj['clientName'] = 'IOS';
            clientObj['clientVersion'] = IOS_CLIENT_VERSION;
            clientObj['deviceMake'] = 'Apple';
            clientObj['deviceModel'] = 'iPhone16,2';
            clientObj['osName'] = 'iPhone';
            clientObj['osVersion'] = '18.3.2.22D82';
          } else {
            clientObj['clientName'] = 'WEB';
            clientObj['clientVersion'] = WEB_CLIENT_VERSION;
          }
          clientObj['hl'] = cleanHl;
          clientObj['gl'] = cleanGl;
          if (vd && mode !== 3) {
            clientObj['visitorData'] = vd;
          }
          const ctxObj: Record<string, Object> = {};
          ctxObj['client'] = clientObj;
          const payload: Record<string, Object> = {};
          payload['videoId'] = videoId;
          payload['context'] = ctxObj;
          payload['contentCheckOk'] = true;
          payload['racyCheckOk'] = true;
          const resp = await LocalCaptionClient.httpText(
            'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
            http.RequestMethod.POST,
            headers,
            JSON.stringify(payload),
            10000
          );
          if (resp.status >= 200 && resp.status < 300 && resp.body) {
            const parsed = JSON.parse(resp.body) as JsonObj;
            const catalog = LocalCaptionClient.parseCatalog(parsed, cleanHl);
            if (catalog.tracks.length > 0) {
              LocalCaptionClient.putCatalog(cacheKey, catalog);
              return catalog;
            }
            const playability = asObj(parsed['playabilityStatus']);
            if (asStr(playability?.['status']) === 'OK') {
              bestEmpty = catalog;
              // Authoritative playabilityStatus=OK with zero tracks means the video has no captions;
              // stop immediately instead of hammering 3 more InnerTube clients.
              break;
            }
          }
        } catch (_) {
          // Try next InnerTube client
        }
      }

      if (bestEmpty) {
        LocalCaptionClient.putCatalog(cacheKey, bestEmpty);
        return bestEmpty;
      }
      // Do NOT cache transient failures for 15 minutes so the user's Retry button succeeds immediately.
      return { at: Date.now(), tracks: [], translationLanguages: [] };
    })();

    LocalCaptionClient.catalogInFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (LocalCaptionClient.catalogInFlight.get(cacheKey) === task) {
        LocalCaptionClient.catalogInFlight.delete(cacheKey);
      }
    }
  }

  static async fetchCaptionCatalog(
    videoId: string,
    hl: string,
    gl: string,
    forceRefresh: boolean = false
  ): Promise<BridgeCaptionCatalog> {
    const catalog = await LocalCaptionClient.getInternalCatalog(videoId, hl, gl, forceRefresh);
    const tracks: BridgeCaptionTrack[] = [];
    for (let i = 0; i < catalog.tracks.length; i++) {
      const t = catalog.tracks[i];
      tracks.push({
        vssId: t.vssId,
        langCode: t.langCode,
        name: t.name,
        kind: t.kind,
        isAuto: t.isAuto,
        isTranslatable: t.isTranslatable
      });
    }
    return {
      videoId,
      tracks,
      translationLanguages: catalog.translationLanguages
    };
  }

  private static async fetchTimedText(baseUrl: string, tlang: string, cookieHeader: string): Promise<TimedTextResult> {
    if (!isAllowedTimedTextUrl(baseUrl)) {
      throw new Error('Invalid caption track URL');
    }
    let url = appendQueryParam(baseUrl, 'fmt', 'json3');
    if (tlang) {
      url = appendQueryParam(url, 'tlang', tlang);
    }
    const headers: Record<string, string> = {
      'User-Agent': WEB_UA,
      'Referer': 'https://www.youtube.com/',
      'Accept-Language': tlang ? (tlang + ',en;q=0.8') : 'en-US,en;q=0.9'
    };
    if (cookieHeader) {
      headers['Cookie'] = cookieHeader;
    }
    const resp = await LocalCaptionClient.httpText(url, http.RequestMethod.GET, headers, undefined, 12000);
    if (resp.status < 200 || resp.status >= 300 || !resp.body.trim()) {
      return { ok: false, status: resp.status, cues: [] };
    }
    const trimmed = resp.body.trim();
    if (trimmed.startsWith('{')) {
      try {
        const cues = parseJson3Cues(JSON.parse(trimmed) as JsonObj);
        return { ok: cues.length > 0, status: resp.status, cues };
      } catch (_) {
        return { ok: false, status: 500, cues: [] };
      }
    }
    if (trimmed.startsWith('WEBVTT')) {
      const rawBlocks = parseVttCueBlocks(trimmed);
      const vttCues: BridgeCaptionCue[] = [];
      for (let i = 0; i < rawBlocks.length; i++) {
        const cleaned = cleanCueText(rawBlocks[i].text);
        if (cleaned) {
          vttCues.push({ startMs: rawBlocks[i].startMs, endMs: rawBlocks[i].endMs, text: cleaned });
        }
      }
      const cues = finalizeCues(vttCues);
      return { ok: cues.length > 0, status: resp.status, cues };
    }
    if (trimmed.startsWith('<')) {
      const cues = parseXmlCues(trimmed);
      return { ok: cues.length > 0, status: resp.status, cues };
    }
    return { ok: false, status: 500, cues: [] };
  }

  private static async translateBatch(lines: string[], sl: string, tl: string, depth: number): Promise<string[]> {
    if (lines.length === 0) {
      return [];
    }
    const clean: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const item = lines[i].replace(/\r?\n/g, ' ').replace(/\s+/g, ' ').trim();
      clean.push(item || ' ');
    }
    const url = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' +
      encodeURIComponent(sl) + '&tl=' + encodeURIComponent(tl) + '&dt=t';
    const headers: Record<string, string> = {
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      'User-Agent': VISIONOS_UA
    };
    const resp = await LocalCaptionClient.httpText(
      url,
      http.RequestMethod.POST,
      headers,
      'q=' + encodeURIComponent(clean.join('\n')),
      12000
    );
    if (resp.status < 200 || resp.status >= 300) {
      throw new Error('Translation HTTP ' + resp.status.toString());
    }
    const parsed = JSON.parse(resp.body) as Object[];
    const segs = Array.isArray(parsed) && Array.isArray(parsed[0]) ? (parsed[0] as Object[]) : [];
    let full = '';
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (Array.isArray(seg) && typeof seg[0] === 'string') {
        full += seg[0] as string;
      }
    }
    const outLines = full.split('\n').map((l: string): string => l.trim());
    if (outLines.length === clean.length) {
      const merged: string[] = [];
      for (let i = 0; i < clean.length; i++) {
        merged.push(outLines[i] || clean[i]);
      }
      return merged;
    }
    if (clean.length === 1 || depth >= 4) {
      if (clean.length === 1) {
        const joined = outLines.filter((l: string): boolean => l.length > 0).join(' ').trim();
        return [joined || clean[0]];
      }
      const fallback: string[] = [];
      for (let i = 0; i < clean.length; i++) {
        fallback.push(outLines[i] || clean[i]);
      }
      return fallback;
    }
    const mid = Math.ceil(clean.length / 2);
    const left = await LocalCaptionClient.translateBatch(clean.slice(0, mid), sl, tl, depth + 1);
    const right = await LocalCaptionClient.translateBatch(clean.slice(mid), sl, tl, depth + 1);
    return left.concat(right);
  }

  private static async translateCues(cues: BridgeCaptionCue[], srcLang: string, targetLang: string): Promise<BridgeCaptionCue[]> {
    const sl = normalizeGoogleLang(srcLang) || 'auto';
    const tl = normalizeGoogleLang(targetLang);
    if (!tl || cues.length === 0) {
      return cues;
    }
    const batches: TranslateBatchEntry[][] = [];
    let current: TranslateBatchEntry[] = [];
    let currentChars = 0;
    for (let i = 0; i < cues.length; i++) {
      const line = cues[i].text.replace(/\r?\n/g, ' ').trim();
      if (current.length > 0 &&
        (current.length >= TRANSLATE_BATCH_MAX_LINES || currentChars + line.length + 1 > TRANSLATE_BATCH_MAX_CHARS)) {
        batches.push(current);
        current = [];
        currentChars = 0;
      }
      current.push({ index: i, line });
      currentChars += line.length + 1;
    }
    if (current.length > 0) {
      batches.push(current);
    }

    const translatedTexts: string[] = new Array<string>(cues.length);
    let cursor = 0;
    const workerCount = Math.min(TRANSLATE_CONCURRENCY, batches.length);
    const workers: Promise<void>[] = [];
    for (let w = 0; w < workerCount; w++) {
      workers.push((async () => {
        while (cursor < batches.length) {
          const batchIdx = cursor++;
          const batch = batches[batchIdx];
          const lines: string[] = [];
          for (let j = 0; j < batch.length; j++) {
            lines.push(batch[j].line);
          }
          const resultLines = await LocalCaptionClient.translateBatch(lines, sl, tl, 0);
          for (let j = 0; j < batch.length; j++) {
            translatedTexts[batch[j].index] = resultLines[j] || batch[j].line;
          }
        }
      })());
    }
    await Promise.all(workers);

    const out: BridgeCaptionCue[] = [];
    for (let i = 0; i < cues.length; i++) {
      out.push({
        startMs: cues[i].startMs,
        endMs: cues[i].endMs,
        text: translatedTexts[i] || cues[i].text
      });
    }
    return out;
  }

  static async fetchCaptionCues(
    videoId: string,
    vssId: string,
    lang: string,
    tlang: string,
    hl: string,
    gl: string
  ): Promise<BridgeCaptionCuesResult> {
    const cleanVss = vssId.trim();
    const cleanLang = lang.trim();
    const cleanTlang = tlang.trim();
    const flightKey = videoId + '|' + cleanVss + '|' + cleanLang + '|' + cleanTlang + '|' + hl + '|' + gl;
    const existing = LocalCaptionClient.cuesInFlight.get(flightKey);
    if (existing) {
      return await existing;
    }
    const task = LocalCaptionClient.fetchCaptionCuesInternal(videoId, cleanVss, cleanLang, cleanTlang, hl, gl);
    LocalCaptionClient.cuesInFlight.set(flightKey, task);
    try {
      return await task;
    } finally {
      if (LocalCaptionClient.cuesInFlight.get(flightKey) === task) {
        LocalCaptionClient.cuesInFlight.delete(flightKey);
      }
    }
  }

  private static async fetchCaptionCuesInternal(
    videoId: string,
    cleanVss: string,
    cleanLang: string,
    cleanTlang: string,
    hl: string,
    gl: string
  ): Promise<BridgeCaptionCuesResult> {
    const catalog = await LocalCaptionClient.getInternalCatalog(videoId, hl, gl);
    let selected: InternalCaptionTrack | undefined = undefined;
    if (cleanVss) {
      selected = catalog.tracks.find((t: InternalCaptionTrack): boolean => t.vssId === cleanVss);
    }
    if (!selected && cleanLang) {
      const lower = cleanLang.toLowerCase();
      const baseLang = lower.split('-')[0];
      selected =
        catalog.tracks.find((t: InternalCaptionTrack): boolean => !t.isAuto && t.langCode.toLowerCase() === lower) ??
        catalog.tracks.find((t: InternalCaptionTrack): boolean => t.langCode.toLowerCase() === lower) ??
        catalog.tracks.find((t: InternalCaptionTrack): boolean => t.langCode.toLowerCase().startsWith(baseLang));
    }
    if (!selected && catalog.tracks.length > 0) {
      selected = (cleanTlang ? catalog.tracks.find((t: InternalCaptionTrack): boolean => t.isTranslatable) : undefined) ??
        catalog.tracks[0];
    }
    if (!selected) {
      return {
        videoId,
        vssId: '',
        langCode: '',
        name: '',
        isAuto: false,
        tlang: cleanTlang,
        translatedBy: 'none',
        cues: []
      };
    }

    const cookieHeader = QtubeQidService.readLocalYouTubeCookies();
    const wantTranslate = cleanTlang.length > 0 && !isSameLanguage(selected.langCode, cleanTlang);
    if (wantTranslate) {
      try {
        const directTr = await LocalCaptionClient.fetchTimedText(selected.baseUrl, cleanTlang, cookieHeader);
        if (directTr.ok && directTr.cues.length > 0) {
          return {
            videoId,
            vssId: selected.vssId,
            langCode: selected.langCode,
            name: selected.name,
            isAuto: selected.isAuto,
            tlang: cleanTlang,
            translatedBy: 'youtube-timedtext',
            cues: directTr.cues
          };
        }
      } catch (_) {
        // Fall through to Google Translate fallback
      }
    }

    let orig = await LocalCaptionClient.fetchTimedText(selected.baseUrl, '', cookieHeader);
    if (!orig.ok || orig.cues.length === 0) {
      const xmlHeaders: Record<string, string> = {
        'User-Agent': WEB_UA,
        'Referer': 'https://www.youtube.com/'
      };
      if (cookieHeader) {
        xmlHeaders['Cookie'] = cookieHeader;
      }
      const xmlResp = await LocalCaptionClient.httpText(selected.baseUrl, http.RequestMethod.GET, xmlHeaders, undefined, 12000);
      if (xmlResp.status >= 200 && xmlResp.status < 300) {
        const xmlCues = parseXmlCues(xmlResp.body);
        if (xmlCues.length > 0) {
          orig = { ok: true, status: xmlResp.status, cues: xmlCues };
        }
      }
    }

    if (!orig.ok || orig.cues.length === 0) {
      throw new Error(trf('字幕加载失败 (HTTP {0})', [orig.status.toString()]));
    }

    if (!wantTranslate) {
      return {
        videoId,
        vssId: selected.vssId,
        langCode: selected.langCode,
        name: selected.name,
        isAuto: selected.isAuto,
        tlang: '',
        translatedBy: 'none',
        cues: orig.cues
      };
    }

    const translated = await LocalCaptionClient.translateCues(orig.cues, selected.langCode || 'auto', cleanTlang);
    return {
      videoId,
      vssId: selected.vssId,
      langCode: selected.langCode,
      name: selected.name,
      isAuto: selected.isAuto,
      tlang: cleanTlang,
      translatedBy: 'google-translate',
      cues: translated
    };
  }

  static async translateText(
    text: string,
    targetLang: string,
    sourceLang: string = 'auto'
  ): Promise<LocalTextTranslateResult> {
    const rawText = (text || '').slice(0, 4800);
    const tl = normalizeGoogleLang(targetLang);
    const sl = normalizeGoogleLang(sourceLang) || 'auto';
    if (!rawText.trim() || !tl) {
      return { translatedText: rawText, detectedSourceLang: '' };
    }
    const cacheKey = sl + '|' + tl + '|' + rawText;
    const cached = LocalCaptionClient.textTranslateCache.get(cacheKey);
    if (cached && Date.now() - cached.at < TEXT_TRANSLATE_CACHE_TTL_MS) {
      // Refresh LRU recency (matching Cloud `captions.mjs` 30-min / 500-entry LRU)
      LocalCaptionClient.textTranslateCache.delete(cacheKey);
      LocalCaptionClient.textTranslateCache.set(cacheKey, cached);
      return cached.data;
    }
    const url = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' +
      encodeURIComponent(sl) + '&tl=' + encodeURIComponent(tl) + '&dt=t';
    const headers: Record<string, string> = {
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      'User-Agent': VISIONOS_UA
    };
    const resp = await LocalCaptionClient.httpText(
      url,
      http.RequestMethod.POST,
      headers,
      'q=' + encodeURIComponent(rawText),
      12000
    );
    if (resp.status < 200 || resp.status >= 300) {
      throw new Error('Translation HTTP ' + resp.status.toString());
    }
    const parsed = JSON.parse(resp.body) as Object[];
    const segs = Array.isArray(parsed) && Array.isArray(parsed[0]) ? (parsed[0] as Object[]) : [];
    let full = '';
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (Array.isArray(seg) && typeof seg[0] === 'string') {
        full += seg[0] as string;
      }
    }
    const detected = Array.isArray(parsed) && typeof parsed[2] === 'string' ? (parsed[2] as string) : '';
    const out: LocalTextTranslateResult = {
      translatedText: full || rawText,
      detectedSourceLang: detected
    };
    LocalCaptionClient.putTextTranslateCache(cacheKey, out);
    return out;
  }
}
