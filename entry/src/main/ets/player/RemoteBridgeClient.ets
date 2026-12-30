import { http } from '@kit.NetworkKit';
import { HttpPool } from './HttpPool';
import { tr, trf } from '../i18n/UiLanguage';
import { HomeCard, HomeSnapshot } from '../feed/HomeSnapshot';
import { BrowseLink, BrowseSnapshot } from '../feed/NativeBrowseData';
import { WatchDetails, WebComment } from './WatchDetails';
import { MessageRun } from './MessageRuns';
import { resolveCommentEmojiRuns } from './LocalApiHelpers';
import {
  BridgeConfig,
  buildBridgeMediaProxyUrl,
  isBridgeConfigured,
  normalizeBridgeUrl,
  readBridgeConfigFromStorage
} from './BridgePreferences';
import { LocalInnerTubeClient } from './LocalInnerTubeClient';
import { LocalStreamSolver } from './LocalStreamSolver';
import { LocalCaptionClient } from './LocalCaptionClient';
import { effectiveContentRegion, effectiveYouTubeLanguage, resolvePreferredPlaybackHeight } from './PlaybackPreferences';
import { QtubeQidService } from '../qid/QtubeQidService';

type JsonObj = Record<string, Object | null | undefined>;

export interface BridgeLocale {
  hl: string;
  gl: string;
}

export function parseBridgeLocale(query: string): BridgeLocale {
  let hl = effectiveYouTubeLanguage();
  let gl = effectiveContentRegion();
  const parts = (query || '').split('&');
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const k = parts[i].slice(0, eq);
    const v = decodeURIComponent(parts[i].slice(eq + 1));
    if (k === 'hl' && v) hl = v;
    if (k === 'gl' && v) gl = v;
  }
  return { hl, gl };
}

export interface BridgeAccountSummary {
  name: string;
  handle: string;
  avatar: string;
}

export interface BridgeVaultSummary {
  qidBound: boolean;
  qidSub: string;
  qidName: string;
  qidEmail: string;
  qidAvatar: string;
  boundAt: number;
  hasCookie: boolean;
  account?: BridgeAccountSummary;
  proxyMedia: boolean;
  maxHeight: number;
  updatedAt: number;
  sourceDevice: string;
}

export interface BridgeStatusInfo {
  ok: boolean;
  service: string;
  version: string;
  otaCapable: boolean;
  otaActive: boolean;
  domain: string;
  httpsConfigured: boolean;
  uptimeSec: number;
  nodeRssMb: number;
  signedIn: boolean;
  ytDlpVersion: string;
  feedCacheEntries: number;
  streamCacheEntries: number;
  lastError: string;
  tokenRole: string;
  activeTokenLabel: string;
  clientTokenCount: number;
  capabilities: string[];
  vault?: BridgeVaultSummary;
}

export interface BridgeClientTokenItem {
  id: string;
  label: string;
  prefix: string;
  ownerQidSub: string;
  activated: boolean;
  activatedAt: number;
  activatedDevice: string;
  createdAt: number;
  lastUsedAt: number;
  createdBy: string;
}

export interface BridgeClientTokensListResult {
  ok: boolean;
  maxTokens: number;
  ownerQidSub: string;
  tokens: BridgeClientTokenItem[];
}

export interface BridgeCreateTokenResult {
  ok: boolean;
  token: string;
  serverUrl: string;
  ownerQidSub: string;
  item: BridgeClientTokenItem;
}

export interface BridgeActivateTokenResult {
  ok: boolean;
  activated: boolean;
  role: string;
  qidSub: string;
  item?: BridgeClientTokenItem;
  vault?: BridgeVaultSummary;
}

export function isClientTerminalToken(token: string): boolean {
  return (token || '').trim().startsWith('qtc_');
}

export interface BridgeCloudUpgradeResult {
  ok: boolean;
  mode: string;
  fromVersion: string;
  toVersion: string;
  requiresDockerRebuild: boolean;
  error: string;
}

export interface BridgeCloudAccountItem {
  accountId: string;
  handle: string;
  name: string;
  avatar: string;
  signedIn: boolean;
}

export interface BridgeQidAccountsResult {
  ok: boolean;
  authMethod: string;
  qidSub: string;
  qidEmail: string;
  qidName: string;
  defaultAccountId: string;
  signedIn: boolean;
  accounts: BridgeCloudAccountItem[];
  vault?: BridgeVaultSummary;
  error: string;
}

export interface BridgeSyncCredentialsParams {
  cookie?: string;
  qidIdToken?: string;
  qidAccessToken?: string;
  proxyMedia?: boolean;
  maxHeight?: number;
  sourceDevice?: string;
}

export interface BridgeSyncResult {
  ok: boolean;
  signedIn: boolean;
  account?: BridgeAccountSummary;
  vault?: BridgeVaultSummary;
}

export interface BridgePullParams {
  serverUrl: string;
  bridgeToken?: string;
  qidIdToken?: string;
  qidAccessToken?: string;
}

export interface BridgePullResult {
  ok: boolean;
  exists: boolean;
  signedIn: boolean;
  authorizedBy: string;
  bridgeToken: string;
  cookie: string;
  account?: BridgeAccountSummary;
  proxyMedia: boolean;
  maxHeight: number;
  updatedAt: number;
  sourceDevice: string;
  vault?: BridgeVaultSummary;
}

export interface BridgeWatchDetailsResult {
  details: WatchDetails;
  channelId: string;
  commentsContinuation: string;
  commentsHasMore: boolean;
  canComment: boolean;
  signedIn: boolean;
}

export interface BridgeCommentsPageResult {
  comments: WebComment[];
  commentCount: string;
  continuation: string;
  hasMore: boolean;
  canComment: boolean;
}

export interface BridgeRepliesPageResult {
  replies: WebComment[];
  continuation: string;
  hasMore: boolean;
}

export interface BridgeRatingResult {
  ok: boolean;
  liked: boolean;
  disliked: boolean;
}

export interface BridgeSubscribeResult {
  ok: boolean;
  subscribed: boolean;
  channelId: string;
}

export interface BridgeCommentPostResult {
  ok: boolean;
  comment?: WebComment;
}

export interface CloudNotificationItem {
  id: string;
  message: string;
  sentTimeText: string;
  channelAvatar: string;
  videoThumb: string;
  videoId: string;
  isShorts: boolean;
  browsePath: string;
  url: string;
  read: boolean;
  recordClickParams: string;
}

export interface CloudNotificationsResult {
  ok: boolean;
  signedIn: boolean;
  unseenCount: number;
  items: CloudNotificationItem[];
  updatedAt: number;
  requiresQCloud?: boolean;
  requiresUpgrade?: boolean;
  error?: string;
}

export interface CloudUnseenResult {
  ok: boolean;
  signedIn: boolean;
  unseenCount: number;
  requiresQCloud?: boolean;
  requiresUpgrade?: boolean;
}

export interface CreatePostResult {
  ok: boolean;
  postId: string;
  channelId: string;
  text: string;
  webPostUrl: string;
  code?: string;
  error?: string;
}

export interface BridgeShortsPageResult {
  cards: HomeCard[];
  hasMore: boolean;
  personalized: boolean;
}

export interface BridgeStreamFormat {
  height: number;
  fps: number;
  label: string;
  videoUrl: string;
  audioUrl: string;
  isHls?: boolean;
  vcodec: string;
  acodec: string;
}

export interface BridgeStreamManifest {
  id: string;
  title: string;
  channel: string;
  durationSec: number;
  isLive: boolean;
  hlsUrl: string;
  videoUrl: string;
  audioUrl: string;
  videoIsHls?: boolean;
  hlsAudioUrl?: string;
  muxedUrl: string;
  playUrl: string;
  height: number;
  aspect: number;
  formats: BridgeStreamFormat[];
  playbackTrackingUrl?: string;
  watchtimeTrackingUrl?: string;
  fromCache: boolean;
}

export interface PlaybackStatsReport {
  videoId: string;
  trackingUrl: string;
  kind: 'playback' | 'watchtime';
  cpn: string;
  st: number;
  et: number;
  cmt: number;
  duration: number;
  state: 'playing' | 'paused';
  final?: boolean;
  hl?: string;
  gl?: string;
}

export interface BridgeCaptionTrack {
  vssId: string;
  langCode: string;
  name: string;
  kind: string;
  isAuto: boolean;
  isTranslatable: boolean;
}

export interface BridgeCaptionTranslationLang {
  langCode: string;
  name: string;
}

export interface BridgeCaptionCatalog {
  videoId: string;
  tracks: BridgeCaptionTrack[];
  translationLanguages: BridgeCaptionTranslationLang[];
  upgradeRequired?: boolean;
}

export interface BridgeCaptionCue {
  startMs: number;
  endMs: number;
  text: string;
}

export interface BridgeCaptionCuesResult {
  videoId: string;
  vssId: string;
  langCode: string;
  name: string;
  isAuto: boolean;
  tlang: string;
  translatedBy: string;
  cues: BridgeCaptionCue[];
  upgradeRequired?: boolean;
}

export interface BridgeTextTranslateResult {
  ok: boolean;
  translatedText: string;
  detectedSourceLang: string;
  translatedBy: string;
}

interface CachedCaptionCatalogEntry {
  at: number;
  data: BridgeCaptionCatalog;
}

interface CachedCaptionCuesEntry {
  at: number;
  data: BridgeCaptionCuesResult;
}

interface CachedCommentsPageEntry {
  at: number;
  data: BridgeCommentsPageResult;
}

interface CachedWatchDetailsEntry {
  at: number;
  data: BridgeWatchDetailsResult;
}

interface CachedBrowseEntry {
  at: number;
  data: BrowseSnapshot;
}

const CAPTION_CLIENT_CACHE_TTL_MS = 10 * 60 * 1000;
const CAPTION_CLIENT_CACHE_MAX = 32;
const COMMENTS_CLIENT_CACHE_TTL_MS = 3 * 60 * 1000;
const COMMENTS_CLIENT_CACHE_MAX = 80;
const WATCH_CLIENT_CACHE_TTL_MS = 90 * 1000;
const WATCH_CLIENT_CACHE_MAX = 24;
interface CachedShortsPageEntry {
  at: number;
  data: BridgeShortsPageResult;
}

const BROWSE_CLIENT_CACHE_TTL_MS = 60 * 1000;
const SHORTS_CLIENT_CACHE_TTL_MS = 180 * 1000;
const SHORTS_CLIENT_CACHE_MAX = 12;
const BROWSE_CLIENT_CACHE_MAX = 16;
const VPS_CIRCUIT_FAIL_THRESHOLD = 2;
const VPS_CIRCUIT_OPEN_MS = 30 * 1000;

function asStr(v: Object | null | undefined): string {
  return typeof v === 'string' ? v : '';
}

function asNum(v: Object | null | undefined, fallback: number = 0): number {
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback;
}

function asBool(v: Object | null | undefined): boolean {
  return v === true;
}

function wrapMedia(url: string, cfg: BridgeConfig): string {
  return buildBridgeMediaProxyUrl(url, cfg.serverUrl, cfg.token, cfg.proxyMedia);
}

function parseCard(raw: JsonObj, cfg: BridgeConfig): HomeCard | undefined {
  const id = asStr(raw['id']);
  const title = asStr(raw['title']);
  if (!id || !title) {
    return undefined;
  }
  const rawBrowsePath = asStr(raw['browsePath']);
  // Video cards carry an 11-char YouTube video ID and must never be routed as browse/channel cards.
  const browsePath = /^[A-Za-z0-9_-]{11}$/.test(id) ? '' : rawBrowsePath;
  const fbTok = asStr(raw['feedbackToken']);
  const drTok = asStr(raw['dontRecommendToken']);
  return {
    id,
    title,
    author: asStr(raw['author']),
    avatar: wrapMedia(asStr(raw['avatar']), cfg),
    stats: asStr(raw['stats']),
    image: wrapMedia(asStr(raw['image']), cfg),
    duration: asStr(raw['duration']),
    shorts: asBool(raw['shorts']),
    browsePath: browsePath || undefined,
    feedbackToken: fbTok || undefined,
    dontRecommendToken: drTok || undefined
  };
}

function parseCards(rawList: Object | null | undefined, cfg: BridgeConfig): HomeCard[] {
  if (!Array.isArray(rawList)) {
    return [];
  }
  const out: HomeCard[] = [];
  for (let i = 0; i < rawList.length; i++) {
    const item = rawList[i] as JsonObj;
    if (item && typeof item === 'object') {
      const card = parseCard(item, cfg);
      if (card) {
        out.push(card);
      }
    }
  }
  return out;
}

function parseLinks(rawList: Object | null | undefined, cfg: BridgeConfig): BrowseLink[] {
  if (!Array.isArray(rawList)) {
    return [];
  }
  const out: BrowseLink[] = [];
  for (let i = 0; i < rawList.length; i++) {
    const item = rawList[i] as JsonObj;
    if (!item || typeof item !== 'object') {
      continue;
    }
    const path = asStr(item['path']);
    if (!path) {
      continue;
    }
    out.push({
      title: asStr(item['title']),
      path,
      avatar: wrapMedia(asStr(item['avatar']), cfg),
      selected: asBool(item['selected'])
    });
  }
  return out;
}

function parseAccountSummary(raw: Object | null | undefined, cfg?: BridgeConfig): BridgeAccountSummary | undefined {
  if (!raw || typeof raw !== 'object') {
    return undefined;
  }
  const obj = raw as JsonObj;
  const name = asStr(obj['name']);
  const handle = asStr(obj['handle']);
  if (!name && !handle) {
    return undefined;
  }
  const rawAvatar = asStr(obj['avatar']);
  return {
    name: name || handle,
    handle,
    avatar: cfg ? wrapMedia(rawAvatar, cfg) : rawAvatar
  };
}

function parseVaultSummary(raw: Object | null | undefined, cfg?: BridgeConfig): BridgeVaultSummary | undefined {
  if (!raw || typeof raw !== 'object') {
    return undefined;
  }
  const obj = raw as JsonObj;
  return {
    qidBound: asBool(obj['qidBound']),
    qidSub: asStr(obj['qidSub']),
    qidName: asStr(obj['qidName']),
    qidEmail: asStr(obj['qidEmail']),
    qidAvatar: asStr(obj['qidAvatar']),
    boundAt: asNum(obj['boundAt']),
    hasCookie: asBool(obj['hasCookie']),
    account: parseAccountSummary(obj['account'], cfg),
    proxyMedia: obj['proxyMedia'] !== false,
    maxHeight: asNum(obj['maxHeight'], 1080),
    updatedAt: asNum(obj['updatedAt']),
    sourceDevice: asStr(obj['sourceDevice'])
  };
}

function parseCommentRuns(rawRuns: Object | null | undefined, message: string, cfg: BridgeConfig): MessageRun[] | undefined {
  const parsed: MessageRun[] = [];
  if (Array.isArray(rawRuns)) {
    for (let i = 0; i < rawRuns.length; i++) {
      const r = rawRuns[i] as JsonObj;
      if (!r || typeof r !== 'object') {
        continue;
      }
      const text = asStr(r['text']);
      const rawImg = asStr(r['image']);
      const image = rawImg ? wrapMedia(rawImg, cfg) : '';
      if (text || image) {
        parsed.push({ text, image });
      }
    }
  }
  const resolved = resolveCommentEmojiRuns(message, parsed.length > 0 ? parsed : undefined);
  if (resolved.length === 0) {
    return undefined;
  }
  const out: MessageRun[] = [];
  for (let i = 0; i < resolved.length; i++) {
    const r = resolved[i];
    out.push({
      text: r.text,
      image: r.image ? wrapMedia(r.image, cfg) : ''
    });
  }
  return out;
}

function parseCommentItem(c: JsonObj, cfg: BridgeConfig): WebComment {
  const message = asStr(c['message']);
  return {
    id: asStr(c['id']),
    avatar: wrapMedia(asStr(c['avatar']), cfg),
    repliesLabel: asStr(c['repliesLabel']),
    liked: asBool(c['liked']),
    disliked: asBool(c['disliked']),
    author: asStr(c['author']),
    message,
    runs: parseCommentRuns(c['runs'], message, cfg),
    date: asStr(c['date']),
    likes: asStr(c['likes'])
  };
}

function parseCommentList(rawList: Object | null | undefined, cfg: BridgeConfig): WebComment[] {
  const comments: WebComment[] = [];
  if (!Array.isArray(rawList)) {
    return comments;
  }
  for (let i = 0; i < rawList.length; i++) {
    const c = rawList[i] as JsonObj;
    if (c && typeof c === 'object') {
      comments.push(parseCommentItem(c, cfg));
    }
  }
  return comments;
}

interface CachedStreamEntry {
  at: number;
  manifest: BridgeStreamManifest;
}

const STREAM_CLIENT_CACHE_TTL_MS = 12 * 60 * 1000;
const LIVE_STREAM_CLIENT_CACHE_TTL_MS = 2 * 60 * 1000;
const STREAM_CLIENT_CACHE_MAX = 80;

function parseStreamManifest(data: JsonObj, videoId: string, cfg: BridgeConfig): BridgeStreamManifest {
  const rawFormats = data['formats'];
  const formats: BridgeStreamFormat[] = [];
  if (Array.isArray(rawFormats)) {
    for (let i = 0; i < rawFormats.length; i++) {
      const f = rawFormats[i] as JsonObj;
      if (!f || typeof f !== 'object') {
        continue;
      }
      formats.push({
        height: asNum(f['height']),
        fps: asNum(f['fps'], 30),
        label: asStr(f['label']),
        videoUrl: wrapMedia(asStr(f['videoUrl']), cfg),
        audioUrl: wrapMedia(asStr(f['audioUrl']), cfg),
        isHls: asBool(f['isHls']),
        vcodec: asStr(f['vcodec']),
        acodec: asStr(f['acodec'])
      });
    }
  }
  return {
    id: asStr(data['id']) || videoId,
    title: asStr(data['title']),
    channel: asStr(data['channel']),
    durationSec: asNum(data['durationSec']),
    isLive: asBool(data['isLive']),
    hlsUrl: wrapMedia(asStr(data['hlsUrl']), cfg),
    videoUrl: wrapMedia(asStr(data['videoUrl']), cfg),
    audioUrl: wrapMedia(asStr(data['audioUrl']), cfg),
    videoIsHls: asBool(data['videoIsHls']),
    hlsAudioUrl: wrapMedia(asStr(data['hlsAudioUrl']), cfg),
    muxedUrl: wrapMedia(asStr(data['muxedUrl']), cfg),
    playUrl: wrapMedia(asStr(data['playUrl']), cfg),
    height: asNum(data['height']),
    aspect: asNum(data['aspect'], 16 / 9),
    formats,
    playbackTrackingUrl: asStr(data['playbackTrackingUrl']) || undefined,
    watchtimeTrackingUrl: asStr(data['watchtimeTrackingUrl']) || undefined,
    fromCache: asBool(data['fromCache'])
  };
}

export class RemoteBridgeClient {
  private static cacheGeneration: number = 0;
  private static streamManifestCache: Map<string, CachedStreamEntry> = new Map();
  private static streamManifestInFlight: Map<string, Promise<BridgeStreamManifest>> = new Map();
  private static captionCatalogCache: Map<string, CachedCaptionCatalogEntry> = new Map();
  private static captionCuesCache: Map<string, CachedCaptionCuesEntry> = new Map();
  private static commentsPageCache: Map<string, CachedCommentsPageEntry> = new Map();
  private static commentsPageInFlight: Map<string, Promise<BridgeCommentsPageResult>> = new Map();
  private static watchDetailsCache: Map<string, CachedWatchDetailsEntry> = new Map();
  private static watchDetailsInFlight: Map<string, Promise<BridgeWatchDetailsResult>> = new Map();
  private static browseCache: Map<string, CachedBrowseEntry> = new Map();
  private static browseInFlight: Map<string, Promise<BrowseSnapshot>> = new Map();
  private static shortsFeedCache: Map<string, CachedShortsPageEntry> = new Map();
  private static shortsFeedInFlight: Map<string, Promise<BridgeShortsPageResult>> = new Map();
  private static shortsFeedRefreshSeq: number = 0;
  private static vpsConsecutiveFailures: number = 0;
  private static vpsCircuitOpenUntil: number = 0;

  private static isBridgeCircuitClosed(): boolean {
    return Date.now() >= RemoteBridgeClient.vpsCircuitOpenUntil;
  }

  private static recordVpsSuccess(): void {
    RemoteBridgeClient.vpsConsecutiveFailures = 0;
    RemoteBridgeClient.vpsCircuitOpenUntil = 0;
  }

  private static recordVpsTransportFailure(): void {
    RemoteBridgeClient.vpsConsecutiveFailures++;
    if (RemoteBridgeClient.vpsConsecutiveFailures >= VPS_CIRCUIT_FAIL_THRESHOLD) {
      RemoteBridgeClient.vpsCircuitOpenUntil = Date.now() + VPS_CIRCUIT_OPEN_MS;
    }
  }

  private static putWatchDetailsCache(key: string, data: BridgeWatchDetailsResult): void {
    RemoteBridgeClient.watchDetailsCache.delete(key);
    RemoteBridgeClient.watchDetailsCache.set(key, { at: Date.now(), data });
    while (RemoteBridgeClient.watchDetailsCache.size > WATCH_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.watchDetailsCache.keys().next();
      if (first.done) break;
      RemoteBridgeClient.watchDetailsCache.delete(first.value);
    }
  }

  private static putBrowseCache(key: string, data: BrowseSnapshot): void {
    RemoteBridgeClient.browseCache.delete(key);
    RemoteBridgeClient.browseCache.set(key, { at: Date.now(), data });
    while (RemoteBridgeClient.browseCache.size > BROWSE_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.browseCache.keys().next();
      if (first.done) break;
      RemoteBridgeClient.browseCache.delete(first.value);
    }
  }

  private static commentsCacheKey(cfg: BridgeConfig, videoId: string, hl: string, gl: string): string {
    return cfg.serverUrl + '|' + (cfg.proxyMedia ? '1' : '0') + '|' + videoId + '|' + (hl || 'en') + '|' + (gl || 'US');
  }

  private static putCommentsPageCache(key: string, data: BridgeCommentsPageResult): void {
    if (RemoteBridgeClient.commentsPageCache.has(key)) {
      RemoteBridgeClient.commentsPageCache.delete(key);
    }
    RemoteBridgeClient.commentsPageCache.set(key, { at: Date.now(), data });
    while (RemoteBridgeClient.commentsPageCache.size > COMMENTS_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.commentsPageCache.keys().next();
      if (first.done) {
        break;
      }
      RemoteBridgeClient.commentsPageCache.delete(first.value);
    }
  }

  private static invalidateCommentsPageCache(videoId: string): void {
    const marker = '|' + videoId + '|';
    const keys = Array.from(RemoteBridgeClient.commentsPageCache.keys());
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].includes(marker)) {
        RemoteBridgeClient.commentsPageCache.delete(keys[i]);
      }
    }
  }

  private static streamCacheKey(cfg: BridgeConfig, targetHeight: number, videoId: string): string {
    return cfg.serverUrl + '|' + (cfg.proxyMedia ? '1' : '0') + '|' + targetHeight.toString() + '|' + videoId;
  }

  private static putStreamManifestCache(key: string, manifest: BridgeStreamManifest): void {
    if (RemoteBridgeClient.streamManifestCache.has(key)) {
      RemoteBridgeClient.streamManifestCache.delete(key);
    }
    RemoteBridgeClient.streamManifestCache.set(key, { at: Date.now(), manifest });
    while (RemoteBridgeClient.streamManifestCache.size > STREAM_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.streamManifestCache.keys().next();
      if (first.done) {
        break;
      }
      RemoteBridgeClient.streamManifestCache.delete(first.value);
    }
  }

  static clearStreamManifestCache(): void {
    RemoteBridgeClient.cacheGeneration++;
    RemoteBridgeClient.streamManifestCache.clear();
    RemoteBridgeClient.streamManifestInFlight.clear();
    RemoteBridgeClient.captionCatalogCache.clear();
    RemoteBridgeClient.captionCuesCache.clear();
    RemoteBridgeClient.commentsPageCache.clear();
    RemoteBridgeClient.commentsPageInFlight.clear();
    RemoteBridgeClient.watchDetailsCache.clear();
    RemoteBridgeClient.watchDetailsInFlight.clear();
    RemoteBridgeClient.browseCache.clear();
    RemoteBridgeClient.browseInFlight.clear();
    RemoteBridgeClient.shortsFeedCache.clear();
    RemoteBridgeClient.shortsFeedInFlight.clear();
    RemoteBridgeClient.vpsConsecutiveFailures = 0;
    RemoteBridgeClient.vpsCircuitOpenUntil = 0;
    LocalStreamSolver.clearCaches();
    LocalInnerTubeClient.clearCaches();
    LocalCaptionClient.clearCaches();
  }

  static getCachedCommentsPage(videoId: string, hl: string, gl: string): BridgeCommentsPageResult | undefined {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return LocalInnerTubeClient.getCachedCommentsPage(videoId, hl, gl);
    }
    const key = RemoteBridgeClient.commentsCacheKey(cfg, videoId, hl, gl);
    const entry = RemoteBridgeClient.commentsPageCache.get(key);
    if (!entry) {
      return undefined;
    }
    if (Date.now() - entry.at >= COMMENTS_CLIENT_CACHE_TTL_MS) {
      RemoteBridgeClient.commentsPageCache.delete(key);
      return undefined;
    }
    return entry.data;
  }

  static prefetchComments(videoId: string, hl: string, gl: string): void {
    if (!/^[A-Za-z0-9_-]{11}$/.test(videoId || '')) {
      return;
    }
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      LocalInnerTubeClient.prefetchComments(videoId, hl, gl);
      return;
    }
    if (RemoteBridgeClient.getCachedCommentsPage(videoId, hl, gl)) {
      return;
    }
    const key = RemoteBridgeClient.commentsCacheKey(cfg, videoId, hl, gl);
    if (RemoteBridgeClient.commentsPageInFlight.has(key)) {
      return;
    }
    RemoteBridgeClient.fetchCommentsPage(videoId, '', hl, gl).catch(() => {});
  }

  static getCachedStreamManifest(videoId: string, maxHeight?: number): BridgeStreamManifest | undefined {
    const cfg = readBridgeConfigFromStorage();
    const targetHeight = maxHeight && maxHeight > 0 ? maxHeight : resolvePreferredPlaybackHeight(cfg.maxHeight);
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !cfg.proxyMedia) {
      return LocalStreamSolver.getCachedManifest(videoId, targetHeight);
    }
    const key = RemoteBridgeClient.streamCacheKey(cfg, targetHeight, videoId);
    const entry = RemoteBridgeClient.streamManifestCache.get(key);
    if (!entry) {
      return undefined;
    }
    const ttl = entry.manifest.isLive ? LIVE_STREAM_CLIENT_CACHE_TTL_MS : STREAM_CLIENT_CACHE_TTL_MS;
    if (Date.now() - entry.at >= ttl) {
      RemoteBridgeClient.streamManifestCache.delete(key);
      return undefined;
    }
    return entry.manifest;
  }
  private static applyQidHeaders(
    headers: Record<string, string>,
    qidIdToken?: string,
    qidAccessToken?: string
  ): void {
    const idTok = (qidIdToken || '').trim();
    const accTok = (qidAccessToken || '').trim();
    if (idTok) {
      headers['X-QID-Id-Token'] = idTok;
    }
    if (accTok) {
      headers['X-QID-Access-Token'] = accTok;
    }
    const primaryQid = accTok || idTok;
    if (primaryQid && !headers['X-QID-Token']) {
      headers['X-QID-Token'] = primaryQid;
    }
  }

  private static async requestJson(
    serverUrl: string,
    token: string,
    path: string,
    method: http.RequestMethod = http.RequestMethod.GET,
    body?: string,
    timeoutMs: number = 15000,
    extraHeaders?: Record<string, string>,
    retriedQidAuth: boolean = false
  ): Promise<JsonObj> {
    const base = normalizeBridgeUrl(serverUrl);
    if (!base) {
      throw new Error('Bridge URL not configured');
    }
    const headers: Record<string, string> = {
      'Accept': 'application/json'
    };
    const cleanTok = (token || '').trim();
    if (cleanTok) {
      headers['Authorization'] = 'Bearer ' + cleanTok;
    }
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
    }
    if (extraHeaders) {
      const keys = Object.keys(extraHeaders);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = extraHeaders[keys[i]];
      }
    }
    const hasExplicitQid = Boolean(
      headers['X-QID-Token'] || headers['X-QID-Id-Token'] || headers['X-QID-Access-Token']
    );
    if (cleanTok && isClientTerminalToken(cleanTok) && !hasExplicitQid) {
      try {
        const qid = await QtubeQidService.getValidTokens();
        if (qid) {
          RemoteBridgeClient.applyQidHeaders(headers, qid.idToken, qid.accessToken);
        }
      } catch (_) {}
    }
    const sentQidHeaders = Boolean(
      headers['X-QID-Token'] || headers['X-QID-Id-Token'] || headers['X-QID-Access-Token']
    );
    let respStatus = 0;
    let text = '';
    try {
      const resp = await HttpPool.requestText(
        'bridge',
        base + path,
        method,
        headers,
        body,
        Math.min(8000, timeoutMs),
        timeoutMs
      );
      respStatus = resp.status;
      text = resp.body;
    } catch (netErr) {
      RemoteBridgeClient.recordVpsTransportFailure();
      throw netErr instanceof Error ? netErr : new Error(String(netErr));
    }
    if (respStatus >= 500) {
      RemoteBridgeClient.recordVpsTransportFailure();
    } else if (respStatus > 0) {
      RemoteBridgeClient.recordVpsSuccess();
    }
    let parsed: JsonObj = {};
    if (text) {
      parsed = JSON.parse(text) as JsonObj;
    }
    if (respStatus === 401 && sentQidHeaders && !retriedQidAuth) {
      const errCode401 = asStr(parsed['error']);
      if (errCode401 === 'invalid_qid_token' || errCode401 === 'qid_verification_failed' || !errCode401) {
        const refreshedQid = await QtubeQidService.forceRefreshTokens();
        if (refreshedQid && (refreshedQid.accessToken || refreshedQid.idToken)) {
          const retryExtra: Record<string, string> = {};
          if (extraHeaders) {
            const eKeys = Object.keys(extraHeaders);
            for (let i = 0; i < eKeys.length; i++) {
              const k = eKeys[i];
              if (k !== 'X-QID-Token' && k !== 'X-QID-Id-Token' && k !== 'X-QID-Access-Token') {
                retryExtra[k] = extraHeaders[k];
              }
            }
          }
          RemoteBridgeClient.applyQidHeaders(retryExtra, refreshedQid.idToken, refreshedQid.accessToken);
          return await RemoteBridgeClient.requestJson(
            serverUrl,
            token,
            path,
            method,
            body,
            timeoutMs,
            retryExtra,
            true
          );
        }
      }
    }
    if (respStatus < 200 || respStatus >= 300) {
      const code = asStr(parsed['code']);
      const msg = asStr(parsed['message']);
      const errCode = asStr(parsed['error']) || ('HTTP ' + respStatus.toString());
      let detail = msg || errCode;
      if (errCode === 'qid_not_bound_on_vps') {
        detail = tr('qCloud 节点尚未绑定当前 QID，请先在已登录设备上传一次凭据');
      } else if (errCode === 'qid_sub_mismatch') {
        detail = tr('当前登录的 QID 与该 qCloud 节点绑定的所有者不一致');
      } else if (errCode === 'admin_token_required') {
        detail = tr('仅已配置主令牌的 Qtube 终端可执行此操作。');
      } else if (errCode === 'invalid_token' || errCode === 'Unauthorized') {
        detail = tr('访问令牌无效或已撤销。');
      } else if (errCode === 'token_not_found') {
        detail = tr('未找到该令牌或已被撤销。');
      } else if (errCode === 'missing_token_id') {
        detail = tr('缺少要撤销的令牌 ID。');
      } else if (respStatus === 401 && !msg) {
        detail = tr('QID 登录令牌已失效，请重新登录 QID');
      }
      throw new Error(code ? (code + ':' + detail) : detail);
    }
    return parsed;
  }

  static async checkPublicHealth(serverUrl: string): Promise<boolean> {
    const base = normalizeBridgeUrl(serverUrl);
    if (!base) {
      return false;
    }
    try {
      const resp = await HttpPool.requestText(
        'bridge',
        base + '/api/v1/health',
        http.RequestMethod.GET,
        undefined,
        undefined,
        6000,
        6000
      );
      const ok = resp.status >= 200 && resp.status < 300;
      if (ok) {
        RemoteBridgeClient.recordVpsSuccess();
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  static async testConnection(
    serverUrl: string,
    token: string,
    qidIdToken?: string,
    qidAccessToken?: string,
    deviceName?: string
  ): Promise<BridgeStatusInfo> {
    const extra: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extra, qidIdToken, qidAccessToken);
    if (deviceName && deviceName.trim()) {
      extra['X-Qtube-Device'] = deviceName.trim();
    }
    const data = await RemoteBridgeClient.requestJson(
      serverUrl,
      token,
      '/api/v1/status',
      http.RequestMethod.GET,
      undefined,
      8000,
      Object.keys(extra).length > 0 ? extra : undefined
    );
    const rawCaps = data['capabilities'];
    const capabilities: string[] = Array.isArray(rawCaps)
      ? (rawCaps as Object[]).filter(x => typeof x === 'string').map(x => x as string)
      : [];
    const cfg = readBridgeConfigFromStorage();
    return {
      ok: asBool(data['ok']),
      service: asStr(data['service']),
      version: asStr(data['version']),
      otaCapable: asBool(data['otaCapable']),
      otaActive: asBool(data['otaActive']),
      domain: asStr(data['domain']),
      httpsConfigured: asBool(data['httpsConfigured']),
      uptimeSec: asNum(data['uptimeSec']),
      nodeRssMb: asNum(data['nodeRssMb']),
      signedIn: asBool(data['signedIn']),
      ytDlpVersion: asStr(data['ytDlpVersion']),
      feedCacheEntries: asNum(data['feedCacheEntries']),
      streamCacheEntries: asNum(data['streamCacheEntries']),
      lastError: asStr(data['lastError']),
      tokenRole: asStr(data['tokenRole']) || (isClientTerminalToken(token) ? 'client' : 'admin'),
      activeTokenLabel: asStr(data['activeTokenLabel']),
      clientTokenCount: asNum(data['clientTokenCount']),
      capabilities,
      vault: parseVaultSummary(data['vault'], cfg)
    };
  }

  private static parseClientTokenItem(raw: JsonObj | undefined | null): BridgeClientTokenItem | undefined {
    if (!raw || typeof raw !== 'object') {
      return undefined;
    }
    const id = asStr(raw['id']);
    if (!id) {
      return undefined;
    }
    return {
      id,
      label: asStr(raw['label']) || tr('Qtube 终端'),
      prefix: asStr(raw['prefix']),
      ownerQidSub: asStr(raw['ownerQidSub']),
      activated: asBool(raw['activated']),
      activatedAt: asNum(raw['activatedAt']),
      activatedDevice: asStr(raw['activatedDevice']),
      createdAt: asNum(raw['createdAt']),
      lastUsedAt: asNum(raw['lastUsedAt']),
      createdBy: asStr(raw['createdBy'])
    };
  }

  static async fetchClientTokens(
    serverUrl: string,
    token: string,
    qidIdToken: string,
    qidAccessToken: string
  ): Promise<BridgeClientTokensListResult> {
    const extra: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extra, qidIdToken, qidAccessToken);
    const data = await RemoteBridgeClient.requestJson(
      serverUrl,
      token,
      '/api/v1/tokens',
      http.RequestMethod.GET,
      undefined,
      12000,
      extra
    );
    const rawList = data['tokens'];
    const tokens: BridgeClientTokenItem[] = [];
    if (Array.isArray(rawList)) {
      for (let i = 0; i < rawList.length; i++) {
        const parsed = RemoteBridgeClient.parseClientTokenItem(rawList[i] as JsonObj);
        if (parsed) {
          tokens.push(parsed);
        }
      }
    }
    return {
      ok: asBool(data['ok']),
      maxTokens: asNum(data['maxTokens']) || 32,
      ownerQidSub: asStr(data['ownerQidSub']),
      tokens
    };
  }

  static async createClientToken(
    serverUrl: string,
    token: string,
    qidIdToken: string,
    qidAccessToken: string,
    label: string,
    createdBy: string
  ): Promise<BridgeCreateTokenResult> {
    const extra: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extra, qidIdToken, qidAccessToken);
    if (createdBy.trim()) extra['X-Qtube-Device'] = createdBy.trim();
    const payload: Record<string, Object> = {};
    payload['label'] = label.trim();
    payload['createdBy'] = createdBy.trim();
    const data = await RemoteBridgeClient.requestJson(
      serverUrl,
      token,
      '/api/v1/tokens',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      12000,
      extra
    );
    const item = RemoteBridgeClient.parseClientTokenItem(data['item'] as JsonObj);
    if (!item) {
      throw new Error(tr('服务端返回令牌格式异常'));
    }
    return {
      ok: asBool(data['ok']),
      token: asStr(data['token']),
      serverUrl: asStr(data['serverUrl']) || normalizeBridgeUrl(serverUrl),
      ownerQidSub: asStr(data['ownerQidSub']),
      item
    };
  }

  static async revokeClientToken(
    serverUrl: string,
    token: string,
    qidIdToken: string,
    qidAccessToken: string,
    tokenId: string
  ): Promise<boolean> {
    const extra: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extra, qidIdToken, qidAccessToken);
    const payload: Record<string, Object> = {};
    payload['id'] = tokenId.trim();
    const data = await RemoteBridgeClient.requestJson(
      serverUrl,
      token,
      '/api/v1/tokens/revoke',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      12000,
      extra
    );
    return asBool(data['ok']);
  }

  static async activateClientToken(
    serverUrl: string,
    token: string,
    qidIdToken: string,
    qidAccessToken: string,
    deviceName: string
  ): Promise<BridgeActivateTokenResult> {
    const extra: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extra, qidIdToken, qidAccessToken);
    if (deviceName.trim()) extra['X-Qtube-Device'] = deviceName.trim();
    const payload: Record<string, Object> = {};
    payload['deviceName'] = deviceName.trim();
    const data = await RemoteBridgeClient.requestJson(
      serverUrl,
      token,
      '/api/v1/tokens/activate',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      12000,
      extra
    );
    const cfg = readBridgeConfigFromStorage();
    return {
      ok: asBool(data['ok']),
      activated: asBool(data['activated']),
      role: asStr(data['role']) || 'client',
      qidSub: asStr(data['qidSub']),
      item: RemoteBridgeClient.parseClientTokenItem(data['item'] as JsonObj),
      vault: parseVaultSummary(data['vault'], cfg)
    };
  }

  static async fetchHealthVersion(overrideUrl?: string): Promise<string> {
    const cfg = readBridgeConfigFromStorage();
    const base = normalizeBridgeUrl(overrideUrl !== undefined ? overrideUrl : cfg.serverUrl);
    if (!base) return '';
    try {
      const resp = await HttpPool.requestText(
        'bridge',
        base + '/api/v1/health',
        http.RequestMethod.GET,
        { 'Accept': 'application/json' },
        undefined,
        5000,
        5000
      );
      if (resp.status !== 200 || !resp.body) return '';
      const parsed = JSON.parse(resp.body) as JsonObj;
      return parsed && asBool(parsed['ok']) ? asStr(parsed['version']) : '';
    } catch (_) {
      return '';
    }
  }

  /**
   * Zero-SSH Cloud API OTA Self-Upgrade (`POST /api/v1/system/upgrade`, aligned with Qwitter v1.6.2+).
   * Uploads the bundled `qtube-bridge.tar.gz`, lets the server syntax-check & hot-reload via `bootstrap.mjs`,
   * then polls `/api/v1/health` until the upgraded server is live.
   */
  static async upgradeViaCloudApi(
    bundleBytes: Uint8Array,
    overrideUrl?: string,
    overrideToken?: string,
    onStage?: (msg: string) => void
  ): Promise<BridgeCloudUpgradeResult> {
    const cfg = readBridgeConfigFromStorage();
    const base = normalizeBridgeUrl(overrideUrl !== undefined ? overrideUrl : cfg.serverUrl);
    const tok = (overrideToken !== undefined ? overrideToken : cfg.token).trim();
    if (!base || tok.length < 16) {
      return { ok: false, mode: 'ota', fromVersion: '', toVersion: '', requiresDockerRebuild: false, error: tr('未配置 qCloud 节点地址或访问令牌') };
    }
    if (!bundleBytes || bundleBytes.byteLength < 100) {
      return { ok: false, mode: 'ota', fromVersion: '', toVersion: '', requiresDockerRebuild: false, error: tr('内置服务端升级包无效') };
    }
    if (onStage) onStage(tr('正在通过云端 API 免 SSH 上传最新服务端升级包…'));
    const client = http.createHttp();
    let respCode = 0;
    let parsed: JsonObj | null = null;
    try {
      const copyBuf = bundleBytes.buffer.slice(bundleBytes.byteOffset, bundleBytes.byteOffset + bundleBytes.byteLength);
      const resp = await client.request(base + '/api/v1/system/upgrade', {
        method: http.RequestMethod.POST,
        header: {
          'Accept': 'application/json',
          'Authorization': 'Bearer ' + tok,
          'Content-Type': 'application/gzip'
        },
        extraData: copyBuf,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 12000,
        readTimeout: 35000
      });
      respCode = resp.responseCode;
      const rawText = typeof resp.result === 'string' ? resp.result : '';
      if (rawText) {
        try {
          parsed = JSON.parse(rawText) as JsonObj;
        } catch (_) {}
      }
    } catch (err) {
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: false,
        error: (err as Error)?.message || tr('云端热更新请求失败')
      };
    } finally {
      client.destroy();
    }

    if (respCode === 404) {
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: true,
        error: tr('当前 qCloud 服务端版本尚不支持免 SSH 热更新，需通过 SSH 升级一次至 v1.3.0+')
      };
    }
    if (respCode === 409) {
      const needRebuild = parsed ? asBool(parsed['requiresDockerRebuild']) : true;
      const errMsg = parsed ? asStr(parsed['error']) : '';
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: needRebuild,
        error: errMsg || tr('本次更新需要重建容器，请通过 SSH 或终端完成升级')
      };
    }
    if (respCode < 200 || respCode >= 300 || !parsed || !asBool(parsed['ok'])) {
      const errMsg = parsed ? asStr(parsed['error']) : '';
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: false,
        error: errMsg || trf('云端热更新失败（HTTP {0}）', [respCode.toString()])
      };
    }

    const fromVersion = asStr(parsed['fromVersion']);
    const toVersion = asStr(parsed['toVersion']);
    if (onStage) onStage(trf('服务端正在无感热重启至 v{0}…', [toVersion || tr('新版')]));

    let liveVersion = '';
    for (let attempt = 0; attempt < 15; attempt++) {
      await new Promise<void>((r) => setTimeout(r, attempt === 0 ? 900 : 800));
      const hv = await RemoteBridgeClient.fetchHealthVersion(base);
      if (hv) {
        liveVersion = hv;
        if (!toVersion || hv === toVersion) break;
      }
    }

    return {
      ok: true,
      mode: 'ota',
      fromVersion,
      toVersion: liveVersion || toVersion,
      requiresDockerRebuild: false,
      error: ''
    };
  }

  /**
   * QID-authenticated Cloud Account Read API (`GET /api/v1/qid/accounts`, aligned with Qwitter).
   * Works using ONLY QID OAuth2 Bearer token (without needing manual Bridge Token) or with Bridge Token.
   */
  static async fetchAccountsViaQid(
    serverUrl: string,
    qidIdToken: string = '',
    qidAccessToken: string = '',
    bridgeToken: string = ''
  ): Promise<BridgeQidAccountsResult> {
    const cfg = readBridgeConfigFromStorage();
    const base = normalizeBridgeUrl(serverUrl || cfg.serverUrl);
    let idTok = (qidIdToken || '').trim();
    let accTok = (qidAccessToken || '').trim();
    const brTok = (bridgeToken || '').trim();
    if (!base || (!idTok && !accTok && brTok.length < 16)) {
      return {
        ok: false, authMethod: 'qid', qidSub: '', qidEmail: '', qidName: '', defaultAccountId: '',
        signedIn: false, accounts: [], error: tr('未配置服务器地址或 QID 登录态')
      };
    }
    if (brTok && isClientTerminalToken(brTok) && !idTok && !accTok) {
      try {
        const qid = await QtubeQidService.getValidTokens();
        if (qid) {
          idTok = (qid.idToken || '').trim();
          accTok = (qid.accessToken || '').trim();
        }
      } catch (_) {}
    }
    try {
      const headers: Record<string, string> = { 'Accept': 'application/json' };
      if (brTok.length >= 16) {
        headers['Authorization'] = 'Bearer ' + brTok;
      } else if (accTok || idTok) {
        headers['Authorization'] = 'Bearer ' + (accTok || idTok);
      }
      RemoteBridgeClient.applyQidHeaders(headers, idTok, accTok);
      const resp = await HttpPool.requestText(
        'bridge',
        base + '/api/v1/qid/accounts',
        http.RequestMethod.GET,
        headers,
        undefined,
        10000,
        12000
      );
      const rawText = resp.body;
      let parsed: JsonObj | null = null;
      if (rawText) {
        try {
          parsed = JSON.parse(rawText) as JsonObj;
        } catch (_) {}
      }
      if (resp.status < 200 || resp.status >= 300 || !parsed) {
        const errCode = parsed ? asStr(parsed['error']) : '';
        let msg = (parsed ? asStr(parsed['message']) : '') || errCode || ('HTTP ' + resp.status.toString());
        if (errCode === 'qid_not_bound_on_vps') msg = tr('qCloud 节点尚未绑定当前 QID，请先在已登录设备上传一次凭据');
        else if (errCode === 'qid_sub_mismatch') msg = tr('当前登录的 QID 与该 qCloud 节点绑定的所有者不一致');
        else if (resp.status === 401) msg = tr('QID 登录令牌已失效，请重新登录 QID');
        return {
          ok: false, authMethod: 'qid', qidSub: '', qidEmail: '', qidName: '', defaultAccountId: '',
          signedIn: false, accounts: [], error: msg
        };
      }
      const rawAccts = parsed['accounts'];
      const accounts: BridgeCloudAccountItem[] = [];
      if (Array.isArray(rawAccts)) {
        for (let i = 0; i < rawAccts.length; i++) {
          const item = rawAccts[i] as JsonObj;
          if (item && typeof item === 'object') {
            accounts.push({
              accountId: asStr(item['accountId']),
              handle: asStr(item['handle']),
              name: asStr(item['name']),
              avatar: wrapMedia(asStr(item['avatar']), cfg),
              signedIn: asBool(item['signedIn'])
            });
          }
        }
      }
      return {
        ok: asBool(parsed['ok']),
        authMethod: asStr(parsed['authMethod']) || 'qid',
        qidSub: asStr(parsed['qidSub']),
        qidEmail: asStr(parsed['qidEmail']),
        qidName: asStr(parsed['qidName']),
        defaultAccountId: asStr(parsed['defaultAccountId']),
        signedIn: asBool(parsed['signedIn']),
        accounts,
        vault: parseVaultSummary(parsed['vault'], cfg),
        error: asStr(parsed['error'])
      };
    } catch (err) {
      return {
        ok: false, authMethod: 'qid', qidSub: '', qidEmail: '', qidName: '', defaultAccountId: '',
        signedIn: false, accounts: [], error: (err as Error)?.message || tr('读取云端账号失败')
      };
    }
  }

  static async syncSessionCookie(cookie: string): Promise<boolean> {
    const res = await RemoteBridgeClient.syncSessionCredentials({ cookie });
    return res.signedIn;
  }

  static async syncSessionCredentials(
    params: BridgeSyncCredentialsParams,
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeSyncResult> {
    const cfg = readBridgeConfigFromStorage();
    const url = normalizeBridgeUrl(overrideUrl || cfg.serverUrl);
    const tok = (overrideToken || cfg.token).trim();
    if (!url || tok.length < 16) {
      throw new Error(tr('请先配置 qCloud 节点地址与访问令牌'));
    }
    const payload: Record<string, Object> = {};
    if (params.cookie !== undefined) payload['cookie'] = params.cookie;
    if (params.qidIdToken) payload['qidIdToken'] = params.qidIdToken;
    if (params.qidAccessToken) payload['qidAccessToken'] = params.qidAccessToken;
    if (params.proxyMedia !== undefined) payload['proxyMedia'] = params.proxyMedia;
    if (params.maxHeight !== undefined) payload['maxHeight'] = params.maxHeight;
    if (params.sourceDevice) payload['sourceDevice'] = params.sourceDevice;
    const data = await RemoteBridgeClient.requestJson(
      url,
      tok,
      '/api/v1/session/sync',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      15000
    );
    RemoteBridgeClient.commentsPageCache.clear();
    RemoteBridgeClient.commentsPageInFlight.clear();
    return {
      ok: asBool(data['ok']),
      signedIn: asBool(data['signedIn']),
      account: parseAccountSummary(data['account'], cfg),
      vault: parseVaultSummary(data['vault'], cfg)
    };
  }

  static async bindQidToBridge(
    params: BridgeSyncCredentialsParams,
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeSyncResult> {
    const cfg = readBridgeConfigFromStorage();
    const url = normalizeBridgeUrl(overrideUrl || cfg.serverUrl);
    const tok = (overrideToken || cfg.token).trim();
    if (!url || tok.length < 16) {
      throw new Error(tr('请先配置 qCloud 节点地址与访问令牌'));
    }
    const payload: Record<string, Object> = {};
    if (params.qidIdToken) payload['qidIdToken'] = params.qidIdToken;
    if (params.qidAccessToken) payload['qidAccessToken'] = params.qidAccessToken;
    if (params.proxyMedia !== undefined) payload['proxyMedia'] = params.proxyMedia;
    if (params.maxHeight !== undefined) payload['maxHeight'] = params.maxHeight;
    if (params.sourceDevice) payload['sourceDevice'] = params.sourceDevice;
    const data = await RemoteBridgeClient.requestJson(
      url,
      tok,
      '/api/v1/vault/bind-qid',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      12000
    );
    return {
      ok: asBool(data['ok']),
      signedIn: asBool(data['signedIn']),
      vault: parseVaultSummary(data['vault'], cfg)
    };
  }

  static async pullCredentials(params: BridgePullParams): Promise<BridgePullResult> {
    const url = normalizeBridgeUrl(params.serverUrl);
    if (!url) {
      throw new Error(tr('请先填写 qCloud 节点地址'));
    }
    const payload: Record<string, Object> = {};
    if (params.qidIdToken) payload['qidIdToken'] = params.qidIdToken;
    if (params.qidAccessToken) payload['qidAccessToken'] = params.qidAccessToken;
    const extraHeaders: Record<string, string> = {};
    RemoteBridgeClient.applyQidHeaders(extraHeaders, params.qidIdToken, params.qidAccessToken);
    const data = await RemoteBridgeClient.requestJson(
      url,
      (params.bridgeToken || '').trim(),
      '/api/v1/session/pull',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      15000,
      extraHeaders
    );
    const cfg = readBridgeConfigFromStorage();
    return {
      ok: asBool(data['ok']),
      exists: asBool(data['exists']),
      signedIn: asBool(data['signedIn']),
      authorizedBy: asStr(data['authorizedBy']),
      bridgeToken: asStr(data['bridgeToken']),
      cookie: asStr(data['cookie']),
      account: parseAccountSummary(data['account'], cfg),
      proxyMedia: data['proxyMedia'] !== false,
      maxHeight: asNum(data['maxHeight'], 1080),
      updatedAt: asNum(data['updatedAt']),
      sourceDevice: asStr(data['sourceDevice']),
      vault: parseVaultSummary(data['vault'], cfg)
    };
  }

  static async logoutSession(): Promise<void> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return;
    }
    await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/session/logout', http.RequestMethod.POST, '{}', 8000);
  }

  static async fetchHomeFeed(hl: string, gl: string, chip: string = '', refresh: boolean = false, more: boolean = false): Promise<HomeSnapshot> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchHomeFeed(hl, gl, chip, refresh, more);
    }
    const qs = '?hl=' + encodeURIComponent(hl || 'en') +
      '&gl=' + encodeURIComponent(gl || 'US') +
      (chip ? '&chip=' + encodeURIComponent(chip) : '') +
      (refresh ? '&refresh=1' : '') +
      (more ? '&more=1' : '');
    const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/feed/home' + qs, http.RequestMethod.GET, undefined, 20000);
    const rawLabels = data['labels'];
    const labels: string[] = Array.isArray(rawLabels)
      ? (rawLabels as Object[]).filter(x => typeof x === 'string' && (x as string).length > 0).map(x => x as string)
      : [];
    return {
      cards: parseCards(data['cards'], cfg),
      labels,
      officialChannel: asBool(data['officialChannel']),
      hasMore: data['hasMore'] !== false
    };
  }

  static async fetchShortsFeedPage(hl: string, gl: string, refresh: boolean = false, more: boolean = false): Promise<BridgeShortsPageResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchShortsFeedPage(hl, gl, refresh, more);
    }
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    const sKey = cfg.serverUrl + '|' + (cfg.proxyMedia ? '1' : '0') + '|' + safeHl + '|' + safeGl;
    if (!refresh && !more) {
      const cached = RemoteBridgeClient.shortsFeedCache.get(sKey);
      if (cached && Date.now() - cached.at < SHORTS_CLIENT_CACHE_TTL_MS && cached.data.cards.length > 0) {
        return cached.data;
      }
      const pending = RemoteBridgeClient.shortsFeedInFlight.get(sKey);
      if (pending) {
        return await pending;
      }
    }
    const reqGen = RemoteBridgeClient.cacheGeneration;
    if (refresh) {
      RemoteBridgeClient.shortsFeedRefreshSeq++;
    }
    const startRefreshSeq = RemoteBridgeClient.shortsFeedRefreshSeq;
    const task = (async (): Promise<BridgeShortsPageResult> => {
      const qs = '?hl=' + encodeURIComponent(safeHl) +
        '&gl=' + encodeURIComponent(safeGl) +
        (refresh ? '&refresh=1' : '') +
        (more ? '&more=1' : '');
      const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/feed/shorts' + qs, http.RequestMethod.GET, undefined, 20000);
      const res: BridgeShortsPageResult = {
        cards: parseCards(data['cards'], cfg),
        hasMore: data['hasMore'] !== false,
        personalized: asBool(data['personalized'])
      };
      const canCache = !more && res.cards.length > 0 && reqGen === RemoteBridgeClient.cacheGeneration &&
        (refresh || startRefreshSeq === RemoteBridgeClient.shortsFeedRefreshSeq);
      if (canCache) {
        RemoteBridgeClient.shortsFeedCache.delete(sKey);
        RemoteBridgeClient.shortsFeedCache.set(sKey, { at: Date.now(), data: res });
        while (RemoteBridgeClient.shortsFeedCache.size > SHORTS_CLIENT_CACHE_MAX) {
          const first = RemoteBridgeClient.shortsFeedCache.keys().next();
          if (first.done) break;
          RemoteBridgeClient.shortsFeedCache.delete(first.value);
        }
      }
      return res;
    })();
    if (!refresh && !more) {
      RemoteBridgeClient.shortsFeedInFlight.set(sKey, task);
    }
    try {
      return await task;
    } finally {
      if (RemoteBridgeClient.shortsFeedInFlight.get(sKey) === task) {
        RemoteBridgeClient.shortsFeedInFlight.delete(sKey);
      }
    }
  }

  static async fetchShortsFeed(hl: string, gl: string, refresh: boolean = false, more: boolean = false): Promise<HomeCard[]> {
    const page = await RemoteBridgeClient.fetchShortsFeedPage(hl, gl, refresh, more);
    return page.cards;
  }

  static async fetchSearchSuggestions(query: string, hl: string, gl: string): Promise<string[]> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchSearchSuggestions(query, hl, gl);
    }
    const qs = '?q=' + encodeURIComponent(query) +
      '&hl=' + encodeURIComponent(hl || 'en') +
      '&gl=' + encodeURIComponent(gl || 'US');
    const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/search/suggest' + qs, http.RequestMethod.GET, undefined, 8000);
    const raw = data['suggestions'];
    if (!Array.isArray(raw)) {
      return [];
    }
    return (raw as Object[]).filter(item => typeof item === 'string' && (item as string).trim().length > 0).map(item => item as string);
  }

  static async fetchSearch(query: string, sp: string, hl: string, gl: string, more: boolean = false): Promise<BrowseSnapshot> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchSearch(query, sp, hl, gl, more);
    }
    const qs = '?q=' + encodeURIComponent(query) +
      (sp ? '&sp=' + encodeURIComponent(sp) : '') +
      '&hl=' + encodeURIComponent(hl || 'en') +
      '&gl=' + encodeURIComponent(gl || 'US') +
      (more ? '&more=1' : '');
    const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/search' + qs, http.RequestMethod.GET, undefined, 18000);
    const tabs = parseLinks(data['tabs'], cfg);
    return {
      title: asStr(data['title']),
      subtitle: asStr(data['subtitle']),
      description: asStr(data['description']),
      avatar: wrapMedia(asStr(data['avatar']), cfg),
      signedIn: asBool(data['signedIn']),
      ready: true,
      cards: parseCards(data['cards'], cfg),
      links: parseLinks(data['links'], cfg),
      tabs: tabs.length > 0 ? tabs : undefined,
      hasMore: asBool(data['hasMore'])
    };
  }

  static async fetchBrowse(browsePath: string, hl: string, gl: string, more: boolean = false): Promise<BrowseSnapshot> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchBrowse(browsePath, hl, gl, more);
    }
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    const bKey = cfg.serverUrl + '|' + (cfg.proxyMedia ? '1' : '0') + '|' + browsePath + '|' + safeHl + '|' + safeGl;
    if (!more) {
      const cached = RemoteBridgeClient.browseCache.get(bKey);
      if (cached && Date.now() - cached.at < BROWSE_CLIENT_CACHE_TTL_MS) {
        return cached.data;
      }
      const pending = RemoteBridgeClient.browseInFlight.get(bKey);
      if (pending) {
        return await pending;
      }
    }
    const reqGen = RemoteBridgeClient.cacheGeneration;
    const task = (async (): Promise<BrowseSnapshot> => {
      const qs = '?path=' + encodeURIComponent(browsePath) +
        '&hl=' + encodeURIComponent(safeHl) +
        '&gl=' + encodeURIComponent(safeGl) +
        (more ? '&more=1' : '');
      const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/browse' + qs, http.RequestMethod.GET, undefined, 18000);
      const tabs = parseLinks(data['tabs'], cfg);
      const snap: BrowseSnapshot = {
        title: asStr(data['title']),
        subtitle: asStr(data['subtitle']),
        description: asStr(data['description']),
        avatar: wrapMedia(asStr(data['avatar']), cfg),
        signedIn: asBool(data['signedIn']),
        ready: true,
        cards: parseCards(data['cards'], cfg),
        links: parseLinks(data['links'], cfg),
        tabs: tabs.length > 0 ? tabs : undefined,
        hasMore: asBool(data['hasMore'])
      };
      if (!more && reqGen === RemoteBridgeClient.cacheGeneration) {
        RemoteBridgeClient.putBrowseCache(bKey, snap);
      }
      return snap;
    })();
    if (!more) {
      RemoteBridgeClient.browseInFlight.set(bKey, task);
    }
    try {
      return await task;
    } finally {
      if (RemoteBridgeClient.browseInFlight.get(bKey) === task) {
        RemoteBridgeClient.browseInFlight.delete(bKey);
      }
    }
  }

  static async fetchWatchDetails(videoId: string, hl: string, gl: string): Promise<WatchDetails> {
    const ext = await RemoteBridgeClient.fetchWatchDetailsExtended(videoId, hl, gl);
    return ext.details;
  }

  static async fetchWatchDetailsExtended(videoId: string, hl: string, gl: string): Promise<BridgeWatchDetailsResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchWatchDetailsExtended(videoId, hl, gl);
    }
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    const wKey = cfg.serverUrl + '|' + (cfg.proxyMedia ? '1' : '0') + '|' + videoId + '|' + safeHl + '|' + safeGl;
    const cached = RemoteBridgeClient.watchDetailsCache.get(wKey);
    if (cached && Date.now() - cached.at < WATCH_CLIENT_CACHE_TTL_MS) {
      return cached.data;
    }
    const pending = RemoteBridgeClient.watchDetailsInFlight.get(wKey);
    if (pending) {
      return await pending;
    }
    const reqGen = RemoteBridgeClient.cacheGeneration;
    const task = (async (): Promise<BridgeWatchDetailsResult> => {
      const qs = '?hl=' + encodeURIComponent(safeHl) + '&gl=' + encodeURIComponent(safeGl);
      const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/watch/' + encodeURIComponent(videoId) + qs, http.RequestMethod.GET, undefined, 16000);
      const details: WatchDetails = {
        title: asStr(data['title']),
        channel: asStr(data['channel']),
        channelAvatar: wrapMedia(asStr(data['channelAvatar']), cfg),
        channelPath: asStr(data['channelPath']),
        description: asStr(data['description']),
        subscribed: asBool(data['subscribed']),
        disliked: asBool(data['disliked']),
        liveChat: asBool(data['liveChat']),
        related: parseCards(data['related'], cfg),
        views: asStr(data['views']),
        likes: asStr(data['likes']),
        liked: asBool(data['liked']),
        videoAspect: asNum(data['videoAspect'], 16 / 9),
        commentCount: asStr(data['commentCount']),
        commentNotice: asStr(data['commentNotice']),
        comments: parseCommentList(data['comments'], cfg)
      };
      const res: BridgeWatchDetailsResult = {
        details,
        channelId: asStr(data['channelId']),
        commentsContinuation: asStr(data['commentsContinuation']),
        commentsHasMore: asBool(data['commentsHasMore']),
        canComment: asBool(data['canComment']),
        signedIn: asBool(data['signedIn'])
      };
      if (reqGen === RemoteBridgeClient.cacheGeneration) {
        RemoteBridgeClient.putWatchDetailsCache(wKey, res);
      }
      return res;
    })();
    RemoteBridgeClient.watchDetailsInFlight.set(wKey, task);
    try {
      return await task;
    } finally {
      if (RemoteBridgeClient.watchDetailsInFlight.get(wKey) === task) {
        RemoteBridgeClient.watchDetailsInFlight.delete(wKey);
      }
    }
  }

  static async fetchCommentsPage(videoId: string, continuation: string, hl: string, gl: string): Promise<BridgeCommentsPageResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalInnerTubeClient.fetchCommentsPage(videoId, continuation, hl, gl);
    }
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    const cleanCont = (continuation || '').trim();
    if (!cleanCont) {
      const key = RemoteBridgeClient.commentsCacheKey(cfg, videoId, safeHl, safeGl);
      const cached = RemoteBridgeClient.commentsPageCache.get(key);
      if (cached && Date.now() - cached.at < COMMENTS_CLIENT_CACHE_TTL_MS) {
        return cached.data;
      }
      const pending = RemoteBridgeClient.commentsPageInFlight.get(key);
      if (pending) {
        return await pending;
      }
      const task = (async (): Promise<BridgeCommentsPageResult> => {
        const qs = '?hl=' + encodeURIComponent(safeHl) + '&gl=' + encodeURIComponent(safeGl);
        const data = await RemoteBridgeClient.requestJson(
          cfg.serverUrl,
          cfg.token,
          '/api/v1/watch/' + encodeURIComponent(videoId) + '/comments' + qs,
          http.RequestMethod.GET,
          undefined,
          16000
        );
        const result: BridgeCommentsPageResult = {
          comments: parseCommentList(data['comments'], cfg),
          commentCount: asStr(data['commentCount']),
          continuation: asStr(data['continuation']),
          hasMore: asBool(data['hasMore']),
          canComment: asBool(data['canComment'])
        };
        RemoteBridgeClient.putCommentsPageCache(key, result);
        return result;
      })();
      RemoteBridgeClient.commentsPageInFlight.set(key, task);
      try {
        return await task;
      } finally {
        if (RemoteBridgeClient.commentsPageInFlight.get(key) === task) {
          RemoteBridgeClient.commentsPageInFlight.delete(key);
        }
      }
    }
    const qs = '?hl=' + encodeURIComponent(safeHl) +
      '&gl=' + encodeURIComponent(safeGl) +
      '&continuation=' + encodeURIComponent(cleanCont);
    const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/watch/' + encodeURIComponent(videoId) + '/comments' + qs, http.RequestMethod.GET, undefined, 16000);
    return {
      comments: parseCommentList(data['comments'], cfg),
      commentCount: asStr(data['commentCount']),
      continuation: asStr(data['continuation']),
      hasMore: asBool(data['hasMore']),
      canComment: asBool(data['canComment'])
    };
  }

  static async fetchRepliesPage(videoId: string, commentId: string, continuation: string, hl: string, gl: string): Promise<BridgeRepliesPageResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.fetchRepliesPage(videoId, commentId, continuation, hl, gl);
    }
    const qs = '?hl=' + encodeURIComponent(hl || 'en') +
      '&gl=' + encodeURIComponent(gl || 'US') +
      (commentId ? '&commentId=' + encodeURIComponent(commentId) : '') +
      (continuation ? '&continuation=' + encodeURIComponent(continuation) : '');
    const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, '/api/v1/watch/' + encodeURIComponent(videoId) + '/replies' + qs, http.RequestMethod.GET, undefined, 16000);
    return {
      replies: parseCommentList(data['replies'], cfg),
      continuation: asStr(data['continuation']),
      hasMore: asBool(data['hasMore'])
    };
  }

  static async interactRating(videoId: string, action: string): Promise<BridgeRatingResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactRating(videoId, action);
    }
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/interact/rating',
      http.RequestMethod.POST,
      JSON.stringify({ videoId, action }),
      12000
    );
    if (data['ok'] === false) {
      const code = asStr(data['code']);
      const detail = asStr(data['message']) || asStr(data['error']) || 'Rating failed';
      throw new Error(code ? (code + ':' + detail) : detail);
    }
    return {
      ok: asBool(data['ok']),
      liked: asBool(data['liked']),
      disliked: asBool(data['disliked'])
    };
  }

  static async interactSubscribe(channelId: string, videoId: string, channelPath: string, subscribed: boolean): Promise<BridgeSubscribeResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactSubscribe(channelId, videoId, channelPath, subscribed);
    }
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/interact/subscribe',
      http.RequestMethod.POST,
      JSON.stringify({ channelId, videoId, channelPath, subscribed }),
      12000
    );
    return {
      ok: asBool(data['ok']),
      subscribed: asBool(data['subscribed']),
      channelId: asStr(data['channelId'])
    };
  }

  static async interactComment(videoId: string, text: string): Promise<BridgeCommentPostResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactComment(videoId, text);
    }
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/interact/comment',
      http.RequestMethod.POST,
      JSON.stringify({ videoId, text }),
      15000
    );
    const rawC = data['comment'];
    RemoteBridgeClient.invalidateCommentsPageCache(videoId);
    return {
      ok: asBool(data['ok']),
      comment: (rawC && typeof rawC === 'object') ? parseCommentItem(rawC as JsonObj, cfg) : undefined
    };
  }

  static async interactCommentReply(videoId: string, commentId: string, text: string): Promise<BridgeCommentPostResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactCommentReply(videoId, commentId, text);
    }
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/interact/comment/reply',
      http.RequestMethod.POST,
      JSON.stringify({ videoId, commentId, text }),
      15000
    );
    const rawR = data['reply'];
    RemoteBridgeClient.invalidateCommentsPageCache(videoId);
    return {
      ok: asBool(data['ok']),
      comment: (rawR && typeof rawR === 'object') ? parseCommentItem(rawR as JsonObj, cfg) : undefined
    };
  }

  static async interactCommentAction(videoId: string, commentId: string, action: string): Promise<BridgeRatingResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactCommentAction(videoId, commentId, action);
    }
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/interact/comment/action',
      http.RequestMethod.POST,
      JSON.stringify({ videoId, commentId, action }),
      12000
    );
    if (data['ok'] === false) {
      const code = asStr(data['code']);
      const detail = asStr(data['message']) || asStr(data['error']) || 'Rating failed';
      throw new Error(code ? (code + ':' + detail) : detail);
    }
    RemoteBridgeClient.invalidateCommentsPageCache(videoId);
    return {
      ok: asBool(data['ok']),
      liked: asBool(data['liked']),
      disliked: asBool(data['disliked'])
    };
  }

  static async interactFeedback(feedbackToken: string): Promise<boolean> {
    const tok = (feedbackToken || '').trim();
    if (!tok) {
      return false;
    }
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.interactFeedback(tok);
    }
    try {
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/interact/feedback',
        http.RequestMethod.POST,
        JSON.stringify({ feedbackToken: tok }),
        8000
      );
      return data['ok'] === true;
    } catch (_) {
      return false;
    }
  }

  static async reportPlaybackStats(report: PlaybackStatsReport): Promise<boolean> {
    if (!report.videoId) {
      return false;
    }
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.reportPlaybackStats(report);
    }
    try {
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/interact/watchtime',
        http.RequestMethod.POST,
        JSON.stringify(report),
        6000
      );
      return data['ok'] === true;
    } catch (_) {
      return false;
    }
  }

  static async fetchCloudNotificationsUnseen(hl: string, gl: string, refresh: boolean = false): Promise<CloudUnseenResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return { ok: false, signedIn: false, unseenCount: 0, requiresQCloud: true };
    }
    try {
      const q = '/api/v1/notifications/unseen?hl=' + encodeURIComponent(hl || 'zh-CN') +
        '&gl=' + encodeURIComponent(gl || 'US') +
        (refresh ? '&refresh=1' : '');
      const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, q, http.RequestMethod.GET, undefined, 8000);
      return {
        ok: data['ok'] !== false,
        signedIn: asBool(data['signedIn']),
        unseenCount: Math.max(0, Math.floor(asNum(data['unseenCount'])))
      };
    } catch (err) {
      const msg = String((err as Error)?.message || err);
      if (msg.includes('HTTP 404') || msg.includes('Not Found')) {
        return { ok: false, signedIn: false, unseenCount: 0, requiresUpgrade: true };
      }
      return { ok: false, signedIn: false, unseenCount: 0 };
    }
  }

  static async fetchCloudNotifications(hl: string, gl: string, refresh: boolean = false): Promise<CloudNotificationsResult> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return { ok: false, signedIn: false, unseenCount: 0, items: [], updatedAt: Date.now(), requiresQCloud: true };
    }
    try {
      const q = '/api/v1/notifications?hl=' + encodeURIComponent(hl || 'zh-CN') +
        '&gl=' + encodeURIComponent(gl || 'US') +
        (refresh ? '&refresh=1' : '');
      const data = await RemoteBridgeClient.requestJson(cfg.serverUrl, cfg.token, q, http.RequestMethod.GET, undefined, 12000);
      const rawItems: Object[] = Array.isArray(data['items']) ? (data['items'] as Object[]) : [];
      const items: CloudNotificationItem[] = [];
      for (let i = 0; i < rawItems.length; i++) {
        const it: Object = rawItems[i];
        if (!it || typeof it !== 'object') continue;
        const obj = it as JsonObj;
        const msg = asStr(obj['message']);
        if (!msg) continue;
        items.push({
          id: asStr(obj['id']) || ('n-' + i.toString()),
          message: msg,
          sentTimeText: asStr(obj['sentTimeText']),
          channelAvatar: wrapMedia(asStr(obj['channelAvatar']), cfg),
          videoThumb: wrapMedia(asStr(obj['videoThumb']), cfg),
          videoId: asStr(obj['videoId']),
          isShorts: asBool(obj['isShorts']),
          browsePath: asStr(obj['browsePath']),
          url: asStr(obj['url']),
          read: asBool(obj['read']),
          recordClickParams: asStr(obj['recordClickParams'])
        });
      }
      return {
        ok: true,
        signedIn: asBool(data['signedIn']),
        unseenCount: Math.max(0, Math.floor(asNum(data['unseenCount']))),
        items,
        updatedAt: asNum(data['updatedAt']) || Date.now()
      };
    } catch (err) {
      const msg = String((err as Error)?.message || err);
      if (msg.includes('HTTP 404') || msg.includes('Not Found')) {
        return {
          ok: false,
          signedIn: false,
          unseenCount: 0,
          items: [],
          updatedAt: Date.now(),
          requiresUpgrade: true,
          error: msg
        };
      }
      return {
        ok: false,
        signedIn: false,
        unseenCount: 0,
        items: [],
        updatedAt: Date.now(),
        error: msg
      };
    }
  }

  static async markCloudNotificationsRead(
    serializedInteraction: string,
    markAll: boolean,
    hl: string,
    gl: string
  ): Promise<boolean> {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return false;
    }
    try {
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/notifications/read',
        http.RequestMethod.POST,
        JSON.stringify({ serializedInteraction, markAll, hl, gl }),
        8000
      );
      return data['ok'] === true;
    } catch (_) {
      return false;
    }
  }

  static async createCommunityPost(text: string, hl: string, gl: string): Promise<CreatePostResult> {
    const cleanText = (text || '').trim();
    if (!cleanText) {
      return { ok: false, postId: '', channelId: '', text: '', webPostUrl: 'https://www.youtube.com/feed/you', code: 'EMPTY', error: 'Post text is empty' };
    }
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      return await LocalInnerTubeClient.createCommunityPost(cleanText, hl, gl);
    }
    try {
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/create/post',
        http.RequestMethod.POST,
        JSON.stringify({ text: cleanText, hl, gl }),
        15000
      );
      return {
        ok: data['ok'] === true,
        postId: asStr(data['postId']),
        channelId: asStr(data['channelId']),
        text: asStr(data['text']) || cleanText,
        webPostUrl: asStr(data['webPostUrl']) || 'https://www.youtube.com/feed/you',
        code: asStr(data['code']),
        error: asStr(data['error'])
      };
    } catch (err) {
      const msg = String((err as Error)?.message || err);
      if (msg.includes('HTTP 404') || msg.includes('Not Found')) {
        // Fallback transparently to local InnerTube if qCloud bridge hasn't OTA-upgraded to v1.3.22 yet.
        return await LocalInnerTubeClient.createCommunityPost(cleanText, hl, gl);
      }
      return {
        ok: false,
        postId: '',
        channelId: '',
        text: cleanText,
        webPostUrl: 'https://www.youtube.com/feed/you',
        code: msg.includes('401') || msg.includes('SIGN_IN_REQUIRED') ? 'SIGN_IN_REQUIRED' : 'POST_NOT_AVAILABLE',
        error: msg
      };
    }
  }

  static invalidateStreamManifest(videoId: string, reportClientFailure: boolean = false): void {
    if (videoId) {
      const suffix = '|' + videoId;
      const keys = Array.from(RemoteBridgeClient.streamManifestCache.keys());
      for (let i = 0; i < keys.length; i++) {
        if (keys[i].endsWith(suffix)) {
          RemoteBridgeClient.streamManifestCache.delete(keys[i]);
        }
      }
    }
    if (reportClientFailure) {
      LocalStreamSolver.reportStreamFailure(videoId);
    } else {
      LocalStreamSolver.invalidate(videoId);
    }
  }

  static async fetchStreamManifest(
    videoId: string,
    maxHeight?: number,
    forceRefresh: boolean = false,
    autoWarmHead: boolean = true
  ): Promise<BridgeStreamManifest> {
    const cfg = readBridgeConfigFromStorage();
    const targetHeight = maxHeight && maxHeight > 0 ? maxHeight : resolvePreferredPlaybackHeight(cfg.maxHeight);
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !cfg.proxyMedia || !RemoteBridgeClient.isBridgeCircuitClosed()) {
      return await LocalStreamSolver.resolveStream(videoId, targetHeight, forceRefresh, autoWarmHead);
    }
    const cacheKey = RemoteBridgeClient.streamCacheKey(cfg, targetHeight, videoId);
    if (forceRefresh) {
      RemoteBridgeClient.streamManifestCache.delete(cacheKey);
    } else {
      const cached = RemoteBridgeClient.getCachedStreamManifest(videoId, targetHeight);
      if (cached) {
        return {
          id: cached.id,
          title: cached.title,
          channel: cached.channel,
          durationSec: cached.durationSec,
          isLive: cached.isLive,
          hlsUrl: cached.hlsUrl,
          videoUrl: cached.videoUrl,
          audioUrl: cached.audioUrl,
          muxedUrl: cached.muxedUrl,
          playUrl: cached.playUrl,
          height: cached.height,
          aspect: cached.aspect,
          formats: cached.formats,
          playbackTrackingUrl: cached.playbackTrackingUrl,
          watchtimeTrackingUrl: cached.watchtimeTrackingUrl,
          fromCache: true
        };
      }
      const existingFlight = RemoteBridgeClient.streamManifestInFlight.get(cacheKey);
      if (existingFlight) {
        return await existingFlight;
      }
    }
    const reqGen = RemoteBridgeClient.cacheGeneration;
    const qs = '?maxHeight=' + encodeURIComponent(String(targetHeight)) + (forceRefresh ? '&refresh=1' : '');
    const reqPromise: Promise<BridgeStreamManifest> = RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/stream/' + encodeURIComponent(videoId) + qs,
      http.RequestMethod.GET,
      undefined,
      18000
    ).then((data: JsonObj): BridgeStreamManifest => {
      const manifest = parseStreamManifest(data, videoId, cfg);
      if (reqGen === RemoteBridgeClient.cacheGeneration) {
        RemoteBridgeClient.putStreamManifestCache(cacheKey, manifest);
      }
      return manifest;
    }).finally(() => {
      if (RemoteBridgeClient.streamManifestInFlight.get(cacheKey) === reqPromise) {
        RemoteBridgeClient.streamManifestInFlight.delete(cacheKey);
      }
    });
    if (!forceRefresh) {
      RemoteBridgeClient.streamManifestInFlight.set(cacheKey, reqPromise);
    }
    return await reqPromise;
  }

  static async preloadStreamManifests(
    ids: string[],
    maxHeight?: number,
    warmBytes: number = 1024 * 1024
  ): Promise<Map<string, BridgeStreamManifest>> {
    const cfg = readBridgeConfigFromStorage();
    const targetHeight = maxHeight && maxHeight > 0 ? maxHeight : resolvePreferredPlaybackHeight(cfg.maxHeight);
    const result = new Map<string, BridgeStreamManifest>();
    if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !cfg.proxyMedia) {
      const localMap = await LocalStreamSolver.preloadBatch(ids, targetHeight, warmBytes);
      const lKeys = Object.keys(localMap);
      for (let i = 0; i < lKeys.length; i++) {
        result.set(lKeys[i], localMap[lKeys[i]]);
      }
      return result;
    }
    const missing: string[] = [];
    for (let i = 0; i < ids.length; i++) {
      const vid = ids[i];
      if (!vid || vid.length !== 11) {
        continue;
      }
      const cached = RemoteBridgeClient.getCachedStreamManifest(vid, targetHeight);
      if (cached) {
        result.set(vid, cached);
      } else if (!missing.includes(vid)) {
        missing.push(vid);
      }
    }
    if (missing.length === 0) {
      return result;
    }
    const payload: Record<string, Object> = {
      'ids': missing.slice(0, 12),
      'maxHeight': targetHeight,
      'warmBytes': warmBytes
    };
    const data = await RemoteBridgeClient.requestJson(
      cfg.serverUrl,
      cfg.token,
      '/api/v1/stream/preload',
      http.RequestMethod.POST,
      JSON.stringify(payload),
      30000
    );
    const rawMap = data['manifests'];
    if (rawMap && typeof rawMap === 'object') {
      const obj = rawMap as JsonObj;
      const keys = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const vid = keys[i];
        const rawEntry = obj[vid];
        if (rawEntry && typeof rawEntry === 'object') {
          const manifest = parseStreamManifest(rawEntry as JsonObj, vid, cfg);
          const cacheKey = RemoteBridgeClient.streamCacheKey(cfg, targetHeight, vid);
          RemoteBridgeClient.putStreamManifestCache(cacheKey, manifest);
          result.set(vid, manifest);
        }
      }
    }
    return result;
  }

  private static isNotFoundError(err: Error | Object): boolean {
    const msg = String((err as Error)?.message || err || '').toLowerCase();
    return msg === 'not found' || msg.includes('http 404') || msg.includes(':not found');
  }

  private static putCaptionCatalogCache(key: string, data: BridgeCaptionCatalog): void {
    if (RemoteBridgeClient.captionCatalogCache.has(key)) {
      RemoteBridgeClient.captionCatalogCache.delete(key);
    }
    RemoteBridgeClient.captionCatalogCache.set(key, { at: Date.now(), data });
    while (RemoteBridgeClient.captionCatalogCache.size > CAPTION_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.captionCatalogCache.keys().next();
      if (first.done) {
        break;
      }
      RemoteBridgeClient.captionCatalogCache.delete(first.value);
    }
  }

  private static putCaptionCuesCache(key: string, data: BridgeCaptionCuesResult): void {
    if (RemoteBridgeClient.captionCuesCache.has(key)) {
      RemoteBridgeClient.captionCuesCache.delete(key);
    }
    RemoteBridgeClient.captionCuesCache.set(key, { at: Date.now(), data });
    while (RemoteBridgeClient.captionCuesCache.size > CAPTION_CLIENT_CACHE_MAX) {
      const first = RemoteBridgeClient.captionCuesCache.keys().next();
      if (first.done) {
        break;
      }
      RemoteBridgeClient.captionCuesCache.delete(first.value);
    }
  }

  static async fetchCaptionCatalog(
    videoId: string,
    hl: string,
    gl: string,
    forceRefresh: boolean = false
  ): Promise<BridgeCaptionCatalog> {
    const cfg = readBridgeConfigFromStorage();
    const cleanHl = (hl || 'zh-CN').trim() || 'zh-CN';
    const cleanGl = (gl || 'US').trim() || 'US';
    const useCloud = isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) && RemoteBridgeClient.isBridgeCircuitClosed();
    const cacheKey = (useCloud ? cfg.serverUrl : 'local') + '|' + videoId + '|' + cleanHl + '|' + cleanGl;
    if (forceRefresh) {
      RemoteBridgeClient.captionCatalogCache.delete(cacheKey);
    } else {
      const cached = RemoteBridgeClient.captionCatalogCache.get(cacheKey);
      if (cached && Date.now() - cached.at < CAPTION_CLIENT_CACHE_TTL_MS) {
        return cached.data;
      }
    }
    if (!useCloud) {
      const localRes = await LocalCaptionClient.fetchCaptionCatalog(videoId, cleanHl, cleanGl, forceRefresh);
      if (localRes.tracks.length > 0) {
        RemoteBridgeClient.putCaptionCatalogCache(cacheKey, localRes);
      }
      return localRes;
    }
    try {
      const qs = '?hl=' + encodeURIComponent(cleanHl) + '&gl=' + encodeURIComponent(cleanGl);
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/captions/' + encodeURIComponent(videoId) + qs,
        http.RequestMethod.GET,
        undefined,
        15000
      );
      const tracks: BridgeCaptionTrack[] = [];
      const rawTracks = data['tracks'];
      if (Array.isArray(rawTracks)) {
        for (let i = 0; i < rawTracks.length; i++) {
          const item = rawTracks[i] as JsonObj;
          if (!item || typeof item !== 'object') {
            continue;
          }
          const vssId = asStr(item['vssId']);
          const langCode = asStr(item['langCode']);
          if (!vssId && !langCode) {
            continue;
          }
          tracks.push({
            vssId: vssId || (asBool(item['isAuto']) ? 'a.' : '.') + langCode,
            langCode,
            name: asStr(item['name']) || langCode,
            kind: asStr(item['kind']) || (asBool(item['isAuto']) ? 'asr' : 'manual'),
            isAuto: asBool(item['isAuto']),
            isTranslatable: item['isTranslatable'] !== false
          });
        }
      }
      const translationLanguages: BridgeCaptionTranslationLang[] = [];
      const rawLangs = data['translationLanguages'];
      if (Array.isArray(rawLangs)) {
        for (let i = 0; i < rawLangs.length; i++) {
          const item = rawLangs[i] as JsonObj;
          if (!item || typeof item !== 'object') {
            continue;
          }
          const langCode = asStr(item['langCode']);
          if (!langCode) {
            continue;
          }
          translationLanguages.push({
            langCode,
            name: asStr(item['name']) || langCode
          });
        }
      }
      const catalog: BridgeCaptionCatalog = { videoId, tracks, translationLanguages };
      RemoteBridgeClient.putCaptionCatalogCache(cacheKey, catalog);
      return catalog;
    } catch (err) {
      if (RemoteBridgeClient.isNotFoundError(err as Error)) {
        return { videoId, tracks: [], translationLanguages: [], upgradeRequired: true };
      }
      throw err as Error;
    }
  }

  static async fetchCaptionCues(
    videoId: string,
    vssId: string,
    lang: string,
    tlang: string,
    hl: string,
    gl: string
  ): Promise<BridgeCaptionCuesResult> {
    const cfg = readBridgeConfigFromStorage();
    const cleanHl = (hl || 'zh-CN').trim() || 'zh-CN';
    const cleanGl = (gl || 'US').trim() || 'US';
    const cleanVss = (vssId || '').trim();
    const cleanLang = (lang || '').trim();
    const cleanTlang = (tlang || '').trim();
    const useCloud = isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) && RemoteBridgeClient.isBridgeCircuitClosed();
    const cacheKey = (useCloud ? cfg.serverUrl : 'local') + '|' + videoId + '|' + cleanVss + '|' + cleanLang + '|' + cleanTlang;
    const cached = RemoteBridgeClient.captionCuesCache.get(cacheKey);
    if (cached && Date.now() - cached.at < CAPTION_CLIENT_CACHE_TTL_MS) {
      return cached.data;
    }
    if (!useCloud) {
      const localRes = await LocalCaptionClient.fetchCaptionCues(videoId, cleanVss, cleanLang, cleanTlang, cleanHl, cleanGl);
      if (localRes.cues.length > 0) {
        RemoteBridgeClient.putCaptionCuesCache(cacheKey, localRes);
      }
      return localRes;
    }
    try {
      const qs = '?vssId=' + encodeURIComponent(cleanVss) +
        '&lang=' + encodeURIComponent(cleanLang) +
        '&tlang=' + encodeURIComponent(cleanTlang) +
        '&hl=' + encodeURIComponent(cleanHl) +
        '&gl=' + encodeURIComponent(cleanGl);
      const data = await RemoteBridgeClient.requestJson(
        cfg.serverUrl,
        cfg.token,
        '/api/v1/captions/' + encodeURIComponent(videoId) + '/cues' + qs,
        http.RequestMethod.GET,
        undefined,
        35000
      );
      const cues: BridgeCaptionCue[] = [];
      const rawCues = data['cues'];
      if (Array.isArray(rawCues)) {
        for (let i = 0; i < rawCues.length; i++) {
          const item = rawCues[i] as JsonObj;
          if (!item || typeof item !== 'object') {
            continue;
          }
          const text = asStr(item['text']);
          const startMs = asNum(item['startMs'], -1);
          const endMs = asNum(item['endMs'], -1);
          if (text && startMs >= 0 && endMs > startMs) {
            cues.push({ startMs, endMs, text });
          }
        }
      }
      const res: BridgeCaptionCuesResult = {
        videoId,
        vssId: asStr(data['vssId']) || cleanVss,
        langCode: asStr(data['langCode']) || cleanLang,
        name: asStr(data['name']),
        isAuto: asBool(data['isAuto']),
        tlang: asStr(data['tlang']) || cleanTlang,
        translatedBy: asStr(data['translatedBy']) || 'none',
        cues
      };
      if (cues.length > 0) {
        RemoteBridgeClient.putCaptionCuesCache(cacheKey, res);
      }
      return res;
    } catch (err) {
      if (RemoteBridgeClient.isNotFoundError(err as Error)) {
        return {
          videoId,
          vssId: cleanVss,
          langCode: cleanLang,
          name: '',
          isAuto: false,
          tlang: cleanTlang,
          translatedBy: 'none',
          cues: [],
          upgradeRequired: true
        };
      }
      throw err as Error;
    }
  }

  static async translateText(
    text: string,
    targetLang: string,
    sourceLang: string = 'auto',
    provider: string = 'google'
  ): Promise<BridgeTextTranslateResult> {
    const cleanProvider = (provider || 'google').trim().toLowerCase();
    const cfg = readBridgeConfigFromStorage();
    if (isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token)) {
      try {
        const bodyObj: Record<string, string> = {
          'text': text,
          'targetLang': targetLang,
          'sourceLang': sourceLang
        };
        if (cleanProvider && cleanProvider !== 'google') {
          bodyObj['provider'] = cleanProvider;
        }
        const data = await RemoteBridgeClient.requestJson(
          cfg.serverUrl,
          cfg.token,
          '/api/v1/translate',
          http.RequestMethod.POST,
          JSON.stringify(bodyObj),
          15000
        );
        return {
          ok: asBool(data['ok']),
          translatedText: asStr(data['translatedText']) || text,
          detectedSourceLang: asStr(data['detectedSourceLang']),
          translatedBy: asStr(data['translatedBy']) || 'google-translate'
        };
      } catch (err) {
        if (cleanProvider === 'google' && !RemoteBridgeClient.isNotFoundError(err as Error)) {
          throw err as Error;
        }
        if (cleanProvider !== 'google') {
          throw err as Error;
        }
        // Fallback to direct client Google translation when remote qCloud is still < v1.3.14
      }
    }
    const localRes = await LocalCaptionClient.translateText(text, targetLang, sourceLang);
    return {
      ok: true,
      translatedText: localRes.translatedText,
      detectedSourceLang: localRes.detectedSourceLang,
      translatedBy: 'google-translate'
    };
  }
}
