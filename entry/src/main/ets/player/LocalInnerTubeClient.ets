import { http } from '@kit.NetworkKit';
import { HttpPool } from './HttpPool';
import { parseJsonOffThread } from './JsonWorker';
import { url as arkUrl } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { tr, trf } from '../i18n/UiLanguage';
import { HomeCard, HomeSnapshot } from '../feed/HomeSnapshot';
import { BrowseLink, BrowseSnapshot } from '../feed/NativeBrowseData';
import { RelatedVideo, WatchDetails, WebComment } from './WatchDetails';
import { QtubeQidService } from '../qid/QtubeQidService';
import {
  buildInitialCommentsContinuationToken,
  cleanHomeLabels,
  collectCustomEmojisFromHeaderObj,
  extractCommentRunsFromContent,
  extractCommentToolbarActions,
  isAllChipLabel,
  resolveCommentEmojiRuns,
  sortCardsChronologically,
  WEB_CLIENT_VERSION,
  WEB_UA,
  YT_ORIGIN
} from './LocalApiHelpers';
import {
  buildYouTubeSapisidAuthHeader,
  extractYouTubeCookieValue,
  isSignedInYouTubeCookie,
  LocalYouTubeVisitor
} from './LocalYouTubeAuth';
import { LocalStreamSolver } from './LocalStreamSolver';
import type {
  BridgeCommentPostResult,
  BridgeCommentsPageResult,
  BridgeRatingResult,
  BridgeRepliesPageResult,
  BridgeShortsPageResult,
  BridgeSubscribeResult,
  BridgeWatchDetailsResult,
  CreatePostResult,
  PlaybackStatsReport
} from './RemoteBridgeClient';

export { buildYouTubeSapisidAuthHeader };

type JsonObj = Record<string, Object | null | undefined>;

const TAG = 'QtubeLocalApi';
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const FEED_CACHE_TTL_MS = 180 * 1000;
const BROWSE_CACHE_TTL_MS = 90 * 1000;
const HISTORY_BROWSE_CACHE_TTL_MS = 25 * 1000;
const WATCH_CACHE_TTL_MS = 180 * 1000;
const COMMENTS_CACHE_TTL_MS = 180 * 1000;
const ACCOUNT_CACHE_TTL_MS = 5 * 60 * 1000;
const CHANNEL_ID_CACHE_TTL_MS = 60 * 60 * 1000;
const CHANNEL_META_CACHE_TTL_MS = 15 * 60 * 1000;
const CONTINUATION_TTL_MS = 15 * 60 * 1000;
const COMMENT_META_TTL_MS = 30 * 60 * 1000;
const WATCH_COMMENTS_GRACE_MS = 1800;
const VISITOR_ENSURE_CAP_MS = 1500;
const INNERTUBE_MAX_LIMIT_BYTES = 16 * 1024 * 1024;
const MAX_FEED_CACHE_ENTRIES = 24;
const MAX_BROWSE_CACHE_ENTRIES = 24;
const MAX_CHANNEL_ID_CACHE_ENTRIES = 64;
const MAX_CHANNEL_META_CACHE_ENTRIES = 32;
const MAX_WATCH_CACHE_ENTRIES = 64;
const MAX_COMMENTS_CACHE_ENTRIES = 80;
const MAX_CONTINUATION_ENTRIES = 24;
const MAX_COMMENT_META_ENTRIES = 300;
const MAX_SHORTS_SEEN = 200;
const MAX_HOME_SEEN = 240;

interface CardFeedbackTokens {
  feedbackToken: string;
  dontRecommendToken: string;
}

interface ReelSequenceResult {
  cards: HomeCard[];
  hasMore: boolean;
}

interface TimedToken {
  token: string;
  at: number;
  page?: number;
  mode?: string;
  endpoint?: string; // 'browse' | 'search'
  channelTitle?: string;
  channelAvatar?: string;
}

interface TimedHomeSnapshot {
  at: number;
  data: HomeSnapshot;
}

interface TimedLabels {
  at: number;
  labels: string[];
}

interface TimedShortsResult {
  at: number;
  data: BridgeShortsPageResult;
}

interface TimedBrowseSnapshot {
  at: number;
  data: BrowseSnapshot;
}

interface TimedWatchResult {
  at: number;
  data: BridgeWatchDetailsResult;
}

interface TimedCommentsPageResult {
  at: number;
  data: BridgeCommentsPageResult;
}

interface TimedChannelId {
  at: number;
  browseId: string;
}

interface TimedChannelMeta {
  at: number;
  header: ChannelHeaderMeta;
  tabSpecs: ChannelTabSpec[];
}

interface FastCommentsOutcome {
  timedOut: boolean;
  data?: BridgeCommentsPageResult;
}

function isRetryableInnerTubeReadEndpoint(endpoint: string): boolean {
  return endpoint === 'browse' ||
    endpoint === 'next' ||
    endpoint === 'search' ||
    endpoint === 'navigation/resolve_url' ||
    endpoint === 'reel/reel_watch_sequence' ||
    endpoint === 'account/account_menu';
}

export interface LocalAccountSummary {
  name: string;
  handle: string;
  avatar: string;
}

interface TimedAccountSummary {
  at: number;
  data: LocalAccountSummary;
}

interface HomeChipMeta {
  label: string;
  token: string;
}

interface CommentActionMeta {
  likeAction: string;
  unlikeAction: string;
  dislikeAction: string;
  undislikeAction: string;
  replyParams: string;
  repliesContinuation: string;
  at: number;
}

interface CommentParamsMeta {
  params: string;
  at: number;
}

interface ParsedCommentsOut {
  comments: WebComment[];
  commentCount: string;
  continuation: string;
  hasMore: boolean;
  canComment: boolean;
}

interface ChannelHeaderMeta {
  title: string;
  subtitle: string;
  description: string;
  avatar: string;
}

interface ChannelTabSpec {
  key: string;
  title: string;
  params: string;
  selected: boolean;
}

interface CollectVideoOptions {
  forceShorts: boolean;
  skipShortsShelves: boolean;
  onlyShorts: boolean;
  limit: number;
  continuations: string[];
  shortsCollector?: HomeCard[];
  shortsSeen?: Set<string>;
  seedParamsOut?: string[];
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
  return typeof v === 'number' && Number.isFinite(v) ? v : 0;
}

function asBool(v: Object | null | undefined): boolean {
  return v === true;
}

function dig(root: Object | null | undefined, path: string[]): Object | null | undefined {
  let cur: Object | null | undefined = root;
  for (let i = 0; i < path.length; i++) {
    const o = asObj(cur);
    if (!o) return undefined;
    cur = o[path[i]];
  }
  return cur;
}

function textOf(node: Object | null | undefined): string {
  if (!node) return '';
  if (typeof node === 'string') return node.trim();
  const o = asObj(node);
  if (!o) return '';
  const simple = asStr(o['simpleText']);
  if (simple) return simple.trim();
  const content = asStr(o['content']);
  if (content) return content.trim();
  const runs = asArr(o['runs']);
  if (runs.length > 0) {
    let out = '';
    for (let i = 0; i < runs.length; i++) {
      const r = asObj(runs[i]);
      if (r) {
        const t = asStr(r['text']);
        if (t) out += t;
      }
    }
    if (out.trim()) return out.trim();
  }
  const textVal = asStr(o['text']);
  if (textVal) return textVal.trim();
  const acc = asObj(o['accessibility']);
  const accData = asObj(acc?.['accessibilityData']);
  const lbl = asStr(accData?.['label']);
  if (lbl) return lbl.trim();
  return '';
}

function normalizeUrl(raw: string): string {
  const s = (raw || '').trim();
  if (!s) return '';
  if (s.startsWith('//')) return 'https:' + s;
  return s;
}

function bestThumb(node: Object | null | undefined): string {
  if (!node) return '';
  let list: Object[] = [];
  if (Array.isArray(node)) {
    list = node as Object[];
  } else {
    const o = asObj(node);
    if (o) {
      const sources = asArr(o['sources']);
      const thumbs = asArr(o['thumbnails']);
      const img = asObj(o['image']);
      if (sources.length > 0) list = sources;
      else if (thumbs.length > 0) list = thumbs;
      else if (img) return bestThumb(img);
      else if (asStr(o['url'])) list = [o];
    }
  }
  let best = '';
  let bestW = -1;
  for (let i = 0; i < list.length; i++) {
    const t = asObj(list[i]);
    if (!t) continue;
    const u = normalizeUrl(asStr(t['url']));
    if (!u) continue;
    const w = asNum(t['width']);
    if (w >= bestW) {
      bestW = w;
      best = u;
    }
  }
  return best;
}

function fallbackThumb(id: string, shorts: boolean): string {
  if (!VIDEO_ID_RE.test(id)) return '';
  return shorts
    ? ('https://i.ytimg.com/vi/' + id + '/oar2.jpg')
    : ('https://i.ytimg.com/vi/' + id + '/hqdefault.jpg');
}

function isCustomFeedLabel(label: string): boolean {
  const s = (label || '').trim();
  if (!s) return true;
  return /custom\s*feed|自定义信息流|自訂動態消息/i.test(s);
}

function quickCookieSignature(cookie: string): string {
  const sid = extractYouTubeCookieValue(cookie, 'SAPISID') ||
    extractYouTubeCookieValue(cookie, '__Secure-3PAPISID') ||
    extractYouTubeCookieValue(cookie, 'SID');
  return sid ? sid.slice(0, 20) + ':' + cookie.length.toString() : 'guest';
}

function extractBrowseChannelPathFromEndpoint(ep: JsonObj | undefined): string {
  if (!ep) return '';
  const be = asObj(ep['browseEndpoint']);
  const canon = asStr(be?.['canonicalBaseUrl']).trim();
  if (canon && /^\/(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)/.test(canon)) {
    return canon;
  }
  const webCmd = asObj(asObj(ep['commandMetadata'])?.['webCommandMetadata']);
  const webUrl = asStr(webCmd?.['url']).trim();
  if (webUrl && /^\/(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)/.test(webUrl)) {
    return webUrl;
  }
  const bid = asStr(be?.['browseId']).trim();
  if (bid.startsWith('UC')) {
    return '/channel/' + bid;
  }
  return '';
}

function extractLocalFeedbackTokens(rawItem: JsonObj): CardFeedbackTokens {
  let feedbackToken = '';
  let dontRecommendToken = '';
  const visited: Object[] = [];
  const walk = (node: Object | null | undefined, depth: number, labelHint: string): void => {
    if (!node || typeof node !== 'object' || depth > 9) return;
    if (feedbackToken && dontRecommendToken) return;
    if (visited.includes(node)) return;
    visited.push(node);
    if (Array.isArray(node)) {
      const arr = node as Object[];
      for (let i = 0; i < arr.length; i++) {
        walk(arr[i], depth + 1, labelHint);
      }
      return;
    }
    const obj = node as JsonObj;
    const localText = textOf(obj['text'] ?? obj['title'] ?? obj['label']) || asStr(obj['accessibilityText']) || labelHint;
    const tok = asStr(obj['feedbackToken']);
    if (tok.length >= 12) {
      const low = localText.toLowerCase();
      if (/don't recommend|do not recommend|不再推荐|不推荐此频道|不推薦此頻道|チャンネルをおすすめに表示しない|채널 추천 안함/i.test(low)) {
        if (!dontRecommendToken) dontRecommendToken = tok;
      } else if (/not interested|不感兴趣|不感興趣|興味なし|관심 없음|no me interesa/i.test(low)) {
        if (!feedbackToken) feedbackToken = tok;
      } else if (!feedbackToken && !/report|举报|檢舉|save|保存|queue|队列|share|分享|watch later|稍后/i.test(low)) {
        feedbackToken = tok;
      }
    }
    const keys: string[] = [
      'menu', 'menuRenderer', 'items', 'listItems', 'contents', 'menuButton', 'buttonViewModel',
      'menuServiceItemRenderer', 'listItemViewModel', 'serviceEndpoint', 'feedbackEndpoint',
      'onTap', 'innertubeCommand', 'command', 'rendererContext', 'commandContext', 'sheetViewModel',
      'listViewModel', 'showSheetCommand', 'panelLoadingStrategy', 'inlineContent'
    ];
    for (let i = 0; i < keys.length; i++) {
      const child = obj[keys[i]];
      if (child) walk(child, depth + 1, localText);
    }
  };
  const metaVm = asObj(asObj(rawItem['metadata'])?.['lockupMetadataViewModel']) ?? asObj(rawItem['metadata']);
  if (rawItem['menu']) walk(rawItem['menu'], 0, '');
  if (metaVm?.['menuButton']) walk(metaVm['menuButton'], 0, '');
  if (rawItem['menuButton']) walk(rawItem['menuButton'], 0, '');
  return { feedbackToken, dontRecommendToken };
}

function safeLocalStatsTrackingUrl(rawUrl: string): string {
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

function generateLocalCpn(): string {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  let out = '';
  for (let i = 0; i < 16; i++) {
    out += chars.charAt(Math.floor(Math.random() * chars.length));
  }
  return out;
}

function extractRawVideoCard(rawNode: Object | null | undefined, forceShorts: boolean, seedParamsOut?: string[]): HomeCard | undefined {
  const o = asObj(rawNode);
  if (!o) return undefined;

  // Unwrap richItemRenderer
  const richItem = asObj(o['richItemRenderer']);
  if (richItem) {
    return extractRawVideoCard(richItem['content'], forceShorts, seedParamsOut);
  }

  // 1. lockupViewModel (modern YouTube Web Home, Channel Videos, Subscriptions, Watch Related)
  const lockup = asObj(o['lockupViewModel']) ?? (asStr(o['contentId']) ? o : undefined);
  if (lockup && asStr(lockup['contentId'])) {
    const cType = asStr(lockup['contentType']);
    if (cType === 'LOCKUP_CONTENT_TYPE_PLAYLIST' || cType === 'LOCKUP_CONTENT_TYPE_PODCAST') {
      return undefined;
    }
    const id = asStr(lockup['contentId']);
    if (!VIDEO_ID_RE.test(id)) return undefined;
    const metaOuter = asObj(lockup['metadata']);
    const metaVm = asObj(metaOuter?.['lockupMetadataViewModel']) ?? metaOuter;
    const title = textOf(metaVm?.['title']);
    if (!title) return undefined;

    const metaInner = asObj(asObj(metaVm?.['metadata'])?.['contentMetadataViewModel']);
    const rows = asArr(metaInner?.['metadataRows']);
    const parts: string[] = [];
    for (let r = 0; r < rows.length; r++) {
      const row = asObj(rows[r]);
      const mp = asArr(row?.['metadataParts']);
      for (let m = 0; m < mp.length; m++) {
        const partObj = asObj(mp[m]);
        const s = textOf(partObj?.['text']);
        if (s) parts.push(s);
      }
    }
    const author = parts.length > 0 ? parts[0] : '';
    const stats = parts.length > 1 ? parts.slice(1).join(' · ') : '';

    const imgWrap = asObj(metaVm?.['image']);
    const decAvatar = asObj(imgWrap?.['decoratedAvatarViewModel']);
    const avatarVm = asObj(asObj(decAvatar?.['avatar'])?.['avatarViewModel']);
    const avatar = bestThumb(avatarVm?.['image'] ?? decAvatar?.['avatar']);

    const cImg = asObj(lockup['contentImage']);
    const thumbVm = asObj(cImg?.['thumbnailViewModel']) ?? cImg;
    const image = bestThumb(thumbVm?.['image']) || fallbackThumb(id, forceShorts);

    let duration = '';
    let isLive = false;
    const overlays = asArr(thumbVm?.['overlays']);
    for (let i = 0; i < overlays.length; i++) {
      const ov = asObj(overlays[i]);
      const badgeVm = asObj(ov?.['thumbnailOverlayBadgeViewModel']);
      const badges = asArr(badgeVm?.['thumbnailBadges']);
      for (let j = 0; j < badges.length; j++) {
        const b = asObj(asObj(badges[j])?.['thumbnailBadgeViewModel']);
        const bt = asStr(b?.['text']).trim();
        const style = asStr(b?.['badgeStyle']);
        if (style.includes('LIVE') || /^(?:LIVE|直播)$/i.test(bt)) {
          isLive = true;
          duration = 'LIVE';
          break;
        }
        if (bt && /\d:\d\d/.test(bt)) {
          duration = bt;
          break;
        }
      }
      if (duration) break;
    }

    const shorts = forceShorts || cType === 'LOCKUP_CONTENT_TYPE_SHORT';
    const fb = extractLocalFeedbackTokens(lockup);
    return {
      id,
      title,
      author,
      avatar,
      stats,
      image,
      duration: isLive ? 'LIVE' : (shorts ? 'Shorts' : duration),
      shorts,
      feedbackToken: fb.feedbackToken || undefined,
      dontRecommendToken: fb.dontRecommendToken || undefined
    };
  }

  // 2. shortsLockupViewModel / reelItemRenderer
  const shortsVm = asObj(o['shortsLockupViewModel']) ?? (asObj(o['overlayMetadata']) && asObj(o['onTap']) ? o : undefined);
  if (shortsVm) {
    const onTap = asObj(shortsVm['onTap']);
    const cmd = asObj(onTap?.['innertubeCommand']);
    const reelEp = asObj(cmd?.['reelWatchEndpoint']);
    const watchEp = asObj(cmd?.['watchEndpoint']);
    const id = asStr(reelEp?.['videoId']) || asStr(watchEp?.['videoId']);
    if (!VIDEO_ID_RE.test(id)) return undefined;
    const seqParam = asStr(reelEp?.['params']);
    if (seqParam && seedParamsOut && seedParamsOut.length === 0) {
      seedParamsOut.push(seqParam);
    }
    const ovMeta = asObj(shortsVm['overlayMetadata']);
    const title = textOf(ovMeta?.['primaryText']) || asStr(shortsVm['accessibilityText']) || 'Shorts';
    const stats = textOf(ovMeta?.['secondaryText']);
    const image = bestThumb(shortsVm['thumbnail'] ?? shortsVm['thumbnailViewModel']) || fallbackThumb(id, true);
    const fb = extractLocalFeedbackTokens(shortsVm);
    return {
      id,
      title,
      author: '',
      avatar: '',
      stats,
      image,
      duration: 'Shorts',
      shorts: true,
      feedbackToken: fb.feedbackToken || undefined,
      dontRecommendToken: fb.dontRecommendToken || undefined
    };
  }

  const reelItem = asObj(o['reelItemRenderer']);
  if (reelItem) {
    const reelEp = asObj(asObj(reelItem['navigationEndpoint'])?.['reelWatchEndpoint']);
    const id = asStr(reelItem['videoId']) || asStr(reelEp?.['videoId']);
    if (!VIDEO_ID_RE.test(id)) return undefined;
    const seqParam = asStr(reelEp?.['params']);
    if (seqParam && seedParamsOut && seedParamsOut.length === 0) {
      seedParamsOut.push(seqParam);
    }
    const title = textOf(reelItem['headline']) || textOf(reelItem['title']) || 'Shorts';
    const stats = textOf(reelItem['viewCountText']);
    const image = bestThumb(reelItem['thumbnail']) || fallbackThumb(id, true);
    const fb = extractLocalFeedbackTokens(reelItem);
    return {
      id,
      title,
      author: '',
      avatar: '',
      stats,
      image,
      duration: 'Shorts',
      shorts: true,
      feedbackToken: fb.feedbackToken || undefined,
      dontRecommendToken: fb.dontRecommendToken || undefined
    };
  }

  // 3. Classic videoRenderer / compactVideoRenderer / gridVideoRenderer / playlistVideoRenderer
  const vObj = asObj(o['videoRenderer']) ?? asObj(o['compactVideoRenderer']) ??
    asObj(o['gridVideoRenderer']) ?? asObj(o['playlistVideoRenderer']) ??
    (VIDEO_ID_RE.test(asStr(o['videoId'])) ? o : undefined);
  if (vObj) {
    const id = asStr(vObj['videoId']);
    if (!VIDEO_ID_RE.test(id)) return undefined;
    const title = textOf(vObj['title']);
    if (!title) return undefined;
    const author = textOf(vObj['ownerText']) || textOf(vObj['longBylineText']) || textOf(vObj['shortBylineText']);
    const thumbSup = asObj(vObj['channelThumbnailSupportedRenderers']);
    const avatar = bestThumb(asObj(thumbSup?.['channelThumbnailWithLinkRenderer'])?.['thumbnail'] ?? vObj['channelThumbnail']);
    const views = textOf(vObj['shortViewCountText']) || textOf(vObj['viewCountText']);
    const published = textOf(vObj['publishedTimeText']);
    const statsParts: string[] = [];
    if (views) statsParts.push(views);
    if (published) statsParts.push(published);
    const stats = statsParts.join(' · ');
    const duration = textOf(vObj['lengthText']);
    let isLive = false;
    const badges = asArr(vObj['badges']);
    for (let i = 0; i < badges.length; i++) {
      const b = asObj(asObj(badges[i])?.['metadataBadgeRenderer']);
      const style = asStr(b?.['style']);
      const lbl = asStr(b?.['label']);
      if (style.includes('LIVE') || /live|直播/i.test(lbl)) {
        isLive = true;
        break;
      }
    }
    const navUrl = asStr(dig(vObj, ['navigationEndpoint', 'commandMetadata', 'webCommandMetadata', 'url']));
    const shorts = forceShorts || navUrl.includes('/shorts/') ||
      Boolean(asObj(asObj(vObj['navigationEndpoint'])?.['reelWatchEndpoint']));
    const image = bestThumb(vObj['thumbnail']) || fallbackThumb(id, shorts);
    const fb = extractLocalFeedbackTokens(vObj);
    return {
      id,
      title,
      author,
      avatar,
      stats,
      image,
      duration: isLive ? 'LIVE' : (shorts ? 'Shorts' : duration),
      shorts,
      feedbackToken: fb.feedbackToken || undefined,
      dontRecommendToken: fb.dontRecommendToken || undefined
    };
  }

  return undefined;
}

function collectRawVideoCards(
  node: Object | null | undefined,
  seen: Set<string>,
  out: HomeCard[],
  options: CollectVideoOptions
): void {
  if (!node || typeof node !== 'object' || out.length >= options.limit) {
    return;
  }
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (out.length >= options.limit) break;
      collectRawVideoCards(arr[i], seen, out, options);
    }
    return;
  }
  const o = node as JsonObj;

  // Continuation token discovery
  const contItem = asObj(o['continuationItemRenderer']);
  if (contItem) {
    const ep = asObj(contItem['continuationEndpoint']);
    const tok = asStr(asObj(ep?.['continuationCommand'])?.['token']);
    if (tok && !options.continuations.includes(tok)) {
      options.continuations.push(tok);
    }
    return;
  }

  // Shorts shelf detection (richShelfRenderer / reelShelfRenderer)
  const richShelf = asObj(o['richShelfRenderer']);
  const reelShelf = asObj(o['reelShelfRenderer']);
  if (richShelf || reelShelf) {
    const shelfObj = richShelf ?? reelShelf;
    const shelfTitle = textOf(shelfObj?.['title']);
    const shelfItems = asArr(shelfObj?.['contents']).length > 0 ? asArr(shelfObj?.['contents']) : asArr(shelfObj?.['items']);
    let looksShorts = Boolean(reelShelf) || /shorts/i.test(shelfTitle);
    if (!looksShorts && shelfItems.length > 0) {
      const first0 = asObj(shelfItems[0]);
      const firstInner = asObj(asObj(first0?.['richItemRenderer'])?.['content']) ?? first0;
      if (firstInner && (asObj(firstInner['shortsLockupViewModel']) || asObj(firstInner['reelItemRenderer']))) {
        looksShorts = true;
      }
    }
    if (looksShorts && options.skipShortsShelves) {
      // Opportunistically harvest Shorts into background shorts pool while skipping on Home!
      if (options.shortsCollector && options.shortsSeen) {
        collectRawVideoCards(shelfItems, options.shortsSeen, options.shortsCollector, {
          forceShorts: true,
          skipShortsShelves: false,
          onlyShorts: true,
          limit: 60,
          continuations: []
        });
      }
      return;
    }
    collectRawVideoCards(shelfItems, seen, out, {
      forceShorts: options.forceShorts || looksShorts,
      skipShortsShelves: options.skipShortsShelves,
      onlyShorts: options.onlyShorts,
      limit: options.limit,
      continuations: options.continuations,
      shortsCollector: options.shortsCollector,
      shortsSeen: options.shortsSeen,
      seedParamsOut: options.seedParamsOut
    });
    return;
  }

  // Try direct card extraction
  const card = extractRawVideoCard(o, options.forceShorts, options.seedParamsOut);
  if (card) {
    if (options.onlyShorts) {
      if (card.shorts && !seen.has(card.id)) {
        seen.add(card.id);
        out.push(card);
      }
    } else if (options.skipShortsShelves && card.shorts) {
      if (options.shortsCollector && options.shortsSeen && !options.shortsSeen.has(card.id)) {
        options.shortsSeen.add(card.id);
        options.shortsCollector.push(card);
      }
    } else if (!seen.has(card.id)) {
      seen.add(card.id);
      out.push(card);
    }
    return;
  }

  // Recurse into known container fields only (fast, bounded, avoids traversing unrelated metadata trees)
  const containerKeys: string[] = [
    'contents', 'tabs', 'tabRenderer', 'content', 'richGridRenderer', 'richSectionRenderer',
    'sectionListRenderer', 'itemSectionRenderer', 'shelfRenderer', 'horizontalListRenderer',
    'gridRenderer', 'expandedShelfContentsRenderer', 'playlistVideoListRenderer', 'items',
    'twoColumnBrowseResultsRenderer', 'twoColumnSearchResultsRenderer', 'primaryContents',
    'secondaryResults', 'twoColumnWatchNextResults', 'results',
    'onResponseReceivedActions', 'onResponseReceivedEndpoints',
    'appendContinuationItemsAction', 'reloadContinuationItemsCommand', 'continuationItems'
  ];
  for (let k = 0; k < containerKeys.length; k++) {
    if (out.length >= options.limit) break;
    const child = o[containerKeys[k]];
    if (child && typeof child === 'object') {
      if (containerKeys[k] === 'tabRenderer') {
        const tr = asObj(child);
        if (tr && tr['selected'] === false) continue;
      }
      collectRawVideoCards(child, seen, out, options);
    }
  }
}

function collectRawChannels(node: Object | null | undefined, seen: Set<string>, out: HomeCard[], links: BrowseLink[], limit: number): void {
  if (!node || typeof node !== 'object' || out.length >= limit) return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (out.length >= limit) break;
      collectRawChannels(arr[i], seen, out, links, limit);
    }
    return;
  }
  const o = node as JsonObj;
  const cr = asObj(o['channelRenderer']) ?? asObj(o['gridChannelRenderer']) ?? asObj(o['compactChannelRenderer']);
  if (cr) {
    const p = extractBrowseChannelPathFromEndpoint(asObj(cr['navigationEndpoint'])) ||
      (asStr(cr['channelId']).startsWith('UC') ? ('/channel/' + asStr(cr['channelId'])) : '');
    if (p && !seen.has(p)) {
      seen.add(p);
      const title = textOf(cr['title']) || p;
      const avatar = bestThumb(cr['thumbnail']);
      const statsParts: string[] = [];
      const subs = textOf(cr['subscriberCountText']);
      const vids = textOf(cr['videoCountText']);
      if (subs) statsParts.push(subs);
      if (vids) statsParts.push(vids);
      links.push({ title, path: p, avatar });
      out.push({
        id: p,
        title,
        author: '',
        avatar: '',
        stats: statsParts.join(' · '),
        image: avatar,
        duration: '频道卡片',
        shorts: false,
        browsePath: p
      });
    }
    return;
  }
  const keys = Object.keys(o);
  for (let i = 0; i < keys.length; i++) {
    if (out.length >= limit) break;
    const child = o[keys[i]];
    if (child && typeof child === 'object') {
      collectRawChannels(child, seen, out, links, limit);
    }
  }
}

function collectRawPlaylists(node: Object | null | undefined, seen: Set<string>, out: HomeCard[], links: BrowseLink[], limit: number): void {
  if (!node || typeof node !== 'object' || out.length >= limit) return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (out.length >= limit) break;
      collectRawPlaylists(arr[i], seen, out, links, limit);
    }
    return;
  }
  const o = node as JsonObj;
  const pr = asObj(o['playlistRenderer']) ?? asObj(o['gridPlaylistRenderer']) ?? asObj(o['compactPlaylistRenderer']);
  if (pr) {
    const pid = asStr(pr['playlistId']).trim();
    if (pid && !VIDEO_ID_RE.test(pid)) {
      const p = '/playlist?list=' + pid;
      if (!seen.has(p)) {
        seen.add(p);
        const title = textOf(pr['title']) || 'Playlist';
        const img = bestThumb(pr['thumbnails'] ?? pr['thumbnail']);
        const stats = textOf(pr['videoCountText']) || asStr(pr['videoCount']);
        const author = textOf(pr['shortBylineText']) || textOf(pr['longBylineText']);
        links.push({ title, path: p, avatar: img });
        out.push({
          id: p,
          title,
          author,
          avatar: '',
          stats,
          image: img,
          duration: '播放列表卡片',
          shorts: false,
          browsePath: p
        });
      }
    }
    return;
  }
  const lockup = asObj(o['lockupViewModel']);
  if (lockup) {
    const cType = asStr(lockup['contentType']);
    const pid = asStr(lockup['contentId']).trim();
    if (pid && !VIDEO_ID_RE.test(pid) && (cType === 'LOCKUP_CONTENT_TYPE_PLAYLIST' || cType === 'LOCKUP_CONTENT_TYPE_PODCAST' || pid.startsWith('PL') || pid.startsWith('OL') || pid.startsWith('RD'))) {
      const p = '/playlist?list=' + pid;
      if (!seen.has(p)) {
        seen.add(p);
        const metaVm = asObj(asObj(lockup['metadata'])?.['lockupMetadataViewModel']);
        const title = textOf(metaVm?.['title']) || 'Playlist';
        const cImg = asObj(lockup['contentImage']);
        const colThumb = asObj(cImg?.['collectionThumbnailViewModel']);
        const priThumb = asObj(colThumb?.['primaryThumbnail']);
        const thumbVm = asObj(priThumb?.['thumbnailViewModel']) ?? asObj(cImg?.['thumbnailViewModel']);
        const img = bestThumb(thumbVm?.['image']);
        let countText = '';
        const overlays = asArr(thumbVm?.['overlays']);
        for (let i = 0; i < overlays.length; i++) {
          const badges = asArr(asObj(asObj(overlays[i])?.['thumbnailOverlayBadgeViewModel'])?.['thumbnailBadges']);
          for (let j = 0; j < badges.length; j++) {
            const bt = asStr(asObj(asObj(badges[j])?.['thumbnailBadgeViewModel'])?.['text']).trim();
            if (bt) { countText = bt; break; }
          }
          if (countText) break;
        }
        const metaParts: string[] = [];
        const metaInner = asObj(asObj(metaVm?.['metadata'])?.['contentMetadataViewModel']);
        const rows = asArr(metaInner?.['metadataRows']);
        for (let r = 0; r < rows.length; r++) {
          const mp = asArr(asObj(rows[r])?.['metadataParts']);
          for (let m = 0; m < mp.length; m++) {
            const s = textOf(asObj(mp[m])?.['text']);
            if (s && !/查看完整播放列表|view full playlist/i.test(s)) {
              metaParts.push(s);
            }
          }
        }
        const statsParts: string[] = [];
        if (countText) statsParts.push(countText);
        for (let m = 0; m < metaParts.length; m++) {
          statsParts.push(metaParts[m]);
        }
        const plAuthor = metaParts.length > 0 ? metaParts[0] : '';
        links.push({ title, path: p, avatar: img });
        out.push({
          id: p,
          title,
          author: plAuthor,
          avatar: '',
          stats: statsParts.join(' · '),
          image: img,
          duration: '播放列表卡片',
          shorts: false,
          browsePath: p
        });
      }
    }
    return;
  }
  const keys = Object.keys(o);
  for (let i = 0; i < keys.length; i++) {
    if (out.length >= limit) break;
    const child = o[keys[i]];
    if (child && typeof child === 'object') {
      collectRawPlaylists(child, seen, out, links, limit);
    }
  }
}

function collectHomeChips(node: Object | null | undefined, out: HomeChipMeta[], seen: Set<string>): void {
  if (!node || typeof node !== 'object' || out.length >= 24) return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length; i++) {
      collectHomeChips(arr[i], out, seen);
    }
    return;
  }
  const o = node as JsonObj;
  const chip = asObj(o['chipCloudChipRenderer']);
  if (chip) {
    const label = textOf(chip['text']);
    const tok = asStr(asObj(asObj(chip['navigationEndpoint'])?.['continuationCommand'])?.['token']);
    if (label && !isCustomFeedLabel(label) && !seen.has(label)) {
      seen.add(label);
      out.push({ label, token: isAllChipLabel(label) ? '' : tok });
    }
    return;
  }
  const keys: string[] = [
    'contents', 'twoColumnBrowseResultsRenderer', 'tabs', 'tabRenderer', 'content',
    'richGridRenderer', 'header', 'feedFilterChipBarRenderer', 'chipCloudRenderer', 'chips'
  ];
  for (let i = 0; i < keys.length; i++) {
    const child = o[keys[i]];
    if (child && typeof child === 'object') {
      collectHomeChips(child, out, seen);
    }
  }
}

function extractRawChannelHeader(data: JsonObj, fallbackPath: string): ChannelHeaderMeta {
  const header = asObj(data['header']);
  const pageHeader = asObj(header?.['pageHeaderRenderer']);
  const phVm = asObj(asObj(pageHeader?.['content'])?.['pageHeaderViewModel']);
  const c4 = asObj(header?.['c4TabbedHeaderRenderer']);
  const meta = asObj(asObj(data['metadata'])?.['channelMetadataRenderer']);

  const title = textOf(dig(phVm, ['title', 'dynamicTextViewModel', 'text'])) ||
    asStr(pageHeader?.['pageTitle']) ||
    textOf(c4?.['title']) ||
    asStr(meta?.['title']) || '';

  const imgWrap = asObj(phVm?.['image']);
  const decAv = asObj(imgWrap?.['decoratedAvatarViewModel']);
  const avVm = asObj(asObj(decAv?.['avatar'])?.['avatarViewModel']);
  const avatar = bestThumb(avVm?.['image']) || bestThumb(c4?.['avatar']) || bestThumb(meta?.['avatar']);

  const descVm = asObj(asObj(phVm?.['description'])?.['descriptionPreviewViewModel']);
  const description = textOf(descVm?.['description']) || asStr(meta?.['description']) || '';

  const parts: string[] = [];
  const metaVm = asObj(asObj(phVm?.['metadata'])?.['contentMetadataViewModel']);
  const rows = asArr(metaVm?.['metadataRows']);
  for (let r = 0; r < rows.length; r++) {
    const row = asObj(rows[r]);
    const mp = asArr(row?.['metadataParts']);
    for (let m = 0; m < mp.length; m++) {
      const partObj = asObj(mp[m]);
      const tObj = asObj(partObj?.['text']);
      const rawContent = asStr(tObj?.['content']).trim();
      const runs = asArr(tObj?.['commandRuns']);
      const attachRuns = asArr(tObj?.['attachmentRuns']);
      let piece = rawContent;
      if (piece && attachRuns.length > 0) {
        const a0 = asObj(attachRuns[0]);
        const idx = asNum(a0?.['startIndex']);
        if (idx > 0 && idx < piece.length) {
          piece = piece.slice(0, idx).trim() + ' · ' + piece.slice(idx).trim();
        }
      }
      if (!piece && runs.length === 0) {
        piece = textOf(tObj);
      }
      if (piece) parts.push(piece);
    }
  }
  let subtitle = parts.join(' · ');
  if (!subtitle) {
    const subs = textOf(c4?.['subscriberCountText']);
    const vanity = asStr(meta?.['vanityChannelUrl']);
    let handle = '';
    if (vanity) {
      const slash = vanity.indexOf('youtube.com/');
      if (slash >= 0) handle = vanity.slice(slash + 'youtube.com/'.length).replace(/^\/+/, '');
    }
    const fb: string[] = [];
    if (handle) fb.push(handle);
    if (subs) fb.push(subs);
    subtitle = fb.join(' · ') || fallbackPath.replace(/^\/+/, '');
  }
  return { title, subtitle, description, avatar };
}

function extractRawChannelTabs(data: JsonObj): ChannelTabSpec[] {
  const out: ChannelTabSpec[] = [];
  const twoCol = asObj(asObj(data['contents'])?.['twoColumnBrowseResultsRenderer']);
  const tabsArr = asArr(twoCol?.['tabs']);
  for (let i = 0; i < tabsArr.length; i++) {
    const tr = asObj(asObj(tabsArr[i])?.['tabRenderer']);
    if (!tr) continue;
    const ep = asObj(tr['endpoint']);
    const be = asObj(ep?.['browseEndpoint']);
    const params = asStr(be?.['params']);
    const url = asStr(asObj(asObj(ep?.['commandMetadata'])?.['webCommandMetadata'])?.['url']).toLowerCase();
    const title = asStr(tr['title']).trim();
    const selected = asBool(tr['selected']);
    let key = '';
    if (url.endsWith('/videos')) key = 'videos';
    else if (url.endsWith('/shorts')) key = 'shorts';
    else if (url.endsWith('/streams') || url.endsWith('/live')) key = 'streams';
    else if (url.endsWith('/playlists')) key = 'playlists';
    else if (url.endsWith('/featured') || (!url.includes('/', 2) && title)) key = 'featured';
    if (key) {
      out.push({ key, title, params, selected });
    }
  }
  return out;
}

export class LocalInnerTubeClient {
  private static lastCookieSig: string = '';
  private static homeFeedCache: Map<string, TimedHomeSnapshot> = new Map();
  private static homeInFlight: Map<string, Promise<HomeSnapshot>> = new Map();
  private static homeLabelsByLocale: Map<string, TimedLabels> = new Map();
  private static shortsFeedCache: Map<string, TimedShortsResult> = new Map();
  private static shortsInFlight: Map<string, Promise<BridgeShortsPageResult>> = new Map();
  private static shortsCancelGens: Map<string, number> = new Map();
  private static searchFeedCache: Map<string, TimedBrowseSnapshot> = new Map();
  private static browseCache: Map<string, TimedBrowseSnapshot> = new Map();
  private static browseInFlight: Map<string, Promise<BrowseSnapshot>> = new Map();
  private static channelIdCache: Map<string, TimedChannelId> = new Map();
  private static channelMetaCache: Map<string, TimedChannelMeta> = new Map();
  private static watchCache: Map<string, TimedWatchResult> = new Map();
  private static watchInFlight: Map<string, Promise<BridgeWatchDetailsResult>> = new Map();
  private static commentsPageCache: Map<string, TimedCommentsPageResult> = new Map();
  private static commentsPageInFlight: Map<string, Promise<BridgeCommentsPageResult>> = new Map();
  private static accountCache?: TimedAccountSummary = undefined;
  private static shortsRefreshRound: number = 0;
  private static homeChips: Map<string, HomeChipMeta[]> = new Map();
  private static homeContinuations: Map<string, TimedToken> = new Map();
  private static shortsContinuations: Map<string, TimedToken> = new Map();
  private static shortsReelContinuations: Map<string, TimedToken> = new Map();
  private static shortsSeedParams: Map<string, string> = new Map();
  private static shortsPool: HomeCard[] = [];
  private static recentHomeIds: Set<string> = new Set();
  private static recentShortsIds: Set<string> = new Set();
  private static searchContinuations: Map<string, TimedToken> = new Map();
  private static browseContinuations: Map<string, TimedToken> = new Map();
  private static commentActionCache: Map<string, CommentActionMeta> = new Map();
  private static videoCommentParams: Map<string, CommentParamsMeta> = new Map();

  static clearCaches(): void {
    LocalYouTubeVisitor.clear();
    LocalInnerTubeClient.homeFeedCache.clear();
    LocalInnerTubeClient.homeInFlight.clear();
    LocalInnerTubeClient.homeLabelsByLocale.clear();
    LocalInnerTubeClient.shortsFeedCache.clear();
    LocalInnerTubeClient.shortsInFlight.clear();
    LocalInnerTubeClient.searchFeedCache.clear();
    LocalInnerTubeClient.browseCache.clear();
    LocalInnerTubeClient.browseInFlight.clear();
    LocalInnerTubeClient.channelIdCache.clear();
    LocalInnerTubeClient.channelMetaCache.clear();
    LocalInnerTubeClient.watchCache.clear();
    LocalInnerTubeClient.watchInFlight.clear();
    LocalInnerTubeClient.commentsPageCache.clear();
    LocalInnerTubeClient.commentsPageInFlight.clear();
    LocalInnerTubeClient.accountCache = undefined;
    LocalInnerTubeClient.shortsRefreshRound = 0;
    LocalInnerTubeClient.homeChips.clear();
    LocalInnerTubeClient.homeContinuations.clear();
    LocalInnerTubeClient.shortsContinuations.clear();
    LocalInnerTubeClient.shortsReelContinuations.clear();
    LocalInnerTubeClient.shortsSeedParams.clear();
    LocalInnerTubeClient.shortsPool = [];
    LocalInnerTubeClient.recentHomeIds.clear();
    LocalInnerTubeClient.recentShortsIds.clear();
    LocalInnerTubeClient.searchContinuations.clear();
    LocalInnerTubeClient.browseContinuations.clear();
    LocalInnerTubeClient.commentActionCache.clear();
    LocalInnerTubeClient.videoCommentParams.clear();
  }

  private static invalidateBrowseCacheByPaths(paths: string[]): void {
    if (paths.length === 0) return;
    const keys = Array.from(LocalInnerTubeClient.browseCache.keys());
    for (let i = 0; i < keys.length; i++) {
      const key = keys[i];
      for (let j = 0; j < paths.length; j++) {
        const p = paths[j];
        if (p && (key.endsWith('|' + p) || key.includes('|' + p + '/'))) {
          LocalInnerTubeClient.browseCache.delete(key);
          break;
        }
      }
    }
  }

  private static invalidateWatchCache(videoId: string): void {
    const prefix = videoId + '|';
    const keys = Array.from(LocalInnerTubeClient.watchCache.keys());
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].startsWith(prefix)) {
        LocalInnerTubeClient.watchCache.delete(keys[i]);
      }
    }
  }

  private static invalidateCommentsCache(videoId: string): void {
    const prefix = videoId + '|';
    const keys = Array.from(LocalInnerTubeClient.commentsPageCache.keys());
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].startsWith(prefix)) {
        LocalInnerTubeClient.commentsPageCache.delete(keys[i]);
      }
    }
  }

  static getCachedCommentsPage(videoId: string, hl: string, gl: string): BridgeCommentsPageResult | undefined {
    LocalInnerTubeClient.syncCookieScope();
    const cacheKey = videoId + '|' + (hl || 'en') + '|' + (gl || 'US');
    const cached = LocalInnerTubeClient.commentsPageCache.get(cacheKey);
    if (!cached) {
      return undefined;
    }
    if (Date.now() - cached.at >= COMMENTS_CACHE_TTL_MS) {
      LocalInnerTubeClient.commentsPageCache.delete(cacheKey);
      return undefined;
    }
    return cached.data;
  }

  static prefetchComments(videoId: string, hl: string, gl: string): void {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      return;
    }
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    if (LocalInnerTubeClient.getCachedCommentsPage(videoId, safeHl, safeGl)) {
      return;
    }
    const cacheKey = videoId + '|' + safeHl + '|' + safeGl;
    if (LocalInnerTubeClient.commentsPageInFlight.has(cacheKey)) {
      return;
    }
    LocalInnerTubeClient.fetchCommentsPage(videoId, '', safeHl, safeGl).catch(() => {});
  }

  private static mergeCommentAction(
    videoId: string,
    commentId: string,
    likeAction: string,
    unlikeAction: string,
    dislikeAction: string,
    undislikeAction: string,
    replyParams: string,
    repliesContinuation: string
  ): void {
    if (!videoId || !commentId) return;
    const key = videoId + ':' + commentId;
    const prev = LocalInnerTubeClient.commentActionCache.get(key);
    const merged: CommentActionMeta = {
      likeAction: likeAction || prev?.likeAction || '',
      unlikeAction: unlikeAction || prev?.unlikeAction || '',
      dislikeAction: dislikeAction || prev?.dislikeAction || '',
      undislikeAction: undislikeAction || prev?.undislikeAction || '',
      replyParams: replyParams || prev?.replyParams || '',
      repliesContinuation: repliesContinuation || prev?.repliesContinuation || '',
      at: Date.now()
    };
    LocalInnerTubeClient.putBounded<CommentActionMeta>(
      LocalInnerTubeClient.commentActionCache,
      key,
      merged,
      MAX_COMMENT_META_ENTRIES
    );
  }

  static async getAccountSummary(hl: string = 'zh-CN', gl: string = 'US'): Promise<LocalAccountSummary | undefined> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      return undefined;
    }
    if (LocalInnerTubeClient.accountCache && Date.now() - LocalInnerTubeClient.accountCache.at < ACCOUNT_CACHE_TTL_MS) {
      return LocalInnerTubeClient.accountCache.data;
    }
    try {
      const accData = await LocalInnerTubeClient.postInnerTube('account/account_menu', {}, hl, gl, 10000);
      const actions = asArr(accData['actions']);
      for (let i = 0; i < actions.length; i++) {
        const popup = asObj(asObj(asObj(actions[i])?.['openPopupAction'])?.['popup']);
        const multi = asObj(popup?.['multiPageMenuRenderer']);
        const hdr = asObj(asObj(multi?.['header'])?.['activeAccountHeaderRenderer']);
        if (hdr) {
          const name = textOf(hdr['accountName']);
          const rawHandle = textOf(hdr['channelHandle']);
          const handle = rawHandle && rawHandle !== 'N/A' ? rawHandle : '';
          const avatar = bestThumb(hdr['accountPhoto']);
          const summary: LocalAccountSummary = {
            name: name || handle,
            handle,
            avatar
          };
          LocalInnerTubeClient.accountCache = { at: Date.now(), data: summary };
          return summary;
        }
      }
    } catch (_) {}
    return undefined;
  }

  private static syncCookieScope(): string {
    const cookie = QtubeQidService.readLocalYouTubeCookies();
    const sig = quickCookieSignature(cookie);
    if (LocalInnerTubeClient.lastCookieSig && LocalInnerTubeClient.lastCookieSig !== sig) {
      LocalInnerTubeClient.clearCaches();
    }
    LocalInnerTubeClient.lastCookieSig = sig;
    return cookie;
  }

  private static putBounded<T>(map: Map<string, T>, key: string, value: T, maxSize: number): void {
    if (map.has(key)) {
      map.delete(key);
    }
    map.set(key, value);
    while (map.size > maxSize) {
      const oldest = map.keys().next().value as string | undefined;
      if (oldest === undefined) break;
      map.delete(oldest);
    }
  }

  private static getFreshToken(map: Map<string, TimedToken>, key: string): TimedToken | undefined {
    const entry = map.get(key);
    if (!entry) return undefined;
    if (Date.now() - entry.at >= CONTINUATION_TTL_MS) {
      map.delete(key);
      return undefined;
    }
    return entry;
  }

  private static async postInnerTube(
    endpoint: string,
    bodyFields: Record<string, Object>,
    hl: string,
    gl: string,
    timeoutMs: number = 14000,
    maxAttemptsOverride?: number
  ): Promise<JsonObj> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    let visitorData = LocalYouTubeVisitor.peek();
    if (!visitorData && !cookie) {
      visitorData = await Promise.race<string>([
        LocalYouTubeVisitor.ensure(false).catch(() => ''),
        new Promise<string>((resolve) => {
          setTimeout(() => resolve(''), VISITOR_ENSURE_CAP_MS);
        })
      ]);
    }
    const clientObj: Record<string, Object> = {};
    clientObj['clientName'] = 'WEB';
    clientObj['clientVersion'] = WEB_CLIENT_VERSION;
    clientObj['hl'] = hl || 'en';
    clientObj['gl'] = gl || 'US';
    clientObj['utcOffsetMinutes'] = -new Date().getTimezoneOffset();
    if (visitorData) {
      clientObj['visitorData'] = visitorData;
    }

    const ctxObj: Record<string, Object> = {};
    ctxObj['client'] = clientObj;

    const payload: Record<string, Object> = {};
    payload['context'] = ctxObj;
    const keys = Object.keys(bodyFields);
    for (let i = 0; i < keys.length; i++) {
      payload[keys[i]] = bodyFields[keys[i]];
    }

    const headers: Record<string, string> = {};
    headers['Content-Type'] = 'application/json';
    headers['Accept'] = 'application/json';
    headers['User-Agent'] = WEB_UA;
    headers['Origin'] = YT_ORIGIN;
    headers['Referer'] = YT_ORIGIN + '/';
    headers['X-Origin'] = YT_ORIGIN;
    headers['X-YouTube-Client-Name'] = '1';
    headers['X-YouTube-Client-Version'] = WEB_CLIENT_VERSION;
    headers['Accept-Language'] = (hl || 'en') + ',en;q=0.8';
    if (visitorData) {
      headers['X-Goog-Visitor-Id'] = visitorData;
    }
    if (cookie) {
      headers['Cookie'] = cookie;
      headers['X-Goog-AuthUser'] = '0';
      const auth = await buildYouTubeSapisidAuthHeader(cookie, YT_ORIGIN);
      if (auth) {
        headers['Authorization'] = auth;
      }
    }

    const bodyStr = JSON.stringify(payload);
    const maxAttempts = maxAttemptsOverride !== undefined
      ? Math.max(1, maxAttemptsOverride)
      : (isRetryableInnerTubeReadEndpoint(endpoint) ? 2 : 1);
    let lastErr: Error = new Error('InnerTube ' + endpoint + ' failed');
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        const resp = await HttpPool.requestText(
          'youtube',
          YT_ORIGIN + '/youtubei/v1/' + endpoint + '?prettyPrint=false',
          http.RequestMethod.POST,
          headers,
          bodyStr,
          Math.min(8000, timeoutMs),
          timeoutMs,
          INNERTUBE_MAX_LIMIT_BYTES
        );
        if (resp.status >= 200 && resp.status < 300 && resp.body) {
          const parsed = await parseJsonOffThread(resp.body) as JsonObj;
          const vd = asStr(dig(parsed, ['responseContext', 'visitorData']));
          if (vd) {
            LocalYouTubeVisitor.update(vd);
          }
          return parsed;
        }
        lastErr = new Error('InnerTube ' + endpoint + ' HTTP ' + resp.status.toString());
        const retryableStatus = resp.status === 429 || resp.status >= 500;
        if (!retryableStatus || attempt + 1 >= maxAttempts) {
          throw lastErr;
        }
      } catch (err) {
        const wrapped = err instanceof Error ? err : new Error(String(err));
        lastErr = wrapped;
        if (attempt + 1 >= maxAttempts || wrapped.message.includes(' HTTP 4') && !wrapped.message.includes(' HTTP 429')) {
          throw wrapped;
        }
      }
      await new Promise<void>((resolve) => {
        setTimeout(() => resolve(), 300);
      });
    }
    throw lastErr;
  }

  static async fetchHomeFeed(
    hl: string,
    gl: string,
    chip: string = '',
    refresh: boolean = false,
    more: boolean = false
  ): Promise<HomeSnapshot> {
    LocalInnerTubeClient.syncCookieScope();
    const localeKey = hl + '|' + gl;
    const rawChip = (chip || '').trim();
    const normChip = isAllChipLabel(rawChip) ? '' : rawChip;
    const cacheKey = localeKey + '|' + normChip;

    if (!refresh && !more) {
      const savedLabelsEntry = LocalInnerTubeClient.homeLabelsByLocale.get(localeKey);
      const savedLocaleLabels: string[] = (savedLabelsEntry && Date.now() - savedLabelsEntry.at < COMMENT_META_TTL_MS)
        ? savedLabelsEntry.labels
        : [];
      const cachedFeed = LocalInnerTubeClient.homeFeedCache.get(cacheKey);
      if (cachedFeed && Date.now() - cachedFeed.at < FEED_CACHE_TTL_MS) {
        const cachedLabels = cachedFeed.data.labels.length > 0 ? cachedFeed.data.labels : savedLocaleLabels;
        if (cachedLabels.length > 0 || cachedFeed.data.cards.length > 0) {
          return {
            cards: cachedFeed.data.cards,
            labels: cachedLabels,
            officialChannel: cachedFeed.data.officialChannel,
            hasMore: cachedFeed.data.hasMore
          };
        }
      }
      const pending = LocalInnerTubeClient.homeInFlight.get(cacheKey);
      if (pending) {
        return await pending;
      }
      const task = LocalInnerTubeClient.fetchHomeFeedCore(hl, gl, chip, false, false);
      LocalInnerTubeClient.homeInFlight.set(cacheKey, task);
      try {
        return await task;
      } finally {
        if (LocalInnerTubeClient.homeInFlight.get(cacheKey) === task) {
          LocalInnerTubeClient.homeInFlight.delete(cacheKey);
        }
      }
    }
    return await LocalInnerTubeClient.fetchHomeFeedCore(hl, gl, chip, refresh, more);
  }

  private static async fetchHomeFeedCore(
    hl: string,
    gl: string,
    chip: string = '',
    refresh: boolean = false,
    more: boolean = false
  ): Promise<HomeSnapshot> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    const localeKey = hl + '|' + gl;
    const rawChip = (chip || '').trim();
    const normChip = isAllChipLabel(rawChip) ? '' : rawChip;
    const cacheKey = localeKey + '|' + normChip;

    const savedLabelsEntry = LocalInnerTubeClient.homeLabelsByLocale.get(localeKey);
    const savedLocaleLabels: string[] = (savedLabelsEntry && Date.now() - savedLabelsEntry.at < COMMENT_META_TTL_MS)
      ? savedLabelsEntry.labels
      : [];

    const cachedFeed = LocalInnerTubeClient.homeFeedCache.get(cacheKey);
    if (!refresh && !more && cachedFeed && Date.now() - cachedFeed.at < FEED_CACHE_TTL_MS) {
      const cachedLabels = cachedFeed.data.labels.length > 0 ? cachedFeed.data.labels : savedLocaleLabels;
      if (cachedLabels.length > 0 || cachedFeed.data.cards.length > 0) {
        return {
          cards: cachedFeed.data.cards,
          labels: cachedLabels,
          officialChannel: cachedFeed.data.officialChannel,
          hasMore: cachedFeed.data.hasMore
        };
      }
    }

    const saved = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.homeContinuations, cacheKey);
    const prevPage = saved?.page ?? 1;
    let labels: string[] = cachedFeed?.data.labels.length ? cachedFeed.data.labels.slice() :
      (savedLocaleLabels.length ? savedLocaleLabels.slice() :
        cleanHomeLabels((LocalInnerTubeClient.homeChips.get(localeKey) ?? []).map(c => c.label)));

    const canUseContinuation = Boolean(saved && saved.token) &&
      prevPage < (more ? 16 : 6) &&
      (more || labels.length > 0);

    let body: Record<string, Object> = {};
    let endpoint = 'browse';
    let usedRefreshContinuation = false;
    let nextPageNum = 1;

    if ((more || refresh) && canUseContinuation && saved) {
      body['continuation'] = saved.token;
      endpoint = saved.endpoint === 'search' ? 'search' : 'browse';
      usedRefreshContinuation = !more && refresh;
      nextPageNum = prevPage + 1;
    } else if (normChip) {
      let chipList = LocalInnerTubeClient.homeChips.get(localeKey) ?? [];
      if (chipList.length === 0) {
        const rootData = await LocalInnerTubeClient.postInnerTube('browse', { 'browseId': 'FEwhat_to_watch' }, hl, gl, 14000);
        const rootChips: HomeChipMeta[] = [];
        collectHomeChips(rootData, rootChips, new Set<string>());
        if (rootChips.length > 0) {
          LocalInnerTubeClient.homeChips.set(localeKey, rootChips);
          const cleaned = cleanHomeLabels(rootChips.map(c => c.label));
          if (cleaned.length > 0) {
            labels = cleaned;
            LocalInnerTubeClient.putBounded<TimedLabels>(
              LocalInnerTubeClient.homeLabelsByLocale,
              localeKey,
              { at: Date.now(), labels: cleaned },
              12
            );
          }
          chipList = rootChips;
        }
      }
      const target = chipList.find(c => c.label === normChip) ??
        chipList.find(c => c.label.toLowerCase() === normChip.toLowerCase());
      if (target && target.token) {
        body['continuation'] = target.token;
      } else {
        body['browseId'] = 'FEwhat_to_watch';
      }
    } else {
      body['browseId'] = 'FEwhat_to_watch';
    }

    let data = await LocalInnerTubeClient.postInnerTube(endpoint, body, hl, gl, 14000);
    const cards: HomeCard[] = [];
    const seen = new Set<string>();
    const continuations: string[] = [];
    const harvestedShorts: HomeCard[] = [];
    const harvestedSeen = new Set<string>(LocalInnerTubeClient.shortsPool.map(c => c.id));

    if (!more && !usedRefreshContinuation && !normChip && endpoint === 'browse') {
      const chips: HomeChipMeta[] = [];
      collectHomeChips(data, chips, new Set<string>());
      if (chips.length > 0) {
        LocalInnerTubeClient.homeChips.set(localeKey, chips);
        const cleaned = cleanHomeLabels(chips.map(c => c.label));
        if (cleaned.length > 0) {
          labels = cleaned;
          LocalInnerTubeClient.putBounded<TimedLabels>(
            LocalInnerTubeClient.homeLabelsByLocale,
            localeKey,
            { at: Date.now(), labels: cleaned },
            12
          );
        }
      }
    }

    collectRawVideoCards(data, seen, cards, {
      forceShorts: false,
      skipShortsShelves: true,
      onlyShorts: false,
      limit: 60,
      continuations,
      shortsCollector: harvestedShorts,
      shortsSeen: harvestedSeen
    });

    // If `more=1` had no fresh continuation (so we loaded root), advance one continuation so the user gets page 2
    if (more && !canUseContinuation && continuations.length > 0) {
      try {
        const advBody: Record<string, Object> = {};
        advBody['continuation'] = continuations[0];
        const advData = await LocalInnerTubeClient.postInnerTube(endpoint, advBody, hl, gl, 12000);
        cards.length = 0;
        seen.clear();
        const advConts: string[] = [];
        collectRawVideoCards(advData, seen, cards, {
          forceShorts: false,
          skipShortsShelves: true,
          onlyShorts: false,
          limit: 60,
          continuations: advConts,
          shortsCollector: harvestedShorts,
          shortsSeen: harvestedSeen
        });
        continuations.length = 0;
        if (advConts.length > 0) continuations.push(advConts[0]);
        nextPageNum = 2;
      } catch (_) {}
    }

    // If pull-to-refresh continuation expired/returned empty, fall back to a fresh root browse
    if (usedRefreshContinuation && cards.length === 0) {
      LocalInnerTubeClient.homeContinuations.delete(cacheKey);
      nextPageNum = 1;
      endpoint = 'browse';
      const freshBody: Record<string, Object> = {};
      if (normChip) {
        const chipList = LocalInnerTubeClient.homeChips.get(localeKey) ?? [];
        const target = chipList.find(c => c.label.toLowerCase() === normChip.toLowerCase());
        if (target && target.token) {
          freshBody['continuation'] = target.token;
        } else {
          freshBody['browseId'] = 'FEwhat_to_watch';
        }
      } else {
        freshBody['browseId'] = 'FEwhat_to_watch';
      }
      data = await LocalInnerTubeClient.postInnerTube('browse', freshBody, hl, gl, 14000);
      continuations.length = 0;
      collectRawVideoCards(data, seen, cards, {
        forceShorts: false,
        skipShortsShelves: true,
        onlyShorts: false,
        limit: 60,
        continuations,
        shortsCollector: harvestedShorts,
        shortsSeen: harvestedSeen
      });
    }

    // Auto-chain one continuation on initial/refresh load if the first fold is small (< 22 cards)
    if (!more && cards.length > 0 && cards.length < 22 && continuations.length > 0) {
      try {
        const chainBody: Record<string, Object> = {};
        chainBody['continuation'] = continuations[0];
        const chainData = await LocalInnerTubeClient.postInnerTube(endpoint, chainBody, hl, gl, 10000);
        const nextConts: string[] = [];
        collectRawVideoCards(chainData, seen, cards, {
          forceShorts: false,
          skipShortsShelves: true,
          onlyShorts: false,
          limit: 60,
          continuations: nextConts,
          shortsCollector: harvestedShorts,
          shortsSeen: harvestedSeen
        });
        if (nextConts.length > 0) {
          continuations.length = 0;
          continuations.push(nextConts[0]);
          nextPageNum++;
        }
      } catch (_) {}
    }

    if (harvestedShorts.length > 0) {
      LocalInnerTubeClient.shortsPool = harvestedShorts.concat(LocalInnerTubeClient.shortsPool).slice(0, 80);
    }

    // Cloud-parity guest/watch-history-off fallback cascade (saves continuation so guest infinite-scroll works!)
    let officialChannel = false;
    if (!more && cards.length === 0) {
      if (normChip) {
        try {
          const topicBody: Record<string, Object> = {};
          topicBody['query'] = normChip;
          topicBody['params'] = 'EgIQAfABAQ==';
          const topicData = await LocalInnerTubeClient.postInnerTube('search', topicBody, hl, gl, 12000);
          const topicConts: string[] = [];
          collectRawVideoCards(topicData, seen, cards, {
            forceShorts: false,
            skipShortsShelves: true,
            onlyShorts: false,
            limit: 36,
            continuations: topicConts
          });
          if (cards.length > 0 && topicConts.length > 0) {
            endpoint = 'search';
            continuations.length = 0;
            continuations.push(topicConts[0]);
          }
        } catch (_) {}
      }
      if (cards.length === 0) {
        try {
          const trData = await LocalInnerTubeClient.postInnerTube('browse', { 'browseId': 'FEtrending' }, hl, gl, 12000);
          const trConts: string[] = [];
          collectRawVideoCards(trData, seen, cards, {
            forceShorts: false,
            skipShortsShelves: true,
            onlyShorts: false,
            limit: 48,
            continuations: trConts,
            shortsCollector: harvestedShorts,
            shortsSeen: harvestedSeen
          });
          if (cards.length > 0 && trConts.length > 0) {
            endpoint = 'browse';
            continuations.length = 0;
            continuations.push(trConts[0]);
          }
        } catch (_) {}
      }
      if (cards.length === 0) {
        try {
          const exploreBody: Record<string, Object> = {};
          exploreBody['query'] = 'music news tech';
          exploreBody['params'] = 'EgIQAfABAQ==';
          const exploreData = await LocalInnerTubeClient.postInnerTube('search', exploreBody, hl, gl, 12000);
          const expConts: string[] = [];
          collectRawVideoCards(exploreData, seen, cards, {
            forceShorts: false,
            skipShortsShelves: true,
            onlyShorts: false,
            limit: 36,
            continuations: expConts
          });
          if (cards.length > 0) {
            officialChannel = true;
            if (expConts.length > 0) {
              endpoint = 'search';
              continuations.length = 0;
              continuations.push(expConts[0]);
            }
          }
        } catch (_) {}
      }
      if (cards.length === 0) {
        try {
          const fbData = await LocalInnerTubeClient.postInnerTube('browse', { 'browseId': 'UCBR8-60-B28hp2BmDPdntcQ' }, hl, gl, 12000);
          collectRawVideoCards(fbData, seen, cards, {
            forceShorts: false,
            skipShortsShelves: true,
            onlyShorts: false,
            limit: 48,
            continuations,
            shortsCollector: harvestedShorts,
            shortsSeen: harvestedSeen
          });
          if (cards.length > 0) {
            officialChannel = true;
          }
        } catch (_) {}
      }
      if (harvestedShorts.length > 0) {
        LocalInnerTubeClient.shortsPool = harvestedShorts.concat(LocalInnerTubeClient.shortsPool).slice(0, 80);
      }
    }

    if (continuations.length > 0) {
      const nextTok: TimedToken = { token: continuations[0], at: Date.now(), page: nextPageNum, endpoint };
      LocalInnerTubeClient.putBounded<TimedToken>(
        LocalInnerTubeClient.homeContinuations,
        cacheKey,
        nextTok,
        MAX_CONTINUATION_ENTRIES
      );
    } else {
      LocalInnerTubeClient.homeContinuations.delete(cacheKey);
    }

    let orderedCards = cards;
    if (refresh && !more && LocalInnerTubeClient.recentHomeIds.size > 0 && cards.length > 0) {
      const freshOnly = cards.filter(c => !LocalInnerTubeClient.recentHomeIds.has(c.id));
      const stale = cards.filter(c => LocalInnerTubeClient.recentHomeIds.has(c.id));
      orderedCards = freshOnly.length >= 10 ? freshOnly : freshOnly.concat(stale);
    }
    for (let i = 0; i < orderedCards.length; i++) {
      LocalInnerTubeClient.recentHomeIds.add(orderedCards[i].id);
    }
    while (LocalInnerTubeClient.recentHomeIds.size > MAX_HOME_SEEN) {
      const oldest = LocalInnerTubeClient.recentHomeIds.values().next().value as string | undefined;
      if (oldest === undefined) break;
      LocalInnerTubeClient.recentHomeIds.delete(oldest);
    }

    const result: HomeSnapshot = {
      cards: orderedCards,
      labels,
      officialChannel,
      hasMore: continuations.length > 0
    };
    if (!more && orderedCards.length > 0 && LocalInnerTubeClient.lastCookieSig === startCookieSig) {
      LocalInnerTubeClient.putBounded<TimedHomeSnapshot>(
        LocalInnerTubeClient.homeFeedCache,
        cacheKey,
        { at: Date.now(), data: result },
        MAX_FEED_CACHE_ENTRIES
      );
      LocalStreamSolver.prefetchIds(orderedCards.map(c => c.id), 4, 2, 512 * 1024);
    }

    hilog.warn(0, TAG, 'Local home chip=%{public}s refresh=%{public}s more=%{public}s cont=%{public}s cards=%{public}d chips=%{public}d signedIn=%{public}s',
      normChip || 'all', refresh ? '1' : '0', more ? '1' : '0', usedRefreshContinuation ? '1' : '0',
      orderedCards.length, labels.length, isSignedInYouTubeCookie(cookie) ? '1' : '0');

    return result;
  }

  private static async hydrateShortsOembed(cards: HomeCard[]): Promise<void> {
    const need: HomeCard[] = [];
    for (let i = 0; i < cards.length && need.length < 12; i++) {
      if (cards[i].id && (!cards[i].title || cards[i].title === 'Shorts')) {
        need.push(cards[i]);
      }
    }
    if (need.length === 0) return;
    await Promise.all(need.map(async (c: HomeCard): Promise<void> => {
      try {
        const resp = await HttpPool.requestText(
          'youtube',
          'https://www.youtube.com/oembed?url=https://www.youtube.com/shorts/' + encodeURIComponent(c.id) + '&format=json',
          http.RequestMethod.GET,
          { 'User-Agent': WEB_UA },
          undefined,
          2500,
          2500
        );
        if (resp.status === 200 && resp.body) {
          const parsed = asObj(JSON.parse(resp.body) as Object);
          const t = asStr(parsed?.['title']).trim();
          const a = asStr(parsed?.['author_name']).trim();
          if (t) c.title = t.slice(0, 220);
          if (a && !c.author) c.author = a.slice(0, 100);
        }
      } catch (_) {
      }
    }));
  }

  private static async fetchShortsReelSequence(
    hl: string,
    gl: string,
    seedParams: string,
    reset: boolean,
    targetCount: number,
    seen: Set<string>,
    deadlineMs: number = 0,
    cancelGen: number = -1
  ): Promise<ReelSequenceResult> {
    const scopeKey = hl + '|' + gl;
    const key = 'reel|' + scopeKey;
    const collected: HomeCard[] = [];
    const savedTok = reset ? undefined : LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.shortsReelContinuations, key);
    let contToken = savedTok?.token ?? '';
    let hasMore = false;
    const isStopped = (): boolean => (cancelGen >= 0 && cancelGen !== (LocalInnerTubeClient.shortsCancelGens.get(scopeKey) ?? 0));
    const remainingBudget = (capMs: number): number => {
      if (deadlineMs <= 0) return capMs;
      return Math.min(capMs, deadlineMs - Date.now());
    };

    const extractReelEndpoint = (cmd: JsonObj | undefined): JsonObj | undefined => {
      if (!cmd) return undefined;
      const direct = asObj(cmd['reelWatchEndpoint']);
      if (direct) return direct;
      const execCmds = asArr(asObj(cmd['commandExecutorCommand'])?.['commands']);
      for (let k = 0; k < execCmds.length; k++) {
        const sub = asObj(asObj(execCmds[k])?.['reelWatchEndpoint']);
        if (sub) return sub;
      }
      return undefined;
    };

    const collectEntries = (resp: JsonObj | undefined): string => {
      if (!resp) return '';
      const beforeCount = collected.length;
      const entries = asArr(resp['entries']);
      for (let i = 0; i < entries.length; i++) {
        const entry = asObj(entries[i]);
        const ep = extractReelEndpoint(asObj(entry?.['command']));
        const vid = asStr(ep?.['videoId']).trim();
        if (!VIDEO_ID_RE.test(vid) || seen.has(vid)) continue;
        seen.add(vid);
        const epParams = asStr(ep?.['params']);
        if (epParams && !LocalInnerTubeClient.shortsSeedParams.get(key)) {
          LocalInnerTubeClient.shortsSeedParams.set(key, epParams);
        }
        const thumb = bestThumb(ep?.['thumbnail']) || ('https://i.ytimg.com/vi/' + vid + '/frame0.jpg');
        const ov = asObj(asObj(ep?.['overlay'])?.['reelPlayerOverlayRenderer']);
        const hdr = asObj(asObj(ov?.['reelPlayerHeaderSupportedRenderers'])?.['reelPlayerHeaderRenderer']);
        const title = textOf(hdr?.['reelTitleText']) || 'Shorts';
        const author = textOf(hdr?.['channelTitleText']);
        const avatar = bestThumb(hdr?.['channelThumbnail']);
        collected.push({
          id: vid,
          title,
          author,
          avatar,
          stats: '',
          image: thumb,
          duration: 'Shorts',
          shorts: true
        });
      }
      // Fallback: extract any newer shortsLockupViewModel / reelItemRenderer cards embedded in entries or actions.
      if (collected.length === beforeCount) {
        const fallbackCards: HomeCard[] = [];
        const fbSeen = new Set<string>();
        const fbSeeds: string[] = [];
        collectRawVideoCards(resp, fbSeen, fallbackCards, {
          forceShorts: true,
          skipShortsShelves: false,
          onlyShorts: false,
          limit: Math.max(8, targetCount),
          continuations: [],
          seedParamsOut: fbSeeds
        });
        if (fbSeeds.length > 0 && !LocalInnerTubeClient.shortsSeedParams.get(key)) {
          LocalInnerTubeClient.shortsSeedParams.set(key, fbSeeds[0]);
        }
        for (let i = 0; i < fallbackCards.length; i++) {
          const fc = fallbackCards[i];
          if (VIDEO_ID_RE.test(fc.id) && !seen.has(fc.id)) {
            seen.add(fc.id);
            collected.push(fc);
          }
        }
      }
      const contEp = asObj(resp['continuationEndpoint']);
      return asStr(asObj(contEp?.['continuationCommand'])?.['token']) ||
        asStr(asObj(contEp?.['reelWatchSequenceEndpoint'])?.['continuation']) ||
        asStr(resp['continuation']);
    };

    try {
      const hadSavedToken = contToken.length > 0;
      const runSeedInit = async (allowSavedSeed: boolean): Promise<string> => {
        if (isStopped() || remainingBudget(6000) < 1500) {
          return '';
        }
        const savedSeed = allowSavedSeed ? (seedParams || LocalInnerTubeClient.shortsSeedParams.get(key) || '') : '';
        const initBody: Record<string, Object> = {};
        if (savedSeed) {
          initBody['sequenceParams'] = savedSeed;
        } else {
          initBody['inputType'] = 'REEL_WATCH_INPUT_TYPE_SEEDLESS';
          initBody['sequenceParams'] = 'CA8%3D';
        }
        let initResp: JsonObj | undefined = undefined;
        try {
          initResp = await LocalInnerTubeClient.postInnerTube(
            'reel/reel_watch_sequence',
            initBody,
            hl,
            gl,
            Math.max(2000, remainingBudget(6000)),
            1
          );
        } catch (_) {
          initResp = undefined;
        }
        let nextTok = collectEntries(initResp);
        if ((!nextTok || collected.length === 0) && savedSeed && !isStopped() && remainingBudget(6000) >= 2000) {
          const seedlessBody: Record<string, Object> = {};
          seedlessBody['inputType'] = 'REEL_WATCH_INPUT_TYPE_SEEDLESS';
          seedlessBody['sequenceParams'] = 'CA8%3D';
          try {
            initResp = await LocalInnerTubeClient.postInnerTube(
              'reel/reel_watch_sequence',
              seedlessBody,
              hl,
              gl,
              Math.max(2000, remainingBudget(6000)),
              1
            );
          } catch (_) {
            initResp = undefined;
          }
          nextTok = collectEntries(initResp);
        }
        return nextTok;
      };

      if (!contToken) {
        contToken = await runSeedInit(true);
      }

      for (let step = 0; step < 3 && collected.length < targetCount && contToken; step++) {
        if (isStopped() || remainingBudget(6000) < 1500) {
          break;
        }
        const contBody: Record<string, Object> = {};
        contBody['continuation'] = contToken;
        const resp = await LocalInnerTubeClient.postInnerTube(
          'reel/reel_watch_sequence',
          contBody,
          hl,
          gl,
          Math.max(2000, remainingBudget(6000)),
          1
        );
        const nextTok = collectEntries(resp);
        if (!nextTok || nextTok === contToken) {
          contToken = '';
          break;
        }
        contToken = nextTok;
      }
      // If a stale continuation token yielded 0 cards, discard it and bootstrap a fresh seedless sequence once.
      if (collected.length === 0 && hadSavedToken && !isStopped() && remainingBudget(6000) >= 2000) {
        LocalInnerTubeClient.shortsReelContinuations.delete(key);
        contToken = await runSeedInit(false);
        if (collected.length < targetCount && contToken && !isStopped() && remainingBudget(6000) >= 2000) {
          const contBody: Record<string, Object> = {};
          contBody['continuation'] = contToken;
          const resp = await LocalInnerTubeClient.postInnerTube(
            'reel/reel_watch_sequence',
            contBody,
            hl,
            gl,
            Math.max(2000, remainingBudget(6000)),
            1
          );
          const nextTok = collectEntries(resp);
          contToken = nextTok && nextTok !== contToken ? nextTok : '';
        }
      }
      if (contToken && collected.length > 0) {
        hasMore = true;
        LocalInnerTubeClient.putBounded<TimedToken>(
          LocalInnerTubeClient.shortsReelContinuations,
          key,
          { token: contToken, at: Date.now() },
          MAX_CONTINUATION_ENTRIES
        );
      } else {
        LocalInnerTubeClient.shortsReelContinuations.delete(key);
      }
    } catch (err) {
      hilog.warn(0, TAG, 'Local shorts reel_watch_sequence error: %{public}s', String((err as Error)?.message || err));
    }

    if (collected.length > 0 && !isStopped() && (deadlineMs <= 0 || deadlineMs - Date.now() >= 2000)) {
      await LocalInnerTubeClient.hydrateShortsOembed(collected);
    }
    return { cards: collected, hasMore };
  }

  static async fetchShortsFeedPage(
    hl: string,
    gl: string,
    refresh: boolean = false,
    more: boolean = false
  ): Promise<BridgeShortsPageResult> {
    LocalInnerTubeClient.syncCookieScope();
    const key = hl + '|' + gl;
    if (!refresh && !more) {
      const cached = LocalInnerTubeClient.shortsFeedCache.get(key);
      if (cached && Date.now() - cached.at < FEED_CACHE_TTL_MS && cached.data.cards.length > 0) {
        return cached.data;
      }
      const pending = LocalInnerTubeClient.shortsInFlight.get(key);
      if (pending) {
        return await pending;
      }
      const task = LocalInnerTubeClient.fetchShortsFeedPageCore(hl, gl, false, false);
      LocalInnerTubeClient.shortsInFlight.set(key, task);
      try {
        return await task;
      } finally {
        if (LocalInnerTubeClient.shortsInFlight.get(key) === task) {
          LocalInnerTubeClient.shortsInFlight.delete(key);
        }
      }
    }
    return await LocalInnerTubeClient.fetchShortsFeedPageCore(hl, gl, refresh, more);
  }

  private static async fetchShortsFeedPageCore(
    hl: string,
    gl: string,
    refresh: boolean = false,
    more: boolean = false
  ): Promise<BridgeShortsPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    const signedIn = isSignedInYouTubeCookie(cookie);
    const key = hl + '|' + gl;
    const seedKey = 'reel|' + hl + '|' + gl;
    const prevGen = LocalInnerTubeClient.shortsCancelGens.get(key) ?? 0;
    const cancelGen = refresh ? prevGen + 1 : prevGen;
    if (refresh) {
      LocalInnerTubeClient.shortsCancelGens.set(key, cancelGen);
    }
    const budgetMs = more ? 9000 : 11000;
    const deadlineMs = Date.now() + budgetMs;
    const isStopped = (): boolean => cancelGen !== (LocalInnerTubeClient.shortsCancelGens.get(key) ?? 0);
    const remainingBudget = (capMs: number): number => Math.min(capMs, deadlineMs - Date.now());

    const collected: HomeCard[] = [];
    const seen = new Set<string>();
    const seedParamsOut: string[] = [];
    const existingSeed = LocalInnerTubeClient.shortsSeedParams.get(seedKey) ?? '';
    if (existingSeed) {
      seedParamsOut.push(existingSeed);
    }

    const addCards = (items: HomeCard[]): void => {
      for (let i = 0; i < items.length && collected.length < 48; i++) {
        const c = items[i];
        if (!c.id || seen.has(c.id)) continue;
        seen.add(c.id);
        collected.push({
          id: c.id,
          title: c.title,
          author: c.author,
          avatar: c.avatar,
          stats: c.stats,
          image: c.image,
          duration: 'Shorts',
          shorts: true,
          feedbackToken: c.feedbackToken,
          dontRecommendToken: c.dontRecommendToken
        });
      }
    };

    if (!refresh && !more && LocalInnerTubeClient.shortsPool.length >= 12) {
      addCards(LocalInnerTubeClient.shortsPool);
    }

    // 1. On initial load or refresh, pull real personalized Shorts shelves from Home (max 2 folds)
    //    and Subscriptions, harvesting a real reelWatchEndpoint.params seed.
    let nextHomeCont = '';
    if (!more) {
      let nextCont = '';
      for (let round = 0; round < 2 && collected.length < 16; round++) {
        if (isStopped() || remainingBudget(7000) < 1800) {
          break;
        }
        const body: Record<string, Object> = {};
        if (nextCont) {
          body['continuation'] = nextCont;
        } else {
          body['browseId'] = 'FEwhat_to_watch';
        }
        try {
          const data = await LocalInnerTubeClient.postInnerTube(
            'browse',
            body,
            hl,
            gl,
            Math.max(2000, remainingBudget(7000)),
            1
          );
          const batch: HomeCard[] = [];
          const batchSeen = new Set<string>();
          const conts: string[] = [];
          collectRawVideoCards(data, batchSeen, batch, {
            forceShorts: false,
            skipShortsShelves: false,
            onlyShorts: true,
            limit: 28,
            continuations: conts,
            seedParamsOut
          });
          addCards(batch);
          nextCont = conts.length > 0 ? conts[0] : '';
          nextHomeCont = nextCont;
          if (!nextCont) break;
        } catch (_) {
          break;
        }
      }

      if (signedIn && collected.length < 16 && !isStopped() && remainingBudget(6000) >= 3000) {
        try {
          const subData = await LocalInnerTubeClient.postInnerTube(
            'browse',
            { 'browseId': 'FEsubscriptions' },
            hl,
            gl,
            Math.max(2000, remainingBudget(6000)),
            1
          );
          const subBatch: HomeCard[] = [];
          const subSeen = new Set<string>();
          collectRawVideoCards(subData, subSeen, subBatch, {
            forceShorts: false,
            skipShortsShelves: false,
            onlyShorts: true,
            limit: 28,
            continuations: [],
            seedParamsOut
          });
          addCards(subBatch);
        } catch (_) {}
      }

      if (seedParamsOut.length > 0) {
        LocalInnerTubeClient.shortsSeedParams.set(seedKey, seedParamsOut[0]);
      }
      if (nextHomeCont) {
        LocalInnerTubeClient.putBounded<TimedToken>(
          LocalInnerTubeClient.shortsContinuations,
          key,
          { token: nextHomeCont, at: Date.now() },
          MAX_CONTINUATION_ENTRIES
        );
      }
    }

    // 2. For infinite swipe pagination (`more=true`) or when Home/Subscriptions shelves yield < 24 Shorts,
    //    use YouTube's real `/youtubei/v1/reel/reel_watch_sequence` personalized queue instead of
    //    generic hashtag search fallback queries (which caused unrelated ad/clickbait Shorts).
    let reelHasMore = false;
    if ((more || collected.length < 24) && !isStopped() && remainingBudget(6000) >= 1500) {
      const seq = await LocalInnerTubeClient.fetchShortsReelSequence(
        hl,
        gl,
        seedParamsOut.length > 0 ? seedParamsOut[0] : '',
        refresh && !more,
        more ? 20 : Math.max(16, 28 - collected.length),
        seen,
        deadlineMs,
        cancelGen
      );
      addCards(seq.cards);
      reelHasMore = seq.hasMore;
    }

    // 3. Fallback when reel_watch_sequence returns empty/few items on `more=true`:
    //    pull additional personalized Shorts shelves from persisted Home continuations instead of returning count=0.
    if (more && collected.length < 6 && !isStopped() && remainingBudget(6000) >= 1800) {
      const savedHome = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.shortsContinuations, key);
      let cont = savedHome?.token ?? '';
      for (let round = 0; round < 3 && collected.length < 12; round++) {
        if (isStopped() || remainingBudget(6000) < 1800) {
          break;
        }
        const body: Record<string, Object> = {};
        if (cont) {
          body['continuation'] = cont;
        } else if (round === 0) {
          body['browseId'] = 'FEwhat_to_watch';
        } else {
          break;
        }
        try {
          const data = await LocalInnerTubeClient.postInnerTube(
            'browse',
            body,
            hl,
            gl,
            Math.max(2000, remainingBudget(6000)),
            1
          );
          const batch: HomeCard[] = [];
          const batchSeen = new Set<string>();
          const conts: string[] = [];
          collectRawVideoCards(data, batchSeen, batch, {
            forceShorts: false,
            skipShortsShelves: false,
            onlyShorts: true,
            limit: 28,
            continuations: conts,
            seedParamsOut
          });
          addCards(batch);
          cont = conts.length > 0 && conts[0] !== cont ? conts[0] : '';
          nextHomeCont = cont;
          if (!cont) break;
        } catch (_) {
          break;
        }
      }
      if (seedParamsOut.length > 0) {
        LocalInnerTubeClient.shortsSeedParams.set(seedKey, seedParamsOut[0]);
      }
      if (nextHomeCont) {
        LocalInnerTubeClient.putBounded<TimedToken>(
          LocalInnerTubeClient.shortsContinuations,
          key,
          { token: nextHomeCont, at: Date.now() },
          MAX_CONTINUATION_ENTRIES
        );
      } else {
        LocalInnerTubeClient.shortsContinuations.delete(key);
      }
    }

    // If superseded by a newer refresh for the same locale, return immediately without polluting caches.
    if (isStopped()) {
      return {
        cards: collected,
        hasMore: false,
        personalized: signedIn
      };
    }

    // Soft deduplication matching cloud `youtubeEngine.mjs` (never starves page to empty)
    let finalCards = collected;
    if ((refresh || more) && LocalInnerTubeClient.recentShortsIds.size > 0) {
      const freshOnly = collected.filter(c => !LocalInnerTubeClient.recentShortsIds.has(c.id));
      if (freshOnly.length >= 6) {
        finalCards = freshOnly;
      } else if (freshOnly.length > 0) {
        finalCards = freshOnly.concat(collected.filter(c => LocalInnerTubeClient.recentShortsIds.has(c.id)));
      }
    }

    for (let i = 0; i < finalCards.length; i++) {
      LocalInnerTubeClient.recentShortsIds.add(finalCards[i].id);
    }
    while (LocalInnerTubeClient.recentShortsIds.size > MAX_SHORTS_SEEN) {
      const oldest = LocalInnerTubeClient.recentShortsIds.values().next().value as string | undefined;
      if (oldest === undefined) break;
      LocalInnerTubeClient.recentShortsIds.delete(oldest);
    }
    if (!more && finalCards.length > 0) {
      LocalInnerTubeClient.shortsPool = finalCards.slice(0, 60);
    }

    const res: BridgeShortsPageResult = {
      cards: finalCards,
      hasMore: (reelHasMore && finalCards.length > 0) || Boolean(nextHomeCont) || finalCards.length >= 6,
      personalized: signedIn
    };
    if (!more && finalCards.length > 0 && LocalInnerTubeClient.lastCookieSig === startCookieSig) {
      LocalInnerTubeClient.putBounded<TimedShortsResult>(
        LocalInnerTubeClient.shortsFeedCache,
        key,
        { at: Date.now(), data: res },
        12
      );
    }
    // ShortsPreloader is the sole bandwidth arbiter for Shorts prefetching (avoid duplicate 10-video prefetch storm).

    hilog.info(0, TAG, 'Local shorts more=%{public}s count=%{public}d hasMore=%{public}s reelSeq=%{public}s',
      more ? '1' : '0', finalCards.length, res.hasMore ? '1' : '0', reelHasMore ? '1' : '0');
    return res;
  }

  static async fetchSearchSuggestions(query: string, hl: string, gl: string): Promise<string[]> {
    const q = (query || '').trim();
    if (!q) return [];
    try {
      const url = 'https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=' +
        encodeURIComponent(hl || 'en') + '&gl=' + encodeURIComponent(gl || 'US') +
        '&q=' + encodeURIComponent(q);
      const resp = await HttpPool.requestText(
        'youtube',
        url,
        http.RequestMethod.GET,
        undefined,
        undefined,
        4000,
        5000
      );
      if (resp.status !== 200 || !resp.body) return [];
      const parsed = JSON.parse(resp.body) as Object[];
      const raw = asArr(parsed[1]);
      const out: string[] = [];
      for (let i = 0; i < raw.length; i++) {
        const w = asStr(raw[i]).trim();
        if (w && !out.includes(w)) out.push(w);
      }
      return out.slice(0, 10);
    } catch (_) {
      return [];
    }
  }

  static async fetchSearch(query: string, sp: string, hl: string, gl: string, more: boolean = false): Promise<BrowseSnapshot> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    const signedIn = isSignedInYouTubeCookie(cookie);
    const q = (query || '').trim();
    if (!q) {
      return { title: '', subtitle: '', description: '', avatar: '', signedIn, ready: true, cards: [], links: [], hasMore: false };
    }
    const cacheKey = hl + '|' + gl + '|' + q + '|' + sp;
    if (!more) {
      const cached = LocalInnerTubeClient.searchFeedCache.get(cacheKey);
      if (cached && Date.now() - cached.at < FEED_CACHE_TTL_MS) {
        return cached.data;
      }
    }
    const body: Record<string, Object> = {};
    if (more) {
      const saved = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.searchContinuations, cacheKey);
      if (!saved || !saved.token) {
        return { title: q, subtitle: '', description: '', avatar: '', signedIn, ready: true, cards: [], links: [], hasMore: false };
      }
      body['continuation'] = saved.token;
    } else {
      body['query'] = q;
      if (sp) body['params'] = sp;
    }

    const data = await LocalInnerTubeClient.postInnerTube('search', body, hl, gl, 14000);
    const cards: HomeCard[] = [];
    const links: BrowseLink[] = [];
    const seen = new Set<string>();
    const conts: string[] = [];

    collectRawVideoCards(data, seen, cards, {
      forceShorts: false,
      skipShortsShelves: false,
      onlyShorts: false,
      limit: 48,
      continuations: conts
    });
    collectRawChannels(data, seen, cards, links, 48);
    collectRawPlaylists(data, seen, cards, links, 48);

    if (conts.length > 0) {
      const nextTok: TimedToken = { token: conts[0], at: Date.now() };
      LocalInnerTubeClient.putBounded<TimedToken>(
        LocalInnerTubeClient.searchContinuations,
        cacheKey,
        nextTok,
        MAX_CONTINUATION_ENTRIES
      );
    } else {
      LocalInnerTubeClient.searchContinuations.delete(cacheKey);
    }

    const res: BrowseSnapshot = {
      title: q,
      subtitle: '',
      description: '',
      avatar: '',
      signedIn,
      ready: true,
      cards,
      links: links.slice(0, 12),
      hasMore: conts.length > 0
    };
    if (!more && LocalInnerTubeClient.lastCookieSig === startCookieSig) {
      LocalInnerTubeClient.putBounded<TimedBrowseSnapshot>(
        LocalInnerTubeClient.searchFeedCache,
        cacheKey,
        { at: Date.now(), data: res },
        MAX_FEED_CACHE_ENTRIES
      );
    }
    return res;
  }

  private static async resolveChannelBrowseId(basePath: string, hl: string, gl: string): Promise<string> {
    const direct = /^\/channel\/(UC[A-Za-z0-9_-]+)/.exec(basePath);
    if (direct && direct[1]) {
      return direct[1];
    }
    const idCacheKey = (basePath || '').trim().toLowerCase();
    if (idCacheKey) {
      const hit = LocalInnerTubeClient.channelIdCache.get(idCacheKey);
      if (hit && Date.now() - hit.at < CHANNEL_ID_CACHE_TTL_MS) {
        return hit.browseId;
      }
    }
    const candidates: string[] = [YT_ORIGIN + basePath];
    if (basePath.includes('%')) {
      try {
        const decoded = decodeURI(basePath);
        if (decoded !== basePath) candidates.push(YT_ORIGIN + decoded);
      } catch (_) {}
    }
    for (let c = 0; c < candidates.length; c++) {
      let currentUrl = candidates[c];
      const visited = new Set<string>();
      for (let hop = 0; hop < 4; hop++) {
        if (!currentUrl || visited.has(currentUrl)) break;
        visited.add(currentUrl);
        try {
          const body: Record<string, Object> = {};
          body['url'] = currentUrl;
          const resp = await LocalInnerTubeClient.postInnerTube('navigation/resolve_url', body, hl, gl, 10000);
          const ep = asObj(resp['endpoint']);
          const bid = asStr(asObj(ep?.['browseEndpoint'])?.['browseId']);
          if (bid.startsWith('UC')) {
            if (idCacheKey) {
              LocalInnerTubeClient.putBounded<TimedChannelId>(
                LocalInnerTubeClient.channelIdCache,
                idCacheKey,
                { at: Date.now(), browseId: bid },
                MAX_CHANNEL_ID_CACHE_ENTRIES
              );
            }
            return bid;
          }
          const nextUrl = asStr(asObj(ep?.['urlEndpoint'])?.['url']);
          if (nextUrl.startsWith('http')) {
            currentUrl = nextUrl;
            continue;
          }
          break;
        } catch (_) {
          break;
        }
      }
    }
    return '';
  }

  static async fetchBrowse(browsePath: string, hl: string, gl: string, more: boolean = false): Promise<BrowseSnapshot> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    let cleanPath = (browsePath || '').trim();
    if (cleanPath === '/feed/watch_later') cleanPath = '/playlist?list=WL';
    else if (cleanPath === '/feed/liked_videos') cleanPath = '/playlist?list=LL';

    const cacheKey = hl + '|' + gl + '|' + cleanPath;
    if (!more) {
      const ttl = cleanPath === '/feed/history' ? HISTORY_BROWSE_CACHE_TTL_MS : BROWSE_CACHE_TTL_MS;
      const cached = LocalInnerTubeClient.browseCache.get(cacheKey);
      if (cached && Date.now() - cached.at < ttl) {
        return cached.data;
      }
      const pending = LocalInnerTubeClient.browseInFlight.get(cacheKey);
      if (pending) {
        return await pending;
      }
      const task = LocalInnerTubeClient.fetchBrowseCore(cleanPath, cacheKey, hl, gl, false, cookie).then((res: BrowseSnapshot): BrowseSnapshot => {
        if (LocalInnerTubeClient.lastCookieSig === startCookieSig &&
          (res.cards.length > 0 || res.links.length > 0 || res.title.length > 0)) {
          LocalInnerTubeClient.putBounded<TimedBrowseSnapshot>(
            LocalInnerTubeClient.browseCache,
            cacheKey,
            { at: Date.now(), data: res },
            MAX_BROWSE_CACHE_ENTRIES
          );
        }
        return res;
      });
      LocalInnerTubeClient.browseInFlight.set(cacheKey, task);
      try {
        return await task;
      } finally {
        if (LocalInnerTubeClient.browseInFlight.get(cacheKey) === task) {
          LocalInnerTubeClient.browseInFlight.delete(cacheKey);
        }
      }
    }
    return await LocalInnerTubeClient.fetchBrowseCore(cleanPath, cacheKey, hl, gl, true, cookie);
  }

  private static async fetchBrowseCore(
    cleanPath: string,
    cacheKey: string,
    hl: string,
    gl: string,
    more: boolean,
    cookie: string
  ): Promise<BrowseSnapshot> {
    const signedIn = isSignedInYouTubeCookie(cookie);
    const cards: HomeCard[] = [];
    const links: BrowseLink[] = [];
    const tabs: BrowseLink[] = [];
    const seen = new Set<string>();
    const conts: string[] = [];
    let title = '';
    let subtitle = '';
    let description = '';
    let avatar = '';

    if (more) {
      const saved = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.browseContinuations, cacheKey);
      if (!saved || !saved.token) {
        return { title: '', subtitle: '', description: '', avatar: '', signedIn, ready: true, cards: [], links: [], hasMore: false };
      }
      const body: Record<string, Object> = {};
      body['continuation'] = saved.token;
      const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
      if (saved.mode === 'playlists') {
        collectRawPlaylists(data, seen, cards, links, 48);
        collectRawVideoCards(data, new Set<string>(), [], { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 1, continuations: conts });
      } else {
        collectRawVideoCards(data, seen, cards, {
          forceShorts: saved.mode === 'shorts',
          skipShortsShelves: false,
          onlyShorts: false,
          limit: 48,
          continuations: conts
        });
        if (saved.channelTitle) {
          for (let i = 0; i < cards.length; i++) {
            if (!cards[i].author) cards[i].author = saved.channelTitle;
            if (!cards[i].avatar && saved.channelAvatar) cards[i].avatar = saved.channelAvatar;
          }
        }
      }
      if (conts.length > 0) {
        const nextTok: TimedToken = { token: conts[0], mode: saved.mode, channelTitle: saved.channelTitle, channelAvatar: saved.channelAvatar, at: Date.now() };
        LocalInnerTubeClient.putBounded<TimedToken>(
          LocalInnerTubeClient.browseContinuations,
          cacheKey,
          nextTok,
          MAX_CONTINUATION_ENTRIES
        );
      } else {
        LocalInnerTubeClient.browseContinuations.delete(cacheKey);
      }
      return { title: '', subtitle: '', description: '', avatar: '', signedIn, ready: true, cards, links: [], hasMore: conts.length > 0 };
    }

    if (cleanPath === '/feed/subscriptions') {
      title = tr('订阅内容');
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEsubscriptions';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        const collected: HomeCard[] = [];
        collectRawVideoCards(data, seen, collected, { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 60, continuations: conts });
        const sorted = sortCardsChronologically(collected);
        for (let i = 0; i < sorted.length; i++) {
          cards.push(sorted[i]);
        }
      }
    } else if (cleanPath === '/feed/channels') {
      title = tr('全部频道');
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEchannels';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawChannels(data, seen, cards, links, 200);
        subtitle = trf('已订阅 {0} 个频道', [cards.length.toString()]);
      }
    } else if (cleanPath === '/feed/history') {
      title = tr('历史记录');
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEhistory';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawVideoCards(data, seen, cards, { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 48, continuations: conts });
      }
    } else if (cleanPath === '/feed/playlists') {
      title = tr('播放列表');
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FElibrary';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawPlaylists(data, seen, cards, links, 60);
      }
    } else if (cleanPath === '/feed/you' || cleanPath === '/feed/library') {
      title = tr('我的');
      if (signedIn) {
        let ownChannelPath = '';
        const libBody: Record<string, Object> = {};
        libBody['browseId'] = 'FElibrary';
        const accPromise = LocalInnerTubeClient.getAccountSummary(hl, gl).catch(() => undefined);
        const libPromise = LocalInnerTubeClient.postInnerTube('browse', libBody, hl, gl, 12000).catch(() => undefined);
        const acc = await accPromise;
        if (acc) {
          if (acc.name) title = acc.name;
          if (acc.handle) {
            subtitle = acc.handle;
            ownChannelPath = acc.handle.startsWith('@') ? ('/' + acc.handle) : ('/@' + acc.handle);
          }
          if (acc.avatar) avatar = acc.avatar;
        }
        if (ownChannelPath) {
          links.push({ title: title || ownChannelPath, path: ownChannelPath, avatar });
        }
        links.push({ title: tr('观看历史'), path: '/feed/history', avatar: '' });
        links.push({ title: tr('稍后观看'), path: '/playlist?list=WL', avatar: '' });
        links.push({ title: tr('赞过的视频'), path: '/playlist?list=LL', avatar: '' });
        const libData = await libPromise;
        if (libData) {
          const plCards: HomeCard[] = [];
          const plLinks: BrowseLink[] = [];
          collectRawPlaylists(libData, new Set<string>(['/playlist?list=WL', '/playlist?list=LL']), plCards, plLinks, 20);
          for (let i = 0; i < plLinks.length; i++) {
            links.push(plLinks[i]);
          }
        }
      }
    } else if (cleanPath.startsWith('/playlist?list=')) {
      const listId = cleanPath.slice('/playlist?list='.length).split('&')[0];
      const body: Record<string, Object> = {};
      body['browseId'] = listId.startsWith('VL') ? listId : ('VL' + listId);
      const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
      const plHeader = asObj(asObj(data['header'])?.['playlistHeaderRenderer']);
      const phHdr = extractRawChannelHeader(data, cleanPath);
      title = textOf(plHeader?.['title']) || phHdr.title || 'Playlist';
      subtitle = textOf(plHeader?.['numVideosText']) || phHdr.subtitle;
      description = textOf(plHeader?.['descriptionText']) || phHdr.description;
      avatar = bestThumb(plHeader?.['playlistHeaderBanner']) || phHdr.avatar;
      collectRawVideoCards(data, seen, cards, { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 60, continuations: conts });
    } else {
      const tabMatch = /^(.*)\/(videos|shorts|streams|live|playlists|featured|releases|podcasts)\/?$/i.exec(cleanPath);
      const basePath = (tabMatch ? tabMatch[1] : cleanPath).replace(/\/+$/, '');
      const requestedTab = tabMatch ? tabMatch[2].toLowerCase() : 'default';
      const browseId = await LocalInnerTubeClient.resolveChannelBrowseId(basePath || cleanPath, hl, gl);
      if (browseId) {
        const metaKey = hl + '|' + gl + '|' + browseId;
        const cachedMeta = LocalInnerTubeClient.channelMetaCache.get(metaKey);
        const freshMeta = (cachedMeta && Date.now() - cachedMeta.at < CHANNEL_META_CACHE_TTL_MS) ? cachedMeta : undefined;
        let baseData: JsonObj | undefined = undefined;
        let hdr: ChannelHeaderMeta;
        let tabSpecs: ChannelTabSpec[];
        if (freshMeta && requestedTab !== 'featured') {
          hdr = freshMeta.header;
          tabSpecs = freshMeta.tabSpecs;
        } else {
          const baseBody: Record<string, Object> = {};
          baseBody['browseId'] = browseId;
          baseData = await LocalInnerTubeClient.postInnerTube('browse', baseBody, hl, gl, 14000);
          hdr = extractRawChannelHeader(baseData, basePath);
          tabSpecs = extractRawChannelTabs(baseData);
          LocalInnerTubeClient.putBounded<TimedChannelMeta>(
            LocalInnerTubeClient.channelMetaCache,
            metaKey,
            { at: Date.now(), header: hdr, tabSpecs },
            MAX_CHANNEL_META_CACHE_ENTRIES
          );
        }
        title = hdr.title;
        subtitle = hdr.subtitle;
        description = hdr.description;
        avatar = hdr.avatar;

        const tabBase = basePath || ('/channel/' + browseId);
        const videosSpec = tabSpecs.find(t => t.key === 'videos');
        const shortsSpec = tabSpecs.find(t => t.key === 'shorts');
        const streamsSpec = tabSpecs.find(t => t.key === 'streams');
        const playlistsSpec = tabSpecs.find(t => t.key === 'playlists');
        const homeSpec = tabSpecs.find(t => t.key === 'featured');

        const videosTabPath = requestedTab === 'videos' ? (tabBase + '/videos') : tabBase;
        if (videosSpec) {
          tabs.push({ title: tr('视频'), path: videosTabPath, avatar: '', selected: requestedTab === 'default' || requestedTab === 'videos' });
        }
        if (shortsSpec) {
          tabs.push({ title: 'Shorts', path: tabBase + '/shorts', avatar: '', selected: requestedTab === 'shorts' });
        }
        if (streamsSpec) {
          tabs.push({ title: tr('直播'), path: tabBase + '/streams', avatar: '', selected: requestedTab === 'streams' || requestedTab === 'live' });
        }
        if (playlistsSpec) {
          tabs.push({ title: tr('播放列表'), path: tabBase + '/playlists', avatar: '', selected: requestedTab === 'playlists' });
        }
        if (homeSpec || tabs.length === 0) {
          tabs.push({ title: tr('首页'), path: tabBase + '/featured', avatar: '', selected: requestedTab === 'featured' });
        }

        let targetSpec: ChannelTabSpec | undefined = undefined;
        let activeMode = 'videos';
        if (requestedTab === 'shorts' && shortsSpec) {
          targetSpec = shortsSpec;
          activeMode = 'shorts';
        } else if ((requestedTab === 'streams' || requestedTab === 'live') && streamsSpec) {
          targetSpec = streamsSpec;
          activeMode = 'videos';
        } else if (requestedTab === 'playlists' && playlistsSpec) {
          targetSpec = playlistsSpec;
          activeMode = 'playlists';
        } else if (requestedTab === 'featured') {
          targetSpec = homeSpec;
          activeMode = 'videos';
        } else if (videosSpec) {
          targetSpec = videosSpec;
          activeMode = 'videos';
        } else if (shortsSpec) {
          targetSpec = shortsSpec;
          activeMode = 'shorts';
        }

        let tabData: JsonObj | undefined = baseData;
        const needTabFetch = Boolean(targetSpec && targetSpec.params && (!baseData || !targetSpec.selected));
        if (needTabFetch && targetSpec) {
          const tabBody: Record<string, Object> = {};
          tabBody['browseId'] = browseId;
          tabBody['params'] = targetSpec.params;
          try {
            tabData = await LocalInnerTubeClient.postInnerTube('browse', tabBody, hl, gl, 14000);
          } catch (_) {
            tabData = baseData;
          }
        }
        if (!tabData) {
          const baseBody: Record<string, Object> = {};
          baseBody['browseId'] = browseId;
          baseData = await LocalInnerTubeClient.postInnerTube('browse', baseBody, hl, gl, 14000);
          tabData = baseData;
        }

        if (activeMode === 'playlists') {
          collectRawPlaylists(tabData, seen, cards, [], 48);
        } else {
          collectRawVideoCards(tabData, seen, cards, {
            forceShorts: activeMode === 'shorts',
            skipShortsShelves: false,
            onlyShorts: false,
            limit: 48,
            continuations: conts
          });
        }

        // Fallback if default Videos tab yielded 0 items (Shorts-only channel -> Shorts tab, then Home tab)
        if (cards.length === 0 && (requestedTab === 'default' || requestedTab === 'videos')) {
          if (activeMode !== 'shorts' && shortsSpec && shortsSpec.params) {
            try {
              const sBody: Record<string, Object> = {};
              sBody['browseId'] = browseId;
              sBody['params'] = shortsSpec.params;
              const sData = await LocalInnerTubeClient.postInnerTube('browse', sBody, hl, gl, 14000);
              const sConts: string[] = [];
              collectRawVideoCards(sData, seen, cards, {
                forceShorts: true,
                skipShortsShelves: false,
                onlyShorts: false,
                limit: 48,
                continuations: sConts
              });
              if (cards.length > 0) {
                activeMode = 'shorts';
                conts.length = 0;
                if (sConts.length > 0) conts.push(sConts[0]);
              }
            } catch (_) {}
          }
          if (cards.length === 0 && baseData && tabData !== baseData) {
            collectRawVideoCards(baseData, seen, cards, {
              forceShorts: false,
              skipShortsShelves: false,
              onlyShorts: false,
              limit: 48,
              continuations: conts
            });
            activeMode = 'videos';
          }
        }

        if (activeMode !== 'playlists' && title) {
          for (let i = 0; i < cards.length; i++) {
            if (!cards[i].author) cards[i].author = title;
            if (!cards[i].avatar && avatar) cards[i].avatar = avatar;
          }
        }

        if (conts.length > 0) {
          const nextTok: TimedToken = { token: conts[0], mode: activeMode, channelTitle: title, channelAvatar: avatar, at: Date.now() };
          LocalInnerTubeClient.putBounded<TimedToken>(
            LocalInnerTubeClient.browseContinuations,
            cacheKey,
            nextTok,
            MAX_CONTINUATION_ENTRIES
          );
        }
        return {
          title,
          subtitle,
          description,
          avatar,
          signedIn,
          ready: true,
          cards,
          links,
          tabs: tabs.length > 0 ? tabs : undefined,
          hasMore: conts.length > 0
        };
      }
    }

    if (conts.length > 0) {
      const nextTok: TimedToken = { token: conts[0], mode: 'videos', at: Date.now() };
      LocalInnerTubeClient.putBounded<TimedToken>(
        LocalInnerTubeClient.browseContinuations,
        cacheKey,
        nextTok,
        MAX_CONTINUATION_ENTRIES
      );
    }

    return {
      title,
      subtitle,
      description,
      avatar,
      signedIn,
      ready: true,
      cards,
      links,
      tabs: tabs.length > 0 ? tabs : undefined,
      hasMore: conts.length > 0
    };
  }

  private static parseCommentsResponse(
    videoId: string,
    data: JsonObj,
    signedIn: boolean,
    isReplies: boolean = false
  ): BridgeCommentsPageResult {
    const commentByKey = new Map<string, JsonObj>();
    const stateByKey = new Map<string, JsonObj>();
    const surfaceByKey = new Map<string, JsonObj>();

    const mutations = asArr(asObj(asObj(data['frameworkUpdates'])?.['entityBatchUpdate'])?.['mutations']);
    for (let i = 0; i < mutations.length; i++) {
      const m = asObj(mutations[i]);
      const p = asObj(m?.['payload']);
      if (!p) continue;
      const cp = asObj(p['commentEntityPayload']);
      if (cp) {
        const key = asStr(cp['key']);
        const cid = asStr(asObj(cp['properties'])?.['commentId']);
        if (key) commentByKey.set(key, cp);
        if (cid) commentByKey.set(cid, cp);
      }
      const ts = asObj(p['engagementToolbarStateEntityPayload']);
      if (ts) {
        const tKey = asStr(ts['key']);
        if (tKey) stateByKey.set(tKey, ts);
      }
      const surf = asObj(p['engagementToolbarSurfaceEntityPayload']);
      if (surf) {
        const sKey = asStr(surf['key']);
        if (sKey) surfaceByKey.set(sKey, surf);
      }
    }

    const comments: WebComment[] = [];
    const seen = new Set<string>();
    let commentCount = '';
    let nextContinuation = '';
    let canComment = false;
    const extraCustomEmojiMap = new Map<string, string>();

    const endpoints = asArr(data['onResponseReceivedEndpoints']);
    for (let e = 0; e < endpoints.length; e++) {
      const ep = asObj(endpoints[e]);
      const reload = asObj(ep?.['reloadContinuationItemsCommand']);
      const append = asObj(ep?.['appendContinuationItemsAction']);
      const items = asArr(reload?.['continuationItems']).concat(asArr(append?.['continuationItems']));
      for (let i = 0; i < items.length; i++) {
        const hdr = asObj(asObj(items[i])?.['commentsHeaderRenderer']);
        if (hdr) {
          collectCustomEmojisFromHeaderObj(hdr, extraCustomEmojiMap);
        }
      }
    }

    const extractCommentView = (vm: JsonObj | undefined, repliesContinuation: string, repliesBtnLabel: string): void => {
      if (!vm) return;
      const entKey = asStr(vm['commentKey']);
      const vmCid = asStr(vm['commentId']);
      const payload = commentByKey.get(entKey) ?? commentByKey.get(vmCid);
      const props = asObj(payload?.['properties']);
      const cid = vmCid || asStr(props?.['commentId']);
      if (!cid || seen.has(cid)) return;
      seen.add(cid);

      const toolbarState = stateByKey.get(asStr(vm['toolbarStateKey']));
      const toolbarSurface = surfaceByKey.get(asStr(vm['toolbarSurfaceKey']));
      const likeState = asStr(toolbarState?.['likeState']);
      const liked = likeState === 'TOOLBAR_LIKE_STATE_LIKED';
      const disliked = likeState === 'TOOLBAR_LIKE_STATE_DISLIKED';

      const auth = asObj(payload?.['author']);
      const tb = asObj(payload?.['toolbar']);
      const rawLikeCount = liked
        ? (asStr(tb?.['likeCountLiked']) || asStr(tb?.['likeCountNotliked']) || asStr(tb?.['likeCountA11y']))
        : (asStr(tb?.['likeCountNotliked']) || asStr(tb?.['likeCountA11y']));
      const replyCountStr = asStr(tb?.['replyCount']).trim();
      const finalRepliesLabel = isReplies
        ? ''
        : (repliesBtnLabel || (replyCountStr && replyCountStr !== '0' ? replyCountStr : ''));

      const acts = extractCommentToolbarActions(toolbarSurface, payload);
      LocalInnerTubeClient.mergeCommentAction(
        videoId,
        cid,
        acts.likeAction,
        acts.unlikeAction,
        acts.dislikeAction,
        acts.undislikeAction,
        acts.replyParams,
        repliesContinuation
      );

      const contentObj = asObj(props?.['content']);
      const message = asStr(contentObj?.['content']);
      const runs = extractCommentRunsFromContent(contentObj, extraCustomEmojiMap);
      const commentAvatar = normalizeUrl(asStr(auth?.['avatarThumbnailUrl'])) ||
        normalizeUrl(asStr(auth?.['avatarUrl'])) ||
        bestThumb(auth?.['avatarThumbnail']) ||
        bestThumb(auth?.['avatar']) ||
        bestThumb(payload?.['avatar']) ||
        bestThumb(vm['authorThumbnail']) ||
        bestThumb(vm['avatar']);
      comments.push({
        id: cid,
        author: asStr(auth?.['displayName']) || asStr(auth?.['handle']),
        avatar: commentAvatar,
        message,
        runs: runs.length > 0 ? runs : undefined,
        date: asStr(props?.['publishedTime']),
        likes: rawLikeCount === '0' ? '' : rawLikeCount,
        liked,
        disliked,
        repliesLabel: finalRepliesLabel
      });
    };

    for (let e = 0; e < endpoints.length; e++) {
      const ep = asObj(endpoints[e]);
      const reload = asObj(ep?.['reloadContinuationItemsCommand']);
      const append = asObj(ep?.['appendContinuationItemsAction']);
      const items = asArr(reload?.['continuationItems']).concat(asArr(append?.['continuationItems']));
      for (let i = 0; i < items.length; i++) {
        const item = asObj(items[i]);
        if (!item) continue;
        const hdr = asObj(item['commentsHeaderRenderer']);
        if (hdr) {
          commentCount = textOf(hdr['countText']) || textOf(hdr['titleText']) || textOf(hdr['commentsCount']) || commentCount;
          const createParams = asStr(dig(hdr, ['createRenderer', 'commentSimpleboxRenderer', 'submitButton', 'buttonRenderer', 'serviceEndpoint', 'createCommentEndpoint', 'createCommentParams']));
          if (createParams) {
            canComment = true;
            const paramEntry: CommentParamsMeta = { params: createParams, at: Date.now() };
            LocalInnerTubeClient.putBounded<CommentParamsMeta>(
              LocalInnerTubeClient.videoCommentParams,
              videoId,
              paramEntry,
              MAX_COMMENT_META_ENTRIES
            );
          }
          continue;
        }
        const cont = asObj(item['continuationItemRenderer']);
        if (cont) {
          const tok = asStr(asObj(asObj(cont['continuationEndpoint'])?.['continuationCommand'])?.['token']) ||
            asStr(asObj(asObj(asObj(asObj(cont['button'])?.['buttonRenderer'])?.['command'])?.['continuationCommand'])?.['token']);
          if (tok) nextContinuation = tok;
          continue;
        }
        const thread = asObj(item['commentThreadRenderer']);
        if (thread) {
          const vm = asObj(asObj(thread['commentViewModel'])?.['commentViewModel']);
          const repRenderer = asObj(asObj(thread['replies'])?.['commentRepliesRenderer']);
          const repContents = asArr(repRenderer?.['contents']);
          const repSub = asArr(repRenderer?.['subThreads']);
          let repTok = '';
          if (repSub.length > 0) {
            repTok = asStr(dig(repSub[0], ['continuationItemRenderer', 'continuationEndpoint', 'continuationCommand', 'token']));
          }
          if (!repTok && repContents.length > 0) {
            repTok = asStr(dig(repContents[0], ['continuationItemRenderer', 'continuationEndpoint', 'continuationCommand', 'token']));
          }
          const repLabel = textOf(asObj(asObj(repRenderer?.['viewReplies'])?.['buttonRenderer'])?.['text']);
          extractCommentView(vm, repTok, repLabel);
          continue;
        }
        const standaloneVm = asObj(item['commentViewModel']);
        if (standaloneVm) {
          extractCommentView(standaloneVm, '', '');
        }
      }
    }

    return {
      comments,
      commentCount,
      continuation: nextContinuation,
      hasMore: Boolean(nextContinuation),
      canComment: canComment || signedIn
    };
  }

  private static extractCommentSectionToken(nextData: JsonObj): string {
    const panels = asArr(nextData['engagementPanels']);
    for (let i = 0; i < panels.length; i++) {
      const r = asObj(asObj(panels[i])?.['engagementPanelSectionListRenderer']);
      if (asStr(r?.['panelIdentifier']) !== 'engagement-panel-comments-section') continue;
      const sections = asArr(asObj(asObj(r?.['content'])?.['sectionListRenderer'])?.['contents']);
      for (let s = 0; s < sections.length; s++) {
        const items = asArr(asObj(asObj(sections[s])?.['itemSectionRenderer'])?.['contents']);
        for (let k = 0; k < items.length; k++) {
          const tok = asStr(dig(items[k], ['continuationItemRenderer', 'continuationEndpoint', 'continuationCommand', 'token']));
          if (tok) return tok;
        }
      }
    }
    return '';
  }

  static async fetchWatchDetailsExtended(videoId: string, hl: string, gl: string): Promise<BridgeWatchDetailsResult> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    const cacheKey = videoId + '|' + hl + '|' + gl;
    const cached = LocalInnerTubeClient.watchCache.get(cacheKey);
    if (cached && Date.now() - cached.at < WATCH_CACHE_TTL_MS) {
      return cached.data;
    }
    const pending = LocalInnerTubeClient.watchInFlight.get(cacheKey);
    if (pending) {
      return await pending;
    }
    const task = LocalInnerTubeClient.fetchWatchDetailsExtendedCore(videoId, hl, gl, cacheKey, cookie, startCookieSig);
    LocalInnerTubeClient.watchInFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (LocalInnerTubeClient.watchInFlight.get(cacheKey) === task) {
        LocalInnerTubeClient.watchInFlight.delete(cacheKey);
      }
    }
  }

  private static async fetchWatchDetailsExtendedCore(
    videoId: string,
    hl: string,
    gl: string,
    cacheKey: string,
    cookie: string,
    startCookieSig: string
  ): Promise<BridgeWatchDetailsResult> {
    const signedIn = isSignedInYouTubeCookie(cookie);

    const body: Record<string, Object> = {};
    body['videoId'] = videoId;
    const fastCommentsPromise = LocalInnerTubeClient.fetchCommentsPage(videoId, '', hl, gl).catch(() => undefined);
    const data = await LocalInnerTubeClient.postInnerTube('next', body, hl, gl, 14000);

    const twoCol = asObj(asObj(data['contents'])?.['twoColumnWatchNextResults']);
    const primaryResults = asArr(asObj(asObj(twoCol?.['results'])?.['results'])?.['contents']);

    let title = '';
    let views = '';
    let likes = '';
    let liked = false;
    let disliked = false;
    let channel = '';
    let channelId = '';
    let channelAvatar = '';
    let channelPath = '';
    let description = '';
    let subscribed = false;

    for (let i = 0; i < primaryResults.length; i++) {
      const item = asObj(primaryResults[i]);
      if (!item) continue;
      const pri = asObj(item['videoPrimaryInfoRenderer']);
      if (pri) {
        title = textOf(pri['title']) || title;
        const vc = asObj(asObj(pri['viewCount'])?.['videoViewCountRenderer']);
        views = textOf(vc?.['shortViewCount']) || textOf(vc?.['viewCount']) || views;
        const topBtns = asArr(asObj(asObj(pri['videoActions'])?.['menuRenderer'])?.['topLevelButtons']);
        for (let b = 0; b < topBtns.length; b++) {
          const btn = asObj(topBtns[b]);
          const seg = asObj(btn?.['segmentedLikeDislikeButtonViewModel']);
          if (seg) {
            const likeVm = asObj(asObj(seg['likeButtonViewModel'])?.['likeButtonViewModel']);
            const toggleVm = asObj(asObj(likeVm?.['toggleButtonViewModel'])?.['toggleButtonViewModel']);
            const defBtn = asObj(asObj(toggleVm?.['defaultButtonViewModel'])?.['buttonViewModel']);
            const toggledBtn = asObj(asObj(toggleVm?.['toggledButtonViewModel'])?.['buttonViewModel']);
            likes = asStr(defBtn?.['title']) || asStr(toggledBtn?.['title']) || likes;
            const lsInline = asStr(asObj(likeVm?.['likeStatusEntity'])?.['likeStatus']);
            if (lsInline === 'LIKE') liked = true;
            else if (lsInline === 'DISLIKE') disliked = true;
          }
          const segLegacy = asObj(btn?.['segmentedLikeDislikeButtonRenderer']);
          if (segLegacy) {
            const likeToggle = asObj(asObj(segLegacy['likeButton'])?.['toggleButtonRenderer']);
            if (likeToggle) {
              if (asBool(likeToggle['isToggled'])) liked = true;
              likes = textOf(likeToggle['defaultText']) || textOf(likeToggle['toggledText']) || likes;
            }
            const dislikeToggle = asObj(asObj(segLegacy['dislikeButton'])?.['toggleButtonRenderer']);
            if (dislikeToggle && asBool(dislikeToggle['isToggled'])) {
              disliked = true;
            }
          }
          const toggle = asObj(btn?.['toggleButtonRenderer']);
          if (toggle && asBool(toggle['isToggled'])) {
            const iconType = asStr(asObj(toggle['defaultIcon'])?.['iconType']);
            if (iconType === 'LIKE') liked = true;
            else if (iconType === 'DISLIKE') disliked = true;
          }
        }
      }
      const sec = asObj(item['videoSecondaryInfoRenderer']);
      if (sec) {
        const owner = asObj(asObj(sec['owner'])?.['videoOwnerRenderer']);
        if (owner) {
          channel = textOf(owner['title']) || channel;
          channelAvatar = bestThumb(owner['thumbnail']) || channelAvatar;
          const ep = asObj(owner['navigationEndpoint']);
          channelId = asStr(asObj(ep?.['browseEndpoint'])?.['browseId']) || channelId;
          channelPath = extractBrowseChannelPathFromEndpoint(ep) || (channelId ? ('/channel/' + channelId) : '');
        }
        description = textOf(sec['attributedDescription']) || textOf(sec['description']) || description;
        const subBtn = asObj(asObj(sec['subscribeButton'])?.['subscribeButtonRenderer']);
        if (subBtn) {
          subscribed = asBool(subBtn['subscribed']);
          if (!channelId) channelId = asStr(subBtn['channelId']);
        }
        const subVm = asObj(asObj(sec['subscribeButton'])?.['subscribeButtonViewModel']);
        if (subVm) {
          if (typeof subVm['isSubscribed'] === 'boolean') {
            subscribed = subVm['isSubscribed'] === true;
          }
          if (!channelId) channelId = asStr(subVm['channelId']);
        }
      }
    }

    // Check entity mutations for authoritative like/dislike/subscribe states
    const mutations = asArr(asObj(asObj(data['frameworkUpdates'])?.['entityBatchUpdate'])?.['mutations']);
    for (let i = 0; i < mutations.length; i++) {
      const p = asObj(asObj(mutations[i])?.['payload']);
      const ls = asStr(asObj(p?.['likeStatusEntity'])?.['likeStatus']);
      if (ls === 'LIKE') liked = true;
      else if (ls === 'DISLIKE') disliked = true;
      const subEnt = asObj(p?.['subscriptionStateEntity']);
      if (subEnt && typeof subEnt['subscribed'] === 'boolean') {
        subscribed = subEnt['subscribed'] === true;
      }
    }

    // Related videos (up to 30, matching cloud `youtubeEngine.mjs` L1993)
    const relatedCards: HomeCard[] = [];
    const relSeen = new Set<string>([videoId]);
    collectRawVideoCards(twoCol?.['secondaryResults'], relSeen, relatedCards, {
      forceShorts: false,
      skipShortsShelves: false,
      onlyShorts: false,
      limit: 30,
      continuations: []
    });
    const related: RelatedVideo[] = relatedCards;

    // Initial comments page (already fetched in parallel via 1-shot token; capped at 1800ms grace
    // matching Cloud `youtubeEngine.mjs` so slow comments never stall Watch title/likes/related UI).
    let comments: WebComment[] = [];
    let commentCount = '';
    let commentsContinuation = '';
    let commentsHasMore = false;
    let canComment = signedIn;
    let graceTimer: number = -1;
    const fastOutcome = await Promise.race<FastCommentsOutcome>([
      fastCommentsPromise.then((res: BridgeCommentsPageResult | undefined): FastCommentsOutcome => {
        if (graceTimer >= 0) {
          clearTimeout(graceTimer);
          graceTimer = -1;
        }
        return { timedOut: false, data: res };
      }),
      new Promise<FastCommentsOutcome>((resolve) => {
        graceTimer = setTimeout(() => {
          graceTimer = -1;
          resolve({ timedOut: true });
        }, WATCH_COMMENTS_GRACE_MS);
      })
    ]);
    const fastComments = fastOutcome.data;
    if (!fastOutcome.timedOut && fastComments && (fastComments.comments.length > 0 || fastComments.commentCount)) {
      comments = fastComments.comments;
      commentCount = fastComments.commentCount;
      commentsContinuation = fastComments.continuation;
      commentsHasMore = fastComments.hasMore;
      canComment = fastComments.canComment;
    } else if (!fastOutcome.timedOut) {
      const commentTok = LocalInnerTubeClient.extractCommentSectionToken(data);
      if (commentTok) {
        try {
          const cBody: Record<string, Object> = {};
          cBody['continuation'] = commentTok;
          const cData = await LocalInnerTubeClient.postInnerTube('next', cBody, hl, gl, 10000);
          const parsed = LocalInnerTubeClient.parseCommentsResponse(videoId, cData, signedIn, false);
          comments = parsed.comments;
          commentCount = parsed.commentCount;
          commentsContinuation = parsed.continuation;
          commentsHasMore = parsed.hasMore;
          canComment = parsed.canComment;
          const fallbackEntry: TimedCommentsPageResult = { at: Date.now(), data: parsed };
          LocalInnerTubeClient.putBounded<TimedCommentsPageResult>(
            LocalInnerTubeClient.commentsPageCache,
            videoId + '|' + (hl || 'en') + '|' + (gl || 'US'),
            fallbackEntry,
            MAX_COMMENTS_CACHE_ENTRIES
          );
        } catch (_) {}
      }
    }

    const details: WatchDetails = {
      title,
      channel,
      channelAvatar,
      channelPath,
      description,
      subscribed,
      disliked,
      liveChat: Boolean(asObj(twoCol?.['conversationBar'])?.['liveChatRenderer']),
      related,
      views,
      likes,
      liked,
      videoAspect: 16 / 9,
      commentCount,
      commentNotice: '',
      comments
    };

    const result: BridgeWatchDetailsResult = {
      details,
      channelId,
      commentsContinuation,
      commentsHasMore,
      canComment,
      signedIn
    };
    if (LocalInnerTubeClient.lastCookieSig === startCookieSig) {
      LocalInnerTubeClient.putBounded<TimedWatchResult>(
        LocalInnerTubeClient.watchCache,
        cacheKey,
        { at: Date.now(), data: result },
        MAX_WATCH_CACHE_ENTRIES
      );
    }
    return result;
  }

  static async fetchCommentsPage(videoId: string, continuation: string, hl: string, gl: string): Promise<BridgeCommentsPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const startCookieSig = LocalInnerTubeClient.lastCookieSig;
    const signedIn = isSignedInYouTubeCookie(cookie);
    const safeHl = hl || 'en';
    const safeGl = gl || 'US';
    const tok = (continuation || '').trim();
    if (tok) {
      const body: Record<string, Object> = {};
      body['continuation'] = tok;
      const data = await LocalInnerTubeClient.postInnerTube('next', body, safeHl, safeGl, 12000);
      return LocalInnerTubeClient.parseCommentsResponse(videoId, data, signedIn, false);
    }
    const cacheKey = videoId + '|' + safeHl + '|' + safeGl;
    const cached = LocalInnerTubeClient.commentsPageCache.get(cacheKey);
    if (cached && Date.now() - cached.at < COMMENTS_CACHE_TTL_MS) {
      return cached.data;
    }
    const pending = LocalInnerTubeClient.commentsPageInFlight.get(cacheKey);
    if (pending) {
      return await pending;
    }
    const task = (async (): Promise<BridgeCommentsPageResult> => {
      const fastTok = buildInitialCommentsContinuationToken(videoId);
      if (fastTok) {
        try {
          const fastBody: Record<string, Object> = {};
          fastBody['continuation'] = fastTok;
          const fastData = await LocalInnerTubeClient.postInnerTube('next', fastBody, safeHl, safeGl, 10000);
          const parsedFast = LocalInnerTubeClient.parseCommentsResponse(videoId, fastData, signedIn, false);
          if (parsedFast.comments.length > 0 || parsedFast.commentCount) {
            if (LocalInnerTubeClient.lastCookieSig === startCookieSig) {
              const fastEntry: TimedCommentsPageResult = { at: Date.now(), data: parsedFast };
              LocalInnerTubeClient.putBounded<TimedCommentsPageResult>(
                LocalInnerTubeClient.commentsPageCache,
                cacheKey,
                fastEntry,
                MAX_COMMENTS_CACHE_ENTRIES
              );
            }
            return parsedFast;
          }
        } catch (_) {
          // Fall through to 2-step section token lookup.
        }
      }
      const initBody: Record<string, Object> = {};
      initBody['videoId'] = videoId;
      const initData = await LocalInnerTubeClient.postInnerTube('next', initBody, safeHl, safeGl, 12000);
      const sectionTok = LocalInnerTubeClient.extractCommentSectionToken(initData);
      if (!sectionTok) {
        const empty: BridgeCommentsPageResult = {
          comments: [],
          commentCount: '',
          continuation: '',
          hasMore: false,
          canComment: signedIn
        };
        if (LocalInnerTubeClient.lastCookieSig === startCookieSig) {
          const emptyEntry: TimedCommentsPageResult = { at: Date.now(), data: empty };
          LocalInnerTubeClient.putBounded<TimedCommentsPageResult>(
            LocalInnerTubeClient.commentsPageCache,
            cacheKey,
            emptyEntry,
            MAX_COMMENTS_CACHE_ENTRIES
          );
        }
        return empty;
      }
      const body: Record<string, Object> = {};
      body['continuation'] = sectionTok;
      const data = await LocalInnerTubeClient.postInnerTube('next', body, safeHl, safeGl, 12000);
      const parsed = LocalInnerTubeClient.parseCommentsResponse(videoId, data, signedIn, false);
      if (LocalInnerTubeClient.lastCookieSig === startCookieSig) {
        const parsedEntry: TimedCommentsPageResult = { at: Date.now(), data: parsed };
        LocalInnerTubeClient.putBounded<TimedCommentsPageResult>(
          LocalInnerTubeClient.commentsPageCache,
          cacheKey,
          parsedEntry,
          MAX_COMMENTS_CACHE_ENTRIES
        );
      }
      return parsed;
    })();
    LocalInnerTubeClient.commentsPageInFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (LocalInnerTubeClient.commentsPageInFlight.get(cacheKey) === task) {
        LocalInnerTubeClient.commentsPageInFlight.delete(cacheKey);
      }
    }
  }

  static async fetchRepliesPage(videoId: string, commentId: string, continuation: string, hl: string, gl: string): Promise<BridgeRepliesPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const signedIn = isSignedInYouTubeCookie(cookie);
    let tok = (continuation || '').trim();
    if (!tok && commentId) {
      let cached = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
      if (!cached || !cached.repliesContinuation || Date.now() - cached.at >= COMMENT_META_TTL_MS) {
        await LocalInnerTubeClient.fetchCommentsPage(videoId, '', hl, gl).catch(() => {});
        cached = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
      }
      if (cached && cached.repliesContinuation) {
        tok = cached.repliesContinuation;
      }
    }
    if (!tok) {
      return { replies: [], continuation: '', hasMore: false };
    }
    const body: Record<string, Object> = {};
    body['continuation'] = tok;
    const data = await LocalInnerTubeClient.postInnerTube('next', body, hl, gl, 12000);
    const parsed = LocalInnerTubeClient.parseCommentsResponse(videoId, data, signedIn, true);
    return {
      replies: parsed.comments,
      continuation: parsed.continuation,
      hasMore: parsed.hasMore
    };
  }

  static async interactRating(videoId: string, action: string): Promise<BridgeRatingResult> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let endpoint = '';
    if (action === 'like') endpoint = 'like/like';
    else if (action === 'dislike') endpoint = 'like/dislike';
    else if (action === 'remove' || action === 'unlike' || action === 'undislike') endpoint = 'like/removelike';
    else throw new Error('Invalid rating action');

    const target: Record<string, Object> = {};
    target['videoId'] = videoId;
    const body: Record<string, Object> = {};
    body['target'] = target;
    await LocalInnerTubeClient.postInnerTube(endpoint, body, 'en', 'US', 10000);
    LocalInnerTubeClient.invalidateWatchCache(videoId);
    LocalInnerTubeClient.invalidateBrowseCacheByPaths(['/playlist?list=LL', '/feed/you', '/feed/library']);
    return {
      ok: true,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }

  static async interactFeedback(feedbackToken: string): Promise<boolean> {
    const tok = (feedbackToken || '').trim();
    if (tok.length < 8) {
      return false;
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      return false;
    }
    try {
      const body: Record<string, Object> = {};
      body['feedbackTokens'] = [tok];
      body['isFeedbackTokenUnencrypted'] = false;
      body['shouldMerge'] = false;
      await LocalInnerTubeClient.postInnerTube('feedback', body, 'en', 'US', 8000);
      LocalInnerTubeClient.homeFeedCache.clear();
      return true;
    } catch (_) {
      return false;
    }
  }

  static async reportPlaybackStats(report: PlaybackStatsReport): Promise<boolean> {
    const id = (report.videoId || '').trim();
    if (!VIDEO_ID_RE.test(id)) {
      return false;
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      return false;
    }
    const cleanKind = report.kind === 'playback' ? 'playback' : 'watchtime';
    const safeBase = safeLocalStatsTrackingUrl(report.trackingUrl) || ('https://s.youtube.com/api/stats/' + cleanKind);
    let finalUrl = '';
    try {
      const parsed = arkUrl.URL.parseURL(safeBase);
      const cleanCpn = /^[A-Za-z0-9_-]{8,24}$/.test(report.cpn || '') ? report.cpn : generateLocalCpn();
      const safeSt = Number.isFinite(report.st) && report.st >= 0 ? report.st.toFixed(3) : '0.000';
      const safeEt = Number.isFinite(report.et) && report.et >= Number(safeSt) ? report.et.toFixed(3) : safeSt;
      const safeCmt = Number.isFinite(report.cmt) && report.cmt >= 0 ? report.cmt.toFixed(3) : safeEt;
      if (!parsed.params.get('ns')) parsed.params.set('ns', 'yt');
      if (!parsed.params.get('ver')) parsed.params.set('ver', '2');
      if (!parsed.params.get('docid')) parsed.params.set('docid', id);
      if (!parsed.params.get('el')) parsed.params.set('el', 'detailpage');
      parsed.params.set('cpn', cleanCpn);
      parsed.params.set('hl', report.hl || 'en');
      parsed.params.set('cr', (report.gl || 'US').toUpperCase());
      parsed.params.set('cmt', safeCmt);
      parsed.params.set('muted', '0');
      if (Number.isFinite(report.duration) && report.duration > 0) {
        parsed.params.set('len', report.duration.toFixed(3));
      }
      if (cleanKind === 'watchtime') {
        parsed.params.set('st', safeSt);
        parsed.params.set('et', safeEt);
        parsed.params.set('state', report.state === 'paused' ? 'paused' : 'playing');
        if (report.final) parsed.params.set('final', '1');
      } else {
        parsed.params.set('rt', safeEt);
      }
      finalUrl = parsed.toString();
    } catch (_) {
      return false;
    }
    try {
      const headers: Record<string, string> = {};
      headers['User-Agent'] = WEB_UA;
      headers['Origin'] = YT_ORIGIN;
      headers['Referer'] = YT_ORIGIN + '/watch?v=' + id;
      headers['Cookie'] = cookie;
      const resp = await HttpPool.requestText(
        'youtube',
        finalUrl,
        http.RequestMethod.GET,
        headers,
        undefined,
        4000,
        5000
      );
      const ok = resp.status >= 200 && resp.status < 300;
      if (ok && cleanKind === 'playback') {
        LocalInnerTubeClient.invalidateBrowseCacheByPaths(['/feed/history']);
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  static async interactSubscribe(
    channelId: string,
    videoId: string,
    channelPath: string,
    subscribe: boolean
  ): Promise<BridgeSubscribeResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let cid = (channelId || '').trim();
    if (!cid && VIDEO_ID_RE.test(videoId || '')) {
      const w = await LocalInnerTubeClient.fetchWatchDetailsExtended(videoId, 'en', 'US');
      cid = w.channelId;
    }
    if (!cid && channelPath) {
      cid = await LocalInnerTubeClient.resolveChannelBrowseId(channelPath, 'en', 'US');
    }
    if (!cid || !cid.startsWith('UC')) {
      throw new Error('Cannot resolve channelId');
    }
    const body: Record<string, Object> = {};
    body['channelIds'] = [cid];
    await LocalInnerTubeClient.postInnerTube(subscribe ? 'subscription/subscribe' : 'subscription/unsubscribe', body, 'en', 'US', 10000);
    if (videoId) {
      LocalInnerTubeClient.invalidateWatchCache(videoId);
    }
    const invalidPaths: string[] = ['/feed/subscriptions', '/feed/channels', '/channel/' + cid];
    if (channelPath) {
      invalidPaths.push(channelPath.replace(/\/+$/, ''));
    }
    LocalInnerTubeClient.invalidateBrowseCacheByPaths(invalidPaths);
    return {
      ok: true,
      subscribed: subscribe,
      channelId: cid
    };
  }

  static async interactComment(videoId: string, text: string): Promise<BridgeCommentPostResult> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanText = (text || '').trim();
    if (!cleanText) {
      throw new Error('Comment text is empty');
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let meta = LocalInnerTubeClient.videoCommentParams.get(videoId);
    if (!meta || Date.now() - meta.at >= COMMENT_META_TTL_MS) {
      await LocalInnerTubeClient.fetchCommentsPage(videoId, '', 'en', 'US');
      meta = LocalInnerTubeClient.videoCommentParams.get(videoId);
    }
    if (!meta || !meta.params) {
      throw new Error('Comments disabled or unavailable');
    }
    const body: Record<string, Object> = {};
    body['createCommentParams'] = meta.params;
    body['commentText'] = cleanText;
    const respData = await LocalInnerTubeClient.postInnerTube('comment/create_comment', body, 'en', 'US', 12000);
    LocalInnerTubeClient.invalidateWatchCache(videoId);
    LocalInnerTubeClient.invalidateCommentsCache(videoId);
    const acc = await LocalInnerTubeClient.getAccountSummary('zh-CN', 'US');
    const actions = asArr(respData['actions']);
    const realCommentId = actions.length > 0
      ? asStr(dig(actions[0], ['createCommentAction', 'contents', 'commentThreadRenderer', 'commentViewModel', 'commentViewModel', 'commentId']))
      : '';
    const runs = resolveCommentEmojiRuns(cleanText);
    return {
      ok: true,
      comment: {
        id: realCommentId || ('local-' + Date.now().toString()),
        author: acc?.handle || acc?.name || 'You',
        avatar: acc?.avatar || '',
        message: cleanText,
        runs: runs.length > 0 ? runs : undefined,
        date: tr('刚刚'),
        likes: '',
        liked: false,
        disliked: false,
        repliesLabel: ''
      }
    };
  }

  static async interactCommentReply(videoId: string, commentId: string, text: string): Promise<BridgeCommentPostResult> {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanText = (text || '').trim();
    if (!cleanText || !commentId) {
      throw new Error('Missing commentId or reply text');
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    if (!meta || !meta.replyParams || Date.now() - meta.at >= COMMENT_META_TTL_MS) {
      await LocalInnerTubeClient.fetchCommentsPage(videoId, '', 'en', 'US').catch(() => {});
      meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    }
    if (!meta || !meta.replyParams) {
      throw new Error('Reply token unavailable for this comment; reload comments and retry');
    }
    const body: Record<string, Object> = {};
    body['createReplyParams'] = meta.replyParams;
    body['commentText'] = cleanText;
    await LocalInnerTubeClient.postInnerTube('comment/create_comment_reply', body, 'en', 'US', 12000);
    LocalInnerTubeClient.invalidateCommentsCache(videoId);
    const acc = await LocalInnerTubeClient.getAccountSummary('zh-CN', 'US');
    const runs = resolveCommentEmojiRuns(cleanText);
    return {
      ok: true,
      comment: {
        id: 'reply-' + Date.now().toString(),
        author: acc?.handle || acc?.name || 'You',
        avatar: acc?.avatar || '',
        message: cleanText,
        runs: runs.length > 0 ? runs : undefined,
        date: tr('刚刚'),
        likes: '',
        liked: false,
        disliked: false,
        repliesLabel: ''
      }
    };
  }

  static async interactCommentAction(videoId: string, commentId: string, action: string): Promise<BridgeRatingResult> {
    if (!VIDEO_ID_RE.test(videoId || '') || !commentId) {
      throw new Error('Missing videoId or commentId');
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    if (!meta || Date.now() - meta.at >= COMMENT_META_TTL_MS) {
      await LocalInnerTubeClient.fetchCommentsPage(videoId, '', 'en', 'US').catch(() => {});
      meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    }
    const actionTok = !meta ? '' : (
      action === 'like' ? meta.likeAction :
      action === 'unlike' ? meta.unlikeAction :
      action === 'dislike' ? meta.dislikeAction :
      action === 'undislike' ? meta.undislikeAction : ''
    );
    if (!actionTok) {
      throw new Error('Comment action token unavailable; reload comments and retry');
    }
    const body: Record<string, Object> = {};
    body['actions'] = [actionTok];
    await LocalInnerTubeClient.postInnerTube('comment/perform_comment_action', body, 'en', 'US', 10000);
    LocalInnerTubeClient.invalidateCommentsCache(videoId);
    return {
      ok: true,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }

  static async createCommunityPost(text: string, hl: string, gl: string): Promise<CreatePostResult> {
    const cleanText = (text || '').trim();
    if (!cleanText) {
      return { ok: false, postId: '', channelId: '', text: '', webPostUrl: 'https://www.youtube.com/feed/you', code: 'EMPTY', error: 'Post text is empty' };
    }
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInYouTubeCookie(cookie)) {
      return {
        ok: false,
        postId: '',
        channelId: '',
        text: cleanText,
        webPostUrl: 'https://www.youtube.com/feed/you',
        code: 'SIGN_IN_REQUIRED',
        error: 'SIGN_IN_REQUIRED'
      };
    }
    let channelId = '';
    try {
      const acctBody: Record<string, Object> = {};
      acctBody['deviceTheme'] = 'DEVICE_THEME_SUPPORTED';
      const menu = await LocalInnerTubeClient.postInnerTube('account/account_menu', acctBody, hl, gl, 8000);
      const findUc = (node: Object | undefined, depth: number): void => {
        if (channelId || !node || typeof node !== 'object' || depth > 20) return;
        if (Array.isArray(node)) {
          for (let i = 0; i < node.length; i++) findUc(node[i] as Object, depth + 1);
          return;
        }
        const obj = node as JsonObj;
        const ep = asObj(obj['browseEndpoint']);
        const bid = asStr(ep?.['browseId']);
        if (bid.startsWith('UC') && bid.length >= 20) {
          channelId = bid;
          return;
        }
        const vals = Object.values(obj);
        for (let i = 0; i < vals.length; i++) {
          if (vals[i] && typeof vals[i] === 'object') findUc(vals[i] as Object, depth + 1);
        }
      };
      findUc(menu, 0);
    } catch (_) {}

    const webPostUrl = channelId
      ? ('https://www.youtube.com/channel/' + channelId + '/posts')
      : 'https://www.youtube.com/feed/you';
    if (!channelId) {
      return {
        ok: false,
        postId: '',
        channelId: '',
        text: cleanText,
        webPostUrl,
        code: 'POST_NOT_AVAILABLE',
        error: 'Channel ID unavailable'
      };
    }

    let createParams = '';
    try {
      const browseBody: Record<string, Object> = {};
      browseBody['browseId'] = channelId;
      browseBody['params'] = 'EgVwb3N0c_IGBAoCSgA%3D';
      const browseResp = await LocalInnerTubeClient.postInnerTube('browse', browseBody, hl, gl, 10000);
      const findParams = (node: Object | undefined, depth: number): void => {
        if (createParams || !node || typeof node !== 'object' || depth > 24) return;
        if (Array.isArray(node)) {
          for (let i = 0; i < node.length; i++) findParams(node[i] as Object, depth + 1);
          return;
        }
        const obj = node as JsonObj;
        const dlg = asObj(obj['backstagePostDialogRenderer']) ?? asObj(obj['createBackstagePostDialogRenderer']);
        if (dlg) {
          const direct = asStr(dlg['createCommentParams']) ||
            asStr(asObj(asObj(asObj(asObj(dlg['submitButton'])?.['buttonRenderer'])?.['serviceEndpoint'])?.['createCommentEndpoint'])?.['createCommentParams']);
          if (direct.length >= 8) {
            createParams = direct;
            return;
          }
        }
        const ep = asObj(obj['createCommentEndpoint']);
        const epParams = asStr(ep?.['createCommentParams']);
        if (epParams.length >= 8) {
          createParams = epParams;
          return;
        }
        const vals = Object.values(obj);
        for (let i = 0; i < vals.length; i++) {
          if (vals[i] && typeof vals[i] === 'object') findParams(vals[i] as Object, depth + 1);
        }
      };
      findParams(browseResp, 0);
    } catch (_) {}

    if (!createParams) {
      return {
        ok: false,
        postId: '',
        channelId,
        text: cleanText,
        webPostUrl,
        code: 'POST_NOT_AVAILABLE',
        error: 'POST_NOT_AVAILABLE'
      };
    }

    try {
      const postBody: Record<string, Object> = {};
      postBody['createCommentParams'] = createParams;
      postBody['commentText'] = cleanText;
      await LocalInnerTubeClient.postInnerTube('comment/create_comment', postBody, hl, gl, 12000);
      return {
        ok: true,
        postId: 'post-' + Date.now().toString(),
        channelId,
        text: cleanText,
        webPostUrl
      };
    } catch (err) {
      return {
        ok: false,
        postId: '',
        channelId,
        text: cleanText,
        webPostUrl,
        code: 'POST_NOT_AVAILABLE',
        error: String((err as Error)?.message || err)
      };
    }
  }
}
