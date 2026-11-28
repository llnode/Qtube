import { HomeCard, READ_HOME_CARDS } from './HomeSnapshot';

export interface BrowseLink {
  title: string;
  path: string;
  avatar: string;
  selected?: boolean;
}

export interface BrowseSnapshot {
  title: string;
  subtitle: string;
  description: string;
  avatar: string;
  signedIn: boolean;
  ready: boolean;
  cards: HomeCard[];
  links: BrowseLink[];
  tabs?: BrowseLink[];
}

export function isNativeBrowsePath(path: string): boolean {
  return /^\/(?:feed\/(?:you|library|history|playlists|channels|subscriptions|watch_later|liked_videos)|(?:@[^/?#\s]+|(?:channel|c|user)\/[A-Za-z0-9_.%-]+)(?:\/(?:videos|shorts|streams|playlists|featured|releases|podcasts))?|playlist\?list=[A-Za-z0-9_-]+)$/.test(path);
}

const BROWSE_CARDS = READ_HOME_CARDS
  .replace("  if (path !== '/' && path !== '/@youtube/videos') return '';", '')
  .replace("|| document.querySelector('ytd-browse:not([hidden])');",
    "|| document.querySelector('ytd-browse:not([hidden]), ytm-playlist, ytd-playlist-panel-renderer, ytd-search, ytm-search');")
  .replace("'ytm-shorts-lockup-view-model, shorts-lockup-view-model'",
    "'ytm-shorts-lockup-view-model, shorts-lockup-view-model, yt-lockup-view-model, ytm-reel-item-renderer, ' +" +
    "'ytd-playlist-video-renderer, ytm-playlist-video-renderer, ytd-grid-video-renderer'")
  .trim().replace(/;$/, '');

export const READ_NATIVE_BROWSE = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
  const search = location.pathname === '/results';
  const root = search ? document.querySelector('ytd-search, ytm-search, ytm-search-page') :
    document.querySelector('ytd-browse:not([hidden]), ytm-browse:not([hidden]), ytm-playlist');
  if (!root) return '';
  const text = (node, limit = 180) => (node?.getAttribute?.('aria-label') || node?.innerText || node?.textContent || '')
    .trim().replace(/\\s+/g, ' ').slice(0, limit);
  const image = node => {
    const url = node?.currentSrc || node?.src || node?.url || '';
    return /^https:\\/\\/(?:i\\.ytimg\\.com|yt3\\.googleusercontent\\.com|yt3\\.ggpht\\.com|lh3\\.googleusercontent\\.com)\\//.test(url)
      ? url : '';
  };
  const getPath = link => {
    const href = link?.href;
    if (!href) return '';
    const url = new URL(href, location.href);
    if (!['www.youtube.com', 'm.youtube.com', 'youtube.com'].includes(url.hostname)) return '';
    if (url.pathname === '/playlist') {
      const id = url.searchParams.get('list');
      return id && /^[A-Za-z0-9_-]+$/.test(id) ? '/playlist?list=' + id : '';
    }
    return /^\\/(?:feed\\/(?:you|library|history|playlists|channels|subscriptions|watch_later|liked_videos)|(?:@[^/?#\\s]+|(?:channel|c|user)\\/[A-Za-z0-9_.%-]+)(?:\\/(?:videos|shorts|streams|playlists|featured|releases|podcasts))?)$/
      .test(url.pathname) ? url.pathname : '';
  };
  const initial = window.ytInitialData;
  const channel = initial?.metadata?.channelMetadataRenderer;
  const header = root.querySelector('yt-page-header-renderer, ytd-page-header-renderer, ytm-page-header-renderer, '
    + 'ytm-profile-column-renderer, ytd-c4-tabbed-header-renderer, ytm-c4-tabbed-header-renderer, ytm-channel-header-renderer');
  const profileName = root.querySelector('ytm-profile-column-renderer h1, ytm-profile-column-renderer h2, '
    + 'ytd-account-item-renderer #account-name, ytd-tabbed-page-header #channel-title');
  const pageTitle = channel?.title || text(header?.querySelector('h1, #channel-title, .yt-page-header-view-model__page-header-title'))
    || text(profileName) || '';
  const avatar = image(channel?.avatar?.thumbnails?.at(-1)) || image(header?.querySelector('img')) ||
    (/^\\/feed\\/(?:you|library)$/.test(location.pathname)
      ? image(document.querySelector('#avatar-btn img, ytm-topbar-menu-button-renderer img')) : '');
  const subtitle = text(header?.querySelector('#subscriber-count, .yt-content-metadata-view-model__metadata-text, .yt-page-header-view-model__page-header-subtitle'));
  const description = channel?.description?.slice(0, 1200) || '';
  const raw = (${BROWSE_CARDS});
  const cards = raw ? JSON.parse(raw) : [];
  const seenLists = new Set();
  for (const node of root.querySelectorAll('yt-lockup-view-model, ytd-grid-playlist-renderer, ytd-playlist-renderer, '
    + 'ytm-playlist-renderer, ytm-grid-playlist-renderer, ytm-compact-playlist-renderer')) {
    const link = node.querySelector('a[href^="/playlist?list="]');
    const path = getPath(link);
    if (!path || seenLists.has(path)) continue;
    const title = text(node.querySelector('.ytLockupMetadataViewModelTitle, #video-title, .compact-media-item-headline, h3')) || text(link);
    if (!title) continue;
    seenLists.add(path);
    cards.push({ id: path, title, author: '', stats: '', duration: '播放列表', shorts: false, avatar: '',
      image: image(node.querySelector('img')), browsePath: path });
  }
  if (search) {
    const seenChannels = new Set();
    for (const node of root.querySelectorAll('ytd-channel-renderer, ytm-channel-renderer, ytm-compact-channel-renderer')) {
      const link = node.querySelector('a[href^="/@"], a[href^="/channel/"], a[href^="/c/"], a[href^="/user/"]');
      const path = getPath(link);
      const title = text(node.querySelector('#channel-title, #channel-name, .channel-title, h3, h4')) || text(link);
      if (!path || !title || seenChannels.has(path)) continue;
      seenChannels.add(path);
      cards.push({ id: path, title, author: '', stats: text(node.querySelector('#subscribers, #metadata, .secondary-text')),
        image: image(node.querySelector('img')), avatar: '', duration: '频道', shorts: false, browsePath: path });
    }
  }
  const links = [];
  const seen = new Set();
  for (const link of root.querySelectorAll('a[href]')) {
    const path = getPath(link);
    if (!path || seen.has(path) || path === location.pathname || path.startsWith('/playlist?')) continue;
    const channelItem = link.closest('ytm-channel-renderer, ytd-channel-renderer, ytm-channel-list-item-renderer, '
      + 'ytd-channel-list-item-renderer, ytm-channel-thumbnail-with-link-renderer, ytm-channel-list-sub-menu-renderer');
    if (!path.startsWith('/feed/') && !channelItem &&
      !header?.contains(link) && !link.closest('[role="tablist"], [role="tab"], tp-yt-paper-tab, yt-tab-shape')) continue;
    const title = text(link, 60) || text(channelItem?.querySelector('#channel-title, .channel-title, h3'), 60);
    if (!title) continue;
    links.push({ title, path, avatar: image(channelItem?.querySelector('img') || link.querySelector('img')) });
    seen.add(path);
    if (links.length >= 40) break;
  }
  const tabs = [];
  const tabPaths = new Set();
  const appendTab = (title, path, selected) => {
    if (!title || !path || tabPaths.has(path)) return;
    tabs.push({ title, path, avatar: '', selected: Boolean(selected || location.pathname === path) });
    tabPaths.add(path);
  };
  if (/^\\/(?:@|channel\\/|c\\/|user\\/)/.test(location.pathname)) {
    const serverTabs = initial?.contents?.twoColumnBrowseResultsRenderer?.tabs ||
      initial?.contents?.singleColumnBrowseResultsRenderer?.tabs || [];
    for (const item of serverTabs) {
      const tab = item.tabRenderer || item.expandableTabRenderer;
      const href = tab?.endpoint?.commandMetadata?.webCommandMetadata?.url ||
        tab?.endpoint?.browseEndpoint?.canonicalBaseUrl;
      appendTab(tab?.title, getPath(href ? {href} : null), tab?.selected);
    }
    for (const link of root.querySelectorAll('yt-tab-shape a, yt-tab-group-shape a, [role="tablist"] a, a[role="tab"]')) {
      appendTab(text(link, 32), getPath(link),
        link.getAttribute('aria-selected') === 'true' || Boolean(link.closest('[aria-selected="true"]')));
    }
  }
  const authenticated = window.ytcfg?.get?.('LOGGED_IN');
  const signedIn = authenticated === true || (authenticated === undefined &&
    !!document.querySelector('#avatar-btn img, ytm-topbar-menu-button-renderer img'));
  const ready = !search || cards.length > 0 ||
    !!root.querySelector('ytd-background-promo-renderer, ytm-background-promo-renderer');
  return JSON.stringify({ title: pageTitle, subtitle, description, avatar, signedIn, ready, cards,
    links: search ? [] : links, tabs });
})();
`;

export const ADVANCE_NATIVE_BROWSE = `
(() => {
  const root = location.pathname === '/results' ? document.querySelector('ytd-search, ytm-search, ytm-search-page') :
    document.querySelector('ytd-browse:not([hidden]), ytm-browse:not([hidden]), ytm-playlist');
  if (!root) return 'pending';
  const nodes = [...root.querySelectorAll('ytd-continuation-item-renderer, ytm-continuation-item-renderer')]
    .filter(node => !node.closest('[hidden], ytd-rich-shelf-renderer, ytm-horizontal-list-renderer'));
  const last = nodes.at(-1);
  if (last) {
    last.scrollIntoView({block:'center'});
    return 'available';
  }
  const tail = [...root.querySelectorAll('ytd-rich-item-renderer, ytd-playlist-video-renderer, ytm-rich-item-renderer, '
    + 'ytm-compact-video-renderer, ytd-video-renderer, ytd-channel-renderer, ytd-playlist-renderer, yt-lockup-view-model')].at(-1);
  tail?.scrollIntoView({block:'end'});
  window.scrollTo(0, document.scrollingElement?.scrollHeight || document.body.scrollHeight);
  return document.readyState === 'complete' && tail ? 'no-continuation' : 'pending';
})();
`;

export function decodeNativeBrowse(reply: string): BrowseSnapshot | undefined {
  try {
    const decoded = reply.startsWith('"') ? JSON.parse(reply) as string : reply;
    return decoded ? JSON.parse(decoded) as BrowseSnapshot : undefined;
  } catch (_) {
    return undefined;
  }
}
