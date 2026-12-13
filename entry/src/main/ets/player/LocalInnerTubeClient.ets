import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { buffer } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HomeCard, HomeSnapshot } from '../feed/HomeSnapshot';
import { BrowseLink, BrowseSnapshot } from '../feed/NativeBrowseData';
import { RelatedVideo, WatchDetails, WebComment } from './WatchDetails';
import { QtubeQidService } from '../qid/QtubeQidService';
import type {
  BridgeCommentPostResult,
  BridgeCommentsPageResult,
  BridgeRatingResult,
  BridgeRepliesPageResult,
  BridgeShortsPageResult,
  BridgeSubscribeResult,
  BridgeWatchDetailsResult
} from './RemoteBridgeClient';

type JsonObj = Record<string, Object | null | undefined>;

const TAG = 'QtubeLocalApi';
const YT_ORIGIN = 'https://www.youtube.com';
const WEB_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
const WEB_CLIENT_VERSION = '2.20260401.00.00';
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const CONTINUATION_TTL_MS = 15 * 60 * 1000;
const COMMENT_META_TTL_MS = 30 * 60 * 1000;
const MAX_CONTINUATION_ENTRIES = 24;
const MAX_COMMENT_META_ENTRIES = 300;
const MAX_SHORTS_SEEN = 400;

interface TimedToken {
  token: string;
  at: number;
  page?: number;
  mode?: string;
  channelTitle?: string;
  channelAvatar?: string;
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

interface CommentEntityData {
  commentId: string;
  author: string;
  avatar: string;
  message: string;
  date: string;
  likes: string;
  likeAction: string;
  unlikeAction: string;
  dislikeAction: string;
  undislikeAction: string;
  replyParams: string;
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
  const low = (label || '').trim().toLowerCase();
  if (!low) return true;
  return low === 'custom feed' || low === 'custom feeds' || low === 'new to you' ||
    low.includes('custom feed') || low.includes('自定义推荐') || low.includes('自定义信息流') ||
    low.includes('自定义动态') || low === '为你推荐' || low === '新发现';
}

function isAllChipLabel(label: string): boolean {
  const low = (label || '').trim().toLowerCase();
  return low === 'all' || low === '全部' || low === 'すべて' || low === '전체' || low === 'todos' || low === 'tous';
}

function isSignedInCookie(cookie: string): boolean {
  return /(?:^|;\s*)(?:SAPISID|__Secure-3PAPISID|SID)=/.test(cookie || '');
}

function extractCookieValue(cookie: string, name: string): string {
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
  const sapisid = extractCookieValue(cookieHeader, 'SAPISID');
  const p1 = extractCookieValue(cookieHeader, '__Secure-1PAPISID');
  const p3 = extractCookieValue(cookieHeader, '__Secure-3PAPISID');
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

function quickCookieSignature(cookie: string): string {
  const sid = extractCookieValue(cookie, 'SAPISID') || extractCookieValue(cookie, '__Secure-3PAPISID') || extractCookieValue(cookie, 'SID');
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

function extractRawVideoCard(rawNode: Object | null | undefined, forceShorts: boolean): HomeCard | undefined {
  const o = asObj(rawNode);
  if (!o) return undefined;

  // Unwrap richItemRenderer
  const richItem = asObj(o['richItemRenderer']);
  if (richItem) {
    return extractRawVideoCard(richItem['content'], forceShorts);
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
    return {
      id,
      title,
      author,
      avatar,
      stats,
      image,
      duration: isLive ? 'LIVE' : (shorts ? 'Shorts' : duration),
      shorts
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
    const ovMeta = asObj(shortsVm['overlayMetadata']);
    const title = textOf(ovMeta?.['primaryText']) || asStr(shortsVm['accessibilityText']) || 'Shorts';
    const stats = textOf(ovMeta?.['secondaryText']);
    const image = bestThumb(shortsVm['thumbnail'] ?? shortsVm['thumbnailViewModel']) || fallbackThumb(id, true);
    return {
      id,
      title,
      author: '',
      avatar: '',
      stats,
      image,
      duration: 'Shorts',
      shorts: true
    };
  }

  const reelItem = asObj(o['reelItemRenderer']);
  if (reelItem) {
    const id = asStr(reelItem['videoId']) || asStr(asObj(asObj(reelItem['navigationEndpoint'])?.['reelWatchEndpoint'])?.['videoId']);
    if (!VIDEO_ID_RE.test(id)) return undefined;
    const title = textOf(reelItem['headline']) || textOf(reelItem['title']) || 'Shorts';
    const stats = textOf(reelItem['viewCountText']);
    const image = bestThumb(reelItem['thumbnail']) || fallbackThumb(id, true);
    return {
      id,
      title,
      author: '',
      avatar: '',
      stats,
      image,
      duration: 'Shorts',
      shorts: true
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
    return {
      id,
      title,
      author,
      avatar,
      stats,
      image,
      duration: isLive ? 'LIVE' : (shorts ? 'Shorts' : duration),
      shorts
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
      shortsSeen: options.shortsSeen
    });
    return;
  }

  // Try direct card extraction
  const card = extractRawVideoCard(o, options.forceShorts);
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
  const cr = asObj(o['channelRenderer']);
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
  const pr = asObj(o['playlistRenderer']) ?? asObj(o['gridPlaylistRenderer']);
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
        links.push({ title, path: p, avatar: img });
        out.push({
          id: p,
          title,
          author: '',
          avatar: '',
          stats: countText,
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
  private static visitorData: string = '';
  private static homeChips: Map<string, HomeChipMeta[]> = new Map();
  private static homeContinuations: Map<string, TimedToken> = new Map();
  private static shortsContinuations: Map<string, TimedToken> = new Map();
  private static shortsPool: HomeCard[] = [];
  private static recentShortsIds: Set<string> = new Set();
  private static searchContinuations: Map<string, TimedToken> = new Map();
  private static browseContinuations: Map<string, TimedToken> = new Map();
  private static commentActionCache: Map<string, CommentActionMeta> = new Map();
  private static videoCommentParams: Map<string, CommentParamsMeta> = new Map();

  static clearCaches(): void {
    LocalInnerTubeClient.visitorData = '';
    LocalInnerTubeClient.homeChips.clear();
    LocalInnerTubeClient.homeContinuations.clear();
    LocalInnerTubeClient.shortsContinuations.clear();
    LocalInnerTubeClient.shortsPool = [];
    LocalInnerTubeClient.recentShortsIds.clear();
    LocalInnerTubeClient.searchContinuations.clear();
    LocalInnerTubeClient.browseContinuations.clear();
    LocalInnerTubeClient.commentActionCache.clear();
    LocalInnerTubeClient.videoCommentParams.clear();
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
    timeoutMs: number = 14000
  ): Promise<JsonObj> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const clientObj: Record<string, Object> = {};
    clientObj['clientName'] = 'WEB';
    clientObj['clientVersion'] = WEB_CLIENT_VERSION;
    clientObj['hl'] = hl || 'en';
    clientObj['gl'] = gl || 'US';
    clientObj['utcOffsetMinutes'] = -new Date().getTimezoneOffset();
    if (LocalInnerTubeClient.visitorData) {
      clientObj['visitorData'] = LocalInnerTubeClient.visitorData;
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
    if (LocalInnerTubeClient.visitorData) {
      headers['X-Goog-Visitor-Id'] = LocalInnerTubeClient.visitorData;
    }
    if (cookie) {
      headers['Cookie'] = cookie;
      headers['X-Goog-AuthUser'] = '0';
      const auth = await buildYouTubeSapisidAuthHeader(cookie, YT_ORIGIN);
      if (auth) {
        headers['Authorization'] = auth;
      }
    }

    const client = http.createHttp();
    try {
      const resp = await client.request(YT_ORIGIN + '/youtubei/v1/' + endpoint + '?prettyPrint=false', {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: Math.min(8000, timeoutMs),
        readTimeout: timeoutMs
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300 || typeof resp.result !== 'string') {
        throw new Error('InnerTube ' + endpoint + ' HTTP ' + resp.responseCode.toString());
      }
      const parsed = JSON.parse(resp.result) as JsonObj;
      const vd = asStr(dig(parsed, ['responseContext', 'visitorData']));
      if (vd) {
        LocalInnerTubeClient.visitorData = vd;
      }
      return parsed;
    } finally {
      client.destroy();
    }
  }

  static async fetchHomeFeed(
    hl: string,
    gl: string,
    chip: string = '',
    refresh: boolean = false,
    more: boolean = false
  ): Promise<HomeSnapshot> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const localeKey = hl + '|' + gl;
    const cleanChip = (chip || '').trim();
    const cacheKey = localeKey + '|' + cleanChip;
    const saved = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.homeContinuations, cacheKey);
    const prevPage = saved?.page ?? 1;

    let body: Record<string, Object> = {};
    let usedRefreshContinuation = false;
    let nextPageNum = 1;
    if (more) {
      if (!saved || !saved.token) {
        return { cards: [], labels: [], officialChannel: false, hasMore: false };
      }
      body['continuation'] = saved.token;
      nextPageNum = prevPage + 1;
    } else if (refresh && saved && saved.token && prevPage < 8) {
      // Just like Cloud Bridge: YouTube's FEwhat_to_watch repeats the same top cards on immediate
      // re-fetch, so pull-to-refresh advances the saved continuation to deliver genuinely fresh videos.
      body['continuation'] = saved.token;
      usedRefreshContinuation = true;
      nextPageNum = prevPage + 1;
    } else if (cleanChip && !isAllChipLabel(cleanChip)) {
      let chipList = LocalInnerTubeClient.homeChips.get(localeKey) ?? [];
      if (chipList.length === 0) {
        // Seed chip tokens from base home first
        await LocalInnerTubeClient.fetchHomeFeed(hl, gl, '', false, false);
        chipList = LocalInnerTubeClient.homeChips.get(localeKey) ?? [];
      }
      const target = chipList.find(c => c.label.toLowerCase() === cleanChip.toLowerCase());
      if (target && target.token) {
        body['continuation'] = target.token;
      } else {
        body['browseId'] = 'FEwhat_to_watch';
      }
    } else {
      body['browseId'] = 'FEwhat_to_watch';
    }

    let data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
    const cards: HomeCard[] = [];
    const seen = new Set<string>();
    const continuations: string[] = [];
    const harvestedShorts: HomeCard[] = [];
    const harvestedSeen = new Set<string>(LocalInnerTubeClient.shortsPool.map(c => c.id));

    collectRawVideoCards(data, seen, cards, {
      forceShorts: false,
      skipShortsShelves: true,
      onlyShorts: false,
      limit: 48,
      continuations,
      shortsCollector: harvestedShorts,
      shortsSeen: harvestedSeen
    });

    // If pull-to-refresh continuation expired/returned empty, fall back to a fresh root browse
    if (usedRefreshContinuation && cards.length === 0) {
      LocalInnerTubeClient.homeContinuations.delete(cacheKey);
      nextPageNum = 1;
      const freshBody: Record<string, Object> = {};
      if (cleanChip && !isAllChipLabel(cleanChip)) {
        const chipList = LocalInnerTubeClient.homeChips.get(localeKey) ?? [];
        const target = chipList.find(c => c.label.toLowerCase() === cleanChip.toLowerCase());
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
        limit: 48,
        continuations,
        shortsCollector: harvestedShorts,
        shortsSeen: harvestedSeen
      });
    }

    // Auto-chain one continuation on initial/refresh load if the first fold is small (< 20 cards)
    if (!more && cards.length > 0 && cards.length < 20 && continuations.length > 0) {
      try {
        const chainBody: Record<string, Object> = {};
        chainBody['continuation'] = continuations[0];
        const chainData = await LocalInnerTubeClient.postInnerTube('browse', chainBody, hl, gl, 10000);
        const nextConts: string[] = [];
        collectRawVideoCards(chainData, seen, cards, {
          forceShorts: false,
          skipShortsShelves: true,
          onlyShorts: false,
          limit: 48,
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

    let officialChannel = false;
    if (!more && (!cleanChip || isAllChipLabel(cleanChip)) && cards.length === 0) {
      // Guest / watch-history-off sessions return empty FEwhat_to_watch; fall back directly
      // to official YouTube channel (70+ videos) without mounting a background WebView.
      try {
        const fbBody: Record<string, Object> = {};
        fbBody['browseId'] = 'UCBR8-60-B28hp2BmDPdntcQ';
        const fbData = await LocalInnerTubeClient.postInnerTube('browse', fbBody, hl, gl, 12000);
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
      if (harvestedShorts.length > 0) {
        LocalInnerTubeClient.shortsPool = harvestedShorts.concat(LocalInnerTubeClient.shortsPool).slice(0, 80);
      }
    }

    if (!more && !usedRefreshContinuation && (!cleanChip || isAllChipLabel(cleanChip))) {
      const chips: HomeChipMeta[] = [];
      collectHomeChips(data, chips, new Set<string>());
      if (chips.length > 0) {
        LocalInnerTubeClient.homeChips.set(localeKey, chips);
      }
    }

    if (continuations.length > 0) {
      const nextTok: TimedToken = { token: continuations[0], at: Date.now(), page: nextPageNum };
      LocalInnerTubeClient.putBounded<TimedToken>(
        LocalInnerTubeClient.homeContinuations,
        cacheKey,
        nextTok,
        MAX_CONTINUATION_ENTRIES
      );
    } else {
      LocalInnerTubeClient.homeContinuations.delete(cacheKey);
    }

    const labels = (LocalInnerTubeClient.homeChips.get(localeKey) ?? []).map(c => c.label);
    hilog.warn(0, TAG, 'Local home chip=%{public}s refresh=%{public}s more=%{public}s cont=%{public}s cards=%{public}d chips=%{public}d signedIn=%{public}s',
      cleanChip || 'all', refresh ? '1' : '0', more ? '1' : '0', usedRefreshContinuation ? '1' : '0',
      cards.length, labels.length, isSignedInCookie(cookie) ? '1' : '0');

    return {
      cards,
      labels,
      officialChannel,
      hasMore: continuations.length > 0
    };
  }

  static async fetchShortsFeedPage(
    hl: string,
    gl: string,
    refresh: boolean = false,
    more: boolean = false
  ): Promise<BridgeShortsPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const key = hl + '|' + gl;
    if (refresh) {
      LocalInnerTubeClient.shortsContinuations.delete(key);
      LocalInnerTubeClient.shortsPool = [];
    }

    const collected: HomeCard[] = [];
    const seen = new Set<string>();
    const addFresh = (items: HomeCard[]): void => {
      for (let i = 0; i < items.length; i++) {
        const c = items[i];
        if (!c.id || seen.has(c.id)) continue;
        if ((more || refresh) && LocalInnerTubeClient.recentShortsIds.has(c.id)) continue;
        seen.add(c.id);
        collected.push(c);
      }
    };

    if (!refresh && !more && LocalInnerTubeClient.shortsPool.length >= 12) {
      addFresh(LocalInnerTubeClient.shortsPool);
    }

    let nextCont = LocalInnerTubeClient.getFreshToken(LocalInnerTubeClient.shortsContinuations, key)?.token || '';
    const maxRounds = more ? 3 : 2;
    for (let round = 0; round < maxRounds && collected.length < 18; round++) {
      const body: Record<string, Object> = {};
      if (nextCont) {
        body['continuation'] = nextCont;
      } else {
        body['browseId'] = 'FEwhat_to_watch';
      }
      try {
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 12000);
        const batch: HomeCard[] = [];
        const batchSeen = new Set<string>();
        const conts: string[] = [];
        collectRawVideoCards(data, batchSeen, batch, {
          forceShorts: false,
          skipShortsShelves: false,
          onlyShorts: true,
          limit: 40,
          continuations: conts
        });
        addFresh(batch);
        nextCont = conts.length > 0 ? conts[0] : '';
        if (!nextCont) break;
      } catch (_) {
        break;
      }
    }

    // Fallback via search('#shorts') if Home returned very few Shorts shelves (e.g. cold guest session)
    if (collected.length < 8) {
      try {
        const searchBody: Record<string, Object> = {};
        searchBody['query'] = '#shorts';
        const sData = await LocalInnerTubeClient.postInnerTube('search', searchBody, hl, gl, 12000);
        const sBatch: HomeCard[] = [];
        const sSeen = new Set<string>();
        collectRawVideoCards(sData, sSeen, sBatch, {
          forceShorts: false,
          skipShortsShelves: false,
          onlyShorts: true,
          limit: 30,
          continuations: []
        });
        addFresh(sBatch);
      } catch (_) {}
    }

    if (nextCont) {
      const nextTok: TimedToken = { token: nextCont, at: Date.now() };
      LocalInnerTubeClient.putBounded<TimedToken>(
        LocalInnerTubeClient.shortsContinuations,
        key,
        nextTok,
        MAX_CONTINUATION_ENTRIES
      );
    }

    for (let i = 0; i < collected.length; i++) {
      LocalInnerTubeClient.recentShortsIds.add(collected[i].id);
    }
    if (LocalInnerTubeClient.recentShortsIds.size > MAX_SHORTS_SEEN) {
      const arr = Array.from(LocalInnerTubeClient.recentShortsIds);
      LocalInnerTubeClient.recentShortsIds = new Set(arr.slice(arr.length - 200));
    }
    if (!more && collected.length > 0) {
      LocalInnerTubeClient.shortsPool = collected.slice(0, 60);
    }

    hilog.info(0, TAG, 'Local shorts more=%{public}s count=%{public}d hasMore=%{public}s',
      more ? '1' : '0', collected.length, nextCont ? '1' : '0');
    return {
      cards: collected,
      hasMore: Boolean(nextCont) || collected.length > 0,
      personalized: isSignedInCookie(cookie)
    };
  }

  static async fetchSearchSuggestions(query: string, hl: string, gl: string): Promise<string[]> {
    const q = (query || '').trim();
    if (!q) return [];
    const client = http.createHttp();
    try {
      const url = 'https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=' +
        encodeURIComponent(hl || 'en') + '&gl=' + encodeURIComponent(gl || 'US') +
        '&q=' + encodeURIComponent(q);
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 4000,
        readTimeout: 5000
      });
      if (resp.responseCode !== 200 || typeof resp.result !== 'string') return [];
      const parsed = JSON.parse(resp.result) as Object[];
      const raw = asArr(parsed[1]);
      const out: string[] = [];
      for (let i = 0; i < raw.length; i++) {
        const w = asStr(raw[i]).trim();
        if (w && !out.includes(w)) out.push(w);
      }
      return out.slice(0, 10);
    } catch (_) {
      return [];
    } finally {
      client.destroy();
    }
  }

  static async fetchSearch(query: string, sp: string, hl: string, gl: string, more: boolean = false): Promise<BrowseSnapshot> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const signedIn = isSignedInCookie(cookie);
    const q = (query || '').trim();
    if (!q) {
      return { title: '', subtitle: '', description: '', avatar: '', signedIn, ready: true, cards: [], links: [], hasMore: false };
    }
    const cacheKey = hl + '|' + gl + '|' + q + '|' + sp;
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

    return {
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
  }

  private static async resolveChannelBrowseId(basePath: string, hl: string, gl: string): Promise<string> {
    const direct = /^\/channel\/(UC[A-Za-z0-9_-]+)/.exec(basePath);
    if (direct && direct[1]) {
      return direct[1];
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
    const signedIn = isSignedInCookie(cookie);
    const isZh = (hl || '').toLowerCase().startsWith('zh');
    let cleanPath = (browsePath || '').trim();
    if (cleanPath === '/feed/watch_later') cleanPath = '/playlist?list=WL';
    else if (cleanPath === '/feed/liked_videos') cleanPath = '/playlist?list=LL';

    const cacheKey = hl + '|' + gl + '|' + cleanPath;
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
      title = isZh ? '订阅内容' : 'Subscriptions';
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEsubscriptions';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawVideoCards(data, seen, cards, { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 48, continuations: conts });
      }
    } else if (cleanPath === '/feed/channels') {
      title = isZh ? '全部频道' : 'All Channels';
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEchannels';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawChannels(data, seen, cards, links, 200);
        subtitle = isZh ? ('已订阅 ' + cards.length.toString() + ' 个频道') : (cards.length.toString() + ' subscribed channels');
      }
    } else if (cleanPath === '/feed/history') {
      title = isZh ? '历史记录' : 'History';
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FEhistory';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawVideoCards(data, seen, cards, { forceShorts: false, skipShortsShelves: false, onlyShorts: false, limit: 48, continuations: conts });
      }
    } else if (cleanPath === '/feed/playlists') {
      title = isZh ? '播放列表' : 'Playlists';
      if (signedIn) {
        const body: Record<string, Object> = {};
        body['browseId'] = 'FElibrary';
        const data = await LocalInnerTubeClient.postInnerTube('browse', body, hl, gl, 14000);
        collectRawPlaylists(data, seen, cards, links, 60);
      }
    } else if (cleanPath === '/feed/you' || cleanPath === '/feed/library') {
      title = isZh ? '我的' : 'You';
      if (signedIn) {
        let ownChannelPath = '';
        try {
          const accData = await LocalInnerTubeClient.postInnerTube('account/account_menu', {}, hl, gl, 10000);
          const actions = asArr(accData['actions']);
          for (let i = 0; i < actions.length; i++) {
            const popup = asObj(asObj(asObj(actions[i])?.['openPopupAction'])?.['popup']);
            const multi = asObj(popup?.['multiPageMenuRenderer']);
            const hdr = asObj(asObj(multi?.['header'])?.['activeAccountHeaderRenderer']);
            if (hdr) {
              const name = textOf(hdr['accountName']);
              const handle = textOf(hdr['channelHandle']);
              const photo = bestThumb(hdr['accountPhoto']);
              if (name) title = name;
              if (handle && handle !== 'N/A') {
                subtitle = handle;
                ownChannelPath = handle.startsWith('@') ? ('/' + handle) : ('/@' + handle);
              }
              if (photo) avatar = photo;
              break;
            }
          }
        } catch (_) {}
        if (ownChannelPath) {
          links.push({ title: title || ownChannelPath, path: ownChannelPath, avatar });
        }
        links.push({ title: '观看历史', path: '/feed/history', avatar: '' });
        links.push({ title: '稍后观看', path: '/playlist?list=WL', avatar: '' });
        links.push({ title: '赞过的视频', path: '/playlist?list=LL', avatar: '' });
        try {
          const libBody: Record<string, Object> = {};
          libBody['browseId'] = 'FElibrary';
          const libData = await LocalInnerTubeClient.postInnerTube('browse', libBody, hl, gl, 12000);
          const plCards: HomeCard[] = [];
          const plLinks: BrowseLink[] = [];
          collectRawPlaylists(libData, new Set<string>(['/playlist?list=WL', '/playlist?list=LL']), plCards, plLinks, 20);
          for (let i = 0; i < plLinks.length; i++) {
            links.push(plLinks[i]);
          }
        } catch (_) {}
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
        const baseBody: Record<string, Object> = {};
        baseBody['browseId'] = browseId;
        const baseData = await LocalInnerTubeClient.postInnerTube('browse', baseBody, hl, gl, 14000);
        const hdr = extractRawChannelHeader(baseData, basePath);
        title = hdr.title;
        subtitle = hdr.subtitle;
        description = hdr.description;
        avatar = hdr.avatar;

        const tabSpecs = extractRawChannelTabs(baseData);
        const tabBase = basePath || ('/channel/' + browseId);
        const videosSpec = tabSpecs.find(t => t.key === 'videos');
        const shortsSpec = tabSpecs.find(t => t.key === 'shorts');
        const streamsSpec = tabSpecs.find(t => t.key === 'streams');
        const playlistsSpec = tabSpecs.find(t => t.key === 'playlists');
        const homeSpec = tabSpecs.find(t => t.key === 'featured');

        const videosTabPath = requestedTab === 'videos' ? (tabBase + '/videos') : tabBase;
        if (videosSpec) {
          tabs.push({ title: isZh ? '视频' : 'Videos', path: videosTabPath, avatar: '', selected: requestedTab === 'default' || requestedTab === 'videos' });
        }
        if (shortsSpec) {
          tabs.push({ title: 'Shorts', path: tabBase + '/shorts', avatar: '', selected: requestedTab === 'shorts' });
        }
        if (streamsSpec) {
          tabs.push({ title: isZh ? '直播' : 'Live', path: tabBase + '/streams', avatar: '', selected: requestedTab === 'streams' || requestedTab === 'live' });
        }
        if (playlistsSpec) {
          tabs.push({ title: isZh ? '播放列表' : 'Playlists', path: tabBase + '/playlists', avatar: '', selected: requestedTab === 'playlists' });
        }
        if (homeSpec || tabs.length === 0) {
          tabs.push({ title: isZh ? '首页' : 'Home', path: tabBase + '/featured', avatar: '', selected: requestedTab === 'featured' });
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

        let tabData = baseData;
        if (targetSpec && targetSpec.params && !targetSpec.selected) {
          const tabBody: Record<string, Object> = {};
          tabBody['browseId'] = browseId;
          tabBody['params'] = targetSpec.params;
          try {
            tabData = await LocalInnerTubeClient.postInnerTube('browse', tabBody, hl, gl, 14000);
          } catch (_) {
            tabData = baseData;
          }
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

        // Fallback to featured/home if Videos tab yielded 0 items
        if (cards.length === 0 && tabData !== baseData) {
          collectRawVideoCards(baseData, seen, cards, {
            forceShorts: false,
            skipShortsShelves: false,
            onlyShorts: false,
            limit: 48,
            continuations: conts
          });
          activeMode = 'videos';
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

  private static parseCommentsResponse(videoId: string, data: JsonObj, signedIn: boolean): ParsedCommentsOut {
    const entityMap = new Map<string, CommentEntityData>();
    const toolbarStateMap = new Map<string, string>();
    const mutations = asArr(asObj(asObj(data['frameworkUpdates'])?.['entityBatchUpdate'])?.['mutations']);
    for (let i = 0; i < mutations.length; i++) {
      const m = asObj(mutations[i]);
      const p = asObj(m?.['payload']);
      if (!p) continue;
      const cp = asObj(p['commentEntityPayload']);
      if (cp) {
        const props = asObj(cp['properties']);
        const cid = asStr(props?.['commentId']);
        if (cid) {
          const auth = asObj(cp['author']);
          const tb = asObj(cp['toolbar']);
          const key = asStr(cp['key']) || cid;
          const entry: CommentEntityData = {
            commentId: cid,
            author: asStr(auth?.['displayName']) || asStr(auth?.['handle']),
            avatar: normalizeUrl(asStr(auth?.['avatarThumbnailUrl'])),
            message: asStr(asObj(props?.['content'])?.['content']),
            date: asStr(props?.['publishedTime']),
            likes: asStr(tb?.['likeCountNotliked']) || asStr(tb?.['likeCountA11y']),
            likeAction: asStr(dig(cp, ['toolbar', 'likeActiveCommand', 'performCommentActionEndpoint', 'action'])),
            unlikeAction: asStr(dig(cp, ['toolbar', 'likeInactiveCommand', 'performCommentActionEndpoint', 'action'])),
            dislikeAction: asStr(dig(cp, ['toolbar', 'dislikeActiveCommand', 'performCommentActionEndpoint', 'action'])),
            undislikeAction: asStr(dig(cp, ['toolbar', 'dislikeInactiveCommand', 'performCommentActionEndpoint', 'action'])),
            replyParams: asStr(dig(cp, ['toolbar', 'replyCommand', 'createCommentReplyDialogEndpoint', 'dialog', 'commentReplyDialogRenderer', 'replyButton', 'buttonRenderer', 'serviceEndpoint', 'createCommentReplyEndpoint', 'createReplyParams']))
          };
          entityMap.set(key, entry);
          entityMap.set(cid, entry);
        }
      }
      const ts = asObj(p['engagementToolbarStateEntityPayload']);
      if (ts) {
        const tKey = asStr(ts['key']);
        if (tKey) {
          toolbarStateMap.set(tKey, asStr(ts['likeState']));
        }
      }
    }

    const comments: WebComment[] = [];
    const seen = new Set<string>();
    let commentCount = '';
    let nextContinuation = '';
    let canComment = signedIn;

    const endpoints = asArr(data['onResponseReceivedEndpoints']);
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
          commentCount = textOf(hdr['countText']) || textOf(hdr['commentsCount']) || commentCount;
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
        const vm = asObj(asObj(thread?.['commentViewModel'])?.['commentViewModel']) ?? asObj(item['commentViewModel']);
        if (vm) {
          const cid = asStr(vm['commentId']);
          const entKey = asStr(vm['commentKey']);
          const ent = entityMap.get(entKey) ?? entityMap.get(cid);
          const id = ent?.commentId || cid;
          if (!id || seen.has(id)) continue;
          seen.add(id);

          const repRenderer = asObj(asObj(thread?.['replies'])?.['commentRepliesRenderer']);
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

          const stateKey = asStr(vm['toolbarStateKey']);
          const likeState = toolbarStateMap.get(stateKey) || '';

          if (ent || repTok) {
            const actionEntry: CommentActionMeta = {
              likeAction: ent?.likeAction || '',
              unlikeAction: ent?.unlikeAction || '',
              dislikeAction: ent?.dislikeAction || '',
              undislikeAction: ent?.undislikeAction || '',
              replyParams: ent?.replyParams || '',
              repliesContinuation: repTok,
              at: Date.now()
            };
            LocalInnerTubeClient.putBounded<CommentActionMeta>(
              LocalInnerTubeClient.commentActionCache,
              videoId + ':' + id,
              actionEntry,
              MAX_COMMENT_META_ENTRIES
            );
          }

          comments.push({
            id,
            author: ent?.author || '',
            avatar: ent?.avatar || '',
            message: ent?.message || '',
            date: ent?.date || '',
            likes: ent?.likes || '',
            liked: likeState === 'TOOLBAR_LIKE_STATE_INDIFFERENT' ? false : likeState === 'TOOLBAR_LIKE_STATE_LIKED',
            disliked: likeState === 'TOOLBAR_LIKE_STATE_DISLIKED',
            repliesLabel: repLabel
          });
        }
      }
    }

    return {
      comments,
      commentCount,
      continuation: nextContinuation,
      hasMore: Boolean(nextContinuation),
      canComment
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
    const signedIn = isSignedInCookie(cookie);
    const body: Record<string, Object> = {};
    body['videoId'] = videoId;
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

    // Related videos
    const relatedCards: HomeCard[] = [];
    const relSeen = new Set<string>([videoId]);
    collectRawVideoCards(twoCol?.['secondaryResults'], relSeen, relatedCards, {
      forceShorts: false,
      skipShortsShelves: false,
      onlyShorts: false,
      limit: 24,
      continuations: []
    });
    const related: RelatedVideo[] = relatedCards;

    // Initial comments page
    let comments: WebComment[] = [];
    let commentCount = '';
    let commentsContinuation = '';
    let commentsHasMore = false;
    let canComment = signedIn;
    const commentTok = LocalInnerTubeClient.extractCommentSectionToken(data);
    if (commentTok) {
      try {
        const cBody: Record<string, Object> = {};
        cBody['continuation'] = commentTok;
        const cData = await LocalInnerTubeClient.postInnerTube('next', cBody, hl, gl, 10000);
        const parsed = LocalInnerTubeClient.parseCommentsResponse(videoId, cData, signedIn);
        comments = parsed.comments;
        commentCount = parsed.commentCount;
        commentsContinuation = parsed.continuation;
        commentsHasMore = parsed.hasMore;
        canComment = parsed.canComment;
      } catch (_) {}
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

    return {
      details,
      channelId,
      commentsContinuation,
      commentsHasMore,
      canComment,
      signedIn
    };
  }

  static async fetchCommentsPage(videoId: string, continuation: string, hl: string, gl: string): Promise<BridgeCommentsPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const signedIn = isSignedInCookie(cookie);
    let tok = (continuation || '').trim();
    if (!tok) {
      const initBody: Record<string, Object> = {};
      initBody['videoId'] = videoId;
      const initData = await LocalInnerTubeClient.postInnerTube('next', initBody, hl, gl, 12000);
      tok = LocalInnerTubeClient.extractCommentSectionToken(initData);
    }
    if (!tok) {
      return { comments: [], commentCount: '', continuation: '', hasMore: false, canComment: signedIn };
    }
    const body: Record<string, Object> = {};
    body['continuation'] = tok;
    const data = await LocalInnerTubeClient.postInnerTube('next', body, hl, gl, 12000);
    return LocalInnerTubeClient.parseCommentsResponse(videoId, data, signedIn);
  }

  static async fetchRepliesPage(videoId: string, commentId: string, continuation: string, hl: string, gl: string): Promise<BridgeRepliesPageResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    const signedIn = isSignedInCookie(cookie);
    let tok = (continuation || '').trim();
    if (!tok && commentId) {
      const cached = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
      if (cached && Date.now() - cached.at < COMMENT_META_TTL_MS) {
        tok = cached.repliesContinuation;
      }
    }
    if (!tok) {
      return { replies: [], continuation: '', hasMore: false };
    }
    const body: Record<string, Object> = {};
    body['continuation'] = tok;
    const data = await LocalInnerTubeClient.postInnerTube('next', body, hl, gl, 12000);
    const parsed = LocalInnerTubeClient.parseCommentsResponse(videoId, data, signedIn);
    return {
      replies: parsed.comments,
      continuation: parsed.continuation,
      hasMore: parsed.hasMore
    };
  }

  static async interactRating(videoId: string, action: string): Promise<BridgeRatingResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const endpoint = action === 'like' ? 'like/like' : (action === 'dislike' ? 'like/dislike' : 'like/removelike');
    const target: Record<string, Object> = {};
    target['videoId'] = videoId;
    const body: Record<string, Object> = {};
    body['target'] = target;
    await LocalInnerTubeClient.postInnerTube(endpoint, body, 'en', 'US', 10000);
    return {
      ok: true,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }

  static async interactSubscribe(
    channelId: string,
    videoId: string,
    channelPath: string,
    subscribe: boolean
  ): Promise<BridgeSubscribeResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let cid = (channelId || '').trim();
    if (!cid && channelPath) {
      cid = await LocalInnerTubeClient.resolveChannelBrowseId(channelPath, 'en', 'US');
    }
    if (!cid && VIDEO_ID_RE.test(videoId || '')) {
      const w = await LocalInnerTubeClient.fetchWatchDetailsExtended(videoId, 'en', 'US');
      cid = w.channelId;
    }
    if (!cid) {
      throw new Error('Channel ID not found');
    }
    const body: Record<string, Object> = {};
    body['channelIds'] = [cid];
    await LocalInnerTubeClient.postInnerTube(subscribe ? 'subscription/subscribe' : 'subscription/unsubscribe', body, 'en', 'US', 10000);
    return {
      ok: true,
      subscribed: subscribe,
      channelId: cid
    };
  }

  static async interactComment(videoId: string, text: string): Promise<BridgeCommentPostResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInCookie(cookie)) {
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
    body['commentText'] = text.trim();
    await LocalInnerTubeClient.postInnerTube('comment/create_comment', body, 'en', 'US', 12000);
    return {
      ok: true,
      comment: {
        id: 'local-' + Date.now().toString(),
        author: 'You',
        avatar: '',
        message: text.trim(),
        date: '刚刚',
        likes: '',
        liked: false,
        disliked: false,
        repliesLabel: ''
      }
    };
  }

  static async interactCommentReply(videoId: string, commentId: string, text: string): Promise<BridgeCommentPostResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    if (!meta || !meta.replyParams) {
      throw new Error('Reply action unavailable');
    }
    const body: Record<string, Object> = {};
    body['createReplyParams'] = meta.replyParams;
    body['commentText'] = text.trim();
    await LocalInnerTubeClient.postInnerTube('comment/create_comment_reply', body, 'en', 'US', 12000);
    return {
      ok: true,
      comment: {
        id: 'local-reply-' + Date.now().toString(),
        author: 'You',
        avatar: '',
        message: text.trim(),
        date: '刚刚',
        likes: '',
        liked: false,
        disliked: false,
        repliesLabel: ''
      }
    };
  }

  static async interactCommentAction(videoId: string, commentId: string, action: string): Promise<BridgeRatingResult> {
    const cookie = LocalInnerTubeClient.syncCookieScope();
    if (!isSignedInCookie(cookie)) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const meta = LocalInnerTubeClient.commentActionCache.get(videoId + ':' + commentId);
    if (!meta) {
      return { ok: false, liked: false, disliked: false };
    }
    const actionTok = action === 'like' ? meta.likeAction :
      action === 'unlike' ? meta.unlikeAction :
      action === 'dislike' ? meta.dislikeAction :
      action === 'undislike' ? meta.undislikeAction : '';
    if (!actionTok) {
      return { ok: false, liked: false, disliked: false };
    }
    const body: Record<string, Object> = {};
    body['actions'] = [actionTok];
    await LocalInnerTubeClient.postInnerTube('comment/perform_comment_action', body, 'en', 'US', 10000);
    return {
      ok: true,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }
}
