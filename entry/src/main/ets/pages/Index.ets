import { HomeCardDataSource, TV_HOME_FIRST_CARD, VideoCardView } from '../components/VideoCard';
import { HAS_SYSTEM_GLASS } from '../components/SystemGlass';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';
import { ContinueWatchPayload, shouldUseSideRail } from '../player/DisplayLayoutPolicy';
import { WindowDisplayAdapter } from '../player/WindowDisplayAdapter';
import { webview } from '@kit.ArkWeb';
import { SymbolGlyphModifier, uiMaterial, window } from '@kit.ArkUI';
import { AbilityConstant, bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit';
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
import { APP_ICON_GROUPS, AppIconGroupMeta, AppIconOption, appIconDisplayName,
  appIconResource, applyAppIconSelection, DEFAULT_APP_ICON_ID, findAppIconById,
  getAppIconRows, normalizeAppIconId, syncSavedAppIconOnLaunch } from '../theme/AppIconCatalog';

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
const IS_PC_DEVICE: boolean = ((deviceInfo.deviceType || '').toLowerCase() === '2in1' ||
  (deviceInfo.deviceType || '').toLowerCase() === 'pc');
const PC_TITLE_BAR_HEIGHT = 56;
const PC_WINDOW_CONTROLS_AVOID_RIGHT = 152;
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
const APP_ICON_ROUTE = 'app-icon';
const LOCALE_ROUTE = 'locale';
const PLAYBACK_ROUTE = 'playback';
const BROWSE_PREFIX = 'browse:';
const LOGIN_ROUTE = 'youtube-login';
const HOME_GRID_INSET = 14;
const HOME_GRID_GAP = 10;
const TELEVISION = deviceInfo.deviceType === 'tv';
const HIDE_BIG_SCREEN_TOGGLE = deviceInfo.deviceType === 'tv' || deviceInfo.deviceType === '2in1' || deviceInfo.deviceType === 'car';
const MAX_WATCH_HISTORY = 50;
const MAX_SHORT_TRACKING = 500;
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

@Component
struct MineSettingRow {
  @Prop titleKey: string = '';
  @Prop detailKey: string = '';
  @Prop detailText: string = '';
  @Prop icon: Resource;
  @Prop badgeColor: ResourceColor = Color.Transparent;
  @Prop fullBleedIcon: boolean = false;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 10 }) {
        Stack() {
          if (this.fullBleedIcon) {
            Image(this.icon).width(31).height(31).objectFit(ImageFit.Cover).borderRadius(8).clip(true)
              .draggable(false)
          } else {
            Image(this.icon).width(18).height(18).objectFit(ImageFit.Contain)
          }
        }.width(31).height(31).backgroundColor(this.fullBleedIcon ? Color.Transparent : this.badgeColor)
          .borderRadius(this.fullBleedIcon ? 8 : 16).accessibilityLevel('no-hide-descendants')
        Text(tr(this.titleKey, this.locale)).fontSize(15).fontColor(INK).layoutWeight(1).maxLines(1)
        if (this.detailText || this.detailKey) {
          Text(this.detailText || tr(this.detailKey, this.locale)).fontSize(13).fontColor(MUTED).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '42%' })
        }
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12).fontColor([$r('app.color.settings_chevron')])
      }.width('100%').padding({ left: 12, right: 14 })
    }.width('100%').height(49).padding(0).backgroundColor(Color.Transparent)
      .accessibilityText(tr(this.titleKey, this.locale)).onClick(() => this.onPress())
  }
}

@Component
struct SideRailItem {
  @Prop index: number = 0;
  @Prop activeTab: number = 0;
  @Prop compact: boolean = false;
  @Prop icon: Resource;
  @Prop selectedIcon: Resource;
  @Prop labelKey: string = '';
  @Prop localizeLabel: boolean = true;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') accent: string = ACCENTS[0].value;
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Column({ space: 5 }) {
        SymbolGlyph(this.activeTab === this.index ? this.selectedIcon : this.icon)
          .fontSize(22).fontWeight(FontWeight.Medium)
          .fontColor([this.activeTab === this.index ? this.accent : INK])
        Text(this.localizeLabel ? tr(this.labelKey, this.locale) : this.labelKey)
          .fontSize(11).fontWeight(this.activeTab === this.index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.activeTab === this.index ? this.accent : INK).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').height('100%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
    }.width(76).height(this.compact ? 50 : 60).padding(0).borderRadius(14)
      .backgroundColor(this.activeTab === this.index ? LIGHT : Color.Transparent)
      .accessibilityText(this.localizeLabel ? tr(this.labelKey, this.locale) : this.labelKey)
      .accessibilitySelected(this.activeTab === this.index)
      .onClick(() => this.onPress())
  }
}

class TabsBarModifier implements AttributeModifier<TabsAttribute> {
  private floatingTab: FloatingTabBarStyle;

  constructor(floatingTab: FloatingTabBarStyle) {
    this.floatingTab = floatingTab;
  }

  applyNormalAttribute(instance: TabsAttribute): void {
    if (HAS_SYSTEM_GLASS) {
      instance.barFloatingStyle(this.floatingTab);
    } else {
      instance.barBackgroundColor($r('app.color.page_surface'));
    }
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
  @State appIconId: string = DEFAULT_APP_ICON_ID;
  @State appIconNoticeKey: string = '';
  private appIconApplySeq: number = 0;
  private appIconSaveQueue: Promise<void> = Promise.resolve();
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
  @StorageLink('qtubeHardwareDecode') hardwareDecode: boolean = false;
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
  @State feedCutoutLeft: number = 0;
  @State feedCutoutRight: number = 0;
  @State publicFallback: boolean = false;
  @State homeCards: HomeCard[] = [];
  private homeDataSource: HomeCardDataSource = new HomeCardDataSource();
  private shortsDataSource: HomeCardDataSource = new HomeCardDataSource();
  @State homeBooted: boolean = false;
  @State homeWebRevision: number = 0;
  @State homeLoading: boolean = true;
  @State homeRefreshing: boolean = false;
  @State homeNotice: string = '';
  @State homePaging: boolean = false;
  @State retryMore: boolean = false;
  @State watchParams: WatchParams | undefined = undefined;
  @State watchSurfaceKey: string = '';
  private watchSurfaceSeq: number = 0;
  private shortsSessionSeq: number = 0;
  @State navDepth: number = 0;
  @State shortsWebRevision: number = 0;
  @State shortsRefreshWebRevision: number = 0;
  @State loginWebRevision: number = 0;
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
  private downloadsDirty: boolean = false;
  @State profileDetails: BrowseSnapshot | undefined = undefined;
  @State appVersion: string = '';
  private browseTitles: Map<string, string> = new Map();
  private loginWeb: webview.WebviewController = new webview.WebviewController();
  private loginVisible: boolean = false;
  private loginAttached: boolean = false;
  private signingInFinish: boolean = false;
  private preconnectedWeb: boolean = false;
  private pendingNextShort: boolean = false;
  private pendingShortsListRefresh: boolean = false;
  private shortsSlideTimer: number = -1;
  private tvFocusTimer: number = -1;
  private appearancePromise?: Promise<preferences.Preferences>;

  private watchNavigation: WatchNavigation = new WatchNavigation();

  private homeWeb: webview.WebviewController = new webview.WebviewController();
  private homeCache?: HomeCache;
  private thumbnails?: HomeThumbnails;
  private homeGeneration: number = 0;
  private homeKey: string = HOME_DEFAULT;
  private homeReady: boolean = false;
  private homeDocumentReady: boolean = false;
  private homeFetching: boolean = false;
  private requestedChip: string = '';
  private chipAppliedAt: number = 0;
  private homeFallback: boolean = false;
  private homeSourceKey: string = '';
  private exhaustedHome: boolean = false;
  private shortsWeb: webview.WebviewController = new webview.WebviewController();
  private shortsSourceReady: boolean = false;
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
    interactive: false
  }) : undefined;
  private floatingTab: FloatingTabBarStyle = {
    barWidth: { smallBarWidth: FLOATING_TAB_WIDTH, mediumBarWidth: FLOATING_TAB_WIDTH, largeBarWidth: FLOATING_TAB_WIDTH },
    barSideMargin: 10,
    barBottomMargin: TAB_BOTTOM_MARGIN,
    maskColor: Color.Transparent,
    maskHeight: 0,
    systemMaterial: this.tabMaterial
  };
  private readonly tabBarModifier: TabsBarModifier = new TabsBarModifier(this.floatingTab);

  aboutToAppear(): void {
    this.loadAppearance().finally(() => {
      this.loadCachedHome();
      this.consumePendingContinue();
    });
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).then(info => {
      this.appVersion = info.versionName;
    }).catch(() => {});
    const context = this.getUIContext().getHostContext();
    if (context) {
      initializeUiLanguage(context as common.UIAbilityContext).catch(() => {});
      window.getLastWindow(context).then(mainWindow => {
        this.mainWindow = mainWindow;
        this.updateFeedBottomInset();
      }).catch(() => {});
    }
  }

  aboutToDisappear(): void {
    this.homeGeneration++;
    this.shortsGeneration++;
    this.shortsRefreshGeneration++;
    this.stopChipTimer();
    this.clearShortsSlideTimer();
    if (this.tvFocusTimer >= 0) {
      clearTimeout(this.tvFocusTimer);
      this.tvFocusTimer = -1;
    }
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

  private clearShortsSlideTimer(): void {
    if (this.shortsSlideTimer >= 0) {
      clearTimeout(this.shortsSlideTimer);
      this.shortsSlideTimer = -1;
    }
  }

  private preconnectWebOnce(): void {
    if (this.preconnectedWeb) {
      return;
    }
    this.preconnectedWeb = true;
    try {
      webview.WebviewController.prepareForPageLoad('https://www.youtube.com/', true, 2);
      webview.WebviewController.prepareForPageLoad('https://www.youtube.com/iframe_api', true, 1);
    } catch (_) {
      // ArkWeb engine preconnect is best-effort.
    }
  }

  private syncContinueAvailability(active: boolean): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    context.setMissionContinueState(active ? AbilityConstant.ContinueState.ACTIVE :
      AbilityConstant.ContinueState.INACTIVE).catch(() => {});
  }

  private onBackgroundStateChanged(): void {
    if (this.inBackground) {
      this.stopChipTimer();
      this.clearShortsSlideTimer();
      this.shortsSlideGeneration++;
      this.shortsSliding = false;
      this.shortsDragging = false;
      this.shortsDragOffset = 0;
      this.pendingShortAutoplay = false;
      if (this.homeLoading || this.homeRefreshing || this.homePaging || this.homeFetching) {
        this.homeGeneration++;
        this.homeLoading = false;
        this.homeRefreshing = false;
        this.homePaging = false;
        this.homeFetching = false;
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
      if (this.loginVisible) {
        if (this.loginAttached) {
          WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
        } else {
          this.loginWeb = new webview.WebviewController();
          this.loginWebRevision++;
        }
      }
      if ((!this.homeCards.length || (!this.homeSourceKey && AppStorage.get<boolean>('videoLinkCacheOnly') !== true)) &&
        !this.homeLoading && !this.homeFetching && !this.homeRefreshing && this.activeTab === 0 && !this.watchParams) {
        this.refreshNativeHome();
      }
      if (this.watchParams?.shorts) {
        this.queueShortWarmup();
        if (!this.shortsAttached) {
          this.shortsWeb = new webview.WebviewController();
          this.shortsWebRevision++;
        } else if (!this.shortsSourceReady) {
          this.loadShorts();
        } else if (this.unplayedShortCount() < 3) {
          this.prefetchShorts(++this.shortsGeneration);
        }
      } else if (this.activeTab === 1 && !this.shortsListLoading) {
        if (!this.shortsListAttached) {
          this.shortsRefreshWeb = new webview.WebviewController();
          this.shortsRefreshWebRevision++;
        } else if (this.shortsCards.length < SHORTS_INITIAL_COUNT) {
          this.loadShortsList();
        }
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
      startPosition: typeof payload.startPosition === 'number' && Number.isFinite(payload.startPosition) &&
        payload.startPosition >= 0 ? payload.startPosition : 0
    };
    if (params.shorts) {
      this.closeWatch(false);
      this.shortsHistory = [params];
      this.queuedShorts = new Set([params.id]);
      if (!this.shortsProgress) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (context) {
          this.shortsProgress = new PlaybackProgress(context);
        }
      }
      this.showShort(params, 0, false);
      if (this.shortsAttached) {
        this.loadShorts();
      }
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
    return Math.max(0, this.viewportWidth - (this.usesSideRail() ? (SIDE_RAIL_WIDTH + this.feedCutoutLeft) : 0));
  }

  private feedBottomReserve(extra: number = 16): number {
    return this.usesSideRail() ? (extra + this.feedTabInset()) : (this.tabHeight + extra + this.feedTabInset());
  }

  private updateFeedBottomInset(): void {
    if (!this.mainWindow) {
      return;
    }
    const systemArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const system = systemArea.bottomRect.height;
    const gesture = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
    const cutout = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
    this.feedBottomInset = this.getUIContext().px2vp(Math.max(system, gesture));
    this.feedCutoutLeft = this.getUIContext().px2vp(cutout.leftRect.width);
    this.feedCutoutRight = this.getUIContext().px2vp(cutout.rightRect.width);
    AppStorage.setOrCreate('statusBarInset', IS_PC_DEVICE ? 0 : this.getUIContext().px2vp(systemArea.topRect.height));
  }

  private contentIgnoreSafeAreaEdges(): LayoutSafeAreaEdge[] {
    const edges: LayoutSafeAreaEdge[] = [];
    if (IS_PC_DEVICE) {
      edges.push(LayoutSafeAreaEdge.TOP);
    }
    if (this.extendsFeedBottom() || this.extendsLandscapeVideoBottom()) {
      edges.push(LayoutSafeAreaEdge.BOTTOM);
    }
    return edges;
  }

  private extendsFeedBottom(): boolean {
    return this.navDepth === 0 && (!this.watchParams || this.watchMinimized || this.watchSystemPip);
  }

  private extendsLandscapeVideoBottom(): boolean {
    return !!this.watchParams && !this.watchParams.shorts && !this.watchMinimized && !this.watchSystemPip &&
      this.viewportWidth >= 600 && this.viewportHeight > 0 && this.viewportWidth > this.viewportHeight;
  }

  private feedTabInset(): number {
    return this.extendsFeedBottom() ? this.feedBottomInset : 0;
  }

  private ensureAppearance(): Promise<preferences.Preferences> {
    if (!this.appearancePromise) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.appearancePromise = preferences.getPreferences(context, { name: 'appearance' }).then(store => {
        this.appearance = store;
        return store;
      }).catch((err: Error) => {
        this.appearancePromise = undefined;
        throw err;
      });
    }
    return this.appearancePromise;
  }

  private async loadAppearance(): Promise<void> {
    try {
      const store = await this.ensureAppearance();
      const mode = await store.get('colorMode', 'system');
      if (typeof mode === 'string' && COLOR_MODES.some(choice => choice.value === mode) && mode !== 'system') {
        this.applyColorMode(mode);
      } else {
        AppStorage.setOrCreate('qtubeColorMode', 'system');
      }
      const language = await store.get('contentLanguage', '');
      const region = await store.get('contentRegion', '');
      const quality = await store.get('quality', DEFAULT_QUALITY);
      const resume = await store.get('resumeEnabled', true);
      const hardwareDecodeAllowed = deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
      const hardwareDecode = await store.get('hardwareDecodeV2', false);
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
      this.hardwareDecode = hardwareDecodeAllowed && hardwareDecode === true;
      const stored = await store.get('accent', ACCENTS[0].value);
      if (typeof stored === 'string') {
        const current = LEGACY_ACCENTS.get(stored) ?? stored;
        if (ACCENTS.some(option => option.value === current)) {
          this.accent = current;
        }
      }
      const height = await store.get('tabHeight', DEFAULT_TAB_HEIGHT);
      if (typeof height === 'number' && TAB_HEIGHTS.includes(height)) {
        this.tabHeight = height;
      }
      const storedIcon = await store.get('appIcon', DEFAULT_APP_ICON_ID);
      if (this.appIconApplySeq === 0 && typeof storedIcon === 'string') {
        const normalizedIcon = normalizeAppIconId(storedIcon);
        this.appIconId = normalizedIcon;
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (context) {
          syncSavedAppIconOnLaunch(context, normalizedIcon, () => this.appIconApplySeq !== 0).catch(() => {});
        }
      }
    } catch (_) {
      // An unavailable preferences store leaves the default palette in place.
    }
  }

  private async storeSetting(key: string, value: string | boolean): Promise<void> {
    this.settingsMessage = '';
    try {
      const store = await this.ensureAppearance();
      await store.put(key, value);
      await store.flush();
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
    this.homeDataSource.replaceAll([]);
    this.chips = [];
    this.selectedChip = '';
    this.requestedChip = '';
    this.homeFallback = false;
    this.publicFallback = false;
    this.homeLoading = true;
    this.homeKey = HOME_DEFAULT;
    this.loadCachedHome();
    this.shortsRefreshGeneration++;
    this.shortsRefreshing = false;
    this.shortsListLoading = false;
    this.shortsListRefreshActive = false;
    this.shortsListSourceReady = false;
    this.shortsCards = [];
    this.syncShortsDataSource();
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
      const store = await this.ensureAppearance();
      await store.put('accent', color);
      await store.flush();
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
      AppStorage.setOrCreate('qtubeColorMode', choice);
    }
  }

  private async chooseColorMode(choice: string): Promise<void> {
    this.appearanceMessage = '';
    try {
      this.applyColorMode(choice);
      const store = await this.ensureAppearance();
      await store.put('colorMode', choice);
      await store.flush();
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
      const store = await this.ensureAppearance();
      await store.put('tabHeight', height);
      await store.flush();
    } catch (_) {
      this.appearanceMessage = tr('底栏高度本次有效，暂时无法保存', this.uiLocale);
    }
  }

  private async chooseAppIcon(iconId: string): Promise<void> {
    const safe = normalizeAppIconId(iconId);
    const seq = ++this.appIconApplySeq;
    this.appIconId = safe;
    this.appIconNoticeKey = '';
    const isStale = (): boolean => seq !== this.appIconApplySeq;
    let saveFailed = false;
    const saveOp = this.appIconSaveQueue.then(async () => {
      if (isStale()) {
        return;
      }
      try {
        const store = await this.ensureAppearance();
        if (isStale()) {
          return;
        }
        await store.put('appIcon', safe);
        if (isStale()) {
          return;
        }
        await store.flush();
      } catch (_) {
        saveFailed = true;
      }
    });
    this.appIconSaveQueue = saveOp.catch(() => {});
    await saveOp;
    if (isStale()) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      if (!isStale() && saveFailed) {
        this.appIconNoticeKey = '应用图标本次有效，暂时无法保存';
      }
      return;
    }
    const result = await applyAppIconSelection(context, safe, isStale);
    if (isStale()) {
      return;
    }
    if (saveFailed) {
      this.appIconNoticeKey = '应用图标本次有效，暂时无法保存';
    } else if (result.desktopUpdated) {
      this.appIconNoticeKey = '已更新桌面与应用内图标';
    } else if (result.missionUpdated) {
      this.appIconNoticeKey = '已更新应用内与任务栏图标（当前系统暂不支持桌面图标切换）';
    } else {
      this.appIconNoticeKey = '已更新应用内图标（当前系统暂不支持桌面图标切换）';
    }
  }

  private resetShortsRefreshWeb(): void {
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
    this.shortsRefreshWeb = new webview.WebviewController();
    this.shortsRefreshWebRevision++;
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
      this.resetShortsRefreshWeb();
    }
    if (index !== 0 && !this.homeLoading && !this.homeRefreshing && !this.homePaging && !this.homeFetching) {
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
    try {
      if (this.activeTab === 0 && this.homeCards.length > 0) {
        this.homeScroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
      } else if (this.activeTab === 1 && this.listShorts().length > 0) {
        this.shortsScroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
      }
    } catch (_) {
      // Scroller may not yet be attached to a Grid.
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
      this.shortsSourceReady = true;
      this.prefetchShorts(generation);
    } catch (_) {
      this.shortsSourceReady = false;
      this.shortsBusy = false;
      this.shortsError = true;
      WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false);
    }
  }

  private acceptsShortsFeed(current?: WatchParams, attempt: number = 0): boolean {
    if (!current) {
      return false;
    }
    if (this.shortsAnchor && current.id !== this.shortsAnchor) {
      if (attempt >= 6 && /^[A-Za-z0-9_-]{11}$/.test(current.id)) {
        hilog.warn(0, 'QtubeShorts', 'Shorts feed redirected away from anchor; accepting current Short');
        this.shortsAnchor = '';
        return true;
      }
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

  private nextShortForwardIndex(): number {
    if (this.shortsIndex >= 0 && this.shortsIndex + 1 < this.shortsHistory.length) {
      return this.shortsIndex + 1;
    }
    return this.nextUnplayedShortIndex();
  }

  private unplayedShortCount(): number {
    return this.shortsHistory.slice(this.shortsIndex + 1).filter(item => !this.playedShorts.has(item.id)).length;
  }

  private trimSetCap(set: Set<string>, limit: number): void {
    while (set.size > limit) {
      const oldest = set.values().next();
      if (oldest.done) {
        break;
      }
      set.delete(oldest.value);
    }
  }

  private trimMapCap<V>(map: Map<string, V>, limit: number): void {
    while (map.size > limit) {
      const oldest = map.keys().next();
      if (oldest.done) {
        break;
      }
      map.delete(oldest.value);
    }
  }

  private async unreadOfficialShorts(feed: WatchParams[]): Promise<WatchParams[]> {
    const ids = feed.map(item => item.id).filter(id =>
      !this.queuedShorts.has(id) && !this.checkedShorts.has(id) && !this.playedShorts.has(id));
    if (ids.length && this.shortsProgress) {
      try {
        const seen = await this.shortsProgress.watchedIds(ids);
        seen.forEach(id => this.playedShorts.add(id));
        ids.forEach(id => this.checkedShorts.add(id));
        this.trimSetCap(this.playedShorts, MAX_SHORT_TRACKING);
        this.trimSetCap(this.checkedShorts, MAX_SHORT_TRACKING);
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
        if (!this.shortsAttached && !this.inBackground) {
          this.pendingNextShort = true;
        }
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
          const feed = decodeShortsFeed(await WebPowerCoordinator.runJs(this.shortsWeb, READ_SHORTS_FEED, 3000));
          if (generation !== this.shortsGeneration) {
            return;
          }
          const current = feed[0];
          if (!this.acceptsShortsFeed(current, attempt)) {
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
            await WebPowerCoordinator.runJs(this.shortsWeb, ADVANCE_SHORTS_FEED, 3000);
          }
        } catch (_) {
          // ArkWeb briefly rejects scripts during navigation.
        }
      }
      if (generation === this.shortsGeneration) {
        this.shortsBusy = false;
        this.shortsError = true;
        if (!this.inBackground) {
          this.getUIContext().getPromptAction().showToast({ message: tr('暂时没有新的 Shorts，请稍后再试', this.uiLocale) });
        }
      }
    } finally {
      if (generation === this.shortsGeneration && this.shortsPrefetchGeneration !== generation) {
        if (this.shortsAttached) {
          WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false);
        } else {
          WebPowerCoordinator.release('shorts-feed');
        }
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
    const index = this.nextShortForwardIndex();
    const queued = this.shortsHistory[index];
    if (queued) {
      this.activateShort(queued, index);
      return true;
    }
    if (!this.shortsAttached) {
      this.pendingNextShort = true;
      return true;
    }
    if (!this.shortsSourceReady) {
      this.loadShorts();
    }
    this.shortsBusy = true;
    this.shortsError = false;
    this.readShorts(++this.shortsGeneration, this.watchParams.id);
    return true;
  }

  private beginShortDragByKey(slotKey: string): boolean {
    if (!this.isActiveSlot(slotKey) || !this.viewportHeight || this.shortsSliding || this.shortsBusy ||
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
    const index = direction > 0 ? this.nextShortForwardIndex() : this.shortsIndex - 1;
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
    const index = direction > 0 ? this.nextShortForwardIndex() : this.shortsIndex - 1;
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
    const finish = () => {
      if (generation !== this.shortsSlideGeneration) {
        return;
      }
      this.shortsSlideGeneration++;
      this.clearShortsSlideTimer();
      this.shortsSliding = false;
      this.shortsDragging = false;
      this.shortsDragOffset = 0;
      const advance = loadNext || this.pendingShortAutoplay;
      this.pendingShortAutoplay = false;
      if (advance) {
        this.nextShort();
      }
    };
    if (Math.abs(this.shortsDragOffset) < 1) {
      finish();
      return;
    }
    this.shortsSliding = true;
    this.clearShortsSlideTimer();
    this.shortsSlideTimer = setTimeout(finish, 340);
    this.getUIContext().animateTo({
      duration: 200, curve: Curve.EaseOut,
      onFinish: finish
    }, () => { this.shortsDragOffset = 0; });
  }

  private activateShort(item: WatchParams, index: number, prefetch: boolean = true): void {
    const current = this.watchParams;
    const direction = index < this.shortsIndex ? -1 : 1;
    if (current?.shorts && current.id !== item.id && this.viewportHeight && !this.watchMinimized &&
      !this.watchSystemPip && AppStorage.get<boolean>('qtubeInBackground') !== true) {
      const target = direction > 0 ? -this.viewportHeight : this.viewportHeight;
      if (Math.abs(this.shortsDragOffset - target) < 1) {
        this.showShort(item, index, prefetch);
        return;
      }
      this.shortsSliding = true;
      const needsLayout = this.stageAdjacentShort(item, direction);
      const generation = ++this.shortsSlideGeneration;
      const complete = () => {
        if (generation === this.shortsSlideGeneration) {
          this.shortsSlideGeneration++;
          this.clearShortsSlideTimer();
          this.showShort(item, index, prefetch);
        }
      };
      const settle = () => {
        if (generation !== this.shortsSlideGeneration) {
          return;
        }
        this.clearShortsSlideTimer();
        this.shortsSlideTimer = setTimeout(complete, 380);
        this.getUIContext().animateTo({
          duration: 235, curve: Curve.EaseOut,
          onFinish: complete
        }, () => { this.shortsDragOffset = target; });
      };
      if (needsLayout) {
        this.clearShortsSlideTimer();
        this.shortsSlideTimer = setTimeout(settle, 24);
      } else {
        settle();
      }
      return;
    }
    this.showShort(item, index, prefetch);
  }

  private shortSurfaceKey(params: WatchParams): string {
    return 'short:' + this.shortsSessionSeq.toString() + ':' + this.videoKey(params);
  }

  private showShort(item: WatchParams, index: number, prefetch: boolean): void {
    this.clearShortsSlideTimer();
    const current = this.watchParams?.shorts ? this.watchParams : undefined;
    const prevKey = this.watchSurfaceKey;
    const goingBack = index < this.shortsIndex;
    this.shortsIndex = index;
    const minimized = this.watchMinimized;
    this.shortsCounts = this.shortMetrics.get(item.id);
    this.presentWatch(item, false, this.watchSystemPip, false, minimized);
    // Only retain current as shortsPast when its surface key matches in-place demotion (never spawn a fresh NWeb for past).
    const canDemoteInPlace = !goingBack && !this.watchSystemPip && !this.watchMinimized && !this.inBackground &&
      current !== undefined && current.id !== item.id && prevKey === this.shortSurfaceKey(current);
    this.shortsPast = canDemoteInPlace ? current : undefined;
    this.shortsStandby = undefined;
    this.shortsSliding = false;
    this.shortsDragging = false;
    this.shortsDragOffset = 0;
    if (prefetch) {
      this.prefetchShorts(this.shortsGeneration);
    }
  }

  private queueShortWarmup(): void {
    if (!this.inBackground && !this.watchMinimized && !this.watchSystemPip && !this.shortsSliding &&
      this.watchParams?.shorts && this.watchParams.id === this.shortReadyId &&
      AppStorage.get<string>('qtubeMseSource') === 'rolling') {
      const next = this.shortsHistory[this.nextShortForwardIndex()];
      if (next && next.id !== this.shortsStandby?.id && next.id !== this.watchParams.id) {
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
        this.trimSetCap(this.playedShorts, MAX_SHORT_TRACKING);
        this.shortsProgress?.saveHistory(this.shortCard(current), Date.now()).catch(() => {});
      }
      this.shortReadyId = id;
      this.queueShortWarmup();
    }
  }

  private syncShortsDataSource(): void {
    this.shortsDataSource.replaceAll(this.listShorts());
  }

  private loadShortsCache(): void {
    const generation = this.shortsRefreshGeneration;
    this.homeCache?.readBrowse('shorts-feed|' + youtubeLocaleParams()).then(snapshot => {
      if (generation === this.shortsRefreshGeneration && !this.shortsCards.length && snapshot?.cards.length) {
        this.shortsCards = snapshot.cards;
        this.syncShortsDataSource();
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

  @Builder
  shortsList() {
    Stack({ alignContent: Alignment.Bottom }) {
      Refresh({ refreshing: $$this.shortsRefreshing }) {
        if (!this.listShorts().length) {
          Column({ space: 14 }) {
            if (this.shortsListError) {
              Button(tr('重试', this.uiLocale)).onClick(() => this.loadShortsList(true))
            } else if (!this.inBackground) {
              LoadingProgress().width(28).height(28).color(this.accent).margin({ top: 18 })
            }
          }.width('100%').height('100%').justifyContent(FlexAlign.Start).alignItems(HorizontalAlign.Center)
            .padding({ top: 12, bottom: this.feedBottomReserve(20) })
        } else {
          Grid(this.shortsScroller) {
            LazyForEach(this.shortsDataSource, (card: HomeCard) => {
              GridItem() {
                VideoCardView({
                  card: card,
                  aspect: SHORTS_THUMBNAIL_ASPECT,
                  firstTvCard: false,
                  compactShort: true,
                  onOpen: () => this.openHomeCard(card)
                })
              }.align(Alignment.Top)
            }, (card: HomeCard) => card.id + '|' + card.title + '|' + card.stats + '|' + card.duration + '|' + card.image +
              '|' + card.author + '|' + card.avatar + '|' + (card.shorts ? '1' : '0'))
          }.columnsTemplate('1fr '.repeat(this.shortsColumnCount()).trim())
            .columnsGap(SHORTS_GRID_GAP).rowsGap(14).cachedCount(8)
            .width('100%').height('100%')
            .padding({ left: SHORTS_GRID_INSET, right: SHORTS_GRID_INSET, top: 5, bottom: this.feedBottomReserve(24) })
            .scrollBar(BarState.Off)
            .onReachEnd(() => {
              this.loadShortsList();
            })
        }
      }.width('100%').height('100%').onRefreshing(() => this.loadShortsList(true))
      if (this.shortsListLoading && !this.shortsRefreshing && this.listShorts().length && !this.inBackground) {
        LoadingProgress().width(24).height(24).color(this.accent).margin({ bottom: this.feedBottomReserve(10) })
          .hitTestBehavior(HitTestMode.None)
      }
    }.width('100%').height('100%')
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
    this.syncShortsDataSource();
    this.cacheShortsCards();
  }

  private async loadShortsList(refresh: boolean = false): Promise<void> {
    if (this.inBackground || this.activeTab !== 1 || this.watchParams?.shorts ||
      (this.shortsListLoading && (!refresh || this.shortsListRefreshActive))) {
      if (refresh && !this.shortsListRefreshActive) {
        this.shortsRefreshing = false;
      }
      return;
    }
    if (!this.shortsListAttached) {
      if (refresh) {
        this.pendingShortsListRefresh = true;
        this.resetShortsRefreshWeb();
      }
      return;
    }
    const generation = ++this.shortsRefreshGeneration;
    this.shortsListRefreshActive = refresh;
    this.shortsRefreshing = refresh;
    this.shortsListLoading = true;
    WebPowerCoordinator.wakeController(this.shortsRefreshWeb, 'shorts-list');
    if (refresh) {
      if (this.listShorts().length > 0) {
        try {
          this.shortsScroller.scrollEdge(Edge.Top);
        } catch (_) {}
      }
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
        if (generation !== this.shortsRefreshGeneration || this.inBackground || this.watchParams?.shorts) {
          return;
        }
        try {
          const feed = decodeShortsFeed(await WebPowerCoordinator.runJs(this.shortsRefreshWeb, READ_SHORTS_FEED, 3000));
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
            await WebPowerCoordinator.runJs(this.shortsRefreshWeb, ADVANCE_SHORTS_FEED, 3000);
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
    this.syncShortsDataSource();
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
    let lastAdvanceAt = 0;
    let waitedForCounts = 0;
    try {
      for (let attempt = 0; attempt < 28 && generation === this.shortsGeneration && !this.inBackground; attempt++) {
        await new Promise<void>(resolve => { setTimeout(resolve, 500); });
        if (generation !== this.shortsGeneration || this.shortsBusy || this.inBackground) {
          return;
        }
        try {
          const feed = decodeShortsFeed(await WebPowerCoordinator.runJs(this.shortsWeb, READ_SHORTS_FEED, 3000));
          if (generation !== this.shortsGeneration || !this.acceptsShortsFeed(feed[0], attempt)) {
            continue;
          }
          const metrics = decodeShortsCounts(await WebPowerCoordinator.runJs(this.shortsWeb, READ_SHORTS_COUNTS, 3000));
          if (generation !== this.shortsGeneration) {
            return;
          }
          if (metrics?.id && (metrics.likes || metrics.comments)) {
            this.shortMetrics.set(metrics.id, metrics);
            this.trimMapCap(this.shortMetrics, MAX_SHORT_TRACKING);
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
            hilog.info(0, 'QtubeShorts', 'Prefetched feed entries=%{public}d', this.unplayedShortCount());
          }
          if (this.unplayedShortCount() >= 3) {
            return;
          }
          const now = Date.now();
          if (now - lastAdvanceAt >= 1500 && ((metrics?.likes && metrics.comments) || waitedForCounts >= 4)) {
            if ((await WebPowerCoordinator.runJs(this.shortsWeb, ADVANCE_SHORTS_FEED, 3000)) === 'true') {
              lastAdvanceAt = now;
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
      const results = await Promise.all([
        this.homeCache.read(this.localizedCacheKey(HOME_DEFAULT)),
        this.thumbnails ? this.thumbnails.ready() : Promise.resolve()
      ]);
      const cached = results[0];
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
    if (AppStorage.get<boolean>('videoLinkCacheOnly') === true || this.inBackground) {
      this.homeLoading = false;
      this.homeFetching = false;
    } else {
      this.homeFetching = true;
      this.recreateHomeWeb();
      this.scheduleHome(generation, 0, 1000);
    }
  }

  private showHome(snapshot: HomeSnapshot): void {
    const cards = snapshot.cards.map((card: HomeCard): HomeCard => ({
      id: card.id, title: card.title, author: card.author, stats: card.stats, duration: card.duration,
      shorts: card.shorts, avatar: card.avatar, image: this.thumbnails?.cached(card) || card.image
    }));
    this.homeCards = cards;
    this.homeDataSource.replaceAll(cards);
    this.syncShortsDataSource();
    this.thumbnails?.pin(cards.map(c => c.id));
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
    this.selectedChip = label;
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
      this.homeFetching = true;
      if (!this.homeReady) {
        this.recreateHomeWeb();
        this.scheduleHome(generation, 0, 700);
      } else {
        this.wakeHomeWeb();
        this.scheduleHome(generation, 0, 0);
      }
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
    this.homeFetching = true;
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
    this.homeFetching = false;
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
      const labels = decodeChips(await WebPowerCoordinator.runJs(this.homeWeb, READ_CHIPS, 3000));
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
          await WebPowerCoordinator.runJs(this.homeWeb, selectChipScript(desired), 3000);
          if (generation === this.homeGeneration) {
            this.chipAppliedAt = Date.now();
          }
        }
      } else if (!this.chipAppliedAt || Date.now() - this.chipAppliedAt >= 1400) {
        const cards = decodeHomeCards(await WebPowerCoordinator.runJs(this.homeWeb, READ_HOME_CARDS, 3500));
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
          const empty = await WebPowerCoordinator.runJs(this.homeWeb, NO_HOME_RECOMMENDATIONS, 3000);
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
    if (!this.homeReady) {
      this.refreshNativeHome();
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
          const advanced = await WebPowerCoordinator.runJs(this.homeWeb, ADVANCE_HOME_FEED, 3000);
          continuation = continuation || advanced === 'true';
        }
        await new Promise<void>(resolve => { setTimeout(resolve, 650); });
        if (generation !== this.homeGeneration || this.inBackground) {
          return;
        }
        const loaded = decodeHomeCards(await WebPowerCoordinator.runJs(this.homeWeb, READ_HOME_CARDS, 3500));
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
        if (!this.homeLoading && !this.homeRefreshing && !this.homeFetching) {
          this.sleepHomeWeb();
        }
      }
    }
  }

  private openHomeCard(card: HomeCard): void {
    if (card.shorts) {
      this.resetShortsRefreshWeb();
      this.closeWatch(false);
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
      if (this.shortsAttached) {
        this.loadShorts();
      }
      return;
    }
    this.presentWatch({ id: card.id, title: card.title, kids: false });
  }

  private resetShortsRuntime(): void {
    this.shortsGeneration++;
    this.shortsSessionSeq++;
    this.shortsAnchor = '';
    this.shortsIndex = -1;
    this.shortsBusy = false;
    this.pendingNextShort = false;
    this.clearShortsSlideTimer();
    if (this.shortsAttached) {
      WebPowerCoordinator.disposeController(this.shortsWeb, 'shorts-feed');
    } else {
      WebPowerCoordinator.release('shorts-feed');
    }
    this.shortsAttached = false;
    this.shortsSourceReady = false;
    this.shortsWeb = new webview.WebviewController();
    this.shortsWebRevision++;
    this.shortsSlideGeneration++;
    this.shortsSliding = false;
    this.shortsDragOffset = 0;
    this.shortsDragging = false;
    this.pendingShortAutoplay = false;
    this.shortsPast = undefined;
    this.shortsStandby = undefined;
    this.shortReadyId = '';
  }

  private presentWatch(params: WatchParams, fromHistory: boolean = false, keepPip: boolean = false,
    keepFullscreen: boolean = false, keepMinimized: boolean = false): void {
    const sameVideo = this.watchParams?.id === params.id &&
      this.watchParams?.localPath === params.localPath &&
      Boolean(this.watchParams?.shorts) === Boolean(params.shorts);
    if (sameVideo) {
      if (typeof params.startPosition === 'number' && Number.isFinite(params.startPosition) && params.startPosition >= 0) {
        this.watchNavigation.seekTo(params.startPosition);
      }
      if (this.watchSystemPip) {
        this.watchNavigation.stopPip();
      }
      this.watchMinimized = false;
      return;
    }
    if (this.watchParams?.shorts && !params.shorts) {
      this.resetShortsRuntime();
    }
    if (!params.shorts && !fromHistory) {
      const nextHistory = [...this.watchHistory.slice(0, this.watchHistoryIndex + 1), params];
      this.watchHistory = nextHistory.length > MAX_WATCH_HISTORY ?
        nextHistory.slice(nextHistory.length - MAX_WATCH_HISTORY) : nextHistory;
      this.watchHistoryIndex = this.watchHistory.length - 1;
    }
    const reuseSurface = keepPip && this.watchSystemPip &&
      this.watchNavigation.switchInPip(params, this.shortPositions.get(params.id) ?? 0);
    if (reuseSurface && params.shorts) {
      // Bump session sequence so navigating back to the previous Short never collides with watchSurfaceKey.
      this.shortsSessionSeq++;
    }
    if (!reuseSurface) {
      this.watchNavigation.owner = '';
      if (!keepFullscreen || this.watchMinimized || this.watchSystemPip || params.shorts) {
        if (this.watchNavigation.fullscreen || (this.watchParams?.shorts && !params.shorts)) {
          this.restoreBrowseWindow();
        }
        this.watchNavigation.fullscreen = false;
      }
      this.watchSurfaceKey = params.shorts ? this.shortSurfaceKey(params) :
        (this.videoKey(params) + '#' + (++this.watchSurfaceSeq).toString());
      this.watchAspect = params.shorts ? 9 / 16 : 16 / 9;
      this.watchSystemPip = false;
    }
    this.watchParams = params;
    if (params.localPath) {
      AppStorage.setOrCreate('qtubeContinueVideoId', '');
      AppStorage.setOrCreate('qtubeContinuePosition', 0);
      this.syncContinueAvailability(false);
    } else {
      AppStorage.setOrCreate('qtubeContinueVideoId', params.id);
      AppStorage.setOrCreate('qtubeContinueTitle', params.title || 'YouTube');
      AppStorage.setOrCreate('qtubeContinueKids', params.kids === true);
      AppStorage.setOrCreate('qtubeContinueShorts', params.shorts === true);
      AppStorage.setOrCreate('qtubeContinuePosition', Math.max(0, Math.floor(params.startPosition ?? 0)));
      this.syncContinueAvailability(true);
    }
    this.watchMinimized = keepMinimized;
  }

  private moveWatch(direction: number): void {
    if (this.watchParams?.shorts) {
      const index = direction > 0 ? this.nextShortForwardIndex() : this.shortsIndex - 1;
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

  private closeWatch(reloadShortsList: boolean = true): void {
    const wasShort = this.watchParams?.shorts;
    this.watchNavigation.owner = '';
    this.watchNavigation.fullscreen = false;
    AppStorage.setOrCreate('qtubeWatchFullscreen', false);
    if (this.watchParams) {
      this.restoreBrowseWindow();
    }
    if (wasShort) {
      this.resetShortsRuntime();
    } else {
      this.clearShortsSlideTimer();
      this.shortsSlideGeneration++;
      this.shortsSliding = false;
      this.shortsDragOffset = 0;
      this.shortsDragging = false;
      this.pendingShortAutoplay = false;
      this.shortsPast = undefined;
      this.shortsStandby = undefined;
      this.shortReadyId = '';
    }
    this.watchParams = undefined;
    AppStorage.setOrCreate('qtubeContinueVideoId', '');
    AppStorage.setOrCreate('qtubeContinuePosition', 0);
    this.syncContinueAvailability(false);
    this.watchSurfaceKey = '';
    this.watchSystemPip = false;
    this.watchMinimized = false;
    this.miniOffsetX = 0;
    this.miniOffsetY = 0;
    this.watchNavigation.back = () => false;
    this.watchNavigation.switchInPip = () => false;
    this.watchNavigation.seekTo = () => {};
    this.watchNavigation.stopPip = () => {};
    if (reloadShortsList && wasShort && this.activeTab === 1 && this.shortsCards.length < SHORTS_INITIAL_COUNT) {
      this.loadShortsList();
    }
    this.focusTvHomeCard();
  }

  private playerItems(): WatchParams[] {
    if (!this.watchParams) {
      // Never mount an idle standby WatchPage/libmpv/Vulkan/WebView while sitting on the Shorts grid.
      return [];
    }
    const items: WatchParams[] = [this.watchParams];
    if (!this.inBackground && !this.watchMinimized && !this.watchSystemPip) {
      if (this.shortsPast && !this.isActiveWatch(this.shortsPast)) {
        items.push(this.shortsPast);
      }
      if (this.shortsStandby && !this.isActiveWatch(this.shortsStandby) &&
        this.shortsStandby.id !== this.shortsPast?.id) {
        items.push(this.shortsStandby);
      }
    }
    return items;
  }

  private videoKey(params: WatchParams): string {
    return params.id + (params.localPath ? ':local' : '');
  }

  private isActiveWatch(params: WatchParams): boolean {
    return this.watchParams !== undefined && this.videoKey(params) === this.videoKey(this.watchParams);
  }

  private slotKeyFor(params: WatchParams): string {
    return this.isActiveWatch(params) ? this.watchSurfaceKey :
      (params.shorts ? this.shortSurfaceKey(params) : this.videoKey(params));
  }

  private isActiveSlot(slotKey: string): boolean {
    return this.watchParams !== undefined && slotKey === this.watchSurfaceKey;
  }

  private watchOffsetForSlot(slotKey: string, params: WatchParams): number {
    if (this.isActiveSlot(slotKey)) {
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
    if (this.navDepth > 0) {
      return 16 + this.feedBottomInset;
    }
    return this.usesSideRail() ? (16 + this.feedTabInset()) : (this.tabHeight + TAB_BOTTOM_MARGIN + this.feedTabInset() + 10);
  }

  private clampMiniOffsetX(offset: number): number {
    const width = this.contentViewportWidth();
    if (width <= 0) {
      return 0;
    }
    const minX = -Math.max(0, width - this.miniPlayerWidth() - 2 * MINI_PLAYER_MARGIN);
    return Math.max(minX, Math.min(0, offset));
  }

  private clampMiniOffsetY(offset: number): number {
    if (this.viewportHeight <= 0) {
      return 0;
    }
    const defaultBottom = this.miniDefaultBottomMargin();
    const minY = -Math.max(0, this.viewportHeight - this.miniPlayerHeight() - defaultBottom - MINI_PLAYER_MARGIN);
    return Math.max(minY, Math.min(0, offset));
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

  private watchTranslateXForSlot(slotKey: string): number {
    return this.watchMinimized && this.isActiveSlot(slotKey) ? this.clampMiniOffsetX(this.miniOffsetX) : 0;
  }

  private watchTranslateYForSlot(slotKey: string, params: WatchParams): number {
    return this.watchMinimized && this.isActiveSlot(slotKey) ?
      this.clampMiniOffsetY(this.miniOffsetY) : this.watchOffsetForSlot(slotKey, params);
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

  private pushRoute(route: string): void {
    this.appearanceRoutes.pushPathByName(route, undefined, !IS_PC_DEVICE);
    this.navDepth = this.appearanceRoutes.size();
  }

  private popRoute(): void {
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.pop(!IS_PC_DEVICE);
      this.syncNavDepth();
    }
  }

  private clearRoutesForSideRail(): void {
    if (IS_PC_DEVICE && this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.clear(false);
      this.syncNavDepth();
    }
  }

  private syncNavDepth(): void {
    this.navDepth = this.appearanceRoutes.size();
  }

  onBackPress(): boolean {
    if (this.closeWatchOnBack()) {
      return true;
    }
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.pop(!IS_PC_DEVICE);
      this.syncNavDepth();
      return true;
    }
    if (this.activeTab !== 0) {
      if (!this.usesSideRail()) {
        this.tabs.changeIndex(0);
      }
      this.switchTab(0);
      return true;
    }
    return false;
  }

  @Builder
  header() {
    Row({ space: 9 }) {
      if (this.activeTab === 0) {
        Image(appIconResource(this.appIconId)).width(32).height(32).objectFit(ImageFit.Cover)
          .borderRadius(8).clip(true).accessibilityText($r('app.string.app_name')).draggable(false)
      } else {
        Text([tr('首页', this.uiLocale), 'Shorts', tr('订阅', this.uiLocale), tr('我的', this.uiLocale)][this.activeTab])
          .fontSize(19).fontWeight(FontWeight.Bold).fontColor(INK)
      }
      Blank().height('100%')
        .gesture(TapGesture({ count: 2 }).onAction(() => this.scrollHomeToTop()))
      if (!HIDE_BIG_SCREEN_TOGGLE) {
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
        }.width(IS_PC_DEVICE ? 40 : 42).height(IS_PC_DEVICE ? 40 : 42).backgroundColor(Color.Transparent)
          .accessibilityText(tr('搜索', this.uiLocale))
          .onClick(() => this.pushRoute(SEARCH_ROUTE))
      } else if (this.activeTab === 1) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(22).fontColor([INK])
        }.width(IS_PC_DEVICE ? 40 : 42).height(IS_PC_DEVICE ? 40 : 42).backgroundColor(Color.Transparent)
          .accessibilityText(tr('刷新', this.uiLocale)).enabled(!this.shortsRefreshing)
          .onClick(() => this.loadShortsList(true))
      }
    }.width('100%').height(IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (this.compactLandscape() ? 44 : 53))
      .padding({ left: 16, right: 16 + this.feedCutoutRight + (IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0) })
      .alignItems(VerticalAlign.Center)
  }

  private openBrowse(path: string, title: string): void {
    if (!isNativeBrowsePath(path)) {
      return;
    }
    if (this.watchParams && !this.watchMinimized && !this.watchSystemPip) {
      if (this.watchParams.shorts) {
        this.closeWatch();
      } else {
        if (this.watchNavigation.fullscreen) {
          this.restoreBrowseWindow();
          this.watchNavigation.fullscreen = false;
          AppStorage.setOrCreate('qtubeWatchFullscreen', false);
        }
        this.watchMinimized = true;
      }
    }
    const route = BROWSE_PREFIX + path;
    this.browseTitles.set(route, title);
    this.pushRoute(route);
  }

  private openNativeSignIn(): void {
    const paths = this.appearanceRoutes.getAllPathName();
    if (paths[paths.length - 1] === LOGIN_ROUTE) {
      return;
    }
    this.signingInFinish = false;
    if (this.loginAttached) {
      WebPowerCoordinator.disposeController(this.loginWeb, 'login-web');
      this.loginAttached = false;
    } else {
      WebPowerCoordinator.release('login-web');
    }
    this.loginWeb = new webview.WebviewController();
    this.pushRoute(LOGIN_ROUTE);
  }

  private async readDownloads(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    if (this.downloadsLoading) {
      this.downloadsDirty = true;
      return;
    }
    this.downloadsLoading = true;
    this.downloadsDirty = false;
    this.downloadsError = false;
    try {
      this.downloads = await new DownloadLibrary(context).list();
    } catch (_) {
      this.downloadsError = true;
    } finally {
      this.downloadsLoading = false;
      if (this.downloadsDirty) {
        this.downloadsDirty = false;
        this.readDownloads();
      }
    }
  }

  private async removeDownload(id: string): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    try {
      await new DownloadLibrary(context).remove(id);
      this.downloads = this.downloads.filter(item => item.id !== id);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: tr('删除失败，请重试', this.uiLocale) });
    }
  }

  private pushedRouteBottomPadding(): number {
    return this.watchMinimized ? (this.miniPlayerHeight() + 24 + this.feedBottomInset) : (16 + this.feedBottomInset);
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
          Row({ space: 8 }) {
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
            }.layoutWeight(1).borderRadius(14).backgroundColor(LIGHT)
              .onClick(() => this.presentWatch({ id: video.id, title: video.title, kids: false,
                localPath: video.path, localDuration: video.duration, localChannel: video.channel }))
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor([MUTED])
            }.width(40).height(40).backgroundColor(LIGHT)
              .accessibilityText(tr('删除', this.uiLocale))
              .onClick(() => this.removeDownload(video.id))
          }.width('100%')
        }, (video: DownloadedVideo) => video.id + '|' + video.title + '|' + video.channel)
      }.width('100%').padding({ left: 16, right: 16, top: 16, bottom: this.pushedRouteBottomPadding() }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
  }

  private async checkNativeSignIn(): Promise<void> {
    if (this.signingInFinish) {
      return;
    }
    try {
      const result = await WebPowerCoordinator.runJs(this.loginWeb,
        '["www.youtube.com", "m.youtube.com"].includes(location.hostname) && window.ytcfg?.get?.("LOGGED_IN") === true', 3000);
      const paths = this.appearanceRoutes.getAllPathName();
      if (result === 'true' && paths[paths.length - 1] === LOGIN_ROUTE && !this.signingInFinish) {
        this.signingInFinish = true;
        await webview.WebCookieManager.saveCookieAsync().catch(() => {});
        await this.homeCache?.clearAll().catch(() => {});
        this.loginRevision++;
        this.appearanceRoutes.pop(!IS_PC_DEVICE);
        const remaining = this.appearanceRoutes.getAllPathName();
        if (remaining[remaining.length - 1] === PROFILE_ROUTE) {
          this.appearanceRoutes.pop(!IS_PC_DEVICE);
        }
        this.syncNavDepth();
        this.homeFallback = false;
        this.publicFallback = false;
        this.refreshNativeHome();
        this.shortsCards = [];
        this.syncShortsDataSource();
        if (this.activeTab === 1) {
          this.resetShortsRefreshWeb();
        }
      }
    } catch (_) {
      // The official account page may still be navigating.
    }
  }

  @Builder
  pcSubpageHeader(title: string) {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([INK])
      }.width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText(tr('返回', this.uiLocale))
        .onClick(() => this.popRoute())
      Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
    }.width('100%').height(PC_TITLE_BAR_HEIGHT)
      .padding({ left: 12, right: 16 + this.feedCutoutRight + PC_WINDOW_CONTROLS_AVOID_RIGHT })
      .alignItems(VerticalAlign.Center)
      .backgroundColor($r('app.color.page_surface'))
  }

  @Builder
  appearanceDestination(name: string) {
    if (name === SEARCH_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('搜索', this.uiLocale))
          }
          SearchPage({
            viewportWidth: IS_PC_DEVICE ? this.contentViewportWidth() : this.viewportWidth,
            bottomPadding: this.pushedRouteBottomPadding(),
            onVideo: card => this.openHomeCard(card),
            onBrowse: (path, title) => this.openBrowse(path, title)
          }).layoutWeight(1)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('搜索', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === DOWNLOADS_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('下载', this.uiLocale))
          }
          Column() {
            this.downloadList()
          }.width('100%').layoutWeight(1)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('下载', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => { this.syncNavDepth(); this.readDownloads(); })
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name.startsWith(BROWSE_PREFIX)) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(this.browseTitles.get(name) ?? tr('频道', this.uiLocale))
          }
          NativeBrowsePage({
            path: name.slice(BROWSE_PREFIX.length),
            section: 'detail',
            viewportWidth: IS_PC_DEVICE ? this.contentViewportWidth() : this.viewportWidth,
            bottomPadding: this.pushedRouteBottomPadding(),
            onVideo: card => this.openHomeCard(card),
            onBrowse: (path, title) => this.openBrowse(path, title),
            onSignIn: () => this.openNativeSignIn()
          }).layoutWeight(1)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : (this.browseTitles.get(name) ?? tr('频道', this.uiLocale))).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => {
          this.syncNavDepth();
          if (!this.appearanceRoutes.getAllPathName().includes(name)) {
            this.browseTitles.delete(name);
          }
        })
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === LOGIN_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('登录 YouTube', this.uiLocale))
          }
          Stack() {
            ForEach([this.loginWebRevision], (rev: number) => {
              Web({ src: 'https://www.youtube.com/signin?next=%2Ffeed%2Flibrary',
                controller: this.loginWeb })
                .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
                .javaScriptAccess(true).domStorageAccess(true).fileAccess(false)
                .enableWebAVSession(false)
                .onControllerAttached(() => {
                  if (rev !== this.loginWebRevision) {
                    return;
                  }
                  this.loginAttached = true;
                  WebPowerCoordinator.markWebReady();
                  this.preconnectWebOnce();
                  if (this.loginVisible && !this.inBackground) {
                    WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
                  }
                })
                .onRenderExited(event => {
                  if (rev !== this.loginWebRevision) {
                    return;
                  }
                  this.loginAttached = false;
                  WebPowerCoordinator.noteRendererExited('login-web', event?.renderExitReason);
                  WebPowerCoordinator.releaseOnly('login-web');
                  if (this.loginVisible && !this.inBackground) {
                    this.loginWeb = new webview.WebviewController();
                    this.loginWebRevision++;
                  }
                })
                .onRenderProcessNotResponding(data => {
                  if (rev === this.loginWebRevision) {
                    WebPowerCoordinator.noteRendererNotResponding(this.loginWeb, 'login-web', data);
                  }
                })
                .onPageEnd(() => {
                  if (rev === this.loginWebRevision) {
                    this.checkNativeSignIn();
                  }
                })
                .width('100%').height('100%')
            }, (rev: number) => rev.toString())
          }.width('100%').layoutWeight(1)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('登录 YouTube', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => {
          this.syncNavDepth();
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
          this.syncNavDepth();
          this.loginVisible = false;
          this.signingInFinish = false;
          this.loginAttached = false;
          WebPowerCoordinator.releaseOnly('login-web');
        })
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === PROFILE_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('个人详情', this.uiLocale))
          }
          Column({ space: 12 }) {
            if (this.profileDetails?.avatar) {
              Image(this.profileDetails.avatar).width(72).height(72).borderRadius(36).objectFit(ImageFit.Cover)
                .sourceSize({ width: 216, height: 216 }).draggable(false)
            }
            Text(this.profileDetails?.title || tr('YouTube 账号', this.uiLocale)).fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK)
            if (this.profileDetails?.subtitle) {
              Text(this.profileDetails.subtitle).fontSize(14).fontColor(MUTED)
            }
            if (!this.profileDetails?.signedIn) {
              Button(tr('登录 YouTube', this.uiLocale)).onClick(() => this.openNativeSignIn())
            }
          }.width('100%').layoutWeight(1).padding(20).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('个人详情', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === LOCALE_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('语言与地区', this.uiLocale))
          }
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
          }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('语言与地区', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === PLAYBACK_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('播放设置', this.uiLocale))
          }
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
                      this.storeSetting('hardwareDecodeV2', enabled);
                    })
                }.width('100%').padding(12).backgroundColor(LIGHT).borderRadius(15)
              }
              if (this.settingsMessage) {
                Text(this.settingsMessage).fontColor(MUTED).fontSize(12)
              }
            }.width('100%').constraintSize({ maxWidth: 560 }).alignItems(HorizontalAlign.Start).padding(18)
          }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('播放设置', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === APPEARANCE_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('外观', this.uiLocale))
          }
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
          }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('外观', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (name === APP_ICON_ROUTE) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE) {
            this.pcSubpageHeader(tr('应用图标', this.uiLocale))
          }
          Scroll() {
            Column({ space: 16 }) {
              this.appIconPreviewCard()
              ForEach(APP_ICON_GROUPS, (group: AppIconGroupMeta) => {
                Column({ space: 10 }) {
                  Text(tr(group.titleKey, this.uiLocale))
                    .fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK).padding({ left: 4 })
                  Column({ space: 10 }) {
                    ForEach(getAppIconRows(group.id), (rowItems: AppIconOption[], rowIdx: number) => {
                      Row({ space: 8 }) {
                        ForEach(rowItems, (opt: AppIconOption) => {
                          this.appIconCell(opt)
                        }, (opt: AppIconOption) => opt.id)
                      }.width('100%')
                    }, (_rowItems: AppIconOption[], rowIdx: number) => group.id + '_' + rowIdx.toString())
                  }.width('100%').padding({ left: 10, right: 10, top: 12, bottom: 12 })
                    .borderRadius(18).backgroundColor($r('app.color.settings_group_surface'))
                    .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
                }.width('100%').alignItems(HorizontalAlign.Start)
              }, (group: AppIconGroupMeta) => group.id)
              if (this.appIconNoticeKey) {
                Text(tr(this.appIconNoticeKey, this.uiLocale)).fontColor(this.accent).fontSize(12).lineHeight(18)
                  .padding({ left: 4, right: 4 })
              }
              Text(tr('选择你喜欢的 3D 液态玻璃图标，将同步切换系统桌面、任务栏与应用内图标。', this.uiLocale))
                .fontSize(12).fontColor(MUTED).lineHeight(18).padding({ left: 4, right: 4 })
            }.width('100%').constraintSize({ maxWidth: 560 }).alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
          }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('应用图标', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => {
          this.appIconNoticeKey = '';
          this.syncNavDepth();
        })
        .onBackPressed(() => this.closeWatchOnBack())
    }
  }

  @Builder
  appIconPreviewCard() {
    Row({ space: 14 }) {
      Image(appIconResource(this.appIconId))
        .width(64).height(64).borderRadius(16).objectFit(ImageFit.Cover).clip(true).draggable(false)
      Column({ space: 4 }) {
        Text(tr('当前应用图标', this.uiLocale)).fontSize(12).fontColor(MUTED)
        Text(appIconDisplayName(findAppIconById(this.appIconId), this.uiLocale))
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1)
        Text('#' + findAppIconById(this.appIconId).index.toString().padStart(2, '0') + ' · ' +
          tr(findAppIconById(this.appIconId).badgeKey, this.uiLocale))
          .fontSize(12).fontColor(MUTED)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').padding(14).borderRadius(18).backgroundColor($r('app.color.settings_group_surface'))
      .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
  }

  @Builder
  appIconCell(option: AppIconOption) {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Image(option.resource)
          .width('100%').height('100%').borderRadius(15).objectFit(ImageFit.Cover).clip(true).draggable(false)
          .border({
            width: this.appIconId === option.id ? 2.5 : 0.8,
            color: this.appIconId === option.id ? this.accent : $r('app.color.page_rule')
          })
        if (this.appIconId === option.id) {
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(10).fontColor([SURFACE])
          }.width(18).height(18).borderRadius(9).backgroundColor(this.accent)
            .border({ width: 1.5, color: SURFACE }).margin({ right: -2, bottom: -2 })
        }
      }.width('100%').constraintSize({ maxWidth: 60 }).aspectRatio(1)
      Text(appIconDisplayName(option, this.uiLocale))
        .fontSize(11.5)
        .fontWeight(this.appIconId === option.id ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.appIconId === option.id ? this.accent : INK)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
      Text(tr(option.badgeKey, this.uiLocale))
        .fontSize(10).fontColor(MUTED).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
    }.alignItems(HorizontalAlign.Center).layoutWeight(1).padding({ top: 4, bottom: 4 })
      .accessibilityText(appIconDisplayName(option, this.uiLocale) +
        (this.appIconId === option.id ? tr('，已选中', this.uiLocale) : ''))
      .accessibilitySelected(this.appIconId === option.id)
      .onClick(() => this.chooseAppIcon(option.id))
  }

  @Builder
  settingsBadge(icon: Resource, color: ResourceColor) {
    Stack() {
      Image(icon).width(18).height(18).objectFit(ImageFit.Contain)
    }.width(31).height(31).backgroundColor(color).borderRadius(16).accessibilityLevel('no-hide-descendants')
  }

  @Builder
  mineSettings() {
    Column({ space: 8 }) {
      Text(tr('个性化', this.uiLocale)).fontSize(13).fontColor(MUTED).padding({ left: 12 })
      Column() {
        MineSettingRow({
          titleKey: '外观',
          detailKey: COLOR_MODES.find(choice => choice.value === this.colorMode)?.label ?? '',
          icon: $r('app.media.settings_appearance'),
          badgeColor: $r('app.color.settings_badge_appearance'),
          onPress: () => this.pushRoute(APPEARANCE_ROUTE)
        })
        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 53, right: 14 })
        MineSettingRow({
          titleKey: '应用图标',
          detailText: appIconDisplayName(findAppIconById(this.appIconId), this.uiLocale),
          icon: appIconResource(this.appIconId),
          fullBleedIcon: true,
          onPress: () => this.pushRoute(APP_ICON_ROUTE)
        })
        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 53, right: 14 })
        MineSettingRow({
          titleKey: '语言与地区',
          detailKey: '',
          icon: $r('app.media.settings_languages'),
          badgeColor: $r('app.color.settings_badge_language'),
          onPress: () => this.pushRoute(LOCALE_ROUTE)
        })
      }.width('100%').borderRadius(18).clip(true).backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      Text(tr('播放', this.uiLocale)).fontSize(13).fontColor(MUTED).padding({ left: 12, top: 5 })
      Column() {
        MineSettingRow({
          titleKey: '播放设置',
          detailKey: QUALITY_CHOICES.find(choice => choice.value === this.quality)?.label ?? '',
          icon: $r('app.media.settings_playback'),
          badgeColor: $r('app.color.settings_badge_playback'),
          onPress: () => this.pushRoute(PLAYBACK_ROUTE)
        })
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
    return this.viewportHeight > 0 && this.viewportWidth >= 600 && this.viewportWidth > this.viewportHeight ? 3 : 2;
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
    if (this.tvFocusTimer >= 0) {
      clearTimeout(this.tvFocusTimer);
    }
    this.tvFocusTimer = setTimeout(() => {
      this.tvFocusTimer = -1;
      if (this.activeTab === 0 && !this.watchParams && this.navDepth === 0) {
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
            .onInterceptRequest(event => WebPowerCoordinator.interceptScrapingMedia(event))
            .onControllerAttached(() => {
              if (revision === this.homeWebRevision) {
                this.homeReady = true;
                WebPowerCoordinator.markWebReady();
                this.preconnectWebOnce();
                this.homeWeb.setAudioMuted(true);
                if (this.inBackground || (!this.homeLoading && !this.homeRefreshing && !this.homePaging && !this.homeFetching)) {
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
            .onRenderExited(event => {
              if (revision === this.homeWebRevision) {
                const wasPaging = this.homePaging;
                const wasActive = this.homeLoading || this.homeRefreshing || this.homePaging || this.homeFetching;
                this.homeGeneration++;
                this.stopChipTimer();
                this.homeReady = false;
                this.homeDocumentReady = false;
                this.homePaging = false;
                this.homeFetching = false;
                if (wasPaging) {
                  this.retryMore = true;
                }
                WebPowerCoordinator.noteRendererExited('home-feed', event?.renderExitReason);
                if (wasActive) {
                  this.finishHome(this.homeCards.length ? tr('暂时无法刷新，已保留本地内容。', this.uiLocale) : tr('暂时无法加载首页。', this.uiLocale));
                } else {
                  WebPowerCoordinator.releaseOnly('home-feed');
                }
              }
            })
            .onRenderProcessNotResponding(data => {
              if (revision === this.homeWebRevision) {
                WebPowerCoordinator.noteRendererNotResponding(this.homeWeb, 'home-feed', data);
              }
            })
            .onDisAppear(() => {
              if (revision === this.homeWebRevision) {
                this.homeReady = false;
                this.homeDocumentReady = false;
                WebPowerCoordinator.releaseOnly('home-feed');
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
        if (this.homeLoading && this.homeCards.length > 0 && !this.homeRefreshing && !this.inBackground && this.activeTab === 0) {
          Row({ space: 6 }) {
            LoadingProgress().width(16).height(16).color(this.accent)
            Text(tr('正在加载首页', this.uiLocale)).fontSize(12).fontColor(MUTED)
          }.width('100%').justifyContent(FlexAlign.Center).padding({ top: 2, bottom: 4 })
        }
        if (this.homeCards.length > 0) {
          Refresh({ refreshing: $$this.homeRefreshing }) {
            Grid(this.homeScroller) {
              LazyForEach(this.homeDataSource, (card: HomeCard, index: number) => {
                GridItem() {
                  VideoCardView({
                    card: card,
                    aspect: 16 / 9,
                    firstTvCard: TELEVISION && index === 0,
                    compactShort: false,
                    onOpen: () => this.openHomeGridCard(card)
                  })
                }.align(Alignment.Top)
              }, (card: HomeCard, index: number) => card.id + '|' + card.title + '|' + card.stats + '|' + card.duration +
                '|' + card.image + '|' + card.author + '|' + card.avatar + '|' + (card.shorts ? '1' : '0') +
                (TELEVISION && index === 0 ? '|tv0' : ''))
            }.columnsTemplate('1fr '.repeat(this.homeColumnCount()).trim()).columnsGap(HOME_GRID_GAP).rowsGap(19)
              .cachedCount(6)
              .width('100%').height('100%')
              .onAppear(() => this.focusTvHomeCard())
              .padding({ left: HOME_GRID_INSET, right: HOME_GRID_INSET + this.feedCutoutRight, bottom: this.feedBottomReserve(16) })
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
                })
                .onActionCancel(() => {
                  this.homeLastPinchAt = Date.now();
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
  sideRail() {
    Column({ space: this.compactLandscape() ? 6 : 10 }) {
      Image(appIconResource(this.appIconId))
        .width(IS_PC_DEVICE ? 26 : (this.compactLandscape() ? 26 : 30))
        .height(IS_PC_DEVICE ? 26 : (this.compactLandscape() ? 26 : 30))
        .objectFit(ImageFit.Cover).clip(true).draggable(false)
        .borderRadius(7)
        .margin({
          top: IS_PC_DEVICE ? 15 : (this.compactLandscape() ? 8 : 12),
          bottom: IS_PC_DEVICE ? 15 : (this.compactLandscape() ? 4 : 8)
        })
        .accessibilityLevel('no')
      SideRailItem({
        index: 0, activeTab: this.activeTab, compact: this.compactLandscape(),
        icon: $r('sys.symbol.square_grid_2x2'), selectedIcon: $r('sys.symbol.square_fill_grid_2x2'),
        labelKey: '首页', localizeLabel: true,
        onPress: () => { this.clearRoutesForSideRail(); this.homeTabTapped(0); if (this.activeTab !== 0) { this.switchTab(0); } }
      })
      SideRailItem({
        index: 1, activeTab: this.activeTab, compact: this.compactLandscape(),
        icon: $r('sys.symbol.play_round_triangle'), selectedIcon: $r('sys.symbol.play_round_triangle_fill'),
        labelKey: 'Shorts', localizeLabel: false,
        onPress: () => { this.clearRoutesForSideRail(); this.homeTabTapped(1); if (this.activeTab !== 1) { this.switchTab(1); } }
      })
      SideRailItem({
        index: 2, activeTab: this.activeTab, compact: this.compactLandscape(),
        icon: $r('sys.symbol.rectangle_on_rectangle'), selectedIcon: $r('sys.symbol.rectangle_on_rectangle_fill'),
        labelKey: '订阅', localizeLabel: true,
        onPress: () => { this.clearRoutesForSideRail(); this.homeTabTapped(2); if (this.activeTab !== 2) { this.switchTab(2); } }
      })
      SideRailItem({
        index: 3, activeTab: this.activeTab, compact: this.compactLandscape(),
        icon: $r('sys.symbol.person'), selectedIcon: $r('sys.symbol.person_fill'),
        labelKey: '我的', localizeLabel: true,
        onPress: () => { this.clearRoutesForSideRail(); this.homeTabTapped(3); if (this.activeTab !== 3) { this.switchTab(3); } }
      })
      Blank()
    }.width(SIDE_RAIL_WIDTH + this.feedCutoutLeft).height('100%')
      .padding({ top: 0, left: 8 + this.feedCutoutLeft, right: 8, bottom: (this.compactLandscape() ? 10 : 24) + this.feedTabInset() })
      .backgroundColor($r('app.color.page_surface'))
      .border({ width: { right: 0.5 }, color: $r('app.color.page_rule') })
      .alignItems(HorizontalAlign.Center)
  }

  @Builder
  mainBody() {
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
          ForEach([this.activeTab.toString() + ':' + this.loginRevision.toString() + ':' +
            this.contentLanguage + ':' + this.contentRegion],
            (_route: string) => {
              NativeBrowsePage({
                path: this.activeTab === 2 ? '/feed/subscriptions' : '/feed/you',
                section: this.activeTab === 2 ? 'subscriptions' : 'mine',
                viewportWidth: this.contentViewportWidth(),
                bottomPadding: this.feedBottomReserve(20),
                onVideo: card => this.openHomeCard(card),
                onBrowse: (path, title) => this.openBrowse(path, title),
                onSignIn: () => this.openNativeSignIn(),
                onDownloads: () => this.pushRoute(DOWNLOADS_ROUTE),
                onProfile: (profile?: BrowseSnapshot) => {
                  this.profileDetails = profile;
                  this.pushRoute(PROFILE_ROUTE);
                },
                mineSettings: () => { this.mineSettings(); }
              })
            }, (route: string) => route)
        }
        if (this.activeTab === 1) {
          this.shortsList()
        }
        if (!this.usesSideRail()) {
          Tabs({ barPosition: BarPosition.End, controller: this.tabs, index: this.activeTab }) {
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.square_grid_2x2'), $r('sys.symbol.square_fill_grid_2x2'),
              tr('首页', this.uiLocale), this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.play_round_triangle'), $r('sys.symbol.play_round_triangle_fill'),
              'Shorts', this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.rectangle_on_rectangle'), $r('sys.symbol.rectangle_on_rectangle_fill'),
              tr('订阅', this.uiLocale), this.tabHeight, this.accent))
            TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.person'), $r('sys.symbol.person_fill'),
              tr('我的', this.uiLocale), this.tabHeight, this.accent))
          }.width('100%').height(this.tabHeight + (HAS_SYSTEM_GLASS ? TAB_BOTTOM_MARGIN : this.feedTabInset()))
            .barHeight(this.tabHeight)
            .barOverlap(HAS_SYSTEM_GLASS)
            .attributeModifier(this.tabBarModifier)
            .backgroundColor(HAS_SYSTEM_GLASS ? Color.Transparent : $r('app.color.page_surface'))
            .padding({ bottom: HAS_SYSTEM_GLASS ? 0 : this.feedTabInset() })
            .margin({ bottom: HAS_SYSTEM_GLASS ? this.feedTabInset() : 0 })
            .scrollable(false)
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
      this.mainBody()
    }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
      .visibility(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? Visibility.Hidden : Visibility.Visible)
      .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
  }

  @Builder
  contentLayer() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.activeTab === 1 && !this.watchParams?.shorts) {
        ForEach([this.shortsRefreshWebRevision], (revision: number) => {
          Web({ src: 'about:blank', controller: this.shortsRefreshWeb })
            .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
            .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
            .enableWebAVSession(false)
            .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
            .onInterceptRequest(event => WebPowerCoordinator.interceptScrapingMedia(event))
            .onControllerAttached(() => {
              if (revision !== this.shortsRefreshWebRevision) {
                return;
              }
              this.shortsListAttached = true;
              WebPowerCoordinator.markWebReady();
              this.preconnectWebOnce();
              this.shortsRefreshWeb.setAudioMuted(true);
              if (!this.inBackground && (this.pendingShortsListRefresh || this.shortsCards.length < SHORTS_INITIAL_COUNT)) {
                const forceRefresh = this.pendingShortsListRefresh;
                this.pendingShortsListRefresh = false;
                this.loadShortsList(forceRefresh);
              } else {
                WebPowerCoordinator.sleepController(this.shortsRefreshWeb, 'shorts-list', true);
              }
            })
            .onRenderExited(event => {
              if (revision !== this.shortsRefreshWebRevision) {
                return;
              }
              const wasRefresh = this.shortsListRefreshActive;
              this.shortsRefreshGeneration++;
              this.shortsListAttached = false;
              this.shortsListSourceReady = false;
              this.shortsListLoading = false;
              this.shortsRefreshing = false;
              this.shortsListRefreshActive = false;
              WebPowerCoordinator.noteRendererExited('shorts-list', event?.renderExitReason);
              WebPowerCoordinator.releaseOnly('shorts-list');
              if (wasRefresh) {
                this.pendingShortsListRefresh = true;
              }
              if (this.activeTab === 1 && !this.watchParams?.shorts && !this.inBackground) {
                this.shortsRefreshWeb = new webview.WebviewController();
                this.shortsRefreshWebRevision++;
              }
            })
            .onRenderProcessNotResponding(data => {
              if (revision === this.shortsRefreshWebRevision) {
                WebPowerCoordinator.noteRendererNotResponding(this.shortsRefreshWeb, 'shorts-list', data);
              }
            })
            .onDisAppear(() => {
              if (revision !== this.shortsRefreshWebRevision) {
                return;
              }
              this.shortsListAttached = false;
              this.shortsListSourceReady = false;
              WebPowerCoordinator.releaseOnly('shorts-list');
            })
            .width('100%').height('100%').opacity(0)
            .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no-hide-descendants')
        }, (revision: number) => revision.toString())
      }
      if (this.watchParams?.shorts) {
        ForEach([this.shortsWebRevision], (revision: number) => {
          Web({ src: 'about:blank', controller: this.shortsWeb })
            .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
            .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
            .enableWebAVSession(false)
            .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
            .onInterceptRequest(event => WebPowerCoordinator.interceptScrapingMedia(event))
            .onControllerAttached(() => {
              if (revision !== this.shortsWebRevision) {
                return;
              }
              this.shortsAttached = true;
              WebPowerCoordinator.markWebReady();
              this.preconnectWebOnce();
              this.shortsWeb.setAudioMuted(true);
              if (this.watchParams?.shorts && !this.inBackground) {
                this.loadShorts();
                if (this.pendingNextShort) {
                  this.pendingNextShort = false;
                  this.nextShort();
                }
              } else {
                WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', true);
              }
            })
            .onRenderExited(event => {
              if (revision !== this.shortsWebRevision) {
                return;
              }
              const wasBusy = this.shortsBusy;
              this.shortsGeneration++;
              this.shortsAttached = false;
              this.shortsSourceReady = false;
              this.shortsBusy = false;
              WebPowerCoordinator.noteRendererExited('shorts-feed', event?.renderExitReason);
              WebPowerCoordinator.releaseOnly('shorts-feed');
              if (wasBusy) {
                this.pendingNextShort = true;
              }
              if (this.watchParams?.shorts && !this.inBackground) {
                this.shortsWeb = new webview.WebviewController();
                this.shortsWebRevision++;
              }
            })
            .onRenderProcessNotResponding(data => {
              if (revision === this.shortsWebRevision) {
                WebPowerCoordinator.noteRendererNotResponding(this.shortsWeb, 'shorts-feed', data);
              }
            })
            .onDisAppear(() => {
              if (revision !== this.shortsWebRevision) {
                return;
              }
              this.shortsAttached = false;
              this.shortsSourceReady = false;
              WebPowerCoordinator.releaseOnly('shorts-feed');
            })
            .width('100%').height('100%').opacity(0)
            .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no-hide-descendants')
        }, (revision: number) => revision.toString())
      }
      if (IS_PC_DEVICE && this.usesSideRail()) {
        Row() {
          this.sideRail()
          Navigation(this.appearanceRoutes) {
            this.mainBody()
          }.layoutWeight(1).height('100%').mode(NavigationMode.Stack).hideTitleBar(true)
            .navDestination(this.appearanceDestination)
        }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
          .visibility(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
      } else {
        Navigation(this.appearanceRoutes) {
          this.mainPage()
        }.width('100%').height('100%').mode(NavigationMode.Stack).hideTitleBar(true)
          .navDestination(this.appearanceDestination)
          .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
      }

      ForEach(this.playerItems(), (params: WatchParams) => {
        this.watchSlot(params, this.slotKeyFor(params))
      }, (params: WatchParams) => this.slotKeyFor(params))
    }.width('100%').height(LayoutPolicy.matchParent).clip(true)
      .ignoreLayoutSafeArea(this.contentIgnoreSafeAreaEdges().length > 0 ? [LayoutSafeAreaType.SYSTEM] : [],
        this.contentIgnoreSafeAreaEdges())
      .onSizeChange((_oldSize, size) => {
        this.viewportWidth = Number(size.width);
        this.viewportHeight = Number(size.height);
        this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
        this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
      })
  }

  @Builder
  watchSlot(params: WatchParams, slotKey: string) {
    WatchPage({
      initialVideo: params,
      shortsCounts: this.shortsCounts,
      minimized: this.$watchMinimized,
      systemPip: this.$watchSystemPip,
      navigationInset: this.extendsLandscapeVideoBottom() ? this.feedBottomInset : 0,
      standby: !this.isActiveSlot(slotKey),
      shortResume: this.shortPositions.get(params.id) ?? 0,
      onShortProgress: (id: string, seconds: number) => {
        this.shortPositions.set(id, seconds);
        this.trimMapCap(this.shortPositions, MAX_SHORT_TRACKING);
      },
      onVideoAspect: (ratio: number) => {
        if (this.isActiveSlot(slotKey)) {
          this.watchAspect = ratio;
          this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
          this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
        }
      },
      onPlaybackReady: (id: string) => this.watchPlaybackReady(id),
      navigation: this.watchNavigation,
      onClose: () => { if (this.isActiveSlot(slotKey)) { this.closeWatch(); } },
      onOpenRelated: (related: WatchParams, keepPip: boolean) => {
        if (this.isActiveSlot(slotKey)) {
          this.presentWatch(related, false, keepPip, true);
        }
      },
      onNextShort: () => this.isActiveSlot(slotKey) ? this.nextShort() : false,
      hasPreviousVideo: (this.isActiveSlot(slotKey) ? Boolean(this.watchParams?.shorts) : Boolean(params.shorts)) ?
        this.shortsIndex > 0 : this.watchHistoryIndex > 0,
      hasQueuedVideo: !(this.isActiveSlot(slotKey) ? Boolean(this.watchParams?.shorts) : Boolean(params.shorts)) &&
        this.watchHistoryIndex + 1 < this.watchHistory.length,
      onPreviousVideo: () => { if (this.isActiveSlot(slotKey)) { this.moveWatch(-1); } },
      onQueuedVideo: () => { if (this.isActiveSlot(slotKey)) { this.moveWatch(1); } },
      onShortDragStart: () => this.beginShortDragByKey(slotKey),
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
      .translate({ x: this.watchTranslateXForSlot(slotKey), y: this.watchTranslateYForSlot(slotKey, params) })
      .borderRadius(this.watchMinimized ? 12 : 0)
      .clip(this.watchMinimized)
      .shadow(this.watchMinimized ? { radius: 16, color: '#55000000', offsetY: 4 } : { radius: 0, color: Color.Transparent })
      .zIndex(this.watchSystemPip || !this.watchParams ? -1 : (this.isActiveSlot(slotKey) ? 1 : 2))
      .hitTestBehavior(this.isActiveSlot(slotKey) && !this.shortsSliding ? HitTestMode.Default : HitTestMode.None)
      .accessibilityLevel(this.watchSystemPip || !this.isActiveSlot(slotKey) ? 'no-hide-descendants' : 'auto')
      .margin({ bottom: this.watchMinimized ? this.miniDefaultBottomMargin() : 0, right: this.watchMinimized ? MINI_PLAYER_MARGIN : 0 })
  }

  pageTransition() {
    if (IS_PC_DEVICE) {
      PageTransitionEnter({ duration: 0 })
      PageTransitionExit({ duration: 0 })
    }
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
