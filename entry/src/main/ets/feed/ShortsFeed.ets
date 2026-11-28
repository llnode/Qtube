import { WatchParams } from '../catalog/Models';

export const READ_SHORTS_FEED = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
  const match = location.pathname.match(/^\\/shorts\\/([A-Za-z0-9_-]{11})(?:\\/|$)/);
  if (!match) return '';
  const selector = 'ytd-reel-video-renderer, ytm-reel-video-renderer';
  const active = document.querySelector('ytd-reel-video-renderer[is-active], ytm-reel-video-renderer[is-active]');
  const item = renderer => {
    const data = renderer?.data;
    const id = data?.videoId || data?.command?.reelWatchEndpoint?.videoId || data?.navigationEndpoint?.reelWatchEndpoint?.videoId ||
      data?.videoRenderer?.videoId || renderer?.querySelector('a[href^="/shorts/"]')?.pathname.split('/')[2];
    if (!/^[A-Za-z0-9_-]{11}$/.test(id || '')) return null;
    const title = data?.headline?.simpleText || data?.headline?.runs?.map(run => run.text).join('') || '';
    return { id, title };
  };
  const current = item(active);
  const rows = [...document.querySelectorAll(selector)];
  const offset = active ? rows.indexOf(active) : rows.findIndex(row => item(row)?.id === match[1]);
  const upcoming = offset >= 0 ? rows.slice(offset + 1).map(item).filter(Boolean) : [];
  const reel = active || rows[0];
  const header = reel?.data?.reelPlayerOverlayRenderer?.reelPlayerHeaderSupportedRenderers?.reelPlayerHeaderRenderer;
  const heading = header?.reelTitleText?.runs?.map(run => run.text).join('') ||
    reel?.querySelector('#overlay h2, h2, .reel-title, .ytp-title-link')?.textContent?.trim();
  return JSON.stringify({
    id: match[1], title: current?.id === match[1] ? current.title || heading || '' : heading || '',
    upcoming
  });
})()
`;

export const ADVANCE_SHORTS_FEED = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return false;
  const button = document.querySelector('#navigation-button-down button, button#navigation-button-down, ' +
    '#navigation-button-down tp-yt-paper-icon-button, ytm-shorts-container [data-direction="next"]');
  if (button && !button.disabled && button.getAttribute('aria-disabled') !== 'true') {
    button.click();
    return true;
  }
  const active = document.querySelector('ytd-reel-video-renderer[is-active], ytm-reel-video-renderer[is-active]');
  if (active?.nextElementSibling?.matches('ytd-reel-video-renderer, ytm-reel-video-renderer')) {
    active.nextElementSibling.scrollIntoView({ block: 'start', behavior: 'instant' });
    return true;
  }
  const container = document.querySelector('ytd-shorts #shorts-container, ytm-shorts-container');
  if (container && container.scrollHeight > container.clientHeight) {
    container.scrollBy({ top: container.clientHeight, behavior: 'instant' });
    return true;
  }
  return false;
})()
`;

export const READ_SHORTS_COUNTS = `
(() => {
  if (!['www.youtube.com', 'm.youtube.com'].includes(location.hostname)) return '';
  const id = location.pathname.match(/^\\/shorts\\/([A-Za-z0-9_-]{11})(?:\\/|$)/)?.[1];
  if (!id) return '';
  const root = document.querySelector('ytd-reel-video-renderer[is-active], ytm-reel-video-renderer[is-active]') || document;
  const number = label => label?.match(/[0-9]+(?:[.,，][0-9]+)*(?:\\s*[万萬亿億KMB])?/i)?.[0] || '';
  const like = root.querySelector('reel-action-bar-view-model like-button-view-model button, ' +
    'ytd-reel-player-overlay-renderer like-button-view-model button, #like-button button');
  const comments = [...root.querySelectorAll('reel-action-bar-view-model button[aria-label], ' +
    'ytd-reel-player-overlay-renderer button[aria-label], #comments-button button[aria-label]')]
    .find(button => /评论|評論|comment/i.test(button.getAttribute('aria-label') || ''));
  return JSON.stringify({
    id, likes: number(like?.textContent) || number(like?.getAttribute('aria-label')),
    comments: number(comments?.textContent) || number(comments?.getAttribute('aria-label'))
  });
})()
`;

export interface ShortsCounts {
  id: string;
  likes: string;
  comments: string;
}

export function decodeShortsCounts(raw: string): ShortsCounts | undefined {
  try {
    const value = JSON.parse(raw) as string | ShortsCounts;
    return (typeof value === 'string' ? JSON.parse(value) : value) as ShortsCounts;
  } catch (_) {
    return undefined;
  }
}

interface ShortItem {
  id: string;
  title: string;
}

interface ShortsFeedSnapshot {
  id: string;
  title: string;
  upcoming: ShortItem[];
}

export function decodeShortsFeed(raw: string): WatchParams[] {
  try {
    const value = JSON.parse(raw) as string | ShortsFeedSnapshot;
    const feed = (typeof value === 'string' ? JSON.parse(value) : value) as ShortsFeedSnapshot;
    if (!feed?.id || !/^[A-Za-z0-9_-]{11}$/.test(feed.id)) {
      return [];
    }
    const items: ShortItem[] = [{ id: feed.id, title: feed.title }];
    items.push(...(feed.upcoming ?? []));
    const seen = new Set<string>();
    const result: WatchParams[] = [];
    for (const item of items) {
      if (/^[A-Za-z0-9_-]{11}$/.test(item.id) && !seen.has(item.id)) {
        seen.add(item.id);
        result.push({ id: item.id, title: item.title, kids: false, shorts: true });
      }
    }
    return result;
  } catch (_) {
    return [];
  }
}
