import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import { Innertube, Log } from 'youtubei.js';
import { atomicWriteFileSync } from './atomicFile.mjs';
import {
  warmMediaHead,
  sweepExpiredHeadCache,
  getMemoryBudgetProfile,
  isMemoryPressureHigh,
  trimHeadCacheForPressure
} from './mediaProxy.mjs';
import { FastTvSolver, buildFullSapisidAuth, WEB_UA, WEB_CLIENT_VERSION } from './fastTvSolver.mjs';
import {
  extractCaptionCatalogFromPlayerJson,
  fetchCaptionCatalogFromYouTube,
  fetchCaptionCuesFromTrack,
  translateTextViaGoogle,
  translateTextViaBing,
  sweepExpiredTranslateCache,
} from './captions.mjs';
import {
  collectCustomEmojisFromHeader,
  extractCommentRunsFromContent,
} from './commentEmojis.mjs';
import {
  parseRelativeAgeMinutes,
  sortCardsChronologically,
} from './feedSort.mjs';
export { parseRelativeAgeMinutes, sortCardsChronologically };

Log.setLevel(Log.Level.NONE);

const execFileAsync = promisify(execFile);

const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const FEED_CACHE_TTL_MS = 90_000;
const STREAM_CACHE_TTL_MS = 25 * 60_000;
const LIVE_STREAM_CACHE_TTL_MS = 2 * 60_000;
const WATCH_CACHE_TTL_MS = 5 * 60_000;
const COMMENTS_CACHE_TTL_MS = 3 * 60_000;
const CAPTION_CATALOG_TTL_MS = 15 * 60_000;
const CAPTION_CUES_TTL_MS = 20 * 60_000;
const MEM_BUDGET = getMemoryBudgetProfile();
const MAX_CAPTION_CATALOG_ENTRIES = MEM_BUDGET.maxCaptionCatalogEntries;
const MAX_CAPTION_CUES_ENTRIES = MEM_BUDGET.maxCaptionCuesEntries;
const MAX_COMMENTS_CACHE_ENTRIES = MEM_BUDGET.maxCommentsCacheEntries;
const COMMENTS_SECTION_PANEL_ID = 'engagement-panel-comments-section';

export function buildInitialCommentsContinuationToken(videoId) {
  const id = String(videoId || '').trim();
  if (!VIDEO_ID_RE.test(id)) return '';
  const idBuf = Buffer.from(id, 'ascii');
  const panelBuf = Buffer.from(COMMENTS_SECTION_PANEL_ID, 'ascii');
  const payload = Buffer.concat([
    Buffer.from([0x12, 0x0d, 0x12, 0x0b]),
    idBuf,
    Buffer.from([0x18, 0x06, 0x32, 0x38, 0x22, 0x11, 0x22, 0x0b]),
    idBuf,
    Buffer.from([0x30, 0x00, 0x78, 0x02, 0x30, 0x01, 0x42, 0x21]),
    panelBuf,
  ]);
  return encodeURIComponent(payload.toString('base64'));
}
const CONTINUATION_TTL_MS = 15 * 60_000;
const COMMENT_META_TTL_MS = 30 * 60_000;
const CACHE_SWEEP_INTERVAL_MS = 2 * 60_000;
const MAX_CACHE_ENTRIES = MEM_BUDGET.maxCacheEntries;
const MAX_INNERTUBE_CLIENTS = MEM_BUDGET.maxInnertubeClients;
const MAX_HOME_CONTINUATIONS = MEM_BUDGET.maxContinuations;
const MAX_SHORTS_CONTINUATIONS = MEM_BUDGET.maxContinuations;
const MAX_SEARCH_CONTINUATIONS = MEM_BUDGET.maxContinuations;
const MAX_BROWSE_CONTINUATIONS = MEM_BUDGET.maxContinuations;
const MAX_COMMENT_ACTION_ENTRIES = MEM_BUDGET.maxCommentActionEntries;
const MAX_VIDEO_COMMENT_PARAMS = MEM_BUDGET.maxVideoCommentParams;

function textOf(node) {
  if (!node) return '';
  if (typeof node === 'string') return node.trim();
  if (typeof node.toString === 'function' && node.toString !== Object.prototype.toString) {
    const s = String(node.toString()).trim();
    if (s && s !== '[object Object]') return s;
  }
  if (typeof node.simpleText === 'string') return node.simpleText.trim();
  if (typeof node.text === 'string') return node.text.trim();
  if (Array.isArray(node.runs)) {
    return node.runs.map(r => String(r?.text || '')).join('').trim();
  }
  return '';
}

function bestThumb(thumbs) {
  if (!thumbs) return '';
  let list = [];
  if (Array.isArray(thumbs)) {
    list = thumbs;
  } else if (typeof thumbs === 'object') {
    if (Array.isArray(thumbs.sources)) list = thumbs.sources;
    else if (Array.isArray(thumbs.image)) list = thumbs.image;
    else if (Array.isArray(thumbs.thumbnails)) list = thumbs.thumbnails;
    else if (typeof thumbs.url === 'string') list = [thumbs];
  }
  if (list.length === 0) return '';
  let best = '';
  let bestW = -1;
  for (const t of list) {
    const url = typeof t?.url === 'string' ? t.url : '';
    if (!url) continue;
    const normalized = url.startsWith('//') ? 'https:' + url : url;
    const w = Number(t?.width || 0);
    if (w >= bestW) {
      bestW = w;
      best = normalized;
    }
  }
  return best;
}

function fallbackThumb(id, shorts = false) {
  if (!VIDEO_ID_RE.test(id || '')) return '';
  return shorts
    ? `https://i.ytimg.com/vi/${id}/oar2.jpg`
    : `https://i.ytimg.com/vi/${id}/hqdefault.jpg`;
}

function channelPathFromAuthor(author) {
  if (!author) return '';
  const url = typeof author.url === 'string' ? author.url : '';
  if (url) {
    try {
      const parsed = new URL(url, 'https://www.youtube.com');
      if (/^\/(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)/.test(parsed.pathname)) {
        return parsed.pathname;
      }
    } catch (_) {}
  }
  if (typeof author.id === 'string' && author.id.startsWith('UC')) {
    return `/channel/${author.id}`;
  }
  return '';
}

function extractCardFeedbackTokens(item) {
  let feedbackToken = '';
  let dontRecommendToken = '';
  const seenObjs = new Set();
  const walk = (node, depth = 0, labelHint = '') => {
    if (!node || typeof node !== 'object' || depth > 9 || seenObjs.has(node)) return;
    if (feedbackToken && dontRecommendToken) return;
    seenObjs.add(node);
    if (Array.isArray(node)) {
      for (const el of node) walk(el, depth + 1, labelHint);
      return;
    }
    const localText = textOf(node.text || node.title || node.label || node.accessibility_text || '') || labelHint;
    const tok = typeof node.feedbackToken === 'string'
      ? node.feedbackToken
      : (typeof node.feedback_token === 'string' ? node.feedback_token : '');
    if (tok && tok.length >= 12) {
      const low = localText.toLowerCase();
      if (/don't recommend|do not recommend|不再推荐|不推荐此频道|不推薦此頻道|チャンネルをおすすめに表示しない|채널 추천 안함/i.test(low)) {
        if (!dontRecommendToken) dontRecommendToken = tok;
      } else if (/not interested|不感兴趣|不感興趣|興味なし|관심 없음|no me interesa/i.test(low)) {
        if (!feedbackToken) feedbackToken = tok;
      } else if (!feedbackToken && !/report|举报|檢舉|save|保存|queue|队列|share|分享|watch later|稍后/i.test(low)) {
        feedbackToken = tok;
      }
    }
    for (const k of ['menu', 'menu_button', 'items', 'list_items', 'contents', 'service_endpoint', 'serviceEndpoint', 'feedbackEndpoint', 'endpoint', 'payload', 'command', 'on_tap', 'onTap', 'innertubeCommand', 'sheet_items', 'renderer_context', 'command_context']) {
      if (node[k]) walk(node[k], depth + 1, localText);
    }
  };
  if (item?.menu) walk(item.menu, 0, '');
  if (item?.metadata?.menu_button) walk(item.metadata.menu_button, 0, '');
  if (item?.menu_button) walk(item.menu_button, 0, '');
  return { feedbackToken, dontRecommendToken };
}

function extractReelSeedParam(item) {
  const candidates = [
    item?.on_tap_endpoint?.payload?.params,
    item?.on_tap?.payload?.params,
    item?.onTap?.payload?.params,
    item?.endpoint?.payload?.params,
    item?.on_tap?.innertubeCommand?.reelWatchEndpoint?.params,
    item?.onTap?.innertubeCommand?.reelWatchEndpoint?.params,
    item?.navigationEndpoint?.reelWatchEndpoint?.params,
    item?.command?.reelWatchEndpoint?.params
  ];
  for (const c of candidates) {
    if (typeof c === 'string' && c.length >= 6) return c;
  }
  return '';
}

function safeStatsTrackingUrl(rawUrl) {
  const s = String(rawUrl || '').trim();
  if (!s.startsWith('https://')) return '';
  try {
    const u = new URL(s);
    if ((u.hostname === 's.youtube.com' || u.hostname === 'www.youtube.com') && u.pathname.startsWith('/api/stats/')) {
      return u.toString();
    }
  } catch (_) {}
  return '';
}

function extractCard(item, forceShorts = false) {
  if (!item || typeof item !== 'object') return null;

  // Handle RichItem wrapper
  if (item.content && typeof item.content === 'object') {
    return extractCard(item.content, forceShorts);
  }

  // Handle LockupView (new YouTube Web / Home cards)
  if (item.type === 'LockupView' || item.content_id) {
    const id = String(item.content_id || '');
    if (!VIDEO_ID_RE.test(id)) return null;
    const title = textOf(item.metadata?.title);
    if (!title) return null;
    const rows = item.metadata?.metadata?.metadata_rows || [];
    const parts = [];
    for (const row of rows) {
      const mp = row?.metadata_parts || [];
      for (const p of mp) {
        const s = textOf(p?.text);
        if (s) parts.push(s);
      }
    }
    const author = parts[0] || '';
    const stats = parts.slice(1).join(' · ');
    const image = bestThumb(item.content_image?.image || item.content_image?.primary_thumbnail?.image) || fallbackThumb(id, forceShorts);
    const avatar = bestThumb(item.metadata?.image?.avatar?.image);
    const overlays = item.content_image?.overlays || [];
    let duration = '';
    for (const ov of overlays) {
      const badges = ov?.badges || [];
      for (const b of badges) {
        const t = textOf(b?.text);
        if (t && /\d:\d\d/.test(t)) {
          duration = t;
          break;
        }
      }
      if (duration) break;
    }
    const shorts = forceShorts || item.content_type === 'LOCKUP_CONTENT_TYPE_SHORT';
    const fb = extractCardFeedbackTokens(item);
    return {
      id,
      title,
      author,
      avatar,
      stats,
      image,
      duration: shorts ? 'Shorts' : duration,
      shorts,
      ...(fb.feedbackToken ? { feedbackToken: fb.feedbackToken } : {}),
      ...(fb.dontRecommendToken ? { dontRecommendToken: fb.dontRecommendToken } : {})
    };
  }

  // Handle ShortsLockupView / ReelItem
  if (item.type === 'ShortsLockupView' || item.type === 'ReelItem' || item.on_tap_endpoint?.payload?.videoId) {
    const id = String(item.id || item.on_tap_endpoint?.payload?.videoId || item.endpoint?.payload?.videoId || '');
    if (!VIDEO_ID_RE.test(id)) return null;
    const title = textOf(item.overlay_metadata?.primary_text || item.title || item.accessibility_text);
    const stats = textOf(item.overlay_metadata?.secondary_text || item.views);
    const image = bestThumb(item.thumbnail || item.thumbnails) || fallbackThumb(id, true);
    const fb = extractCardFeedbackTokens(item);
    return {
      id,
      title: title || 'Shorts',
      author: textOf(item.author?.name || item.author),
      avatar: bestThumb(item.author?.thumbnails),
      stats,
      image,
      duration: 'Shorts',
      shorts: true,
      ...(fb.feedbackToken ? { feedbackToken: fb.feedbackToken } : {}),
      ...(fb.dontRecommendToken ? { dontRecommendToken: fb.dontRecommendToken } : {})
    };
  }

  // Standard Video / CompactVideo / GridVideo / PlaylistVideo
  const id = String(item.id || item.video_id || '');
  if (!VIDEO_ID_RE.test(id)) return null;
  const title = textOf(item.title);
  if (!title) return null;

  const author = textOf(item.author?.name || item.author);
  const avatar = bestThumb(item.author?.thumbnails);
  const views = textOf(item.short_view_count || item.view_count);
  const published = textOf(item.published);
  const stats = [views, published].filter(Boolean).join(' · ');
  const duration = textOf(item.duration?.text || item.length_text || item.duration);
  const isLive = Boolean(item.is_live || item.badges?.some?.(b => /live|直播/i.test(textOf(b?.label || b))));
  const shorts = forceShorts || Boolean(item.is_short) || /\/shorts\//.test(String(item.endpoint?.metadata?.url || ''));
  const image = bestThumb(item.thumbnails || item.best_thumbnail ? (item.thumbnails || [item.best_thumbnail]) : []) || fallbackThumb(id, shorts);

  const fb = extractCardFeedbackTokens(item);
  return {
    id,
    title,
    author,
    avatar,
    stats,
    image,
    duration: isLive ? 'LIVE' : (shorts ? 'Shorts' : duration),
    shorts,
    ...(fb.feedbackToken ? { feedbackToken: fb.feedbackToken } : {}),
    ...(fb.dontRecommendToken ? { dontRecommendToken: fb.dontRecommendToken } : {})
  };
}

function collectCardsFromArray(items, seen, out, forceShorts = false, limit = 60) {
  if (!Array.isArray(items)) return;
  for (const item of items) {
    if (out.length >= limit) break;
    if (!item || typeof item !== 'object') continue;
    // Nested shelves (e.g. RichShelf / ReelShelf / ItemSection / Shelf -> HorizontalList)
    if (Array.isArray(item.contents)) {
      const isShortsShelf = forceShorts || /shorts/i.test(textOf(item.header?.title || item.title));
      collectCardsFromArray(item.contents, seen, out, isShortsShelf, limit);
      continue;
    }
    if (Array.isArray(item.items)) {
      const isShortsShelf = forceShorts || /shorts/i.test(textOf(item.header?.title || item.title));
      collectCardsFromArray(item.items, seen, out, isShortsShelf, limit);
      continue;
    }
    if (item.content && typeof item.content === 'object' &&
      (Array.isArray(item.content.contents) || Array.isArray(item.content.items) ||
        (item.content.content && typeof item.content.content === 'object'))) {
      const isShortsShelf = forceShorts || /shorts/i.test(textOf(item.header?.title || item.title || item.content.title));
      if (Array.isArray(item.content.contents)) {
        collectCardsFromArray(item.content.contents, seen, out, isShortsShelf, limit);
      } else if (Array.isArray(item.content.items)) {
        collectCardsFromArray(item.content.items, seen, out, isShortsShelf, limit);
      } else {
        collectCardsFromArray([item.content], seen, out, isShortsShelf, limit);
      }
      continue;
    }
    const card = extractCard(item, forceShorts);
    if (card && !seen.has(card.id)) {
      seen.add(card.id);
      out.push(card);
    }
  }
}

function collectPlaylistCards(items, seen, out, limit = 48) {
  if (!Array.isArray(items)) return;
  for (const raw of items) {
    if (out.length >= limit) break;
    if (!raw || typeof raw !== 'object') continue;
    if (Array.isArray(raw.contents)) {
      collectPlaylistCards(raw.contents, seen, out, limit);
      continue;
    }
    if (Array.isArray(raw.items)) {
      collectPlaylistCards(raw.items, seen, out, limit);
      continue;
    }
    const item = raw.content && typeof raw.content === 'object' ? raw.content : raw;
    if (Array.isArray(item.contents) || Array.isArray(item.items)) {
      collectPlaylistCards(item.contents || item.items, seen, out, limit);
      continue;
    }
    const listId = String(
      item.content_id ||
      item.id ||
      item.renderer_context?.command_context?.on_tap?.innertube_command?.watchEndpoint?.playlistId ||
      item.endpoint?.payload?.playlistId ||
      ''
    ).trim();
    if (!listId || VIDEO_ID_RE.test(listId)) continue;
    const p = `/playlist?list=${listId}`;
    if (seen.has(p)) continue;
    const plTitle = textOf(item.metadata?.title || item.title) || 'Playlist';
    const plImg = bestThumb(
      item.content_image?.primary_thumbnail?.image ||
      item.content_image?.image ||
      item.thumbnails
    );
    const metaRows = item.metadata?.metadata?.metadata_rows || [];
    const metaParts = [];
    for (const row of metaRows) {
      for (const mp of (row?.metadata_parts || [])) {
        const s = textOf(mp?.text);
        if (s && !/查看完整播放列表|view full playlist/i.test(s)) metaParts.push(s);
      }
    }
    let badgeCount = '';
    for (const ov of (item.content_image?.primary_thumbnail?.overlays || item.content_image?.overlays || [])) {
      for (const b of (ov?.badges || [])) {
        const t = textOf(b?.text);
        if (t) { badgeCount = t; break; }
      }
      if (badgeCount) break;
    }
    const stats = [badgeCount || textOf(item.video_count), ...metaParts].filter(Boolean).join(' · ');
    seen.add(p);
    out.push({
      id: p,
      title: plTitle,
      author: textOf(item.author?.name || item.author),
      avatar: '',
      stats,
      image: plImg,
      duration: '播放列表卡片',
      shorts: false,
      browsePath: p
    });
  }
}

function extractRunWithAttachments(run) {
  const s = String(run?.text || '');
  if (!s) return '';
  const idx = Number(run?.attachment?.startIndex);
  if (Number.isFinite(idx) && idx > 0 && idx < s.length) {
    return `${s.slice(0, idx).trim()} · ${s.slice(idx).trim()}`;
  }
  return s.trim();
}

function extractChannelHeaderInfo(channel, fallbackPath = '') {
  const hc = channel?.header?.content;
  const title = textOf(hc?.title?.text || hc?.title || channel?.header?.page_title || channel?.metadata?.title || channel?.header?.author?.name);
  const avatar = bestThumb(
    hc?.image?.avatar?.image ||
    hc?.image?.image ||
    channel?.metadata?.avatar ||
    channel?.header?.author?.thumbnails
  );
  const description = textOf(hc?.description?.description || hc?.description || channel?.metadata?.description);
  const parts = [];
  const rows = hc?.metadata?.metadata_rows || [];
  for (const row of rows) {
    for (const mp of (row?.metadata_parts || [])) {
      const runs = mp?.text?.runs;
      let piece = '';
      if (Array.isArray(runs) && runs.length > 0) {
        piece = runs.map(extractRunWithAttachments).filter(Boolean).join(' · ');
      } else {
        piece = textOf(mp?.text);
      }
      if (piece) parts.push(piece);
    }
  }
  let subtitle = parts.filter(Boolean).join(' · ');
  if (!subtitle) {
    const subsText = textOf(channel?.header?.subscribers);
    const vanity = String(channel?.metadata?.vanity_channel_url || '').trim();
    let handle = '';
    if (vanity) {
      try {
        const u = new URL(vanity);
        if (u.pathname && u.pathname !== '/') handle = u.pathname.replace(/^\/+/, '');
      } catch (_) {}
    }
    subtitle = [handle, subsText].filter(Boolean).join(' · ') || fallbackPath.replace(/^\/+/, '');
  }
  return { title, subtitle, description, avatar };
}

function collectRawChannelRenderers(node, seen, out, limit = 200) {
  if (!node || typeof node !== 'object' || out.length >= limit) return;
  if (Array.isArray(node)) {
    for (const item of node) {
      collectRawChannelRenderers(item, seen, out, limit);
    }
    return;
  }
  const cr = node.channelRenderer;
  if (cr && typeof cr === 'object') {
    const cid = String(cr.channelId || cr.navigationEndpoint?.browseEndpoint?.browseId || '').trim();
    const rawUrl = String(
      cr.navigationEndpoint?.browseEndpoint?.canonicalBaseUrl ||
      cr.navigationEndpoint?.commandMetadata?.webCommandMetadata?.url ||
      ''
    ).trim();
    const p = rawUrl && /^\/(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)/.test(rawUrl)
      ? rawUrl
      : (cid ? `/channel/${cid}` : '');
    if (p && !seen.has(p)) {
      seen.add(p);
      const chTitle = textOf(cr.title) || p;
      const subs = textOf(cr.subscriberCountText);
      const vids = textOf(cr.videoCountText);
      const stats = [subs, vids].filter(Boolean).join(' · ');
      const img = bestThumb(cr.thumbnail?.thumbnails);
      out.push({
        id: p,
        title: chTitle,
        author: '',
        avatar: '',
        stats,
        image: img,
        duration: '频道卡片',
        shorts: false,
        browsePath: p
      });
    }
    return;
  }
  for (const val of Object.values(node)) {
    if (val && typeof val === 'object') {
      collectRawChannelRenderers(val, seen, out, limit);
    }
  }
}

function cookieStringToNetscape(cookieStr) {
  const lines = ['# Netscape HTTP Cookie File', '# Generated by qtube-bridge'];
  const expiry = Math.floor(Date.now() / 1000) + 86400 * 365;
  const pairs = String(cookieStr || '').split(';');
  for (const pair of pairs) {
    const idx = pair.indexOf('=');
    if (idx <= 0) continue;
    const name = pair.slice(0, idx).trim();
    const value = pair.slice(idx + 1).trim();
    if (!name || !value || /[\r\n\t]/.test(name) || /[\r\n\t]/.test(value)) continue;
    lines.push(`.youtube.com\tTRUE\t/\tTRUE\t${expiry}\t${name}\t${value}`);
  }
  return lines.join('\n') + '\n';
}

export class YouTubeEngine {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.cookieJsonPath = path.join(dataDir, 'cookies.json');
    this.cookieTxtPath = path.join(dataDir, 'cookies.txt');
    this.cookieHeader = '';
    this.signedIn = false;
    this.clients = new Map(); // key: `${hl}|${gl}|${cookieHash}` -> Promise<Innertube>
    this.iosClientPromise = null;
    this.feedCache = new Map();
    this.homeContinuations = new Map();
    this.homeLabelsByLocale = new Map();
    this.shortsContinuations = new Map();
    this.shortsReelContinuations = new Map();
    this.shortsSeedParams = new Map();
    this.searchContinuations = new Map();
    this.browseContinuations = new Map();
    this.shortsRefreshRound = 0;
    this.recentHomeIds = new Set();
    this.recentShortsIds = new Set();
    this.watchCache = new Map();
    this.watchInFlight = new Map();
    this.homeInFlight = new Map();
    this.shortsInFlight = new Map();
    this.sessionEpoch = 0;
    this.commentsCache = new Map();
    this.commentsInFlight = new Map();
    this.streamCache = new Map();
    this.streamInFlight = new Map();
    this.captionCatalogCache = new Map();
    this.captionCatalogInFlight = new Map();
    this.captionCueCache = new Map();
    this.captionCueInFlight = new Map();
    this.visionOsBlockedUntil = 0;
    this.visionOsFailureCount = 0;
    this.commentActionCache = new Map(); // `${videoId}:${commentId}` -> { likeAction, unlikeAction, dislikeAction, undislikeAction, replyParams, repliesContinuation }
    this.videoCommentParams = new Map(); // `${videoId}` -> createCommentParams
    this.notificationsCache = new Map(); // `${hl}|${gl}` -> { at, data }
    this.unseenNotificationsCache = new Map(); // `${hl}|${gl}` -> { at, data }
    this.myChannelId = '';
    this.prefetchInFlight = new Set();
    this.ytDlpVersion = '';
    this.lastError = '';
    fs.mkdirSync(dataDir, { recursive: true });
    this.fastTvSolver = new FastTvSolver(dataDir);
    this.fastTvSolver.onPlayerData = (videoId, playerJson) => {
      this._seedCaptionCatalogFromPlayerJson(videoId, playerJson);
    };
    this.ytDlpQueue = Promise.resolve();
    this._loadCookies();
    this._detectYtDlp();
    this.fastTvSolver.warmup(this.signedIn);
    this.sweepTimer = setInterval(() => {
      this.sweepExpiredCaches();
    }, CACHE_SWEEP_INTERVAL_MS);
    if (typeof this.sweepTimer.unref === 'function') {
      this.sweepTimer.unref();
    }
  }

  shutdown() {
    if (this.sweepTimer) {
      clearInterval(this.sweepTimer);
      this.sweepTimer = null;
    }
  }

  _putBounded(map, key, value, maxSize) {
    if (map.has(key)) {
      map.delete(key);
    }
    map.set(key, value);
    while (map.size > maxSize) {
      const oldest = map.keys().next().value;
      map.delete(oldest);
    }
  }

  _getUnexpired(map, key, ttlMs) {
    const entry = map.get(key);
    if (!entry) return null;
    if (Date.now() - (entry.at || 0) >= ttlMs) {
      map.delete(key);
      return null;
    }
    return entry;
  }

  sweepExpiredCaches(now = Date.now()) {
    const evictOlder = (map, ttlMs) => {
      if (!map) return 0;
      let count = 0;
      for (const [k, v] of Array.from(map.entries())) {
        if (!v || now - (v.at || 0) >= ttlMs) {
          map.delete(k);
          count++;
        }
      }
      return count;
    };
    const evicted =
      evictOlder(this.feedCache, FEED_CACHE_TTL_MS) +
      evictOlder(this.watchCache, WATCH_CACHE_TTL_MS) +
      evictOlder(this.commentsCache, COMMENTS_CACHE_TTL_MS) +
      evictOlder(this.streamCache, STREAM_CACHE_TTL_MS) +
      evictOlder(this.captionCatalogCache, CAPTION_CATALOG_TTL_MS) +
      evictOlder(this.captionCueCache, CAPTION_CUES_TTL_MS) +
      evictOlder(this.homeContinuations, CONTINUATION_TTL_MS) +
      evictOlder(this.homeLabelsByLocale, COMMENT_META_TTL_MS) +
      evictOlder(this.shortsContinuations, CONTINUATION_TTL_MS) +
      evictOlder(this.shortsReelContinuations, CONTINUATION_TTL_MS) +
      evictOlder(this.searchContinuations, CONTINUATION_TTL_MS) +
      evictOlder(this.browseContinuations, CONTINUATION_TTL_MS) +
      evictOlder(this.commentActionCache, COMMENT_META_TTL_MS) +
      evictOlder(this.videoCommentParams, COMMENT_META_TTL_MS) +
      evictOlder(this.notificationsCache, 60_000) +
      evictOlder(this.unseenNotificationsCache, 60_000) +
      sweepExpiredHeadCache(now) +
      sweepExpiredTranslateCache(now);
    while (this.shortsSeedParams.size > 32) {
      const oldest = this.shortsSeedParams.keys().next().value;
      if (oldest === undefined) break;
      this.shortsSeedParams.delete(oldest);
    }
    if (isMemoryPressureHigh(0.8)) {
      trimHeadCacheForPressure(0.4);
      const shrinkMap = (map, target) => {
        while (map && map.size > target) {
          const oldest = map.keys().next().value;
          if (oldest === undefined) break;
          map.delete(oldest);
        }
      };
      shrinkMap(this.feedCache, Math.max(4, Math.floor(MAX_CACHE_ENTRIES * 0.25)));
      shrinkMap(this.watchCache, Math.max(8, Math.floor(MAX_CACHE_ENTRIES * 0.25)));
      shrinkMap(this.commentsCache, Math.max(8, Math.floor(MAX_COMMENTS_CACHE_ENTRIES * 0.25)));
      shrinkMap(this.homeContinuations, 1);
      shrinkMap(this.shortsContinuations, 1);
      shrinkMap(this.searchContinuations, 1);
      shrinkMap(this.browseContinuations, 1);
      shrinkMap(this.captionCatalogCache, 16);
      shrinkMap(this.captionCueCache, 12);
    }
    return evicted;
  }

  _loadCookies() {
    try {
      // Remove any legacy resting plaintext cookies.txt (yt-dlp uses ephemeral 0600 temp files).
      if (fs.existsSync(this.cookieTxtPath)) {
        try { fs.unlinkSync(this.cookieTxtPath); } catch (_) {}
      }
      if (fs.existsSync(this.cookieJsonPath)) {
        try { fs.chmodSync(this.cookieJsonPath, 0o600); } catch (_) {}
        const parsed = JSON.parse(fs.readFileSync(this.cookieJsonPath, 'utf8'));
        if (typeof parsed?.cookie === 'string' && parsed.cookie.trim()) {
          this.cookieHeader = parsed.cookie.trim();
          this.signedIn = /(?:^|;\s*)(?:SAPISID|__Secure-3PAPISID|SID)=/.test(this.cookieHeader);
        }
      }
    } catch (err) {
      this.lastError = `Cookie load failed: ${err?.message || err}`;
    }
  }

  async _detectYtDlp() {
    try {
      const { stdout } = await execFileAsync('yt-dlp', ['--version'], { timeout: 5000 });
      this.ytDlpVersion = String(stdout || '').trim();
    } catch (_) {
      this.ytDlpVersion = 'unavailable';
    }
  }

  getCookieHeader() {
    return this.cookieHeader;
  }

  syncSession(cookieStr) {
    const clean = String(cookieStr || '').replace(/[\r\n]/g, '').trim();
    this.cookieHeader = clean;
    this.signedIn = /(?:^|;\s*)(?:SAPISID|__Secure-3PAPISID|SID)=/.test(clean);
    atomicWriteFileSync(this.cookieJsonPath, JSON.stringify({ cookie: clean, updatedAt: Date.now() }), 0o600);
    if (fs.existsSync(this.cookieTxtPath)) {
      try { fs.unlinkSync(this.cookieTxtPath); } catch (_) {}
    }
    this.clients.clear();
    this.feedCache.clear();
    this.sessionEpoch++;
    this.shortsInFlight.clear();
    this.homeContinuations.clear();
    this.homeLabelsByLocale.clear();
    this.shortsContinuations.clear();
    this.shortsReelContinuations.clear();
    this.shortsSeedParams.clear();
    this.searchContinuations.clear();
    this.browseContinuations.clear();
    this.recentHomeIds.clear();
    this.recentShortsIds.clear();
    this.watchCache.clear();
    this.commentsCache.clear();
    this.commentsInFlight.clear();
    this.commentActionCache.clear();
    this.videoCommentParams.clear();
    this.notificationsCache.clear();
    this.unseenNotificationsCache.clear();
    this.myChannelId = '';
    return { ok: true, signedIn: this.signedIn };
  }

  logout() {
    this.cookieHeader = '';
    this.signedIn = false;
    try { if (fs.existsSync(this.cookieJsonPath)) fs.unlinkSync(this.cookieJsonPath); } catch (_) {}
    try { if (fs.existsSync(this.cookieTxtPath)) fs.unlinkSync(this.cookieTxtPath); } catch (_) {}
    this.clients.clear();
    this.feedCache.clear();
    this.sessionEpoch++;
    this.shortsInFlight.clear();
    this.homeContinuations.clear();
    this.homeLabelsByLocale.clear();
    this.shortsContinuations.clear();
    this.shortsReelContinuations.clear();
    this.shortsSeedParams.clear();
    this.searchContinuations.clear();
    this.browseContinuations.clear();
    this.recentHomeIds.clear();
    this.recentShortsIds.clear();
    this.watchCache.clear();
    this.commentsCache.clear();
    this.commentsInFlight.clear();
    this.commentActionCache.clear();
    this.videoCommentParams.clear();
    this.notificationsCache.clear();
    this.unseenNotificationsCache.clear();
    this.myChannelId = '';
    return { ok: true, signedIn: false };
  }

  async getAccountSummary(hl = 'zh-CN', gl = 'US') {
    if (!this.signedIn) return null;
    try {
      const yt = await this._getClient(hl, gl);
      const acc = await yt.account.getInfo();
      const items = acc?.contents?.contents || [];
      const item = items.find(it => it?.is_selected === true) || items[0];
      if (!item) return null;
      const name = textOf(item?.account_name);
      const handle = textOf(item?.channel_handle);
      const avatar = bestThumb(item?.account_photo);
      if (!name && !handle) return null;
      return {
        name: name || handle,
        handle: handle && handle !== 'N/A' ? handle : '',
        avatar: avatar || ''
      };
    } catch (_) {
      return null;
    }
  }

  _invalidateWatchCache(videoId) {
    for (const key of Array.from(this.watchCache.keys())) {
      if (key.startsWith(`watch|${videoId}|`)) {
        this.watchCache.delete(key);
      }
    }
  }

  _invalidateCommentsCache(videoId) {
    for (const key of Array.from(this.commentsCache.keys())) {
      if (key.startsWith(`comments|${videoId}|`)) {
        this.commentsCache.delete(key);
      }
    }
  }

  _putCommentAction(videoId, commentId, entry) {
    if (!videoId || !commentId) return;
    const key = `${videoId}:${commentId}`;
    const prev = this.commentActionCache.get(key) || {};
    this._putBounded(
      this.commentActionCache,
      key,
      { ...prev, ...entry, at: Date.now() },
      MAX_COMMENT_ACTION_ENTRIES
    );
  }

  _extractCommentsFromNextResponse(videoId, cData, isReplies = false) {
    const muts = cData?.frameworkUpdates?.entityBatchUpdate?.mutations || [];
    const commentByKey = new Map();
    const stateByKey = new Map();
    const surfaceByKey = new Map();

    for (const m of muts) {
      const p = m?.payload;
      if (!p) continue;
      if (p.commentEntityPayload?.key) commentByKey.set(p.commentEntityPayload.key, p.commentEntityPayload);
      if (p.engagementToolbarStateEntityPayload?.key) stateByKey.set(p.engagementToolbarStateEntityPayload.key, p.engagementToolbarStateEntityPayload);
      if (p.engagementToolbarSurfaceEntityPayload?.key) surfaceByKey.set(p.engagementToolbarSurfaceEntityPayload.key, p.engagementToolbarSurfaceEntityPayload);
    }

    let commentCount = '';
    let nextContinuation = '';
    let canComment = false;
    const comments = [];
    const seenIds = new Set();
    const extraCustomEmojiMap = new Map();

    const endpoints = cData?.onResponseReceivedEndpoints || [];
    for (const ep of endpoints) {
      const items = ep?.reloadContinuationItemsCommand?.continuationItems ||
        ep?.appendContinuationItemsAction?.continuationItems || [];
      for (const item of items) {
        if (item?.commentsHeaderRenderer) {
          collectCustomEmojisFromHeader(item.commentsHeaderRenderer, extraCustomEmojiMap);
        }
      }
    }

    const extractCommentView = (vm, repliesContinuation = '', repliesBtnLabel = '') => {
      if (!vm) return;
      const payload = commentByKey.get(vm.commentKey);
      const toolbarState = stateByKey.get(vm.toolbarStateKey);
      const toolbarSurface = surfaceByKey.get(vm.toolbarSurfaceKey);
      const cid = String(vm.commentId || payload?.properties?.commentId || '');
      if (!cid || seenIds.has(cid)) return;
      seenIds.add(cid);

      const liked = toolbarState?.likeState === 'TOOLBAR_LIKE_STATE_LIKED';
      const disliked = toolbarState?.likeState === 'TOOLBAR_LIKE_STATE_DISLIKED';
      const likeCount = liked
        ? String(payload?.toolbar?.likeCountLiked || payload?.toolbar?.likeCountNotliked || '')
        : String(payload?.toolbar?.likeCountNotliked || '');
      const replyCountStr = String(payload?.toolbar?.replyCount || '').trim();
      const finalRepliesLabel = repliesBtnLabel || (replyCountStr && replyCountStr !== '0' ? replyCountStr : '');

      const likeAction = toolbarSurface?.likeCommand?.innertubeCommand?.performCommentActionEndpoint?.action || '';
      const unlikeAction = toolbarSurface?.unlikeCommand?.innertubeCommand?.performCommentActionEndpoint?.action || '';
      const dislikeAction = toolbarSurface?.dislikeCommand?.innertubeCommand?.performCommentActionEndpoint?.action || '';
      const undislikeAction = toolbarSurface?.undislikeCommand?.innertubeCommand?.performCommentActionEndpoint?.action || '';
      const replyParams = toolbarSurface?.replyCommand?.innertubeCommand?.createCommentReplyDialogEndpoint?.dialog
        ?.commentReplyDialogRenderer?.replyButton?.buttonRenderer?.serviceEndpoint?.createCommentReplyEndpoint?.createReplyParams || '';

      this._putCommentAction(videoId, cid, {
        likeAction,
        unlikeAction,
        dislikeAction,
        undislikeAction,
        replyParams,
        repliesContinuation
      });

      const contentObj = payload?.properties?.content;
      const message = String(contentObj?.content || '');
      const runs = extractCommentRunsFromContent(contentObj, extraCustomEmojiMap);
      const rawAvatar = String(payload?.author?.avatarThumbnailUrl || payload?.author?.avatarUrl || '').trim();
      const avatar = (rawAvatar ? (rawAvatar.startsWith('//') ? 'https:' + rawAvatar : rawAvatar) : '') ||
        bestThumb(payload?.author?.avatarThumbnail || payload?.author?.avatar || payload?.avatar || vm?.authorThumbnail || vm?.avatar);
      comments.push({
        id: cid,
        avatar,
        repliesLabel: isReplies ? '' : finalRepliesLabel,
        liked,
        disliked,
        author: String(payload?.author?.displayName || ''),
        message,
        ...(runs ? { runs } : {}),
        date: String(payload?.properties?.publishedTime || ''),
        likes: likeCount === '0' ? '' : likeCount
      });
    };

    for (const ep of endpoints) {
      const items = ep?.reloadContinuationItemsCommand?.continuationItems ||
        ep?.appendContinuationItemsAction?.continuationItems || [];
      for (const item of items) {
        if (item?.commentsHeaderRenderer) {
          const h = item.commentsHeaderRenderer;
          commentCount = textOf(h.countText || h.titleText) || commentCount;
          const ccp = h?.createRenderer?.commentSimpleboxRenderer?.submitButton?.buttonRenderer?.serviceEndpoint
            ?.createCommentEndpoint?.createCommentParams || '';
          if (ccp) {
            this._putBounded(this.videoCommentParams, videoId, { value: ccp, at: Date.now() }, MAX_VIDEO_COMMENT_PARAMS);
            canComment = true;
          }
        } else if (item?.commentThreadRenderer) {
          const tr = item.commentThreadRenderer;
          const vm = tr.commentViewModel?.commentViewModel;
          const repRenderer = tr.replies?.commentRepliesRenderer;
          const repTok = repRenderer?.subThreads?.[0]?.continuationItemRenderer?.continuationEndpoint?.continuationCommand?.token ||
            repRenderer?.contents?.[0]?.continuationItemRenderer?.continuationEndpoint?.continuationCommand?.token || '';
          const repLabel = textOf(repRenderer?.viewReplies?.buttonRenderer?.text);
          extractCommentView(vm, repTok, repLabel);
        } else if (item?.commentViewModel) {
          extractCommentView(item.commentViewModel, '', '');
        } else if (item?.continuationItemRenderer) {
          const tok = item.continuationItemRenderer?.continuationEndpoint?.continuationCommand?.token ||
            item.continuationItemRenderer?.button?.buttonRenderer?.command?.continuationCommand?.token || '';
          if (tok) nextContinuation = tok;
        }
      }
    }

    return {
      comments,
      commentCount,
      continuation: nextContinuation,
      hasMore: Boolean(nextContinuation),
      canComment: canComment || this.signedIn
    };
  }

  async _fetchInitialComments(yt, videoId) {
    const next = await yt.actions.execute('/next', { videoId });
    const data = next?.data;
    let commentToken = '';
    for (const p of (data?.engagementPanels || [])) {
      const r = p?.engagementPanelSectionListRenderer;
      if (r?.panelIdentifier === 'engagement-panel-comments-section') {
        for (const s of (r?.content?.sectionListRenderer?.contents || [])) {
          for (const it of (s?.itemSectionRenderer?.contents || [])) {
            const tok = it?.continuationItemRenderer?.continuationEndpoint?.continuationCommand?.token;
            if (tok) commentToken = tok;
          }
        }
      }
    }
    if (!commentToken) {
      return { comments: [], commentCount: '', continuation: '', hasMore: false, canComment: this.signedIn, rawNext: data };
    }
    const cResp = await yt.actions.execute('/next', { continuation: commentToken });
    const parsed = this._extractCommentsFromNextResponse(videoId, cResp?.data, false);
    return { ...parsed, rawNext: data };
  }

  async _fetchInitialCommentsFast(videoId, hl = 'en', gl = 'US') {
    const fastTok = buildInitialCommentsContinuationToken(videoId);
    if (fastTok) {
      try {
        const data = await this._postInnerTubeWeb('next', { continuation: fastTok }, hl, gl, 10_000);
        const parsed = this._extractCommentsFromNextResponse(videoId, data, false);
        if (parsed.comments.length > 0 || parsed.commentCount) {
          return { ...parsed, rawNext: null };
        }
      } catch (_) {
        // Fall back to standard 2-step section token fetch (e.g. disabled comments or token drift).
      }
    }
    const yt = await this._getClient(hl, gl);
    return await this._fetchInitialComments(yt, videoId);
  }

  async getCommentsPage({ videoId, continuation = '', hl = 'en', gl = 'US' }) {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanCont = String(continuation || '').trim();
    if (cleanCont) {
      try {
        const data = await this._postInnerTubeWeb('next', { continuation: cleanCont }, hl, gl, 10_000);
        return this._extractCommentsFromNextResponse(videoId, data, false);
      } catch (_) {
        const yt = await this._getClient(hl, gl);
        const cResp = await yt.actions.execute('/next', { continuation: cleanCont });
        return this._extractCommentsFromNextResponse(videoId, cResp?.data, false);
      }
    }
    const cacheKey = `comments|${videoId}|${hl}|${gl}`;
    const cached = this._getUnexpired(this.commentsCache, cacheKey, COMMENTS_CACHE_TTL_MS);
    if (cached?.data) {
      return cached.data;
    }
    const inFlight = this.commentsInFlight.get(cacheKey);
    if (inFlight) {
      return await inFlight;
    }
    const task = (async () => {
      const res = await this._fetchInitialCommentsFast(videoId, hl, gl);
      const page = {
        comments: res.comments,
        commentCount: res.commentCount,
        continuation: res.continuation,
        hasMore: res.hasMore,
        canComment: res.canComment
      };
      this._putBounded(this.commentsCache, cacheKey, { at: Date.now(), data: page }, MAX_COMMENTS_CACHE_ENTRIES);
      return page;
    })();
    this.commentsInFlight.set(cacheKey, task);
    try {
      return await task;
    } finally {
      if (this.commentsInFlight.get(cacheKey) === task) {
        this.commentsInFlight.delete(cacheKey);
      }
    }
  }

  async getRepliesPage({ videoId, commentId = '', continuation = '', hl = 'en', gl = 'US' }) {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const yt = await this._getClient(hl, gl);
    let tok = String(continuation || '').trim();
    if (!tok && commentId) {
      let cached = this.commentActionCache.get(`${videoId}:${commentId}`);
      if (!cached?.repliesContinuation) {
        await this._fetchInitialComments(yt, videoId);
        cached = this.commentActionCache.get(`${videoId}:${commentId}`);
      }
      tok = cached?.repliesContinuation || '';
    }
    if (!tok) {
      return { replies: [], continuation: '', hasMore: false };
    }
    const rResp = await yt.actions.execute('/next', { continuation: tok });
    const parsed = this._extractCommentsFromNextResponse(videoId, rResp?.data, true);
    return {
      replies: parsed.comments,
      continuation: parsed.continuation,
      hasMore: parsed.hasMore
    };
  }

  async _postInnerTubeWeb(endpoint, bodyFields = {}, hl = 'en', gl = 'US', timeoutMs = 10_000) {
    const safeHl = /^[a-zA-Z-]{2,10}$/.test(hl) ? hl : 'en';
    const safeGl = /^[A-Z]{2}$/i.test(gl) ? gl.toUpperCase() : 'US';
    const origin = 'https://www.youtube.com';
    const headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'User-Agent': WEB_UA,
      'Origin': origin,
      'Referer': `${origin}/`,
      'X-Origin': origin,
      'X-YouTube-Client-Name': '1',
      'X-YouTube-Client-Version': WEB_CLIENT_VERSION,
      'Accept-Language': `${safeHl},en;q=0.8`
    };
    const visitorData = this.fastTvSolver?.visitorData || '';
    if (visitorData) {
      headers['X-Goog-Visitor-Id'] = visitorData;
    }
    if (this.cookieHeader) {
      headers['Cookie'] = this.cookieHeader;
      headers['X-Goog-AuthUser'] = '0';
      const auth = buildFullSapisidAuth(this.cookieHeader);
      if (auth) {
        headers['Authorization'] = auth;
      }
    }
    const client = {
      clientName: 'WEB',
      clientVersion: WEB_CLIENT_VERSION,
      hl: safeHl,
      gl: safeGl
    };
    if (visitorData) {
      client.visitorData = visitorData;
    }
    const resp = await fetch(`${origin}/youtubei/v1/${endpoint}?prettyPrint=false`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ context: { client }, ...bodyFields }),
      signal: AbortSignal.timeout(timeoutMs)
    });
    if (!resp.ok) {
      let errStatus = '';
      try {
        const errText = await resp.text();
        if (errText) {
          const errJson = JSON.parse(errText);
          errStatus = String(errJson?.error?.status || '');
        }
      } catch (_) {}
      if (resp.status === 401 || errStatus === 'UNAUTHENTICATED') {
        throw new Error('SIGN_IN_REQUIRED');
      }
      throw new Error(`InnerTube ${endpoint} HTTP ${resp.status}`);
    }
    const text = await resp.text();
    return text ? JSON.parse(text) : {};
  }

  async interactRating({ videoId, action = 'like' }) {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    let endpoint = '';
    if (action === 'like') {
      endpoint = 'like/like';
    } else if (action === 'dislike') {
      endpoint = 'like/dislike';
    } else if (action === 'remove' || action === 'unlike' || action === 'undislike') {
      endpoint = 'like/removelike';
    } else {
      throw new Error('Invalid rating action');
    }
    // Use direct WEB InnerTube request matching LocalInnerTubeClient: youtubei.js v13.4.0
    // InteractionManager sends target as a bare string with client='TV', omits X-Origin/Referer,
    // and skips SAPISID1PHASH/SAPISID3PHASH.
    await this._postInnerTubeWeb(endpoint, { target: { videoId } }, 'en', 'US', 10_000);
    this._invalidateWatchCache(videoId);
    return {
      ok: true,
      videoId,
      action,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }

  async interactSubscribe({ channelId = '', videoId = '', channelPath = '', subscribed = true }) {
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const yt = await this._getClient('en', 'US');
    let targetChannelId = String(channelId || '').trim();
    if (!targetChannelId && VIDEO_ID_RE.test(videoId || '')) {
      try {
        const info = await yt.getInfo(videoId);
        targetChannelId = String(info?.basic_info?.channel_id || '');
      } catch (_) {}
    }
    if (!targetChannelId && channelPath) {
      try {
        const clean = channelPath.startsWith('http') ? channelPath : `https://www.youtube.com${channelPath}`;
        const resolved = await yt.resolveURL(clean);
        targetChannelId = String(resolved?.payload?.browseId || '');
      } catch (_) {}
    }
    if (!targetChannelId || !targetChannelId.startsWith('UC')) {
      throw new Error('Cannot resolve channelId');
    }
    if (subscribed) {
      await yt.interact.subscribe(targetChannelId);
    } else {
      await yt.interact.unsubscribe(targetChannelId);
    }
    if (videoId) {
      this._invalidateWatchCache(videoId);
    }
    return {
      ok: true,
      channelId: targetChannelId,
      subscribed: Boolean(subscribed)
    };
  }

  async interactComment({ videoId, text = '' }) {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanText = String(text || '').trim();
    if (!cleanText) {
      throw new Error('Comment text is empty');
    }
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const yt = await this._getClient('en', 'US');
    let createCommentParams = this._getUnexpired(this.videoCommentParams, videoId, COMMENT_META_TTL_MS)?.value || '';
    if (!createCommentParams) {
      try {
        await this._fetchInitialComments(yt, videoId);
        createCommentParams = this._getUnexpired(this.videoCommentParams, videoId, COMMENT_META_TTL_MS)?.value || '';
      } catch (_) {}
    }
    let respData = null;
    if (createCommentParams) {
      const resp = await yt.actions.execute('/comment/create_comment', {
        createCommentParams,
        commentText: cleanText
      });
      respData = resp?.data || null;
    } else {
      const resp = await yt.interact.comment(videoId, cleanText);
      respData = resp?.data || null;
    }
    this._invalidateWatchCache(videoId);
    this._invalidateCommentsCache(videoId);
    const acc = await this.getAccountSummary();
    const runs = extractCommentRunsFromContent({ content: cleanText });
    return {
      ok: true,
      videoId,
      comment: {
        id: String(respData?.actions?.[0]?.createCommentAction?.contents?.commentThreadRenderer?.commentViewModel?.commentViewModel?.commentId || `local-${Date.now()}`),
        author: acc?.handle || acc?.name || 'You',
        avatar: acc?.avatar || '',
        repliesLabel: '',
        liked: false,
        disliked: false,
        message: cleanText,
        ...(runs ? { runs } : {}),
        date: '刚刚',
        likes: ''
      }
    };
  }

  async interactCommentReply({ videoId, commentId = '', text = '' }) {
    if (!VIDEO_ID_RE.test(videoId || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanText = String(text || '').trim();
    if (!cleanText || !commentId) {
      throw new Error('Missing commentId or reply text');
    }
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const yt = await this._getClient('en', 'US');
    let cached = this.commentActionCache.get(`${videoId}:${commentId}`);
    if (!cached?.replyParams) {
      await this._fetchInitialComments(yt, videoId);
      cached = this.commentActionCache.get(`${videoId}:${commentId}`);
    }
    if (!cached?.replyParams) {
      throw new Error('Reply token unavailable for this comment; reload comments and retry');
    }
    await yt.actions.execute('/comment/create_comment_reply', {
      createReplyParams: cached.replyParams,
      commentText: cleanText
    });
    this._invalidateCommentsCache(videoId);
    const acc = await this.getAccountSummary();
    const runs = extractCommentRunsFromContent({ content: cleanText });
    return {
      ok: true,
      videoId,
      commentId,
      reply: {
        id: `reply-${Date.now()}`,
        avatar: acc?.avatar || '',
        repliesLabel: '',
        liked: false,
        disliked: false,
        author: acc?.handle || acc?.name || 'You',
        message: cleanText,
        ...(runs ? { runs } : {}),
        date: '刚刚',
        likes: ''
      }
    };
  }

  async interactCommentAction({ videoId, commentId = '', action = 'like' }) {
    if (!VIDEO_ID_RE.test(videoId || '') || !commentId) {
      throw new Error('Missing videoId or commentId');
    }
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const yt = await this._getClient('en', 'US');
    let cached = this.commentActionCache.get(`${videoId}:${commentId}`);
    if (!cached) {
      await this._fetchInitialComments(yt, videoId);
      cached = this.commentActionCache.get(`${videoId}:${commentId}`);
    }
    const map = {
      like: cached?.likeAction,
      unlike: cached?.unlikeAction,
      dislike: cached?.dislikeAction,
      undislike: cached?.undislikeAction
    };
    const token = map[action] || '';
    if (!token) {
      throw new Error('Comment action token unavailable; reload comments and retry');
    }
    await yt.actions.execute('/comment/perform_comment_action', {
      actions: [token]
    });
    this._invalidateCommentsCache(videoId);
    return {
      ok: true,
      videoId,
      commentId,
      action,
      liked: action === 'like',
      disliked: action === 'dislike'
    };
  }

  async interactFeedback({ feedbackToken = '' } = {}) {
    const tok = String(feedbackToken || '').trim();
    if (!tok || tok.length < 8) {
      return { ok: false, error: 'Missing feedbackToken' };
    }
    if (!this.signedIn) {
      return { ok: false, code: 'SIGN_IN_REQUIRED', error: 'Sign in to YouTube first' };
    }
    await this._postInnerTubeWeb('feedback', {
      feedbackTokens: [tok],
      isFeedbackTokenUnencrypted: false,
      shouldMerge: false
    }, 'en', 'US', 8_000);
    this.feedCache.clear();
    return { ok: true };
  }

  _extractNotificationsFromMenu(root) {
    const items = [];
    const seen = new Set();
    let unseenHint = -1;

    const extractNavTarget = (ep) => {
      let videoId = '';
      let isShorts = false;
      let browsePath = '';
      let url = '';
      if (!ep || typeof ep !== 'object') {
        return { videoId, isShorts, browsePath, url };
      }
      if (typeof ep.watchEndpoint?.videoId === 'string' && VIDEO_ID_RE.test(ep.watchEndpoint.videoId)) {
        videoId = ep.watchEndpoint.videoId;
      } else if (typeof ep.reelWatchEndpoint?.videoId === 'string' && VIDEO_ID_RE.test(ep.reelWatchEndpoint.videoId)) {
        videoId = ep.reelWatchEndpoint.videoId;
        isShorts = true;
      }
      const webUrl = String(ep.commandMetadata?.webCommandMetadata?.url || '').trim();
      if (webUrl) {
        url = webUrl.startsWith('/') ? `https://www.youtube.com${webUrl}` : webUrl;
        if (!videoId) {
          const watchM = /[?&]v=([A-Za-z0-9_-]{11})/.exec(webUrl) || /\/shorts\/([A-Za-z0-9_-]{11})/.exec(webUrl);
          if (watchM) {
            videoId = watchM[1];
            if (/\/shorts\//.test(webUrl)) isShorts = true;
          }
        }
        if (webUrl.startsWith('/') && !webUrl.startsWith('/watch') && !webUrl.startsWith('/shorts/')) {
          browsePath = webUrl;
        }
      }
      if (!browsePath && typeof ep.browseEndpoint?.canonicalBaseUrl === 'string' && ep.browseEndpoint.canonicalBaseUrl.startsWith('/')) {
        browsePath = ep.browseEndpoint.canonicalBaseUrl;
      } else if (!browsePath && typeof ep.browseEndpoint?.browseId === 'string' && ep.browseEndpoint.browseId.startsWith('UC')) {
        browsePath = `/channel/${ep.browseEndpoint.browseId}`;
      }
      return { videoId, isShorts, browsePath, url };
    };

    const walk = (node, depth = 0) => {
      if (!node || typeof node !== 'object' || depth > 28) return;
      if (Array.isArray(node)) {
        for (const el of node) walk(el, depth + 1);
        return;
      }
      if (node.updateNotificationsUnseenCountAction && typeof node.updateNotificationsUnseenCountAction.unseenCount === 'number') {
        unseenHint = Math.max(0, Math.floor(node.updateNotificationsUnseenCountAction.unseenCount));
      }
      const r = node.notificationRenderer;
      if (r && typeof r === 'object') {
        const message = textOf(r.shortMessage) || textOf(r.title);
        if (message) {
          const nav = extractNavTarget(r.navigationEndpoint);
          const id = String(r.notificationId || `${nav.videoId || nav.browsePath || message.slice(0, 40)}_${textOf(r.sentTimeText)}`);
          if (!seen.has(id)) {
            seen.add(id);
            const recordClickParams = String(
              r.recordClickEndpoint?.recordNotificationInteractionsEndpoint?.serializedInteractionsRequest ||
              r.navigationEndpoint?.recordNotificationInteractionsEndpoint?.serializedInteractionsRequest ||
              ''
            ).trim();
            items.push({
              id,
              message,
              sentTimeText: textOf(r.sentTimeText),
              channelAvatar: bestThumb(r.thumbnail?.thumbnails || r.thumbnail),
              videoThumb: bestThumb(r.videoThumbnail?.thumbnails || r.videoThumbnail),
              videoId: nav.videoId,
              isShorts: nav.isShorts,
              browsePath: nav.browsePath,
              url: nav.url,
              read: r.read === true,
              recordClickParams
            });
          }
        }
        return;
      }
      for (const val of Object.values(node)) {
        if (val && typeof val === 'object') {
          walk(val, depth + 1);
        }
      }
    };

    walk(root, 0);
    const unreadInList = items.filter((it) => !it.read).length;
    return {
      items,
      unseenCount: unseenHint >= 0 ? unseenHint : unreadInList
    };
  }

  async getNotificationUnseenCount({ hl = 'zh-CN', gl = 'US', refresh = false } = {}) {
    if (!this.signedIn) {
      return { signedIn: false, unseenCount: 0, updatedAt: Date.now() };
    }
    const key = `${hl}|${gl}`;
    const cached = this._getUnexpired(this.unseenNotificationsCache, key, 60_000);
    if (!refresh && cached) {
      return cached.data;
    }
    let unseenCount = 0;
    try {
      const resp = await this._postInnerTubeWeb('notification/get_unseen_count', {}, hl, gl, 8_000);
      const actions = Array.isArray(resp?.actions) ? resp.actions : [];
      for (const act of actions) {
        const cnt = act?.updateNotificationsUnseenCountAction?.unseenCount;
        if (typeof cnt === 'number' && Number.isFinite(cnt)) {
          unseenCount = Math.max(0, Math.floor(cnt));
          break;
        }
      }
    } catch (err) {
      if (String(err?.message || '') === 'SIGN_IN_REQUIRED') {
        return { signedIn: false, unseenCount: 0, updatedAt: Date.now() };
      }
      throw err;
    }
    const data = { signedIn: true, unseenCount, updatedAt: Date.now() };
    this._putBounded(this.unseenNotificationsCache, key, { at: Date.now(), data }, 16);
    return data;
  }

  async getNotifications({ hl = 'zh-CN', gl = 'US', refresh = false } = {}) {
    if (!this.signedIn) {
      return { signedIn: false, unseenCount: 0, items: [], updatedAt: Date.now() };
    }
    const key = `${hl}|${gl}`;
    const cached = this._getUnexpired(this.notificationsCache, key, 45_000);
    if (!refresh && cached) {
      return { ...cached.data, fromCache: true };
    }
    let resp;
    try {
      resp = await this._postInnerTubeWeb('notification/get_notification_menu', {
        notificationsMenuRequestType: 'NOTIFICATIONS_MENU_REQUEST_TYPE_INBOX'
      }, hl, gl, 10_000);
    } catch (err) {
      if (String(err?.message || '') === 'SIGN_IN_REQUIRED') {
        return { signedIn: false, unseenCount: 0, items: [], updatedAt: Date.now() };
      }
      throw err;
    }
    const parsed = this._extractNotificationsFromMenu(resp);
    let unseenCount = parsed.unseenCount;
    try {
      const u = await this.getNotificationUnseenCount({ hl, gl, refresh });
      if (u && typeof u.unseenCount === 'number') {
        unseenCount = Math.max(unseenCount, u.unseenCount);
      }
    } catch (_) {}
    const data = {
      signedIn: true,
      unseenCount,
      items: parsed.items.slice(0, 50),
      updatedAt: Date.now()
    };
    this._putBounded(this.notificationsCache, key, { at: Date.now(), data }, 16);
    return { ...data, fromCache: false };
  }

  async markNotificationsRead({ serializedInteraction = '', markAll = false, hl = 'zh-CN', gl = 'US' } = {}) {
    if (!this.signedIn) {
      return { ok: false, code: 'SIGN_IN_REQUIRED', error: 'Sign in to YouTube first' };
    }
    const clean = String(serializedInteraction || '').trim();
    if (clean) {
      try {
        await this._postInnerTubeWeb('notification/record_interactions', {
          serializedInteractionRequest: clean
        }, hl, gl, 8_000);
      } catch (_) {}
    }
    for (const [k, entry] of this.notificationsCache.entries()) {
      if (!entry?.data?.items) continue;
      const nextItems = entry.data.items.map((it) => {
        if (markAll || (clean && it.recordClickParams === clean)) {
          return { ...it, read: true };
        }
        return it;
      });
      const nextUnseen = markAll ? 0 : Math.max(0, nextItems.filter((it) => !it.read).length);
      this.notificationsCache.set(k, {
        at: entry.at,
        data: { ...entry.data, items: nextItems, unseenCount: nextUnseen }
      });
    }
    if (markAll) {
      for (const [k, entry] of this.unseenNotificationsCache.entries()) {
        if (entry?.data) {
          this.unseenNotificationsCache.set(k, { at: Date.now(), data: { ...entry.data, unseenCount: 0 } });
        }
      }
    }
    return { ok: true };
  }

  async _resolveMyChannelId(hl = 'zh-CN', gl = 'US') {
    if (this.myChannelId && /^UC[A-Za-z0-9_-]{20,}$/.test(this.myChannelId)) {
      return this.myChannelId;
    }
    const resp = await this._postInnerTubeWeb('account/account_menu', { deviceTheme: 'DEVICE_THEME_SUPPORTED' }, hl, gl, 8_000).catch(() => null);
    let found = '';
    const walk = (node, depth = 0) => {
      if (found || !node || typeof node !== 'object' || depth > 22) return;
      if (Array.isArray(node)) {
        for (const el of node) walk(el, depth + 1);
        return;
      }
      const bid = node.browseEndpoint?.browseId;
      if (typeof bid === 'string' && /^UC[A-Za-z0-9_-]{20,}$/.test(bid)) {
        found = bid;
        return;
      }
      for (const val of Object.values(node)) {
        if (val && typeof val === 'object') walk(val, depth + 1);
      }
    };
    walk(resp, 0);
    if (found) {
      this.myChannelId = found;
    }
    return found;
  }

  async createCommunityPost({ text = '', hl = 'zh-CN', gl = 'US' } = {}) {
    const cleanText = String(text || '').trim();
    if (!cleanText) {
      throw new Error('Post text is empty');
    }
    if (cleanText.length > 5000) {
      throw new Error('Post text exceeds maximum length (5000)');
    }
    if (!this.signedIn) {
      throw new Error('SIGN_IN_REQUIRED');
    }
    const channelId = await this._resolveMyChannelId(hl, gl);
    const webPostUrl = channelId
      ? `https://www.youtube.com/channel/${channelId}/posts`
      : 'https://www.youtube.com/feed/you';
    if (!channelId) {
      const err = new Error('Channel ID unavailable; please post via YouTube Web.');
      err.code = 'POST_NOT_AVAILABLE';
      err.webPostUrl = webPostUrl;
      throw err;
    }
    // Browse the channel Posts tab (`EgVwb3N0c_IGBAoCSgA%3D`) to obtain a fresh signed createCommentParams token.
    const browseResp = await this._postInnerTubeWeb('browse', {
      browseId: channelId,
      params: 'EgVwb3N0c_IGBAoCSgA%3D'
    }, hl, gl, 10_000).catch(() => null);

    let createParams = '';
    const findPostParams = (node, depth = 0) => {
      if (createParams || !node || typeof node !== 'object' || depth > 26) return;
      if (Array.isArray(node)) {
        for (const el of node) findPostParams(el, depth + 1);
        return;
      }
      const dlg = node.backstagePostDialogRenderer || node.createBackstagePostDialogRenderer;
      if (dlg && typeof dlg === 'object') {
        const direct = dlg.createCommentParams ||
          dlg.submitButton?.buttonRenderer?.serviceEndpoint?.createCommentEndpoint?.createCommentParams ||
          dlg.sendButton?.buttonRenderer?.serviceEndpoint?.createCommentEndpoint?.createCommentParams ||
          '';
        if (typeof direct === 'string' && direct.length >= 8) {
          createParams = direct;
          return;
        }
      }
      if (typeof node.createCommentEndpoint?.createCommentParams === 'string' &&
          node.createCommentEndpoint.createCommentParams.length >= 8) {
        createParams = node.createCommentEndpoint.createCommentParams;
        return;
      }
      for (const val of Object.values(node)) {
        if (val && typeof val === 'object') findPostParams(val, depth + 1);
      }
    };
    findPostParams(browseResp, 0);

    if (!createParams) {
      const err = new Error('Direct community post token not exposed by YouTube for this channel; open YouTube Web to publish.');
      err.code = 'POST_NOT_AVAILABLE';
      err.webPostUrl = webPostUrl;
      throw err;
    }

    const resp = await this._postInnerTubeWeb('comment/create_comment', {
      createCommentParams: createParams,
      commentText: cleanText
    }, hl, gl, 12_000);
    let postId = '';
    const findPostId = (node, depth = 0) => {
      if (postId || !node || typeof node !== 'object' || depth > 18) return;
      if (Array.isArray(node)) {
        for (const el of node) findPostId(el, depth + 1);
        return;
      }
      if (typeof node.postId === 'string' && node.postId.trim()) {
        postId = node.postId.trim();
        return;
      }
      for (const val of Object.values(node)) {
        if (val && typeof val === 'object') findPostId(val, depth + 1);
      }
    };
    findPostId(resp, 0);

    return {
      ok: true,
      postId,
      channelId,
      text: cleanText,
      webPostUrl
    };
  }

  async reportPlaybackStats({
    videoId = '',
    trackingUrl = '',
    kind = 'watchtime',
    cpn = '',
    st = 0,
    et = 0,
    cmt = 0,
    duration = 0,
    state = 'playing',
    final = false,
    hl = 'en',
    gl = 'US'
  } = {}) {
    const id = String(videoId || '').trim();
    if (!VIDEO_ID_RE.test(id)) {
      return { ok: false, error: 'Invalid video ID' };
    }
    if (!this.signedIn || !this.cookieHeader) {
      return { ok: false, skipped: true, reason: 'not_signed_in' };
    }
    const cleanKind = kind === 'playback' ? 'playback' : 'watchtime';
    const safeBase = safeStatsTrackingUrl(trackingUrl) || `https://s.youtube.com/api/stats/${cleanKind}`;
    const u = new URL(safeBase);
    const cleanCpn = /^[A-Za-z0-9_-]{8,24}$/.test(String(cpn || '')) ? String(cpn) : crypto.randomBytes(12).toString('base64url').slice(0, 16);
    const safeDur = Number.isFinite(Number(duration)) && Number(duration) > 0 ? Number(duration).toFixed(3) : '';
    const safeCmt = Number.isFinite(Number(cmt)) && Number(cmt) >= 0 ? Number(cmt).toFixed(3) : '0.000';
    const safeSt = Number.isFinite(Number(st)) && Number(st) >= 0 ? Number(st).toFixed(3) : '0.000';
    const safeEt = Number.isFinite(Number(et)) && Number(et) >= Number(safeSt) ? Number(et).toFixed(3) : safeSt;

    if (!u.searchParams.get('ns')) u.searchParams.set('ns', 'yt');
    if (!u.searchParams.get('ver')) u.searchParams.set('ver', '2');
    if (!u.searchParams.get('docid')) u.searchParams.set('docid', id);
    if (!u.searchParams.get('el')) u.searchParams.set('el', 'detailpage');
    u.searchParams.set('cpn', cleanCpn);
    u.searchParams.set('hl', /^[a-zA-Z-]{2,10}$/.test(hl) ? hl : 'en');
    u.searchParams.set('cr', /^[A-Z]{2}$/i.test(gl) ? gl.toUpperCase() : 'US');
    u.searchParams.set('cmt', safeCmt);
    u.searchParams.set('muted', '0');
    if (safeDur) u.searchParams.set('len', safeDur);
    if (cleanKind === 'watchtime') {
      u.searchParams.set('st', safeSt);
      u.searchParams.set('et', safeEt);
      u.searchParams.set('state', state === 'paused' ? 'paused' : 'playing');
      if (final) u.searchParams.set('final', '1');
    } else {
      u.searchParams.set('rt', safeEt);
    }

    const resp = await fetch(u.toString(), {
      method: 'GET',
      headers: {
        'User-Agent': WEB_UA,
        'Origin': 'https://www.youtube.com',
        'Referer': `https://www.youtube.com/watch?v=${id}`,
        'Cookie': this.cookieHeader
      },
      signal: AbortSignal.timeout(5_000)
    });
    try { await resp.body?.cancel(); } catch (_) {}
    return { ok: resp.status >= 200 && resp.status < 300, status: resp.status, kind: cleanKind };
  }

  _seedCaptionCatalogFromPlayerJson(videoId, playerJson, hl = 'en', gl = 'US') {
    if (!VIDEO_ID_RE.test(videoId || '') || !playerJson || typeof playerJson !== 'object') return;
    if (playerJson?.playabilityStatus?.status !== 'OK') return;
    const catalog = extractCaptionCatalogFromPlayerJson(playerJson, hl);
    if (!catalog) return;
    const cacheKey = `capcat|${videoId}|*|*`;
    this._putBounded(this.captionCatalogCache, cacheKey, { at: Date.now(), data: catalog }, MAX_CAPTION_CATALOG_ENTRIES);
  }

  async _getClient(hl = 'en', gl = 'US') {
    const safeHl = /^[a-zA-Z-]{2,10}$/.test(hl) ? hl : 'en';
    const safeGl = /^[A-Z]{2}$/i.test(gl) ? gl.toUpperCase() : 'US';
    const cookieSig = this.cookieHeader
      ? crypto.createHash('sha256').update(this.cookieHeader, 'utf8').digest('hex').slice(0, 16)
      : '0';
    const key = `${safeHl}|${safeGl}|${cookieSig}`;
    if (!this.clients.has(key)) {
      const promise = Innertube.create({
        lang: safeHl,
        location: safeGl,
        cookie: this.cookieHeader || undefined,
        retrieve_player: false
      }).catch((err) => {
        this.clients.delete(key);
        throw err;
      });
      this._putBounded(this.clients, key, promise, MAX_INNERTUBE_CLIENTS);
    } else {
      const existing = this.clients.get(key);
      this.clients.delete(key);
      this.clients.set(key, existing);
    }
    return this.clients.get(key);
  }

  _projectStreamForHeight(baseData, cappedHeight) {
    if (!baseData) return baseData;
    const list = Array.isArray(baseData.formats) ? baseData.formats : [];
    if (baseData.isLive || list.length === 0) {
      return { ...baseData };
    }
    const chosen = list.find(q => q.height <= cappedHeight) || list[list.length - 1];
    if (!chosen) return { ...baseData };
    const width = Number(chosen.width || 0);
    const height = Number(chosen.height || baseData.height || 0);
    const aspect = width > 0 && height > 0 ? width / height : (baseData.aspect || 16 / 9);
    return {
      ...baseData,
      videoUrl: chosen.videoUrl || baseData.videoUrl,
      audioUrl: chosen.audioUrl || baseData.audioUrl,
      videoIsHls: Boolean(chosen.isHls),
      height,
      aspect
    };
  }

  _prefetchStreams(cards, maxCount = 4, warmHeadCount = 2, warmBytes = 512 * 1024) {
    if (!Array.isArray(cards) || cards.length === 0) return;
    const ids = cards
      .map(c => c?.id)
      .filter(id => VIDEO_ID_RE.test(id || '') && !this.prefetchInFlight.has(id))
      .slice(0, maxCount);
    if (ids.length === 0) return;
    setImmediate(async () => {
      let cursor = 0;
      const workers = Math.min(3, ids.length);
      const runWorker = async () => {
        while (cursor < ids.length) {
          const i = cursor++;
          const id = ids[i];
          const cacheKey = `stream|${id}`;
          const cached = this.streamCache.get(cacheKey);
          let data = (cached && Date.now() - cached.at < STREAM_CACHE_TTL_MS) ? cached.data : null;
          if (!data && !this.prefetchInFlight.has(id)) {
            this.prefetchInFlight.add(id);
            try {
              const fastData = await this.resolveStream({ id, maxHeight: 1080, fastOnly: true });
              if (fastData && (fastData.videoUrl || fastData.muxedUrl || fastData.hlsUrl)) {
                data = fastData;
              }
            } catch (_) {
              // Best-effort background warmup only
            } finally {
              this.prefetchInFlight.delete(id);
            }
          }
          if (data && i < warmHeadCount && !data.isLive && !isMemoryPressureHigh(0.75)) {
            const vTarget = data.videoUrl || data.muxedUrl;
            const aTarget = data.audioUrl;
            const audioWarmBytes = Math.min(warmBytes, 256 * 1024);
            await Promise.all([
              vTarget ? warmMediaHead(vTarget, this.cookieHeader, warmBytes) : Promise.resolve(),
              aTarget ? warmMediaHead(aTarget, this.cookieHeader, audioWarmBytes) : Promise.resolve()
            ]).catch(() => {});
          }
        }
      };
      await Promise.all(Array.from({ length: workers }, () => runWorker()));
    });
  }

  async preloadStreams({ ids = [], maxHeight = 1080, warmBytes = 1024 * 1024 } = {}) {
    const cappedHeight = Number.isFinite(Number(maxHeight)) && Number(maxHeight) >= 360 && Number(maxHeight) <= 2160
      ? Number(maxHeight) : 1080;
    const clampedWarm = Math.max(0, Math.min(2 * 1024 * 1024, Number(warmBytes) || 1024 * 1024));
    const uniqueIds = [];
    const seen = new Set();
    for (const raw of (Array.isArray(ids) ? ids : [])) {
      const id = String(raw || '').trim();
      if (VIDEO_ID_RE.test(id) && !seen.has(id)) {
        seen.add(id);
        uniqueIds.push(id);
        if (uniqueIds.length >= 12) break;
      }
    }
    const manifests = {};
    let resolvedCount = 0;
    let warmedCount = 0;
    let cursor = 0;
    const workers = Math.min(5, uniqueIds.length);
    const warmQueue = [];
    const runWorker = async () => {
      while (cursor < uniqueIds.length) {
        const idx = cursor++;
        const id = uniqueIds[idx];
        try {
          // NEVER spawn heavy yt-dlp subprocesses inside background preloads — fast in-process cascade only!
          const manifest = await this.resolveStream({ id, maxHeight: cappedHeight, fastOnly: true });
          if (manifest) {
            manifests[id] = manifest;
            resolvedCount++;
            if (clampedWarm > 0 && !manifest.isLive) {
              warmQueue.push({ idx, manifest });
            }
          }
        } catch (_) {
          // Best-effort preload per ID; never fail the entire batch for one unavailable video.
        }
      }
    };
    await Promise.all(Array.from({ length: workers }, () => runWorker()));
    warmQueue.sort((a, b) => a.idx - b.idx);
    // Synchronously RAM-warm only the first 2 nearest Shorts so the next swipe is 0ms TTFB;
    // asynchronously warm the rest in background so POST /api/v1/stream/preload responds in <500ms!
    const immediateWarm = warmQueue.slice(0, 2);
    const deferredWarm = warmQueue.slice(2);
    const warmOne = async (manifest) => {
      const vTarget = manifest.videoUrl || manifest.muxedUrl;
      const aTarget = manifest.audioUrl;
      const audioWarm = Math.min(clampedWarm, 384 * 1024);
      const results = await Promise.all([
        vTarget ? warmMediaHead(vTarget, this.cookieHeader, clampedWarm) : Promise.resolve(false),
        aTarget ? warmMediaHead(aTarget, this.cookieHeader, audioWarm) : Promise.resolve(false)
      ]).catch(() => [false, false]);
      if (results[0] || results[1]) warmedCount++;
    };
    await Promise.all(immediateWarm.map(item => warmOne(item.manifest)));
    if (deferredWarm.length > 0) {
      setImmediate(() => {
        let wIdx = 0;
        const bgWorkers = Math.min(3, deferredWarm.length);
        const bgRun = async () => {
          while (wIdx < deferredWarm.length) {
            const item = deferredWarm[wIdx++];
            await warmOne(item.manifest).catch(() => {});
          }
        };
        Promise.all(Array.from({ length: bgWorkers }, () => bgRun())).catch(() => {});
      });
    }
    return { manifests, resolvedCount, warmedCount };
  }

  _trimCache(map) {
    while (map.size > MAX_CACHE_ENTRIES) {
      const firstKey = map.keys().next().value;
      map.delete(firstKey);
    }
  }

  _extractFeedNodes(feed) {
    if (!feed) return [];
    let items = [];
    try {
      const tabContents = feed.current_tab?.content?.contents;
      if (Array.isArray(tabContents) && tabContents.length > 0) {
        items = tabContents;
      }
    } catch (_) {}
    if (items.length === 0) {
      try {
        const pc = feed.page_contents;
        if (Array.isArray(pc?.contents) && pc.contents.length > 0) {
          items = pc.contents;
        }
      } catch (_) {}
    }
    if (items.length === 0) {
      try {
        if (Array.isArray(feed.contents?.contents) && feed.contents.contents.length > 0) {
          // applyFilter(chip) and channel/tab continuations return items in feed.contents.contents!
          items = feed.contents.contents;
        } else if (Array.isArray(feed.contents) && feed.contents.length > 0) {
          items = feed.contents;
        } else if (Array.isArray(feed.page?.on_response_received_actions?.[0]?.append_continuation_items_action?.continuation_items)) {
          items = feed.page.on_response_received_actions[0].append_continuation_items_action.continuation_items;
        } else if (Array.isArray(feed.page?.on_response_received_actions?.[0]?.reload_continuation_items_command?.continuation_items)) {
          items = feed.page.on_response_received_actions[0].reload_continuation_items_command.continuation_items;
        } else if (Array.isArray(feed.videos) && feed.videos.length > 0) {
          items = feed.videos;
        } else if (feed.memo) {
          const richItems = feed.memo.getType?.('RichItem');
          if (Array.isArray(richItems) && richItems.length > 0) {
            items = richItems;
          }
        }
      } catch (_) {}
    }
    return items;
  }

  _collectRegularHomeCards(feed, seen, cards, limit = 60) {
    const pageItems = this._extractFeedNodes(feed);
    const regularItems = pageItems.filter((node) => {
      if (node?.type === 'RichSection') {
        const shelfTitle = textOf(node?.content?.title || node?.content?.header?.title || node?.title);
        if (/shorts/i.test(shelfTitle)) return false;
        const inner = node?.content?.contents || node?.contents || [];
        if (inner.length > 0 && inner[0]?.content?.type === 'ShortsLockupView') return false;
      }
      if (node?.content?.type === 'ShortsLockupView' || node?.type === 'ShortsLockupView') return false;
      return true;
    });
    collectCardsFromArray(regularItems, seen, cards, false, limit);
    if (cards.length < 8) {
      try {
        collectCardsFromArray(feed.videos || [], seen, cards, false, limit);
      } catch (_) {}
    }
  }

  _collectPersonalizedShortsFromFeed(feed, seen, cards, limit = 40, seedOut = null) {
    const captureSeed = (node) => {
      if (!seedOut || seedOut.value) return;
      const p = extractReelSeedParam(node) || extractReelSeedParam(node?.content);
      if (p) seedOut.value = p;
    };
    const pageItems = this._extractFeedNodes(feed);
    for (const node of pageItems) {
      if (cards.length >= limit) break;
      if (node?.type === 'RichSection') {
        const title = textOf(node?.content?.header?.title || node?.content?.title || node?.header?.title || node?.title);
        const inner = node?.content?.contents || node?.contents || [];
        const hasShortsNodes = inner.some(x => x?.content?.type === 'ShortsLockupView' || x?.type === 'ShortsLockupView' || x?.type === 'ReelItem');
        if (/shorts/i.test(title) || hasShortsNodes) {
          for (const child of inner) captureSeed(child);
          collectCardsFromArray(inner, seen, cards, true, limit);
        }
      } else if (node?.content?.type === 'ShortsLockupView' || node?.type === 'ShortsLockupView' || node?.type === 'ReelItem') {
        captureSeed(node);
        const card = extractCard(node, true);
        if (card && !seen.has(card.id)) {
          seen.add(card.id);
          cards.push(card);
        }
      }
    }
  }

  _cleanHomeLabels(rawLabels) {
    const filtered = [];
    for (const f of (rawLabels || [])) {
      const s = typeof f === 'string' ? f.trim() : textOf(f);
      if (!s) continue;
      if (/custom\s*feed|自定义信息流|自訂動態消息/i.test(s)) continue;
      if (!filtered.includes(s)) filtered.push(s);
    }
    // Always keep All / 全部 first so Home defaults to All instead of custom feed.
    const allIdx = filtered.findIndex(l => /^(all|全部|すべて|전체|alle|todo|todos|tous|tutti|alles|wszystkie|tudo|все|tümü|الكل)$/i.test(l));
    if (allIdx > 0) {
      const [allItem] = filtered.splice(allIdx, 1);
      filtered.unshift(allItem);
    }
    return filtered;
  }

  _extractFeedLabels(feed) {
    let raw = [];
    try {
      if (Array.isArray(feed?.filters) && feed.filters.length > 0) {
        raw = feed.filters;
      } else if (Array.isArray(feed?.header?.contents)) {
        raw = feed.header.contents.map(c => textOf(c?.text || c?.label || c)).filter(Boolean);
      }
    } catch (_) {}
    return this._cleanHomeLabels(raw);
  }

  async getHomeFeed({ hl = 'en', gl = 'US', chip = '', refresh = false, more = false } = {}) {
    const normChip = /^(all|全部|すべて|전체|alle|todo|todos|tous|tutti|alles|wszystkie|tudo|все|tümü|الكل)$/i.test(String(chip || '').trim()) ? '' : String(chip || '').trim();
    const localeKey = `${hl}|${gl}`;
    const cacheKey = `home|${hl}|${gl}|${normChip}`;
    const cached = this.feedCache.get(cacheKey);
    const savedLocaleLabels = this._getUnexpired(this.homeLabelsByLocale, localeKey, COMMENT_META_TTL_MS)?.labels || [];
    if (!refresh && !more && cached && Date.now() - cached.at < FEED_CACHE_TTL_MS) {
      const cachedLabels = cached.data?.labels?.length ? cached.data.labels : savedLocaleLabels;
      if (cachedLabels.length > 0 || (Array.isArray(cached.data?.cards) && cached.data.cards.length > 0)) {
        return { ...cached.data, labels: cachedLabels, fromCache: true };
      }
    }
    if (!refresh && !more && this.homeInFlight.has(cacheKey)) {
      return await this.homeInFlight.get(cacheKey);
    }
    const runHome = async () => {

    const yt = await this._getClient(hl, gl);
    let feed = null;
    const prevState = this._getUnexpired(this.homeContinuations, cacheKey, CONTINUATION_TTL_MS);
    let labels = (cached?.data?.labels?.length ? [...cached.data.labels] : null)
      || (prevState?.labels?.length ? [...prevState.labels] : null)
      || (savedLocaleLabels.length ? [...savedLocaleLabels] : []);

    // Explicit pagination (more=1) OR pull-to-refresh continuation
    // Never take the refresh continuation shortcut when category labels are missing,
    // so Home always returns the top category chips bar.
    const canUseContinuation = prevState?.feed?.has_continuation &&
      prevState.page < (more ? 16 : 6) &&
      (more || labels.length > 0);
    if ((more || refresh) && canUseContinuation) {
      try {
        feed = await prevState.feed.getContinuation();
        this._putBounded(this.homeContinuations, cacheKey, { feed, page: prevState.page + 1, labels, at: Date.now() }, MAX_HOME_CONTINUATIONS);
      } catch (_) {
        feed = null;
      }
    }

    const cards = [];
    const seen = new Set();

    if (!feed) {
      feed = await yt.getHomeFeed();
      const freshLabels = this._extractFeedLabels(feed);
      if (freshLabels.length > 0) {
        labels = freshLabels;
        this._putBounded(this.homeLabelsByLocale, localeKey, { labels: freshLabels, at: Date.now() }, MAX_HOME_CONTINUATIONS);
      }
      if (normChip && typeof feed.applyFilter === 'function') {
        const matchedChip = labels.find(l => l === normChip) ||
          labels.find(l => l.toLowerCase() === normChip.toLowerCase()) || normChip;
        try {
          const filtered = await feed.applyFilter(matchedChip);
          if (filtered) {
            feed = filtered;
          }
        } catch (err) {
          console.error('[HOME_FILTER_ERR]', matchedChip, err?.message || err);
        }
      }
      if (more && feed?.has_continuation) {
        try {
          const advanced = await feed.getContinuation();
          if (advanced) {
            feed = advanced;
          }
        } catch (_) {}
      }
      this._putBounded(this.homeContinuations, cacheKey, { feed, page: more ? 2 : 1, labels, at: Date.now() }, MAX_HOME_CONTINUATIONS);
    }

    this._collectRegularHomeCards(feed, seen, cards, 60);

    // Auto-chain one continuation on initial/refresh load if YouTube's first fold is small (< 22 cards)
    // so Home immediately feels rich and scrollable!
    if (!more && cards.length > 0 && cards.length < 22 && feed?.has_continuation) {
      try {
        const nextFeed = await feed.getContinuation();
        if (nextFeed) {
          feed = nextFeed;
          const curPage = this.homeContinuations.get(cacheKey)?.page || 1;
          this._putBounded(this.homeContinuations, cacheKey, { feed, page: curPage + 1, labels, at: Date.now() }, MAX_HOME_CONTINUATIONS);
          this._collectRegularHomeCards(feed, seen, cards, 60);
        }
      } catch (_) {}
    }

    // Fallback when signed out on a fresh server IP (and save continuation so guest infinite-scroll works!)
    let officialChannel = false;
    if (!more && cards.length === 0) {
      if (normChip) {
        try {
          const topicSearch = await yt.search(normChip, { type: 'video' });
          collectCardsFromArray(topicSearch.videos || topicSearch.results || [], seen, cards, false, 36);
          if (cards.length > 0 && topicSearch?.has_continuation) {
            feed = topicSearch;
            this._putBounded(this.homeContinuations, cacheKey, { feed: topicSearch, page: 1, at: Date.now() }, MAX_HOME_CONTINUATIONS);
          }
        } catch (_) {}
      }
      if (cards.length === 0) {
        try {
          const trending = await yt.getTrending();
          collectCardsFromArray(trending.videos || [], seen, cards, false, 48);
          if (cards.length < 12 && Array.isArray(trending.page_contents?.contents)) {
            collectCardsFromArray(trending.page_contents.contents, seen, cards, false, 48);
          }
          if (cards.length > 0 && trending?.has_continuation) {
            feed = trending;
            this._putBounded(this.homeContinuations, cacheKey, { feed: trending, page: 1, at: Date.now() }, MAX_HOME_CONTINUATIONS);
          }
        } catch (_) {}
      }
      if (cards.length === 0) {
        try {
          const explore = await yt.search('music news tech', { type: 'video' });
          collectCardsFromArray(explore.videos || explore.results || [], seen, cards, false, 36);
          if (cards.length > 0 && explore?.has_continuation) {
            feed = explore;
            this._putBounded(this.homeContinuations, cacheKey, { feed: explore, page: 1, at: Date.now() }, MAX_HOME_CONTINUATIONS);
          }
          officialChannel = true;
        } catch (_) {}
      }
    }

    let orderedCards = cards;
    if (refresh && !more && this.recentHomeIds.size > 0 && cards.length > 0) {
      const freshOnly = cards.filter(c => !this.recentHomeIds.has(c.id));
      const stale = cards.filter(c => this.recentHomeIds.has(c.id));
      orderedCards = freshOnly.length >= 10 ? freshOnly : freshOnly.concat(stale);
    }
    for (const c of orderedCards) {
      this.recentHomeIds.add(c.id);
    }
    while (this.recentHomeIds.size > 240) {
      const oldest = this.recentHomeIds.values().next().value;
      this.recentHomeIds.delete(oldest);
    }

    const hasMore = Boolean(feed?.has_continuation);
    const data = {
      cards: orderedCards,
      labels,
      hasMore,
      officialChannel,
      signedIn: this.signedIn,
      updatedAt: Date.now()
    };
    if (!more) {
      this.feedCache.set(cacheKey, { at: Date.now(), data });
      this._trimCache(this.feedCache);
      this._prefetchStreams(
        orderedCards,
        MEM_BUDGET.homePrefetchCount,
        MEM_BUDGET.homeWarmCount,
        MEM_BUDGET.homeWarmBytes
      );
    }
    return { ...data, fromCache: false };
    };
    if (!refresh && !more) {
      const p = runHome().finally(() => {
        if (this.homeInFlight.get(cacheKey) === p) {
          this.homeInFlight.delete(cacheKey);
        }
      });
      this.homeInFlight.set(cacheKey, p);
      return await p;
    }
    return await runHome();
  }

  async _hydrateShortsOembed(cards) {
    const need = cards.filter(c => c?.id && (!c.title || c.title === 'Shorts')).slice(0, 8);
    if (need.length === 0) return;
    await Promise.all(need.map(async (c) => {
      try {
        const resp = await fetch(`https://www.youtube.com/oembed?url=https://www.youtube.com/shorts/${c.id}&format=json`, {
          headers: { 'User-Agent': WEB_UA },
          signal: AbortSignal.timeout(1_200)
        });
        if (!resp.ok) {
          try { await resp.body?.cancel(); } catch (_) {}
          return;
        }
        const j = await resp.json();
        if (typeof j?.title === 'string' && j.title.trim()) {
          c.title = j.title.trim().slice(0, 220);
        }
        if (typeof j?.author_name === 'string' && j.author_name.trim() && !c.author) {
          c.author = j.author_name.trim().slice(0, 100);
        }
      } catch (_) {}
    }));
  }

  async _fetchShortsReelSequence({ hl = 'en', gl = 'US', seedParams = '', reset = false, targetCount = 16, seen = new Set(), startEpoch = this.sessionEpoch } = {}) {
    const key = `reel|${hl}|${gl}`;
    const collected = [];
    let state = reset ? null : this._getUnexpired(this.shortsReelContinuations, key, CONTINUATION_TTL_MS);
    let contToken = state?.token || '';
    let hasMore = false;

    const extractReelEndpoint = (cmd) => {
      if (!cmd || typeof cmd !== 'object') return null;
      if (cmd.reelWatchEndpoint) return cmd.reelWatchEndpoint;
      const execCmds = cmd.commandExecutorCommand?.commands;
      if (Array.isArray(execCmds)) {
        for (const sub of execCmds) {
          if (sub?.reelWatchEndpoint) return sub.reelWatchEndpoint;
        }
      }
      return null;
    };

    const collectEntries = (resp) => {
      const entries = Array.isArray(resp?.entries) ? resp.entries : [];
      for (const entry of entries) {
        const ep = extractReelEndpoint(entry?.command);
        const vid = String(ep?.videoId || '').trim();
        if (!VIDEO_ID_RE.test(vid) || seen.has(vid)) continue;
        seen.add(vid);
        if (ep?.params && this.sessionEpoch === startEpoch && !this.shortsSeedParams.get(key)) {
          this.shortsSeedParams.set(key, ep.params);
        }
        const thumb = bestThumb(ep?.thumbnail?.thumbnails || ep?.thumbnail) || `https://i.ytimg.com/vi/${vid}/frame0.jpg`;
        const ov = ep?.overlay?.reelPlayerOverlayRenderer;
        const hdr = ov?.reelPlayerHeaderSupportedRenderers?.reelPlayerHeaderRenderer;
        const title = textOf(hdr?.reelTitleText) || 'Shorts';
        const author = textOf(hdr?.channelTitleText) || '';
        collected.push({
          id: vid,
          title,
          author,
          avatar: bestThumb(hdr?.channelThumbnail?.thumbnails),
          stats: '',
          image: thumb,
          duration: 'Shorts',
          shorts: true
        });
      }
      const nextTok = String(
        resp?.continuationEndpoint?.continuationCommand?.token ||
        resp?.continuationEndpoint?.reelWatchSequenceEndpoint?.continuation ||
        resp?.continuation ||
        ''
      ).trim();
      return nextTok;
    };

    try {
      const hadSavedToken = Boolean(contToken);
      const runSeedInit = async (allowSavedSeed) => {
        const savedSeed = allowSavedSeed ? (seedParams || this.shortsSeedParams.get(key) || '') : '';
        const initBody = savedSeed
          ? { sequenceParams: savedSeed }
          : { inputType: 'REEL_WATCH_INPUT_TYPE_SEEDLESS', sequenceParams: 'CA8%3D' };
        let initResp = await this._postInnerTubeWeb('reel/reel_watch_sequence', initBody, hl, gl, 8_000).catch(() => null);
        let nextTok = collectEntries(initResp);
        if ((!nextTok || collected.length === 0) && savedSeed) {
          initResp = await this._postInnerTubeWeb('reel/reel_watch_sequence', {
            inputType: 'REEL_WATCH_INPUT_TYPE_SEEDLESS',
            sequenceParams: 'CA8%3D'
          }, hl, gl, 8_000).catch(() => null);
          nextTok = collectEntries(initResp);
        }
        return nextTok;
      };

      if (!contToken) {
        contToken = await runSeedInit(true);
      }

      for (let step = 0; step < 3 && collected.length < targetCount && contToken; step++) {
        const resp = await this._postInnerTubeWeb('reel/reel_watch_sequence', { continuation: contToken }, hl, gl, 8_000);
        const nextTok = collectEntries(resp);
        if (!nextTok || nextTok === contToken) {
          contToken = '';
          break;
        }
        contToken = nextTok;
      }
      // If a stale continuation token yielded 0 cards, discard it and bootstrap a fresh seedless sequence once.
      if (collected.length === 0 && hadSavedToken) {
        this.shortsReelContinuations.delete(key);
        contToken = await runSeedInit(false);
        if (collected.length < targetCount && contToken) {
          const resp = await this._postInnerTubeWeb('reel/reel_watch_sequence', { continuation: contToken }, hl, gl, 8_000).catch(() => null);
          const nextTok = collectEntries(resp);
          contToken = nextTok && nextTok !== contToken ? nextTok : '';
        }
      }
      if (this.sessionEpoch === startEpoch) {
        if (contToken && collected.length > 0) {
          hasMore = true;
          this._putBounded(this.shortsReelContinuations, key, { token: contToken, at: Date.now() }, MAX_SHORTS_CONTINUATIONS);
        } else {
          this.shortsReelContinuations.delete(key);
        }
      }
    } catch (err) {
      console.warn('[SHORTS_REEL_SEQ_ERR]', err?.message || err);
    }

    if (collected.length > 0) {
      await this._hydrateShortsOembed(collected);
    }
    return { cards: collected, hasMore };
  }

  async getShortsFeed({ hl = 'en', gl = 'US', refresh = false, more = false } = {}) {
    const cacheKey = `shorts|${hl}|${gl}`;
    const seedKey = `reel|${hl}|${gl}`;
    const cached = this.feedCache.get(cacheKey);
    if (!refresh && !more && cached && Date.now() - cached.at < FEED_CACHE_TTL_MS) {
      return { ...cached.data, fromCache: true };
    }
    if (!refresh && !more && this.shortsInFlight.has(cacheKey)) {
      return await this.shortsInFlight.get(cacheKey);
    }

    const startCookie = this.cookieHeader;
    const startEpoch = this.sessionEpoch;
    const startSignedIn = this.signedIn;
    const runShorts = async () => {
      const yt = await this._getClient(hl, gl);
      const cards = [];
      const seen = new Set();
      const seedHolder = { value: this.shortsSeedParams.get(seedKey) || '' };
      let feed = null;
      let reelHasMore = false;
      let preReelHasMore = false;
      let ranParallelReel = false;

      // 1. On initial load or pull-to-refresh, fetch Home (+ Subscriptions when signed in) and,
      //    when a reelWatchEndpoint seed is already cached, fetch reel_watch_sequence concurrently
      //    to eliminate the multi-round-trip serial waterfall.
      if (!more) {
        const canParallelReel = Boolean(seedHolder.value);
        const homeTask = (async () => {
          const homeCards = [];
          const homeSeen = new Set();
          let localFeed = null;
          try {
            localFeed = await yt.getHomeFeed();
            this._collectPersonalizedShortsFromFeed(localFeed, homeSeen, homeCards, 28, seedHolder);
            if (!canParallelReel && homeCards.length < 8 && !seedHolder.value && localFeed?.has_continuation) {
              try {
                const page2 = await localFeed.getContinuation();
                if (page2) {
                  localFeed = page2;
                  this._collectPersonalizedShortsFromFeed(localFeed, homeSeen, homeCards, 28, seedHolder);
                }
              } catch (_) {}
            }
          } catch (_) {}
          return { cards: homeCards, feed: localFeed };
        })();

        const subTask = startSignedIn
          ? (async () => {
              const subCards = [];
              const subSeen = new Set();
              try {
                const sub = await yt.getSubscriptionsFeed();
                this._collectPersonalizedShortsFromFeed(sub, subSeen, subCards, 28, seedHolder);
              } catch (_) {}
              return subCards;
            })()
          : Promise.resolve([]);

        const parallelReelTask = canParallelReel
          ? this._fetchShortsReelSequence({
              hl,
              gl,
              seedParams: seedHolder.value,
              reset: Boolean(refresh),
              targetCount: 20,
              seen: new Set(),
              startEpoch
            }).catch(() => ({ cards: [], hasMore: false }))
          : Promise.resolve(null);

        const [homeRes, subCards, preReel] = await Promise.all([homeTask, subTask, parallelReelTask]);
        feed = homeRes.feed;
        for (const c of homeRes.cards) {
          if (cards.length < 28 && !seen.has(c.id)) {
            seen.add(c.id);
            cards.push(c);
          }
        }
        if (cards.length < 24) {
          for (const c of subCards) {
            if (cards.length < 28 && !seen.has(c.id)) {
              seen.add(c.id);
              cards.push(c);
            }
          }
        }
        if (seedHolder.value && this.sessionEpoch === startEpoch) {
          this.shortsSeedParams.set(seedKey, seedHolder.value);
        }
        if (preReel) {
          ranParallelReel = true;
          preReelHasMore = Boolean(preReel.hasMore);
          for (const c of preReel.cards) {
            if (cards.length < 28 && !seen.has(c.id)) {
              seen.add(c.id);
              cards.push(c);
            }
          }
          reelHasMore = preReelHasMore;
        }
      }

      // 2. For infinite swipe pagination (`more=true`), cold start without a pre-seeded reel fetch,
      //    or a heavily overlapping parallel refresh that still yielded < 16 unique Shorts while more exist,
      //    use YouTube's real `/youtubei/v1/reel/reel_watch_sequence` personalized sequence.
      if (this.sessionEpoch === startEpoch && (more || (cards.length < 24 && (!ranParallelReel || (preReelHasMore && cards.length < 16))))) {
        const seq = await this._fetchShortsReelSequence({
          hl,
          gl,
          seedParams: seedHolder.value,
          reset: Boolean(refresh && !more && !ranParallelReel),
          targetCount: more ? 20 : Math.max(16, 28 - cards.length),
          seen,
          startEpoch
        });
        for (const c of seq.cards) {
          if (more || cards.length < 28) {
            cards.push(c);
          }
        }
        reelHasMore = seq.hasMore;
      }

      let finalCards = cards;
      if ((refresh || more) && this.sessionEpoch === startEpoch && this.recentShortsIds.size > 0) {
        const freshOnly = cards.filter(c => !this.recentShortsIds.has(c.id));
        if (freshOnly.length >= 6) {
          finalCards = freshOnly;
        } else if (freshOnly.length > 0) {
          finalCards = freshOnly.concat(cards.filter(c => this.recentShortsIds.has(c.id)));
        }
      }
      const sameSession = this.sessionEpoch === startEpoch && this.cookieHeader === startCookie;
      if (sameSession) {
        for (const c of finalCards) {
          this.recentShortsIds.add(c.id);
        }
        while (this.recentShortsIds.size > 200) {
          const oldest = this.recentShortsIds.values().next().value;
          this.recentShortsIds.delete(oldest);
        }
      }

      const data = {
        cards: finalCards.map(c => ({ ...c, shorts: true, duration: 'Shorts' })),
        hasMore: reelHasMore || Boolean(feed?.has_continuation) || finalCards.length >= 6,
        personalized: startSignedIn,
        updatedAt: Date.now()
      };
      if (!more && sameSession) {
        this.feedCache.set(cacheKey, { at: Date.now(), data });
        this._trimCache(this.feedCache);
      }
      if (sameSession) {
        this._prefetchStreams(
          finalCards,
          MEM_BUDGET.shortsPrefetchCount,
          MEM_BUDGET.shortsWarmCount,
          MEM_BUDGET.shortsWarmBytes
        );
      }
      return { ...data, fromCache: false };
    };

    if (!refresh && !more) {
      const p = runShorts().finally(() => {
        if (this.shortsInFlight.get(cacheKey) === p) {
          this.shortsInFlight.delete(cacheKey);
        }
      });
      this.shortsInFlight.set(cacheKey, p);
      return await p;
    }
    return await runShorts();
  }

  async suggest({ q = '', hl = 'en', gl = 'US' } = {}) {
    const query = String(q || '').trim();
    if (!query) return [];
    const safeHl = /^[a-zA-Z-]{2,10}$/.test(hl) ? hl : 'en';
    const safeGl = /^[A-Z]{2}$/i.test(gl) ? gl.toUpperCase() : 'US';
    const url = `https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=${encodeURIComponent(safeHl)}&gl=${encodeURIComponent(safeGl)}&q=${encodeURIComponent(query)}`;
    const resp = await fetch(url, {
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36',
        'Accept': 'application/json'
      },
      signal: AbortSignal.timeout(6000)
    });
    if (!resp.ok) return [];
    const parsed = await resp.json();
    const list = Array.isArray(parsed?.[1]) ? parsed[1] : [];
    return Array.from(new Set(list.filter(s => typeof s === 'string' && s.trim().length > 0))).slice(0, 10);
  }

  async search({ q = '', sp = '', hl = 'en', gl = 'US', more = false } = {}) {
    const query = String(q || '').trim();
    if (!query) {
      return { title: '', subtitle: '', description: '', avatar: '', signedIn: this.signedIn, ready: true, cards: [], links: [], hasMore: false };
    }
    const cacheKey = `search|${hl}|${gl}|${query}|${sp}`;
    const cached = this.feedCache.get(cacheKey);
    if (!more && cached && Date.now() - cached.at < FEED_CACHE_TTL_MS) {
      return cached.data;
    }

    const yt = await this._getClient(hl, gl);
    let res = null;
    const prev = this._getUnexpired(this.searchContinuations, cacheKey, CONTINUATION_TTL_MS)?.value;
    if (more && prev?.has_continuation) {
      try {
        res = await prev.getContinuation();
        this._putBounded(this.searchContinuations, cacheKey, { value: res, at: Date.now() }, MAX_SEARCH_CONTINUATIONS);
      } catch (_) {
        res = null;
      }
    }
    if (!res) {
      const opts = {};
      if (sp === 'EgIQAfABAQ==') opts.type = 'video';
      else if (sp === 'EgIQAvABAQ==') opts.type = 'channel';
      else if (sp === 'EgIQA_ABAQ==') opts.type = 'playlist';
      res = await yt.search(query, opts);
      this._putBounded(this.searchContinuations, cacheKey, { value: res, at: Date.now() }, MAX_SEARCH_CONTINUATIONS);
    }
    const cards = [];
    const seen = new Set();
    collectCardsFromArray(res.results || res.videos || [], seen, cards, false, 48);

    const links = [];
    const seenLinks = new Set();
    for (const item of (res.results || [])) {
      if (item?.type === 'Channel' && item.author?.id) {
        const p = channelPathFromAuthor(item.author);
        if (p && !seenLinks.has(p)) {
          seenLinks.add(p);
          const chTitle = textOf(item.author.name || item.title);
          const chAvatar = bestThumb(item.author.thumbnails);
          const chStats = [textOf(item.subscriber_count), textOf(item.video_count)].filter(Boolean).join(' · ');
          links.push({
            title: chTitle,
            path: p,
            avatar: chAvatar
          });
          if (!seen.has(p) && chTitle) {
            seen.add(p);
            cards.push({
              id: p,
              title: chTitle,
              author: '',
              avatar: '',
              stats: chStats,
              image: chAvatar,
              duration: '频道卡片',
              shorts: false,
              browsePath: p
            });
          }
        }
      } else if (
        item?.type === 'Playlist' ||
        (item?.type === 'LockupView' && item.content_type === 'LOCKUP_CONTENT_TYPE_PLAYLIST')
      ) {
        const listId = String(item.id || item.content_id || '');
        if (!listId) continue;
        const p = `/playlist?list=${listId}`;
        if (!seenLinks.has(p)) {
          seenLinks.add(p);
          const plTitle = textOf(item.title || item.metadata?.title) || 'Playlist';
          const plImg = bestThumb(item.thumbnails || item.content_image?.image || item.content_image?.primary_thumbnail?.image);
          const plAuthor = textOf(item.author?.name || item.metadata?.metadata?.metadata_rows?.[0]?.metadata_parts?.[0]?.text);
          links.push({
            title: plTitle,
            path: p,
            avatar: plImg
          });
          if (!seen.has(p)) {
            seen.add(p);
            cards.push({
              id: p,
              title: plTitle,
              author: plAuthor,
              avatar: '',
              stats: textOf(item.video_count),
              image: plImg,
              duration: '播放列表卡片',
              shorts: false,
              browsePath: p
            });
          }
        }
      }
    }

    const data = {
      title: query,
      subtitle: '',
      description: '',
      avatar: '',
      signedIn: this.signedIn,
      ready: true,
      cards,
      links: links.slice(0, 12),
      hasMore: Boolean(res?.has_continuation)
    };
    if (!more) {
      this.feedCache.set(cacheKey, { at: Date.now(), data });
      this._trimCache(this.feedCache);
    }
    return data;
  }

  async _resolveChannelBrowseId(yt, basePath) {
    const directChannel = /^\/channel\/(UC[A-Za-z0-9_-]+)/.exec(basePath);
    if (directChannel) {
      return directChannel[1];
    }
    const candidates = [`https://www.youtube.com${basePath}`];
    if (basePath.includes('%')) {
      try {
        const decoded = decodeURI(basePath);
        if (decoded !== basePath) candidates.push(`https://www.youtube.com${decoded}`);
      } catch (_) {}
    }
    for (const startUrl of candidates) {
      let currentUrl = startUrl;
      const visited = new Set();
      for (let hop = 0; hop < 4; hop++) {
        if (!currentUrl || visited.has(currentUrl)) break;
        visited.add(currentUrl);
        try {
          const ep = await yt.resolveURL(currentUrl);
          const bid = ep?.payload?.browseId;
          if (bid && String(bid).startsWith('UC')) {
            return String(bid);
          }
          const nextUrl = ep?.payload?.url;
          if (nextUrl && typeof nextUrl === 'string' && nextUrl.startsWith('http')) {
            currentUrl = nextUrl;
            continue;
          }
          break;
        } catch (_) {
          break;
        }
      }
    }
    // Fallback: resolve handle via YouTube channel search when resolveURL fails on rare handles
    if (basePath.startsWith('/@')) {
      try {
        const handle = decodeURIComponent(basePath.slice(1)).toLowerCase();
        const sr = await yt.search(handle, { type: 'channel' });
        for (const item of (sr?.results || [])) {
          if (item?.type === 'Channel' && item.author?.id) {
            const p = channelPathFromAuthor(item.author).toLowerCase();
            if (p === basePath.toLowerCase() || p.endsWith(handle)) {
              return String(item.author.id);
            }
          }
        }
        const firstCh = (sr?.results || []).find(it => it?.type === 'Channel' && it.author?.id);
        if (firstCh?.author?.id) {
          return String(firstCh.author.id);
        }
      } catch (_) {}
    }
    return '';
  }

  async browse({ browsePath = '', hl = 'en', gl = 'US', more = false } = {}) {
    let cleanPath = String(browsePath || '').trim();
    if (cleanPath === '/feed/watch_later') cleanPath = '/playlist?list=WL';
    else if (cleanPath === '/feed/liked_videos') cleanPath = '/playlist?list=LL';

    const yt = await this._getClient(hl, gl);
    const cacheKey = `browse|${hl}|${gl}|${cleanPath}`;
    const cards = [];
    const links = [];
    const tabs = [];
    const seen = new Set();
    let title = '';
    let subtitle = '';
    let description = '';
    let avatar = '';
    let hasMore = false;

    if (more && this.browseContinuations.has(cacheKey)) {
      const entry = this._getUnexpired(this.browseContinuations, cacheKey, CONTINUATION_TTL_MS);
      const prev = entry?.value;
      if (prev?.has_continuation) {
        try {
          const next = await prev.getContinuation();
          this._putBounded(
            this.browseContinuations,
            cacheKey,
            { value: next, mode: entry.mode || 'videos', channelTitle: entry.channelTitle || '', channelAvatar: entry.channelAvatar || '', at: Date.now() },
            MAX_BROWSE_CONTINUATIONS
          );
          const nodes = this._extractFeedNodes(next);
          if (entry.mode === 'playlists') {
            collectPlaylistCards(next.playlists || nodes, seen, cards, 48);
          } else {
            const isShorts = entry.mode === 'shorts';
            collectCardsFromArray(nodes.length ? nodes : (next.videos || []), seen, cards, isShorts, 48);
            if (entry.channelTitle) {
              for (const c of cards) {
                if (!c.author) c.author = entry.channelTitle;
                if (!c.avatar && entry.channelAvatar) c.avatar = entry.channelAvatar;
              }
            }
          }
          hasMore = Boolean(next?.has_continuation);
          return { title: '', subtitle: '', description: '', avatar: '', signedIn: this.signedIn, ready: true, cards, links: [], tabs: [], hasMore };
        } catch (_) {}
      }
      return { title: '', subtitle: '', description: '', avatar: '', signedIn: this.signedIn, ready: true, cards: [], links: [], tabs: [], hasMore: false };
    }

    if (cleanPath === '/feed/subscriptions') {
      title = hl.startsWith('zh') ? '订阅内容' : 'Subscriptions';
      if (this.signedIn) {
        const sub = await yt.getSubscriptionsFeed();
        this._putBounded(this.browseContinuations, cacheKey, { value: sub, mode: 'videos', at: Date.now() }, MAX_BROWSE_CONTINUATIONS);
        const subNodes = this._extractFeedNodes(sub);
        const collected = [];
        collectCardsFromArray(subNodes.length ? subNodes : (sub.videos || []), seen, collected, false, 60);
        if (collected.length < 12 && Array.isArray(sub.videos) && sub.videos.length > 0) {
          collectCardsFromArray(sub.videos, seen, collected, false, 60);
        }
        cards.push(...sortCardsChronologically(collected));
        hasMore = Boolean(sub?.has_continuation);
      }
    } else if (cleanPath === '/feed/channels') {
      title = hl.startsWith('zh') ? '全部频道' : 'All Channels';
      if (this.signedIn) {
        try {
          const resp = await yt.actions.execute('/browse', { browseId: 'FEchannels' });
          collectRawChannelRenderers(resp?.data?.contents, seen, cards, 200);
          subtitle = hl.startsWith('zh') ? `已订阅 ${cards.length} 个频道` : `${cards.length} subscribed channels`;
        } catch (_) {}
      }
    } else if (cleanPath === '/feed/playlists') {
      title = hl.startsWith('zh') ? '播放列表' : 'Playlists';
      if (this.signedIn) {
        try {
          const lib = await yt.getLibrary();
          collectPlaylistCards(lib.playlists?.contents || [], seen, cards, 60);
        } catch (_) {}
      }
    } else if (cleanPath === '/feed/history') {
      title = hl.startsWith('zh') ? '历史记录' : 'History';
      if (this.signedIn) {
        const hist = await yt.getHistory();
        this._putBounded(this.browseContinuations, cacheKey, { value: hist, mode: 'videos', at: Date.now() }, MAX_BROWSE_CONTINUATIONS);
        const histNodes = this._extractFeedNodes(hist);
        collectCardsFromArray(histNodes.length ? histNodes : (hist.videos || []), seen, cards, false, 48);
        hasMore = Boolean(hist?.has_continuation);
      }
    } else if (cleanPath === '/feed/you' || cleanPath === '/feed/library') {
      title = hl.startsWith('zh') ? '我的' : 'You';
      if (this.signedIn) {
        let ownChannelPath = '';
        try {
          const acc = await yt.account.getInfo();
          const items = acc?.contents?.contents || [];
          const item = items.find(it => it?.is_selected === true) || items[0];
          const accName = textOf(item?.account_name);
          const accHandle = textOf(item?.channel_handle);
          const accPhoto = bestThumb(item?.account_photo);
          if (accName) title = accName;
          if (accHandle && accHandle !== 'N/A') {
            subtitle = accHandle;
            const normHandle = accHandle.startsWith('@') ? accHandle : `@${accHandle}`;
            ownChannelPath = `/${normHandle}`;
          }
          if (accPhoto) avatar = accPhoto;
        } catch (_) {}
        if (ownChannelPath) {
          links.push({ title: title || ownChannelPath, path: ownChannelPath, avatar });
        }
        links.push(
          { title: '观看历史', path: '/feed/history', avatar: '' },
          { title: '稍后观看', path: '/playlist?list=WL', avatar: '' },
          { title: '赞过的视频', path: '/playlist?list=LL', avatar: '' }
        );
        try {
          const lib = await yt.getLibrary();
          for (const pl of (lib.playlists?.contents || [])) {
            const pid = pl?.id || pl?.content_id;
            if (pid && pid !== 'WL' && pid !== 'LL') {
              links.push({
                title: textOf(pl.title || pl.metadata?.title) || 'Playlist',
                path: `/playlist?list=${pid}`,
                avatar: bestThumb(pl.thumbnails || pl.content_image?.primary_thumbnail?.image || pl.content_image?.image)
              });
            }
          }
        } catch (_) {}
      }
    } else if (cleanPath.startsWith('/playlist?list=')) {
      const listId = cleanPath.slice('/playlist?list='.length).split('&')[0];
      const pl = await yt.getPlaylist(listId);
      this._putBounded(this.browseContinuations, cacheKey, { value: pl, mode: 'videos', at: Date.now() }, MAX_BROWSE_CONTINUATIONS);
      title = textOf(pl.info?.title) || 'Playlist';
      subtitle = textOf(pl.info?.total_items || pl.info?.views);
      description = textOf(pl.info?.description);
      avatar = bestThumb(pl.info?.thumbnails);
      const plNodes = this._extractFeedNodes(pl);
      collectCardsFromArray(pl.videos?.length ? pl.videos : plNodes, seen, cards, false, 60);
      hasMore = Boolean(pl?.has_continuation);
    } else {
      const tabSuffixMatch = /^(.*)\/(videos|shorts|streams|live|playlists|featured|releases|podcasts)\/?$/i.exec(cleanPath);
      const basePath = (tabSuffixMatch ? tabSuffixMatch[1] : cleanPath).replace(/\/+$/, '');
      const requestedTab = tabSuffixMatch ? tabSuffixMatch[2].toLowerCase() : 'default';
      const browseId = await this._resolveChannelBrowseId(yt, basePath || cleanPath);
      if (browseId) {
        const channel = await yt.getChannel(browseId);
        const headerInfo = extractChannelHeaderInfo(channel, basePath);
        title = headerInfo.title;
        subtitle = headerInfo.subtitle;
        description = headerInfo.description;
        avatar = headerInfo.avatar;

        const isZh = String(hl || '').toLowerCase().startsWith('zh');
        const tabBase = basePath || `/channel/${browseId}`;
        const videosTabPath = requestedTab === 'videos' ? `${tabBase}/videos` : tabBase;
        if (channel.has_videos) {
          tabs.push({ title: isZh ? '视频' : 'Videos', path: videosTabPath, avatar: '', selected: requestedTab === 'default' || requestedTab === 'videos' });
        }
        if (channel.has_shorts) {
          tabs.push({ title: 'Shorts', path: `${tabBase}/shorts`, avatar: '', selected: requestedTab === 'shorts' });
        }
        if (channel.has_live_streams) {
          tabs.push({ title: isZh ? '直播' : 'Live', path: `${tabBase}/streams`, avatar: '', selected: requestedTab === 'streams' || requestedTab === 'live' });
        }
        if (channel.has_playlists) {
          tabs.push({ title: isZh ? '播放列表' : 'Playlists', path: `${tabBase}/playlists`, avatar: '', selected: requestedTab === 'playlists' });
        }
        tabs.push({ title: isZh ? '首页' : 'Home', path: `${tabBase}/featured`, avatar: '', selected: requestedTab === 'featured' });

        let activeFeed = null;
        let activeMode = 'videos';
        const loadTab = async (tabName) => {
          if (tabName === 'shorts' && channel.has_shorts) {
            activeMode = 'shorts';
            return await channel.getShorts();
          }
          if ((tabName === 'streams' || tabName === 'live') && channel.has_live_streams) {
            activeMode = 'videos';
            return await channel.getLiveStreams();
          }
          if (tabName === 'playlists' && channel.has_playlists) {
            activeMode = 'playlists';
            return await channel.getPlaylists();
          }
          if (tabName === 'featured') {
            activeMode = 'videos';
            return await channel.getHome();
          }
          if (channel.has_videos) {
            activeMode = 'videos';
            return await channel.getVideos();
          }
          if (channel.has_shorts) {
            activeMode = 'shorts';
            return await channel.getShorts();
          }
          activeMode = 'videos';
          return await channel.getHome();
        };

        try {
          activeFeed = await loadTab(requestedTab);
        } catch (_) {
          activeFeed = channel;
        }

        const extractFromTab = (feedObj, mode) => {
          if (!feedObj) return;
          const nodes = this._extractFeedNodes(feedObj);
          if (mode === 'playlists') {
            collectPlaylistCards(feedObj.playlists?.length ? feedObj.playlists : nodes, seen, cards, 48);
          } else {
            collectCardsFromArray(nodes.length ? nodes : (feedObj.videos || []), seen, cards, mode === 'shorts', 48);
          }
        };

        extractFromTab(activeFeed, activeMode);

        // Fallback if default Videos tab yielded 0 items (e.g. Shorts-only or Featured-only channel)
        if (cards.length === 0 && (requestedTab === 'default' || requestedTab === 'videos')) {
          if (activeMode !== 'shorts' && channel.has_shorts) {
            try {
              const sTab = await channel.getShorts();
              extractFromTab(sTab, 'shorts');
              if (cards.length > 0) {
                activeFeed = sTab;
                activeMode = 'shorts';
              }
            } catch (_) {}
          }
          if (cards.length === 0) {
            try {
              const hTab = await channel.getHome();
              extractFromTab(hTab, 'videos');
              if (cards.length > 0) {
                activeFeed = hTab;
                activeMode = 'videos';
              }
            } catch (_) {}
          }
        }

        if (activeMode !== 'playlists' && title) {
          for (const c of cards) {
            if (!c.author) c.author = title;
            if (!c.avatar && avatar) c.avatar = avatar;
          }
        }
        if (activeFeed?.has_continuation) {
          this._putBounded(
            this.browseContinuations,
            cacheKey,
            { value: activeFeed, mode: activeMode, channelTitle: title, channelAvatar: avatar, at: Date.now() },
            MAX_BROWSE_CONTINUATIONS
          );
          hasMore = true;
        }
      }
    }

    return {
      title,
      subtitle,
      description,
      avatar,
      signedIn: this.signedIn,
      ready: true,
      cards,
      links,
      tabs,
      hasMore
    };
  }

  async getWatchDetails({ id, hl = 'en', gl = 'US' }) {
    if (!VIDEO_ID_RE.test(id || '')) {
      throw new Error('Invalid video ID');
    }
    const cacheKey = `watch|${id}|${hl}|${gl}`;
    const cached = this.watchCache.get(cacheKey);
    if (cached && Date.now() - cached.at < WATCH_CACHE_TTL_MS) {
      return cached.data;
    }
    if (this.watchInFlight.has(cacheKey)) {
      return await this.watchInFlight.get(cacheKey);
    }
    const task = (async () => {
    // Kick off 1-shot fast initial comments in parallel with yt.getInfo(id) instead of serially after it.
    const commentsPromise = this.getCommentsPage({ videoId: id, continuation: '', hl, gl }).catch(() => null);
    const yt = await this._getClient(hl, gl);
    let infoTimer = null;
    const info = await Promise.race([
      yt.getInfo(id).finally(() => {
        if (infoTimer) clearTimeout(infoTimer);
      }),
      new Promise((_, reject) => {
        infoTimer = setTimeout(() => reject(new Error('watch_info_timeout')), 12_000);
        if (infoTimer.unref) infoTimer.unref();
      })
    ]);
    const basic = info.basic_info || {};
    const primary = info.primary_info || {};
    const secondary = info.secondary_info || {};

    const related = [];
    const seen = new Set([id]);
    collectCardsFromArray(info.watch_next_feed || [], seen, related, false, 30);

    let comments = [];
    let commentCount = '';
    let commentsContinuation = '';
    let commentsHasMore = false;
    let canComment = this.signedIn;
    const rawNext = info?.page || null;
    try {
      // Bound wait on initial comments so slow comments never hold back watch title/description/likes/related.
      let graceTimer = null;
      const gracePromise = new Promise((resolve) => {
        graceTimer = setTimeout(() => resolve(null), 1_800);
      });
      const initialComments = await Promise.race([
        commentsPromise.finally(() => {
          if (graceTimer) clearTimeout(graceTimer);
        }),
        gracePromise
      ]);
      if (initialComments) {
        comments = initialComments.comments;
        commentCount = initialComments.commentCount;
        commentsContinuation = initialComments.continuation;
        commentsHasMore = initialComments.hasMore;
        canComment = initialComments.canComment;
      }
    } catch (_) {}

    let liked = false;
    let disliked = false;
    try {
      const topBtns = primary?.menu?.top_level_buttons || [];
      for (const b of topBtns) {
        if (b?.like_button?.is_liked === true || b?.is_liked === true) liked = true;
        if (b?.dislike_button?.is_disliked === true || b?.is_disliked === true) disliked = true;
      }
      if (!liked && !disliked && rawNext) {
        const muts = rawNext?.frameworkUpdates?.entityBatchUpdate?.mutations || [];
        for (const m of muts) {
          const ls = m?.payload?.likeStatusEntity?.likeStatus;
          if (ls === 'LIKE') liked = true;
          else if (ls === 'DISLIKE') disliked = true;
        }
      }
    } catch (_) {}

    const channelId = String(basic.channel_id || secondary?.owner?.author?.id || '');
    const data = {
      title: String(basic.title || textOf(primary.title) || ''),
      channel: String(basic.author || textOf(secondary.owner?.author?.name) || ''),
      channelId,
      channelAvatar: bestThumb(secondary.owner?.author?.thumbnails),
      channelPath: channelPathFromAuthor(secondary.owner?.author) || (channelId ? `/channel/${channelId}` : ''),
      description: String(basic.short_description || textOf(secondary.description) || ''),
      subscribed: Boolean(secondary.subscribe_button?.subscribed),
      disliked,
      liveChat: Boolean(basic.is_live),
      related,
      views: textOf(primary.view_count?.short_view_count || primary.view_count?.view_count || (basic.view_count ? `${basic.view_count}` : '')),
      likes: textOf(primary.menu?.top_level_buttons?.[0]?.like_button?.like_count || (basic.like_count ? `${basic.like_count}` : '')),
      liked,
      videoAspect: 16 / 9,
      commentCount,
      commentNotice: '',
      comments,
      commentsContinuation,
      commentsHasMore,
      canComment,
      signedIn: this.signedIn
    };

    this.watchCache.set(cacheKey, { at: Date.now(), data });
    this._trimCache(this.watchCache);
    return data;
    })().finally(() => {
      if (this.watchInFlight.get(cacheKey) === task) {
        this.watchInFlight.delete(cacheKey);
      }
    });
    this.watchInFlight.set(cacheKey, task);
    return await task;
  }

  async _getInternalCaptionCatalog(id, hl = 'zh-CN', gl = 'US') {
    if (!VIDEO_ID_RE.test(id || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanHl = String(hl || 'zh-CN').trim() || 'zh-CN';
    const cleanGl = String(gl || 'US').trim() || 'US';
    const cacheKey = `capcat|${id}|${cleanHl}|${cleanGl}`;
    const cached = this._getUnexpired(this.captionCatalogCache, cacheKey, CAPTION_CATALOG_TTL_MS)
      || this._getUnexpired(this.captionCatalogCache, `capcat|${id}|*|*`, CAPTION_CATALOG_TTL_MS);
    if (cached?.data) {
      return cached.data;
    }
    if (this.captionCatalogInFlight.has(cacheKey)) {
      return await this.captionCatalogInFlight.get(cacheKey);
    }
    const task = (async () => {
      const visitorData = await this.fastTvSolver._ensureVisitorData(false).catch(() => '');
      const catalog = await fetchCaptionCatalogFromYouTube({
        videoId: id,
        hl: cleanHl,
        gl: cleanGl,
        visitorData,
        cookieHeader: this.cookieHeader,
      });
      this._putBounded(this.captionCatalogCache, cacheKey, { at: Date.now(), data: catalog }, MAX_CAPTION_CATALOG_ENTRIES);
      return catalog;
    })().finally(() => {
      if (this.captionCatalogInFlight.get(cacheKey) === task) {
        this.captionCatalogInFlight.delete(cacheKey);
      }
    });
    this.captionCatalogInFlight.set(cacheKey, task);
    return await task;
  }

  async getCaptionCatalog({ id, hl = 'zh-CN', gl = 'US' }) {
    const catalog = await this._getInternalCaptionCatalog(id, hl, gl);
    return {
      videoId: id,
      tracks: (catalog.tracks || []).map((t) => ({
        vssId: t.vssId,
        langCode: t.langCode,
        name: t.name,
        kind: t.kind,
        isAuto: Boolean(t.isAuto),
        isTranslatable: t.isTranslatable !== false,
      })),
      translationLanguages: catalog.translationLanguages || [],
    };
  }

  async getCaptionCues({ id, vssId = '', lang = '', tlang = '', hl = 'zh-CN', gl = 'US' }) {
    if (!VIDEO_ID_RE.test(id || '')) {
      throw new Error('Invalid video ID');
    }
    const cleanVss = String(vssId || '').trim();
    const cleanLang = String(lang || '').trim();
    const cleanTlang = String(tlang || '').trim();
    const catalog = await this._getInternalCaptionCatalog(id, hl, gl);
    const tracks = Array.isArray(catalog?.tracks) ? catalog.tracks : [];
    if (tracks.length === 0) {
      return {
        videoId: id,
        vssId: '',
        langCode: '',
        name: '',
        isAuto: false,
        tlang: cleanTlang,
        translatedBy: 'none',
        cues: [],
      };
    }

    let selected = null;
    if (cleanVss) {
      selected = tracks.find((t) => t.vssId === cleanVss) || null;
    }
    if (!selected && cleanLang) {
      const lower = cleanLang.toLowerCase();
      selected =
        tracks.find((t) => !t.isAuto && t.langCode.toLowerCase() === lower) ||
        tracks.find((t) => t.langCode.toLowerCase() === lower) ||
        tracks.find((t) => t.langCode.toLowerCase().startsWith(lower.split('-')[0])) ||
        null;
    }
    if (!selected) {
      selected = (cleanTlang ? tracks.find((t) => t.isTranslatable !== false) : null) || tracks[0];
    }

    const cueKey = `capcues|${id}|${selected.vssId}|${cleanTlang}`;
    const cached = this._getUnexpired(this.captionCueCache, cueKey, CAPTION_CUES_TTL_MS);
    if (cached?.data) {
      return { ...cached.data, fromCache: true };
    }
    if (this.captionCueInFlight.has(cueKey)) {
      return await this.captionCueInFlight.get(cueKey);
    }

    const task = (async () => {
      const { translatedBy, cues } = await fetchCaptionCuesFromTrack({
        track: selected,
        tlang: cleanTlang,
        cookieHeader: this.cookieHeader,
      });
      const result = {
        videoId: id,
        vssId: selected.vssId,
        langCode: selected.langCode,
        name: selected.name,
        isAuto: Boolean(selected.isAuto),
        tlang: cleanTlang,
        translatedBy,
        cues,
      };
      this._putBounded(this.captionCueCache, cueKey, { at: Date.now(), data: result }, MAX_CAPTION_CUES_ENTRIES);
      return { ...result, fromCache: false };
    })().finally(() => {
      this.captionCueInFlight.delete(cueKey);
    });

    this.captionCueInFlight.set(cueKey, task);
    return await task;
  }

  async translateText({ text, targetLang, sourceLang = 'auto', provider = 'google' }) {
    const p = String(provider || 'google').trim().toLowerCase();
    if (p === 'bing' || p === 'microsoft') {
      return await translateTextViaBing({ text, sourceLang, targetLang });
    }
    return await translateTextViaGoogle({ text, sourceLang, targetLang });
  }

  async _getIosClient() {
    if (!this.iosClientPromise) {
      this.iosClientPromise = Innertube.create({
        lang: 'en',
        location: 'US',
        retrieve_player: false
      }).catch((err) => {
        this.iosClientPromise = null;
        throw err;
      });
    }
    return this.iosClientPromise;
  }

  async _resolveViaVisionOs(id, cappedHeight, attempt = 0) {
    const yt = await this._getIosClient();
    const vd = yt?.session?.context?.client?.visitorData || '';
    const ua = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
    const resp = await fetch('https://www.youtube.com/youtubei/v1/player?prettyPrint=false', {
      method: 'POST',
      signal: AbortSignal.timeout(8_000),
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': ua,
        'X-YouTube-Client-Name': '101',
        'X-YouTube-Client-Version': '1.02',
        'X-Goog-Visitor-Id': vd
      },
      body: JSON.stringify({
        videoId: id,
        context: {
          client: {
            clientName: 'VISIONOS',
            clientVersion: '1.02',
            deviceMake: 'Apple',
            deviceModel: 'RealityDevice17,1',
            osName: 'visionOS',
            osVersion: '26.5.23O471',
            visitorData: vd,
            hl: 'en',
            gl: 'US'
          }
        },
        contentCheckOk: true,
        racyCheckOk: true
      })
    });
    if (!resp.ok) {
      try { await resp.body?.cancel(); } catch {}
      // Bad/expired visitorData causes HTTP 400 on VISIONOS (~25% of fresh sessions); rotate once.
      this.iosClientPromise = null;
      if (attempt < 2) {
        return await this._resolveViaVisionOs(id, cappedHeight, attempt + 1);
      }
      return null;
    }
    const data = await resp.json();
    if (data?.playabilityStatus?.status !== 'OK') {
      if (attempt < 1 && data?.playabilityStatus?.status === 'LOGIN_REQUIRED') {
        this.iosClientPromise = null;
        return await this._resolveViaVisionOs(id, cappedHeight, attempt + 1);
      }
      return null;
    }
    const sd = data.streamingData || {};
    const vdInfo = data.videoDetails || {};
    const adaptive = Array.isArray(sd.adaptiveFormats) ? sd.adaptiveFormats : [];
    const muxed = Array.isArray(sd.formats) ? sd.formats : [];

    const audioList = adaptive
      .filter(f => f?.url && typeof f.mimeType === 'string' && f.mimeType.startsWith('audio/'))
      .sort((a, b) => {
        const aMp4 = a.mimeType.startsWith('audio/mp4') ? 1 : 0;
        const bMp4 = b.mimeType.startsWith('audio/mp4') ? 1 : 0;
        if (aMp4 !== bMp4) return bMp4 - aMp4;
        return Number(b.bitrate || 0) - Number(a.bitrate || 0);
      });
    const bestAudio = audioList[0] || null;

    const videoByHeight = new Map();
    for (const f of adaptive) {
      if (!f?.url || typeof f.mimeType !== 'string' || !f.mimeType.startsWith('video/') || !f.height) continue;
      const h = Number(f.height);
      const isAvc = /avc1/i.test(f.mimeType);
      const score = (isAvc ? 10000 : 0) + Number(f.fps || 30) * 10 + Number(f.bitrate || 0) / 10000;
      const prev = videoByHeight.get(h);
      if (!prev || score > prev.score) {
        videoByHeight.set(h, { format: f, score });
      }
    }

    const bestMuxed = muxed
      .filter(f => f?.url && f.height)
      .sort((a, b) => Number(b.height || 0) - Number(a.height || 0))[0] || null;

    const heights = Array.from(videoByHeight.keys()).sort((a, b) => b - a);
    const qualityList = heights.map((h) => {
      const vf = videoByHeight.get(h).format;
      return {
        height: h,
        width: Number(vf.width || 0),
        fps: Number(vf.fps || 30),
        label: `${h}p${Number(vf.fps || 0) >= 50 ? Math.round(Number(vf.fps)) : ''}`,
        videoUrl: vf.url,
        audioUrl: bestAudio?.url || '',
        isHls: false,
        vcodec: String(vf.mimeType || ''),
        acodec: String(bestAudio?.mimeType || '')
      };
    });

    const chosen = qualityList.find(q => q.height <= cappedHeight) || qualityList[qualityList.length - 1] || null;
    const isLiveNow = data?.microformat?.playerMicroformatRenderer?.liveBroadcastDetails?.isLiveNow === true;
    const isLive = Boolean(vdInfo.isLive || isLiveNow || (vdInfo.isLiveContent && Number(vdInfo.lengthSeconds || 0) === 0));
    const hlsUrl = isLive ? String(sd.hlsManifestUrl || '') : '';
    if (isLive && !hlsUrl) {
      return null;
    }
    if (!hlsUrl && !chosen?.videoUrl && !bestMuxed?.url) {
      return null;
    }

    const width = Number(chosen?.width || 0);
    const height = Number(chosen?.height || bestMuxed?.height || 0);
    const aspect = width > 0 && height > 0 ? width / height : (16 / 9);

    const tracking = data?.playbackTracking || {};
    const playbackTrackingUrl = safeStatsTrackingUrl(tracking?.videostatsPlaybackUrl?.baseUrl);
    const watchtimeTrackingUrl = safeStatsTrackingUrl(tracking?.videostatsWatchtimeUrl?.baseUrl);

    return {
      id,
      title: String(vdInfo.title || ''),
      channel: String(vdInfo.author || ''),
      durationSec: Number(vdInfo.lengthSeconds || 0),
      isLive,
      hlsUrl,
      videoUrl: chosen?.videoUrl || '',
      audioUrl: chosen?.audioUrl || bestAudio?.url || '',
      videoIsHls: false,
      hlsAudioUrl: '',
      muxedUrl: bestMuxed?.url || '',
      height,
      aspect,
      formats: qualityList.slice(0, 8),
      playbackTrackingUrl,
      watchtimeTrackingUrl,
      resolvedBy: 'innertube-visionos',
      resolvedAt: Date.now()
    };
  }

  async _withYtDlpLock(fn) {
    this.ytDlpQueueDepth = (this.ytDlpQueueDepth || 0);
    if (this.ytDlpQueueDepth >= 4) {
      throw new Error('yt_dlp_queue_busy');
    }
    this.ytDlpQueueDepth += 1;
    const prev = this.ytDlpQueue;
    let release;
    this.ytDlpQueue = new Promise((resolve) => { release = resolve; });
    try {
      await prev;
      return await fn();
    } finally {
      this.ytDlpQueueDepth = Math.max(0, this.ytDlpQueueDepth - 1);
      release();
    }
  }

  _spawnYtDlpJson(args, timeoutMs = 25_000, maxBytes = 16 * 1024 * 1024) {
    return new Promise((resolve, reject) => {
      const child = spawn('yt-dlp', args, {
        detached: true,
        stdio: ['ignore', 'pipe', 'pipe'],
        env: { ...process.env, NODE_OPTIONS: '--max-old-space-size=128' },
      });
      const chunks = [];
      let total = 0;
      let settled = false;
      const killTree = (sig) => {
        try { if (child.pid) process.kill(-child.pid, sig); } catch {
          try { child.kill(sig); } catch {}
        }
      };
      const abortChild = (err) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        killTree('SIGTERM');
        const hard = setTimeout(() => {
          if (child.exitCode === null && child.signalCode === null) killTree('SIGKILL');
        }, 2000);
        if (hard.unref) hard.unref();
        reject(err);
      };
      const timer = setTimeout(() => abortChild(new Error('yt_dlp_timeout')), timeoutMs);
      child.stdout.on('data', (c) => {
        total += c.length;
        if (total > maxBytes) {
          abortChild(new Error('yt_dlp_stdout_overflow'));
          return;
        }
        chunks.push(c);
      });
      child.stderr.resume();
      child.on('error', (err) => abortChild(err));
      child.on('close', (code) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (code !== 0) {
          reject(new Error(`yt_dlp_exit_${code}`));
          return;
        }
        try {
          resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
        } catch (e) {
          reject(e);
        }
      });
    });
  }

  async resolveStream({ id, maxHeight = 1080, fastOnly = false, forceRefresh = false }) {
    if (!VIDEO_ID_RE.test(id || '')) {
      throw new Error('Invalid video ID');
    }
    const cappedHeight = Math.max(144, Math.min(2160, Number(maxHeight) || 1080));
    const cacheKey = `stream|${id}`;
    if (forceRefresh) {
      this.streamCache.delete(cacheKey);
    } else {
      const cached = this.streamCache.get(cacheKey);
      const ttl = cached?.data?.isLive ? LIVE_STREAM_CACHE_TTL_MS : STREAM_CACHE_TTL_MS;
      if (cached && Date.now() - cached.at < ttl) {
        return { ...this._projectStreamForHeight(cached.data, cappedHeight), fromCache: true };
      }
    }

    const inFlightKey = fastOnly ? `${cacheKey}|fast` : cacheKey;
    if (!forceRefresh && this.streamInFlight.has(cacheKey)) {
      const baseData = await this.streamInFlight.get(cacheKey);
      return baseData ? { ...this._projectStreamForHeight(baseData, cappedHeight), fromCache: true } : null;
    }
    if (!forceRefresh && fastOnly && this.streamInFlight.has(inFlightKey)) {
      const baseData = await this.streamInFlight.get(inFlightKey);
      return baseData ? { ...this._projectStreamForHeight(baseData, cappedHeight), fromCache: true } : null;
    }

    const resolveTask = (async () => {
      const isUsableStream = (r) => Boolean(r && (r.isLive ? r.hlsUrl : (r.hlsUrl || (r.videoUrl && r.audioUrl) || r.muxedUrl)));
      const solverMeta = { visionOsTried: false };
      // 1. Primary ultra-fast path (~60-180ms): in-process multi-client cascade
      //    (authenticated TV_DOWNGRADED -> cookieless VISIONOS -> TV_SAMSUNG -> WEB_CREATOR -> IOS)
      try {
        const fastRes = await this.fastTvSolver.resolve(id, cappedHeight, this.cookieHeader, solverMeta);
        if (isUsableStream(fastRes)) {
          this.streamCache.set(cacheKey, { at: Date.now(), data: fastRes });
          this._trimCache(this.streamCache);
          return fastRes;
        }
      } catch (err) {
        console.error('[FAST_TV_ERR]', id, err?.message || err);
      }

      // 2. Secondary fast path (~180ms): cookieless VISIONOS only when FastTvSolver did not already try or cool it down.
      //    Uses short progressive backoff (30s -> 60s -> 120s) instead of a 15-minute unconditional block.
      const visionCooledInSolver = this.fastTvSolver?._isClientCooledDown?.('VISIONOS') === true;
      if (!solverMeta.visionOsTried && !visionCooledInSolver && Date.now() >= this.visionOsBlockedUntil) {
        try {
          const fastData = await this._resolveViaVisionOs(id, cappedHeight);
          if (isUsableStream(fastData)) {
            this.visionOsFailureCount = 0;
            this.streamCache.set(cacheKey, { at: Date.now(), data: fastData });
            this._trimCache(this.streamCache);
            return fastData;
          }
          const fails = (this.visionOsFailureCount || 0) + 1;
          this.visionOsFailureCount = fails;
          const backoffMs = Math.min(120_000, 30_000 * Math.pow(2, fails - 1));
          this.visionOsBlockedUntil = Date.now() + backoffMs;
        } catch (err) {
          console.error('[VISIONOS_ERR]', id, err?.message || err);
          const fails = (this.visionOsFailureCount || 0) + 1;
          this.visionOsFailureCount = fails;
          const backoffMs = Math.min(120_000, 30_000 * Math.pow(2, fails - 1));
          this.visionOsBlockedUntil = Date.now() + backoffMs;
        }
      }

      if (fastOnly) {
        return null;
      }

      // 3. Last-resort fallback: serialized yt-dlp (max 1 concurrent subprocess so traffic never starves CPU)
      const ytDlpDeadline = Date.now() + 14_000;
      const runYtDlp = (useCookies) => this._withYtDlpLock(async () => {
        const remainingMs = ytDlpDeadline - Date.now();
        if (remainingMs < 2_500) {
          throw new Error('yt_dlp_timeout');
        }
        const args = [
          '--js-runtimes', 'node',
          '--dump-single-json',
          '--no-warnings',
          '--no-playlist',
          '--no-check-certificates',
          '--ignore-no-formats-error',
          '--skip-download'
        ];
        let tmpCookiePath = '';
        if (useCookies && this.signedIn && this.cookieHeader) {
          tmpCookiePath = path.join(os.tmpdir(), `qtube-ytdlp-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}.txt`);
          atomicWriteFileSync(tmpCookiePath, cookieStringToNetscape(this.cookieHeader), 0o600);
          args.push('--cookies', tmpCookiePath);
        }
        if (process.env.UPSTREAM_PROXY) {
          args.push('--proxy', process.env.UPSTREAM_PROXY);
        }
        args.push(`https://www.youtube.com/watch?v=${id}`);
        try {
          return await this._spawnYtDlpJson(args, Math.min(10_000, remainingMs), MEM_BUDGET.ytDlpMaxBytes);
        } finally {
          if (tmpCookiePath) {
            try { fs.unlinkSync(tmpCookiePath); } catch (_) {}
          }
        }
      });

      let info;
      const hasPlayableFormats = (obj) => Array.isArray(obj?.formats) &&
        obj.formats.some(f => f?.url && /^https:\/\//.test(f.url) && f.vcodec && f.vcodec !== 'none');

      const firstUseCookies = this.signedIn && Boolean(this.cookieHeader);
      try {
        info = await runYtDlp(firstUseCookies);
        if (!hasPlayableFormats(info)) {
          info = await runYtDlp(!firstUseCookies);
        }
      } catch (err) {
        if (String(err?.message || '').includes('yt_dlp_timeout')) {
          throw err;
        }
        info = await runYtDlp(!firstUseCookies);
      }
      const formats = Array.isArray(info?.formats) ? info.formats : [];

      const hlsAudioStreams = formats
        .filter(f => f?.url && f.vcodec === 'none' && f.acodec && f.acodec !== 'none' &&
          /^https:\/\//.test(f.url) && (f.protocol === 'm3u8_native' || f.url.includes('hls_playlist') || f.url.includes('.m3u8')))
        .sort((a, b) => Number(b.abr || b.tbr || 0) - Number(a.abr || a.tbr || 0));
      const bestHlsAudio = hlsAudioStreams[0] || null;

      const audioStreams = formats
        .filter(f => f?.url && f.vcodec === 'none' && f.acodec && f.acodec !== 'none' &&
          /^https:\/\//.test(f.url) && f.protocol !== 'm3u8_native' && !f.url.includes('hls_playlist'))
        .sort((a, b) => {
          const aAac = /mp4a|aac/i.test(String(a.acodec)) ? 1 : 0;
          const bAac = /mp4a|aac/i.test(String(b.acodec)) ? 1 : 0;
          if (aAac !== bAac) return bAac - aAac;
          return Number(b.abr || b.tbr || 0) - Number(a.abr || a.tbr || 0);
        });
      const bestAudio = audioStreams[0] || bestHlsAudio || null;

      const videoByHeight = new Map();
      for (const f of formats) {
        if (!f?.url || !/^https:\/\//.test(f.url)) continue;
        if (!f.vcodec || f.vcodec === 'none' || !f.height) continue;
        if (f.acodec && f.acodec !== 'none') continue;
        const h = Number(f.height);
        const isHls = f.protocol === 'm3u8_native' || f.url.includes('hls_playlist') || f.url.includes('.m3u8');
        const isAvc = /avc1|h264/i.test(String(f.vcodec));
        const isVp9 = /vp9|vp09/i.test(String(f.vcodec));
        const isHdr = /vp09\.02|av01\.\d+\.\d+[mMhH]\.10|hdr/i.test(String(f.vcodec)) || /smpte|arib|bt2020|hlg/i.test(String(f.dynamic_range || ''));
        // Prefer progressive/DASH MP4 over separate HLS VOD playlists (which add manifest indirection
        // and hurt start/seek latency); keep HLS VOD strictly as fallback when no non-HLS stream exists.
        const nonHlsBonus = !isHls ? 50000 : 0;
        const codecBonus = isAvc ? 10000 : (isVp9 ? 5000 : 0);
        const hdrPenalty = isHdr ? -5000 : 0;
        const score = nonHlsBonus + codecBonus + hdrPenalty + Number(f.fps || 30) * 10 + Number(f.tbr || 0) / 1000;
        const prev = videoByHeight.get(h);
        if (!prev || score > prev.score) {
          videoByHeight.set(h, { format: f, score, isHls });
        }
      }

      const muxedStreams = formats
        .filter(f => f?.url && /^https:\/\//.test(f.url) && f.vcodec && f.vcodec !== 'none' && f.acodec && f.acodec !== 'none')
        .sort((a, b) => Number(b.height || 0) - Number(a.height || 0));
      const bestMuxed = muxedStreams[0] || null;

      const heights = Array.from(videoByHeight.keys()).sort((a, b) => b - a);
      const qualityList = heights.map((h) => {
        const entry = videoByHeight.get(h);
        const vf = entry.format;
        const matchedAudio = entry.isHls && bestHlsAudio ? bestHlsAudio : bestAudio;
        return {
          height: h,
          width: Number(vf.width || 0),
          fps: Number(vf.fps || 30),
          label: `${h}p${Number(vf.fps || 0) >= 50 ? Math.round(Number(vf.fps)) : ''}`,
          videoUrl: vf.url,
          audioUrl: matchedAudio?.url || '',
          isHls: entry.isHls,
          vcodec: String(vf.vcodec || ''),
          acodec: String(matchedAudio?.acodec || '')
        };
      });

      const chosen = qualityList.find(q => {
        const effectiveDim = (q.width > 0 && q.height > 0) ? Math.min(q.width, q.height) : q.height;
        return effectiveDim <= cappedHeight;
      }) || qualityList[qualityList.length - 1] || null;
      const isLive = Boolean(info.is_live);
      const hlsUrl = isLive
        ? (info.manifest_url || formats.find(f => f?.url && /m3u8/.test(String(f.protocol || f.url)))?.url || '')
        : '';

      const width = Number(chosen?.width || info.width || 0);
      const height = Number(chosen?.height || info.height || 0);
      const aspect = width > 0 && height > 0 ? width / height : (16 / 9);

      const data = {
        id,
        title: String(info.title || ''),
        channel: String(info.uploader || info.channel || ''),
        durationSec: Number(info.duration || 0),
        isLive,
        hlsUrl,
        videoUrl: chosen?.videoUrl || '',
        audioUrl: chosen?.audioUrl || bestAudio?.url || '',
        videoIsHls: Boolean(chosen?.isHls),
        hlsAudioUrl: bestHlsAudio?.url || '',
        muxedUrl: bestMuxed?.url || '',
        height,
        aspect,
        formats: qualityList.slice(0, 8),
        resolvedBy: 'yt-dlp',
        resolvedAt: Date.now()
      };

      this.streamCache.set(cacheKey, { at: Date.now(), data });
      this._trimCache(this.streamCache);
      return data;
    })().finally(() => {
      this.streamInFlight.delete(inFlightKey);
    });

    this.streamInFlight.set(inFlightKey, resolveTask);
    const resolved = await resolveTask;
    if (!resolved) {
      return null;
    }
    const projected = this._projectStreamForHeight(resolved, cappedHeight);
    // Warm initial VOD video/audio head bytes into RAM in background while manifest returns to client.
    if (!fastOnly && !projected.isLive && !projected.videoIsHls) {
      const vTarget = projected.videoUrl || projected.muxedUrl || '';
      const aTarget = projected.videoUrl ? (projected.audioUrl || '') : '';
      if (vTarget) {
        void warmMediaHead(vTarget, this.cookieHeader, 512 * 1024).catch(() => {});
      }
      if (aTarget) {
        void warmMediaHead(aTarget, this.cookieHeader, 256 * 1024).catch(() => {});
      }
    }
    return { ...projected, fromCache: false };
  }

  getStatus() {
    return {
      signedIn: this.signedIn,
      ytDlpVersion: this.ytDlpVersion,
      feedCacheEntries: this.feedCache.size,
      watchCacheEntries: this.watchCache.size,
      streamCacheEntries: this.streamCache.size,
      continuationCacheEntries:
        this.homeContinuations.size +
        this.shortsContinuations.size +
        this.searchContinuations.size +
        this.browseContinuations.size,
      lastError: this.lastError
    };
  }
}
