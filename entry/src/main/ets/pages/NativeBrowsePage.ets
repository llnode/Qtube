import { isRtlLocale, tr } from '../i18n/UiLanguage';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HomeCardDataSource, VideoCardView } from '../components/VideoCard';
import { HomeCache } from '../feed/HomeCache';
import { HomeCard } from '../feed/HomeSnapshot';
import { BrowseLink, BrowseSnapshot, decodeNativeBrowse, READ_NATIVE_BROWSE, ADVANCE_NATIVE_BROWSE, isNativeBrowsePath }
  from '../feed/NativeBrowseData';
import { youtubeLocalizedUrl, youtubeLocaleParams, HIDE_SUB_SHORTS_KEY } from '../player/PlaybackPreferences';
import { PlaybackProgress } from '../player/PlaybackProgress';
import { isNativeApiMode } from '../player/BridgePreferences';
import { sortCardsChronologically } from '../player/LocalApiHelpers';
import {
  computeFeedGridColumns,
  computeResizedFeedCardWidth,
  DEFAULT_FEED_CARD_WIDTH
} from '../player/DisplayLayoutPolicy';
import { parseBridgeLocale, RemoteBridgeClient } from '../player/RemoteBridgeClient';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';

const BROWSE_ORIGIN = 'https://www.youtube.com';
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const TEXT = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const CARD_GAP = 10;
const BROWSE_INSET = 14;
const SEARCH_CARD_MIN_WIDTH = 110;
const SEARCH_CARD_MAX_WIDTH = 420;
const SEARCH_CARD_DEFAULT_WIDTH = 278;
const SEARCH_CARD_WIDE_WIDTH = 320;
let nextBrowseOwnerSeq = 0;

@Component
export struct NativeBrowsePage {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('qtubeBridgeActive') bridgeActive: boolean = false;
  @State private bridgeFallbackWeb: boolean = false;
  @StorageProp('qtubeInBackground') @Watch('onBackgroundChanged') inBackground: boolean = false;
  @Prop @Watch('onPathChanged') path: string;
  @Prop @Watch('onReloadNonceChanged') reloadNonce: number = 0;
  @Prop section: string;
  @Prop topPadding: number = 13;
  @Prop bottomPadding: number = 16;
  @Prop viewportWidth: number = 0;
  @Prop activeMineRoute: string = '';
  @Prop includeMineSettings: boolean = true;
  @StorageProp('videoLinkAccent') accent: string = '#175EE8';
  @StorageProp('qtubeHistoryRevision') @Watch('reloadLocalHistory') historyRevision: number = 0;
  @State @Watch('syncCardDataSource') snapshot: BrowseSnapshot | undefined = undefined;
  @State busy: boolean = true;
  @State message: string = '';
  @State channelPath: string = '';
  @State channelTabs: BrowseLink[] = [];
  @State refreshing: boolean = false;
  @State @Watch('syncCardDataSource') localHistory: HomeCard[] = [];
  @State searchGridWidth: number = 0;
  @State private webRevision: number = 0;
  @State private cardProgressMap: Record<string, number> = {};
  @StorageLink('qtubeSearchCardWidth') searchCardWidth: number = 0;
  @StorageLink('qtubeHomeCardWidth') subscriptionsCardWidth: number = DEFAULT_FEED_CARD_WIDTH;
  @StorageLink(HIDE_SUB_SHORTS_KEY) @Watch('syncCardDataSource') hideSubShorts: boolean = false;
  onVideo: (card: HomeCard) => void = () => {};
  onBrowse: (path: string, title: string) => void = () => {};
  onSignIn: () => void = () => {};
  onSignOut: () => void = () => {};
  onDownloads: () => void = () => {};
  onProfile: (profile?: BrowseSnapshot) => void = () => {};
  onToggleHideSubShorts: (hide: boolean) => void = () => {};
  @Builder emptySettings() {}
  @BuilderParam mineSettings: () => void = this.emptySettings;
  private web: webview.WebviewController = new webview.WebviewController();
  private readonly webOwner: string = 'browse:' + (++nextBrowseOwnerSeq).toString();
  private webAttached: boolean = false;
  private webRemounting: boolean = false;
  private renderRetries: number = 0;
  private documentReady: boolean = false;
  private pendingRefresh: boolean = false;
  private pendingForceNetwork: boolean = false;
  private browseScroller: Scroller = new Scroller();
  private cardDataSource: HomeCardDataSource = new HomeCardDataSource();
  private readonly browseGridOptions: GridLayoutOptions = { regularSize: [1, 1], irregularIndexes: [0] };
  private cache?: HomeCache;
  private timer: number = -1;
  private generation: number = 0;
  private paging: boolean = false;
  private pagingSeq: number = 0;
  private noMore: boolean = false;
  private historyStore?: PlaybackProgress;
  private progressLookup?: PlaybackProgress;
  private progressReadSeq: number = 0;
  private historyRead: number = 0;
  private historyLimit: number = 50;
  private searchPinchScale: number = 1;
  private searchLastPinchAt: number = 0;

  private syncCardDataSource(): void {
    if (this.section === 'mine' && this.includeMineSettings) {
      // Phone Mine tab embeds Settings directly below Account/Library; keep video cards in dedicated entries.
      this.cardDataSource.replaceAll([]);
      return;
    }
    const remote = this.snapshot?.cards ?? [];
    const localIds = new Set(this.localHistory.map(card => card.id));
    const merged = this.localHistory.concat(remote.filter(card => !localIds.has(card.id)));
    const ordered = this.section === 'subscriptions' ? sortCardsChronologically(merged) : merged;
    const cards = (this.section === 'subscriptions' && this.hideSubShorts)
      ? ordered.filter(card => !card.shorts && (card.duration || '').trim().toLowerCase() !== 'shorts')
      : ordered;
    this.cardDataSource.replaceAll(cards);
    this.refreshBrowseCardProgress(cards);
  }

  private refreshBrowseCardProgress(cards: HomeCard[]): void {
    const store = this.progressLookup;
    if (!store || cards.length === 0) {
      return;
    }
    const ids = cards.map(c => c.id).filter(id => VIDEO_ID_RE.test(id));
    if (ids.length === 0) {
      return;
    }
    const seq = ++this.progressReadSeq;
    store.readProgressMap(ids).then((map: Map<string, number>) => {
      if (seq !== this.progressReadSeq) return;
      const next: Record<string, number> = {};
      map.forEach((v: number, k: string) => {
        next[k] = v;
      });
      this.cardProgressMap = next;
    }).catch(() => {});
  }

  private onPathChanged(): void {
    this.channelPath = '';
    this.channelTabs = [];
    this.snapshot = undefined;
    this.noMore = false;
    this.paging = false;
    this.pagingSeq++;
    this.renderRetries = 0;
    this.message = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (this.path === '/feed/history') {
      if (context && !this.historyStore) {
        this.historyStore = new PlaybackProgress(context);
      }
      this.reloadLocalHistory();
    } else {
      this.historyStore = undefined;
      this.localHistory = [];
    }
    this.syncCardDataSource();
    this.scrollBrowseTop();
    this.refresh();
  }

  private scrollBrowseTop(): void {
    try {
      this.browseScroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
    } catch (_) {}
  }

  private remountBrowseWeb(): void {
    if (this.webRemounting) {
      return;
    }
    this.webRemounting = true;
    this.webAttached = false;
    this.documentReady = false;
    this.web = new webview.WebviewController();
    this.webRevision++;
  }

  private onReloadNonceChanged(): void {
    if (this.reloadNonce > 0) {
      this.refresh(true);
    }
  }

  aboutToAppear(): void {
    if (this.inBackground) {
      this.busy = false;
      this.pendingRefresh = true;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.cache = new HomeCache(context);
      this.progressLookup = new PlaybackProgress(context);
      if (this.path === '/feed/history' || (this.section === 'mine' && !this.includeMineSettings)) {
        this.historyStore = this.progressLookup;
        this.reloadLocalHistory();
      }
      // Avoid duplicate SQLite readBrowse when refresh(false) runs immediately below.
      if (!isNativeApiMode() || this.inBackground) {
        const generation = this.generation;
        this.cache.readBrowse(this.cacheKey()).then(snapshot => {
          if (generation === this.generation && !this.snapshot && snapshot) {
            this.snapshot = snapshot;
          }
        }).catch(() => {});
      }
    }
    if (isNativeApiMode() && !this.inBackground) {
      this.refresh(false);
    }
  }

  aboutToDisappear(): void {
    this.generation++;
    this.historyRead++;
    clearTimeout(this.timer);
    this.timer = -1;
    if (this.webAttached) {
      WebPowerCoordinator.disposeController(this.web, this.webOwner);
    } else {
      WebPowerCoordinator.release(this.webOwner);
    }
    this.webAttached = false;
  }

  private onBackgroundChanged(): void {
    if (this.inBackground) {
      this.pendingRefresh = this.pendingRefresh || this.busy || this.refreshing;
      this.pendingForceNetwork = this.pendingForceNetwork || this.refreshing;
      this.generation++;
      clearTimeout(this.timer);
      this.timer = -1;
      this.busy = false;
      this.refreshing = false;
      this.paging = false;
      this.pagingSeq++;
      if (this.webAttached) {
        WebPowerCoordinator.sleepController(this.web, this.webOwner, false, true);
      } else {
        WebPowerCoordinator.release(this.webOwner, true);
      }
    } else {
      this.renderRetries = 0;
      if (isNativeApiMode() && !this.bridgeFallbackWeb) {
        if ((!this.snapshot || this.pendingRefresh) && !this.busy) {
          this.refresh(this.pendingForceNetwork);
        }
      } else if (!this.webAttached) {
        this.remountBrowseWeb();
      } else if ((!this.snapshot || this.pendingRefresh) && !this.busy) {
        this.refresh(this.pendingForceNetwork);
      }
    }
  }

  private sourcePath(): string {
    return this.channelPath || this.path;
  }

  private cacheKey(): string {
    return this.sourcePath() + '|' + youtubeLocaleParams();
  }

  private browseScript(): string {
    const target = this.sourcePath();
    const isSearch = this.section === 'search';
    return `(() => {
      try {
        const expected = new URL(${JSON.stringify(target)}, location.origin);
        const current = new URL(location.href);
        const norm = p => p.toLowerCase().replace(/\\/+$/, '').replace(/\\/featured$/, '');
        const expPath = norm(expected.pathname);
        const curPath = norm(current.pathname);
        if (${isSearch ? 'true' : 'false'}) {
          if (curPath !== '/results') return '';
          if ((current.searchParams.get('search_query') || '') !== (expected.searchParams.get('search_query') || '')) return '';
          if ((current.searchParams.get('sp') || '') !== (expected.searchParams.get('sp') || '')) return '';
        } else {
          const isYouPair = (expPath === '/feed/you' || expPath === '/feed/library') &&
            (curPath === '/feed/you' || curPath === '/feed/library');
          const expWl = expPath === '/feed/watch_later' || (expPath === '/playlist' && expected.searchParams.get('list') === 'WL');
          const curWl = curPath === '/feed/watch_later' || (curPath === '/playlist' && current.searchParams.get('list') === 'WL');
          const expLl = expPath === '/feed/liked_videos' || (expPath === '/playlist' && expected.searchParams.get('list') === 'LL');
          const curLl = curPath === '/feed/liked_videos' || (curPath === '/playlist' && current.searchParams.get('list') === 'LL');
          const chanRe = /^\\/(?:@[^/]+|(?:channel|c|user)\\/[^/]+)(\\/(?:videos|shorts|streams|playlists|releases|podcasts))?$/;
          const expChan = chanRe.exec(expPath);
          const curChan = chanRe.exec(curPath);
          const sameChanTab = Boolean(expChan && curChan && (expChan[1] || '') === (curChan[1] || ''));
          if (expWl ? !curWl : expLl ? !curLl :
            ((curPath !== expPath && !isYouPair && !sameChanTab) ||
              (expected.searchParams.has('list') && current.searchParams.get('list') !== expected.searchParams.get('list')))) return '';
        }
      } catch (_) {
        return '';
      }
      return ${READ_NATIVE_BROWSE.trim().replace(/;$/, '')};
    })()`;
  }

  private async refreshViaBridge(generation: number, forceNetwork: boolean): Promise<boolean> {
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const hl: string = locale.hl;
      const gl: string = locale.gl;
      const srcPath = this.sourcePath();
      let data: BrowseSnapshot;
      if (srcPath.startsWith('/results?')) {
        const queryStr = srcPath.slice('/results?'.length);
        let q = '';
        let sp = '';
        const parts = queryStr.split('&');
        for (let i = 0; i < parts.length; i++) {
          const eq = parts[i].indexOf('=');
          if (eq <= 0) continue;
          const k = parts[i].slice(0, eq);
          const v = decodeURIComponent(parts[i].slice(eq + 1).replace(/\+/g, ' '));
          if (k === 'search_query') q = v;
          if (k === 'sp') sp = v;
        }
        data = await RemoteBridgeClient.fetchSearch(q, sp, hl, gl);
      } else {
        data = await RemoteBridgeClient.fetchBrowse(srcPath, hl, gl);
      }
      if (generation !== this.generation || this.inBackground) {
        return true;
      }
      if (data.tabs && data.tabs.length > 0) {
        this.channelTabs = data.tabs;
      }
      if (this.section === 'subscriptions' && data.cards.length > 1) {
        data = {
          title: data.title,
          subtitle: data.subtitle,
          description: data.description,
          avatar: data.avatar,
          signedIn: data.signedIn,
          ready: data.ready,
          links: data.links,
          tabs: data.tabs,
          cards: sortCardsChronologically(data.cards),
          hasMore: data.hasMore
        };
      }
      this.snapshot = data;
      this.noMore = data.hasMore === false;
      this.cache?.replaceBrowse(this.cacheKey(), data).catch(() => {});
      this.finish();
      return true;
    } catch (err) {
      hilog.warn(0x0, 'QtubeBridge', 'Browse bridge fallback: %{public}s', String((err as Error)?.message || err));
      if (generation === this.generation && forceNetwork) {
        return false;
      }
      return false;
    }
  }

  private refresh(forceNetwork: boolean = false): void {
    if (forceNetwork) {
      this.renderRetries = 0;
    }
    if (this.inBackground) {
      this.pendingRefresh = true;
      this.pendingForceNetwork = this.pendingForceNetwork || forceNetwork;
      this.finish();
      return;
    }
    if (isNativeApiMode()) {
      this.pendingRefresh = false;
      this.pendingForceNetwork = false;
      const generation = ++this.generation;
      clearTimeout(this.timer);
      this.timer = -1;
      this.busy = true;
      this.noMore = false;
      this.message = '';
      this.reloadLocalHistory();
      if (!this.snapshot) {
        this.cache?.readBrowse(this.cacheKey()).then(snapshot => {
          if (generation === this.generation && !this.snapshot && snapshot) {
            if (snapshot.tabs && snapshot.tabs.length > 0 && this.channelTabs.length === 0) {
              this.channelTabs = snapshot.tabs;
            }
            this.snapshot = snapshot;
          }
        }).catch(() => {});
      }
      this.refreshViaBridge(generation, forceNetwork).then((handled: boolean) => {
        if (generation !== this.generation) {
          return;
        }
        if (handled) {
          // Reset sticky WebView fallback once native/bridge API recovers.
          if (this.bridgeFallbackWeb) {
            this.bridgeFallbackWeb = false;
            this.webAttached = false;
            WebPowerCoordinator.release(this.webOwner);
          }
        } else if (!this.inBackground) {
          this.bridgeFallbackWeb = true;
          this.refreshLocalWeb(forceNetwork);
        }
      });
      return;
    }
    this.bridgeFallbackWeb = true;
    this.refreshLocalWeb(forceNetwork);
  }

  private refreshLocalWeb(forceNetwork: boolean = false): void {
    if (!this.webAttached) {
      this.pendingRefresh = true;
      this.pendingForceNetwork = this.pendingForceNetwork || forceNetwork;
      this.busy = true;
      this.remountBrowseWeb();
      return;
    }
    this.pendingRefresh = false;
    this.pendingForceNetwork = false;
    this.documentReady = false;
    const generation = ++this.generation;
    clearTimeout(this.timer);
    this.timer = -1;
    this.busy = true;
    this.noMore = false;
    this.message = '';
    this.reloadLocalHistory();
    if (!this.snapshot) {
      this.cache?.readBrowse(this.cacheKey()).then(snapshot => {
        if (generation === this.generation && !this.snapshot && snapshot) {
          this.snapshot = snapshot;
        }
      }).catch(() => {});
    }
    try {
      WebPowerCoordinator.wakeController(this.web, this.webOwner);
      const url = youtubeLocalizedUrl(BROWSE_ORIGIN + this.sourcePath());
      if (forceNetwork) {
        this.web.loadUrl(url, [{ headerKey: 'Cache-Control', headerValue: 'no-cache' }]);
      } else {
        this.web.loadUrl(url);
      }
      this.schedule(this.generation, 0);
    } catch (_) {
      this.finish(tr('暂时无法加载', this.uiLocale));
    }
  }

  private finish(message: string = ''): void {
    this.busy = false;
    this.refreshing = false;
    this.message = message;
    if (!this.paging) {
      if (this.webAttached) {
        WebPowerCoordinator.sleepController(this.web, this.webOwner, false);
      } else {
        WebPowerCoordinator.release(this.webOwner);
      }
    }
  }

  private schedule(generation: number, attempt: number): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.read(generation, attempt), 550);
  }

  private async read(generation: number, attempt: number): Promise<void> {
    if (generation !== this.generation || this.inBackground || !this.webAttached) {
      return;
    }
    if (!this.documentReady && attempt < 4) {
      this.schedule(generation, attempt + 1);
      return;
    }
    try {
      const data = decodeNativeBrowse(await WebPowerCoordinator.runJs(this.web, this.browseScript()));
      if (generation !== this.generation || this.inBackground || !this.webAttached) {
        return;
      }
      const needsCards = this.section !== 'mine' && data?.signedIn !== false && data?.cards.length === 0;
      if (data?.ready && (data.cards.length > 0 || (data.links.length > 0 && (!needsCards || attempt >= 6)) || attempt >= 8)) {
        if (data.tabs?.length) {
          this.channelTabs = data.tabs;
        }
        if (this.section === 'search' || !this.snapshot || data.cards.length || data.links.length || data.title || !data.signedIn) {
          this.snapshot = data;
        }
        this.renderRetries = 0;
        hilog.info(0x0, 'QtubeBrowse', 'Rendered videos=%{public}d categories=%{public}d',
          data.cards.length, this.channelTabs.length);
        if (this.section === 'search' || data.cards.length || data.title || data.links.length) {
          this.cache?.replaceBrowse(this.cacheKey(), data).catch(() => {});
        }
        this.finish();
        return;
      }
    } catch (_) {
      // The source may still be navigating.
    }
    if (generation !== this.generation || this.inBackground || !this.webAttached) {
      return;
    }
    if (attempt >= 18) {
      this.finish(tr('暂时无法加载', this.uiLocale));
    } else {
      this.schedule(generation, attempt + 1);
    }
  }

  private async more(): Promise<void> {
    if (this.historyStore && this.localHistory.length === this.historyLimit) {
      this.historyLimit += 50;
      this.reloadLocalHistory();
      return;
    }
    const before = this.snapshot;
    if (!before || this.inBackground || this.busy || this.paging || this.noMore || !before.cards.length) {
      return;
    }
    if (isNativeApiMode() && !this.bridgeFallbackWeb) {
      const generation = this.generation;
      const pagingSeq = ++this.pagingSeq;
      this.paging = true;
      try {
        const locale = parseBridgeLocale(youtubeLocaleParams());
        const srcPath = this.sourcePath();
        let next: BrowseSnapshot;
        if (srcPath.startsWith('/results?')) {
          const queryStr = srcPath.slice('/results?'.length);
          let q = '';
          let sp = '';
          const parts = queryStr.split('&');
          for (let i = 0; i < parts.length; i++) {
            const eq = parts[i].indexOf('=');
            if (eq <= 0) continue;
            const k = parts[i].slice(0, eq);
            const v = decodeURIComponent(parts[i].slice(eq + 1).replace(/\+/g, ' '));
            if (k === 'search_query') q = v;
            if (k === 'sp') sp = v;
          }
          next = await RemoteBridgeClient.fetchSearch(q, sp, locale.hl, locale.gl, true);
        } else {
          next = await RemoteBridgeClient.fetchBrowse(srcPath, locale.hl, locale.gl, true);
        }
        if (this.generation !== generation || this.inBackground) {
          return;
        }
        const cardKey = (card: HomeCard): string => VIDEO_ID_RE.test(card.id) ? card.id : (card.browsePath || card.id);
        const known = new Set(before.cards.map(card => cardKey(card)));
        const additional = next.cards.filter(card => !known.has(cardKey(card)));
        if (additional.length > 0) {
          const mergedCards = before.cards.concat(additional);
          const snapshot: BrowseSnapshot = {
            title: before.title,
            subtitle: before.subtitle,
            description: before.description,
            avatar: before.avatar,
            signedIn: before.signedIn,
            ready: before.ready,
            links: before.links,
            tabs: before.tabs,
            cards: this.section === 'subscriptions' ? sortCardsChronologically(mergedCards) : mergedCards,
            hasMore: next.hasMore
          };
          this.snapshot = snapshot;
          this.noMore = next.hasMore === false;
          this.cache?.replaceBrowse(this.cacheKey(), snapshot).catch(() => {});
          hilog.info(0x0, 'QtubeBridge', 'Browse appended=%{public}d total=%{public}d', additional.length, snapshot.cards.length);
        } else {
          this.noMore = true;
        }
      } catch (_) {
        // Next scroll can retry.
      } finally {
        if (this.pagingSeq === pagingSeq) {
          this.paging = false;
        }
      }
      return;
    }
    if (!this.webAttached) {
      return;
    }
    const generation = this.generation;
    const pagingSeq = ++this.pagingSeq;
    this.paging = true;
    WebPowerCoordinator.wakeController(this.web, this.webOwner);
    try {
      let withoutContinuation = 0;
      const known = new Set(before.cards.map(card => card.id));
      for (let attempt = 0; attempt < 8 && this.generation === generation && !this.inBackground; attempt++) {
        const signal = await WebPowerCoordinator.runJs(this.web, ADVANCE_NATIVE_BROWSE);
        withoutContinuation = signal.includes('no-continuation') ? withoutContinuation + 1 : 0;
        await new Promise<void>(resolve => { setTimeout(resolve, 550); });
        if (this.generation !== generation || this.inBackground || !this.webAttached) return;
        const next = decodeNativeBrowse(await WebPowerCoordinator.runJs(this.web, this.browseScript()));
        if (this.generation !== generation || this.inBackground || !this.webAttached) return;
        const additional = next?.cards.filter(card => !known.has(card.id)) || [];
        if (additional.length) {
          const snapshot: BrowseSnapshot = {
            title: before.title, subtitle: before.subtitle, description: before.description, avatar: before.avatar,
            signedIn: before.signedIn, ready: before.ready, links: before.links, tabs: before.tabs,
            cards: before.cards.concat(additional)
          };
          this.snapshot = snapshot;
          this.cache?.replaceBrowse(this.cacheKey(), snapshot).catch(() => {});
          hilog.info(0x0, 'QtubeBrowse', 'Appended videos=%{public}d total=%{public}d', additional.length, snapshot.cards.length);
          return;
        }
        if (withoutContinuation >= 4) {
          this.noMore = true;
          return;
        }
      }
    } catch (_) {
      // The next scroll to the end can retry.
    } finally {
      if (this.pagingSeq === pagingSeq) {
        this.paging = false;
        if (!this.busy) {
          if (this.webAttached) {
            WebPowerCoordinator.sleepController(this.web, this.webOwner, false);
          } else {
            WebPowerCoordinator.release(this.webOwner);
          }
        }
      }
    }
  }

  private openCard(card: HomeCard): void {
    // Video cards always carry an 11-char YouTube video ID and must play directly,
    // even if a cached or legacy payload attached the author's channel path to browsePath.
    if (!VIDEO_ID_RE.test(card.id) && card.browsePath && isNativeBrowsePath(card.browsePath)) {
      this.onBrowse(card.browsePath, card.title);
    } else {
      this.onVideo(card);
    }
  }

  private selectChannelTab(link: BrowseLink): void {
    if (link.path === this.sourcePath() || !isNativeBrowsePath(link.path)) {
      return;
    }
    this.channelPath = link.path;
    this.snapshot = undefined;
    this.scrollBrowseTop();
    this.refresh();
  }

  private reloadLocalHistory(): void {
    if (this.snapshot?.cards.length) {
      this.refreshBrowseCardProgress(this.snapshot.cards);
    }
    if (!this.historyStore) {
      return;
    }
    const read = ++this.historyRead;
    this.historyStore.readHistory(this.historyLimit).then(cards => {
      if (this.historyRead === read) {
        this.localHistory = cards;
      }
    }).catch(() => {});
  }

  private resultWidth(): number {
    return this.searchGridWidth || Math.max(0, this.viewportWidth - 2 * BROWSE_INSET);
  }

  private searchColumns(): number {
    const available = this.resultWidth();
    if (available <= 0) {
      return 2;
    }
    const width = available + CARD_GAP;
    const preferred = this.searchCardWidth || (available >= 900 ? SEARCH_CARD_WIDE_WIDTH : SEARCH_CARD_DEFAULT_WIDTH);
    return Math.max(1, Math.ceil(width / (preferred + CARD_GAP) - 0.0001));
  }

  private resizeSearchCards(): void {
    const available = this.resultWidth();
    if (available <= 0 || (this.searchPinchScale > 0.88 && this.searchPinchScale < 1.12)) {
      return;
    }
    const width = available + CARD_GAP;
    const minimum = Math.ceil(width / (SEARCH_CARD_MAX_WIDTH + CARD_GAP));
    const maximum = Math.max(minimum, Math.floor(width / (SEARCH_CARD_MIN_WIDTH + CARD_GAP)));
    const current = this.searchColumns();
    const requested = current + (this.searchPinchScale >= 1.12 ? -1 : 1);
    if (requested !== current && requested >= minimum && requested <= maximum) {
      this.searchCardWidth = Math.min(SEARCH_CARD_MAX_WIDTH, Math.ceil(width / requested - CARD_GAP));
    }
  }

  private supportsGridPinchZoom(): boolean {
    return this.section === 'search' || this.section === 'subscriptions';
  }

  private subscriptionsColumns(): number {
    return computeFeedGridColumns(this.resultWidth(), this.subscriptionsCardWidth, 2);
  }

  private resizeSubscriptionsCards(): void {
    const available = this.resultWidth();
    if (available <= 0) {
      return;
    }
    const current = this.subscriptionsColumns();
    const resized = computeResizedFeedCardWidth(available, current, this.searchPinchScale, 2);
    if (resized !== undefined) {
      this.subscriptionsCardWidth = resized;
    }
  }

  private gridColumns(): number {
    if (this.section === 'search') {
      return this.searchColumns();
    }
    if (this.section === 'subscriptions') {
      return this.subscriptionsColumns();
    }
    const available = this.resultWidth();
    if (available <= 0) {
      return 2;
    }
    const preferred = available >= 900 ? 270 : 235;
    return Math.max(2, Math.min(6, Math.floor((available + CARD_GAP) / (preferred + CARD_GAP))));
  }

  @Builder
  linkButton(link: BrowseLink, localize: boolean = false) {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 5 }) {
        if (link.avatar) {
          Image(link.avatar).width(24).height(24).borderRadius(12).objectFit(ImageFit.Cover)
            .draggable(false).sourceSize({ width: 72, height: 72 })
        }
        Text(localize ? tr(link.title, this.uiLocale) : link.title).fontSize(13).fontColor(this.accent).maxLines(1)
      }.padding({ left: 11, right: 11 })
    }.height(37).backgroundColor($r('app.color.page_raised'))
      .onClick(() => this.onBrowse(link.path, localize ? tr(link.title, this.uiLocale) : link.title))
  }

  private additionalLinks(): BrowseLink[] {
    const links = this.snapshot?.links ?? [];
    if (this.section === 'mine') {
      return links.filter(link => !['/feed/history', '/feed/playlists', '/feed/watch_later', '/feed/liked_videos',
        '/playlist?list=WL', '/playlist?list=LL']
        .includes(link.path) && link.path !== this.profileChannel()?.path);
    }
    if (this.section === 'subscriptions') {
      return links.filter(link => link.path !== '/feed/channels');
    }
    return links.filter(link => !this.channelTabs.some(tab => tab.path === link.path));
  }

  private profileChannel(): BrowseLink | undefined {
    return this.snapshot?.links.find(link => /^\/(?:@|channel\/|user\/|c\/)/.test(link.path) &&
      isNativeBrowsePath(link.path));
  }

  private openProfile(): void {
    const channel = this.profileChannel();
    if (channel) {
      this.onBrowse(channel.path, this.snapshot?.title || tr('个人详情', this.uiLocale));
    } else {
      this.onProfile(this.snapshot);
    }
  }

  @Builder
  mineQuickTile(icon: Resource, label: string, onTap: () => void, selected: boolean = false) {
    Column({ space: 6 }) {
      Column() {
        SymbolGlyph(icon).fontSize(21).fontColor([selected ? this.accent : TEXT])
      }.width(32).height(32)
        .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
      Text(label).fontSize(12).fontWeight(selected ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(selected ? this.accent : TEXT)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.layoutWeight(1).padding({ top: 10, bottom: 10 }).alignItems(HorizontalAlign.Center)
      .borderRadius(12)
      .backgroundColor(selected ? ('#1A' + this.accent.slice(1)) : Color.Transparent)
      .onClick(() => onTap())
  }

  private isCompactMineSidebar(): boolean {
    return this.section === 'mine' && this.viewportWidth > 0 && this.viewportWidth < 380;
  }

  @Builder
  profileHeader() {
    if (this.section === 'mine') {
      Column({ space: 0 }) {
        // Unified Qmart-style YouTube Account Row
        Row({ space: this.isCompactMineSidebar() ? 10 : 12 }) {
          if (this.snapshot?.avatar) {
            Image(this.snapshot.avatar)
              .width(this.isCompactMineSidebar() ? 44 : 52)
              .height(this.isCompactMineSidebar() ? 44 : 52)
              .borderRadius(this.isCompactMineSidebar() ? 22 : 26)
              .objectFit(ImageFit.Cover)
              .draggable(false).sourceSize({ width: 156, height: 156 })
          } else {
            Stack({ alignContent: Alignment.Center }) {
              SymbolGlyph($r('sys.symbol.person')).fontSize(this.isCompactMineSidebar() ? 20 : 22).fontColor([TEXT])
            }.width(this.isCompactMineSidebar() ? 44 : 52)
              .height(this.isCompactMineSidebar() ? 44 : 52)
              .borderRadius(this.isCompactMineSidebar() ? 22 : 26)
              .backgroundColor($r('app.color.page_raised'))
              .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
          }
          Column({ space: 3 }) {
            Row({ space: 6 }) {
              Text(this.snapshot?.signedIn && this.snapshot.title
                ? this.snapshot.title
                : tr('YouTube 账号', this.uiLocale))
                .fontSize(this.isCompactMineSidebar() ? 16 : 18).fontWeight(FontWeight.Bold).fontColor(TEXT)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              if (this.snapshot?.signedIn) {
                Text('YT')
                  .fontSize(10).fontWeight(FontWeight.Bold).fontColor('#EF4444')
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor('#1AEF4444').borderRadius(8)
              }
            }.width('100%')
            Text(this.snapshot?.signedIn
              ? (this.snapshot.subtitle || tr('已登录 YouTube', this.uiLocale))
              : tr('登录后同步播放记录、订阅与互动', this.uiLocale))
              .fontSize(12).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          if (this.snapshot?.signedIn) {
            Row({ space: 6 }) {
              if (!this.isCompactMineSidebar()) {
                Button(tr('频道', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(32).fontSize(12).fontColor(TEXT).backgroundColor($r('app.color.page_raised'))
                  .padding({ left: 10, right: 10 })
                  .onClick(() => this.openProfile())
              }
              Button(tr('退出登录', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(32).fontSize(12).fontColor('#D93025').backgroundColor($r('app.color.page_raised'))
                .padding({ left: 10, right: 10 })
                .accessibilityText(tr('退出 YouTube 账号', this.uiLocale))
                .onClick(() => this.onSignOut())
            }
          } else {
            Button(tr('登录', this.uiLocale), { type: ButtonType.Capsule })
              .height(32).fontSize(12.5).fontColor(Color.White).backgroundColor(this.accent)
              .padding({ left: 12, right: 12 })
              .onClick(() => this.onSignIn())
          }
        }.width('100%').padding({
          left: this.isCompactMineSidebar() ? 12 : 16,
          right: this.isCompactMineSidebar() ? 12 : 16,
          top: 14,
          bottom: 14
        })
          .onClick(() => {
            if (this.snapshot?.signedIn) {
              this.openProfile();
            } else {
              this.onSignIn();
            }
          })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 16, right: 16 })

        // Clean 4-column Library Quick Grid (monochrome outline icons)
        Row({ space: 4 }) {
          this.mineQuickTile($r('sys.symbol.clock'), tr('历史记录', this.uiLocale), () => {
            this.onBrowse('/feed/history', tr('历史记录', this.uiLocale));
          }, this.activeMineRoute === 'browse:/feed/history')
          this.mineQuickTile($r('sys.symbol.star'), tr('稍后观看', this.uiLocale), () => {
            this.onBrowse('/playlist?list=WL', tr('稍后观看', this.uiLocale));
          }, this.activeMineRoute === 'browse:/playlist?list=WL')
          this.mineQuickTile($r('sys.symbol.hand_thumbsup'), tr('赞过的', this.uiLocale), () => {
            this.onBrowse('/playlist?list=LL', tr('赞过的视频', this.uiLocale));
          }, this.activeMineRoute === 'browse:/playlist?list=LL')
          this.mineQuickTile($r('sys.symbol.arrow_down_to_line'), tr('下载', this.uiLocale), () => {
            this.onDownloads();
          }, this.activeMineRoute === 'downloads')
        }.width('100%').padding({ left: 8, right: 8, top: 6, bottom: 8 })

        // Custom playlists strip (only when user actually has custom playlists beyond WL/LL/History)
        if (this.additionalLinks().length > 0) {
          Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 16, right: 16 })
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.additionalLinks(), (link: BrowseLink) => {
                this.linkButton(link)
              }, (link: BrowseLink) => link.path)
            }.padding({ left: 14, right: 14, top: 10, bottom: 12 })
          }.width('100%').align(Alignment.TopStart).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
        }
      }.width('100%').borderRadius(22).clip(true).backgroundColor($r('app.color.settings_group_surface'))
        .border({
          width: this.includeMineSettings ? 0.5 : 0.75,
          color: this.includeMineSettings ? $r('app.color.settings_group_edge') : $r('app.color.page_rule')
        })
    } else if (this.snapshot?.title || this.snapshot?.avatar) {
      Row({ space: 12 }) {
        if (this.snapshot?.avatar) {
          Image(this.snapshot?.avatar).width(52).height(52).borderRadius(26).objectFit(ImageFit.Cover)
            .draggable(false).sourceSize({ width: 156, height: 156 })
        }
        Column({ space: 4 }) {
          if (this.snapshot?.title) {
            Text(this.snapshot?.title).fontSize(21).fontWeight(FontWeight.Bold).fontColor(TEXT)
          }
          if (this.snapshot?.subtitle) {
            Text(this.snapshot?.subtitle).fontSize(13).fontColor(MUTED).maxLines(2)
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')
    }
    if (this.section !== 'mine' && this.snapshot?.description) {
      Text(this.snapshot?.description).fontSize(13).fontColor(MUTED).width('100%').maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (this.channelTabs.length) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(this.channelTabs, (link: BrowseLink) => {
            Button(tr(link.title, this.uiLocale), { type: ButtonType.Capsule }).height(35).fontSize(13)
              .padding({ left: 12, right: 12 })
              .fontColor(link.path === this.sourcePath() ? Color.White : TEXT)
              .backgroundColor(link.path === this.sourcePath() ? this.accent : $r('app.color.page_raised'))
              .onClick(() => this.selectChannelTab(link))
          }, (link: BrowseLink) => link.path)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
    if (this.section !== 'mine' && this.additionalLinks().length) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(this.additionalLinks(), (link: BrowseLink) => {
            this.linkButton(link)
          }, (link: BrowseLink) => link.path)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (!isNativeApiMode() || this.bridgeFallbackWeb) {
      ForEach([this.webRevision], (rev: number) => {
        Web({ src: 'about:blank', controller: this.web })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
          .onInterceptRequest(event => WebPowerCoordinator.interceptScrapingMedia(event))
          .onControllerAttached(() => {
            if (rev !== this.webRevision) {
              return;
            }
            this.webRemounting = false;
            this.webAttached = true;
            WebPowerCoordinator.markWebReady();
            this.web.setAudioMuted(true);
            if (!this.inBackground) {
              this.refresh(this.pendingForceNetwork);
            } else {
              this.busy = false;
              this.refreshing = false;
              this.pendingRefresh = true;
              WebPowerCoordinator.sleepController(this.web, this.webOwner, true, true);
            }
          })
          .onPageBegin(() => {
            if (rev === this.webRevision) {
              this.documentReady = false;
            }
          })
          .onPageEnd(() => {
            if (rev !== this.webRevision) {
              return;
            }
            this.documentReady = true;
            if (this.busy && !this.inBackground) {
              this.schedule(this.generation, 0);
            }
          })
          .onRenderExited(event => {
            if (rev !== this.webRevision) {
              return;
            }
            const wasBusy = this.busy || this.refreshing;
            this.generation++;
            clearTimeout(this.timer);
            this.timer = -1;
            this.webRemounting = false;
            this.webAttached = false;
            this.documentReady = false;
            this.paging = false;
            this.pagingSeq++;
            WebPowerCoordinator.noteRendererExited(this.webOwner, event?.renderExitReason);
            WebPowerCoordinator.releaseOnly(this.webOwner);
            if (!this.inBackground) {
              if ((wasBusy || !this.snapshot) && this.renderRetries < 2) {
                this.renderRetries++;
                this.pendingRefresh = true;
                this.remountBrowseWeb();
              } else if (wasBusy || !this.snapshot) {
                this.finish(tr('暂时无法加载', this.uiLocale));
              } else {
                this.finish();
              }
            } else {
              this.pendingRefresh = this.pendingRefresh || wasBusy;
              this.finish();
            }
          })
          .onRenderProcessNotResponding(data => {
            if (rev === this.webRevision) {
              WebPowerCoordinator.noteRendererNotResponding(this.web, this.webOwner, data);
            }
          })
          .onDisAppear(() => {
            if (rev !== this.webRevision) {
              return;
            }
            WebPowerCoordinator.releaseOnly(this.webOwner);
            this.webRemounting = false;
            this.webAttached = false;
            this.documentReady = false;
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
          .accessibilityLevel('no-hide-descendants')
      }, (rev: number) => rev.toString())
      }
      Refresh({ refreshing: $$this.refreshing }) {
        Grid(this.browseScroller, this.browseGridOptions) {
          GridItem() {
            Column({ space: this.section === 'mine' ? 14 : 13 }) {
              this.profileHeader()
              if (!this.snapshot?.signedIn && this.section === 'subscriptions') {
                Column({ space: 8 }) {
                  Text(tr('登录后查看你订阅的频道', this.uiLocale))
                    .fontSize(14).fontColor(MUTED)
                  Button(tr('登录 YouTube', this.uiLocale), { type: ButtonType.Capsule }).height(39).fontColor(Color.White)
                    .backgroundColor(this.accent).onClick(() => this.onSignIn())
                }.width('100%').alignItems(HorizontalAlign.Start)
              }
              if (this.section === 'mine' && this.includeMineSettings) {
                this.mineSettings()
              }
              if (this.section === 'mine' && !this.includeMineSettings &&
                (this.localHistory.length > 0 || (this.snapshot?.cards?.length ?? 0) > 0)) {
                Row() {
                  Text(tr('最近观看', this.uiLocale))
                    .fontSize(16.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(TEXT)
                  Blank()
                  Button(tr('全部历史', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                    .height(30)
                    .fontSize(12.5)
                    .fontColor(this.accent)
                    .backgroundColor($r('app.color.page_raised'))
                    .padding({ left: 11, right: 11 })
                    .onClick(() => this.onBrowse('/feed/history', tr('历史记录', this.uiLocale)))
                }
                .width('100%')
                .padding({ left: 2, right: 2, top: 4 })
                .alignItems(VerticalAlign.Center)
              }
              if (this.message && !this.localHistory.length && this.section !== 'mine') {
                Row({ space: 8 }) {
                  Text(this.message).fontSize(14).fontColor(MUTED)
                  Button(tr('重试', this.uiLocale), { type: ButtonType.Capsule }).fontColor(this.accent).height(35)
                    .backgroundColor($r('app.color.page_raised')).onClick(() => this.refresh(true))
                }.width('100%')
              }
              if (this.busy && !this.snapshot && !this.localHistory.length && !this.inBackground && this.section !== 'mine') {
                LoadingProgress().width(28).height(28).color(this.accent).margin({ top: 30 })
              } else if (!this.busy && this.snapshot && !this.snapshot.cards.length && !this.localHistory.length &&
                !this.snapshot.links.length && this.section !== 'mine' && !this.message) {
                Text(this.section === 'search' ? tr('没有找到结果', this.uiLocale) : tr('暂无可显示的视频', this.uiLocale)).fontSize(14).fontColor(MUTED)
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          LazyForEach(this.cardDataSource, (card: HomeCard) => {
            GridItem() {
              VideoCardView({
                card: card,
                aspect: 16 / 9,
                watchProgress: this.cardProgressMap[card.id] ?? 0,
                onOpen: () => {
                  if (!this.supportsGridPinchZoom() || Date.now() - this.searchLastPinchAt > 200) {
                    this.openCard(card);
                  }
                }
              })
            }.align(Alignment.Top)
          }, (card: HomeCard) => card.id + '|' + card.title + '|' + card.stats + '|' + card.duration + '|' + card.image +
            '|' + (card.browsePath ?? '') + '|' + card.author + '|' + card.avatar + '|' + (card.shorts ? '1' : '0') +
            '|p' + Math.round((this.cardProgressMap[card.id] ?? 0) * 100).toString())
        }.width('100%').height('100%')
          .columnsTemplate('1fr '.repeat(this.gridColumns()).trim())
          .columnsGap(CARD_GAP).rowsGap(this.section === 'subscriptions' ? 19 : 13).cachedCount(2)
          .padding({ top: this.topPadding, left: BROWSE_INSET, right: BROWSE_INSET, bottom: this.bottomPadding })
          .scrollBar(BarState.Off)
          .onReachEnd(() => this.more())
          .onSizeChange((_previous: SizeOptions, current: SizeOptions) => {
            const width = Number(current.width) - 2 * BROWSE_INSET;
            if (Number.isFinite(width) && width > 0 && Math.abs(width - this.searchGridWidth) >= 0.5) {
              this.searchGridWidth = width;
            }
          })
          .onTouch(event => {
            if (this.supportsGridPinchZoom() && event.touches.length > 1) {
              this.searchLastPinchAt = Date.now();
            }
          })
          .priorityGesture(PinchGesture({ fingers: 2, distance: 6 })
            .onActionStart((event: GestureEvent) => {
              if (!this.supportsGridPinchZoom()) return;
              this.searchLastPinchAt = Date.now();
              this.searchPinchScale = event.scale;
            })
            .onActionUpdate((event: GestureEvent) => {
              if (this.supportsGridPinchZoom()) {
                this.searchPinchScale = event.scale;
              }
            })
            .onActionEnd(() => {
              if (!this.supportsGridPinchZoom()) return;
              this.searchLastPinchAt = Date.now();
              if (this.section === 'subscriptions') {
                this.resizeSubscriptionsCards();
              } else {
                this.resizeSearchCards();
              }
            })
            .onActionCancel(() => {
              if (this.supportsGridPinchZoom()) {
                this.searchLastPinchAt = Date.now();
              }
            }))
      }.width('100%').height('100%').onRefreshing(() => this.refresh(true))
    }.width('100%').height('100%')
      .backgroundColor(this.section === 'mine' && this.includeMineSettings ? $r('app.color.settings_page_bg') : $r('app.color.page_surface'))
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
