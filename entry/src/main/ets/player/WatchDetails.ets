import { HomeCard } from '../feed/HomeSnapshot';
import { MESSAGE_RUNS_SCRIPT, MessageRun } from './MessageRuns';

export interface WebComment {
  id: string;
  avatar: string;
  repliesLabel: string;
  liked: boolean;
  disliked: boolean;
  author: string;
  message: string;
  runs?: MessageRun[];
  date: string;
  likes: string;
}

export interface RelatedVideo extends HomeCard {}

export interface WatchDetails {
  title: string;
  channel: string;
  channelAvatar: string;
  channelPath: string;
  description: string;
  subscribed: boolean;
  disliked: boolean;
  liveChat: boolean;
  related: RelatedVideo[];
  views: string;
  likes: string;
  liked: boolean;
  videoAspect: number;
  commentCount: string;
  commentNotice: string;
  comments: WebComment[];
}

const WATCH_DOM = `
(() => {
  const videoId = VIDEO_ID;
  if (location.origin !== 'https://www.youtube.com' || location.pathname !== '/watch'
      || new URLSearchParams(location.search).get('v') !== videoId) return '';
  const label = (node, limit = 240) => (node?.innerText || node?.textContent || '').trim().slice(0, limit);
  const visibleButton = selector => {
    const buttons = [...document.querySelectorAll(selector)];
    return buttons.find(button => button.getBoundingClientRect().width > 0) || buttons[0];
  };
  const like = visibleButton('ytd-watch-metadata #top-level-buttons-computed like-button-view-model button')
    || visibleButton('ytd-watch-metadata like-button-view-model button');
  const dislike = visibleButton('ytd-watch-metadata #top-level-buttons-computed dislike-button-view-model button')
    || visibleButton('ytd-watch-metadata dislike-button-view-model button');
  const subscribe = document.querySelector('ytd-watch-metadata ytd-subscribe-button-renderer');
  const subscribeButton = subscribe?.querySelector('button, [role="button"]');
  const subscribed = subscribe?.hasAttribute('subscribed') || Boolean(subscribe?.querySelector('[subscribed]'));
  const normalizeAvatarUrl = raw => {
    const s = typeof raw === 'string' ? raw.trim() : '';
    if (!s) return '';
    const src = s.startsWith('//') ? ('https:' + s) : s;
    return /^https:\\/\\/(?:yt[0-9]*\\.googleusercontent\\.com|yt[0-9]*\\.ggpht\\.com|lh[0-9]+\\.googleusercontent\\.com|ci[0-9]+\\.googleusercontent\\.com)\\//i.test(src) ? src : '';
  };
  const avatar = image => {
    if (!image) return '';
    const candidates = [
      image.currentSrc,
      image.src,
      image.getAttribute?.('src'),
      image.getAttribute?.('data-src'),
      image.getAttribute?.('data-thumb'),
      image.getAttribute?.('data-lazy-src')
    ];
    for (const c of candidates) {
      const normalized = normalizeAvatarUrl(c);
      if (normalized) return normalized;
    }
    return '';
  };
  const signedIn = window.ytcfg?.get?.('LOGGED_IN') === true;
  ${MESSAGE_RUNS_SCRIPT}
  COMMENT_TOOLS
  ACTION
})();
`;

const COMMENT_TOOLS = `
  const safeUrl = (href, base) => {
    if (!href) return null;
    try {
      return base ? new URL(href, base) : new URL(href);
    } catch (_) {
      return null;
    }
  };
  const commentId = row => {
    const link = row?.querySelector('#published-time-text a')?.href;
    return row?.data?.commentId || safeUrl(link, location.href)?.searchParams.get('lc') || '';
  };
  const rootComment = thread => thread.querySelector('#comment, ytd-comment-view-model, ytd-comment-renderer');
  const repliesFor = thread => thread.querySelector('ytd-comment-replies-renderer');
  const replyButton = replies => replies?.querySelector('#more-replies button, #more-replies-sub-thread button');
  const bestAvatarFromNode = node => {
    if (!node) return '';
    if (typeof node === 'string') return normalizeAvatarUrl(node);
    const list = Array.isArray(node) ? node
      : (Array.isArray(node.sources) ? node.sources
        : (Array.isArray(node.thumbnails) ? node.thumbnails
          : (node.image ? (Array.isArray(node.image.sources) ? node.image.sources : (Array.isArray(node.image.thumbnails) ? node.image.thumbnails : []))
            : (node.url ? [node] : []))));
    let best = '';
    let bestW = -1;
    for (const item of list) {
      const normalized = normalizeAvatarUrl(item?.url);
      if (!normalized) continue;
      const w = Number(item?.width || 0);
      if (w >= bestW) {
        bestW = w;
        best = normalized;
      }
    }
    return best;
  };
  const avatarFromPayload = (obj, depth = 0) => {
    if (!obj || typeof obj !== 'object' || depth > 2) return '';
    const direct = normalizeAvatarUrl(obj?.author?.avatarThumbnailUrl)
      || normalizeAvatarUrl(obj?.author?.avatarUrl)
      || normalizeAvatarUrl(obj?.avatarThumbnailUrl)
      || bestAvatarFromNode(obj?.authorThumbnail)
      || bestAvatarFromNode(obj?.author?.avatarThumbnail)
      || bestAvatarFromNode(obj?.author?.avatar)
      || bestAvatarFromNode(obj?.authorAvatar)
      || bestAvatarFromNode(obj?.avatar)
      || bestAvatarFromNode(obj?.avatarViewModel?.image)
      || bestAvatarFromNode(obj?.image);
    if (direct) return direct;
    return avatarFromPayload(obj?.commentEntityPayload, depth + 1)
      || avatarFromPayload(obj?.commentRenderer, depth + 1)
      || avatarFromPayload(obj?.data, depth + 1);
  };
  const commentAvatar = (row, thread) => {
    const imgs = row?.querySelectorAll?.('#author-thumbnail img, #author-avatar img, yt-avatar-shape img, yt-img-shadow img') || [];
    for (const img of imgs) {
      const found = avatar(img);
      if (found) return found;
    }
    const hosts = [
      row?.querySelector?.('#author-thumbnail yt-img-shadow, #author-avatar yt-img-shadow'),
      row?.querySelector?.('yt-avatar-shape'),
      row,
      thread
    ];
    for (const host of hosts) {
      if (!host) continue;
      const found = normalizeAvatarUrl(host.src)
        || avatarFromPayload(host.data)
        || avatarFromPayload(host.polymerController?.commentEntityPayload)
        || avatarFromPayload(host.polymerController?.data)
        || avatarFromPayload(host.polymerController)
        || avatarFromPayload(host.__data?.commentEntityPayload)
        || avatarFromPayload(host.__data?.data)
        || avatarFromPayload(host.__data);
      if (found) return found;
    }
    return '';
  };
  const readComment = (row, replies, thread) => {
    const content = row?.querySelector('#content-text');
    const runs = messageRuns(content, 4500);
    return {
      id: commentId(row),
      author: label(row?.querySelector('#author-text')),
      avatar: commentAvatar(row, thread),
      message: runs.map(run => run.text).join('').trim() || label(content, 4500),
      runs,
      date: label(row?.querySelector('#published-time-text')),
      likes: label(row?.querySelector('#vote-count-middle')),
      liked: row?.querySelector('#like-button button')?.getAttribute('aria-pressed') === 'true',
      disliked: row?.querySelector('#dislike-button button')?.getAttribute('aria-pressed') === 'true',
      repliesLabel: label(replyButton(replies))
    };
  };
  const readRows = (rows, threads) => {
    const seen = new Set();
    const data = [];
    for (const row of rows) {
      const comment = readComment(threads ? rootComment(row) : row, threads ? repliesFor(row) : undefined, threads ? row : undefined);
      if (!comment.id || (!comment.message && !comment.runs.length) || seen.has(comment.id)) continue;
      seen.add(comment.id);
      data.push(comment);
    }
    return data;
  };
`;

function watchScript(id: string, action: string): string {
  const encoded = JSON.stringify(id);
  return WATCH_DOM.replace('VIDEO_ID', () => encoded).replace('COMMENT_TOOLS', () => COMMENT_TOOLS)
    .replace('ACTION', () => action);
}

export function readWatchDetails(id: string): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    const title = label(document.querySelector('ytd-watch-metadata #title h1'))
      || document.querySelector('meta[property="og:title"]')?.content || '';
    const related = [];
    const seen = new Set([videoId]);
    for (const card of document.querySelectorAll('ytd-watch-next-secondary-results-renderer yt-lockup-view-model, '
        + 'ytd-watch-next-secondary-results-renderer ytd-compact-video-renderer')) {
      const link = card.querySelector('a[href^="/watch?"]');
      const id = safeUrl(link?.href, location.href)?.searchParams.get('v');
      const name = label(card.querySelector('.ytLockupMetadataViewModelTitle, #video-title'));
      if (!/^[A-Za-z0-9_-]{11}$/.test(id || '') || !name || seen.has(id)) continue;
      const author = label(card.querySelector('#channel-name, .ytContentMetadataViewModelMetadataText a, '
        + '.ytContentMetadataViewModelMetadataText'));
      const fields = [...card.querySelectorAll('.ytContentMetadataViewModelMetadataText, #metadata-line span')];
      const fieldTexts = fields.map(field => label(field)).filter(Boolean);
      const stats = fieldTexts.find(t => /观看|觀看|views?|回視聴|조회|vues|Aufrufe|visualizaciones|visualizzazioni|weergaven|wyświetleń|visualizações|просмотр/i.test(t))
        || fieldTexts.find(t => /[0-9]/.test(t) && t !== author) || '';
      const duration = label(card.querySelector('yt-thumbnail-overlay-time-status-renderer, .ytThumbnailOverlayBadgeViewModelBadge'), 22);
      related.push({ id, title: name, author, avatar: avatar(card.querySelector('yt-avatar-shape img, #avatar img')),
        stats, image: 'https://i.ytimg.com/vi/' + id + '/mqdefault.jpg',
        duration, shorts: false });
      seen.add(id);
      if (related.length >= 12) break;
    }
    const video = document.querySelector('ytd-watch-flexy #movie_player video');
    const playerDataMatches = window.ytInitialPlayerResponse?.videoDetails?.videoId === videoId;
    let fallbackAspect = 0;
    if (!(video?.videoWidth && video?.videoHeight) && playerDataMatches) {
      const formats = (window.ytInitialPlayerResponse?.streamingData?.adaptiveFormats || [])
        .concat(window.ytInitialPlayerResponse?.streamingData?.formats || []);
      const sized = formats.find(f => f && f.width > 0 && f.height > 0);
      if (sized) {
        fallbackAspect = sized.width / sized.height;
      }
    }
    const count = text => text?.match(/[0-9]+(?:[.,，\\s\\u00A0][0-9]+)*(?:[\\s\\u00A0]*(?:[万萬亿億千천만]|тыс\\.?|млн\\.?|млрд\\.?|Tsd\\.?|Mio\\.?|Mrd\\.?|tys\\.?|mln\\.?|mld\\.?|mila?(?![A-Za-z])|[KMB](?![A-Za-z])))?/i)?.[0] || '';
    const commentCount = label(comments?.querySelector('ytd-comments-header-renderer #count')) ||
      label(document.querySelector('ytd-comments-entry-point-header-renderer #comment-count, ' +
        'ytd-comments-entry-point-header-renderer #count'));
    const owner = document.querySelector('ytd-watch-metadata ytd-video-owner-renderer');
    const initialDataMatches = window.ytInitialData?.currentVideoEndpoint?.watchEndpoint?.videoId === videoId;
    const initialOwner = initialDataMatches ? window.ytInitialData?.contents?.twoColumnWatchNextResults?.results?.results?.contents
      ?.find(row => row.videoSecondaryInfoRenderer?.owner)?.videoSecondaryInfoRenderer?.owner?.videoOwnerRenderer : null;
    const publishedAvatar = [...(initialOwner?.thumbnail?.thumbnails || [])]
      .reverse().map(thumb => avatar({src: thumb.url})).find(Boolean) || '';
    const ownerLink = owner?.querySelector('#channel-name a, a[href^="/@"], a[href^="/channel/"]')?.href;
    const ownerPath = safeUrl(ownerLink, location.href)?.pathname ||
      initialOwner?.navigationEndpoint?.browseEndpoint?.canonicalBaseUrl ||
      (initialOwner?.navigationEndpoint?.browseEndpoint?.browseId
        ? '/channel/' + initialOwner.navigationEndpoint.browseEndpoint.browseId : '') ||
      (playerDataMatches && window.ytInitialPlayerResponse?.videoDetails?.channelId
        ? '/channel/' + window.ytInitialPlayerResponse.videoDetails.channelId : '');
    const ownerImage = [...(owner?.querySelectorAll('img') || [])].map(avatar).find(Boolean) || publishedAvatar;
    return JSON.stringify({
      title,
      videoAspect: video?.videoWidth && video?.videoHeight ? video.videoWidth / video.videoHeight : fallbackAspect,
      related,
      channelAvatar: ownerImage,
      channelPath: ownerPath,
      description: label(document.querySelector('ytd-watch-metadata #description-inline-expander #expanded '
        + 'yt-attributed-string, ytd-watch-metadata #description-inline-expander #description'), 6000) ||
        (playerDataMatches ? String(window.ytInitialPlayerResponse?.videoDetails?.shortDescription || '').slice(0, 6000) : ''),
      subscribed: Boolean(subscribed),
      disliked: dislike?.getAttribute('aria-pressed') === 'true',
      liveChat: Boolean(document.querySelector('ytd-live-chat-frame:not([hidden])')),
      channel: label(document.querySelector('ytd-watch-metadata ytd-video-owner-renderer #channel-name')),
      views: label(document.querySelector('ytd-watch-metadata ytd-watch-info-text')),
      likes: count(label(like)) || count(like?.getAttribute('aria-label')),
      liked: like?.getAttribute('aria-pressed') === 'true',
      commentCount: count(commentCount) ? commentCount : '',
      commentNotice: label(comments?.querySelector('ytd-message-renderer #message, ytd-message-renderer #text')),
      comments: readRows(comments?.querySelectorAll('ytd-comment-thread-renderer') || [], true).slice(0, 1)
    });
  `);
}

export function requestWatchComments(id: string): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    if (!comments) return false;
    comments.scrollIntoView({ block: 'start' });
    return true;
  `);
}

export interface WatchCommentsPage {
  comments: WebComment[];
  hasMore: boolean;
}

export function readWatchComments(id: string, limit: number, requestMore: boolean): string {
  return watchScript(id, `
    const comments = document.querySelector('ytd-watch-flexy ytd-comments#comments');
    if (!comments) return '';
    const section = comments.querySelector('ytd-item-section-renderer#sections');
    const next = section?.querySelector('#contents > ytd-continuation-item-renderer');
    const rows = [...(section || comments).querySelectorAll('ytd-comment-thread-renderer')];
    const parsed = readRows(rows, true);
    const hasMore = parsed.length > ${limit} || Boolean(next);
    if (${requestMore} && parsed.length < ${limit}) {
      if (next) next.scrollIntoView({ block: 'center' });
      else if (!parsed.length) comments.scrollIntoView({ block: 'start' });
    }
    return JSON.stringify({ comments: parsed.slice(0, ${limit}), hasMore });
  `);
}

export function readWatchReplies(id: string, parent: WebComment, limit: number, requestMore: boolean): string {
  return watchScript(id, `
    const thread = [...document.querySelectorAll('ytd-comments#comments ytd-comment-thread-renderer')]
      .find(row => commentId(rootComment(row)) === ${JSON.stringify(parent.id)});
    const replies = thread && repliesFor(thread);
    if (!replies) return '';
    const nodes = replies.querySelectorAll('ytd-comment-view-model, ytd-comment-renderer');
    const parsed = readRows(nodes, false);
    const next = [...replies.querySelectorAll('ytd-continuation-item-renderer')]
      .find(item => item.getClientRects().length && (item.data?.continuationEndpoint || item.querySelector('button')));
    const rawLabel = ${JSON.stringify(parent.repliesLabel)};
    const hasMultiplier = /(?:[万萬亿億千천만]|тыс\\.?|млн\\.?|млрд\\.?|Tsd\\.?|Mio\\.?|Mrd\\.?|tys\\.?|mln\\.?|mld\\.?|(?<![A-Za-z])mila?(?![A-Za-z])|(?<![A-Za-z])[KMB](?![A-Za-z]))/i.test(rawLabel);
    const labelText = rawLabel.replace(/[,.\\s\\u00A0，]/g, '');
    const advertised = /^[^0-9]*([0-9]+)[^0-9]*$/.exec(labelText);
    const total = (!hasMultiplier && advertised) ? Number(advertised[1]) : 0;
    if (${requestMore} && parsed.length < ${limit}) {
      if (next && (!total || parsed.length < total)) {
        next.scrollIntoView({ block: 'center' });
        next.querySelector('button')?.click();
      } else if (!parsed.length) {
        (replyButton(replies) || replies.querySelector('#more-replies-sub-thread button'))?.click();
      }
    }
    return JSON.stringify({ comments: parsed.slice(0, ${limit}),
      hasMore: !parsed.length || parsed.length > ${limit} || Boolean(next && (!total || parsed.length < total)) });
  `);
}

export function decodeWatchComments(result: string): WatchCommentsPage | undefined {
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as WatchCommentsPage : undefined;
  } catch (_) {
    return undefined;
  }
}

export function watchCommentAction(id: string, commentIdValue: string, action: string): string {
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const row = [...document.querySelectorAll('ytd-comments#comments ytd-comment-view-model, '
      + 'ytd-comments#comments ytd-comment-renderer')].find(item => commentId(item) === ${JSON.stringify(commentIdValue)});
    const button = row?.querySelector(${JSON.stringify(action === 'like' ? '#like-button button' : '#dislike-button button')});
    if (!button || button.disabled) return 'unavailable';
    button.click();
    return 'sent';
  `);
}

export function postWatchReply(id: string, commentIdValue: string, message: string): string {
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const row = [...document.querySelectorAll('ytd-comments#comments ytd-comment-view-model, '
      + 'ytd-comments#comments ytd-comment-renderer')].find(item => commentId(item) === ${JSON.stringify(commentIdValue)});
    if (!row) return 'unavailable';
    const edit = () => row.querySelector('#reply-dialog [contenteditable="true"], ytd-commentbox [contenteditable="true"]');
    if (!edit()) row.querySelector('#reply-button-end button, #reply-button button')?.click();
    return new Promise(resolve => setTimeout(() => {
      const input = edit();
      if (!input) return resolve('unavailable');
      input.focus();
      const selection = getSelection();
      selection?.selectAllChildren(input);
      if (!document.execCommand('insertText', false, ${JSON.stringify(message)})) return resolve('unavailable');
      setTimeout(() => {
        const button = row.querySelector('ytd-commentbox #submit-button button, #reply-dialog #submit-button button');
        if (!button || button.disabled || button.getAttribute('aria-disabled') === 'true') return resolve('unavailable');
        button.click();
        resolve('sent');
      }, 180);
    }, 250));
  `);
}

export function toggleWatchAction(id: string, action: string): string {
  const target = action === 'subscribe' ? 'subscribeButton' : (action === 'dislike' ? 'dislike' : 'like');
  return watchScript(id, `
    if (!signedIn) return 'sign-in';
    const target = ${target};
    if (!target || target.disabled || (${target === 'subscribeButton'} && subscribed)) return 'unavailable';
    target.click();
    return 'sent';
  `);
}

export function decodeWatchDetails(result: string): WatchDetails | undefined {
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as WatchDetails : undefined;
  } catch (_) {
    return undefined;
  }
}
