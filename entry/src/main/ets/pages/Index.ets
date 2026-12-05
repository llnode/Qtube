import { qtubeVideoCard, TV_HOME_FIRST_CARD } from '../components/VideoCard';
import { HAS_SYSTEM_GLASS } from '../components/SystemGlass';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';
import { ContinueWatchPayload, shouldUseSideRail } from '../player/DisplayLayoutPolicy';
import { WindowDisplayAdapter } from '../player/WindowDisplayAdapter';
import { webview } from '@kit.ArkWeb';
import { SymbolGlyphModifier, uiMaterial, window } from '@kit.ArkUI';
import { bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { HomeCache } from '../feed/HomeCache';
import { ADVANCE_HOME_FEED, decodeHomeCards, HOME_DEFAULT, HomeCard, HomeSnapshot, READ_HOME_CARDS } from '../feed/HomeSnapshot';
import { HomeThumbnails } from '../feed/HomeThumbnails';
import { WatchParams } from '../catalog/Models';
import { NativeBrowsePage } from './NativeBrowsePage';
import { SearchPage } from './SearchPage';
import { initializeUiLanguage, setUiLanguage, tr, UI_LANGUAGES } from '../i18n/UiLanguage';
import { BrowseSnapshot, isNativeBrowsePath } from '../feed/NativeBrowseData';
import { ADVANCE_SHORTS_FEED, decodeShortsCounts, decodeShortsFeed, READ_SHORTS_COUNTS, READ_SHORTS_FEED,
  ShortsCounts } from '../feed/ShortsFeed';
import { WatchPage, WatchNavigation } from './Watch';
import { DownloadedVideo, DownloadLibrary } from '../player/DownloadLibrary';
import { PlaybackProgress } from '../player/PlaybackProgress';
import { SettingChoice, CONTENT_LANGUAGES, CONTENT_REGIONS, DEFAULT_QUALITY, QUALITY_CHOICES,
  youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';
import { decodeChips, FeedChip, NO_HOME_RECOMMENDATIONS, PUBLIC_HOME, READ_CHIPS, selectChipScript,
  YOUTUBE_HOME } from '../feed/YouTubeFeed';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SURFACE = '#FFFFFF';
const TAB_HEIGHTS: number[] = [48, 56, 64];
const DEFAULT_TAB_HEIGHT = 56;
const TAB_BOTTOM_MARGIN = 4;
const FLOATING_TAB_WIDTH = 264;
const HOME_DOUBLE_TAP_MS = 380;
const MINI_PLAYER_WIDTH = 202;
const WIDE_MINI_PLAYER_WIDTH = 280;
const MINI_PLAYER_MARGIN = 10;
const SIDE_RAIL_WIDTH = 92;
const SHORTS_INITIAL_COUNT = 24;
const SHORTS_PAGE_SIZE = 16;
const SHORTS_CACHE_LIMIT = 180;
const SHORTS_LIST_REQUEST_MS = 16000;
const SHORTS_GRID_INSET = 14;
const SHORTS_GRID_GAP = 8;
const SHORTS_MIN_CARD_WIDTH = 104;
const SHORTS_MAX_CARD_WIDTH = 142;
const SHORTS_THUMBNAIL_ASPECT = 2 / 3;
const LIGHT = $r('app.color.page_raised');

interface Accent {
  label: string;
  value: string;
}

const ACCENTS: Accent[] = [
  { label: '电光蓝', value: '#175EE8' },
  { label: '碧海蓝', value: '#0075A8' },
  { label: '晴空蓝', value: '#006FB7' },
  { label: '星河靛', value: '#4B4CF0' },
  { label: '电紫', value: '#7A3CE8' },
  { label: '兰花紫', value: '#B92ACE' },
  { label: '亮玫红', value: '#D91675' },
  { label: '覆盆莓', value: '#B32455' },
  { label: '珊瑚红', value: '#D52F42' },
  { label: '火焰橙', value: '#C34311' },
  { label: '琥珀金', value: '#A86500' },
  { label: '青柠绿', value: '#557E00' },
  { label: '翡翠绿', value: '#008449' },
  { label: '孔雀青', value: '#007D70' }
];

const LEGACY_ACCENTS = new Map<string, string>([
  ['#16634F', '#008449'],
  ['#185BB2', '#175EE8'],
  ['#A53458', '#D91675'],
  ['#6841A1', '#7A3CE8'],
  ['#435261', '#006FB7']
]);
const PROFILE_ROUTE = 'profile';
const APPEARANCE_ROUTE = 'appearance';
const LOCALE_ROUTE = 'locale';
const PLAYBACK_ROUTE = 'playback';
const BROWSE_PREFIX = 'browse:';
const LOGIN_ROUTE = 'youtube-login';
const HOME_GRID_INSET = 14;
const HOME_GRID_GAP = 10;
const TELEVISION = deviceInfo.deviceType === 'tv';
const TV_DEFAULT_HOME_COLUMNS = 4;
const MIN_HOME_CARD_WIDTH = 128;
const MAX_HOME_CARD_WIDTH = 292;
const DOWNLOADS_ROUTE = 'downloads';
const SEARCH_ROUTE = 'search';
const COLOR_MODES: SettingChoice[] = [
  { label: '跟随系统', value: 'system' }, { label: '浅色', value: 'light' }, { label: '深色', value: 'dark' }
];

@Component
struct SettingChoiceButton {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') accent: string = ACCENTS[0].value;
  onSelect: () => void = () => {};

  build() {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row() {
        Text(tr(this.label, this.locale)).fontSize(14).fontColor(INK)
        Blank()
        if (this.selected) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.accent])
            .accessibilityLevel('no')
        }
      }.width('100%').padding({ left: 14, right: 14 })
    }.width('100%').height(43).backgroundColor(LIGHT)
      .accessibilityText(tr(this.label, this.locale)).accessibilitySelected(this.selected)
      .onClick(() => this.onSelect())
  }
}

@Entry
@Component
struct Index {
  @State activeTab: number = 0;
  @State chips: FeedChip[] = [];
  @State selectedChip: string = '';
  @StorageLink('videoLinkAccent') accent: string = ACCENTS[0].value;
  @State tabHeight: number = DEFAULT_TAB_HEIGHT;
  @State appearanceMessage: string = '';
  @State colorMode: string = 'system';
  @State settingsMessage: string = '';
  @StorageLink('qtubeContentLanguage') contentLanguage: string = '';
  @StorageProp('qtubeUiLanguage') interfaceLanguage: string = 'system';
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('qtubeInBackground') @Watch('onBackgroundStateChanged') inBackground: boolean = false;
  @StorageProp('qtubePendingContinueSeq') @Watch('onPendingContinueChanged') pendingContinueSeq: number = 0;
  @StorageProp('qtubeAvoidRevision') @Watch('onAvoidRevisionChanged') avoidRevision: number = 0;
  @StorageProp('qtubeBigScreenLandscape') bigScreenLandscape: boolean = false;
  @StorageLink('qtubeContentRegion') contentRegion: string = '';
  @StorageLink('qtubePlaybackQuality') quality: string = DEFAULT_QUALITY;
  @StorageLink('qtubeResumeEnabled') resumeEnabled: boolean = true;
  @StorageLink('qtubeHardwareDecode') hardwareDecode: boolean = deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
  @State shortsError: boolean = false;
  @State shortsBusy: boolean = false;
  @State shortsRefreshing: boolean = false;
  @State shortsListLoading: boolean = false;
  @State shortsListError: boolean = false;
  @State shortsCounts: ShortsCounts | undefined = undefined;
  @State shortsCards: HomeCard[] = [];
  @State shortsStandby: WatchParams | undefined = undefined;
  @State shortsPast: WatchParams | undefined = undefined;
  @State shortsSliding: boolean = false;
  @State shortsDragOffset: number = 0;
  @State viewportHeight: number = 0;
  @State viewportWidth: number = 0;
  @State preferredHomeCardWidth: number = 220;
  @State tvHomeColumns: number = TV_DEFAULT_HOME_COLUMNS;
  private homePinchScale: number = 1;
  private homeLastPinchAt: number = 0;
  @State feedBottomInset: number = 0;
  @State publicFallback: boolean = false;
  @State homeCards: HomeCard[] = [];
  @State homeBooted: boolean = false;
  @State homeWebRevision: number = 0;
  @State homeLoading: boolean = true;
  @State homeRefreshing: boolean = false;
  @State homeNotice: string = '';
  @State homePaging: boolean = false;
  @State retryMore: boolean = false;
  @State watchParams: WatchParams | undefined = undefined;
  private watchSurfaceKey: string = '';
  @State watchHistory: WatchParams[] = [];
  @State watchHistoryIndex: number = -1;
  @State watchMinimized: boolean = false;
  @State watchSystemPip: boolean = false;
  @State watchAspect: number = 16 / 9;
  @State miniOffsetX: number = 0;
  @State miniOffsetY: number = 0;
  private miniDragStartX: number = 0;
  private miniDragStartY: number = 0;
  private miniDragAnchorX: number = Number.NaN;
  private miniDragAnchorY: number = Number.NaN;
  @State loginRevision: number = 0;
  @State downloads: DownloadedVideo[] = [];
  @State downloadsLoading: boolean = false;
  @State downloadsError: boolean = false;
  @State profileDetails: BrowseSnapshot | undefined = undefined;
  @State appVersion: string = '';
  private browseTitles: Map<string, string> = new Map();
  private loginWeb: webview.WebviewController = new webview.WebviewController();
  private loginVisible: boolean = false;
  private loginAttached: boolean = false;

  private watchNavigation: WatchNavigation = new WatchNavigation();

  private homeWeb: webview.WebviewController = new webview.WebviewController();
  private homeCache?: HomeCache;
  private thumbnails?: HomeThumbnails;
  private homeGeneration: number = 0;
  private homeKey: string = HOME_DEFAULT;
  private homeReady: boolean = false;
  private homeDocumentReady: boolean = false;
  private requestedChip: string = '';
  private chipAppliedAt: number = 0;
  private homeFallback: boolean = false;
  private homeSourceKey: string = '';
  private exhaustedHome: boolean = false;
  private shortsWeb: webview.WebviewController = new webview.WebviewController();
  private shortsRefreshWeb: webview.WebviewController = new webview.WebviewController();
  private shortsListAttached: boolean = false;
  private shortsListSourceReady: boolean = false;
  private shortsListRefreshActive: boolean = false;
  private shortsScroller: Scroller = new Scroller();
  private shortsRefreshGeneration: number = 0;
  private shortsAttached: boolean = false;
  private shortsGeneration: number = 0;
  private shortsAnchor: string = '';
  private queuedShorts: Set<string> = new Set();
  private playedShorts: Set<string> = new Set();
  private checkedShorts: Set<string> = new Set();
  private shortsProgress?: PlaybackProgress;
  private shortsHistory: WatchParams[] = [];
  @State shortsIndex: number = -1;
  private shortsPrefetchGeneration: number = -1;
  private shortMetrics: Map<string, ShortsCounts> = new Map();
  private shortReadyId: string = '';
  private shortPositions: Map<string, number> = new Map();
  private shortsSlideGeneration: number = 0;
  private shortsDragging: boolean = false;
  private pendingShortAutoplay: boolean = false;
  private mainWindow?: window.Window;
  private readonly onFeedInsetsChanged = (options: window.AvoidAreaOptions): void => {
    if (options.type === window.AvoidAreaType.TYPE_SYSTEM ||
      options.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      this.updateFeedBottomInset();
    }
  };
  private tabs: TabsController = new TabsController();
  private homeScroller: Scroller = new Scroller();
  private lastHomeTap: number = 0;
  private appearance?: preferences.Preferences;
  private appearanceRoutes: NavPathStack = new NavPathStack();
  private chipTimer: number = -1;
  // Disable continuous touch/sensor lightEffect and per-frame backdrop colorInvert readbacks (Qmart pattern).
  private tabMaterial: uiMaterial.ImmersiveMaterial | undefined = HAS_SYSTEM_GLASS ? new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
    materialColor: Color.Transparent,
    colorInvert: false,
    applyShadow: false,
    interactive: false,
    lightEffect: null
  }) : undefined;
  private floatingTab: FloatingTabBarStyle = {
    barWidth: { smallBarWidth: FLOATING_TAB_WIDTH, mediumBarWidth: FLOATING_TAB_WIDTH, largeBarWidth: FLOATING_TAB_WIDTH },
    barSideMargin: 10,
    barBottomMargin: TAB_BOTTOM_MARGIN,
    maskColor: Color.Transparent,
    maskHeight: 0,
    systemMaterial: this.tabMaterial
  };

  aboutToAppear(): void {
    this.loadAppearance().then(() => this.loadCachedHome());
    try {
      webview.WebviewController.prepareForPageLoad('https://www.youtube.com/', true, 2);
      webview.WebviewController.prepareForPageLoad('https://www.youtube.com/iframe_api', true, 1);
    } catch (_) {
      // ArkWeb engine preconnect is best-effort during startup.
    }
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).then(info => {
      this.appVersion = info.versionName;
    }).catch(() => {});
    const context = this.getUIContext().getHostContext();
    if (context) {
      initializeUiLanguage(context as common.UIAbilityContext).catch(() => {});
      window.getLastWindow(context).then(mainWindow => {
        this.mainWindow = mainWindow;
        this.updateFeedBottomInset();
        mainWindow.on('avoidAreaChange', this.onFeedInsetsChanged);
      }).catch(() => {});
    }
    this.consumePendingContinue();
  }

  aboutToDisappear(): void {
    this.homeGeneration++;
    this.shortsGeneration++;
    this.shortsRefreshGeneration++;
    this.stopChipTimer();
    this.mainWindow?.off('avoidAreaChange', this.onFeedInsetsChanged);
    if (this.homeReady) {
      WebPowerCoordinator.disposeController(this.homeWeb, 'home-feed');
    } else {
      WebPowerCoordinator.release('home-feed');
    }
    if (this.shortsListAttached) {
      WebPowerCoordinator.disposeController(this.shortsRefreshWeb, 'shorts-list');
    } else {
      WebPowerCoordinator.release('shorts-list');
    }
    if (this.shortsAttached) {
      WebPowerCoordinator.disposeController(this.shortsWeb, 'shorts-feed');
    } else {
      WebPowerCoordinator.release('shorts-feed');
    }
    if (this.loginAttached) {
      WebPowerCoordinator.disposeController(this.loginWeb, 'login-web');
    } else {
      WebPowerCoordinator.release('login-web');
    }
  }

  private onBackgroundStateChanged(): void {
    if (this.inBackground) {
      this.stopChipTimer();
      if (this.homeLoading || this.homeRefreshing || this.homePaging) {
        this.homeGeneration++;
        this.homeLoading = false;
        this.homeRefreshing = false;
        this.homePaging = false;
      }
      this.sleepHomeWeb(true);
      this.shortsRefreshGeneration++;
      this.shortsRefreshing = false;
      this.shortsListLoading = false;
      this.shortsListRefreshActive = false;
      if (this.shortsListAttached) {
        WebPowerCoordinator.sleepController(this.shortsRefreshWeb, 'shorts-list', false, true);
      } else {
        WebPowerCoordinator.release('shorts-list', true);
      }
      this.shortsGeneration++;
      this.shortsBusy = false;
      if (this.shortsAttached) {
        WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false, true);
      } else {
        WebPowerCoordinator.release('shorts-feed', true);
      }
      // Drop offscreen Shorts standby players in background while preserving the active WatchPage.
      this.shortsStandby = undefined;
      this.shortsPast = undefined;
      if (this.loginAttached) {
        WebPowerCoordinator.sleepController(this.loginWeb, 'login-web', false, true);
      } else {
        WebPowerCoordinator.release('login-web', true);
      }
    } else {
      this.thumbnails?.resume();
      if (this.loginVisible && this.loginAttached) {
        WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
      }
      if (!this.homeCards.length && !this.homeLoading && this.activeTab === 0 && !this.watchParams) {
        this.refreshNativeHome();
      }
    }
  }

  private wakeHomeWeb(): void {
    if (this.homeReady) {
      WebPowerCoordinator.wakeController(this.homeWeb, 'home-feed');
    } else {
      WebPowerCoordinator.acquire('home-feed');
    }
  }

  private sleepHomeWeb(immediate: boolean = false): void {
    if (this.homeReady) {
      WebPowerCoordinator.sleepController(this.homeWeb, 'home-feed', false, immediate);
    } else {
      WebPowerCoordinator.release('home-feed', immediate);
    }
  }

  private onAvoidRevisionChanged(): void {
    this.updateFeedBottomInset();
  }

  private onPendingContinueChanged(): void {
    this.consumePendingContinue();
  }

  private consumePendingContinue(): void {
    const raw = AppStorage.get<string>('qtubePendingContinue');
    if (!raw) {
      return;
    }
    AppStorage.setOrCreate('qtubePendingContinue', '');
    try {
      const payload = JSON.parse(raw) as ContinueWatchPayload;
      if (payload && typeof payload.id === 'string' && payload.id.length === 11) {
        this.openContinuedVideo(payload);
      }
    } catch (_) {
      hilog.warn(0x0, 'Qtube', 'Invalid continuation payload ignored');
    }
  }

  private openContinuedVideo(payload: ContinueWatchPayload): void {
    const params: WatchParams = {
      id: payload.id,
      title: payload.title || 'YouTube',
      kids: payload.kids === true,
      shorts: payload.shorts === true,
      startPosition: payload.startPosition > 0 ? payload.startPosition : undefined
    };
    if (params.shorts) {
      this.closeWatch();
      this.shortsHistory = [params];
      this.queuedShorts = new Set([params.id]);
      this.showShort(params, 0, false);
      this.loadShorts();
      return;
    }
    this.presentWatch(params);
  }

  private usesSideRail(): boolean {
    return shouldUseSideRail(this.viewportWidth, this.viewportHeight, TELEVISION);
  }

  private compactLandscape(): boolean {
    return this.usesSideRail() && this.viewportHeight > 0 && this.viewportHeight < 460;
  }

  private contentViewportWidth(): number {
    return Math.max(0, this.viewportWidth - (this.usesSideRail() ? SIDE_RAIL_WIDTH : 0));
  }

  private feedBottomReserve(extra: number = 16): number {
    return this.usesSideRail() ? (extra + this.feedTabInset()) : (this.tabHeight + extra + this.feedTabInset());
  }

  private updateFeedBottomInset(): void {
    if (!this.mainWindow) {
      return;
    }
    const system = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).bottomRect.height;
    const gesture = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
    this.feedBottomInset = this.getUIContext().px2vp(Math.max(system, gesture));
  }

  private extendsFeedBottom(): boolean {
    return !this.watchParams;
  }

  private extendsLandscapeVideoBottom(): boolean {
    return !!this.watchParams && !this.watchParams.shorts && !this.watchMinimized && !this.watchSystemPip &&
      this.viewportWidth >= 600 && this.viewportHeight > 0 && this.viewportWidth > this.viewportHeight;
  }

  private feedTabInset(): number {
    return this.extendsFeedBottom() ? this.feedBottomInset : 0;
  }

  private async loadAppearance(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.appearance = await preferences.getPreferences(context, { name: 'appearance' });
      const mode = await this.appearance.get('colorMode', 'system');
      if (typeof mode === 'string' && COLOR_MODES.some(choice => choice.value === mode) && mode !== 'system') {
        this.applyColorMode(mode);
      }
      const language = await this.appearance.get('contentLanguage', '');
      const region = await this.appearance.get('contentRegion', '');
      const quality = await this.appearance.get('quality', DEFAULT_QUALITY);
      const resume = await this.appearance.get('resumeEnabled', true);
      const defaultHardwareDecode = deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
      const hardwareDecode = await this.appearance.get('hardwareDecode', defaultHardwareDecode);
      if (typeof language === 'string' && CONTENT_LANGUAGES.some(choice => choice.value === language)) {
        this.contentLanguage = language;
      }
      if (typeof region === 'string' && CONTENT_REGIONS.some(choice => choice.value === region)) {
        this.contentRegion = region;
      }
      if (typeof quality === 'string' && QUALITY_CHOICES.some(choice => choice.value === quality)) {
        this.quality = quality;
      }
      this.resumeEnabled = resume !== false;
      this.hardwareDecode = defaultHardwareDecode && hardwareDecode !== false;
      const stored = await this.appearance.get('accent', ACCENTS[0].value);
      if (typeof stored === 'string') {
        const current = LEGACY_ACCENTS.get(stored) ?? stored;
        if (ACCENTS.some(option => option.value === current)) {
          this.accent = current;
        }
      }
      const height = await this.appearance.get('tabHeight', DEFAULT_TAB_HEIGHT);
      if (typeof height === 'number' && TAB_HEIGHTS.includes(height)) {
        this.tabHeight = height;
      }
    } catch (_) {
      // An unavailable preferences store leaves the default palette in place.
    }
  }

  private async storeSetting(key: string, value: string | boolean): Promise<void> {
    this.settingsMessage = '';
    try {
      if (!this.appearance) {
        throw new Error('Preferences unavailable');
      }
      await this.appearance.put(key, value);
      await this.appearance.flush();
    } catch (_) {
      this.settingsMessage = tr('本次设置已生效，暂时无法保存', this.uiLocale);
    }
  }

  private chooseLocale(language: boolean, value: string): void {
    if (language) {
      if (this.contentLanguage === value) return;
      this.contentLanguage = value;
      this.storeSetting('contentLanguage', value);
    } else {
      if (this.contentRegion === value) return;
      this.contentRegion = value;
      this.storeSetting('contentRegion', value);
    }
    this.homeGeneration++;
    this.stopChipTimer();
    this.resetHomeSource();
    this.homeCards = [];
    this.chips = [];
    this.selectedChip = '';
    this.requestedChip = '';
    this.homeFallback = false;
    this.publicFallback = false;
    this.homeLoading = true;
    this.homeKey = HOME_DEFAULT;
    this.homeReady = false;
    this.homeDocumentReady = false;
    this.homeBooted = false;
    this.loadCachedHome();
    this.shortsRefreshGeneration++;
    this.shortsRefreshing = false;
    this.shortsListLoading = false;
    this.shortsListRefreshActive = false;
    this.shortsListSourceReady = false;
    this.shortsCards = [];
    if (this.activeTab === 1) {
      this.loadShortsCache();
      this.loadShortsList();
      if (this.watchParams?.shorts) {
        this.loadShorts();
      }
    }
  }

  private localizedCacheKey(category: string): string {
    const locale = youtubeLocaleParams();
    return locale ? locale + '|' + category : category;
  }

  private async chooseAccent(color: string): Promise<void> {
    if (this.accent === color) {
      return;
    }
    this.accent = color;
    this.appearanceMessage = '';
    try {
      if (!this.appearance) {
        throw new Error('Preferences unavailable');
      }
      await this.appearance.put('accent', color);
      await this.appearance.flush();
    } catch (_) {
      this.appearanceMessage = tr('强调色本次有效，暂时无法保存', this.uiLocale);
    }
  }

  private applyColorMode(choice: string): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      const color = choice === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
        choice === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      context.getApplicationContext().setColorMode(color);
      this.colorMode = choice;
    }
  }

  private async chooseColorMode(choice: string): Promise<void> {
    this.appearanceMessage = '';
    try {
      this.applyColorMode(choice);
      await this.appearance?.put('colorMode', choice);
      await this.appearance?.flush();
    } catch (_) {
      this.appearanceMessage = tr('暂时无法保存外观模式', this.uiLocale);
    }
  }

  private async chooseInterfaceLanguage(value: string): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.settingsMessage = '';
      try {
        await setUiLanguage(context, value, true);
      } catch (_) {
        this.settingsMessage = tr('无法保存界面语言', this.uiLocale);
      }
    }
  }

  private async chooseTabHeight(height: number): Promise<void> {
    this.tabHeight = height;
    this.appearanceMessage = '';
    try {
      if (!this.appearance) {
        throw new Error('Preferences unavailable');
      }
      await this.appearance.put('tabHeight', height);
      await this.appearance.flush();
    } catch (_) {
      this.appearanceMessage = tr('底栏高度本次有效，暂时无法保存', this.uiLocale);
    }
  }

  private switchTab(index: number): void {
    if (index === this.activeTab) {
      return;
    }
    this.activeTab = index;
    if (index === 1) {
      this.loadShortsCache();
      if (this.shortsCards.length < SHORTS_INITIAL_COUNT) {
        this.loadShortsList();
      }
    } else {
      this.shortsRefreshGeneration++;
      if (this.shortsListAttached) {
        WebPowerCoordinator.disposeController(this.shortsRefreshWeb, 'shorts-list');
      } else {
        WebPowerCoordinator.release('shorts-list');
      }
      this.shortsListAttached = false;
      this.shortsListSourceReady = false;
      this.shortsRefreshing = false;
      this.shortsListLoading = false;
      this.shortsListRefreshActive = false;
    }
    if (index !== 0 && !this.homeLoading && !this.homeRefreshing && !this.homePaging) {
      this.sleepHomeWeb();
    }
  }

  private homeTabTapped(index: number): void {
    if (index !== 0) {
      this.lastHomeTap = 0;
      return;
    }
    const now = Date.now();
    if (now - this.lastHomeTap <= HOME_DOUBLE_TAP_MS) {
      this.lastHomeTap = 0;
      this.scrollHomeToTop();
    } else {
      this.lastHomeTap = now;
    }
  }

  private scrollHomeToTop(): void {
    if (this.activeTab === 0 && this.homeCards.length > 0) {
      this.homeScroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
    }
  }

  private loadShorts(): void {
    if (!this.watchParams?.shorts || !this.shortsAttached || this.inBackground) {
      return;
    }
    const current = this.watchParams?.shorts ? this.watchParams.id : '';
    this.shortsAnchor = current;
    this.shortsError = false;
    const generation = ++this.shortsGeneration;
    const target = YOUTUBE_HOME + '/shorts' + (current ? '/' + current : '');
    this.shortsBusy = false;
    try {
      WebPowerCoordinator.wakeController(this.shortsWeb, 'shorts-feed');
      this.shortsWeb.loadUrl(youtubeLocalizedUrl(target));
      this.prefetchShorts(generation);
    } catch (_) {
      this.shortsBusy = false;
      this.shortsError = true;
      WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false);
    }
  }

  private acceptsShortsFeed(current?: WatchParams): boolean {
    if (!current || (this.shortsAnchor && current.id !== this.shortsAnchor)) {
      return false;
    }
    if (this.shortsAnchor) {
      this.shortsAnchor = '';
      hilog.info(0, 'QtubeShorts', 'Official recommendation feed matched the selected Short');
    }
    return true;
  }

  private nextUnplayedShortIndex(): number {
    return this.shortsHistory.findIndex((item, index) => index > this.shortsIndex && !this.playedShorts.has(item.id));
  }

  private unplayedShortCount(): number {
    return this.shortsHistory.slice(this.shortsIndex + 1).filter(item => !this.playedShorts.has(item.id)).length;
  }

  private async unreadOfficialShorts(feed: WatchParams[]): Promise<WatchParams[]> {
    const ids = feed.map(item => item.id).filter(id =>
      !this.queuedShorts.has(id) && !this.checkedShorts.has(id) && !this.playedShorts.has(id));
    if (ids.length && this.shortsProgress) {
      try {
        const seen = await this.shortsProgress.watchedIds(ids);
        seen.forEach(id => this.playedShorts.add(id));
        ids.forEach(id => this.checkedShorts.add(id));
      } catch (_) {
        // In-memory tracking still prevents repeats during this session.
      }
    }
    return feed.filter(item => !this.queuedShorts.has(item.id) && !this.playedShorts.has(item.id));
  }

  private async readShorts(generation: number, previous: string): Promise<void> {
    if (!this.shortsAttached || this.inBackground) {
      if (generation === this.shortsGeneration) {
        this.shortsBusy = false;
      }
      return;
    }
    WebPowerCoordinator.wakeController(this.shortsWeb, 'shorts-feed');
    let lastAdvanceAt = 0;
    try {
      for (let attempt = 0; attempt < 36; attempt++) {
        await new Promise<void>(resolve => { setTimeout(resolve, 350); });
        if (generation !== this.shortsGeneration || this.watchParams?.id !== previous || this.inBackground) {
          return;
        }
        try {
          const feed = decodeShortsFeed(await this.shortsWeb.runJavaScript(READ_SHORTS_FEED));
          if (generation !== this.shortsGeneration) {
            return;
          }
          const current = feed[0];
          if (!this.acceptsShortsFeed(current)) {
            continue;
          }
          const next = (await this.unreadOfficialShorts(feed)).find(item => item.id !== previous);
          if (generation !== this.shortsGeneration || this.watchParams?.id !== previous) {
            return;
          }
          if (next) {
            this.queuedShorts.add(next.id);
            this.shortsHistory.push(next);
            this.shortsBusy = false;
            this.activateShort(next, this.shortsHistory.length - 1);
            return;
          }
          if (Date.now() - lastAdvanceAt >= 850) {
            lastAdvanceAt = Date.now();
            await this.shortsWeb.runJavaScript(ADVANCE_SHORTS_FEED);
          }
        } catch (_) {
          // ArkWeb briefly rejects scripts during navigation.
        }
      }
      if (generation === this.shortsGeneration) {
        this.shortsBusy = false;
        this.shortsError = true;
      }
    } finally {
      if (this.shortsPrefetchGeneration !== this.shortsGeneration) {
        WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false);
      }
    }
  }

  private nextShort(): boolean {
    if (this.shortsDragging) {
      this.pendingShortAutoplay = true;
      return true;
    }
    if (!this.watchParams?.shorts || this.shortsBusy || this.shortsSliding) {
      return false;
    }
    const index = this.nextUnplayedShortIndex();
    const queued = this.shortsHistory[index];
    if (queued) {
      this.activateShort(queued, index);
      return true;
    }
    this.shortsBusy = true;
    this.shortsError = false;
    this.readShorts(++this.shortsGeneration, this.watchParams.id);
    return true;
  }

  private beginShortDrag(id: string): boolean {
    if (this.watchParams?.id !== id || !this.viewportHeight || this.shortsSliding || this.shortsBusy ||
      this.watchMinimized || this.watchSystemPip) {
      return false;
    }
    this.shortsDragging = true;
    return true;
  }

  private stageAdjacentShort(item: WatchParams, direction: number): boolean {
    if (direction < 0 && this.shortsPast?.id !== item.id) {
      this.shortsPast = item;
      return true;
    }
    if (direction > 0 && this.shortsStandby?.id !== item.id) {
      this.shortsStandby = item;
      return true;
    }
    return false;
  }

  private moveShortDrag(offset: number): void {
    if (!this.shortsDragging || !Number.isFinite(offset)) {
      return;
    }
    const direction = offset > 0 ? -1 : 1;
    const index = direction > 0 ? this.nextUnplayedShortIndex() : this.shortsIndex - 1;
    const adjacent = this.shortsHistory[index];
    if (adjacent) {
      this.stageAdjacentShort(adjacent, direction);
      this.shortsDragOffset = Math.max(-this.viewportHeight, Math.min(this.viewportHeight, offset));
    } else {
      this.shortsDragOffset = Math.sign(offset) * Math.min(64, Math.abs(offset) * 0.22);
    }
  }

  private finishShortDrag(offset: number, velocity: number): void {
    if (!this.shortsDragging) {
      return;
    }
    const direction = offset > 0 ? -1 : 1;
    const index = direction > 0 ? this.nextUnplayedShortIndex() : this.shortsIndex - 1;
    const adjacent = this.shortsHistory[index];
    const distance = Math.abs(offset);
    const flick = distance >= 22 && Math.abs(velocity) >= 700 && Math.sign(velocity) === Math.sign(offset);
    const commit = distance >= Math.min(140, Math.max(54, this.viewportHeight * 0.20)) || flick;
    if (commit && adjacent) {
      this.shortsDragging = false;
      this.pendingShortAutoplay = false;
      this.activateShort(adjacent, index);
    } else {
      this.resetShortDrag(commit && direction > 0);
    }
  }

  private resetShortDrag(loadNext: boolean = false): void {
    if (!this.shortsDragging || this.shortsSliding) {
      return;
    }
    const generation = ++this.shortsSlideGeneration;
    this.shortsSliding = true;
    this.getUIContext().animateTo({
      duration: 200, curve: Curve.EaseOut,
      onFinish: () => {
        if (generation !== this.shortsSlideGeneration) {
          return;
        }
        this.shortsSliding = false;
        this.shortsDragging = false;
        const advance = loadNext || this.pendingShortAutoplay;
        this.pendingShortAutoplay = false;
        if (advance) {
          this.nextShort();
        }
      }
    }, () => { this.shortsDragOffset = 0; });
  }

  private activateShort(item: WatchParams, index: number, prefetch: boolean = true): void {
    const current = this.watchParams;
    const direction = index < this.shortsIndex ? -1 : 1;
    if (current?.shorts && current.id !== item.id && this.viewportHeight && !this.watchMinimized &&
      !this.watchSystemPip && AppStorage.get<boolean>('qtubeInBackground') !== true) {
      this.shortsSliding = true;
      const needsLayout = this.stageAdjacentShort(item, direction);
      const generation = ++this.shortsSlideGeneration;
      const settle = () => {
        if (generation !== this.shortsSlideGeneration) {
          return;
        }
        this.getUIContext().animateTo({
          duration: 235, curve: Curve.EaseOut,
          onFinish: () => {
            if (generation === this.shortsSlideGeneration) {
              this.showShort(item, index, prefetch);
            }
          }
        }, () => { this.shortsDragOffset = direction > 0 ? -this.viewportHeight : this.viewportHeight; });
      };
      if (needsLayout) {
        setTimeout(settle, 24);
      } else {
        settle();
      }
      return;
    }
    this.showShort(item, index, prefetch);
  }

  private showShort(item: WatchParams, index: number, prefetch: boolean): void {
    const current = this.watchParams?.shorts ? this.watchParams : undefined;
    const goingBack = index < this.shortsIndex;
    this.shortsIndex = index;
    const minimized = this.watchMinimized;
    this.shortsCounts = this.shortMetrics.get(item.id);
    this.presentWatch(item, false, this.watchSystemPip);
    this.watchMinimized = minimized;
    this.shortsPast = goingBack ? undefined : current;
    this.shortsStandby = undefined;
    this.shortsSliding = false;
    this.shortsDragOffset = 0;
    if (prefetch) {
      this.prefetchShorts(this.shortsGeneration);
    }
  }

  private queueShortWarmup(): void {
    if (!this.shortsSliding && this.watchParams?.shorts && this.watchParams.id === this.shortReadyId &&
      AppStorage.get<string>('qtubeMseSource') === 'rolling') {
      const next = this.shortsHistory[this.nextUnplayedShortIndex()];
      if (next && next.id !== this.shortsStandby?.id) {
        this.shortsStandby = next;
        hilog.info(0, 'QtubeShorts', 'Scheduled next media warmup');
      }
    }
  }

  private watchPlaybackReady(id: string): void {
    const current = this.watchParams;
    if (current?.shorts && id === current.id) {
      if (!this.playedShorts.has(id)) {
        this.playedShorts.add(id);
        this.shortsProgress?.saveHistory(this.shortCard(current), Date.now()).catch(() => {});
      }
      this.shortReadyId = id;
      this.queueShortWarmup();
    }
  }

  private loadShortsCache(): void {
    const generation = this.shortsRefreshGeneration;
    this.homeCache?.readBrowse('shorts-feed|' + youtubeLocaleParams()).then(snapshot => {
      if (generation === this.shortsRefreshGeneration && !this.shortsCards.length && snapshot?.cards.length) {
        this.shortsCards = snapshot.cards;
      }
    }).catch(() => {});
  }

  private listShorts(): HomeCard[] {
    const seen = new Set<string>();
    return this.shortsCards.concat(this.homeCards.filter(card => card.shorts)).filter(card => {
      if (seen.has(card.id)) {
        return false;
      }
      seen.add(card.id);
      return true;
    });
  }

  private shortsColumnCount(): number {
    const usable = this.contentViewportWidth() - 2 * SHORTS_GRID_INSET;
    return Math.max(2, Math.min(8, Math.floor((usable + SHORTS_GRID_GAP) /
      (SHORTS_MIN_CARD_WIDTH + SHORTS_GRID_GAP))));
  }

  private shortsCardWidth(): number {
    const columns = this.shortsColumnCount();
    const usable = this.contentViewportWidth() - 2 * SHORTS_GRID_INSET - (columns - 1) * SHORTS_GRID_GAP;
    return usable > 0 ? Math.min(SHORTS_MAX_CARD_WIDTH, usable / columns) : SHORTS_MIN_CARD_WIDTH;
  }

  private shortRows(): HomeCard[][] {
    const cards = this.listShorts();
    const columns = this.shortsColumnCount();
    const rows: HomeCard[][] = [];
    for (let index = 0; index < cards.length; index += columns) {
      rows.push(cards.slice(index, index + columns));
    }
    return rows;
  }

  @Builder
  shortsList() {
    Refresh({ refreshing: this.shortsRefreshing }) {
      Scroll(this.shortsScroller) {
        Column({ space: 14 }) {
          if (!this.listShorts().length) {
            if (this.shortsListError) {
              Button(tr('重试', this.uiLocale)).onClick(() => this.loadShortsList(true))
            } else if (!this.inBackground) {
              LoadingProgress().width(28).height(28).color(this.accent).margin({ top: 18 })
            }
          }
          ForEach(this.shortRows(), (cards: HomeCard[]) => {
            Row({ space: SHORTS_GRID_GAP }) {
              ForEach(cards, (card: HomeCard) => {
                Column() {
                  qtubeVideoCard(card, () => this.openHomeCard(card), SHORTS_THUMBNAIL_ASPECT, this.uiLocale, false, true)
                }.width(this.shortsCardWidth())
              }, (card: HomeCard) => card.id)
            }.width(this.shortsColumnCount() * (this.shortsCardWidth() + SHORTS_GRID_GAP) - SHORTS_GRID_GAP)
              .alignItems(VerticalAlign.Top).justifyContent(FlexAlign.Start)
          }, (cards: HomeCard[]) => cards.map(card => card.id).join('|'))
          if (this.shortsListLoading && !this.shortsRefreshing && this.listShorts().length && !this.inBackground) {
            LoadingProgress().width(24).height(24).color(this.accent)
          }
        }.width('100%').padding({ top: 5, bottom: this.feedBottomReserve(20) })
      }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off).onReachEnd(() => {
        this.loadShortsList();
      })
    }.width('100%').height('100%').onRefreshing(() => this.loadShortsList(true))
  }

  private shortCard(item: WatchParams): HomeCard {
    return {
      id: item.id, title: item.title, author: '', avatar: '', stats: '', duration: '',
      image: 'https://i.ytimg.com/vi/' + item.id + '/hqdefault.jpg', shorts: true
    };
  }

  private cacheShortsCards(): void {
    this.homeCache?.replaceBrowse('shorts-feed|' + youtubeLocaleParams(), {
      title: 'Shorts', subtitle: '', description: '', avatar: '', signedIn: false, ready: true,
      cards: this.shortsCards.slice(0, SHORTS_CACHE_LIMIT), links: []
    }).catch(() => {});
  }

  private rememberShort(item: WatchParams): void {
    if (!item.title || this.shortsListLoading || this.shortsCards.some(card => card.id === item.id)) {
      return;
    }
    this.shortsCards = this.shortsCards.concat([this.shortCard(item)]);
    this.cacheShortsCards();
  }

  private async loadShortsList(refresh: boolean = false): Promise<void> {
    if (!this.shortsListAttached || this.inBackground || this.activeTab !== 1 || this.watchParams?.shorts ||
      (this.shortsListLoading && (!refresh || this.shortsListRefreshActive))) {
      return;
    }
    const generation = ++this.shortsRefreshGeneration;
    this.shortsListRefreshActive = refresh;
    this.shortsRefreshing = refresh;
    this.shortsListLoading = true;
    WebPowerCoordinator.wakeController(this.shortsRefreshWeb, 'shorts-list');
    if (refresh) {
      this.shortsScroller.scrollEdge(Edge.Top);
      hilog.info(0, 'QtubeShorts', 'Shorts list refresh started');
    }
    this.shortsListError = false;
    const existing = new Set(this.listShorts().map(card => card.id));
    const target = refresh ? SHORTS_PAGE_SIZE : Math.max(SHORTS_PAGE_SIZE, SHORTS_INITIAL_COUNT - this.shortsCards.length);
    const fresh: HomeCard[] = [];
    const deadline = Date.now() + SHORTS_LIST_REQUEST_MS;
    let lastProgressAt = Date.now();
    let lastActive = '';
    let lastAdvanceAt = 0;
    let publishedCount = 0;
    let restarted = false;
    try {
      if (!this.shortsListSourceReady) {
        this.openShortsListSource();
        restarted = true;
      }
      while (Date.now() < deadline && fresh.length < target && !this.inBackground) {
        await new Promise<void>(resolve => { setTimeout(resolve, 350); });
        if (generation !== this.shortsRefreshGeneration || this.inBackground || (!refresh && this.watchParams?.shorts)) {
          return;
        }
        try {
          const feed = decodeShortsFeed(await this.shortsRefreshWeb.runJavaScript(READ_SHORTS_FEED));
          if (generation !== this.shortsRefreshGeneration) {
            return;
          }
          const now = Date.now();
          for (const item of feed) {
            if (fresh.length < target && item.title && !existing.has(item.id)) {
              existing.add(item.id);
              fresh.push(this.shortCard(item));
              lastProgressAt = now;
            }
          }
          if (fresh.length > publishedCount && (!publishedCount || fresh.length - publishedCount >= 3)) {
            this.publishShortsBatch(fresh, refresh);
            publishedCount = fresh.length;
          }
          const current = feed[0]?.id || '';
          if (current && current !== lastActive) {
            lastActive = current;
            lastProgressAt = now;
          }
          if (now - lastProgressAt >= (lastActive ? 3500 : 7000)) {
            if (refresh && !restarted && !fresh.length) {
              this.openShortsListSource();
              restarted = true;
              lastActive = '';
              lastProgressAt = now;
            } else {
              break;
            }
          }
          if (fresh.length < target && current && now - lastAdvanceAt >= 850) {
            await this.shortsRefreshWeb.runJavaScript(ADVANCE_SHORTS_FEED);
            lastAdvanceAt = now;
          }
        } catch (_) {
          // ArkWeb may reject a script while the next reel is mounting.
        }
      }
    } catch (_) {
      this.shortsListSourceReady = false;
    } finally {
      if (generation === this.shortsRefreshGeneration) {
        if (fresh.length) {
          if (fresh.length !== publishedCount) {
            this.publishShortsBatch(fresh, refresh);
          }
          this.cacheShortsCards();
          hilog.info(0, 'QtubeShorts', 'Shorts list %{public}s: added %{public}d, total %{public}d',
            refresh ? 'refresh' : 'page', fresh.length, this.shortsCards.length);
        } else {
          this.shortsListError = !this.listShorts().length;
          if (refresh && this.activeTab === 1 && !this.watchParams?.shorts && !this.shortsListError) {
            this.getUIContext().getPromptAction().showToast({ message: tr('暂时没有新的 Shorts，请稍后再试', this.uiLocale) });
          }
        }
        this.shortsListLoading = false;
        this.shortsRefreshing = false;
        this.shortsListRefreshActive = false;
        if (this.shortsListAttached) {
          WebPowerCoordinator.sleepController(this.shortsRefreshWeb, 'shorts-list', false);
        } else {
          WebPowerCoordinator.release('shorts-list');
        }
      }
    }
  }

  private publishShortsBatch(fresh: HomeCard[], refresh: boolean): void {
    const added = new Set(fresh.map(card => card.id));
    const retained = this.shortsCards.filter(card => !added.has(card.id));
    this.shortsCards = refresh ? fresh.concat(retained) : retained.concat(fresh);
  }

  private openShortsListSource(): void {
    this.shortsRefreshWeb.loadUrl(youtubeLocalizedUrl(YOUTUBE_HOME + '/shorts'),
      [{ headerKey: 'Cache-Control', headerValue: 'no-cache' }]);
    this.shortsListSourceReady = true;
  }

  private async prefetchShorts(generation: number): Promise<void> {
    if (!this.watchParams?.shorts || !this.shortsAttached || this.inBackground || this.shortsPrefetchGeneration === generation) {
      return;
    }
    this.shortsPrefetchGeneration = generation;
    WebPowerCoordinator.wakeController(this.shortsWeb, 'shorts-feed');
    let advancedFrom = '';
    let waitedForCounts = 0;
    try {
      for (let attempt = 0; attempt < 28 && generation === this.shortsGeneration && !this.inBackground; attempt++) {
        await new Promise<void>(resolve => { setTimeout(resolve, 500); });
        if (generation !== this.shortsGeneration || this.shortsBusy || this.inBackground) {
          return;
        }
        try {
          const feed = decodeShortsFeed(await this.shortsWeb.runJavaScript(READ_SHORTS_FEED));
          if (generation !== this.shortsGeneration || !this.acceptsShortsFeed(feed[0])) {
            continue;
          }
          const metrics = decodeShortsCounts(await this.shortsWeb.runJavaScript(READ_SHORTS_COUNTS));
          if (generation !== this.shortsGeneration) {
            return;
          }
          if (metrics?.id && (metrics.likes || metrics.comments)) {
            this.shortMetrics.set(metrics.id, metrics);
            if (metrics.id === this.watchParams?.id) {
              this.shortsCounts = metrics;
            }
          }
          const upcoming = await this.unreadOfficialShorts(feed);
          if (generation !== this.shortsGeneration) {
            return;
          }
          for (const item of upcoming) {
            if (this.unplayedShortCount() >= 3) {
              return;
            }
            this.rememberShort(item);
            this.queuedShorts.add(item.id);
            this.shortsHistory.push(item);
            this.queueShortWarmup();
            const embed = 'https://www.youtube.com/embed/' + item.id;
            hilog.info(0, 'QtubeShorts', 'Prefetched feed entries=%{public}d', this.unplayedShortCount());
            webview.WebviewController.prepareForPageLoad(embed, true, 2);
            this.shortsWeb.prefetchPage(embed);
          }
          if (this.unplayedShortCount() >= 3) {
            return;
          }
          if (advancedFrom !== feed[0].id && ((metrics?.likes && metrics.comments) || waitedForCounts >= 4)) {
            if ((await this.shortsWeb.runJavaScript(ADVANCE_SHORTS_FEED)) === 'true') {
              advancedFrom = feed[0].id;
              waitedForCounts = 0;
            }
          } else {
            waitedForCounts++;
          }
        } catch (_) {
          // The reel view can be transitioning to the next entry.
        }
      }
      if (generation === this.shortsGeneration && !this.listShorts().length) {
        this.shortsError = true;
      }
    } finally {
      if (this.shortsPrefetchGeneration === generation) {
        this.shortsPrefetchGeneration = -1;
        if (!this.shortsBusy) {
          if (this.shortsAttached) {
            WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false);
          } else {
            WebPowerCoordinator.release('shorts-feed');
          }
        }
      }
    }
  }

  private stopChipTimer(): void {
    if (this.chipTimer >= 0) {
      clearTimeout(this.chipTimer);
      this.chipTimer = -1;
    }
  }

  private async loadCachedHome(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const generation = this.homeGeneration;
    if (!this.homeCache) {
      this.homeCache = new HomeCache(context);
      this.thumbnails = new HomeThumbnails(context.cacheDir);
      this.loadShortsCache();
    }
    try {
      const cached = await this.homeCache.read(this.localizedCacheKey(HOME_DEFAULT));
      if (generation !== this.homeGeneration) {
        return;
      }
      if (cached) {
        this.showHome(cached);
      }
    } catch (_) {
      if (generation !== this.homeGeneration) {
        return;
      }
      this.homeNotice = tr('暂时无法读取首页缓存。', this.uiLocale);
    }
    if (AppStorage.get<boolean>('videoLinkCacheOnly') === true) {
      this.homeLoading = false;
    } else {
      this.recreateHomeWeb();
      this.scheduleHome(generation, 0, 1000);
    }
  }

  private showHome(snapshot: HomeSnapshot): void {
    this.homeCards = snapshot.cards.map((card: HomeCard): HomeCard => ({
      id: card.id, title: card.title, author: card.author, stats: card.stats, duration: card.duration,
      shorts: card.shorts, avatar: card.avatar, image: this.thumbnails?.cached(card) || card.image
    }));
    if (snapshot.labels.length > 0) {
      this.chips = snapshot.labels.map((label: string): FeedChip => ({ label: label, selected: false }));
      this.selectedChip = this.requestedChip || snapshot.labels[0];
    }
    this.publicFallback = snapshot.officialChannel;
    this.homeLoading = false;
    this.homeNotice = '';
    this.thumbnails?.warm(snapshot.cards);
  }

  private async pickChip(label: string): Promise<void> {
    if ((label === this.selectedChip && this.homeSourceKey === this.homeKey) || this.homeRefreshing) {
      return;
    }
    this.homeGeneration++;
    const generation = this.homeGeneration;
    this.stopChipTimer();
    this.resetHomeSource();
    this.requestedChip = label === this.chips[0]?.label ? '' : label;
    this.homeKey = this.requestedChip ? 'topic:' + this.requestedChip : HOME_DEFAULT;
    this.chipAppliedAt = 0;
    this.homeNotice = '';
    this.homeLoading = true;
    try {
      const snapshot = await this.homeCache?.read(this.localizedCacheKey(this.homeKey));
      if (generation !== this.homeGeneration) {
        return;
      }
      if (snapshot?.cards.length) {
        this.showHome(snapshot);
      }
    } catch (_) {
      // Keep the last displayed recommendations if the category has no readable cache.
    }
    if (generation === this.homeGeneration && !this.inBackground) {
      this.wakeHomeWeb();
      this.scheduleHome(generation, 0, 0);
    }
  }

  private resetHomeSource(): void {
    this.homeSourceKey = '';
    this.homePaging = false;
    this.retryMore = false;
    this.exhaustedHome = false;
  }

  private recreateHomeWeb(): void {
    if (this.homeReady) {
      WebPowerCoordinator.disposeController(this.homeWeb, 'home-feed');
    }
    this.homeReady = false;
    this.homeDocumentReady = false;
    WebPowerCoordinator.acquire('home-feed');
    this.homeWeb = new webview.WebviewController();
    this.homeWebRevision++;
    this.homeBooted = true;
  }

  private refreshNativeHome(): void {
    if (this.inBackground) {
      this.finishHome();
      return;
    }
    const generation = ++this.homeGeneration;
    this.stopChipTimer();
    this.homeRefreshing = true;
    this.resetHomeSource();
    this.homeNotice = '';
    this.homeFallback = false;
    this.chipAppliedAt = 0;
    this.recreateHomeWeb();
    this.scheduleHome(generation, 0, 700);
  }

  private scheduleHome(generation: number, attempt: number, delay: number): void {
    this.stopChipTimer();
    if (this.inBackground) {
      return;
    }
    this.chipTimer = setTimeout(() => this.fetchHome(generation, attempt), delay);
  }

  private finishHome(message: string = ''): void {
    this.homeRefreshing = false;
    this.homeLoading = false;
    this.homeNotice = message;
    if (!this.homePaging) {
      this.sleepHomeWeb();
    }
  }

  private async fetchHome(generation: number, attempt: number): Promise<void> {
    if (generation !== this.homeGeneration) {
      return;
    }
    if (this.inBackground) {
      this.finishHome();
      return;
    }
    if (attempt > 20) {
      this.finishHome(this.homeCards.length ? tr('暂时无法刷新，已保留本地内容。', this.uiLocale) : tr('暂时无法加载首页。', this.uiLocale));
      return;
    }
    if (!this.homeReady || !this.homeDocumentReady) {
      this.scheduleHome(generation, attempt + 1, 600);
      return;
    }
    try {
      const labels = decodeChips(await this.homeWeb.runJavaScript(READ_CHIPS));
      if (generation !== this.homeGeneration) {
        return;
      }
      const selected = labels.find(item => item.selected)?.label || labels[0]?.label;
      if (attempt >= 6 && labels.length && this.requestedChip &&
        !labels.some(item => item.label === this.requestedChip)) {
        this.requestedChip = '';
        this.homeKey = HOME_DEFAULT;
        this.chipAppliedAt = 0;
      }
      const desired = this.requestedChip || labels[0]?.label;
      const key = this.homeKey;
      if (labels.length && desired && selected !== desired) {
        if (!this.chipAppliedAt || Date.now() - this.chipAppliedAt >= 1400) {
          await this.homeWeb.runJavaScript(selectChipScript(desired));
          if (generation === this.homeGeneration) {
            this.chipAppliedAt = Date.now();
          }
        }
      } else if (!this.chipAppliedAt || Date.now() - this.chipAppliedAt >= 1400) {
        const cards = decodeHomeCards(await this.homeWeb.runJavaScript(READ_HOME_CARDS));
        if (generation !== this.homeGeneration) {
          return;
        }
        if (cards.length && (labels.length > 0 || this.homeFallback || attempt >= 4)) {
          const cacheKey = this.localizedCacheKey(key);
          const previous = this.homeRefreshing ? undefined : await this.homeCache?.read(cacheKey).catch(() => undefined);
          if (generation !== this.homeGeneration) {
            return;
          }
          const seen = new Set(cards.map(card => card.id));
          const snapshot: HomeSnapshot = {
            cards: previous ? cards.concat(previous.cards.filter(card => !seen.has(card.id))) : cards,
            labels: labels.length ? labels.map(item => item.label) : this.chips.map(item => item.label),
            officialChannel: this.homeFallback
          };
          let displayed = snapshot;
          try {
            await this.homeCache?.replace(cacheKey, snapshot);
            displayed = await this.homeCache?.read(cacheKey) ?? snapshot;
          } catch (_) {
            // An unavailable cache must not suppress a successfully loaded page.
          }
          if (generation !== this.homeGeneration) {
            return;
          }
          this.homeSourceKey = key;
          this.showHome(displayed);
          this.finishHome();
          return;
        }
        if (!this.homeFallback && !this.requestedChip && attempt >= 3) {
          const empty = await this.homeWeb.runJavaScript(NO_HOME_RECOMMENDATIONS);
          if (empty === 'true' && generation === this.homeGeneration) {
            this.homeFallback = true;
            this.homeDocumentReady = false;
            this.homeWeb.loadUrl(youtubeLocalizedUrl(YOUTUBE_HOME + PUBLIC_HOME));
          }
        }
      }
    } catch (_) {
      // Keep the last committed SQLite snapshot while the source page or network recovers.
    }
    if (generation === this.homeGeneration) {
      this.scheduleHome(generation, attempt + 1, 600);
    }
  }

  private async moreHome(): Promise<void> {
    if (this.inBackground || this.activeTab !== 0 || this.homePaging || this.homeRefreshing || this.homeLoading || this.exhaustedHome ||
      this.homeSourceKey !== this.homeKey || !this.homeCache) {
      return;
    }
    const generation = this.homeGeneration;
    const category = this.homeKey;
    this.homePaging = true;
    this.retryMore = false;
    this.wakeHomeWeb();
    try {
      const previous = await this.homeCache.read(this.localizedCacheKey(category));
      if (!previous || generation !== this.homeGeneration || this.inBackground) {
        return;
      }
      const seen = new Set(previous.cards.map(card => card.id));
      let continuation = false;
      for (let attempt = 0; attempt < 10 && generation === this.homeGeneration && !this.inBackground; attempt++) {
        if (attempt % 3 === 0) {
          const advanced = await this.homeWeb.runJavaScript(ADVANCE_HOME_FEED);
          continuation = continuation || advanced === 'true';
        }
        await new Promise<void>(resolve => { setTimeout(resolve, 650); });
        if (generation !== this.homeGeneration || this.inBackground) {
          return;
        }
        const loaded = decodeHomeCards(await this.homeWeb.runJavaScript(READ_HOME_CARDS));
        if (generation !== this.homeGeneration) {
          return;
        }
        const additional = loaded.filter(card => !seen.has(card.id));
        if (additional.length > 0) {
          const snapshot: HomeSnapshot = {
            cards: previous.cards.concat(additional),
            labels: previous.labels,
            officialChannel: previous.officialChannel
          };
          await this.homeCache.replace(this.localizedCacheKey(category), snapshot);
          const saved = await this.homeCache.read(this.localizedCacheKey(category));
          if (generation === this.homeGeneration && saved) {
            this.showHome(saved);
          }
          return;
        }
      }
      if (generation === this.homeGeneration) {
        this.exhaustedHome = !continuation;
        this.retryMore = continuation;
      }
    } catch (_) {
      if (generation === this.homeGeneration) {
        this.retryMore = true;
      }
    } finally {
      if (generation === this.homeGeneration) {
        this.homePaging = false;
        if (!this.homeLoading && !this.homeRefreshing) {
          this.sleepHomeWeb();
        }
      }
    }
  }

  private openHomeCard(card: HomeCard): void {
    if (card.shorts) {
      this.closeWatch();
      const short: WatchParams = { id: card.id, title: card.title, kids: false, shorts: true };
      this.shortsHistory = [short];
      this.queuedShorts = new Set([card.id]);
      if (!this.shortsProgress) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (context) {
          this.shortsProgress = new PlaybackProgress(context);
        }
      }
      this.showShort(short, 0, false);
      this.loadShorts();
      return;
    }
    this.presentWatch({ id: card.id, title: card.title, kids: false });
  }

  private presentWatch(params: WatchParams, fromHistory: boolean = false, keepPip: boolean = false,
    keepFullscreen: boolean = false): void {
    if (this.watchParams?.id !== params.id || this.watchParams?.localPath !== params.localPath) {
      if (!params.shorts && !fromHistory) {
        this.watchHistory = [...this.watchHistory.slice(0, this.watchHistoryIndex + 1), params];
        this.watchHistoryIndex = this.watchHistory.length - 1;
      }
      const reuseSurface = keepPip && this.watchSystemPip &&
        this.watchNavigation.switchInPip(params, this.shortPositions.get(params.id) ?? 0);
      if (!reuseSurface) {
        this.watchNavigation.owner = '';
        if (!keepFullscreen || this.watchMinimized || this.watchSystemPip || params.shorts) {
          if (this.watchNavigation.fullscreen || (this.watchParams?.shorts && !params.shorts)) {
            this.restoreBrowseWindow();
          }
          this.watchNavigation.fullscreen = false;
        }
        this.watchSurfaceKey = this.videoKey(params);
        this.watchAspect = params.shorts ? 9 / 16 : 16 / 9;
        this.watchSystemPip = false;
      }
      this.watchParams = params;
      if (!params.localPath) {
        AppStorage.setOrCreate('qtubeContinueVideoId', params.id);
        AppStorage.setOrCreate('qtubeContinueTitle', params.title || 'YouTube');
        AppStorage.setOrCreate('qtubeContinueKids', params.kids === true);
        AppStorage.setOrCreate('qtubeContinueShorts', params.shorts === true);
        AppStorage.setOrCreate('qtubeContinuePosition', Math.max(0, Math.floor(params.startPosition ?? 0)));
      }
    }
    this.watchMinimized = false;
  }

  private moveWatch(direction: number): void {
    if (this.watchParams?.shorts) {
      const index = direction > 0 ? this.nextUnplayedShortIndex() : this.shortsIndex - 1;
      const short = this.shortsHistory[index];
      if (short && !this.shortsBusy && !this.shortsSliding) {
        this.activateShort(short, index);
      }
      return;
    }
    const index = this.watchHistoryIndex + direction;
    const video = this.watchHistory[index];
    if (video) {
      this.watchHistoryIndex = index;
      this.presentWatch(video, true, this.watchSystemPip, true);
    }
  }

  private restoreBrowseWindow(): void {
    const context = this.getUIContext().getHostContext();
    if (context) {
      this.watchNavigation.applyWindowMode(context, false);
    }
  }

  private closeWatch(): void {
    const wasShort = this.watchParams?.shorts;
    this.watchNavigation.owner = '';
    this.watchNavigation.fullscreen = false;
    if (this.watchParams) {
      this.restoreBrowseWindow();
    }
    if (wasShort) {
      this.shortsGeneration++;
      this.shortsAnchor = '';
      this.shortsIndex = -1;
      this.shortsBusy = false;
      if (this.shortsAttached) {
        WebPowerCoordinator.disposeController(this.shortsWeb, 'shorts-feed');
      } else {
        WebPowerCoordinator.release('shorts-feed');
      }
      this.shortsAttached = false;
    }
    this.shortsSlideGeneration++;
    this.shortsSliding = false;
    this.shortsDragOffset = 0;
    this.shortsDragging = false;
    this.pendingShortAutoplay = false;
    this.shortsPast = undefined;
    this.shortsStandby = undefined;
    this.shortReadyId = '';
    this.watchParams = undefined;
    AppStorage.setOrCreate('qtubeContinueVideoId', '');
    AppStorage.setOrCreate('qtubeContinuePosition', 0);
    this.watchSurfaceKey = '';
    this.watchSystemPip = false;
    this.watchMinimized = false;
    this.miniOffsetX = 0;
    this.miniOffsetY = 0;
    this.watchNavigation.back = () => false;
    this.watchNavigation.switchInPip = () => false;
    if (wasShort && this.activeTab === 1 && this.shortsCards.length < SHORTS_INITIAL_COUNT) {
      this.loadShortsList();
    }
  }

  private playerItems(): WatchParams[] {
    if (!this.watchParams) {
      // Never mount an idle standby WatchPage/libmpv/Vulkan/WebView while sitting on the Shorts grid.
      return [];
    }
    const items: WatchParams[] = [this.watchParams];
    if (!this.inBackground && this.shortsPast && !this.isActiveWatch(this.shortsPast)) {
      items.push(this.shortsPast);
    }
    if (!this.inBackground && this.shortsStandby && !this.isActiveWatch(this.shortsStandby) &&
      this.shortsStandby.id !== this.shortsPast?.id) {
      items.push(this.shortsStandby);
    }
    return items;
  }

  private videoKey(params: WatchParams): string {
    return params.id + (params.localPath ? ':local' : '');
  }

  private isActiveWatch(params: WatchParams): boolean {
    return this.videoKey(params) === this.watchSurfaceKey || params.id === this.watchParams?.id;
  }

  private watchOffset(params: WatchParams): number {
    if (this.isActiveWatch(params)) {
      return this.shortsDragOffset;
    }
    return this.shortsDragOffset + (params.id === this.shortsPast?.id ? -1 : 1) * this.viewportHeight;
  }

  private miniPlayerWidth(): number {
    const preferred = this.usesSideRail() ? WIDE_MINI_PLAYER_WIDTH : MINI_PLAYER_WIDTH;
    return this.viewportWidth > 0 ?
      Math.min(preferred, Math.max(140, this.viewportWidth - 2 * MINI_PLAYER_MARGIN)) : preferred;
  }

  private miniPlayerHeight(): number {
    return Math.min(250, this.miniPlayerWidth() / Math.max(0.4, this.watchAspect));
  }

  private miniDefaultBottomMargin(): number {
    return this.usesSideRail() ? (16 + this.feedTabInset()) : (this.tabHeight + 13);
  }

  private clampMiniOffsetX(offset: number): number {
    if (this.viewportWidth <= 0) {
      return 0;
    }
    const minX = -Math.max(0, this.viewportWidth - this.miniPlayerWidth() - 2 * MINI_PLAYER_MARGIN);
    return Math.max(minX, Math.min(0, offset));
  }

  private clampMiniOffsetY(offset: number): number {
    if (this.viewportHeight <= 0) {
      return 0;
    }
    const defaultBottom = this.miniDefaultBottomMargin();
    const minY = -Math.max(0, this.viewportHeight - this.miniPlayerHeight() - defaultBottom - MINI_PLAYER_MARGIN);
    const maxY = Math.max(0, defaultBottom - MINI_PLAYER_MARGIN);
    return Math.max(minY, Math.min(maxY, offset));
  }

  private beginMiniDrag(globalX: number, globalY: number): void {
    this.miniDragStartX = this.clampMiniOffsetX(this.miniOffsetX);
    this.miniDragStartY = this.clampMiniOffsetY(this.miniOffsetY);
    this.miniDragAnchorX = globalX;
    this.miniDragAnchorY = globalY;
  }

  private moveMiniDrag(globalX: number, globalY: number, offsetX: number, offsetY: number): void {
    const hasGlobal = Number.isFinite(globalX) && Number.isFinite(globalY) &&
      Number.isFinite(this.miniDragAnchorX) && Number.isFinite(this.miniDragAnchorY);
    const dx = hasGlobal ? (globalX - this.miniDragAnchorX) : offsetX;
    const dy = hasGlobal ? (globalY - this.miniDragAnchorY) : offsetY;
    this.miniOffsetX = this.clampMiniOffsetX(this.miniDragStartX + dx);
    this.miniOffsetY = this.clampMiniOffsetY(this.miniDragStartY + dy);
  }

  private endMiniDrag(): void {
    this.miniDragAnchorX = Number.NaN;
    this.miniDragAnchorY = Number.NaN;
    this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
    this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
  }

  private watchTranslateX(params: WatchParams): number {
    return this.watchMinimized && this.isActiveWatch(params) ? this.clampMiniOffsetX(this.miniOffsetX) : 0;
  }

  private watchTranslateY(params: WatchParams): number {
    return this.watchMinimized && this.isActiveWatch(params) ?
      this.clampMiniOffsetY(this.miniOffsetY) : this.watchOffset(params);
  }

  private closeWatchOnBack(): boolean {
    if (!this.watchParams || this.watchSystemPip || this.watchMinimized) {
      return false;
    }
    if (!this.watchNavigation.back()) {
      this.closeWatch();
    }
    return true;
  }

  onBackPress(): boolean {
    if (this.closeWatchOnBack()) {
      return true;
    }
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.pop();
      return true;
    }
    if (this.activeTab !== 0) {
      this.tabs.changeIndex(0);
      return true;
    }
    return false;
  }

  @Builder
  header() {
    Row({ space: 9 }) {
      if (this.activeTab === 0) {
        Image($r('app.media.qtube_icon')).width(25).height(25).objectFit(ImageFit.Contain)
          .borderRadius(6).accessibilityLevel('no')
        Text($r('app.string.app_name')).fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK)
      } else {
        Text([tr('首页', this.uiLocale), 'Shorts', tr('订阅', this.uiLocale), tr('我的', this.uiLocale)][this.activeTab])
          .fontSize(19).fontWeight(FontWeight.Bold).fontColor(INK)
      }
      Blank().height('100%')
        .gesture(TapGesture({ count: 2 }).onAction(() => this.scrollHomeToTop()))
      if (!TELEVISION) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.display')).fontSize(20)
            .fontColor([this.bigScreenLandscape ? this.accent : INK])
        }.width(38).height(38)
          .backgroundColor(this.bigScreenLandscape ? LIGHT : Color.Transparent)
          .accessibilityText(tr(this.bigScreenLandscape ? '退出大屏横屏' : '大屏横屏', this.uiLocale))
          .accessibilitySelected(this.bigScreenLandscape)
          .onClick(() => WindowDisplayAdapter.toggleBigScreenLandscape())
      }
      if (this.activeTab === 0) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(22).fontColor([INK])
        }.width(42).height(42).backgroundColor(Color.Transparent).accessibilityText(tr('搜索', this.uiLocale))
          .onClick(() => this.appearanceRoutes.pushPathByName(SEARCH_ROUTE, undefined))
      } else if (this.activeTab === 1) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(22).fontColor([INK])
        }.width(42).height(42).backgroundColor(Color.Transparent)
          .accessibilityText(tr('刷新', this.uiLocale)).enabled(!this.shortsRefreshing)
          .onClick(() => this.loadShortsList(true))
      }
    }.width('100%').height(this.compactLandscape() ? 44 : 53).padding({ left: 16, right: 16 })
  }

  private openBrowse(path: string, title: string): void {
    if (!isNativeBrowsePath(path)) {
      return;
    }
    if (this.watchParams) {
      this.closeWatch();
    }
    const route = BROWSE_PREFIX + path;
    this.browseTitles.set(route, title);
    this.appearanceRoutes.pushPathByName(route, undefined);
  }

  private openNativeSignIn(): void {
    if (this.loginAttached) {
      WebPowerCoordinator.disposeController(this.loginWeb, 'login-web');
      this.loginAttached = false;
    } else {
      WebPowerCoordinator.release('login-web');
    }
    this.loginWeb = new webview.WebviewController();
    this.appearanceRoutes.pushPathByName(LOGIN_ROUTE, undefined);
  }

  private async readDownloads(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context || this.downloadsLoading) {
      return;
    }
    this.downloadsLoading = true;
    this.downloadsError = false;
    try {
      this.downloads = await new DownloadLibrary(context).list();
    } catch (_) {
      this.downloadsError = true;
    } finally {
      this.downloadsLoading = false;
    }
  }

  @Builder
  downloadList() {
    Scroll() {
      Column({ space: 10 }) {
        if (this.downloadsLoading && !this.inBackground) {
          LoadingProgress().width(28).height(28).color(this.accent)
        } else if (this.downloadsError) {
          Button(tr('下载列表加载失败，重试', this.uiLocale)).onClick(() => this.readDownloads())
        } else if (!this.downloads.length) {
          Text(tr('暂无下载', this.uiLocale)).fontSize(15).fontColor(MUTED)
        }
        ForEach(this.downloads, (video: DownloadedVideo) => {
          Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            Row({ space: 12 }) {
              SymbolGlyph($r('sys.symbol.play_round_triangle')).fontSize(25).fontColor([this.accent])
              Column({ space: 4 }) {
                Text(video.title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                if (video.channel) {
                  Text(video.channel).fontSize(12).fontColor(MUTED).maxLines(1)
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([MUTED])
            }.width('100%').padding(14)
          }.width('100%').borderRadius(14).backgroundColor(LIGHT)
            .onClick(() => this.presentWatch({ id: video.id, title: video.title, kids: false,
              localPath: video.path, localDuration: video.duration, localChannel: video.channel }))
        }, (video: DownloadedVideo) => video.id)
      }.width('100%').padding(16).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
  }

  private async checkNativeSignIn(): Promise<void> {
    try {
      const result = await this.loginWeb.runJavaScript(
        '["www.youtube.com", "m.youtube.com"].includes(location.hostname) && window.ytcfg?.get?.("LOGGED_IN") === true');
      const paths = this.appearanceRoutes.getAllPathName();
      if (result === 'true' && paths[paths.length - 1] === LOGIN_ROUTE) {
        await webview.WebCookieManager.saveCookieAsync();
        this.loginRevision++;
        this.appearanceRoutes.pop();
      }
    } catch (_) {
      // The official account page may still be navigating.
    }
  }

  @Builder
  appearanceDestination(name: string) {
    if (name === SEARCH_ROUTE) {
      NavDestination() {
        SearchPage({
          viewportWidth: this.viewportWidth,
          onVideo: card => this.openHomeCard(card),
          onBrowse: (path, title) => this.openBrowse(path, title)
        })
      }.title(tr('搜索', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === DOWNLOADS_ROUTE) {
      NavDestination() {
        this.downloadList()
      }.title(tr('下载', this.uiLocale)).backgroundColor($r('app.color.page_surface')).onShown(() => this.readDownloads())
    } else if (name.startsWith(BROWSE_PREFIX)) {
      NavDestination() {
        NativeBrowsePage({
          path: name.slice(BROWSE_PREFIX.length),
          section: 'detail',
          onVideo: card => this.openHomeCard(card),
          onBrowse: (path, title) => this.openBrowse(path, title),
          onSignIn: () => this.openNativeSignIn()
        })
      }.title(this.browseTitles.get(name) ?? tr('频道', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
    } else if (name === LOGIN_ROUTE) {
      NavDestination() {
        Web({ src: 'https://www.youtube.com/signin?next=%2Ffeed%2Flibrary',
          controller: this.loginWeb })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false)
          .onControllerAttached(() => {
            this.loginAttached = true;
            WebPowerCoordinator.markWebReady();
            if (this.loginVisible && !this.inBackground) {
              WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
            }
          })
          .onPageEnd(() => this.checkNativeSignIn())
          .width('100%').height('100%')
      }.title(tr('登录 YouTube', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
        .onShown(() => {
          this.loginVisible = true;
          if (!this.inBackground) {
            if (this.loginAttached) {
              WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
            } else {
              WebPowerCoordinator.acquire('login-web');
            }
          }
        })
        .onHidden(() => {
          this.loginVisible = false;
          if (this.loginAttached) {
            WebPowerCoordinator.sleepController(this.loginWeb, 'login-web', false);
          } else {
            WebPowerCoordinator.release('login-web');
          }
        })
        .onDisAppear(() => {
          this.loginVisible = false;
          if (this.loginAttached) {
            WebPowerCoordinator.disposeController(this.loginWeb, 'login-web');
          } else {
            WebPowerCoordinator.release('login-web');
          }
          this.loginAttached = false;
        })
    } else if (name === PROFILE_ROUTE) {
      NavDestination() {
        Column({ space: 12 }) {
          if (this.profileDetails?.avatar) {
            Image(this.profileDetails.avatar).width(72).height(72).borderRadius(36).objectFit(ImageFit.Cover)
          }
          Text(this.profileDetails?.title || tr('YouTube 账号', this.uiLocale)).fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK)
          if (this.profileDetails?.subtitle) {
            Text(this.profileDetails.subtitle).fontSize(14).fontColor(MUTED)
          }
          if (!this.profileDetails?.signedIn) {
            Button(tr('登录 YouTube', this.uiLocale)).onClick(() => this.openNativeSignIn())
          }
        }.width('100%').padding(20).alignItems(HorizontalAlign.Start)
      }.title(tr('个人详情', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
    } else if (name === LOCALE_ROUTE) {
      NavDestination() {
        Scroll() {
          Column({ space: 10 }) {
            Text(tr('界面语言', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
            ForEach(UI_LANGUAGES, (option: SettingChoice) => {
              SettingChoiceButton({
                label: option.label, selected: this.interfaceLanguage === option.value,
                onSelect: () => this.chooseInterfaceLanguage(option.value)
              })
            }, (option: SettingChoice) => option.value)
            Text(tr('YouTube 内容语言', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 12 })
            ForEach(CONTENT_LANGUAGES, (choice: SettingChoice) => {
              SettingChoiceButton({
                label: choice.label, selected: this.contentLanguage === choice.value,
                onSelect: () => this.chooseLocale(true, choice.value)
              })
            }, (choice: SettingChoice) => choice.value)
            Text(tr('内容地区', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 12 })
            ForEach(CONTENT_REGIONS, (choice: SettingChoice) => {
              SettingChoiceButton({
                label: choice.label, selected: this.contentRegion === choice.value,
                onSelect: () => this.chooseLocale(false, choice.value)
              })
            }, (choice: SettingChoice) => choice.value)
            if (this.settingsMessage) {
              Text(this.settingsMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 560 }).alignItems(HorizontalAlign.Start).padding(18)
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }.title(tr('语言与地区', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
    } else if (name === PLAYBACK_ROUTE) {
      NavDestination() {
        Scroll() {
          Column({ space: 10 }) {
            Text(tr('默认清晰度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
            ForEach(QUALITY_CHOICES, (choice: SettingChoice) => {
              SettingChoiceButton({
                label: choice.label, selected: this.quality === choice.value,
                onSelect: () => {
                  this.quality = choice.value;
                  this.storeSetting('quality', choice.value);
                }
              })
            }, (choice: SettingChoice) => choice.value)
            Text(tr('实际清晰度取决于片源与网络。', this.uiLocale)).fontSize(13).fontColor(MUTED)
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text(tr('断点续播', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
                Text(tr('再次打开同一条视频时，从上次的进度继续。', this.uiLocale)).fontSize(13).fontColor(MUTED)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.resumeEnabled }).selectedColor(this.accent)
                .accessibilityText(tr('断点续播', this.uiLocale)).onChange((enabled: boolean) => {
                  this.resumeEnabled = enabled;
                  this.storeSetting('resumeEnabled', enabled);
                })
            }.width('100%').padding(12).backgroundColor(LIGHT).borderRadius(15).margin({ top: 10 })
            if (deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv') {
              Row({ space: 10 }) {
                Column({ space: 4 }) {
                  Text(tr('硬件解码', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
                  Text(tr('关闭后改用软件解码，可缓解部分视频花屏。', this.uiLocale)).fontSize(13).fontColor(MUTED)
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.hardwareDecode }).selectedColor(this.accent)
                  .accessibilityText(tr('硬件解码', this.uiLocale)).onChange((enabled: boolean) => {
                    this.hardwareDecode = enabled;
                    this.storeSetting('hardwareDecode', enabled);
                  })
              }.width('100%').padding(12).backgroundColor(LIGHT).borderRadius(15)
            }
            if (this.settingsMessage) {
              Text(this.settingsMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 560 }).alignItems(HorizontalAlign.Start).padding(18)
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }.title(tr('播放设置', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
    } else if (name === APPEARANCE_ROUTE) {
      NavDestination() {
        Scroll() {
          Column({ space: 13 }) {
            Text(tr('外观模式', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
            ForEach(COLOR_MODES, (option: SettingChoice) => {
              SettingChoiceButton({
                label: option.label, selected: this.colorMode === option.value,
                onSelect: () => this.chooseColorMode(option.value)
              })
            }, (option: SettingChoice) => option.value)
            Text(tr('主题色', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
            ForEach([0, 2, 4, 6, 8, 10, 12], (offset: number) => {
              Row({ space: 10 }) {
                this.accentButton(ACCENTS[offset])
                this.accentButton(ACCENTS[offset + 1])
              }.width('100%')
            }, (offset: number) => offset.toString())

            Text(tr('底栏高度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 9 })
            Row({ space: 9 }) {
              ForEach(TAB_HEIGHTS, (height: number) => {
                Button(height.toString() + ' vp', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(44).layoutWeight(1).fontSize(14)
                  .fontWeight(this.tabHeight === height ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(this.tabHeight === height ? SURFACE : INK)
                  .backgroundColor(this.tabHeight === height ? this.accent : LIGHT)
                  .accessibilityText(height.toString() + ' vp' + (this.tabHeight === height ? tr('，已选中', this.uiLocale) : ''))
                  .onClick(() => this.chooseTabHeight(height))
              }, (height: number) => height.toString())
            }.width('100%')
            if (this.appearanceMessage) {
              Text(this.appearanceMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 560 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 14, bottom: 28 })
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }.title(tr('外观', this.uiLocale)).backgroundColor($r('app.color.page_surface'))
    }
  }

  @Builder
  settingsBadge(icon: Resource, color: ResourceColor) {
    Stack() {
      Image(icon).width(18).height(18).objectFit(ImageFit.Contain)
    }.width(31).height(31).backgroundColor(color).borderRadius(16).accessibilityLevel('no-hide-descendants')
  }

  @Builder
  mineSettingRow(title: string, detail: string, icon: Resource, color: ResourceColor, destination: string) {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 10 }) {
        this.settingsBadge(icon, color)
        Text(tr(title, this.uiLocale)).fontSize(15).fontColor(INK).layoutWeight(1).maxLines(1)
        Text(tr(detail, this.uiLocale)).fontSize(13).fontColor(MUTED).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '42%' })
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12).fontColor([$r('app.color.settings_chevron')])
      }.width('100%').padding({ left: 12, right: 14 })
    }.width('100%').height(49).padding(0).backgroundColor(Color.Transparent)
      .accessibilityText(tr(title, this.uiLocale)).onClick(() => this.appearanceRoutes.pushPathByName(destination, undefined))
  }

  @Builder
  mineSettings() {
    Column({ space: 8 }) {
      Text(tr('个性化', this.uiLocale)).fontSize(13).fontColor(MUTED).padding({ left: 12 })
      Column() {
        this.mineSettingRow(tr('外观', this.uiLocale), tr(COLOR_MODES.find(choice => choice.value === this.colorMode)?.label ?? '', this.uiLocale),
          $r('app.media.settings_appearance'), $r('app.color.settings_badge_appearance'), APPEARANCE_ROUTE)
        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 53, right: 14 })
        this.mineSettingRow(tr('语言与地区', this.uiLocale), '', $r('app.media.settings_languages'),
          $r('app.color.settings_badge_language'), LOCALE_ROUTE)
      }.width('100%').borderRadius(18).clip(true).backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      Text(tr('播放', this.uiLocale)).fontSize(13).fontColor(MUTED).padding({ left: 12, top: 5 })
      Column() {
        this.mineSettingRow(tr('播放设置', this.uiLocale), tr(QUALITY_CHOICES.find(choice => choice.value === this.quality)?.label ?? '', this.uiLocale),
          $r('app.media.settings_playback'), $r('app.color.settings_badge_playback'), PLAYBACK_ROUTE)
      }.width('100%').borderRadius(18).clip(true).backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      if (this.appVersion) {
        Text(tr('应用信息', this.uiLocale)).fontSize(13).fontColor(MUTED).padding({ left: 12, top: 5 })
        Row({ space: 10 }) {
          this.settingsBadge($r('app.media.settings_information'), $r('app.color.settings_badge_information'))
          Text(tr('应用版本', this.uiLocale)).fontSize(15).fontColor(INK).layoutWeight(1)
          Text(this.appVersion).fontSize(13).fontColor(MUTED)
        }.width('100%').height(49).padding({ left: 12, right: 14 })
          .borderRadius(18).backgroundColor($r('app.color.settings_group_surface'))
          .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  accentButton(color: Accent) {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 8 }) {
        Row().width(23).height(23).borderRadius(12).backgroundColor(color.value)
        Text(tr(color.label, this.uiLocale)).fontColor(INK).fontSize(14).maxLines(1).layoutWeight(1)
        if (this.accent === color.value) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([color.value])
        }
      }.width('100%').padding({ left: 11, right: 12 })
    }.height(44).layoutWeight(1).backgroundColor(LIGHT)
      .border({ width: 1, color: this.accent === color.value ? color.value : Color.Transparent })
      .accessibilityText(tr(color.label, this.uiLocale) + (this.accent === color.value ? tr('，已选中', this.uiLocale) : ''))
      .onClick(() => this.chooseAccent(color.value))
  }

  @Builder
  filters() {
    if (this.chips.length > 0) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(this.chips, (chip: FeedChip) => {
            Button(chip.label, { type: ButtonType.Capsule }).height(34).fontSize(14)
              .fontWeight(FontWeight.Medium).padding({ left: 13, right: 13 })
              .fontColor(this.selectedChip === chip.label ? SURFACE : INK)
              .backgroundColor(this.selectedChip === chip.label ? this.accent : LIGHT)
              .onClick(() => this.pickChip(chip.label))
          }, (chip: FeedChip) => chip.label)
        }.padding({ left: 14, right: 14 })
      }.width('100%').height(46).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    } else if (this.publicFallback) {
      Text(tr('YouTube 官方频道', this.uiLocale)).fontSize(13).fontColor(MUTED).width('100%')
        .padding({ left: 16, right: 16, bottom: 10 })
    }
  }

  @Builder
  homeRetryButton() {
    Button(tr('重试', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
      .width(76).height(40).fontColor(this.accent)
      .backgroundColor(LIGHT).border({ width: 0.7, color: $r('app.color.glass_outline') })
      .onClick(() => this.refreshNativeHome())
  }

  private minimumHomeColumns(): number {
    return this.viewportHeight > 0 && this.viewportWidth > this.viewportHeight ? 3 : 2;
  }

  private homeColumnCount(): number {
    if (TELEVISION) {
      return this.tvHomeColumns;
    }
    const stride = this.preferredHomeCardWidth + HOME_GRID_GAP;
    const gridWidth = this.contentViewportWidth() - 2 * HOME_GRID_INSET;
    return Math.max(this.minimumHomeColumns(), Math.ceil((gridWidth + HOME_GRID_GAP) / stride));
  }

  private resizeHomeCards(): void {
    if (this.homePinchScale > 0.88 && this.homePinchScale < 1.12) {
      return;
    }
    const columns = this.homeColumnCount() + (this.homePinchScale >= 1.12 ? -1 : 1);
    if (TELEVISION) {
      this.tvHomeColumns = Math.max(3, Math.min(6, columns));
      return;
    }
    const cardWidth = (this.contentViewportWidth() - 2 * HOME_GRID_INSET - (columns - 1) * HOME_GRID_GAP) / columns;
    if (columns >= this.minimumHomeColumns() && cardWidth >= MIN_HOME_CARD_WIDTH && cardWidth <= MAX_HOME_CARD_WIDTH) {
      this.preferredHomeCardWidth = Math.ceil(cardWidth);
    }
  }

  private openHomeGridCard(card: HomeCard): void {
    if (Date.now() - this.homeLastPinchAt > 200) {
      this.openHomeCard(card);
    }
  }

  private focusTvHomeCard(): void {
    if (!TELEVISION) {
      return;
    }
    setTimeout(() => {
      if (this.activeTab === 0 && !this.watchParams) {
        try {
          const focus = this.getUIContext().getFocusController();
          focus.activate(true);
          focus.requestFocus(TV_HOME_FIRST_CARD);
        } catch (error) {
          hilog.warn(0x0, 'Qtube', 'Could not focus the first TV card: %{public}s', String(error));
        }
      }
    }, 0);
  }

  @Builder
  homeFeed() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.homeBooted) {
        ForEach([this.homeWebRevision], (revision: number) => {
          Web({ src: youtubeLocalizedUrl(YOUTUBE_HOME + '/'), controller: this.homeWeb })
            .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
            .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
            .enableWebAVSession(false)
            .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
            .onControllerAttached(() => {
              if (revision === this.homeWebRevision) {
                this.homeReady = true;
                WebPowerCoordinator.markWebReady();
                this.homeWeb.setAudioMuted(true);
                if (this.inBackground || (!this.homeLoading && !this.homeRefreshing && !this.homePaging)) {
                  this.sleepHomeWeb(this.inBackground);
                } else {
                  this.wakeHomeWeb();
                }
              }
            })
            .onPageBegin(() => {
              if (revision === this.homeWebRevision) this.homeDocumentReady = false;
            })
            .onPageEnd(() => {
              if (revision === this.homeWebRevision) this.homeDocumentReady = true;
            })
            .onRenderExited(() => {
              if (revision === this.homeWebRevision) {
                this.homeReady = false;
                this.homeDocumentReady = false;
                this.finishHome(this.homeCards.length ? tr('暂时无法刷新，已保留本地内容。', this.uiLocale) : tr('暂时无法加载首页。', this.uiLocale));
              }
            })
            .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
            .accessibilityLevel('no-hide-descendants')
        }, (revision: number) => revision.toString())
      }
      Column() {
        if (this.homeNotice && this.homeCards.length > 0) {
          Row({ space: 8 }) {
            Text(this.homeNotice).fontSize(12).fontColor(MUTED).layoutWeight(1)
            this.homeRetryButton()
          }.width('100%').padding({ left: 14, right: 14, bottom: 5 })
        }
        if (this.homeCards.length > 0) {
          Refresh({ refreshing: $$this.homeRefreshing }) {
            Grid(this.homeScroller) {
              ForEach(this.homeCards, (card: HomeCard, index: number) => {
                GridItem() {
                  qtubeVideoCard(card, () => this.openHomeGridCard(card), 16 / 9, this.uiLocale, TELEVISION && index === 0)
                }.align(Alignment.Top)
              }, (card: HomeCard) => card.id + card.title + card.author + card.stats + card.image + card.duration)
            }.columnsTemplate('1fr '.repeat(this.homeColumnCount()).trim()).columnsGap(HOME_GRID_GAP).rowsGap(19)
              .width('100%').height('100%')
              .onAppear(() => this.focusTvHomeCard())
              .padding({ left: HOME_GRID_INSET, right: HOME_GRID_INSET, bottom: this.feedBottomReserve(16) })
              .scrollBar(BarState.Off).onReachEnd(() => this.moreHome())
              .onTouch(event => {
                if (event.touches.length > 1) {
                  this.homeLastPinchAt = Date.now();
                }
              })
              .priorityGesture(PinchGesture({ fingers: 2, distance: 6 })
                .onActionStart((event: GestureEvent) => {
                  this.homeLastPinchAt = Date.now();
                  this.homePinchScale = event.scale;
                })
                .onActionUpdate((event: GestureEvent) => { this.homePinchScale = event.scale; })
                .onActionEnd(() => {
                  this.homeLastPinchAt = Date.now();
                  this.resizeHomeCards();
                }))
          }.width('100%').layoutWeight(1).onRefreshing(() => this.refreshNativeHome())
        } else {
          Column({ space: 13 }) {
            if (this.homeLoading || this.homeRefreshing) {
              if (!this.inBackground && this.activeTab === 0 && (!this.watchParams || this.watchMinimized || this.watchSystemPip)) {
                LoadingProgress().width(27).height(27).color(this.accent)
              }
              Text(tr('正在加载首页', this.uiLocale)).fontSize(14).fontColor(MUTED)
            } else {
              Text(this.homeNotice || tr('暂无视频', this.uiLocale)).fontSize(15).fontColor(INK)
              this.homeRetryButton()
            }
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        }
      }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
      if (this.homePaging || this.retryMore) {
        Column() {
          Blank()
          if (this.homePaging) {
            if (!this.inBackground && this.activeTab === 0) {
              LoadingProgress().width(23).height(23).color(this.accent)
            }
          } else {
            Button(tr('继续加载', this.uiLocale)).height(34).fontColor(this.accent).backgroundColor(LIGHT)
              .onClick(() => this.moreHome())
          }
        }.width('100%').height('100%').padding({ bottom: this.feedBottomReserve(12) })
          .hitTestBehavior(HitTestMode.Transparent)
      }
    }.width('100%').height('100%')
  }

  private tabStyle(icon: Resource, selectedIcon: Resource, label: string, height: number, accent: string): BottomTabBarStyle {
    const iconSize = height === 48 ? 19 : height === 64 ? 24 : 22;
    const symbols: TabBarSymbol = {
      normal: new SymbolGlyphModifier(icon).fontSize(iconSize).fontWeight(FontWeight.Medium).fontColor([INK]),
      selected: new SymbolGlyphModifier(selectedIcon).fontSize(iconSize).fontWeight(FontWeight.Medium).fontColor([accent])
    };
    return BottomTabBarStyle.of(symbols, label).labelStyle({
      font: { size: height === 48 ? 10 : 11, weight: FontWeight.Medium },
      selectedColor: accent,
      unselectedColor: INK
    });
  }

  @Builder
  sideRailItem(index: number, icon: Resource, selectedIcon: Resource, label: string) {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Column({ space: 5 }) {
        SymbolGlyph(this.activeTab === index ? selectedIcon : icon)
          .fontSize(22).fontWeight(FontWeight.Medium)
          .fontColor([this.activeTab === index ? this.accent : INK])
        Text(label).fontSize(11).fontWeight(this.activeTab === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.activeTab === index ? this.accent : INK).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').height('100%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
    }.width(76).height(this.compactLandscape() ? 50 : 60).padding(0).borderRadius(14)
      .backgroundColor(this.activeTab === index ? LIGHT : Color.Transparent)
      .accessibilityText(label).accessibilitySelected(this.activeTab === index)
      .onClick(() => {
        this.homeTabTapped(index);
        if (this.activeTab !== index) {
          this.switchTab(index);
        }
      })
  }

  @Builder
  sideRail() {
    Column({ space: this.compactLandscape() ? 6 : 10 }) {
      Image($r('app.media.qtube_icon')).width(this.compactLandscape() ? 26 : 30).height(this.compactLandscape() ? 26 : 30)
        .objectFit(ImageFit.Contain)
        .borderRadius(7).margin({ top: this.compactLandscape() ? 8 : 12, bottom: this.compactLandscape() ? 4 : 8 })
        .accessibilityLevel('no')
      this.sideRailItem(0, $r('sys.symbol.square_grid_2x2'), $r('sys.symbol.square_fill_grid_2x2'), tr('首页', this.uiLocale))
      this.sideRailItem(1, $r('sys.symbol.play_round_triangle'), $r('sys.symbol.play_round_triangle_fill'), 'Shorts')
      this.sideRailItem(2, $r('sys.symbol.rectangle_on_rectangle'), $r('sys.symbol.rectangle_on_rectangle_fill'), tr('订阅', this.uiLocale))
      this.sideRailItem(3, $r('sys.symbol.person'), $r('sys.symbol.person_fill'), tr('我的', this.uiLocale))
      Blank()
    }.width(SIDE_RAIL_WIDTH).height('100%')
      .padding({ left: 8, right: 8, bottom: (this.compactLandscape() ? 10 : 24) + this.feedTabInset() })
      .backgroundColor($r('app.color.page_surface'))
      .border({ width: { right: 0.5 }, color: $r('app.color.page_rule') })
      .alignItems(HorizontalAlign.Center)
  }

  @Builder
  mainBody(showBottomTabs: boolean) {
    Column() {
      this.header()
      if (this.activeTab === 0) {
        this.filters()
      }
      Stack({ alignContent: Alignment.Bottom }) {
        Stack() {
          this.homeFeed()
        }.width('100%').height('100%').visibility(this.activeTab === 0 ? Visibility.Visible : Visibility.Hidden)
        if (this.activeTab === 2 || this.activeTab === 3) {
          ForEach([this.activeTab.toString() + ':' + this.loginRevision.toString() + ':' + youtubeLocaleParams()],
            (_route: string) => {
              NativeBrowsePage({
                path: this.activeTab === 2 ? '/feed/subscriptions' : '/feed/you',
                section: this.activeTab === 2 ? 'subscriptions' : 'mine',
                viewportWidth: this.contentViewportWidth(),
                bottomPadding: this.feedBottomReserve(20),
                onVideo: card => this.openHomeCard(card),
                onBrowse: (path, title) => this.openBrowse(path, title),
                onSignIn: () => this.openNativeSignIn(),
                onDownloads: () => this.appearanceRoutes.pushPathByName(DOWNLOADS_ROUTE, undefined),
                onProfile: (profile?: BrowseSnapshot) => {
                  this.profileDetails = profile;
                  this.appearanceRoutes.pushPathByName(PROFILE_ROUTE, undefined);
                },
                mineSettings: () => { this.mineSettings(); }
              })
            }, (route: string) => route)
        }
        if (this.activeTab === 1) {
          this.shortsList()
        }
        if (showBottomTabs) {
          Tabs({ barPosition: BarPosition.End, controller: this.tabs, index: this.activeTab }) {
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.square_grid_2x2'), $r('sys.symbol.square_fill_grid_2x2'),
              tr('首页', this.uiLocale), this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.play_round_triangle'), $r('sys.symbol.play_round_triangle_fill'),
              'Shorts', this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.rectangle_on_rectangle'), $r('sys.symbol.rectangle_on_rectangle_fill'),
              tr('订阅', this.uiLocale), this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.person'), $r('sys.symbol.person_fill'),
              tr('我的', this.uiLocale), this.tabHeight, this.accent))
          }.width('100%').height(this.tabHeight + TAB_BOTTOM_MARGIN).barHeight(this.tabHeight)
            .barOverlap(true).attributeModifier({
              applyNormalAttribute: (instance: TabsAttribute): void => {
                if (HAS_SYSTEM_GLASS) {
                  instance.barFloatingStyle(this.floatingTab);
                } else {
                  instance.barBackgroundColor($r('app.color.page_surface'));
                }
              }
            }).scrollable(false)
            .margin({ bottom: this.feedTabInset() })
            .onTabBarClick(index => this.homeTabTapped(index))
            .onChange(index => this.switchTab(index))
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').layoutWeight(1).backgroundColor($r('app.color.page_surface'))
  }

  @Builder
  mainPage() {
    Row() {
      if (this.usesSideRail()) {
        this.sideRail()
      }
      this.mainBody(!this.usesSideRail())
    }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
      .visibility(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? Visibility.Hidden : Visibility.Visible)
      .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
  }

  @Builder
  contentLayer() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.activeTab === 1) {
        Web({ src: '', controller: this.shortsRefreshWeb })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
          .onControllerAttached(() => {
            this.shortsListAttached = true;
            WebPowerCoordinator.markWebReady();
            this.shortsRefreshWeb.setAudioMuted(true);
            if (!this.inBackground && this.shortsCards.length < SHORTS_INITIAL_COUNT) {
              this.loadShortsList();
            } else {
              WebPowerCoordinator.sleepController(this.shortsRefreshWeb, 'shorts-list', true);
            }
          })
          .onDisAppear(() => {
            if (this.shortsListAttached) {
              WebPowerCoordinator.disposeController(this.shortsRefreshWeb, 'shorts-list');
            } else {
              WebPowerCoordinator.release('shorts-list');
            }
            this.shortsListAttached = false;
          })
          .width('100%').height('100%').opacity(0)
          .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no-hide-descendants')
      }
      if (this.watchParams?.shorts) {
        Web({ src: '', controller: this.shortsWeb })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
          .onControllerAttached(() => {
            this.shortsAttached = true;
            WebPowerCoordinator.markWebReady();
            this.shortsWeb.setAudioMuted(true);
            if (this.watchParams?.shorts && !this.inBackground) {
              this.loadShorts();
            } else {
              WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', true);
            }
          })
          .onDisAppear(() => {
            if (this.shortsAttached) {
              WebPowerCoordinator.disposeController(this.shortsWeb, 'shorts-feed');
            } else {
              WebPowerCoordinator.release('shorts-feed');
            }
            this.shortsAttached = false;
          })
          .width('100%').height('100%').opacity(0)
          .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no-hide-descendants')
      }
      Navigation(this.appearanceRoutes) {
        this.mainPage()
      }.width('100%').height('100%').mode(NavigationMode.Stack).hideTitleBar(true)
        .navDestination(this.appearanceDestination)
        .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')

      ForEach(this.playerItems(), (params: WatchParams) => {
        WatchPage({
          initialVideo: params,
          shortsCounts: this.shortsCounts,
          minimized: this.$watchMinimized,
          systemPip: this.$watchSystemPip,
          navigationInset: this.extendsLandscapeVideoBottom() ? this.feedBottomInset : 0,
          standby: !this.isActiveWatch(params),
          shortResume: this.shortPositions.get(params.id) ?? 0,
          onShortProgress: (id: string, seconds: number) => { this.shortPositions.set(id, seconds); },
          onVideoAspect: (ratio: number) => {
            if (this.isActiveWatch(params)) {
              this.watchAspect = ratio;
              this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
              this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
            }
          },
          onPlaybackReady: (id: string) => this.watchPlaybackReady(id),
          navigation: this.watchNavigation,
          onClose: () => this.closeWatch(),
          onOpenRelated: (related: WatchParams, keepPip: boolean) => this.presentWatch(related, false, keepPip, true),
          onNextShort: () => this.nextShort(),
          hasPreviousVideo: params.shorts ? this.shortsIndex > 0 : this.watchHistoryIndex > 0,
          hasQueuedVideo: !params.shorts && this.watchHistoryIndex + 1 < this.watchHistory.length,
          onPreviousVideo: () => this.moveWatch(-1),
          onQueuedVideo: () => this.moveWatch(1),
          onShortDragStart: () => this.beginShortDrag(params.id),
          onShortDragMove: (offset: number) => this.moveShortDrag(offset),
          onShortDragEnd: (offset: number, velocity: number) => this.finishShortDrag(offset, velocity),
          onShortDragCancel: () => this.resetShortDrag(),
          onMiniDragStart: (globalX: number, globalY: number) => this.beginMiniDrag(globalX, globalY),
          onMiniDragMove: (globalX: number, globalY: number, offsetX: number, offsetY: number) =>
            this.moveMiniDrag(globalX, globalY, offsetX, offsetY),
          onMiniDragEnd: () => this.endMiniDrag(),
          onOpenChannel: (path: string, title: string) => this.openBrowse(path, title)
        }).width(this.watchMinimized ? this.miniPlayerWidth() : '100%')
          .height(this.watchMinimized ? this.miniPlayerHeight() : '100%')
          .translate({ x: this.watchTranslateX(params), y: this.watchTranslateY(params) })
          .borderRadius(this.watchMinimized ? 12 : 0)
          .clip(this.watchMinimized)
          .shadow(this.watchMinimized ? { radius: 16, color: '#55000000', offsetY: 4 } : { radius: 0, color: Color.Transparent })
          .zIndex(this.watchSystemPip || !this.watchParams ? -1 : (this.isActiveWatch(params) ? 1 : 2))
          .hitTestBehavior(this.isActiveWatch(params) && !this.shortsSliding ? HitTestMode.Default : HitTestMode.None)
          .accessibilityLevel(this.watchSystemPip || !this.isActiveWatch(params) ? 'no-hide-descendants' : 'auto')
          .margin({ bottom: this.watchMinimized ? this.miniDefaultBottomMargin() : 0, right: this.watchMinimized ? MINI_PLAYER_MARGIN : 0 })
      }, (params: WatchParams) => this.isActiveWatch(params) ? this.watchSurfaceKey : this.videoKey(params))
    }.width('100%').height(LayoutPolicy.matchParent).clip(true)
      .ignoreLayoutSafeArea(this.extendsFeedBottom() || this.extendsLandscapeVideoBottom() ? [LayoutSafeAreaType.SYSTEM] : [],
        this.extendsFeedBottom() || this.extendsLandscapeVideoBottom() ? [LayoutSafeAreaEdge.BOTTOM] : [])
      .onSizeChange((_oldSize, size) => {
        this.viewportWidth = Number(size.width);
        this.viewportHeight = Number(size.height);
        this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
        this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
      })
  }

  build() {
    Stack() {
      Stack() {}
        .width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None)
      this.contentLayer()
    }.width('100%').height('100%')
  }
}
