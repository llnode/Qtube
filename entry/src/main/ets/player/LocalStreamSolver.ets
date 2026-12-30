import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import * as liveSolver from 'libqtube_live_solver.so';
import { QtubeQidService } from '../qid/QtubeQidService';
import {
  buildLocalSolverClients,
  buildUpstreamMediaHeaders,
  computeLateProbeByte,
  extractYouTubePlayerId,
  LATE_CUTOFF_MIN_DURATION_SEC,
  LocalSolverClientDef,
  parseClenFromUrl,
  scoreAudioCandidate,
  scoreVideoCandidate,
  TV_COBALT_UA,
  WEB_UA,
  YT_ORIGIN
} from './LocalApiHelpers';
import {
  buildYouTubeSapisidAuthHeader,
  isSignedInYouTubeCookie,
  LocalYouTubeVisitor
} from './LocalYouTubeAuth';
import { isBridgeActiveNow, readBridgeConfigFromStorage } from './BridgePreferences';
import { HttpPool } from './HttpPool';
import { LocalCaptionClient } from './LocalCaptionClient';
import { LocalMediaProxy } from './LocalMediaProxy';
import { MpvControlPlayer } from './MpvControlPlayer';
import { effectiveContentRegion, effectiveYouTubeLanguage, resolvePreferredPlaybackHeight } from './PlaybackPreferences';
import playerBridge from 'libqtube_player.so';
import type { BridgeStreamFormat, BridgeStreamManifest } from './RemoteBridgeClient';

type JsonObj = Record<string, Object | null | undefined>;

const TAG = 'QtubeLocalStream';
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const STREAM_CACHE_TTL_MS = 25 * 60 * 1000;
const LIVE_STREAM_CACHE_TTL_MS = 2 * 60 * 1000;
const STREAM_CACHE_MAX = 64;
const CLIENT_COOLDOWN_STEPS_MS: number[] = [60 * 1000, 2 * 60 * 1000, 5 * 60 * 1000];
const PLAYER_CONNECT_TIMEOUT_MS = 3000;
const PLAYER_READ_TIMEOUT_MS = 4000;
const LATE_PROBE_TIMEOUT_MS = 2000;
const LIVE_PROBE_TIMEOUT_MS = 4500;
const RESOLVE_BUDGET_MS = 9500;
const SIGNED_IN_RESOLVE_BUDGET_MS = 12000;
const MAX_ALT_AUDIO_PROBES = 2;
const PLAYER_CACHE_TTL_MS = 6 * 60 * 60 * 1000;
const DEFAULT_WARM_BYTES = 1024 * 1024;
const DIRECT_RESOLVE_WARM_BYTES = 512 * 1024;
const DIRECT_AUDIO_WARM_BYTES = 256 * 1024;
const MAX_WARM_BYTES = 2 * 1024 * 1024;
const MAX_AUDIO_WARM_BYTES = 384 * 1024;

interface CachedBaseManifest {
  at: number;
  clientKey: string;
  manifest: BridgeStreamManifest;
  formatWidths: Map<number, number>;
}

interface EjsPlayerState {
  variant: string;
  solverKey: string;
  version: string;
  jsPath: string;
  sts: number;
  savedAt: number;
}

interface StoredEjsDiskCache {
  variant: string;
  version: string;
  jsPath: string;
  sts: number;
  preprocessed: string;
  savedAt: number;
}

interface SolverResponseItem {
  type?: string;
  error?: string;
  data?: Record<string, string>;
}

interface SolverReply {
  type?: string;
  error?: string;
  preprocessed_player?: string;
  responses?: SolverResponseItem[];
}

interface TrackProxyMeta {
  contentLength: number;
  mimeType: string;
}

interface ParsedFormatTrack {
  itag: number;
  url: string;
  mimeType: string;
  vcodec: string;
  acodec: string;
  width: number;
  height: number;
  fps: number;
  bitrate: number;
  contentLength: number;
  audioIsDefault: boolean;
  hasAudioTrackMeta: boolean;
  isVideo: boolean;
  isAudio: boolean;
  isMuxed: boolean;
}

interface BuiltStreamCandidate {
  manifest: BridgeStreamManifest;
  formatWidths: Map<number, number>;
  audioCandidates: ParsedFormatTrack[];
}

interface PlayerHttpOutcome {
  status: number;
  data?: JsonObj;
}

interface WarmQueueItem {
  idx: number;
  manifest: BridgeStreamManifest;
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

  const audioTrackObj = asObj(o['audioTrack']);
  const hasAudioTrackMeta = audioTrackObj !== undefined;
  const audioIsDefault = audioTrackObj ? asBool(audioTrackObj['audioIsDefault']) : false;
  const contentLength = asNum(o['contentLength']) || parseClenFromUrl(url);

  return {
    itag: asNum(o['itag']),
    url,
    mimeType,
    vcodec,
    acodec,
    width: asNum(o['width']),
    height: asNum(o['height']),
    fps: asNum(o['fps']) || 30,
    bitrate: asNum(o['bitrate']),
    contentLength,
    audioIsDefault,
    hasAudioTrackMeta,
    isVideo,
    isAudio,
    isMuxed: muxedHint && isVideo && Boolean(acodec || asStr(o['audioQuality']))
  };
}

function safeStatsTrackingUrl(rawUrl: string): string {
  const u = (rawUrl || '').trim();
  if (!u.startsWith('https://')) return '';
  const slash = u.indexOf('/', 8);
  if (slash <= 8) return '';
  const host = u.slice(8, slash).toLowerCase();
  const pathPart = u.slice(slash);
  if ((host === 's.youtube.com' || host === 'www.youtube.com') && pathPart.startsWith('/api/stats/')) {
    return u;
  }
  return '';
}

function projectManifestForHeight(
  cached: CachedBaseManifest,
  cappedHeight: number,
  fromCache: boolean
): BridgeStreamManifest {
  const base = cached.manifest;
  if (base.isLive || base.formats.length === 0) {
    return {
      id: base.id,
      title: base.title,
      channel: base.channel,
      durationSec: base.durationSec,
      isLive: base.isLive,
      hlsUrl: base.hlsUrl,
      videoUrl: base.videoUrl,
      audioUrl: base.audioUrl,
      muxedUrl: base.muxedUrl,
      playUrl: base.playUrl,
      height: base.height,
      aspect: base.aspect,
      formats: base.formats,
      playbackTrackingUrl: base.playbackTrackingUrl,
      watchtimeTrackingUrl: base.watchtimeTrackingUrl,
      fromCache
    };
  }
  let chosen: BridgeStreamFormat | undefined = undefined;
  for (let i = 0; i < base.formats.length; i++) {
    if (base.formats[i].height <= cappedHeight) {
      chosen = base.formats[i];
      break;
    }
  }
  if (!chosen) {
    chosen = base.formats[base.formats.length - 1];
  }
  const chosenHeight = chosen.height || base.height;
  const chosenWidth = cached.formatWidths.get(chosenHeight) ?? 0;
  const aspect = chosenWidth > 0 && chosenHeight > 0 ? (chosenWidth / chosenHeight) : base.aspect;
  const videoUrl = chosen.videoUrl || base.videoUrl;
  const audioUrl = chosen.audioUrl || base.audioUrl;
  const playUrl = videoUrl || base.muxedUrl || base.hlsUrl;
  return {
    id: base.id,
    title: base.title,
    channel: base.channel,
    durationSec: base.durationSec,
    isLive: false,
    hlsUrl: base.hlsUrl,
    videoUrl,
    audioUrl,
    muxedUrl: base.muxedUrl,
    playUrl,
    height: chosenHeight,
    aspect,
    formats: base.formats,
    playbackTrackingUrl: base.playbackTrackingUrl,
    watchtimeTrackingUrl: base.watchtimeTrackingUrl,
    fromCache
  };
}

/**
 * Local Native Stream Solver with 1-to-1 protocol parity to Cloud `bridge/src/fastTvSolver.mjs`:
 * - Multi-client 2026 cascade: TV_DOWNGRADED (tcl EJS) -> VISIONOS 1.02 -> TV_SAMSUNG (tv EJS) -> WEB_CREATOR -> IOS -> ANDROID_VR
 * - Dual EJS player preprocessing (`tv` + `tcl`) with 6-hour disk cache & force-refresh retry
 * - Late-byte GVS PO-Token cutoff probe (~65% / 95s) + automatic alternate audio track fallback
 * - Original default audio preference (`audioTrack.audioIsDefault`) & base-manifest height projection
 * - Cloud-matched batch preloading & background card prefetching with RAM head warming
 */
export class LocalStreamSolver {
  private static cache: Map<string, CachedBaseManifest> = new Map();
  private static lastResolvedClient: Map<string, string> = new Map();
  private static inFlight: Map<string, Promise<CachedBaseManifest>> = new Map();
  private static prefetchInFlight: Set<string> = new Set();
  private static clientCooldownUntil: Map<string, number> = new Map();
  private static clientCooldownStrikes: Map<string, number> = new Map();
  private static cacheDir: string = '';
  private static ejsStates: Map<string, EjsPlayerState> = new Map();
  private static ejsInitPromises: Map<string, Promise<EjsPlayerState | undefined>> = new Map();

  static initCacheDir(dir: string): void {
    if (dir) {
      LocalStreamSolver.cacheDir = dir;
    }
  }

  static prewarmInBackground(): void {
    if (isBridgeActiveNow()) {
      return;
    }
    // Pre-bind loopback proxy TCP listener alongside visitorData + tv/tcl EJS so first playback has zero cold socket bind.
    LocalMediaProxy.ensureListening().catch(() => {});
    LocalYouTubeVisitor.ensure(false).catch(() => {});
    LocalStreamSolver.ensureEjsReady('tv', false).catch(() => {});
    const cookie = QtubeQidService.readLocalYouTubeCookies();
    if (isSignedInYouTubeCookie(cookie)) {
      LocalStreamSolver.ensureEjsReady('tcl', false).catch(() => {});
    }
  }

  static clearCaches(): void {
    LocalStreamSolver.cache.clear();
    LocalStreamSolver.lastResolvedClient.clear();
    LocalStreamSolver.clientCooldownUntil.clear();
    LocalStreamSolver.clientCooldownStrikes.clear();
    LocalYouTubeVisitor.clear();
    LocalMediaProxy.clearCache();
    try {
      playerBridge.clearNativeStreams();
    } catch (_) {}
  }

  static invalidate(videoId: string): void {
    if (videoId) {
      LocalStreamSolver.cache.delete(videoId);
    }
  }

  /**
   * Called when an actively playing resolved stream stalls or fails mid-playback (e.g. HTTP 206
   * text/html poison or HTTP 403 expiration). Invalidates the cached manifest AND cools down the
   * client that produced it so the immediate retry rotates to an alternate working client.
   */
  static reportStreamFailure(videoId: string, reason: string = 'mid-stream failure'): void {
    if (!videoId) {
      return;
    }
    const cached = LocalStreamSolver.cache.get(videoId);
    const failedClient = cached?.clientKey || LocalStreamSolver.lastResolvedClient.get(videoId) || '';
    LocalStreamSolver.cache.delete(videoId);
    if (failedClient) {
      LocalStreamSolver.coolDownClient(failedClient, reason);
    }
  }

  private static isLiveMediaUrlToken(url: string): boolean {
    if (url.startsWith('ytlocal://')) {
      try {
        return playerBridge.hasNativeStream(url);
      } catch (_) {
        return false;
      }
    }
    return LocalMediaProxy.hasProxyUrl(url);
  }

  private static hasLiveProxyTokens(entry: CachedBaseManifest): boolean {
    const m = entry.manifest;
    if (m.isLive) {
      return !m.hlsUrl || LocalMediaProxy.hasProxyUrl(m.hlsUrl);
    }
    if (m.videoUrl && !LocalStreamSolver.isLiveMediaUrlToken(m.videoUrl)) {
      return false;
    }
    if (m.audioUrl && !LocalStreamSolver.isLiveMediaUrlToken(m.audioUrl)) {
      return false;
    }
    if (!m.videoUrl && m.muxedUrl && !LocalStreamSolver.isLiveMediaUrlToken(m.muxedUrl)) {
      return false;
    }
    return true;
  }

  private static streamCacheTtlMs(entry: CachedBaseManifest): number {
    return entry.manifest.isLive ? LIVE_STREAM_CACHE_TTL_MS : STREAM_CACHE_TTL_MS;
  }

  static getCachedManifest(videoId: string, maxHeight: number = 1080): BridgeStreamManifest | undefined {
    const hit = LocalStreamSolver.cache.get(videoId);
    if (!hit) return undefined;
    if (Date.now() - hit.at >= LocalStreamSolver.streamCacheTtlMs(hit) || !LocalStreamSolver.hasLiveProxyTokens(hit)) {
      LocalStreamSolver.cache.delete(videoId);
      return undefined;
    }
    const cleanHeight = Math.max(144, Math.min(2160, Math.round(maxHeight || 1080)));
    return projectManifestForHeight(hit, cleanHeight, true);
  }

  private static putCache(videoId: string, entry: CachedBaseManifest): void {
    if (LocalStreamSolver.cache.has(videoId)) {
      LocalStreamSolver.cache.delete(videoId);
    }
    LocalStreamSolver.cache.set(videoId, entry);
    if (entry.clientKey) {
      LocalStreamSolver.lastResolvedClient.set(videoId, entry.clientKey);
      while (LocalStreamSolver.lastResolvedClient.size > STREAM_CACHE_MAX * 2) {
        const oldestKey = LocalStreamSolver.lastResolvedClient.keys().next().value as string | undefined;
        if (oldestKey === undefined) break;
        LocalStreamSolver.lastResolvedClient.delete(oldestKey);
      }
    }
    while (LocalStreamSolver.cache.size > STREAM_CACHE_MAX) {
      const oldest = LocalStreamSolver.cache.keys().next().value as string | undefined;
      if (oldest === undefined) break;
      LocalStreamSolver.cache.delete(oldest);
    }
  }

  private static isClientCooledDown(key: string): boolean {
    const until = LocalStreamSolver.clientCooldownUntil.get(key) ?? 0;
    return Date.now() < until;
  }

  private static clearClientCooldown(key: string): void {
    LocalStreamSolver.clientCooldownUntil.delete(key);
    LocalStreamSolver.clientCooldownStrikes.delete(key);
  }

  private static coolDownClient(key: string, reason: string): void {
    const strikes = (LocalStreamSolver.clientCooldownStrikes.get(key) ?? 0) + 1;
    LocalStreamSolver.clientCooldownStrikes.set(key, strikes);
    const ms = CLIENT_COOLDOWN_STEPS_MS[Math.min(strikes - 1, CLIENT_COOLDOWN_STEPS_MS.length - 1)];
    LocalStreamSolver.clientCooldownUntil.set(key, Date.now() + ms);
    hilog.warn(0, TAG, 'Cooldown client=%{public}s for %{public}ds (strike=%{public}d, %{public}s)',
      key, Math.round(ms / 1000), strikes, reason);
  }

  private static ejsCacheFilePath(variant: string): string {
    const clean = variant === 'tcl' ? 'tcl' : 'tv';
    return LocalStreamSolver.cacheDir ? (LocalStreamSolver.cacheDir + '/yt_ejs_player_' + clean + '_v4.json') : '';
  }

  private static isPlaybackBusy(): boolean {
    return AppStorage.get<boolean>('qtubePlaybackActive') === true || MpvControlPlayer.hasActivePlaying();
  }

  private static async verifyPreparedEjsSolver(solverKey: string): Promise<boolean> {
    try {
      const probeToken = 'QtubeSelfTestN0';
      const reply = JSON.parse(await liveSolver.decodeBatch(solverKey, [], [probeToken])) as SolverReply;
      if (reply.type === 'error') {
        return false;
      }
      const responses = reply.responses ?? [];
      for (let i = 0; i < responses.length; i++) {
        const item = responses[i];
        if (item.type === 'result' && item.data) {
          const solved = item.data[probeToken];
          if (solved && solved !== probeToken && /^[\x21-\x7e]+$/.test(solved)) {
            return true;
          }
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  private static async discoverPlayerId(): Promise<string> {
    try {
      const apiHdrs: Record<string, string> = {};
      apiHdrs['User-Agent'] = WEB_UA;
      const apiResp = await HttpPool.requestText(
        'youtube',
        YT_ORIGIN + '/iframe_api',
        http.RequestMethod.GET,
        apiHdrs,
        undefined,
        6000,
        8000
      );
      if (apiResp.status === 200 && apiResp.body) {
        const pid = extractYouTubePlayerId(apiResp.body);
        if (pid) {
          return pid;
        }
      }
    } catch (_) {}
    try {
      const tvHdrs: Record<string, string> = {};
      tvHdrs['User-Agent'] = TV_COBALT_UA;
      tvHdrs['Accept-Language'] = 'en-US,en;q=0.9';
      const tvResp = await HttpPool.requestText(
        'youtube',
        YT_ORIGIN + '/tv',
        http.RequestMethod.GET,
        tvHdrs,
        undefined,
        6000,
        8000
      );
      if (tvResp.status === 200 && tvResp.body) {
        const pid = extractYouTubePlayerId(tvResp.body);
        if (pid) {
          return pid;
        }
      }
    } catch (_) {}
    return 'b6fad11a';
  }

  private static async ensureEjsReady(variant: string = 'tv', forceRefresh: boolean = false): Promise<EjsPlayerState | undefined> {
    const key = variant === 'tcl' ? 'tcl' : 'tv';
    const current = LocalStreamSolver.ejsStates.get(key);
    if (!forceRefresh && current && Date.now() - current.savedAt < PLAYER_CACHE_TTL_MS) {
      return current;
    }
    // Reuse an already-verified or in-flight 'tv' player state for 'tcl' so we never pay double JSVM startup CPU/RAM
    // when embedded EJS relies on tv-player-ias.js (which carries the exact same signatureTimestamp).
    if (!forceRefresh && key === 'tcl') {
      const tvState = LocalStreamSolver.ejsStates.get('tv');
      if (tvState && Date.now() - tvState.savedAt < PLAYER_CACHE_TTL_MS) {
        LocalStreamSolver.ejsStates.set('tcl', tvState);
        return tvState;
      }
      const tvInFlight = LocalStreamSolver.ejsInitPromises.get('tv');
      if (tvInFlight) {
        const waited = await tvInFlight.catch(() => undefined);
        if (waited && Date.now() - waited.savedAt < PLAYER_CACHE_TTL_MS) {
          LocalStreamSolver.ejsStates.set('tcl', waited);
          return waited;
        }
      }
    }
    const existingPromise = LocalStreamSolver.ejsInitPromises.get(key);
    if (existingPromise && !forceRefresh) {
      return await existingPromise;
    }

    const task = (async (): Promise<EjsPlayerState | undefined> => {
      const t0 = Date.now();
      const diskPath = LocalStreamSolver.ejsCacheFilePath(key);
      if (!forceRefresh && diskPath) {
        try {
          const raw = await fs.readText(diskPath);
          const parsed = JSON.parse(raw) as StoredEjsDiskCache;
          if (parsed && parsed.version && parsed.preprocessed && parsed.sts > 0 &&
            Date.now() - Number(parsed.savedAt || 0) < PLAYER_CACHE_TTL_MS) {
            const solverKey = key + '_' + parsed.version;
            const prep = await liveSolver.preparePlayer(solverKey, parsed.preprocessed);
            if (prep.prepared && await LocalStreamSolver.verifyPreparedEjsSolver(solverKey)) {
              const st: EjsPlayerState = {
                variant: key,
                solverKey,
                version: parsed.version,
                jsPath: parsed.jsPath,
                sts: parsed.sts,
                savedAt: parsed.savedAt
              };
              LocalStreamSolver.ejsStates.set(key, st);
              hilog.warn(0, TAG, 'EJS loaded cached %{public}s player %{public}s sts=%{public}d in %{public}dms',
                key, st.version, st.sts, Date.now() - t0);
              return st;
            }
          }
        } catch (_) {}
      }

      try {
        const playerId = await LocalStreamSolver.discoverPlayerId();
        // Prefer tv-player-ias.js first (proven solvable for both n & sig on the embedded EJS bundle),
        // with tcl variants as fallback whenever YouTube/bundle changes.
        const candidatePaths: string[] = key === 'tcl'
          ? [
              '/s/player/' + playerId + '/tv-player-ias.vflset/tv-player-ias.js',
              '/s/player/' + playerId + '/player_es6_tcl.vflset/en_US/base.js',
              '/s/player/' + playerId + '/tv-player-es6-tcl.vflset/tv-player-es6-tcl.js',
              '/s/player/' + playerId + '/player_ias_tcl.vflset/en_US/base.js'
            ]
          : [
              '/s/player/' + playerId + '/tv-player-ias.vflset/tv-player-ias.js',
              '/s/player/' + playerId + '/player_ias.vflset/en_US/base.js'
            ];

        for (let i = 0; i < candidatePaths.length; i++) {
          const jsPath = candidatePaths[i];
          const hdrs: Record<string, string> = {};
          hdrs['User-Agent'] = jsPath.includes('tv-player') ? TV_COBALT_UA : WEB_UA;
          hdrs['Accept-Language'] = 'en-US,en;q=0.9';
          let playerJs = '';
          try {
            const jsResp = await HttpPool.requestText(
              'youtube',
              YT_ORIGIN + jsPath,
              http.RequestMethod.GET,
              hdrs,
              undefined,
              6000,
              12000
            );
            if (jsResp.status === 200 && jsResp.body && jsResp.body.length > 1000) {
              playerJs = jsResp.body;
            }
          } catch (_) {}
          if (!playerJs) {
            continue;
          }
          const stsMatch = /signatureTimestamp:(\d+)/.exec(playerJs);
          const sts = stsMatch ? (Number.parseInt(stsMatch[1], 10) || 0) : 0;
          try {
            const preReply = JSON.parse(await liveSolver.preprocessPlayer(playerJs)) as SolverReply;
            if (preReply.type !== 'result' || !preReply.preprocessed_player) {
              continue;
            }
            const solverKey = key + '_' + playerId + '_' + i.toString();
            const prep = await liveSolver.preparePlayer(solverKey, preReply.preprocessed_player);
            if (!prep.prepared) {
              continue;
            }
            const selfOk = await LocalStreamSolver.verifyPreparedEjsSolver(solverKey);
            if (!selfOk) {
              hilog.warn(0, TAG, 'EJS self-test rejected %{public}s; trying next variant', jsPath);
              continue;
            }
            const now = Date.now();
            const st: EjsPlayerState = { variant: key, solverKey, version: playerId, jsPath, sts, savedAt: now };
            LocalStreamSolver.ejsStates.set(key, st);
            if (key === 'tv' && !LocalStreamSolver.ejsStates.has('tcl')) {
              LocalStreamSolver.ejsStates.set('tcl', st);
            }
            if (diskPath) {
              const diskObj: StoredEjsDiskCache = {
                variant: key,
                version: playerId,
                jsPath,
                sts,
                preprocessed: preReply.preprocessed_player,
                savedAt: now
              };
              const serialized = JSON.stringify(diskObj);
              fs.open(diskPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY).then(async (file) => {
                try {
                  await fs.write(file.fd, serialized);
                } finally {
                  await fs.close(file).catch(() => {});
                }
              }).catch(() => {});
            }
            hilog.warn(0, TAG, 'EJS preprocessed %{public}s %{public}s sts=%{public}d in %{public}dms',
              key, jsPath, sts, Date.now() - t0);
            return st;
          } catch (candErr) {
            hilog.warn(0, TAG, 'EJS candidate %{public}s failed: %{public}s',
              jsPath, String((candErr as Error)?.message || candErr));
          }
        }
        hilog.warn(0, TAG, 'EJS player JS failed all variants key=%{public}s pid=%{public}s', key, playerId);
        return undefined;
      } catch (err) {
        hilog.warn(0, TAG, 'EJS bootstrap failed variant=%{public}s: %{public}s', key, String((err as Error)?.message || err));
        return undefined;
      }
    })();

    LocalStreamSolver.ejsInitPromises.set(key, task);
    try {
      return await task;
    } finally {
      if (LocalStreamSolver.ejsInitPromises.get(key) === task) {
        LocalStreamSolver.ejsInitPromises.delete(key);
      }
    }
  }

  private static async decipherStreamingData(data: JsonObj, ejsState: EjsPlayerState): Promise<void> {
    const sd = asObj(data['streamingData']);
    if (!sd) return;

    const vd = asObj(data['videoDetails']);
    const durationSec = asNum(vd?.['lengthSeconds']);
    const microformat = asObj(data['microformat']);
    const playerMicroformat = asObj(microformat?.['playerMicroformatRenderer']);
    const liveDetails = asObj(playerMicroformat?.['liveBroadcastDetails']);
    const isLiveNow = asBool(liveDetails?.['isLiveNow']);
    const isLive = asBool(vd?.['isLive']) || isLiveNow || (asBool(vd?.['isLiveContent']) && durationSec === 0);

    const sigSet = new Set<string>();
    const nSet = new Set<string>();
    const rawHls = asStr(sd['hlsManifestUrl']).trim();
    const liveWithHls = isLive && isDirectPlayableUrl(rawHls);
    if (rawHls) {
      const hn = extractNChallenge(rawHls);
      if (hn) nSet.add(hn);
    }

    const lists: Object[][] = liveWithHls ? [] : [asArr(sd['adaptiveFormats']), asArr(sd['formats'])];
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
    const reply = JSON.parse(await liveSolver.decodeBatch(ejsState.solverKey, sigs, nTokens)) as SolverReply;
    if (reply.type === 'error') {
      throw new Error('EJS solve error: ' + (reply.error || 'unknown'));
    }
    const sigMap = new Map<string, string>();
    const nMap = new Map<string, string>();
    const itemErrors: string[] = [];
    const responses = reply.responses ?? [];
    for (let i = 0; i < responses.length; i++) {
      const item = responses[i];
      if (item.type === 'error') {
        itemErrors.push(item.error || 'item error');
        continue;
      }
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

    if ((sigs.length > 0 && sigMap.size === 0) || (nTokens.length > 0 && nMap.size === 0)) {
      throw new Error('EJS solve produced no solution: ' + (itemErrors.join('; ') || 'empty response'));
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
            // Never emit undeciphered cipher URL
            if (baseUrl && (!rawSig || solvedSig)) {
              u = rawSig
                ? (baseUrl + (baseUrl.includes('?') ? '&' : '?') + encodeURIComponent(sp) + '=' + encodeURIComponent(solvedSig))
                : baseUrl;
            }
          }
        }
        if (u) {
          const nc = extractNChallenge(u);
          if (nc) {
            const solvedN = nMap.get(nc) || '';
            if (!solvedN) {
              // Never emit an unsolved n= throttled URL (~40 KB/s) into the player.
              o['url'] = '';
              continue;
            }
            u = replaceNChallenge(u, solvedN);
          }
          o['url'] = u;
        }
      }
    }
  }

  private static async callPlayerEndpoint(
    def: LocalSolverClientDef,
    videoId: string,
    cookie: string,
    sts: number,
    visitorData: string
  ): Promise<PlayerHttpOutcome> {
    const clientObj: Record<string, Object> = {};
    clientObj['clientName'] = def.name;
    clientObj['clientVersion'] = def.clientVersion;
    clientObj['hl'] = 'en';
    clientObj['gl'] = 'US';
    if (!def.useCookie && visitorData) {
      clientObj['visitorData'] = visitorData;
    }
    if (def.deviceMake) clientObj['deviceMake'] = def.deviceMake;
    if (def.deviceModel) clientObj['deviceModel'] = def.deviceModel;
    if (def.osName) clientObj['osName'] = def.osName;
    if (def.osVersion) clientObj['osVersion'] = def.osVersion;
    if (def.androidSdkVersion > 0) clientObj['androidSdkVersion'] = def.androidSdkVersion;

    const ctxObj: Record<string, Object> = {};
    ctxObj['client'] = clientObj;

    const payload: Record<string, Object> = {};
    payload['context'] = ctxObj;
    payload['videoId'] = videoId;
    payload['contentCheckOk'] = true;
    payload['racyCheckOk'] = true;
    if (def.useSts && sts > 0) {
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
    if (def.sendWebOrigin) {
      headers['Origin'] = YT_ORIGIN;
      headers['X-Origin'] = YT_ORIGIN;
      headers['Referer'] = YT_ORIGIN + '/';
    }
    if (!def.useCookie && visitorData) {
      headers['X-Goog-Visitor-Id'] = visitorData;
    }
    if (def.useCookie && cookie) {
      headers['Cookie'] = cookie;
      headers['X-Goog-AuthUser'] = '0';
      const auth = await buildYouTubeSapisidAuthHeader(cookie, YT_ORIGIN);
      if (auth) {
        headers['Authorization'] = auth;
      }
    }

    const resp = await HttpPool.requestText(
      'youtube',
      YT_ORIGIN + '/youtubei/v1/player?prettyPrint=false',
      http.RequestMethod.POST,
      headers,
      JSON.stringify(payload),
      PLAYER_CONNECT_TIMEOUT_MS,
      PLAYER_READ_TIMEOUT_MS
    );
    if (resp.status < 200 || resp.status >= 300 || !resp.body) {
      return { status: resp.status };
    }
    return { status: resp.status, data: JSON.parse(resp.body) as JsonObj };
  }

  private static buildCandidateFromPlayerJson(
    videoId: string,
    maxHeight: number,
    data: JsonObj
  ): BuiltStreamCandidate | undefined {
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
    const microformat = asObj(data['microformat']);
    const playerMicroformat = asObj(microformat?.['playerMicroformatRenderer']);
    const liveDetails = asObj(playerMicroformat?.['liveBroadcastDetails']);
    const isLiveNow = asBool(liveDetails?.['isLiveNow']);
    const isLive = asBool(vd?.['isLive']) || isLiveNow || (asBool(vd?.['isLiveContent']) && durationSec === 0);
    const rawHls = asStr(sd['hlsManifestUrl']).trim();
    const hlsUrl = isLive && isDirectPlayableUrl(rawHls) ? rawHls : '';
    if (isLive && !hlsUrl) {
      return undefined;
    }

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

    const trackingObj = asObj(data['playbackTracking']);
    const playbackTrackingUrl = safeStatsTrackingUrl(asStr(asObj(trackingObj?.['videostatsPlaybackUrl'])?.['baseUrl']));
    const watchtimeTrackingUrl = safeStatsTrackingUrl(asStr(asObj(trackingObj?.['videostatsWatchtimeUrl'])?.['baseUrl']));

    if (isLive && hlsUrl) {
      return {
        manifest: {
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
          playbackTrackingUrl,
          watchtimeTrackingUrl,
          fromCache: false
        },
        formatWidths: new Map<number, number>(),
        audioCandidates: []
      };
    }

    if (!isLive && videoTracks.length === 0 && muxedTracks.length === 0 && isDirectPlayableUrl(rawHls)) {
      return {
        manifest: {
          id: videoId,
          title,
          channel,
          durationSec: 0,
          isLive: true,
          hlsUrl: rawHls,
          videoUrl: '',
          audioUrl: '',
          muxedUrl: '',
          playUrl: rawHls,
          height: 1080,
          aspect: 16 / 9,
          formats: [],
          playbackTrackingUrl,
          watchtimeTrackingUrl,
          fromCache: false
        },
        formatWidths: new Map<number, number>(),
        audioCandidates: []
      };
    }

    audioTracks.sort((a: ParsedFormatTrack, b: ParsedFormatTrack): number => {
      return scoreAudioCandidate(b.audioIsDefault, b.hasAudioTrackMeta, b.mimeType, b.acodec, b.bitrate) -
        scoreAudioCandidate(a.audioIsDefault, a.hasAudioTrackMeta, a.mimeType, a.acodec, a.bitrate);
    });
    const bestAudio = audioTracks.length > 0 ? audioTracks[0] : undefined;

    const byHeight = new Map<number, ParsedFormatTrack>();
    for (let i = 0; i < videoTracks.length; i++) {
      const t = videoTracks[i];
      if (t.height <= 0) continue;
      const existing = byHeight.get(t.height);
      if (!existing) {
        byHeight.set(t.height, t);
      } else {
        const sNew = scoreVideoCandidate(t.mimeType, t.vcodec, t.fps, t.bitrate);
        const sOld = scoreVideoCandidate(existing.mimeType, existing.vcodec, existing.fps, existing.bitrate);
        if (sNew > sOld) {
          byHeight.set(t.height, t);
        }
      }
    }

    const formats: BridgeStreamFormat[] = [];
    const formatWidths = new Map<number, number>();
    const heights = Array.from(byHeight.keys()).sort((a: number, b: number) => b - a);
    if (bestAudio) {
      for (let i = 0; i < heights.length && formats.length < 8; i++) {
        const h = heights[i];
        const vt = byHeight.get(h);
        if (!vt) continue;
        if (vt.width > 0) {
          formatWidths.set(h, vt.width);
        }
        const fpsLabel = vt.fps >= 50 ? Math.round(vt.fps).toString() : '';
        formats.push({
          height: h,
          fps: vt.fps,
          label: h.toString() + 'p' + fpsLabel,
          videoUrl: vt.url,
          audioUrl: bestAudio.url,
          vcodec: vt.mimeType || vt.vcodec,
          acodec: bestAudio.mimeType || bestAudio.acodec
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
      const mh = bestMuxed.height || 360;
      if (bestMuxed.width > 0) {
        formatWidths.set(mh, bestMuxed.width);
      }
      formats.push({
        height: mh,
        fps: bestMuxed.fps,
        label: mh.toString() + 'p',
        videoUrl: bestMuxed.url,
        audioUrl: '',
        vcodec: bestMuxed.mimeType || bestMuxed.vcodec,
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
    const audioUrl = selectedFmt?.audioUrl || (bestAudio?.url || '');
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
      manifest: {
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
        playbackTrackingUrl,
        watchtimeTrackingUrl,
        fromCache: false
      },
      formatWidths,
      audioCandidates: audioTracks.slice(0, 6)
    };
  }

  private static async probeSingleByte(
    targetUrl: string,
    bytePos: number,
    def: LocalSolverClientDef,
    cookieHeader: string
  ): Promise<number> {
    if (!targetUrl || bytePos < 0) return 206;
    try {
      const headers = buildUpstreamMediaHeaders(
        targetUrl,
        def.userAgent,
        cookieHeader,
        def.sendWebOrigin,
        'bytes=' + bytePos.toString() + '-' + bytePos.toString()
      );
      const resp = await HttpPool.requestArrayBuffer(
        'youtube',
        targetUrl,
        http.RequestMethod.GET,
        headers,
        LATE_PROBE_TIMEOUT_MS,
        LATE_PROBE_TIMEOUT_MS
      );
      if (resp.status === 206 || resp.status === 200) {
        const ct = (resp.headers['content-type'] || '').toLowerCase().trim();
        if (ct.startsWith('text/html') || ct.startsWith('application/json') ||
          ct.startsWith('application/xml') || ct.includes('mpegurl')) {
          hilog.warn(0, TAG, '%{public}s probe rejected poison HTTP %{public}d (ct=%{public}s @ %{public}d)',
            def.key, resp.status, ct, bytePos);
          return 403;
        }
      }
      return resp.status;
    } catch (_) {
      // Transient network errors shouldn't misclassify as 403 PO-token cutoff
      return 0;
    }
  }

  /**
   * Probes a single byte past YouTube's ~60-65s GVS PO-Token cutoff on both video and audio.
   * Rejects clients that return 206 for the first minute and 403 thereafter (e.g. non-Premium
   * WEB_CREATOR or IOS without PO Token), and automatically swaps blocked audio tracks to
   * verified alternate audio tracks (matching `bridge/src/fastTvSolver.mjs#_verifyVodPastCutoff`).
   */
  private static async verifyVodPastCutoff(
    built: BuiltStreamCandidate,
    def: LocalSolverClientDef,
    cookieHeader: string
  ): Promise<boolean> {
    const manifest = built.manifest;
    if (manifest.isLive) return true;
    const dur = manifest.durationSec;
    const vClen = parseClenFromUrl(manifest.videoUrl);
    const aClen = parseClenFromUrl(manifest.audioUrl);
    const shouldCheck = dur >= LATE_CUTOFF_MIN_DURATION_SEC || aClen > 1200 * 1024;
    if (!shouldCheck) {
      // Quick byte-0 probe on short videos' separate audio track to catch immediate 403 silent streams.
      if (manifest.audioUrl) {
        const shortAudioStatus = await LocalStreamSolver.probeSingleByte(manifest.audioUrl, 0, def, cookieHeader);
        if (shortAudioStatus === 403) {
          hilog.warn(0, TAG, '%{public}s rejected by byte-0 audio probe (HTTP 403, dur=%{public}ds)', def.key, dur);
          return false;
        }
      }
      return true;
    }

    const vPos = computeLateProbeByte(vClen, dur);
    const aPos = computeLateProbeByte(aClen, dur);

    const probes = await Promise.all([
      manifest.videoUrl && vPos > 0
        ? LocalStreamSolver.probeSingleByte(manifest.videoUrl, vPos, def, cookieHeader)
        : Promise.resolve(206),
      manifest.audioUrl && aPos > 0
        ? LocalStreamSolver.probeSingleByte(manifest.audioUrl, aPos, def, cookieHeader)
        : Promise.resolve(206)
    ]);
    const vStatus = probes[0];
    const aStatus = probes[1];

    if (vStatus === 403) {
      hilog.warn(0, TAG, '%{public}s rejected by late-byte video probe (HTTP 403 @ %{public}d/%{public}d, dur=%{public}ds)',
        def.key, vPos, vClen, dur);
      return false;
    }

    if (aStatus === 403 && built.audioCandidates.length > 1) {
      const altList: ParsedFormatTrack[] = [];
      for (let i = 1; i < built.audioCandidates.length && altList.length < MAX_ALT_AUDIO_PROBES; i++) {
        const alt = built.audioCandidates[i];
        if (alt.url && alt.url !== manifest.audioUrl) {
          altList.push(alt);
        }
      }
      const statuses = await Promise.all(altList.map(async (alt: ParsedFormatTrack): Promise<number> => {
        const altClen = alt.contentLength || parseClenFromUrl(alt.url);
        const altPos = computeLateProbeByte(altClen, dur);
        return altPos > 0 ? await LocalStreamSolver.probeSingleByte(alt.url, altPos, def, cookieHeader) : 206;
      }));
      for (let i = 0; i < altList.length; i++) {
        const alt = altList[i];
        const altStatus = statuses[i];
        if (altStatus === 206 || altStatus === 200) {
          manifest.audioUrl = alt.url;
          for (let j = 0; j < manifest.formats.length; j++) {
            manifest.formats[j].audioUrl = alt.url;
            manifest.formats[j].acodec = alt.mimeType || alt.acodec || manifest.formats[j].acodec;
          }
          hilog.warn(0, TAG, '%{public}s switched to verified audio itag=%{public}d (HTTP %{public}d)',
            def.key, alt.itag, altStatus);
          return true;
        }
      }
      hilog.warn(0, TAG, '%{public}s rejected by late-byte audio probe (HTTP 403 @ %{public}d/%{public}d, dur=%{public}ds)',
        def.key, aPos, aClen, dur);
      return false;
    }

    if (aStatus === 403) {
      hilog.warn(0, TAG, '%{public}s rejected by late-byte audio probe (HTTP 403 @ %{public}d/%{public}d, dur=%{public}ds)',
        def.key, aPos, aClen, dur);
      return false;
    }

    return true;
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
          contentLength: asNum(o['contentLength']) || parseClenFromUrl(url),
          mimeType: asStr(o['mimeType'])
        };
        out.set(url, meta);
      }
    }
    return out;
  }

  private static async wrapManifestViaProxy(
    manifest: BridgeStreamManifest,
    def: LocalSolverClientDef,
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
        playbackTrackingUrl: manifest.playbackTrackingUrl,
        watchtimeTrackingUrl: manifest.watchtimeTrackingUrl,
        fromCache: manifest.fromCache
      };
    }
    let useNativeEngine = false;
    try {
      useNativeEngine = playerBridge.supportsNativeStreamEngine();
    } catch (_) {
      useNativeEngine = false;
    }
    const wrapUrl = async (rawUrl: string): Promise<string> => {
      if (!rawUrl || !rawUrl.startsWith('https://')) {
        return rawUrl;
      }
      const meta = metaMap.get(rawUrl);
      const clen = meta?.contentLength ?? parseClenFromUrl(rawUrl);
      const mime = meta?.mimeType ?? '';
      if (useNativeEngine) {
        try {
          const nativeUri = playerBridge.registerNativeStream(
            rawUrl,
            def.userAgent,
            clen,
            mime,
            def.sendWebOrigin ? cookieHeader : '',
            def.sendWebOrigin
          );
          if (nativeUri && nativeUri.startsWith('ytlocal://')) {
            return nativeUri;
          }
        } catch (_) {}
      }
      return await LocalMediaProxy.registerStream(
        rawUrl,
        def.userAgent,
        clen,
        mime,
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
      playbackTrackingUrl: manifest.playbackTrackingUrl,
      watchtimeTrackingUrl: manifest.watchtimeTrackingUrl,
      fromCache: manifest.fromCache
    };
  }

  private static async verifyLiveHlsManifest(
    hlsUrl: string,
    def: LocalSolverClientDef,
    cookieHeader: string
  ): Promise<boolean> {
    if (!hlsUrl || !isDirectPlayableUrl(hlsUrl)) {
      return false;
    }
    const client = http.createHttp();
    const decoder = new util.TextDecoder();
    const chunks: Uint8Array[] = [];
    let gotBytes = 0;
    let abortedByProbe = false;
    let httpStatus = 0;
    try {
      client.on('dataReceive', (data: ArrayBuffer) => {
        if (abortedByProbe || !data || data.byteLength === 0) {
          return;
        }
        const take = Math.min(data.byteLength, Math.max(0, 4096 - gotBytes));
        if (take > 0) {
          chunks.push(new Uint8Array(data.slice(0, take)));
          gotBytes += take;
        }
        if (gotBytes >= 512) {
          abortedByProbe = true;
          try {
            client.destroy();
          } catch (_) {}
        }
      });
      const headers = buildUpstreamMediaHeaders(hlsUrl, def.userAgent, cookieHeader, def.sendWebOrigin);
      httpStatus = await client.requestInStream(hlsUrl, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 3500,
        readTimeout: LIVE_PROBE_TIMEOUT_MS
      });
    } catch (_) {
      // Transient network errors / timeouts should not falsely reject a valid client.
    } finally {
      try {
        client.off('dataReceive');
        client.destroy();
      } catch (_) {}
    }
    if (!abortedByProbe && (httpStatus === 400 || httpStatus === 401 || httpStatus === 403 ||
      httpStatus === 404 || httpStatus === 410 || httpStatus >= 500)) {
      hilog.warn(0, TAG, '%{public}s live HLS probe rejected HTTP %{public}d', def.key, httpStatus);
      return false;
    }
    if (gotBytes > 0) {
      const merged = new Uint8Array(gotBytes);
      let off = 0;
      for (let i = 0; i < chunks.length; i++) {
        merged.set(chunks[i], off);
        off += chunks[i].byteLength;
      }
      const head = decoder.decodeToString(merged).trimStart();
      if (!head.startsWith('#EXTM3U')) {
        hilog.warn(0, TAG, '%{public}s live HLS probe rejected non-EXTM3U body (http=%{public}d)', def.key, httpStatus);
        return false;
      }
      if (/#EXT-X-(?:SESSION-)?KEY:(?!METHOD=NONE(?:,|\r?$))/m.test(head)) {
        hilog.warn(0, TAG, '%{public}s live HLS probe rejected encrypted manifest', def.key);
        return false;
      }
    } else if (!abortedByProbe && httpStatus >= 200 && httpStatus < 300) {
      hilog.warn(0, TAG, '%{public}s live HLS probe rejected empty manifest', def.key);
      return false;
    }
    return true;
  }

  private static async tryClientOnce(
    def: LocalSolverClientDef,
    videoId: string,
    cappedHeight: number,
    cookie: string,
    visitorData: string,
    ejsState: EjsPlayerState | undefined,
    retried: boolean
  ): Promise<CachedBaseManifest | undefined> {
    if (LocalStreamSolver.isClientCooledDown(def.key)) {
      return undefined;
    }
    const outcome = await LocalStreamSolver.callPlayerEndpoint(def, videoId, cookie, ejsState?.sts ?? 0, visitorData);
    if (!outcome.data) {
      if (!retried && !def.useCookie && outcome.status === 400) {
        const freshVd = await LocalYouTubeVisitor.ensure(true);
        if (freshVd && freshVd !== visitorData) {
          return await LocalStreamSolver.tryClientOnce(def, videoId, cappedHeight, cookie, freshVd, ejsState, true);
        }
      }
      throw new Error(def.key + ' HTTP ' + outcome.status.toString());
    }
    const data = outcome.data;
    const playability = asObj(data['playabilityStatus']);
    const status = asStr(playability?.['status']).toUpperCase();
    const reason = asStr(playability?.['reason']);
    if (status && status !== 'OK') {
      if (!retried && !def.useCookie && status === 'LOGIN_REQUIRED') {
        const freshVd = await LocalYouTubeVisitor.ensure(true);
        if (freshVd && freshVd !== visitorData) {
          return await LocalStreamSolver.tryClientOnce(def, videoId, cappedHeight, cookie, freshVd, ejsState, true);
        }
      }
      if (/not a bot|sign in to confirm|page needs to be reloaded/i.test(reason)) {
        LocalStreamSolver.coolDownClient(def.key, reason.slice(0, 60));
      }
      hilog.warn(0, TAG, '%{public}s playability rejected id=%{public}s status=%{public}s reason=%{public}s',
        def.key, videoId, status, reason.slice(0, 80));
      return undefined;
    }
    // Seed LocalCaptionClient directly from this /player response so captions need 0 extra POSTs.
    try {
      LocalCaptionClient.seedCatalogFromPlayerJson(videoId, data, effectiveYouTubeLanguage(), effectiveContentRegion());
    } catch (_) {}

    if (def.needsEjs && ejsState) {
      try {
        await LocalStreamSolver.decipherStreamingData(data, ejsState);
      } catch (decErr) {
        if (!retried) {
          const freshState = await LocalStreamSolver.ensureEjsReady(def.playerVariant || 'tv', true);
          if (freshState) {
            return await LocalStreamSolver.tryClientOnce(def, videoId, cappedHeight, cookie, visitorData, freshState, true);
          }
        }
        const sdCheck = asObj(data['streamingData']);
        const vdCheck = asObj(data['videoDetails']);
        const rawHlsCheck = asStr(sdCheck?.['hlsManifestUrl']).trim();
        const mfLiveNow = asBool(asObj(asObj(asObj(data['microformat'])?.['playerMicroformatRenderer'])?.['liveBroadcastDetails'])?.['isLiveNow']);
        const isLiveCheck = asBool(vdCheck?.['isLive']) || mfLiveNow || (asBool(vdCheck?.['isLiveContent']) && asNum(vdCheck?.['lengthSeconds']) === 0);
        if (isLiveCheck && isDirectPlayableUrl(rawHlsCheck)) {
          hilog.warn(0, TAG, '%{public}s live HLS decipher failed; trying raw manifest probe: %{public}s',
            def.key, String((decErr as Error)?.message || decErr));
        } else {
          throw decErr instanceof Error ? decErr : new Error(String(decErr));
        }
      }
    }

    const built = LocalStreamSolver.buildCandidateFromPlayerJson(videoId, cappedHeight, data);
    if (!built) {
      return undefined;
    }

    if (built.manifest.isLive) {
      const liveOk = await LocalStreamSolver.verifyLiveHlsManifest(built.manifest.hlsUrl, def, cookie);
      if (!liveOk) {
        return undefined;
      }
    } else {
      const passedLateCheck = await LocalStreamSolver.verifyVodPastCutoff(built, def, cookie);
      if (!passedLateCheck) {
        if (def.cooldownOnLate403) {
          LocalStreamSolver.coolDownClient(def.key, 'GVS 403 past 60s cutoff');
        }
        return undefined;
      }
    }

    const metaMap = LocalStreamSolver.collectUrlMeta(data);
    const wrapped = await LocalStreamSolver.wrapManifestViaProxy(built.manifest, def, cookie, metaMap);
    return {
      at: Date.now(),
      clientKey: def.key,
      manifest: wrapped,
      formatWidths: built.formatWidths
    };
  }

  private static async resolveBase(
    videoId: string,
    cappedHeight: number,
    forceRefresh: boolean
  ): Promise<CachedBaseManifest> {
    if (forceRefresh) {
      LocalStreamSolver.cache.delete(videoId);
    } else {
      const cached = LocalStreamSolver.cache.get(videoId);
      if (cached && Date.now() - cached.at < LocalStreamSolver.streamCacheTtlMs(cached) && LocalStreamSolver.hasLiveProxyTokens(cached)) {
        return cached;
      }
      if (cached) {
        LocalStreamSolver.cache.delete(videoId);
      }
      const existing = LocalStreamSolver.inFlight.get(videoId);
      if (existing) {
        return await existing;
      }
    }

    const task = (async (): Promise<CachedBaseManifest> => {
      const cookie = QtubeQidService.readLocalYouTubeCookies();
      const signedIn = isSignedInYouTubeCookie(cookie);
      let visitorData = LocalYouTubeVisitor.peek();
      const ensureVisitor = async (): Promise<string> => {
        if (!visitorData) {
          visitorData = await LocalYouTubeVisitor.ensure(false).catch(() => '');
        }
        return visitorData;
      };
      const baseCandidates = buildLocalSolverClients(signedIn);
      // Fast-path ordering: defer clients requiring a cold EJS player behind fast non-EJS clients
      // while warming EJS in background so logged-out startup avoids 3-10s stalls on tv-player-ias.js.
      // When signed in, keep ANDROID_VR behind signed-in EJS clients so Premium/age-gated/members-only
      // videos still have room to try authenticated clients before the final cookieless fallback.
      const isEjsWarm = (variant: string): boolean => {
        const key = variant === 'tcl' ? 'tcl' : 'tv';
        const st = LocalStreamSolver.ejsStates.get(key) ?? (key === 'tcl' ? LocalStreamSolver.ejsStates.get('tv') : undefined);
        return st !== undefined && (Date.now() - st.savedAt < PLAYER_CACHE_TTL_MS);
      };
      const fastCookieless: LocalSolverClientDef[] = [];
      const warmEjs: LocalSolverClientDef[] = [];
      const coldEjs: LocalSolverClientDef[] = [];
      const tailFallback: LocalSolverClientDef[] = [];
      let triggeredWarm = false;
      for (let i = 0; i < baseCandidates.length; i++) {
        const c = baseCandidates[i];
        if (c.needsEjs && !isEjsWarm(c.playerVariant || 'tv')) {
          coldEjs.push(c);
          if (!triggeredWarm) {
            triggeredWarm = true;
            LocalStreamSolver.ensureEjsReady(c.playerVariant || 'tv', false).catch(() => {});
          }
        } else if (c.needsEjs) {
          warmEjs.push(c);
        } else if ((signedIn && c.key === 'ANDROID_VR') || c.key === 'IOS') {
          tailFallback.push(c);
        } else {
          fastCookieless.push(c);
        }
      }
      const candidates: LocalSolverClientDef[] = coldEjs.length > 0 && fastCookieless.length > 0
        ? fastCookieless.concat(warmEjs, coldEjs, tailFallback)
        : baseCandidates.slice();

      let lastErr = 'No direct stream available';
      const t0 = Date.now();
      const budgetMs = signedIn ? SIGNED_IN_RESOLVE_BUDGET_MS : RESOLVE_BUDGET_MS;
      const deadline = t0 + budgetMs;
      const ejsFailedVariants = new Set<string>();
      let triedCookieless = false;
      for (let i = 0; i < candidates.length; i++) {
        const def = candidates[i];
        if (LocalStreamSolver.isClientCooledDown(def.key)) {
          continue;
        }
        if (Date.now() >= deadline) {
          if (!def.useCookie && !def.needsEjs && !triedCookieless) {
            // Allow one fast non-EJS cookieless fallback even if earlier EJS init ate the budget.
          } else {
            lastErr = 'resolve budget exhausted (' + budgetMs.toString() + 'ms)';
            break;
          }
        }
        try {
          let ejsState: EjsPlayerState | undefined = undefined;
          if (def.needsEjs) {
            const variant = def.playerVariant || 'tv';
            if (ejsFailedVariants.has(variant)) {
              lastErr = def.key + ': EJS solver unavailable';
              continue;
            }
            const remainingForEjs = Math.max(0, deadline - Date.now());
            if (remainingForEjs < 1500) {
              lastErr = def.key + ': insufficient budget for EJS warmup';
              continue;
            }
            let ejsTimer: number = -1;
            const timeoutEjs = new Promise<EjsPlayerState | undefined>(resolve => {
              ejsTimer = setTimeout(() => {
                ejsTimer = -1;
                resolve(undefined);
              }, remainingForEjs);
            });
            const ejsPromise = LocalStreamSolver.ensureEjsReady(variant, false).finally(() => {
              if (ejsTimer >= 0) {
                clearTimeout(ejsTimer);
                ejsTimer = -1;
              }
            });
            ejsState = await Promise.race([ejsPromise, timeoutEjs]);
            if (!ejsState) {
              ejsFailedVariants.add(variant);
              lastErr = def.key + ': EJS solver unavailable';
              continue;
            }
          }
          const vd = def.useCookie ? '' : await ensureVisitor();
          if (!def.useCookie) {
            triedCookieless = true;
          }
          const resolved = await LocalStreamSolver.tryClientOnce(
            def,
            videoId,
            cappedHeight,
            cookie,
            vd,
            ejsState,
            false
          );
          if (resolved) {
            LocalStreamSolver.clearClientCooldown(def.key);
            LocalStreamSolver.putCache(videoId, resolved);
            hilog.warn(0, TAG, 'Solved id=%{public}s via=%{public}s %{public}dp live=%{public}s fmts=%{public}d in %{public}dms',
              videoId, def.key, resolved.manifest.height, resolved.manifest.isLive ? '1' : '0',
              resolved.manifest.formats.length, Date.now() - t0);
            return resolved;
          }
          lastErr = def.key + ': rejected or empty streamingData';
        } catch (err) {
          lastErr = def.key + ': ' + String((err as Error)?.message || err);
        }
      }
      throw new Error('LocalStreamSolver failed: ' + lastErr);
    })();

    LocalStreamSolver.inFlight.set(videoId, task);
    try {
      return await task;
    } finally {
      if (LocalStreamSolver.inFlight.get(videoId) === task) {
        LocalStreamSolver.inFlight.delete(videoId);
      }
    }
  }

  static async resolveStream(
    videoId: string,
    maxHeight: number = 1080,
    forceRefresh: boolean = false,
    autoWarmHead: boolean = true
  ): Promise<BridgeStreamManifest> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanHeight = Math.max(144, Math.min(2160, Math.round(maxHeight || 1080)));
    if (!forceRefresh) {
      const cached = LocalStreamSolver.getCachedManifest(videoId, cleanHeight);
      if (cached) {
        if (autoWarmHead && !cached.isLive) {
          LocalStreamSolver.scheduleDirectHeadWarm(cached);
        }
        return cached;
      }
    }
    const base = await LocalStreamSolver.resolveBase(videoId, cleanHeight, forceRefresh);
    const projected = projectManifestForHeight(base, cleanHeight, false);
    if (autoWarmHead && !projected.isLive) {
      LocalStreamSolver.scheduleDirectHeadWarm(projected);
    }
    return projected;
  }

  /**
   * Matches Cloud `youtubeEngine.mjs#resolveStream` v1.3.19: fire-and-forget RAM head warm
   * (512 KiB video + 256 KiB audio) on every direct VOD resolve so libmpv gets immediate byte-0 bursts.
   */
  private static scheduleDirectHeadWarm(manifest: BridgeStreamManifest): void {
    if (manifest.isLive) {
      return;
    }
    const vTarget = manifest.videoUrl || manifest.muxedUrl;
    const aTarget = manifest.audioUrl;
    if (vTarget && vTarget.startsWith('ytlocal://')) {
      try { playerBridge.warmNativeStreamHead(vTarget, DIRECT_RESOLVE_WARM_BYTES); } catch (_) {}
    } else if (vTarget && vTarget.startsWith('http://127.0.0.1:')) {
      LocalMediaProxy.warmHeadByProxyUrl(vTarget, DIRECT_RESOLVE_WARM_BYTES).catch(() => {});
    }
    if (aTarget && aTarget.startsWith('ytlocal://')) {
      try { playerBridge.warmNativeStreamHead(aTarget, DIRECT_AUDIO_WARM_BYTES); } catch (_) {}
    } else if (aTarget && aTarget.startsWith('http://127.0.0.1:')) {
      LocalMediaProxy.warmHeadByProxyUrl(aTarget, DIRECT_AUDIO_WARM_BYTES).catch(() => {});
    }
  }

  private static async warmManifestHead(manifest: BridgeStreamManifest, warmBytes: number): Promise<void> {
    if (manifest.isLive || warmBytes <= 0) {
      return;
    }
    const vTarget = manifest.videoUrl || manifest.muxedUrl;
    const aTarget = manifest.audioUrl;
    const audioWarm = Math.min(warmBytes, MAX_AUDIO_WARM_BYTES);
    const jobs: Promise<void>[] = [];
    if (vTarget && vTarget.startsWith('ytlocal://')) {
      try { playerBridge.warmNativeStreamHead(vTarget, warmBytes); } catch (_) {}
    } else if (vTarget && vTarget.startsWith('http://127.0.0.1:')) {
      jobs.push(LocalMediaProxy.warmHeadByProxyUrl(vTarget, warmBytes));
    }
    if (aTarget && aTarget.startsWith('ytlocal://')) {
      try { playerBridge.warmNativeStreamHead(aTarget, audioWarm); } catch (_) {}
    } else if (aTarget && aTarget.startsWith('http://127.0.0.1:')) {
      jobs.push(LocalMediaProxy.warmHeadByProxyUrl(aTarget, audioWarm));
    }
    if (jobs.length > 0) {
      await Promise.all(jobs).catch(() => {});
    }
  }

  /**
   * Matches `bridge/src/youtubeEngine.mjs#preloadStreams`:
   * resolves up to 12 IDs with 5 concurrent workers, warms the nearest 2 Shorts synchronously
   * for instant swipe TTFB, and warms remaining entries asynchronously in background.
   */
  static async preloadBatch(
    ids: string[],
    maxHeight: number = 1080,
    warmBytes: number = DEFAULT_WARM_BYTES
  ): Promise<Record<string, BridgeStreamManifest>> {
    const cleanHeight = Math.max(360, Math.min(2160, Math.round(maxHeight || 1080)));
    const clampedWarm = Math.max(0, Math.min(MAX_WARM_BYTES, Math.round(warmBytes)));
    const cleanIds: string[] = [];
    for (let i = 0; i < ids.length && cleanIds.length < 12; i++) {
      const id = (ids[i] || '').trim();
      if (VIDEO_ID_RE.test(id) && !cleanIds.includes(id)) {
        cleanIds.push(id);
      }
    }
    const out: Record<string, BridgeStreamManifest> = {};
    if (cleanIds.length === 0) {
      return out;
    }

    const warmQueue: WarmQueueItem[] = [];
    let idx = 0;
    const playingNow = LocalStreamSolver.isPlaybackBusy();
    const workerCount = Math.min(playingNow ? 2 : 4, cleanIds.length);
    const workers: Promise<void>[] = [];
    for (let w = 0; w < workerCount; w++) {
      workers.push((async () => {
        while (idx < cleanIds.length) {
          const myPos = idx++;
          const vid = cleanIds[myPos];
          try {
            const m = await LocalStreamSolver.resolveStream(vid, cleanHeight, false, false);
            out[vid] = m;
            if (clampedWarm > 0 && !m.isLive) {
              warmQueue.push({ idx: myPos, manifest: m });
            }
          } catch (_) {}
        }
      })());
    }
    await Promise.all(workers);

    warmQueue.sort((a: WarmQueueItem, b: WarmQueueItem): number => a.idx - b.idx);
    const immediate = warmQueue.slice(0, 2);
    const deferred = warmQueue.slice(2);
    if (immediate.length > 0) {
      await Promise.all(immediate.map((item: WarmQueueItem): Promise<void> =>
        LocalStreamSolver.warmManifestHead(item.manifest, clampedWarm)
      )).catch(() => {});
    }
    if (deferred.length > 0) {
      setTimeout(() => {
        let dIdx = 0;
        const bgWorkers = Math.min(LocalStreamSolver.isPlaybackBusy() ? 1 : 2, deferred.length);
        const bgList: Promise<void>[] = [];
        for (let b = 0; b < bgWorkers; b++) {
          bgList.push((async () => {
            while (dIdx < deferred.length) {
              const item = deferred[dIdx++];
              await LocalStreamSolver.warmManifestHead(item.manifest, clampedWarm).catch(() => {});
            }
          })());
        }
        Promise.all(bgList).catch(() => {});
      }, 0);
    }
    return out;
  }

  /**
   * Fire-and-forget background prefetch after Home / Shorts feeds load
   * (matches `bridge/src/youtubeEngine.mjs#_prefetchStreams`), yielding automatically
   * while a video is actively playing so software decoding and audio sync are never starved.
   */
  static prefetchIds(
    ids: string[],
    maxCount: number = 4,
    warmHeadCount: number = 2,
    warmBytes: number = 512 * 1024,
    maxHeight?: number
  ): void {
    if (LocalStreamSolver.isPlaybackBusy()) {
      return;
    }
    const targetHeight = (typeof maxHeight === 'number' && maxHeight >= 144)
      ? Math.min(2160, Math.round(maxHeight))
      : resolvePreferredPlaybackHeight(readBridgeConfigFromStorage().maxHeight);
    const targets: string[] = [];
    for (let i = 0; i < ids.length && targets.length < maxCount; i++) {
      const id = (ids[i] || '').trim();
      if (VIDEO_ID_RE.test(id) && !LocalStreamSolver.prefetchInFlight.has(id) && !targets.includes(id)) {
        targets.push(id);
      }
    }
    if (targets.length === 0) {
      return;
    }
    setTimeout(() => {
      if (LocalStreamSolver.isPlaybackBusy()) {
        return;
      }
      let cursor = 0;
      const workers = Math.min(2, targets.length);
      const list: Promise<void>[] = [];
      for (let w = 0; w < workers; w++) {
        list.push((async () => {
          while (cursor < targets.length) {
            if (LocalStreamSolver.isPlaybackBusy()) {
              break;
            }
            const pos = cursor++;
            const vid = targets[pos];
            let manifest = LocalStreamSolver.getCachedManifest(vid, targetHeight);
            if (!manifest && !LocalStreamSolver.prefetchInFlight.has(vid)) {
              LocalStreamSolver.prefetchInFlight.add(vid);
              try {
                manifest = await LocalStreamSolver.resolveStream(vid, targetHeight, false, false);
              } catch (_) {
                // Best-effort background warmup only
              } finally {
                LocalStreamSolver.prefetchInFlight.delete(vid);
              }
            }
            if (LocalStreamSolver.isPlaybackBusy()) {
              break;
            }
            if (manifest && pos < warmHeadCount && !manifest.isLive) {
              await LocalStreamSolver.warmManifestHead(manifest, warmBytes).catch(() => {});
            }
          }
        })());
      }
      Promise.all(list).catch(() => {});
    }, 0);
  }
}
