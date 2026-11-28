export interface FeedChip {
  label: string;
  selected: boolean;
}

export const YOUTUBE_HOME = 'https://m.youtube.com';
export const PUBLIC_HOME = '/@YouTube/videos?app=m';
export const TAB_PATHS: string[] = ['/', '/shorts?app=m', '/feed/subscriptions?app=m', '/feed/library?app=m'];

// Only restyle video lists on browse pages. The website owns the links, media and navigation.
export const FEED_GRID = `
(() => {
  if (self !== top || !['m.youtube.com', 'www.youtube.com'].includes(location.hostname)) return;
  if (document.getElementById('video-link-grid')) return;
  const style = document.createElement('style');
  style.id = 'video-link-grid';
  style.textContent = \`
    ytd-app { --ytd-masthead-height: 0px !important; --ytd-mini-guide-width: 0px !important; }
    ytd-app #masthead-container,
    ytd-app > #frosted-glass,
    ytd-app #frosted-glass.ytd-app,
    ytd-app ytd-mini-guide-renderer,
    ytd-app #guide,
    ytd-feed-filter-chip-bar-renderer,
    ytm-mobile-topbar-renderer,
    ytm-pivot-bar-renderer,
    ytm-browse ytm-feed-filter-chip-bar-renderer,
    ytm-browse ytm-chip-cloud-renderer {
      display: none !important;
    }
    ytd-app #content.ytd-app, ytd-page-manager {
      margin-top: 0 !important;
      margin-inline-start: 0 !important;
      min-width: 0 !important;
    }
    ytm-app ytm-pivot-bar-renderer + * { margin-bottom: 0; }
    ytm-app ytm-browse { padding-top: 0 !important; }
    ytd-browse[page-subtype="home"] ytd-rich-grid-renderer {
      --ytd-rich-grid-gutter-margin: 10px !important;
      --ytd-rich-grid-item-margin: 8px !important;
      min-width: 0 !important;
    }
    ytd-browse[page-subtype="home"] ytd-rich-section-renderer,
    ytd-browse[page-subtype="home"] ytd-rich-section-renderer > #content,
    ytd-browse[page-subtype="home"] ytd-rich-section-renderer > #content > *,
    ytd-browse[page-subtype="home"] :is(yt-mealbar-promo-renderer, ytd-in-feed-ad-layout-renderer,
        ytd-ad-slot-renderer, ytd-banner-promo-renderer, ytd-video-masthead-ad-v3-renderer) {
      box-sizing: border-box !important;
      min-width: 0 !important;
      max-width: 100% !important;
      margin-inline: 0 !important;
    }
    ytd-browse[page-subtype="home"] #contents.ytd-rich-grid-renderer > :is(ytd-rich-section-renderer, ytd-ad-slot-renderer) {
      width: 100% !important;
      flex-basis: 100% !important;
    }
    ytd-browse[page-subtype="home"] ytd-rich-section-renderer :is(img, video),
    ytd-browse[page-subtype="home"] ytd-in-feed-ad-layout-renderer :is(img, video) {
      max-width: 100% !important;
    }
    ytd-browse[page-subtype="home"] #masthead-ad ytd-video-masthead-ad-v3-renderer {
      display: block !important;
      width: calc(100% - 24px) !important;
      margin: 0 auto !important;
    }
    ytd-browse[page-subtype="home"] #masthead-ad ytd-video-masthead-ad-v3-renderer :is(#top-container, #video-container, #video, #player-container, #ytd-player, #masthead-player) {
      width: 100% !important;
      max-width: 100% !important;
      min-width: 0 !important;
    }
    ytd-browse[page-subtype="home"] #masthead-ad ytd-video-masthead-ad-v3-renderer #player-container.widescreen {
      height: auto !important;
      aspect-ratio: 16 / 9;
      background-color: #171717;
      overflow: hidden;
    }
    ytd-browse[page-subtype="home"] #masthead-ad ytd-video-masthead-ad-v3-renderer .widescreen .html5-video-container {
      position: absolute !important;
      inset: 0 !important;
      width: 100% !important;
      height: 100% !important;
    }
    ytd-browse[page-subtype="home"] #masthead-ad ytd-video-masthead-ad-v3-renderer .widescreen video.html5-main-video {
      inset: 0 !important;
      width: 100% !important;
      height: 100% !important;
      object-fit: contain;
    }
    :is(ytd-browse, ytm-browse)
      :is(yt-thumbnail-view-model, ytd-thumbnail, ytm-compact-thumbnail, ytm-thumbnail,
        .ytThumbnailViewModelImage, .ytThumbnailViewModelImageContainer,
        .video-thumbnail-container-large, .video-thumbnail-container-compact, .video-thumbnail-container-compact-rounded,
        .shortsLockupViewModelHostThumbnailContainer, .shortsLockupViewModelHostThumbnailParentContainer,
        .shortsLockupViewModelHostOutsideMetadata),
    ytd-browse[page-subtype="home"] #masthead-ad :is(#player-container, .html5-video-player) {
      border-radius: 0 !important;
    }
    :is(ytd-rich-item-renderer, ytd-video-renderer, ytd-grid-video-renderer)
      :is(.ytLockupMetadataViewModelMenuButton, #menu.ytd-rich-grid-media, #menu.ytd-video-renderer, #menu.ytd-grid-video-renderer),
    ytm-browse :is(.YtmCompactMediaItemMenu, ytm-video-with-context-renderer .media-item-menu),
    ytd-browse .shortsLockupViewModelHostOutsideMetadataMenu,
    ytm-browse .shortsLockupViewModelHostOutsideMetadataMenu {
      display: none !important;
    }
    ytd-rich-item-renderer yt-lockup-metadata-view-model.ytLockupMetadataViewModelVertical {
      display: grid !important;
      grid-template-columns: auto minmax(0, 1fr);
      column-gap: 6px;
      row-gap: 3px;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelVertical:not(:has(> .ytLockupMetadataViewModelAvatar)) {
      grid-template-columns: 0 minmax(0, 1fr);
      column-gap: 0;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelVertical > .ytLockupMetadataViewModelTextContainer {
      display: contents !important;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelVertical .ytLockupMetadataViewModelHeadingReset {
      grid-column: 2;
      grid-row: 1;
      min-width: 0;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelVertical .ytLockupMetadataViewModelMetadata {
      grid-column: 1 / -1;
      grid-row: 2;
      min-width: 0;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelVertical .ytLockupMetadataViewModelAvatar {
      grid-column: 1;
      grid-row: 1;
    }
    ytd-rich-item-renderer .ytContentMetadataViewModelMetadataRow:has(> .ytContentMetadataViewModelMetadataText:first-child a:is([href^="/@"], [href^="/channel/"], [href^="/user/"])) {
      display: flex !important;
      flex-wrap: wrap !important;
      height: auto !important;
      max-height: none !important;
      justify-content: flex-start !important;
    }
    ytd-rich-item-renderer .ytContentMetadataViewModelMetadataRow:has(> .ytContentMetadataViewModelMetadataText:first-child a:is([href^="/@"], [href^="/channel/"], [href^="/user/"]))
      > :nth-child(1 of .ytContentMetadataViewModelDelimiter) {
      flex: 0 0 100% !important;
      height: 0 !important;
      min-height: 0 !important;
      margin: 0 !important;
      overflow: hidden;
    }
    ytd-rich-item-renderer .ytContentMetadataViewModelMetadataRow:has(> .ytContentMetadataViewModelMetadataText:first-child a:is([href^="/@"], [href^="/channel/"], [href^="/user/"]))
      > .ytContentMetadataViewModelMetadataText:first-child {
      max-width: calc(100% - 16px);
    }
    ytm-browse .YtmCompactMediaItemSubhead {
      display: flex;
      flex-wrap: wrap;
    }
    ytm-browse .YtmCompactMediaItemByline {
      flex-basis: 100%;
      margin-inline-start: 0;
    }
    ytm-browse .YtmCompactMediaItemMetadataContent {
      padding-inline-start: 0 !important;
    }
    ytd-browse, ytm-browse {
      padding-bottom: 76px;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelAvatar {
      flex: 0 0 18px !important;
      width: 18px !important;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelAvatar
      :is(yt-decorated-avatar-view-model, yt-avatar-shape, .ytSpecAvatarShapeHost, .ytSpecAvatarShapeAvatarSizeMedium),
    ytd-rich-grid-media :is(#avatar-link, #avatar, #channel-avatar),
    ytm-browse ytm-video-with-context-renderer :is(.media-channel, .media-channel img) {
      width: 18px !important;
      height: 18px !important;
      min-width: 18px !important;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelAvatar .ytSpecAvatarShapeLiveRing {
      width: 22px !important;
      height: 22px !important;
    }
    ytd-rich-item-renderer .ytLockupMetadataViewModelAvatar .ytSpecAvatarShapeLiveBadge {
      zoom: .65;
    }
    :is(ytd-rich-item-renderer, ytd-video-renderer, ytd-grid-video-renderer)
      :is(.ytLockupMetadataViewModelTitle, #video-title),
    ytm-browse ytm-video-with-context-renderer .media-item-headline {
      font-size: 14px !important;
      line-height: 19px !important;
    }
    :is(ytd-rich-item-renderer, ytd-video-renderer, ytd-grid-video-renderer)
      :is(.ytContentMetadataViewModelMetadataText, .yt-content-metadata-view-model__metadata-text, #metadata-line, #channel-name),
    ytm-browse ytm-video-with-context-renderer .media-item-byline {
      font-size: 12px !important;
      line-height: 17px !important;
    }
    :is(ytd-browse, ytm-browse) .shortsLockupViewModelHostOutsideMetadataTitle,
    :is(ytd-browse, ytm-browse) .shortsLockupViewModelHostOutsideMetadataEndpoint {
      font-size: 14px !important;
      line-height: 19px !important;
    }
    :is(ytd-browse, ytm-browse) .shortsLockupViewModelHostOutsideMetadataSubhead {
      font-size: 10px !important;
      line-height: 15px !important;
    }
    ytm-browse .YtmCompactMediaItemHeadline {
      font-size: 12px !important;
      line-height: 16px !important;
    }
    ytm-browse .YtmCompactMediaItemSubhead {
      font-size: 10px !important;
      line-height: 14px !important;
    }
    ytm-browse :is(div, ytm-rich-grid-row, ytm-horizontal-list-renderer):has(> ytm-rich-item-renderer),
    ytm-browse :is(div, ytm-horizontal-list-renderer):has(> ytm-grid-video-renderer),
    ytm-browse ytm-vertical-list-renderer:has(> ytm-compact-video-renderer) {
      display: grid !important;
      grid-template-columns: repeat(2, minmax(0, 1fr)) !important;
      column-gap: 8px !important;
      row-gap: 12px !important;
      overflow: visible !important;
      width: auto !important;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer) {
      box-sizing: border-box !important;
      width: auto !important;
      max-width: 100% !important;
      min-width: 0 !important;
      margin-inline: 0 !important;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      .YtmCompactMediaItemHost {
      display: flex !important;
      flex-flow: column nowrap !important;
      width: auto !important;
      height: auto !important;
      max-width: 100% !important;
      gap: 5px;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      .YtmCompactMediaItemImage,
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      ytm-compact-thumbnail {
      display: block !important;
      width: 100% !important;
      height: auto !important;
      aspect-ratio: 16 / 9;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      .YtmCompactMediaItemMetadata {
      width: auto !important;
      min-width: 0 !important;
      height: auto !important;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      .YtmCompactMediaItemMetadataContent {
      min-width: 0 !important;
      padding: 0 !important;
    }
    ytm-browse :is(ytm-rich-item-renderer, ytm-grid-video-renderer, ytm-vertical-list-renderer > ytm-compact-video-renderer)
      .YtmCompactMediaItemHeadline {
      -webkit-line-clamp: 2;
    }
    ytm-browse :is(ytm-continuation-item-renderer, ytm-rich-section-renderer,
        ytm-shelf-renderer, ytm-feed-nudge-renderer, ytm-rich-grid-row) {
      grid-column: 1 / -1;
    }
    ytd-browse ytd-rich-grid-renderer {
      --ytd-rich-grid-items-per-row: 2 !important;
      --ytd-rich-grid-posts-per-row: 2 !important;
    }
  \`;
  (document.head || document.documentElement).appendChild(style);

  if (location.pathname.toLowerCase() === '/@youtube/videos') {
    const card = document.querySelector('ytm-browse :is(ytm-rich-item-renderer, ytm-compact-video-renderer)');
    if (card) {
      requestAnimationFrame(() => {
        if (scrollY > 0) return;
        card.scrollIntoView({ block: 'start' });
        scrollBy(0, -56);
      });
    }
  }
})();
`;

export const NO_HOME_RECOMMENDATIONS = `
location.pathname === '/' && !!document.querySelector('ytm-feed-nudge-renderer, ytd-feed-nudge-renderer')
  && !document.querySelector('ytm-rich-item-renderer, ytd-rich-item-renderer')
`;

const CHIPS_SCRIPT = `
(() => {
  if (location.pathname !== '/' || !['m.youtube.com', 'www.youtube.com'].includes(location.hostname)) return '';
  const bar = document.querySelector('ytd-feed-filter-chip-bar-renderer, ytm-feed-filter-chip-bar-renderer'
    + ', ytm-browse ytm-chip-cloud-renderer');
  if (!bar) return '';
  const nodes = [...bar.querySelectorAll('yt-chip-cloud-chip-renderer, ytm-chip-cloud-chip-renderer, chip-view-model')];
  const chips = nodes.map(node => {
    const button = node.querySelector('button, [role="tab"], [role="button"], a') || node;
    const label = (button.getAttribute('aria-label') || button.textContent || '').trim().replace(/\\s+/g, ' ');
    const selected = node.hasAttribute('selected') || !!node.querySelector('[aria-selected="true"], [aria-pressed="true"]')
      || ['aria-selected', 'aria-pressed'].some(name => button.getAttribute(name) === 'true');
    return { button, label, selected };
  }).filter(chip => chip.label && chip.label.length <= 45);
  const unique = chips.filter((chip, i) => chips.findIndex(item => item.label === chip.label) === i).slice(0, 40);
  ACTION
})();
`;

export const READ_CHIPS = CHIPS_SCRIPT.replace('ACTION',
  'return JSON.stringify(unique.map(({ label, selected }) => ({ label, selected })));');

export function selectChipScript(label: string): string {
  return CHIPS_SCRIPT.replace('ACTION',
    'const match = unique.find(chip => chip.label === ' + JSON.stringify(label) + ');' +
    'if (match) match.button.click(); return !!match;');
}

export function decodeChips(result: string): FeedChip[] {
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as FeedChip[] : [];
  } catch (_) {
    return [];
  }
}


export const EMPTY_SUBSCRIPTIONS = `
location.pathname === '/feed/subscriptions' && !!document.querySelector('ytm-browse, ytd-browse')
  && !document.querySelector('ytm-browse :is(ytm-section-list-renderer, ytm-rich-grid-renderer), ytd-browse #contents')
  && !document.body.innerText.trim()
`;

export const HOME_BRAND = `
(() => {
  if (location.pathname !== '/' || !['m.youtube.com', 'www.youtube.com'].includes(location.hostname)) return '';
  const masthead = document.querySelector('ytd-masthead ytd-topbar-logo-renderer, ytm-mobile-topbar-renderer');
  if (!masthead) return '';
  const logos = [...masthead.querySelectorAll('ytd-logo, svg, [class*="Logo"], [class*="logo"]')];
  const home = masthead.querySelector('a[href="/"], a[href="/?app=m"], a#logo');
  if (!logos.length && !home) return '';
  const named = [home?.title, home?.getAttribute('aria-label')];
  for (const logo of logos) {
    named.push(logo.id, logo.getAttribute('class'), logo.getAttribute('aria-label'), logo.getAttribute('title'));
  }
  const premium = named.some(value => /premium/i.test(value || ''));
  const signedIn = window.ytcfg?.get?.('LOGGED_IN') === true;
  return premium && signedIn ? 'premium' : 'youtube';
})();
`;
