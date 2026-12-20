export interface HomeCard {
  id: string;
  title: string;
  author: string;
  avatar: string;
  stats: string;
  image: string;
  duration: string;
  shorts: boolean;
  browsePath?: string;
  feedbackToken?: string;
  dontRecommendToken?: string;
}

export interface HomeSnapshot {
  cards: HomeCard[];
  labels: string[];
  officialChannel: boolean;
  hasMore?: boolean;
}

export const HOME_DEFAULT = 'home';

export const READ_HOME_CARDS = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
  const path = location.pathname.toLowerCase();
  if (path !== '/' && path !== '/@youtube/videos') return '';
  const root = document.querySelector('ytd-browse[page-subtype="home"]:not([hidden]), ytm-browse:not([hidden])')
    || document.querySelector('ytd-browse:not([hidden])');
  if (!root) return '';
  const text = node => (node?.innerText || node?.getAttribute?.('aria-label') || node?.textContent || '')
    .trim().replace(/\\s+/g, ' ');
  const cards = [];
  const seen = new Set();
  const nodes = root.querySelectorAll('ytd-rich-item-renderer, ytd-video-renderer, '
    + 'ytm-rich-item-renderer, ytm-video-with-context-renderer, ytm-compact-video-renderer, ytm-grid-video-renderer, '
    + 'ytm-shorts-lockup-view-model, shorts-lockup-view-model');
  for (const node of nodes) {
    if (node.closest('ytd-ad-slot-renderer, ytm-promoted-sparkles-web-renderer')) continue;
    const links = [...node.querySelectorAll('a[href^="/watch?"], a[href^="/shorts/"]')];
    const link = links.find(a => a.querySelector('img')) || links[0];
    if (!link) continue;
    let href;
    try {
      href = new URL(link.href, location.href);
    } catch (_) {
      continue;
    }
    const shorts = href.pathname.startsWith('/shorts/');
    const id = shorts ? href.pathname.split('/')[2] : href.searchParams.get('v');
    if (!/^[A-Za-z0-9_-]{11}$/.test(id || '') || seen.has(id)) continue;
    const heading = node.querySelector('.ytLockupMetadataViewModelTitle, #video-title, .YtmCompactMediaItemHeadline, '
      + '.media-item-headline, .shortsLockupViewModelHostOutsideMetadataTitle, h3, h4');
    const title = text(heading) || text(link);
    if (!title) continue;
    const metaRows = [...node.querySelectorAll('.ytContentMetadataViewModelMetadataRow')];
    const field = metaRows.flatMap(row => [...row.querySelectorAll(':scope > .ytContentMetadataViewModelMetadataText')]);
    const authorField = field.find(item => item.querySelector('a[href^="/@"], a[href^="/channel/"], a[href^="/user/"]'))
      || (metaRows.length > 1 ? field[0] : null);
    const author = text(authorField || node.querySelector('.YtmCompactMediaItemByline, .media-item-byline, #channel-name'));
    const countFields = field.filter(item => item !== authorField);
    const stats = countFields.map(item => item.getAttribute('aria-label') || text(item)).filter(Boolean).join(' · ')
      || text(node.querySelector('.shortsLockupViewModelHostOutsideMetadataSubhead, #metadata-line, .YtmCompactMediaItemStats'));
    const avatarUrl = node.querySelector('yt-avatar-shape img, .media-channel img, #avatar img')?.src || '';
    const avatar = ['https://yt3.googleusercontent.com/', 'https://yt3.ggpht.com/']
      .some(origin => avatarUrl.startsWith(origin)) ? avatarUrl : '';
    const poster = (link.querySelector('img') || node.querySelector('img[src*="ytimg.com/vi"]'));
    const url = poster?.currentSrc || poster?.src || '';
    const safePoster = shorts && url.startsWith('https://i.ytimg.com/vi/') && !url.includes('hq720') && !url.includes('maxres') && !url.includes('vi_webp')
      ? url : '';
    const image = safePoster || ('https://i.ytimg.com/vi/' + id + (shorts ? '/hqdefault.jpg' : '/mqdefault.jpg'));
    const duration = text(node.querySelector('yt-thumbnail-overlay-time-status-renderer, '
      + 'ytm-thumbnail-overlay-time-status-renderer, .ytThumbnailOverlayBadgeViewModelHost, .ytThumbnailOverlayBadgeViewModelBadge'));
    seen.add(id);
    cards.push({ id, title: title.slice(0, 230), author: author.slice(0, 100), avatar, stats: stats.slice(0, 100),
      image, duration: duration.slice(0, 22), shorts });
  }
  return JSON.stringify(cards);
})();
`;

export function decodeHomeCards(result: string): HomeCard[] {
  try {
    const body = result.startsWith('"') ? JSON.parse(result) as string : result;
    return body ? JSON.parse(body) as HomeCard[] : [];
  } catch (_) {
    return [];
  }
}

export const ADVANCE_HOME_FEED = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return false;
  const root = document.querySelector('ytd-browse[page-subtype="home"]:not([hidden]), ytm-browse:not([hidden])')
    || document.querySelector('ytd-browse:not([hidden])');
  if (!root) return false;
  const continuations = [...root.querySelectorAll('ytd-continuation-item-renderer, ytm-continuation-item-renderer')]
    .filter(item => !item.closest('[hidden], ytd-rich-shelf-renderer, ytm-rich-shelf-renderer, ytm-horizontal-list-renderer'));
  const continuation = continuations.at(-1);
  if (continuation) {
    continuation.scrollIntoView({ block: 'center' });
    return true;
  }
  const last = [...root.querySelectorAll('ytd-rich-item-renderer, ytm-rich-item-renderer, ytm-video-with-context-renderer')]
    .at(-1);
  last?.scrollIntoView({ block: 'end' });
  window.scrollTo(0, document.scrollingElement?.scrollHeight || document.body.scrollHeight);
  return false;
})();
`;
