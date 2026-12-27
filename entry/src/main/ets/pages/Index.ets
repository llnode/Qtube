import { HomeCardDataSource, TV_HOME_FIRST_CARD, VideoCardView } from '../components/VideoCard';
import {
  createFloatingTabMaterial,
  DEFAULT_GLASS_INTENSITY,
  GLASS_INTENSITY_CHOICES,
  GLASS_INTENSITY_KEY,
  GlassIntensity,
  hasSystemGlass,
  HeaderGlassModifier,
  normalizeGlassIntensity,
  SUPPORTS_FLOATING_TABS,
  VideoGlassModifier
} from '../components/SystemGlass';
import { CloudNotificationsSheet } from '../components/CloudNotificationsSheet';
import { YouTubeCreateSheet } from '../components/YouTubeCreateSheet';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';
import {
  computeCompactSideRailWidth,
  computeFeedGridColumns,
  computeResizedFeedCardWidth,
  ContinueWatchPayload,
  DEFAULT_FEED_CARD_WIDTH,
  HomeChipPartition,
  partitionHomeFilterChips,
  shouldUseSideRail
} from '../player/DisplayLayoutPolicy';
import { DEFAULT_BROWSER_URL, displayHostFromUrl, resolveSafeBrowserUrl } from '../player/PlayerGesturePolicy';
import { WindowDisplayAdapter } from '../player/WindowDisplayAdapter';
import { webview } from '@kit.ArkWeb';
import { SymbolGlyphModifier, uiMaterial, window } from '@kit.ArkUI';
import { AbilityConstant, bundleManager, common, ConfigurationConstant, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { QmartBugReporterSheet, QmartBugSdk } from '@qmart/bug-sdk';
import { HomeCache } from '../feed/HomeCache';
import { ADVANCE_HOME_FEED, decodeHomeCards, HOME_DEFAULT, HomeCard, HomeSnapshot, READ_HOME_CARDS } from '../feed/HomeSnapshot';
import { HomeThumbnails } from '../feed/HomeThumbnails';
import { WatchParams } from '../catalog/Models';
import { NativeBrowsePage } from './NativeBrowsePage';
import { SearchPage } from './SearchPage';
import { initializeUiLanguage, isRtlLocale, setUiLanguage, tr, trf, UI_LANGUAGES } from '../i18n/UiLanguage';
import { BrowseSnapshot, isNativeBrowsePath } from '../feed/NativeBrowseData';
import { ADVANCE_SHORTS_FEED, decodeShortsCounts, decodeShortsFeed, READ_SHORTS_COUNTS, READ_SHORTS_FEED,
  ShortsCounts } from '../feed/ShortsFeed';
import { WatchPage, WatchNavigation } from './Watch';
import { DownloadedVideo, DownloadLibrary } from '../player/DownloadLibrary';
import { HiddenFilterState, PlaybackProgress } from '../player/PlaybackProgress';
import { AUTO_TRANSLATE_CAPTIONS_KEY, AUTOPLAY_NEXT_KEY, SettingChoice, CONTENT_LANGUAGES, CONTENT_REGIONS,
  DEFAULT_QUALITY, MINI_PLAYER_ENABLED_KEY, QUALITY_CHOICES,
  NETWORK_QUALITY_CHOICES, QUALITY_WIFI_KEY, QUALITY_CELLULAR_KEY, HIDE_SUB_SHORTS_KEY,
  HOME_HIDE_WATCHED_KEY, SYNC_YT_HISTORY_KEY,
  effectiveYouTubeLanguage, youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';
import { isAllChipLabel, WEB_UA } from '../player/LocalApiHelpers';
import {
  BRIDGE_API_UPDATE_AVAILABLE_KEY,
  BRIDGE_OTA_CAPABLE_KEY,
  BRIDGE_REMOTE_API_VERSION_KEY,
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_USER_KEY,
  BridgePreferences,
  isBridgeActiveNow,
  isNativeApiMode,
  normalizeBridgeUrl,
  readBridgeConfigFromStorage
} from '../player/BridgePreferences';
import {
  BridgeClientTokenItem,
  BridgeVaultSummary,
  CloudNotificationItem,
  isClientTerminalToken,
  parseBridgeLocale,
  RemoteBridgeClient
} from '../player/RemoteBridgeClient';
import { ShortsPreloader } from '../player/ShortsPreloader';
import { LocalStreamSolver } from '../player/LocalStreamSolver';
import {
  DEFAULT_OPENAI_BASE_PLACEHOLDER,
  DEFAULT_OPENAI_MODEL_PLACEHOLDER,
  TRANSLATION_TARGET_LANGUAGES,
  TranslationConfig,
  TranslationLanguageOption,
  TranslationProvider,
  translationProviderLabel,
  validateOpenAiCompletionsUrl
} from '../player/TranslationConfig';
import {
  TRANSLATION_AI_MODEL_KEY,
  TRANSLATION_PROVIDER_KEY,
  TRANSLATION_TARGET_KEY,
  TranslationPreferences,
  TranslationService
} from '../player/TranslationService';
import {
  AUDIO_AUTO_DELAY_MS_KEY,
  AUDIO_DELAY_MS_KEY,
  AUDIO_EFFECTIVE_DELAY_MS_KEY,
  AUDIO_OUTPUT_ROUTE_KEY,
  AudioSyncManager,
  BLUETOOTH_AUTO_SYNC_KEY
} from '../player/AudioSyncManager';
import { clampManualAudioDelayMs, MAX_MANUAL_AUDIO_DELAY_MS, MIN_MANUAL_AUDIO_DELAY_MS } from '../player/LocalApiHelpers';
import { MAX_SHORTS_PROGRESS_CACHE, ShortsProgressCache } from '../player/ShortsProgressCache';
import {
  buildHubUrlFromBridgeUrl,
  BUNDLED_BRIDGE_API_VERSION,
  extractHostFromBridgeUrl,
  formatSshHostWithPort,
  hasSavedVpsSshCredentials,
  isBridgeApiUpgradeAvailable,
  isIpOnlyBridgeUrl,
  isSharedSubpathBridgeUrl,
  QTUBE_APP_SLUG,
  upgradeBridgeServiceViaSsh,
  VPS_INSTALLER_ROUTE,
  VPS_UPGRADE_DOMAIN_ROUTE
} from '../player/VpsDeployService';
import { VpsInstallerWizard } from '../components/VpsInstallerWizard';
import {
  clampMineSidebarWidth,
  DEFAULT_MINE_SIDEBAR_WIDTH,
  MINE_SIDEBAR_WIDTH_MAX,
  MINE_SIDEBAR_WIDTH_MIN,
  MINE_SIDEBAR_WIDTH_MIN_COMPACT,
  QtubeResizableWorkspace
} from '../components/QtubeResizableWorkspace';
import { LegalDocumentDialog } from '../components/LegalDocumentDialog';
import { WelcomeOnboardingPage } from '../components/WelcomeOnboardingPage';
import { WelcomePrivacyDialog } from '../components/WelcomePrivacyDialog';
import { LEGAL_ACCEPTED_KEY, ONBOARDING_COMPLETED_KEY, OnboardingPreferences } from '../legal/OnboardingPreferences';
import { LegalDocId, qtubeLegalTitle } from '../legal/QtubeLegalDocuments';
import { QidCloudServerSummary, QidCloudVault } from '../qid/QidCloudVault';
import { QidNativePollHandle } from '../qid/QidSdk';
import { QID_AVATAR_KEY, QID_EMAIL_KEY, QID_NAME_KEY, QID_SIGNED_IN_KEY, QID_SUB_KEY, QtubeQidService } from '../qid/QtubeQidService';
import { decodeChips, FeedChip, NO_HOME_RECOMMENDATIONS, PUBLIC_HOME, READ_CHIPS, selectChipScript,
  YOUTUBE_HOME } from '../feed/YouTubeFeed';
import { APP_ICON_GROUPS, AppIconGroupMeta, AppIconOption, appIconDisplayName,
  appIconResource, applyAppIconSelection, DEFAULT_APP_ICON_ID, findAppIconById,
  getAppIconRows, normalizeAppIconId, syncSavedAppIconOnLaunch } from '../theme/AppIconCatalog';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const TAB_INACTIVE = $r('app.color.tab_inactive');
const SURFACE = '#FFFFFF';
const TAB_HEIGHTS: number[] = [48, 56, 64];
const DEFAULT_TAB_HEIGHT = 56;
const TAB_BOTTOM_MARGIN = 7;
const FLOATING_TAB_WIDTH = 264;
const FLOATING_TAB_OUTER_WIDTH = 304;
const HOME_DOUBLE_TAP_MS = 380;
const MINI_PLAYER_WIDTH = 202;
const WIDE_MINI_PLAYER_WIDTH = 280;
const MINI_PLAYER_MARGIN = 10;
const IS_PC_DEVICE: boolean = ((deviceInfo.deviceType || '').toLowerCase() === '2in1' ||
  (deviceInfo.deviceType || '').toLowerCase() === 'pc');
const PC_TITLE_BAR_HEIGHT = 56;
const PC_WINDOW_CONTROLS_AVOID_RIGHT = 152;
const SHORTS_INITIAL_COUNT = 24;
const SHORTS_PAGE_SIZE = 16;
const SHORTS_CACHE_LIMIT = 180;
const SHORTS_LIST_REQUEST_MS = 16000;
const SHORTS_GRID_INSET = 12;
const SHORTS_GRID_GAP = 10;
const SHORTS_MIN_CARD_WIDTH = 156;
const SHORTS_MAX_CARD_WIDTH = 216;
const SHORTS_THUMBNAIL_ASPECT = 9 / 15;
const LIGHT = $r('app.color.page_raised');
const SETTINGS_BG = $r('app.color.settings_page_bg');
const SETTINGS_CARD = $r('app.color.settings_group_surface');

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
const TRANSLATION_ROUTE = 'translation';
const PLAYBACK_ROUTE = 'playback';
const BRIDGE_ROUTE = 'bridge';
const BRIDGE_CONNECTION_ROUTE = 'bridge-connection';
const BRIDGE_TOKENS_ROUTE = 'bridge-tokens';
const BRIDGE_MEDIA_ROUTE = 'bridge-media';
const BRIDGE_OTA_ROUTE = 'bridge-ota';
const BRIDGE_MAX_HEIGHTS: number[] = [720, 1080, 1440, 2160];
const BROWSE_PREFIX = 'browse:';
const LOGIN_ROUTE = 'youtube-login';
const BROWSER_ROUTE = 'youtube-browser';
const HOME_GRID_INSET = 14;
const HOME_GRID_GAP = 10;
const TELEVISION = deviceInfo.deviceType === 'tv';
const MAX_WATCH_HISTORY = 50;
const MAX_SHORT_TRACKING = 500;
const TV_DEFAULT_HOME_COLUMNS = 4;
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
    }.width('100%').height(43).backgroundColor(SETTINGS_CARD)
      .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      .accessibilityText(tr(this.label, this.locale)).accessibilitySelected(this.selected)
      .onClick(() => this.onSelect())
  }
}

@Component
struct SettingsNavRow {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop detail: string = '';
  @Prop detailHexColor: string = '';
  @Prop symbol: Resource;
  @Prop showChevron: boolean = true;
  @Prop selected: boolean = false;
  @StorageProp('videoLinkAccent') accent: string = ACCENTS[0].value;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  onPress: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(this.symbol)
          .fontSize(21)
          .fontColor([this.selected ? this.accent : INK])
      }
      .width(24)
      .height(24)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .accessibilityLevel('no-hide-descendants')

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15.5)
          .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.selected ? this.accent : INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle) {
          Text(this.subtitle)
            .fontSize(11.5)
            .fontColor(MUTED)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)

      if (this.detail) {
        Text(this.detail)
          .fontSize(13)
          .fontColor(this.detailHexColor ? this.detailHexColor : (this.selected ? this.accent : MUTED))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '42%' })
      }
      if (this.showChevron) {
        SymbolGlyph(isRtlLocale(this.locale) ? $r('sys.symbol.chevron_left') : $r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([this.selected ? this.accent : $r('app.color.settings_chevron')])
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({
      left: 16,
      right: 16,
      top: this.subtitle ? 13 : 12,
      bottom: this.subtitle ? 13 : 12
    })
    .backgroundColor(this.selected ? ('#1A' + this.accent.slice(1)) : Color.Transparent)
    .accessibilityText(this.title)
    .onClick(() => this.onPress())
  }
}

@Component
struct SideRailItem {
  @Prop index: number = 0;
  @Prop activeTab: number = 0;
  @Prop compact: boolean = false;
  @Prop iconOnly: boolean = false;
  @Prop icon: Resource;
  @Prop selectedIcon: Resource;
  @Prop labelKey: string = '';
  @Prop localizeLabel: boolean = true;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') accent: string = ACCENTS[0].value;
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      SymbolGlyph(this.selectedIcon)
        .fontSize(this.compact ? 20 : 22).fontWeight(FontWeight.Medium)
        .fontColor([this.activeTab === this.index ? this.accent : TAB_INACTIVE])
    }.width(this.compact ? 40 : 44)
      .height(this.compact ? 40 : 44)
      .padding(0)
      .borderRadius(this.compact ? 20 : 22)
      .backgroundColor(this.activeTab === this.index ? LIGHT : Color.Transparent)
      .accessibilityText(this.localizeLabel ? tr(this.labelKey, this.locale) : this.labelKey)
      .accessibilitySelected(this.activeTab === this.index)
      .onClick(() => this.onPress())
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
  @StorageProp('qtubeUiLocale') @Watch('onUiLocaleChanged') uiLocale: string = 'zh-Hans';
  private lastEffectiveYouTubeLocale: string = '';
  @StorageProp('qtubeInBackground') @Watch('onBackgroundStateChanged') inBackground: boolean = false;
  @StorageProp('qtubePendingContinueSeq') @Watch('onPendingContinueChanged') pendingContinueSeq: number = 0;
  @StorageProp('qtubeAvoidRevision') @Watch('onAvoidRevisionChanged') avoidRevision: number = 0;
  @StorageLink('qtubeContentRegion') contentRegion: string = '';
  @StorageLink('qtubePlaybackQuality') quality: string = DEFAULT_QUALITY;
  @StorageLink(QUALITY_WIFI_KEY) qualityWifi: string = DEFAULT_QUALITY;
  @StorageLink(QUALITY_CELLULAR_KEY) qualityCellular: string = DEFAULT_QUALITY;
  @StorageLink(HIDE_SUB_SHORTS_KEY) hideSubShorts: boolean = false;
  @StorageLink(HOME_HIDE_WATCHED_KEY) homeHideWatched: boolean = true;
  @StorageLink(SYNC_YT_HISTORY_KEY) syncYtHistory: boolean = true;
  @StorageProp('qtubeHistoryRevision') @Watch('onHistoryRevisionChanged') historyRevision: number = 0;
  @State private cardProgressMap: Record<string, number> = {};
  private recentHomeShownIds: Set<string> = new Set();
  private hiddenFilterState: HiddenFilterState = {
    hiddenVideoIds: new Set<string>(),
    mutedChannels: new Set<string>()
  };
  private homeProgressReadSeq: number = 0;
  @StorageLink('qtubeResumeEnabled') resumeEnabled: boolean = true;
  @StorageLink(AUTOPLAY_NEXT_KEY) autoplayNext: boolean = true;
  @StorageLink(MINI_PLAYER_ENABLED_KEY) miniPlayerEnabled: boolean = true;
  @StorageLink(AUTO_TRANSLATE_CAPTIONS_KEY) autoTranslateCaptions: boolean = false;
  @StorageLink(TRANSLATION_PROVIDER_KEY) translationProvider: string = 'google';
  @StorageLink(TRANSLATION_TARGET_KEY) translationTargetLang: string = 'auto';
  @StorageLink(TRANSLATION_AI_MODEL_KEY) translationAiModelStored: string = '';
  @State draftTranslationAiBaseUrl: string = '';
  @State draftTranslationAiModel: string = '';
  @State draftTranslationAiApiKey: string = '';
  @State draftTranslationAiPrompt: string = '';
  @State translationStatusText: string = '';
  @State translationStatusError: boolean = false;
  @State translationTestBusy: boolean = false;
  @State translationPreviewText: string = '';
  @StorageLink('qtubeHardwareDecode') hardwareDecode: boolean = false;
  @StorageLink(GLASS_INTENSITY_KEY) glassIntensity: GlassIntensity = DEFAULT_GLASS_INTENSITY;
  @StorageLink(BLUETOOTH_AUTO_SYNC_KEY) bluetoothAutoSync: boolean = true;
  @StorageLink(AUDIO_DELAY_MS_KEY) audioDelayMs: number = 0;
  @StorageProp(AUDIO_OUTPUT_ROUTE_KEY) audioOutputRoute: string = 'speaker';
  @StorageProp(AUDIO_AUTO_DELAY_MS_KEY) audioAutoDelayMs: number = 0;
  @StorageProp(AUDIO_EFFECTIVE_DELAY_MS_KEY) audioEffectiveDelayMs: number = 0;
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
  @StorageLink('qtubeHomeCardWidth') preferredHomeCardWidth: number = DEFAULT_FEED_CARD_WIDTH;
  @State tvHomeColumns: number = TV_DEFAULT_HOME_COLUMNS;
  private homePinchScale: number = 1;
  private homeLastPinchAt: number = 0;
  @StorageProp('qtubeWatchFullscreen') @Watch('syncSystemBarColors') watchFullscreen: boolean = false;
  @State feedTopInset: number = IS_PC_DEVICE ? 0 : (AppStorage.get<number>('statusBarInset') ?? 0);
  @State liveTopInset: number = 0;
  @StorageProp('qtubeWindowLayoutFullScreen') windowLayoutFullScreen: boolean = false;
  @State feedBottomInset: number = 0;
  @State feedCutoutLeft: number = 0;
  @State feedCutoutRight: number = 0;
  private lastKnownTopInset: number = 0;
  @State homeChipsPopupOpen: boolean = false;
  @State tabletSettingsOpen: boolean = false;
  @State notificationsSheetOpen: boolean = false;
  @State createSheetOpen: boolean = false;
  @State cloudUnreadNotificationCount: number = 0;
  private lastNotificationsUnseenCheckAt: number = 0;
  private headerGlassModifier: HeaderGlassModifier = new HeaderGlassModifier($r('app.color.popup_material'), $r('app.color.glass_outline'));
  private videoGlassModifier: VideoGlassModifier = new VideoGlassModifier('#5C14171A', '#2EFFFFFF');
  private readonly onAvoidAreaChange = (): void => {
    this.updateFeedBottomInset();
  };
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
  @State @Watch('syncSystemBarColors') watchParams: WatchParams | undefined = undefined;
  @State watchSurfaceKey: string = '';
  private watchSurfaceSeq: number = 0;
  private shortsSessionSeq: number = 0;
  @State navDepth: number = 0;
  @State activeRouteName: string = '';
  @State mineSplitRoot: string = '';
  @State mineSplitDepth: number = 0;
  @State mineSplitActiveRoute: string = '';
  @State mineSidebarWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @State mineSidebarCustomWidthSet: boolean = false;
  @State mineDetailEnterOffsetX: number = 0;
  @State mineDetailEnterOpacity: number = 1;
  private mineDetailAnimToken: number = 0;
  private lastMineSplitLayout: boolean = false;
  @State shortsWebRevision: number = 0;
  @State shortsRefreshWebRevision: number = 0;
  @State loginWebRevision: number = 0;
  @State browserWebRevision: number = 0;
  @State browserUrl: string = DEFAULT_BROWSER_URL;
  @State browserDisplayHost: string = 'www.youtube.com';
  @State browserTitle: string = '';
  @State browserLoading: boolean = false;
  @State browserCanGoBack: boolean = false;
  @State browserCanGoForward: boolean = false;
  @State watchHistory: WatchParams[] = [];
  @State watchHistoryIndex: number = -1;
  @State @Watch('syncSystemBarColors') watchMinimized: boolean = false;
  @State @Watch('syncSystemBarColors') watchSystemPip: boolean = false;
  @State watchAspect: number = 16 / 9;
  @State miniOffsetX: number = 0;
  @State miniOffsetY: number = 0;
  @State private miniDragging: boolean = false;
  @State private youtubeSignOutBusy: boolean = false;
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
  private browserWeb: webview.WebviewController = new webview.WebviewController();
  private browserVisible: boolean = false;
  private browserAttached: boolean = false;
  private browserReturnVideoId: string = '';
  private browserRetryOnReturn: boolean = false;
  private browserSyncFinished: boolean = false;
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
  private bridgeShortsFetching: boolean = false;
  private shortsHasMore: boolean = true;
  private shortsBridgeLoadedAt: number = 0;
  private shortMetrics: Map<string, ShortsCounts> = new Map();
  private shortReadyId: string = '';
  private shortProgressCache: ShortsProgressCache = new ShortsProgressCache(MAX_SHORTS_PROGRESS_CACHE);
  private shortsProgressSaveTimer: number = -1;
  private shortsForegroundWarmupTimer: number = -1;
  private shortsSlideGeneration: number = 0;
  private shortsDragging: boolean = false;
  private pendingShortAutoplay: boolean = false;
  private mainWindow?: window.Window;
  private tabs: TabsController = new TabsController();
  private homeScroller: Scroller = new Scroller();
  private readonly homeGridOptions: GridLayoutOptions = { regularSize: [1, 1], irregularIndexes: [0] };
  private lastHomeTap: number = 0;
  @StorageProp('qtubeBridgeActive') bridgeActive: boolean = false;
  @State private homeBridgeFallbackWeb: boolean = false;
  @State private shortsBridgeFallbackWeb: boolean = false;
  @State bridgeEnabled: boolean = false;
  @State bridgeUrl: string = '';
  @State bridgeToken: string = '';
  @State bridgeProxyMedia: boolean = true;
  @State bridgeMaxHeight: number = 1080;
  @State bridgeStatusText: string = '';
  @State bridgeBusy: boolean = false;
  @State bridgeVault: BridgeVaultSummary | undefined = undefined;
  @State cacheClearBusy: boolean = false;
  @StorageProp(BRIDGE_SSH_HOST_KEY) savedSshHost: string = '';
  @StorageProp(BRIDGE_SSH_USER_KEY) savedSshUser: string = 'root';
  @StorageProp(BRIDGE_SSH_PASSWORD_KEY) savedSshPassword: string = '';
  @StorageProp(BRIDGE_REMOTE_API_VERSION_KEY) remoteApiVersion: string = '';
  @StorageProp(BRIDGE_API_UPDATE_AVAILABLE_KEY) apiUpdateAvailable: boolean = false;
  @StorageProp(BRIDGE_OTA_CAPABLE_KEY) bridgeOtaCapable: boolean = false;
  @State bridgeUpgradePhase: string = 'idle'; // 'idle' | 'upgrading' | 'prompt' | 'done' | 'error'
  @State bridgeUpgradeRemoteVer: string = '';
  @State bridgeUpgradeStage: string = '';
  @State bridgeUpgradeError: string = '';
  @State showSshEditor: boolean = false;
  @State bridgeTokenRole: string = 'admin';
  @State bridgeClientTokenCount: number = 0;
  @State clientTokensBusy: boolean = false;
  @State clientTokens: BridgeClientTokenItem[] = [];
  @State clientTokenLabelDraft: string = '';
  @State newlyCreatedToken: string = '';
  @State newlyCreatedTokenUrl: string = '';
  @State newlyCreatedTokenLabel: string = '';
  @State clientTokenNotice: string = '';
  @State clientTokenNoticeOk: boolean = false;
  @State draftSshHost: string = '';
  @State draftSshUser: string = 'root';
  @State draftSshPassword: string = '';
  @State apiUpgrading: boolean = false;
  @State apiUpgradeStage: string = '';
  @State apiUpgradeNote: string = '';
  @State apiUpgradeOk: boolean = false;
  private bridgeApiLastCheckAt: number = 0;
  private bridgeApiAutoTriedKey: string = '';
  private bridgeUpgradeDismissedKey: string = '';
  private bridgeUpgradeDoneTimer: number = -1;
  @StorageProp(QID_SIGNED_IN_KEY) qidSignedIn: boolean = false;
  @StorageProp(QID_SUB_KEY) qidSub: string = '';
  @StorageProp(QID_NAME_KEY) qidName: string = '';
  @StorageProp(QID_EMAIL_KEY) qidEmail: string = '';
  @StorageProp(QID_AVATAR_KEY) qidAvatar: string = '';
  @State qidBusy: boolean = false;
  @State qidPollHandle: QidNativePollHandle | undefined = undefined;
  @State qidSyncNotice: string = '';
  @State qidCloudServer: QidCloudServerSummary | null = null;
  @State qidCloudConnectBusy: boolean = false;
  @StorageProp(ONBOARDING_COMPLETED_KEY) onboardingCompleted: boolean = false;
  @StorageProp(LEGAL_ACCEPTED_KEY) legalAccepted: boolean = false;
  @StorageProp('qtubeResolvedDark') @Watch('syncSystemBarColors') resolvedDark: boolean = false;
  @State bugReporterOpen: boolean = false;
  @State onboardingLegalAgreed: boolean = false;
  private qidPollTimer: number = -1;
  private qidPollInFlight: boolean = false;
  private qidPulledNoticeActive: boolean = false;
  private initialFeedBootstrapped: boolean = false;
  private onboardingPrivacyResolve: ((accepted: boolean) => void) | null = null;
  private legalDocumentDialog: CustomDialogController = new CustomDialogController({
    builder: LegalDocumentDialog(),
    alignment: DialogAlignment.Center,
    autoCancel: true,
    customStyle: true
  });
  private welcomePrivacyDialog: CustomDialogController = new CustomDialogController({
    builder: WelcomePrivacyDialog({
      onDecision: (accepted: boolean) => this.finishOnboardingPrivacyConsent(accepted)
    }),
    alignment: DialogAlignment.Center,
    autoCancel: true,
    customStyle: true,
    cancel: () => this.finishOnboardingPrivacyConsent(false)
  });
  private appearance?: preferences.Preferences;
  private appearanceRoutes: NavPathStack = new NavPathStack();
  private mineSplitRoutes: NavPathStack = new NavPathStack();
  private chipTimer: number = -1;
  // Lazily construct Qwitter (Qyx) HarmonyOS 6 floating liquid-glass capsule material once UI is mounted.
  private tabMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;

  private resolveTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    if (!this.tabMaterial) {
      this.tabMaterial = createFloatingTabMaterial();
    }
    return this.tabMaterial;
  }

  aboutToAppear(): void {
    hilog.info(0x0, 'VideoLink', 'FloatingTabs api=%{public}d floating=%{public}s immersive=%{public}s',
      deviceInfo.sdkApiVersion, String(SUPPORTS_FLOATING_TABS), String(hasSystemGlass()));
    // Start cached home load in parallel with appearance preferences when onboarding is already done,
    // cutting cold-start time-to-first-cards by overlapping disk/network I/O.
    if (!this.needsOnboarding() && !this.initialFeedBootstrapped) {
      this.initialFeedBootstrapped = true;
      this.loadCachedHome();
      this.consumePendingContinue();
    }
    this.loadAppearance().finally(() => {
      if (!this.needsOnboarding() && !this.initialFeedBootstrapped) {
        this.initialFeedBootstrapped = true;
        this.loadCachedHome();
        this.consumePendingContinue();
      }
      this.refreshCloudUnreadNotifications(false);
    });
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).then(info => {
      this.appVersion = info.versionName;
    }).catch(() => {});
    const context = this.getUIContext().getHostContext();
    if (context) {
      const cdir = (context as common.UIAbilityContext).cacheDir;
      ShortsPreloader.init(cdir);
      LocalStreamSolver.initCacheDir(cdir);
      if (!this.needsOnboarding()) {
        LocalStreamSolver.prewarmInBackground();
      }
      window.getLastWindow(context).then(mainWindow => {
        this.mainWindow = mainWindow;
        this.watchNavigation.resolveSystemBarProps = () => this.desiredSystemBarProperties();
        if (!IS_PC_DEVICE && !TELEVISION) {
          try {
            mainWindow.setWindowLayoutFullScreen(true).then(() => {
              this.updateFeedBottomInset();
              this.syncSystemBarColors();
            }).catch(() => {});
          } catch (_) {}
        }
        this.updateFeedBottomInset();
        this.syncSystemBarColors();
        try {
          mainWindow.on('avoidAreaChange', this.onAvoidAreaChange);
        } catch (_) {}
      }).catch(() => {});
    }
  }

  aboutToDisappear(): void {
    this.homeGeneration++;
    this.shortsGeneration++;
    this.shortsRefreshGeneration++;
    this.stopChipTimer();
    this.clearShortsSlideTimer();
    this.clearShortsForegroundWarmupTimer();
    this.flushShortProgressPersist();
    this.stopQidPolling();
    if (this.mainWindow) {
      try {
        this.mainWindow.off('avoidAreaChange', this.onAvoidAreaChange);
      } catch (_) {}
    }
    if (this.bridgeUpgradeDoneTimer >= 0) {
      clearTimeout(this.bridgeUpgradeDoneTimer);
      this.bridgeUpgradeDoneTimer = -1;
    }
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
    if (this.browserAttached) {
      WebPowerCoordinator.disposeController(this.browserWeb, 'browser-web');
    } else {
      WebPowerCoordinator.release('browser-web');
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

  private clearShortsForegroundWarmupTimer(): void {
    if (this.shortsForegroundWarmupTimer >= 0) {
      clearTimeout(this.shortsForegroundWarmupTimer);
      this.shortsForegroundWarmupTimer = -1;
    }
  }

  private recordShortProgress(id: string, seconds: number, duration: number = 0,
    completed: boolean = false, explicit: boolean = false): void {
    if (this.shortProgressCache.record(id, seconds, duration, completed, explicit)) {
      this.scheduleShortProgressPersist();
    }
  }

  private scheduleShortProgressPersist(): void {
    if (this.shortsProgressSaveTimer >= 0) {
      return;
    }
    this.shortsProgressSaveTimer = setTimeout(() => {
      this.shortsProgressSaveTimer = -1;
      this.flushShortProgressPersist();
    }, 2000);
  }

  private flushShortProgressPersist(): void {
    if (this.shortsProgressSaveTimer >= 0) {
      clearTimeout(this.shortsProgressSaveTimer);
      this.shortsProgressSaveTimer = -1;
    }
    const store = this.appearance;
    if (!store) {
      return;
    }
    const serialized = this.shortProgressCache.serialize();
    store.put('shortsProgressV1', serialized).then(() => store.flush()).catch(() => {});
  }

  private onBackgroundStateChanged(): void {
    if (this.inBackground) {
      this.stopChipTimer();
      this.clearShortsSlideTimer();
      this.clearShortsForegroundWarmupTimer();
      this.flushShortProgressPersist();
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
      const keepBridgeShortsQueue = Boolean(this.watchParams?.shorts && isNativeApiMode() && !this.shortsBridgeFallbackWeb);
      if (!keepBridgeShortsQueue) {
        this.shortsGeneration++;
        this.shortsBusy = false;
      }
      if (this.shortsAttached) {
        WebPowerCoordinator.sleepController(this.shortsWeb, 'shorts-feed', false, true);
      } else {
        WebPowerCoordinator.release('shorts-feed', true);
      }
      // Drop offscreen Shorts standby players in background while preserving the active WatchPage.
      ShortsPreloader.pauseAll();
      this.shortsStandby = undefined;
      this.shortsPast = undefined;
      if (keepBridgeShortsQueue) {
        // Keep lightweight manifest warmups + queue replenishment active for continuous background/PiP Shorts.
        this.preloadUpcomingShorts();
      }
      if (this.loginAttached) {
        WebPowerCoordinator.sleepController(this.loginWeb, 'login-web', false, true);
      } else {
        WebPowerCoordinator.release('login-web', true);
      }
      if (this.browserAttached) {
        WebPowerCoordinator.sleepController(this.browserWeb, 'browser-web', false, true);
      } else {
        WebPowerCoordinator.release('browser-web', true);
      }
    } else {
      if (this.qidPollHandle !== undefined && !this.qidSignedIn) {
        this.pollQidLoginOnce(0);
      }
      if (this.needsOnboarding()) {
        return;
      }
      this.thumbnails?.resume();
      if (!this.watchParams || this.watchParams.shorts) {
        ShortsPreloader.resume();
      }
      if (isBridgeActiveNow() && Date.now() - this.bridgeApiLastCheckAt > 5 * 60 * 1000) {
        this.checkBridgeApiUpdateNow(true).catch(() => {});
      }
      this.refreshCloudUnreadNotifications(false);
      if (this.loginVisible) {
        if (this.loginAttached) {
          WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
        } else {
          this.loginWeb = new webview.WebviewController();
          this.loginWebRevision++;
        }
      }
      if (this.browserVisible) {
        if (this.browserAttached) {
          WebPowerCoordinator.wakeController(this.browserWeb, 'browser-web');
        } else {
          this.browserWeb = new webview.WebviewController();
          this.browserWebRevision++;
        }
      }
      if ((!this.homeCards.length || (!this.homeSourceKey && AppStorage.get<boolean>('videoLinkCacheOnly') !== true)) &&
        !this.homeLoading && !this.homeFetching && !this.homeRefreshing && this.activeTab === 0 && !this.watchParams) {
        this.refreshNativeHome();
      }
      if (this.watchParams?.shorts) {
        // Defer standby WatchPage mount and preloader workers briefly so the active Short restores
        // its foreground video frame with 100% exclusive CPU/Vulkan/network priority.
        this.clearShortsForegroundWarmupTimer();
        this.shortsForegroundWarmupTimer = setTimeout(() => {
          this.shortsForegroundWarmupTimer = -1;
          if (!this.inBackground && this.watchParams?.shorts) {
            this.queueShortWarmup();
            if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
              this.preloadUpcomingShorts();
            }
          }
        }, 450);
        if (!isNativeApiMode() || this.shortsBridgeFallbackWeb) {
          if (!this.shortsAttached) {
            this.shortsWeb = new webview.WebviewController();
            this.shortsWebRevision++;
          } else if (!this.shortsSourceReady) {
            this.loadShorts();
          } else if (this.unplayedShortCount() < 3) {
            this.prefetchShorts(++this.shortsGeneration);
          }
        }
      } else if (this.activeTab === 1 && !this.shortsListLoading) {
        if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
          if (this.shortsCards.length < SHORTS_INITIAL_COUNT) {
            this.loadShortsList();
          }
        } else if (!this.shortsListAttached) {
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
    if (this.needsOnboarding()) {
      return;
    }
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
      if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
        this.seedBridgeShortsQueue(params.id);
      } else if (this.shortsAttached) {
        this.loadShorts();
      }
      return;
    }
    this.presentWatch(params);
  }

  private usesSideRail(): boolean {
    return shouldUseSideRail(this.viewportWidth, this.viewportHeight, TELEVISION);
  }

  private useTabletButtonGroupRail(): boolean {
    return this.usesSideRail() && !IS_PC_DEVICE;
  }

  private tabletRailPillWidth(): number {
    return 46;
  }

  private tabletRailOuterWidth(): number {
    return this.tabletRailPillWidth() + 4;
  }

  private tabletRailStripWidth(): number {
    // Margin left 10 + outer pill width 50 + right gap 8 = 68vp (exact pixel match with Qgram Tablet rail).
    return 10 + this.tabletRailOuterWidth() + 8;
  }

  private tabletTopRailHeight(): number {
    return this.compactLandscape() ? 204 : 226;
  }

  private tabletBottomRailHeight(): number {
    return this.compactLandscape() ? 122 : 136;
  }

  private tabletRailStripBg(): ResourceColor {
    if (this.tabletSettingsOpen || this.notificationsSheetOpen || this.createSheetOpen || this.usesSettingsBackdrop()) {
      return SETTINGS_BG;
    }
    return $r('app.color.page_surface');
  }

  private isShortsSideRailMode(): boolean {
    return this.usesSideRail() && Boolean(this.watchParams?.shorts) &&
      !this.watchMinimized && !this.watchSystemPip && !this.watchFullscreen;
  }

  private activeSideRailWidth(): number {
    if (this.useTabletButtonGroupRail()) {
      return this.tabletRailStripWidth();
    }
    return computeCompactSideRailWidth(this.viewportWidth);
  }

  private shortsWatchStageWidth(): number {
    const leftInset = this.activeSideRailWidth() + this.feedCutoutLeft;
    return Math.max(320, this.viewportWidth - leftInset);
  }

  private compactLandscape(): boolean {
    return this.usesSideRail() && this.viewportHeight > 0 && this.viewportHeight < 460;
  }

  private contentViewportWidth(): number {
    return Math.max(0, this.viewportWidth - (this.usesSideRail() ? (this.activeSideRailWidth() + this.feedCutoutLeft) : 0));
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
    const cutoutTopPx = cutout.topRect.height > 0 ? (cutout.topRect.top + cutout.topRect.height) : 0;
    const rawTopVp = IS_PC_DEVICE ? 0 : this.getUIContext().px2vp(Math.max(systemArea.topRect.height, cutoutTopPx));
    if (rawTopVp > 0) {
      this.lastKnownTopInset = rawTopVp;
    }
    const nextTop = IS_PC_DEVICE ? 0 : (rawTopVp > 0 ? rawTopVp : this.lastKnownTopInset);
    const nextLiveTop = IS_PC_DEVICE ? 0 : rawTopVp;
    const nextBottom = this.getUIContext().px2vp(Math.max(system, gesture));
    const nextCutoutLeft = this.getUIContext().px2vp(cutout.leftRect.width);
    const nextCutoutRight = this.getUIContext().px2vp(cutout.rightRect.width);
    if (Math.abs(nextTop - this.feedTopInset) >= 0.5) {
      this.feedTopInset = nextTop;
    }
    if (Math.abs(nextLiveTop - this.liveTopInset) >= 0.5) {
      this.liveTopInset = nextLiveTop;
    }
    if (Math.abs(nextBottom - this.feedBottomInset) >= 0.5) {
      this.feedBottomInset = nextBottom;
    }
    if (Math.abs(nextCutoutLeft - this.feedCutoutLeft) >= 0.5) {
      this.feedCutoutLeft = nextCutoutLeft;
    }
    if (Math.abs(nextCutoutRight - this.feedCutoutRight) >= 0.5) {
      this.feedCutoutRight = nextCutoutRight;
    }
    AppStorage.setOrCreate('statusBarInset', this.feedTopInset);
  }

  private topSafeInset(): number {
    return IS_PC_DEVICE ? 0 : this.feedTopInset;
  }

  private statusBlurRadius(): number {
    if (IS_PC_DEVICE || this.feedTopInset <= 0) {
      return 0;
    }
    return 28;
  }

  private statusBlurOptions(): LinearGradientBlurOptions {
    const vh = this.viewportHeight > 0 ? this.viewportHeight : 850;
    const inset = Math.max(0, this.feedTopInset);
    const plateau = Math.min(0.35, Math.max(0, (inset + 2) / vh));
    const end = Math.min(0.45, (inset + 26) / vh);
    return {
      direction: GradientDirection.Bottom,
      fractionStops: [[1, 0], [1, plateau], [0.58, (plateau + end) / 2], [0, end], [0, 1]]
    };
  }

  private isActiveWatchOverlay(): boolean {
    return Boolean(this.watchParams) && !this.watchMinimized && !this.watchSystemPip;
  }

  private extendsWatchTop(): boolean {
    return !IS_PC_DEVICE && this.isActiveWatchOverlay() && !this.watchFullscreen &&
      !this.watchParams?.shorts && !(this.viewportWidth >= 600 && this.viewportWidth > this.viewportHeight);
  }

  private extendsWatchBottom(): boolean {
    return this.isActiveWatchOverlay();
  }

  private desiredSystemBarProperties(): window.SystemBarProperties {
    const darkStatus = this.extendsWatchTop() || this.isShortsSideRailMode() ||
      (this.isActiveWatchOverlay() && Boolean(this.watchParams?.shorts));
    const statusContent = (darkStatus || this.resolvedDark) ? '#FFFFFF' : '#18181B';
    const navContent = this.resolvedDark ? '#F5F7FA' : '#18181B';
    return {
      statusBarColor: '#00000000',
      navigationBarColor: '#00000000',
      statusBarContentColor: statusContent,
      navigationBarContentColor: navContent
    };
  }

  private syncSystemBarColors(): void {
    const win = this.mainWindow;
    if (!win || IS_PC_DEVICE || TELEVISION) {
      return;
    }
    const props = this.desiredSystemBarProperties();
    WindowDisplayAdapter.runWindowTransition(async () => {
      try {
        await win.setWindowSystemBarProperties(props);
      } catch (_) {}
    });
  }

  private contentIgnoreSafeAreaEdges(): LayoutSafeAreaEdge[] {
    const edges: LayoutSafeAreaEdge[] = [];
    if (IS_PC_DEVICE || this.isShortsSideRailMode() || this.extendsWatchTop() || !IS_PC_DEVICE) {
      edges.push(LayoutSafeAreaEdge.TOP);
    }
    if (this.extendsFeedBottom() || this.extendsWatchBottom() || this.isShortsSideRailMode()) {
      edges.push(LayoutSafeAreaEdge.BOTTOM);
    }
    return edges;
  }

  private extendsFeedBottom(): boolean {
    // Keep bottom safe-area extension invariant across pushed NavDestination routes (e.g. Search)
    // so popping back never clips the Home feed behind a dark bottom bar mask.
    return !this.watchParams || this.watchMinimized || this.watchSystemPip;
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
      const all = (await store.getAll()) as Record<string, Object | null | undefined>;
      const mode = all['colorMode'] !== undefined ? all['colorMode'] : 'system';
      if (typeof mode === 'string' && COLOR_MODES.some(choice => choice.value === mode) && mode !== 'system') {
        this.applyColorMode(mode);
      } else {
        AppStorage.setOrCreate('qtubeColorMode', 'system');
      }
      const language = all['contentLanguage'] !== undefined ? all['contentLanguage'] : '';
      const region = all['contentRegion'] !== undefined ? all['contentRegion'] : '';
      const quality = all['quality'] !== undefined ? all['quality'] : DEFAULT_QUALITY;
      const qualityWifi = all['qualityWifi'] !== undefined ? all['qualityWifi'] : '';
      const qualityCellular = all['qualityCellular'] !== undefined ? all['qualityCellular'] : '';
      const hideSubShorts = all['hideSubShorts'] !== undefined ? all['hideSubShorts'] : false;
      const homeHideWatched = all['homeHideWatched'] !== undefined ? all['homeHideWatched'] : true;
      const syncYtHistory = all['syncYtHistory'] !== undefined ? all['syncYtHistory'] : true;
      const resume = all['resumeEnabled'] !== undefined ? all['resumeEnabled'] : true;
      const autoplayNext = all['autoplayNext'] !== undefined ? all['autoplayNext'] : true;
      const miniPlayerEnabled = all['miniPlayerEnabled'] !== undefined ? all['miniPlayerEnabled'] : true;
      const autoTranslateCaptions = all['autoTranslateCaptions'] !== undefined ? all['autoTranslateCaptions'] : false;
      const storedGlassIntensity = all['glassIntensity'] !== undefined ? all['glassIntensity'] : DEFAULT_GLASS_INTENSITY;
      const hardwareDecodeAllowed = deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv';
      const hardwareDecode = all['hardwareDecodeV4'] !== undefined ? all['hardwareDecodeV4'] : false;
      const bluetoothAutoSync = all['bluetoothAutoSync'] !== undefined ? all['bluetoothAutoSync'] : true;
      const storedAudioDelayMs = all['audioDelayMs'] !== undefined ? all['audioDelayMs'] : 0;
      if (typeof language === 'string' && CONTENT_LANGUAGES.some(choice => choice.value === language)) {
        this.contentLanguage = language;
      }
      if (typeof region === 'string' && CONTENT_REGIONS.some(choice => choice.value === region)) {
        this.contentRegion = region;
      }
      if (typeof quality === 'string' && QUALITY_CHOICES.some(choice => choice.value === quality)) {
        this.quality = quality;
      }
      const fallbackQuality = this.quality;
      if (typeof qualityWifi === 'string' && NETWORK_QUALITY_CHOICES.some(choice => choice.value === qualityWifi)) {
        this.qualityWifi = qualityWifi;
      } else {
        this.qualityWifi = NETWORK_QUALITY_CHOICES.some(choice => choice.value === fallbackQuality) ? fallbackQuality : DEFAULT_QUALITY;
      }
      if (typeof qualityCellular === 'string' && NETWORK_QUALITY_CHOICES.some(choice => choice.value === qualityCellular)) {
        this.qualityCellular = qualityCellular;
      } else {
        this.qualityCellular = NETWORK_QUALITY_CHOICES.some(choice => choice.value === fallbackQuality) ? fallbackQuality : DEFAULT_QUALITY;
      }
      this.hideSubShorts = hideSubShorts === true;
      this.homeHideWatched = homeHideWatched !== false;
      this.syncYtHistory = syncYtHistory !== false;
      this.resumeEnabled = resume !== false;
      this.autoplayNext = autoplayNext !== false;
      this.miniPlayerEnabled = miniPlayerEnabled !== false;
      this.autoTranslateCaptions = autoTranslateCaptions === true;
      this.glassIntensity = normalizeGlassIntensity(storedGlassIntensity);
      this.hardwareDecode = hardwareDecodeAllowed && hardwareDecode === true;
      this.bluetoothAutoSync = bluetoothAutoSync !== false;
      this.audioDelayMs = typeof storedAudioDelayMs === 'number' ? clampManualAudioDelayMs(storedAudioDelayMs) : 0;
      AudioSyncManager.refreshSettings(this.bluetoothAutoSync, this.audioDelayMs);
      const stored = all['accent'] !== undefined ? all['accent'] : ACCENTS[0].value;
      if (typeof stored === 'string') {
        const current = LEGACY_ACCENTS.get(stored) ?? stored;
        if (ACCENTS.some(option => option.value === current)) {
          this.accent = current;
        }
      }
      const height = all['tabHeight'] !== undefined ? all['tabHeight'] : DEFAULT_TAB_HEIGHT;
      if (typeof height === 'number' && TAB_HEIGHTS.includes(height)) {
        this.tabHeight = height;
      }
      const storedMineSidebarWidth = all['mineSidebarWidth'] !== undefined ? all['mineSidebarWidth'] : 0;
      if (typeof storedMineSidebarWidth === 'number' && Number.isFinite(storedMineSidebarWidth) && storedMineSidebarWidth >= MINE_SIDEBAR_WIDTH_MIN_COMPACT) {
        this.mineSidebarWidth = clampMineSidebarWidth(storedMineSidebarWidth, MINE_SIDEBAR_WIDTH_MIN_COMPACT, MINE_SIDEBAR_WIDTH_MAX);
        this.mineSidebarCustomWidthSet = true;
      }
      const storedShortProgress = all['shortsProgressV1'] !== undefined ? all['shortsProgressV1'] : '';
      if (typeof storedShortProgress === 'string' && storedShortProgress.length > 0) {
        this.shortProgressCache.restore(storedShortProgress);
      }
      const storedIcon = all['appIcon'] !== undefined ? all['appIcon'] : DEFAULT_APP_ICON_ID;
      if (this.appIconApplySeq === 0 && typeof storedIcon === 'string') {
        const normalizedIcon = normalizeAppIconId(storedIcon);
        this.appIconId = normalizedIcon;
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (context) {
          syncSavedAppIconOnLaunch(context, normalizedIcon, () => this.appIconApplySeq !== 0).catch(() => {});
        }
      }
      const bridgeCtx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (bridgeCtx) {
        const bcfg = await BridgePreferences.load(bridgeCtx);
        this.bridgeEnabled = bcfg.enabled;
        this.bridgeUrl = bcfg.serverUrl;
        this.bridgeToken = bcfg.token;
        this.bridgeProxyMedia = bcfg.proxyMedia;
        this.bridgeMaxHeight = bcfg.maxHeight;
        this.draftSshHost = bcfg.sshHost || extractHostFromBridgeUrl(bcfg.serverUrl);
        this.draftSshUser = bcfg.sshUser || 'root';
        this.draftSshPassword = bcfg.sshPassword || '';
        const tcfg = await TranslationPreferences.load(bridgeCtx);
        this.syncTranslationDraft(tcfg);
        await QtubeQidService.init(bridgeCtx).catch(() => {});
        if (!OnboardingPreferences.isLoaded()) {
          await OnboardingPreferences.load(bridgeCtx).catch(() => {});
        }
        // Defer non-critical background cloud health/summary probes past first paint.
        setTimeout(() => {
          if (QtubeQidService.isSignedIn()) {
            this.refreshQidCloudServerSummary(false).catch(() => {});
          }
          if (bcfg.serverUrl && bcfg.token.length >= 16) {
            RemoteBridgeClient.testConnection(bcfg.serverUrl, bcfg.token).then(st => {
              if (st.vault) {
                this.bridgeVault = st.vault;
              }
              if (st.version) {
                this.evaluateBridgeApiVersion(st.version, st.otaCapable, bcfg.enabled);
              }
            }).catch(() => {});
          }
        }, 1200);
      }
    } catch (_) {
      // An unavailable preferences store leaves the default palette in place.
    }
  }

  private async storeSetting(key: string, value: string | boolean | number): Promise<void> {
    this.settingsMessage = '';
    try {
      const store = await this.ensureAppearance();
      await store.put(key, value);
      await store.flush();
    } catch (_) {
      this.settingsMessage = tr('本次设置已生效，暂时无法保存', this.uiLocale);
    }
  }

  private formatAudioDelayMs(ms: number): string {
    const rounded = Math.round(ms);
    if (rounded > 0) {
      return '+' + rounded.toString() + ' ms';
    }
    return rounded.toString() + ' ms';
  }

  private audioOutputRouteLabel(): string {
    if (this.audioOutputRoute === 'bt_a2dp' || this.audioOutputRoute === 'bt_sco') {
      return tr('蓝牙耳机', this.uiLocale);
    }
    if (this.audioOutputRoute === 'nearlink') {
      return tr('星闪耳机', this.uiLocale);
    }
    if (this.audioOutputRoute === 'wired') {
      return tr('有线耳机', this.uiLocale);
    }
    return tr('扬声器', this.uiLocale);
  }

  private adjustAudioDelayMs(delta: number): void {
    const next = clampManualAudioDelayMs(this.audioDelayMs + delta);
    if (next === this.audioDelayMs) {
      return;
    }
    this.audioDelayMs = next;
    AudioSyncManager.refreshSettings(this.bluetoothAutoSync, next);
    this.storeSetting('audioDelayMs', next);
  }

  private resetAudioDelayMs(): void {
    if (this.audioDelayMs === 0) {
      return;
    }
    this.audioDelayMs = 0;
    AudioSyncManager.refreshSettings(this.bluetoothAutoSync, 0);
    this.storeSetting('audioDelayMs', 0);
  }

  private resetFeedsForLocaleChange(): void {
    this.lastEffectiveYouTubeLocale = youtubeLocaleParams();
    this.homeGeneration++;
    this.stopChipTimer();
    this.resetHomeSource();
    this.homeCards = [];
    this.recentHomeShownIds.clear();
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

  private onUiLocaleChanged(): void {
    if (!this.initialFeedBootstrapped || this.contentLanguage) {
      return;
    }
    const nextLocale = youtubeLocaleParams();
    if (nextLocale === this.lastEffectiveYouTubeLocale) {
      return;
    }
    this.resetFeedsForLocaleChange();
  }

  private activeContentRegionLabel(): string {
    const label = CONTENT_REGIONS.find(choice => choice.value === this.contentRegion)?.label ?? '跟随系统';
    return tr(label, this.uiLocale);
  }

  @Builder
  contentRegionMenu() {
    Menu() {
      ForEach(CONTENT_REGIONS, (choice: SettingChoice) => {
        MenuItem({ content: tr(choice.label, this.uiLocale) })
          .selectIcon(true)
          .selected(this.contentRegion === choice.value)
          .onClick(() => this.chooseLocale(false, choice.value))
      }, (choice: SettingChoice) => choice.value || 'system')
    }
  }

  @Builder
  contentRegionPickerRow() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
      Row({ space: 12 }) {
        this.qmartRowIconBadge($r('sys.symbol.translate'))
        Text(tr('内容地区', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
        Row({ space: 6 }) {
          Text(this.activeContentRegionLabel())
            .fontSize(14).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(14).fontColor([MUTED])
        }.constraintSize({ maxWidth: '55%' }).flexShrink(1)
      }.width('100%').alignItems(VerticalAlign.Center)
    }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .backgroundColor(SETTINGS_CARD)
      .borderRadius(18)
      .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      .accessibilityText(tr('内容地区', this.uiLocale) + ' · ' + this.activeContentRegionLabel())
      .bindMenu(this.contentRegionMenu())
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
    this.resetFeedsForLocaleChange();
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
      const isDark = choice === 'dark'
        ? true
        : (choice === 'light' ? false : context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      AppStorage.setOrCreate('qtubeResolvedDark', isDark);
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

  private async chooseGlassIntensity(intensity: GlassIntensity): Promise<void> {
    const normalized = normalizeGlassIntensity(intensity);
    if (this.glassIntensity === normalized) {
      return;
    }
    this.glassIntensity = normalized;
    this.appearanceMessage = '';
    try {
      const store = await this.ensureAppearance();
      await store.put('glassIntensity', normalized);
      await store.flush();
    } catch (_) {
      this.appearanceMessage = tr('沉浸光感设置本次有效，暂时无法保存', this.uiLocale);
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
    this.homeChipsPopupOpen = false;
    this.activeTab = index;
    QmartBugSdk.addBreadcrumb('nav', 'Tab ' + index.toString());
    if (index === 1) {
      this.loadShortsCache();
      if (isNativeApiMode()) {
        if (this.shortsCards.length < SHORTS_INITIAL_COUNT || Date.now() - this.shortsBridgeLoadedAt > 5 * 60 * 1000) {
          this.loadShortsList(false, false);
        }
      } else if (this.shortsCards.length < SHORTS_INITIAL_COUNT) {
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

  private handleFloatingTabTap(index: number): void {
    this.homeTabTapped(index);
    if (this.activeTab !== index) {
      this.switchTab(index);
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

  private prefetchDockedShortsComments(ids: string[]): void {
    if (!this.isShortsSideRailMode() || !isNativeApiMode() || this.shortsBridgeFallbackWeb || this.inBackground) {
      return;
    }
    const locale = parseBridgeLocale(youtubeLocaleParams());
    for (let i = 0; i < ids.length; i++) {
      RemoteBridgeClient.prefetchComments(ids[i], locale.hl, locale.gl);
    }
  }

  private preloadUpcomingShorts(): void {
    if (!isNativeApiMode() || this.shortsBridgeFallbackWeb) {
      return;
    }
    if (this.inBackground) {
      if (this.watchParams?.shorts) {
        const start = Math.max(0, this.shortsIndex + 1);
        const warmLimit = this.watchSystemPip ? 3 : 2;
        const warmBytes = this.watchSystemPip ? 512 * 1024 : 256 * 1024;
        const upcoming = this.shortsHistory.slice(start, start + warmLimit).map(item => item.id);
        if (upcoming.length > 0) {
          ShortsPreloader.warmManifestsOnly(upcoming, this.watchParams.id, warmLimit, warmBytes);
        }
        if (this.unplayedShortCount() < 4) {
          this.replenishBridgeShorts(this.shortsGeneration);
        }
      }
      return;
    }
    const profile = ShortsPreloader.getProfile();
    const windowSize = profile.manifestWindow;
    if (windowSize <= 0) {
      return;
    }
    if (this.watchParams?.shorts) {
      const start = Math.max(0, this.shortsIndex + 1);
      const upcoming = this.shortsHistory.slice(start, start + windowSize).map(item => item.id);
      if (upcoming.length > 0) {
        ShortsPreloader.preloadIds(upcoming, this.watchParams.id);
        this.prefetchDockedShortsComments(upcoming.slice(0, 2));
      }
      if (this.unplayedShortCount() < Math.max(7, windowSize + 3)) {
        this.replenishBridgeShorts(this.shortsGeneration);
      }
    } else if (this.activeTab === 1 && this.shortsCards.length > 0) {
      const gridIds = this.shortsCards.slice(0, Math.min(12, windowSize)).map(card => card.id);
      ShortsPreloader.preloadIds(gridIds);
    }
  }

  private seedBridgeShortsQueue(activeId: string): void {
    ShortsPreloader.prioritize(activeId);
    const pool = this.listShorts();
    const startIdx = pool.findIndex(c => c.id === activeId);
    const ordered: HomeCard[] = startIdx >= 0
      ? pool.slice(startIdx + 1).concat(pool.slice(0, startIdx))
      : pool;
    for (let i = 0; i < ordered.length; i++) {
      const c = ordered[i];
      if (!c.id || c.id === activeId || this.queuedShorts.has(c.id)) {
        continue;
      }
      this.queuedShorts.add(c.id);
      this.shortsHistory.push({ id: c.id, title: c.title, kids: false, shorts: true });
    }
    const minBuffer = Math.max(6, ShortsPreloader.getProfile().manifestWindow + 2);
    if (this.unplayedShortCount() < minBuffer) {
      this.replenishBridgeShorts(this.shortsGeneration);
    }
  }

  private async replenishBridgeShorts(generation: number, advanceAfter: boolean = false): Promise<void> {
    if (!isNativeApiMode() || this.shortsBridgeFallbackWeb || !this.watchParams?.shorts) {
      if (advanceAfter && generation === this.shortsGeneration) {
        this.shortsBusy = false;
      }
      return;
    }
    if (this.bridgeShortsFetching && !advanceAfter) {
      return;
    }
    this.bridgeShortsFetching = true;
    try {
      const hidden = await this.loadHiddenFilterState();
      const progressStore = this.ensureProgressStore();
      const locale = parseBridgeLocale(youtubeLocaleParams());
      let page = await RemoteBridgeClient.fetchShortsFeedPage(locale.hl, locale.gl, false, true);
      let cards = page.cards;
      this.shortsHasMore = page.hasMore;
      if (generation !== this.shortsGeneration || !this.watchParams?.shorts) {
        return;
      }
      const markWatchedInBatch = async (incoming: HomeCard[]): Promise<void> => {
        if (!progressStore || !incoming.length) {
          return;
        }
        const unchecked = incoming.map((c: HomeCard) => c.id).filter((id: string) =>
          !!id && !this.queuedShorts.has(id) && !this.checkedShorts.has(id) && !this.playedShorts.has(id));
        if (!unchecked.length) {
          return;
        }
        try {
          const seen = await progressStore.watchedIds(unchecked);
          seen.forEach((id: string) => this.playedShorts.add(id));
          unchecked.forEach((id: string) => this.checkedShorts.add(id));
          this.trimSetCap(this.playedShorts, MAX_SHORT_TRACKING);
          this.trimSetCap(this.checkedShorts, MAX_SHORT_TRACKING);
        } catch (_) {}
      };
      const appendCards = (incoming: HomeCard[]): number => {
        let firstAdded = -1;
        const existingCardIds = new Set(this.shortsCards.map(c => c.id));
        const newGridCards: HomeCard[] = [];
        for (let i = 0; i < incoming.length; i++) {
          const c = incoming[i];
          if (!c.id || this.isCardHidden(c, hidden)) continue;
          if (!existingCardIds.has(c.id)) {
            existingCardIds.add(c.id);
            newGridCards.push(c);
          }
          if (this.queuedShorts.has(c.id) || this.playedShorts.has(c.id)) {
            continue;
          }
          this.queuedShorts.add(c.id);
          this.shortsHistory.push({ id: c.id, title: c.title, kids: false, shorts: true });
          if (firstAdded < 0) {
            firstAdded = this.shortsHistory.length - 1;
          }
        }
        if (newGridCards.length > 0) {
          this.shortsCards = this.shortsCards.concat(newGridCards);
          this.syncShortsDataSource();
          this.cacheShortsCards();
          this.refreshVisibleCardProgress(newGridCards);
        }
        return firstAdded;
      };
      await markWatchedInBatch(cards);
      if (generation !== this.shortsGeneration || !this.watchParams?.shorts) {
        return;
      }
      let firstAddedIndex = appendCards(cards);
      if (firstAddedIndex < 0 && advanceAfter) {
        // Retry once with refresh=true so continuous background/PiP Shorts playback keeps pulling fresh clips.
        page = await RemoteBridgeClient.fetchShortsFeedPage(locale.hl, locale.gl, true, false);
        cards = page.cards;
        this.shortsHasMore = page.hasMore;
        if (generation !== this.shortsGeneration || !this.watchParams?.shorts) {
          return;
        }
        await markWatchedInBatch(cards);
        if (generation !== this.shortsGeneration || !this.watchParams?.shorts) {
          return;
        }
        firstAddedIndex = appendCards(cards);
      }
      if (advanceAfter) {
        this.shortsBusy = false;
        if (firstAddedIndex >= 0) {
          this.activateShort(this.shortsHistory[firstAddedIndex], firstAddedIndex);
        } else if ((this.inBackground || this.watchSystemPip) && this.shortsHistory.length > 1) {
          const wrapIndex = (Math.max(0, this.shortsIndex) + 1) % this.shortsHistory.length;
          this.activateShort(this.shortsHistory[wrapIndex], wrapIndex);
        } else {
          this.shortsError = true;
          if (!this.inBackground) {
            this.getUIContext().getPromptAction().showToast({ message: tr('暂时没有新的 Shorts，请稍后再试', this.uiLocale) });
          }
        }
      } else {
        this.queueShortWarmup();
        this.preloadUpcomingShorts();
      }
    } catch (err) {
      hilog.warn(0x0, 'QtubeBridge', 'Bridge shorts replenish error: %{public}s', String((err as Error)?.message || err));
      if (advanceAfter && generation === this.shortsGeneration) {
        this.shortsBusy = false;
        this.shortsError = true;
        if (!this.inBackground) {
          this.getUIContext().getPromptAction().showToast({ message: tr('暂时没有新的 Shorts，请稍后再试', this.uiLocale) });
        }
      }
    } finally {
      this.bridgeShortsFetching = false;
    }
  }

  private loadShorts(): void {
    if (!this.watchParams?.shorts || this.inBackground) {
      return;
    }
    if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
      if (this.unplayedShortCount() < 5) {
        this.replenishBridgeShorts(this.shortsGeneration);
      }
      return;
    }
    if (!this.shortsAttached) {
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
      if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
        this.preloadUpcomingShorts();
      }
      return true;
    }
    if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
      this.shortsBusy = true;
      this.shortsError = false;
      this.replenishBridgeShorts(++this.shortsGeneration, true);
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
    AppStorage.setOrCreate('qtubeVodPlaybackActive', false);
    ShortsPreloader.resume();
    const isLocallyCached = Boolean(ShortsPreloader.getReadyLocalFiles(item.id, false));
    // Yield competing background Shorts disk downloads whenever the active Short is not cached locally
    // on flash so 100% of phone & VPS bandwidth serves the active Short first; watchPlaybackReady() resumes on frame 1.
    ShortsPreloader.prioritize(item.id, !isLocallyCached);
    this.shortProgressCache.getAndTouch(item.id);
    const current = this.watchParams?.shorts ? this.watchParams : undefined;
    const prevKey = this.watchSurfaceKey;
    const goingBack = index < this.shortsIndex;
    this.shortsIndex = index;
    const minimized = this.watchMinimized;
    this.shortsCounts = this.shortMetrics.get(item.id);
    this.presentWatch(item, false, this.watchSystemPip, false, minimized);
    this.prefetchDockedShortsComments([item.id]);
    // Only retain current as shortsPast when its surface key matches in-place demotion (never spawn a fresh NWeb for past).
    const canDemoteInPlace = !goingBack && !this.watchSystemPip && !this.watchMinimized && !this.inBackground &&
      current !== undefined && current.id !== item.id && prevKey === this.shortSurfaceKey(current);
    this.shortsPast = canDemoteInPlace ? current : undefined;
    this.shortsStandby = undefined;
    this.shortsSliding = false;
    this.shortsDragging = false;
    this.shortsDragOffset = 0;
    if (isLocallyCached || this.inBackground || this.watchSystemPip) {
      this.preloadUpcomingShorts();
    }
    if (prefetch) {
      this.prefetchShorts(this.shortsGeneration);
    }
  }

  private queueShortWarmup(): void {
    const allowWarmup = isNativeApiMode() && !this.shortsBridgeFallbackWeb;
    if (!this.inBackground && !this.watchMinimized && !this.watchSystemPip && !this.shortsSliding &&
      this.watchParams?.shorts && this.watchParams.id === this.shortReadyId && allowWarmup) {
      const next = this.shortsHistory[this.nextShortForwardIndex()];
      if (next && next.id !== this.shortsStandby?.id && next.id !== this.watchParams.id) {
        this.shortsStandby = next;
        hilog.info(0, 'QtubeShorts', 'Scheduled next media warmup id=%{public}s', next.id);
      }
      this.preloadUpcomingShorts();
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
      if (seen.has(card.id) || this.isCardHidden(card)) {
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
            .padding({ top: this.topSafeInset() + this.headerBarHeight() + 16, bottom: this.feedBottomReserve(20) })
        } else {
          Grid(this.shortsScroller) {
            LazyForEach(this.shortsDataSource, (card: HomeCard) => {
              GridItem() {
                VideoCardView({
                  card: card,
                  aspect: SHORTS_THUMBNAIL_ASPECT,
                  firstTvCard: false,
                  compactShort: true,
                  watchProgress: this.cardProgressMap[card.id] ?? 0,
                  canDismiss: true,
                  onOpen: () => this.openHomeCard(card),
                  onDismiss: () => this.dismissVideoCard(card),
                  onMuteChannel: () => this.muteVideoChannel(card)
                })
              }.align(Alignment.Top)
            }, (card: HomeCard) => card.id + '|' + card.title + '|' + card.duration +
              '|' + (card.shorts ? '1' : '0') +
              '|p' + Math.round((this.cardProgressMap[card.id] ?? 0) * 100).toString())
          }.columnsTemplate('1fr '.repeat(this.shortsColumnCount()).trim())
            .columnsGap(SHORTS_GRID_GAP).rowsGap(14).cachedCount(2)
            .width('100%').height('100%')
            .padding({ left: SHORTS_GRID_INSET, right: SHORTS_GRID_INSET, top: this.topSafeInset() + this.headerBarHeight() + 6, bottom: this.feedBottomReserve(24) })
            .scrollBar(BarState.Off)
            .linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())
            .onReachEnd(() => {
              if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
                if (this.shortsCards.length > 0 && this.shortsHasMore) {
                  this.loadShortsList(false, true);
                }
              } else {
                this.loadShortsList();
              }
            })
        }
      }.width('100%').height('100%').onRefreshing(() => this.loadShortsList(true))
      if (!this.shortsListLoading && !this.shortsRefreshing && this.shortsHasMore &&
        this.shortsCards.length > 0 && this.shortsCards.length < SHORTS_INITIAL_COUNT && !this.inBackground) {
        Button(tr('加载更多', this.uiLocale))
          .fontSize(13).fontColor(SURFACE).backgroundColor(this.accent)
          .height(34).borderRadius(17).padding({ left: 16, right: 16 })
          .margin({ bottom: this.feedBottomReserve(12) })
          .onClick(() => this.loadShortsList(false, true))
      }
      if (this.shortsListLoading && !this.shortsRefreshing && this.listShorts().length && !this.inBackground) {
        LoadingProgress().width(24).height(24).color(this.accent).margin({ bottom: this.feedBottomReserve(10) })
          .hitTestBehavior(HitTestMode.None)
      }
    }.width('100%').height('100%')
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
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

  private async loadShortsViaBridge(refresh: boolean, more: boolean = false): Promise<boolean> {
    if (more && !this.shortsHasMore) {
      return true;
    }
    const generation = ++this.shortsRefreshGeneration;
    this.shortsListRefreshActive = refresh;
    this.shortsRefreshing = refresh;
    this.shortsListLoading = true;
    this.shortsListError = false;
    try {
      const hidden = await this.loadHiddenFilterState();
      const progressStore = this.ensureProgressStore();
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const filterPageCards = async (rawIncoming: HomeCard[], isMorePage: boolean): Promise<HomeCard[]> => {
        const rawCards = rawIncoming.filter((c: HomeCard) => !this.isCardHidden(c, hidden));
        let filtered = rawCards;
        if (this.homeHideWatched && progressStore && rawCards.length > 0) {
          try {
            const watchedList = await progressStore.watchedIds(rawCards.map((c: HomeCard) => c.id));
            if (watchedList.length > 0) {
              const watchedSet = new Set<string>(watchedList);
              const unwatched = rawCards.filter((c: HomeCard) => !watchedSet.has(c.id));
              if (isMorePage || unwatched.length >= 6) {
                filtered = unwatched;
              } else if (unwatched.length > 0) {
                filtered = unwatched.concat(rawCards.filter((c: HomeCard) => watchedSet.has(c.id)));
              }
            }
          } catch (_) {}
        }
        return filtered;
      };
      const page = await RemoteBridgeClient.fetchShortsFeedPage(locale.hl, locale.gl, refresh, more);
      let cards = await filterPageCards(page.cards, more);
      if (generation !== this.shortsRefreshGeneration || this.inBackground) {
        return true;
      }
      this.shortsHasMore = page.hasMore;
      this.shortsBridgeLoadedAt = Date.now();
      if (refresh) {
        // Stop pull-to-refresh spinner immediately once the primary page finishes,
        // letting any wide-screen top-up continue cleanly under the footer loader.
        this.shortsRefreshing = false;
        this.shortsListRefreshActive = false;
      }
      if (cards.length > 0) {
        if (more && !refresh && this.shortsCards.length > 0) {
          const seen = new Set(this.shortsCards.map(c => c.id));
          const additional = cards.filter(c => !seen.has(c.id));
          if (additional.length > 0) {
            this.shortsCards = this.shortsCards.concat(additional);
            this.syncShortsDataSource();
            this.cacheShortsCards();
            this.refreshVisibleCardProgress(additional);
          } else if (!page.hasMore) {
            this.shortsHasMore = false;
          }
        } else {
          this.shortsCards = cards;
          this.syncShortsDataSource();
          this.cacheShortsCards();
          this.refreshVisibleCardProgress(cards);
        }
        // Start warming & disk-caching primary page Shorts right away before any wide-screen top-up fetch.
        if (!more && !this.inBackground && !this.watchParams?.shorts && this.activeTab === 1) {
          const windowSize = ShortsPreloader.getProfile().manifestWindow;
          const initialPreload = this.shortsCards.slice(0, Math.min(6, Math.max(3, windowSize))).map(c => c.id);
          ShortsPreloader.preloadIds(initialPreload);
        }
      }
      // On wide/foldable displays (4-8 columns), 8-12 cards fit inside a single viewport without scrolling,
      // preventing onReachEnd from firing. Auto-top-up up to 2 pages so initial grid fills past the fold (>=24 cards).
      if (!more && this.shortsHasMore && this.shortsCards.length > 0 && this.shortsCards.length < SHORTS_INITIAL_COUNT) {
        for (let topUp = 0; topUp < 2 && this.shortsHasMore && this.shortsCards.length < SHORTS_INITIAL_COUNT; topUp++) {
          if (generation !== this.shortsRefreshGeneration || this.inBackground) {
            break;
          }
          try {
            const extraPage = await RemoteBridgeClient.fetchShortsFeedPage(locale.hl, locale.gl, false, true);
            const extraFiltered = await filterPageCards(extraPage.cards, true);
            if (generation !== this.shortsRefreshGeneration || this.inBackground) {
              break;
            }
            this.shortsHasMore = extraPage.hasMore;
            const seen = new Set(this.shortsCards.map(c => c.id));
            const additional = extraFiltered.filter(c => !seen.has(c.id));
            if (additional.length > 0) {
              this.shortsCards = this.shortsCards.concat(additional);
              this.syncShortsDataSource();
              this.cacheShortsCards();
              this.refreshVisibleCardProgress(additional);
            } else {
              break;
            }
          } catch (_) {
            break;
          }
        }
      }
      this.shortsListLoading = false;
      this.shortsRefreshing = false;
      this.shortsListRefreshActive = false;
      if (cards.length > 0 && !this.inBackground && !this.watchParams?.shorts && this.activeTab === 1) {
        const windowSize = ShortsPreloader.getProfile().manifestWindow;
        const preloadBatch = (more ? cards : this.shortsCards).slice(0, Math.min(6, Math.max(3, windowSize))).map(c => c.id);
        ShortsPreloader.preloadIds(preloadBatch);
      }
      return more ? true : cards.length > 0;
    } catch (err) {
      hilog.warn(0x0, 'QtubeBridge', 'Shorts bridge fallback: %{public}s', String((err as Error)?.message || err));
      if (generation === this.shortsRefreshGeneration) {
        this.shortsListLoading = false;
        this.shortsRefreshing = false;
        this.shortsListRefreshActive = false;
      }
      return false;
    }
  }

  private async loadShortsList(refresh: boolean = false, more: boolean = false, skipApiFallback: boolean = false): Promise<void> {
    if (this.inBackground || this.activeTab !== 1 || this.watchParams?.shorts ||
      (this.shortsListLoading && (!refresh || this.shortsListRefreshActive))) {
      if (refresh && !this.shortsListRefreshActive) {
        this.shortsRefreshing = false;
      }
      return;
    }
    if (isNativeApiMode() && !skipApiFallback) {
      if (refresh) {
        this.shortsHasMore = true;
      }
      this.shortsBridgeFallbackWeb = false;
      const ok = await this.loadShortsViaBridge(refresh, more);
      if (ok || this.inBackground || more) {
        return;
      }
      if (refresh && this.shortsCards.length > 0) {
        // Keep cached Shorts instead of launching a silent 16s hidden WebView fallback spinner.
        this.shortsRefreshing = false;
        this.shortsListRefreshActive = false;
        try {
          this.getUIContext().getPromptAction().showToast({ message: tr('暂时没有新的 Shorts，请稍后再试', this.uiLocale) });
        } catch (_) {}
        return;
      }
      this.shortsBridgeFallbackWeb = true;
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
    if (!this.watchParams?.shorts || this.inBackground) {
      return;
    }
    if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
      this.preloadUpcomingShorts();
      return;
    }
    if (!this.shortsAttached || this.shortsPrefetchGeneration === generation) {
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
    this.lastEffectiveYouTubeLocale = youtubeLocaleParams();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const generation = this.homeGeneration;
    if (!this.homeCache) {
      this.homeCache = new HomeCache(context);
      this.thumbnails = new HomeThumbnails(context.cacheDir);
      this.loadShortsCache();
    }
    try {
      // Do not block first cached home paint on full thumbnail-directory scan; hydrate thumbnails in background.
      this.thumbnails?.ready().catch(() => {});
      await this.loadHiddenFilterState();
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
    if (AppStorage.get<boolean>('videoLinkCacheOnly') === true || this.inBackground) {
      this.homeLoading = false;
      this.homeFetching = false;
    } else if (isNativeApiMode()) {
      this.homeBridgeFallbackWeb = false;
      this.homeFetching = true;
      this.refreshHomeViaBridge(generation, false).then((ok: boolean) => {
        if (!ok && generation === this.homeGeneration && !this.inBackground) {
          if (this.homeCards.length > 0) {
            this.finishHome();
          } else {
            this.homeBridgeFallbackWeb = true;
            this.recreateHomeWeb();
            this.scheduleHome(generation, 0, 700);
          }
        }
      });
    } else {
      this.homeBridgeFallbackWeb = true;
      this.homeFetching = true;
      this.recreateHomeWeb();
      this.scheduleHome(generation, 0, 1000);
    }
  }

  private showHome(snapshot: HomeSnapshot): void {
    const cards = snapshot.cards
      .filter((card: HomeCard) => !this.isCardHidden(card))
      .map((card: HomeCard): HomeCard => ({
        id: card.id, title: card.title, author: card.author, stats: card.stats, duration: card.duration,
        shorts: card.shorts, avatar: card.avatar, image: this.thumbnails?.cached(card) || card.image,
        feedbackToken: card.feedbackToken, dontRecommendToken: card.dontRecommendToken
      }));
    this.homeCards = cards;
    this.homeDataSource.replaceAll(cards);
    this.syncShortsDataSource();
    this.rememberShownHomeCards(cards);
    this.refreshVisibleCardProgress(cards);
    this.thumbnails?.pin(cards.map(c => c.id));
    if (snapshot.labels.length > 0) {
      const visibleLabels = snapshot.labels.filter((label: string) => !/custom\s*feed|自定义信息流|自訂動態消息/i.test(label));
      if (visibleLabels.length > 0) {
        this.chips = visibleLabels.map((label: string): FeedChip => ({ label: label, selected: false }));
        const allLabel = visibleLabels.find((l: string) => isAllChipLabel(l)) ?? visibleLabels[0];
        this.selectedChip = (this.requestedChip && visibleLabels.includes(this.requestedChip)) ? this.requestedChip : allLabel;
      }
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
    this.recentHomeShownIds.clear();
    this.stopChipTimer();
    this.resetHomeSource();
    this.selectedChip = label;
    const isAllChip = isAllChipLabel(label) || label === this.chips[0]?.label;
    this.requestedChip = isAllChip ? '' : label;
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
      if (isNativeApiMode()) {
        this.homeBridgeFallbackWeb = false;
        this.refreshHomeViaBridge(generation, false).then((ok: boolean) => {
          if (!ok && generation === this.homeGeneration && !this.inBackground) {
            this.finishHome(this.homeCards.length ? tr('暂时无法刷新，已保留本地内容。', this.uiLocale) : tr('暂时无法加载首页。', this.uiLocale));
          }
        });
        return;
      }
      this.homeBridgeFallbackWeb = true;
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

  private ensureProgressStore(): PlaybackProgress | undefined {
    if (!this.shortsProgress) {
      try {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        if (context) {
          this.shortsProgress = new PlaybackProgress(context);
        }
      } catch (_) {
        return undefined;
      }
    }
    return this.shortsProgress;
  }

  private async loadHiddenFilterState(): Promise<HiddenFilterState> {
    const store = this.ensureProgressStore();
    if (!store) {
      return this.hiddenFilterState;
    }
    try {
      this.hiddenFilterState = await store.readHiddenState();
    } catch (_) {
      // Preserve in-memory hidden filter state if SQLite is momentarily unavailable.
    }
    return this.hiddenFilterState;
  }

  private isCardHidden(card: HomeCard, state: HiddenFilterState = this.hiddenFilterState): boolean {
    if (!card.id) {
      return true;
    }
    if (state.hiddenVideoIds.has(card.id)) {
      return true;
    }
    const ch = (card.author || '').trim().toLowerCase();
    if (ch && state.mutedChannels.has(ch)) {
      return true;
    }
    return false;
  }

  private rememberShownHomeCards(cards: HomeCard[]): void {
    for (let i = 0; i < cards.length; i++) {
      const id = cards[i].id;
      if (id) {
        this.recentHomeShownIds.delete(id);
        this.recentHomeShownIds.add(id);
      }
    }
    this.trimSetCap(this.recentHomeShownIds, 300);
  }

  private refreshVisibleCardProgress(extraCards?: HomeCard[]): void {
    const store = this.ensureProgressStore();
    if (!store) {
      return;
    }
    const idsSet = new Set<string>();
    const collect = (list?: HomeCard[]): void => {
      if (!list) {
        return;
      }
      for (let i = 0; i < list.length; i++) {
        if (list[i].id) {
          idsSet.add(list[i].id);
        }
      }
    };
    collect(this.homeCards);
    collect(this.shortsCards);
    collect(extraCards);
    const ids = Array.from(idsSet);
    if (!ids.length) {
      return;
    }
    const seq = ++this.homeProgressReadSeq;
    store.readProgressMap(ids).then((map: Map<string, number>) => {
      if (seq !== this.homeProgressReadSeq) {
        return;
      }
      const next: Record<string, number> = {};
      map.forEach((val: number, key: string) => {
        next[key] = val;
      });
      this.cardProgressMap = next;
    }).catch(() => {});
  }

  private onHistoryRevisionChanged(): void {
    this.refreshVisibleCardProgress();
  }

  private dismissVideoCard(card: HomeCard): void {
    if (!card.id) {
      return;
    }
    this.hiddenFilterState.hiddenVideoIds.add(card.id);
    this.ensureProgressStore()?.hideVideo(card.id, card.author || '').catch(() => {});
    const nextHome = this.homeCards.filter((c: HomeCard) => c.id !== card.id);
    if (nextHome.length !== this.homeCards.length) {
      this.homeCards = nextHome;
      this.homeDataSource.removeWhere((c: HomeCard) => c.id === card.id);
      const cacheSnapshot: HomeSnapshot = {
        cards: nextHome,
        labels: this.chips.map((c: FeedChip) => c.label),
        officialChannel: this.publicFallback,
        hasMore: !this.exhaustedHome
      };
      this.homeCache?.replace(this.localizedCacheKey(this.homeKey), cacheSnapshot).catch(() => {});
    }
    const nextShorts = this.shortsCards.filter((c: HomeCard) => c.id !== card.id);
    if (nextShorts.length !== this.shortsCards.length) {
      this.shortsCards = nextShorts;
      this.cacheShortsCards();
    }
    this.syncShortsDataSource();
    if (card.feedbackToken) {
      RemoteBridgeClient.interactFeedback(card.feedbackToken).catch(() => {});
    }
    try {
      this.getUIContext().getPromptAction().showToast({ message: tr('已隐藏该视频', this.uiLocale) });
    } catch (_) {}
  }

  private muteVideoChannel(card: HomeCard): void {
    const channelName = (card.author || '').trim();
    const channelKey = channelName.toLowerCase();
    if (channelKey) {
      this.hiddenFilterState.mutedChannels.add(channelKey);
      this.ensureProgressStore()?.muteChannel(channelName).catch(() => {});
    } else if (card.id) {
      this.hiddenFilterState.hiddenVideoIds.add(card.id);
      this.ensureProgressStore()?.hideVideo(card.id, '').catch(() => {});
    }
    const keepCard = (c: HomeCard): boolean => {
      if (c.id === card.id) {
        return false;
      }
      if (channelKey && (c.author || '').trim().toLowerCase() === channelKey) {
        return false;
      }
      return true;
    };
    const nextHome = this.homeCards.filter(keepCard);
    if (nextHome.length !== this.homeCards.length) {
      this.homeCards = nextHome;
      this.homeDataSource.removeWhere((c: HomeCard) => !keepCard(c));
      const cacheSnapshot: HomeSnapshot = {
        cards: nextHome,
        labels: this.chips.map((c: FeedChip) => c.label),
        officialChannel: this.publicFallback,
        hasMore: !this.exhaustedHome
      };
      this.homeCache?.replace(this.localizedCacheKey(this.homeKey), cacheSnapshot).catch(() => {});
    }
    const nextShorts = this.shortsCards.filter(keepCard);
    if (nextShorts.length !== this.shortsCards.length) {
      this.shortsCards = nextShorts;
      this.cacheShortsCards();
    }
    this.syncShortsDataSource();
    const token = card.dontRecommendToken || card.feedbackToken || '';
    if (token) {
      RemoteBridgeClient.interactFeedback(token).catch(() => {});
    }
    try {
      this.getUIContext().getPromptAction().showToast({ message: tr('已减少推荐该频道', this.uiLocale) });
    } catch (_) {}
  }

  private async refreshHomeViaBridge(generation: number, forceRefresh: boolean = true): Promise<boolean> {
    const requestedKey = this.homeKey;
    const requestedChip = this.requestedChip;
    try {
      const hidden = await this.loadHiddenFilterState();
      const progressStore = this.ensureProgressStore();
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const snapshot = await RemoteBridgeClient.fetchHomeFeed(locale.hl, locale.gl, requestedChip, forceRefresh, false);
      if (generation !== this.homeGeneration || this.inBackground) {
        return true;
      }
      if (snapshot.cards.length > 0) {
        const seenRaw = new Set<string>();
        const freshPool: HomeCard[] = [];
        const repeatUnwatchedPool: HomeCard[] = [];
        const watchedFallbackPool: HomeCard[] = [];
        const prevShown = forceRefresh ? new Set<string>(this.recentHomeShownIds) : new Set<string>();

        const classifyBatch = async (batch: HomeCard[]): Promise<void> => {
          const candidates: HomeCard[] = [];
          for (let i = 0; i < batch.length; i++) {
            const c = batch[i];
            if (!c.id || seenRaw.has(c.id) || this.isCardHidden(c, hidden)) {
              continue;
            }
            seenRaw.add(c.id);
            candidates.push(c);
          }
          if (!candidates.length) {
            return;
          }
          let watchedSet = new Set<string>();
          if (this.homeHideWatched && progressStore) {
            try {
              const wIds = await progressStore.watchedIds(candidates.map((c: HomeCard) => c.id));
              watchedSet = new Set<string>(wIds);
            } catch (_) {}
          }
          for (let i = 0; i < candidates.length; i++) {
            const c = candidates[i];
            if (watchedSet.has(c.id)) {
              watchedFallbackPool.push(c);
            } else if (forceRefresh && prevShown.has(c.id)) {
              repeatUnwatchedPool.push(c);
            } else {
              freshPool.push(c);
            }
          }
        };

        await classifyBatch(snapshot.cards);
        let hasMore = snapshot.hasMore !== false;
        if (this.homeHideWatched && freshPool.length < 14 && hasMore) {
          for (let backfill = 0; backfill < 2 && freshPool.length < 14 && hasMore; backfill++) {
            try {
              const extra = await RemoteBridgeClient.fetchHomeFeed(locale.hl, locale.gl, requestedChip, false, true);
              if (generation !== this.homeGeneration || this.inBackground) {
                return true;
              }
              hasMore = extra.hasMore !== false;
              if (!extra.cards.length) {
                break;
              }
              await classifyBatch(extra.cards);
            } catch (_) {
              break;
            }
          }
        }
        if (generation !== this.homeGeneration || this.inBackground) {
          return true;
        }
        let displayCards: HomeCard[] = freshPool.slice();
        if (displayCards.length < 8 && repeatUnwatchedPool.length > 0) {
          displayCards = displayCards.concat(repeatUnwatchedPool);
        }
        if (displayCards.length === 0 && watchedFallbackPool.length > 0) {
          displayCards = watchedFallbackPool;
        }
        const displayWithThumbs: HomeCard[] = displayCards.map((card: HomeCard): HomeCard => ({
          id: card.id, title: card.title, author: card.author, stats: card.stats, duration: card.duration,
          shorts: card.shorts, avatar: card.avatar, image: this.thumbnails?.cached(card) || card.image,
          browsePath: card.browsePath,
          feedbackToken: card.feedbackToken, dontRecommendToken: card.dontRecommendToken
        }));
        this.homeCards = displayWithThumbs;
        this.homeDataSource.replaceAll(this.homeCards);
        this.thumbnails?.pin(displayCards.map(c => c.id));
        this.thumbnails?.warm(displayCards);
        this.rememberShownHomeCards(this.homeCards);
        this.refreshVisibleCardProgress(this.homeCards);
        this.publicFallback = snapshot.officialChannel;
        this.homeSourceKey = requestedKey;
        this.exhaustedHome = !hasMore;
        this.retryMore = false;
        if (snapshot.labels.length > 0) {
          const visibleLabels = snapshot.labels.filter((label: string) => !/custom\s*feed|自定义信息流|自訂動態消息/i.test(label));
          if (visibleLabels.length > 0) {
            const allLabel = visibleLabels.find((l: string) => isAllChipLabel(l)) ?? visibleLabels[0];
            this.selectedChip = (requestedChip && visibleLabels.includes(requestedChip)) ? requestedChip : allLabel;
            this.chips = visibleLabels.map((label: string): FeedChip => ({ label: label, selected: label === this.selectedChip }));
          }
        }
        const cacheSnapshot: HomeSnapshot = {
          cards: displayCards,
          labels: this.chips.length > 0 ? this.chips.map((c: FeedChip) => c.label) : snapshot.labels,
          officialChannel: snapshot.officialChannel,
          hasMore: hasMore
        };
        this.homeCache?.replace(this.localizedCacheKey(requestedKey), cacheSnapshot).catch(() => {});
        this.finishHome();
        return true;
      }
      return false;
    } catch (err) {
      hilog.warn(0x0, 'QtubeBridge', 'Home bridge error: %{public}s', String((err as Error)?.message || err));
      return false;
    }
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
    if (isNativeApiMode()) {
      this.homeBridgeFallbackWeb = false;
      this.refreshHomeViaBridge(generation, true).then((ok: boolean) => {
        if (!ok && generation === this.homeGeneration && !this.inBackground) {
          if (this.homeCards.length > 0) {
            this.finishHome(tr('暂时无法刷新，已保留本地内容。', this.uiLocale));
          } else {
            this.homeBridgeFallbackWeb = true;
            this.recreateHomeWeb();
            this.scheduleHome(generation, 0, 700);
          }
        }
      });
      return;
    }
    this.homeBridgeFallbackWeb = true;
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
    if (this.inBackground || this.activeTab !== 0 || this.homePaging || this.homeRefreshing || this.homeLoading ||
      this.homeFetching || this.exhaustedHome || this.homeSourceKey !== this.homeKey) {
      return;
    }
    if (isNativeApiMode() && !this.homeBridgeFallbackWeb) {
      const generation = this.homeGeneration;
      const category = this.homeKey;
      const chip = this.requestedChip;
      this.homePaging = true;
      this.retryMore = false;
      try {
        const hidden = await this.loadHiddenFilterState();
        const progressStore = this.ensureProgressStore();
        const locale = parseBridgeLocale(youtubeLocaleParams());
        const seen = new Set(this.homeCards.map(c => c.id));
        let additional: HomeCard[] = [];
        let hasMore = true;
        for (let attempt = 0; attempt < 2 && additional.length === 0 && hasMore; attempt++) {
          const page = await RemoteBridgeClient.fetchHomeFeed(locale.hl, locale.gl, chip, false, true);
          if (generation !== this.homeGeneration || this.inBackground) {
            return;
          }
          hasMore = page.hasMore !== false;
          const unhidden = page.cards.filter((c: HomeCard) => !!c.id && !seen.has(c.id) && !this.isCardHidden(c, hidden));
          unhidden.forEach((c: HomeCard) => seen.add(c.id));
          if (this.homeHideWatched && progressStore && unhidden.length > 0) {
            let watchedSet = new Set<string>();
            try {
              const wIds = await progressStore.watchedIds(unhidden.map((c: HomeCard) => c.id));
              watchedSet = new Set<string>(wIds);
            } catch (_) {}
            additional = unhidden.filter((c: HomeCard) => !watchedSet.has(c.id));
          } else {
            additional = unhidden;
          }
        }
        if (generation !== this.homeGeneration || this.inBackground) {
          return;
        }
        if (additional.length > 0) {
          const additionalWithThumbs: HomeCard[] = additional.map((card: HomeCard): HomeCard => ({
            id: card.id, title: card.title, author: card.author, stats: card.stats, duration: card.duration,
            shorts: card.shorts, avatar: card.avatar, image: this.thumbnails?.cached(card) || card.image,
            browsePath: card.browsePath,
            feedbackToken: card.feedbackToken, dontRecommendToken: card.dontRecommendToken
          }));
          const merged = this.homeCards.concat(additionalWithThumbs);
          this.homeCards = merged;
          this.homeDataSource.append(additionalWithThumbs);
          this.thumbnails?.warm(additional);
          this.rememberShownHomeCards(additionalWithThumbs);
          this.refreshVisibleCardProgress(additionalWithThumbs);
          const snap: HomeSnapshot = {
            cards: merged,
            labels: this.chips.map((c: FeedChip) => c.label),
            officialChannel: this.publicFallback,
            hasMore: hasMore
          };
          this.homeCache?.replace(this.localizedCacheKey(category), snap).catch(() => {});
          this.exhaustedHome = !hasMore;
          this.retryMore = false;
        } else {
          this.exhaustedHome = !hasMore;
          this.retryMore = hasMore;
        }
      } catch (err) {
        hilog.warn(0x0, 'QtubeBridge', 'Home bridge more error: %{public}s', String((err as Error)?.message || err));
        if (generation === this.homeGeneration) {
          this.retryMore = true;
        }
      } finally {
        if (generation === this.homeGeneration) {
          this.homePaging = false;
        }
      }
      return;
    }
    if (!this.homeCache) {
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
      if (isNativeApiMode() && !this.shortsBridgeFallbackWeb) {
        this.seedBridgeShortsQueue(card.id);
        this.showShort(short, 0, false);
        return;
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
    this.homeChipsPopupOpen = false;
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
      this.setWatchMinimized(false);
      return;
    }
    if (this.watchParams?.shorts && !params.shorts) {
      this.resetShortsRuntime();
    }
    if (!params.shorts) {
      AppStorage.setOrCreate('qtubeVodPlaybackActive', true);
      ShortsPreloader.pauseAll();
    } else {
      AppStorage.setOrCreate('qtubeVodPlaybackActive', false);
      ShortsPreloader.resume();
    }
    if (!params.shorts && !fromHistory) {
      const nextHistory = [...this.watchHistory.slice(0, this.watchHistoryIndex + 1), params];
      this.watchHistory = nextHistory.length > MAX_WATCH_HISTORY ?
        nextHistory.slice(nextHistory.length - MAX_WATCH_HISTORY) : nextHistory;
      this.watchHistoryIndex = this.watchHistory.length - 1;
    }
    const reuseSurface = ((keepPip && this.watchSystemPip) || this.inBackground) &&
      this.watchNavigation.switchInPip(params, this.shortProgressCache.getAndTouch(params.id));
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
      this.presentWatch(video, true, this.watchSystemPip || this.inBackground, true);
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
    AppStorage.setOrCreate('qtubeVodPlaybackActive', false);
    if (!this.inBackground) {
      ShortsPreloader.resume();
    }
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
      // Mount at most 2 simultaneous WatchPages (active + next standby) to keep GPU/DMA memory bounded;
      // previous Short resume position is preserved cheaply in shortProgressCache.
      if (this.shortsStandby && !this.isActiveWatch(this.shortsStandby)) {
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

  private setWatchMinimized(minimized: boolean): void {
    if (this.watchMinimized === minimized) {
      return;
    }
    if (this.watchSystemPip || this.inBackground || this.watchParams?.shorts) {
      this.watchMinimized = minimized;
      return;
    }
    this.getUIContext().animateTo({ duration: 280, curve: Curve.FastOutSlowIn }, () => {
      this.watchMinimized = minimized;
    });
  }

  private beginMiniDrag(globalX: number, globalY: number): void {
    this.miniDragging = true;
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
    this.miniDragging = false;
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

  private usesMineSplitLayout(): boolean {
    if (TELEVISION) {
      return false;
    }
    if (IS_PC_DEVICE) {
      return this.viewportWidth === 0 || this.viewportWidth >= 600;
    }
    return this.usesSideRail() && this.viewportWidth >= 640;
  }

  private isMineSplitTabActive(): boolean {
    return this.usesMineSplitLayout() && this.tabletSettingsOpen && this.navDepth === 0;
  }

  private mineSidebarMinWidth(): number {
    const avail = this.contentViewportWidth();
    if (avail > 0 && avail < 720) {
      return MINE_SIDEBAR_WIDTH_MIN_COMPACT;
    }
    return MINE_SIDEBAR_WIDTH_MIN;
  }

  private mineSidebarDefaultWidth(): number {
    const avail = this.contentViewportWidth();
    if (avail > 0 && avail < 760) {
      return Math.max(this.mineSidebarMinWidth(), Math.min(316, Math.round(avail * 0.44)));
    }
    return DEFAULT_MINE_SIDEBAR_WIDTH;
  }

  private resolvedMineSidebarWidth(): number {
    const base = this.mineSidebarCustomWidthSet ? this.mineSidebarWidth : this.mineSidebarDefaultWidth();
    return clampMineSidebarWidth(base, this.mineSidebarMinWidth(), MINE_SIDEBAR_WIDTH_MAX);
  }

  private mineDetailViewportWidth(): number {
    return Math.max(280, this.contentViewportWidth() - this.resolvedMineSidebarWidth());
  }

  private saveMineSidebarWidth(width: number): void {
    const clamped = clampMineSidebarWidth(width, this.mineSidebarMinWidth(), MINE_SIDEBAR_WIDTH_MAX);
    this.mineSidebarWidth = clamped;
    this.mineSidebarCustomWidthSet = true;
    this.ensureAppearance().then(async store => {
      await store.put('mineSidebarWidth', clamped);
      await store.flush();
    }).catch(() => {});
  }

  private isMineSplitRoute(route: string): boolean {
    return this.isSettingsBgRoute(route) ||
      route === DOWNLOADS_ROUTE ||
      route === LOGIN_ROUTE ||
      route === BROWSER_ROUTE ||
      route.startsWith(BROWSE_PREFIX);
  }

  private currentVisibleRouteName(): string {
    if (this.navDepth > 0) {
      return this.activeRouteName;
    }
    if (this.isMineSplitTabActive()) {
      return this.mineSplitActiveRoute || this.mineSplitRoot;
    }
    return '';
  }

  private syncMineSplitDepth(): void {
    const names = this.mineSplitRoutes.getAllPathName();
    this.mineSplitDepth = names.length;
    this.mineSplitActiveRoute = names.length > 0 ? names[names.length - 1] : this.mineSplitRoot;
  }

  private playMineDetailEnterAnimation(): void {
    const token = ++this.mineDetailAnimToken;
    if (IS_PC_DEVICE) {
      this.mineDetailEnterOffsetX = 0;
      this.mineDetailEnterOpacity = 1;
      return;
    }
    const dir = isRtlLocale(this.uiLocale) ? -1 : 1;
    this.mineDetailEnterOffsetX = 16 * dir;
    this.mineDetailEnterOpacity = 0.35;
    try {
      this.getUIContext().animateTo({
        duration: 180,
        curve: Curve.FastOutSlowIn,
        onFinish: () => {
          if (this.mineDetailAnimToken === token) {
            this.mineDetailEnterOffsetX = 0;
            this.mineDetailEnterOpacity = 1;
          }
        }
      }, () => {
        this.mineDetailEnterOffsetX = 0;
        this.mineDetailEnterOpacity = 1;
      });
    } catch (_) {
      this.mineDetailEnterOffsetX = 0;
      this.mineDetailEnterOpacity = 1;
    }
  }

  private applyMineRouteEnterEffects(name: string): void {
    if (name === DOWNLOADS_ROUTE) {
      this.readDownloads();
    } else if (name === BRIDGE_ROUTE) {
      this.syncBridgeDraftsFromStorage();
      if (this.qidSignedIn) {
        this.refreshQidCloudServerSummary(false).catch(() => {});
      }
    } else if (name === BRIDGE_CONNECTION_ROUTE || name === BRIDGE_MEDIA_ROUTE || name === BRIDGE_OTA_ROUTE) {
      this.syncBridgeDraftsFromStorage();
    } else if (name === BRIDGE_TOKENS_ROUTE) {
      this.syncBridgeDraftsFromStorage();
      if (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16 &&
        !isClientTerminalToken(this.bridgeToken) && this.bridgeTokenRole !== 'client') {
        this.loadBridgeClientTokens(true);
      }
    } else if (name === LOGIN_ROUTE) {
      this.loginVisible = true;
      if (!this.inBackground) {
        if (this.loginAttached) {
          WebPowerCoordinator.wakeController(this.loginWeb, 'login-web');
        } else {
          WebPowerCoordinator.acquire('login-web');
        }
      }
    } else if (name === BROWSER_ROUTE) {
      this.browserVisible = true;
      if (!this.inBackground) {
        if (this.browserAttached) {
          WebPowerCoordinator.wakeController(this.browserWeb, 'browser-web');
        } else {
          WebPowerCoordinator.acquire('browser-web');
        }
      }
    }
  }

  private onMineRouteDisappear(name: string): void {
    if (name === APP_ICON_ROUTE) {
      this.appIconNoticeKey = '';
    } else if (name.startsWith(BROWSE_PREFIX)) {
      const stillInStack = this.appearanceRoutes.getAllPathName().includes(name) ||
        this.mineSplitRoot === name ||
        this.mineSplitRoutes.getAllPathName().includes(name);
      if (!stillInStack) {
        this.browseTitles.delete(name);
      }
    } else if (name === LOGIN_ROUTE) {
      this.loginVisible = false;
      this.signingInFinish = false;
      this.loginAttached = false;
      WebPowerCoordinator.releaseOnly('login-web');
    } else if (name === BROWSER_ROUTE) {
      this.browserVisible = false;
      this.browserAttached = false;
      WebPowerCoordinator.releaseOnly('browser-web');
      if (!this.browserSyncFinished) {
        this.finishBrowserSession(false);
      }
    }
  }

  private openMineSplitRoot(route: string): void {
    QmartBugSdk.addBreadcrumb('nav', 'SplitRoot ' + route.split('?')[0]);
    const prevRoot = this.mineSplitRoot;
    const hadOpen = prevRoot.length > 0;
    if (prevRoot === route) {
      if (this.mineSplitRoutes.size() > 0) {
        this.mineSplitRoutes.clear(!IS_PC_DEVICE);
        this.syncMineSplitDepth();
      }
      this.applyMineRouteEnterEffects(route);
      return;
    }
    this.mineSplitRoutes.clear(false);
    this.mineSplitRoot = route;
    this.syncMineSplitDepth();
    if (!hadOpen) {
      this.playMineDetailEnterAnimation();
    } else {
      this.mineDetailAnimToken++;
      this.mineDetailEnterOffsetX = 0;
      this.mineDetailEnterOpacity = 1;
    }
    this.applyMineRouteEnterEffects(route);
  }

  private openMineL1Route(route: string): void {
    if (this.isMineSplitTabActive()) {
      this.openMineSplitRoot(route);
      return;
    }
    this.pushRoute(route);
  }

  private openMineL1Browse(path: string, title: string): void {
    if (!isNativeBrowsePath(path)) {
      return;
    }
    const route = BROWSE_PREFIX + path;
    this.browseTitles.set(route, title);
    this.openMineL1Route(route);
  }

  private closeMineSplitDetail(): void {
    if (this.mineSplitRoutes.size() > 0) {
      this.mineSplitRoutes.clear(false);
    }
    if (this.mineSplitRoot.length > 0) {
      const prev = this.mineSplitRoot;
      this.mineSplitRoot = '';
      this.onMineRouteDisappear(prev);
    }
    this.syncMineSplitDepth();
  }

  private syncMineSplitForViewportChange(): void {
    const nowSplit = this.usesMineSplitLayout();
    if (nowSplit === this.lastMineSplitLayout) {
      return;
    }
    this.lastMineSplitLayout = nowSplit;
    if (!nowSplit) {
      // Wide -> Narrow: migrate active Settings split routes into main Navigation stack so fold keeps context.
      if (this.tabletSettingsOpen) {
        const root = this.mineSplitRoot;
        const nested = this.mineSplitRoutes.getAllPathName();
        this.mineSplitRoutes.clear(false);
        this.mineSplitRoot = '';
        this.syncMineSplitDepth();
        this.tabletSettingsOpen = false;
        this.activeTab = 3;
        if (root.length > 0 && this.appearanceRoutes.size() === 0) {
          this.appearanceRoutes.pushPathByName(root, undefined, false);
          for (let i = 0; i < nested.length; i++) {
            this.appearanceRoutes.pushPathByName(nested[i], undefined, false);
          }
          this.syncNavDepth();
        }
      }
    } else {
      // Narrow -> Wide: migrate Settings stack routes into Tablet Settings 2-pane workspace on unfold.
      if (this.activeTab === 3 && this.appearanceRoutes.size() > 0 && this.mineSplitRoot.length === 0) {
        const names = this.appearanceRoutes.getAllPathName();
        const allSettings = names.length > 0 && names.every((r: string): boolean => this.isSettingsBgRoute(r));
        if (allSettings) {
          this.appearanceRoutes.clear(false);
          this.syncNavDepth();
          this.tabletSettingsOpen = true;
          this.mineSplitRoot = names[0];
          for (let i = 1; i < names.length; i++) {
            this.mineSplitRoutes.pushPathByName(names[i], undefined, false);
          }
          this.syncMineSplitDepth();
        }
      }
    }
  }

  private pushRoute(route: string): void {
    QmartBugSdk.addBreadcrumb('nav', 'Push ' + route.split('?')[0]);
    if (this.isMineSplitTabActive() && this.isMineSplitRoute(route)) {
      if (this.mineSplitRoot.length === 0) {
        this.openMineSplitRoot(route);
        return;
      }
      if (this.mineSplitActiveRoute === route) {
        return;
      }
      this.mineSplitRoutes.pushPathByName(route, undefined, !IS_PC_DEVICE);
      this.syncMineSplitDepth();
      return;
    }
    this.appearanceRoutes.pushPathByName(route, undefined, !IS_PC_DEVICE);
    this.syncNavDepth();
  }

  private popRoute(): void {
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.pop(!IS_PC_DEVICE);
      this.syncNavDepth();
      return;
    }
    if (this.isMineSplitTabActive()) {
      if (this.mineSplitRoutes.size() > 0) {
        this.mineSplitRoutes.pop(!IS_PC_DEVICE);
        this.syncMineSplitDepth();
        return;
      }
      if (this.mineSplitRoot.length > 0) {
        this.closeMineSplitDetail();
      }
    }
  }

  private replaceCurrentRoute(route: string): void {
    if (this.isMineSplitTabActive() && this.isMineSplitRoute(route)) {
      if (this.mineSplitRoutes.size() > 0) {
        this.mineSplitRoutes.replacePathByName(route, undefined, !IS_PC_DEVICE);
        this.syncMineSplitDepth();
      } else {
        this.openMineSplitRoot(route);
      }
      return;
    }
    this.appearanceRoutes.replacePathByName(route, undefined, !IS_PC_DEVICE);
    this.syncNavDepth();
  }

  private clearRoutesForSideRail(): void {
    if (this.usesSideRail() && this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.clear(false);
      this.syncNavDepth();
    }
  }

  private handleSideRailTabPress(index: number): void {
    const inShortsWatch = Boolean(this.watchParams?.shorts) && !this.watchMinimized && !this.watchSystemPip;
    if (inShortsWatch) {
      this.closeWatch(index === 1);
      if (this.appearanceRoutes.size() > 0) {
        this.appearanceRoutes.clear(false);
        this.syncNavDepth();
      }
    } else {
      this.clearRoutesForSideRail();
    }
    this.tabletSettingsOpen = false;
    this.notificationsSheetOpen = false;
    this.createSheetOpen = false;
    this.homeTabTapped(index);
    if (this.activeTab !== index) {
      this.switchTab(index);
    }
  }

  private openNotificationsFromRail(): void {
    const inShortsWatch = Boolean(this.watchParams?.shorts) && !this.watchMinimized && !this.watchSystemPip;
    if (inShortsWatch) {
      this.closeWatch(false);
    }
    this.clearRoutesForSideRail();
    this.createSheetOpen = false;
    this.notificationsSheetOpen = !this.notificationsSheetOpen;
    if (this.notificationsSheetOpen) {
      QmartBugSdk.addBreadcrumb('nav', 'Open Cloud Notifications');
    }
  }

  private openCreateFromRail(): void {
    const inShortsWatch = Boolean(this.watchParams?.shorts) && !this.watchMinimized && !this.watchSystemPip;
    if (inShortsWatch) {
      this.closeWatch(false);
    }
    this.notificationsSheetOpen = false;
    this.createSheetOpen = !this.createSheetOpen;
    if (this.createSheetOpen) {
      QmartBugSdk.addBreadcrumb('nav', 'Open YouTube Create');
    }
  }

  private openSettingsFromRail(initialRoute: string = ''): void {
    const inShortsWatch = Boolean(this.watchParams?.shorts) && !this.watchMinimized && !this.watchSystemPip;
    if (inShortsWatch) {
      this.closeWatch(false);
    }
    this.clearRoutesForSideRail();
    this.notificationsSheetOpen = false;
    this.createSheetOpen = false;
    this.tabletSettingsOpen = true;
    QmartBugSdk.addBreadcrumb('nav', 'Open Tablet Settings');
    if (initialRoute) {
      this.openMineSplitRoot(initialRoute);
    }
  }

  private openQCloudFromNotifications(): void {
    this.notificationsSheetOpen = false;
    if (this.usesMineSplitLayout()) {
      this.openSettingsFromRail(BRIDGE_ROUTE);
    } else {
      this.pushRoute(BRIDGE_ROUTE);
    }
  }

  private handleNotificationItemTap(item: CloudNotificationItem): void {
    this.notificationsSheetOpen = false;
    if (item.videoId) {
      if (item.isShorts) {
        this.openHomeCard({
          id: item.videoId,
          title: item.message,
          author: '',
          avatar: item.channelAvatar,
          stats: item.sentTimeText,
          image: item.videoThumb,
          duration: 'Shorts',
          shorts: true
        });
      } else {
        this.presentWatch({
          id: item.videoId,
          title: item.message,
          kids: false,
          shorts: false
        });
      }
      return;
    }
    if (item.browsePath && isNativeBrowsePath(item.browsePath)) {
      this.openBrowse(item.browsePath, item.message);
      return;
    }
    if (item.url) {
      this.openYouTubeBrowser(item.url);
    }
  }

  private refreshCloudUnreadNotifications(force: boolean = false): void {
    if (this.inBackground || !isBridgeActiveNow()) {
      if (!isBridgeActiveNow()) {
        this.cloudUnreadNotificationCount = 0;
      }
      return;
    }
    const now = Date.now();
    if (!force && now - this.lastNotificationsUnseenCheckAt < 90000) {
      return;
    }
    this.lastNotificationsUnseenCheckAt = now;
    const locale = parseBridgeLocale(youtubeLocaleParams());
    RemoteBridgeClient.fetchCloudNotificationsUnseen(locale.hl, locale.gl, force).then(res => {
      if (res.ok && res.signedIn) {
        this.cloudUnreadNotificationCount = res.unseenCount;
      } else if (res.requiresQCloud) {
        this.cloudUnreadNotificationCount = 0;
      }
    }).catch(() => {});
  }

  private isStudioDesktopUrl(rawUrl: string): boolean {
    const lower = (rawUrl || '').toLowerCase();
    return lower.includes('studio.youtube.com') || lower.includes('youtube.com/upload') || lower.includes('/posts');
  }

  private handleBrowserFileSelector(event?: OnShowFileSelectorEvent): boolean {
    if (!event || !event.result) {
      return false;
    }
    const result = event.result;
    const param = event.fileSelector;
    let acceptTypes: string[] = [];
    let isMulti = false;
    try {
      acceptTypes = param ? param.getAcceptType() : [];
      isMulti = param ? param.getMode() === FileSelectorMode.FileOpenMultipleMode : false;
    } catch (_) {}
    const acceptJoined = acceptTypes.join(',').toLowerCase();
    const wantsVideo = acceptJoined.includes('video') || acceptJoined.includes('.mp4') || acceptJoined.includes('.mov');
    const wantsImage = acceptJoined.includes('image') || acceptJoined.includes('.jpg') || acceptJoined.includes('.png') || acceptJoined.includes('.webp');

    const pickViaDocument = async (): Promise<void> => {
      try {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
        const docPicker = ctx ? new picker.DocumentViewPicker(ctx) : new picker.DocumentViewPicker();
        const opts = new picker.DocumentSelectOptions();
        opts.maxSelectNumber = isMulti ? 10 : 1;
        const uris = await docPicker.select(opts);
        result.handleFileList(Array.isArray(uris) ? uris : []);
      } catch (_) {
        try { result.handleFileList([]); } catch (_) {}
      }
    };

    if (wantsVideo || wantsImage) {
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const opts = new photoAccessHelper.PhotoSelectOptions();
      opts.MIMEType = (wantsVideo && !wantsImage)
        ? photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE
        : ((!wantsVideo && wantsImage)
          ? photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE
          : photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE);
      opts.maxSelectNumber = isMulti ? 10 : 1;
      opts.isOriginalSupported = true;
      photoPicker.select(opts).then((pickRes: photoAccessHelper.PhotoSelectResult) => {
        const uris = pickRes && Array.isArray(pickRes.photoUris) ? pickRes.photoUris : [];
        result.handleFileList(uris);
      }).catch(() => {
        pickViaDocument().catch(() => {});
      });
      return true;
    }

    pickViaDocument().catch(() => {});
    return true;
  }

  private navigateToL1Qid(): void {
    if (this.usesSideRail()) {
      this.openSettingsFromRail();
      if (this.usesMineSplitLayout()) {
        this.closeMineSplitDetail();
      }
      return;
    }
    this.activeTab = 3;
    if (!this.usesSideRail()) {
      this.tabs.changeIndex(3);
    }
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.clear(!IS_PC_DEVICE);
      this.syncNavDepth();
    }
  }

  private syncNavDepth(): void {
    const names = this.appearanceRoutes.getAllPathName();
    this.navDepth = names.length;
    this.activeRouteName = names.length > 0 ? names[names.length - 1] : '';
  }

  private syncTranslationDraft(cfg: TranslationConfig): void {
    this.draftTranslationAiBaseUrl = cfg.aiBaseUrl;
    this.draftTranslationAiModel = cfg.aiModel;
    this.draftTranslationAiApiKey = cfg.aiApiKey;
    this.draftTranslationAiPrompt = cfg.aiSystemPrompt;
  }

  private activeTranslationProviderSummary(): string {
    if (this.translationProvider === 'openai_compatible' && this.translationAiModelStored.trim().length > 0) {
      return this.translationAiModelStored.trim();
    }
    const prov: TranslationProvider = this.translationProvider === 'bing'
      ? 'bing'
      : (this.translationProvider === 'openai_compatible' ? 'openai_compatible' : 'google');
    return tr(translationProviderLabel(prov), this.uiLocale);
  }

  private async chooseTranslationProvider(provider: TranslationProvider): Promise<void> {
    this.translationStatusText = '';
    this.translationStatusError = false;
    this.translationPreviewText = '';
    const host = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!host) {
      return;
    }
    try {
      const saved = await TranslationPreferences.save(host, { provider });
      this.syncTranslationDraft(saved);
    } catch (_) {
      this.translationStatusError = true;
      this.translationStatusText = tr('本次设置已生效，暂时无法保存', this.uiLocale);
    }
  }

  private async chooseTranslationTarget(targetLang: string): Promise<void> {
    this.translationStatusText = '';
    this.translationStatusError = false;
    const host = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!host) {
      return;
    }
    try {
      await TranslationPreferences.save(host, { targetLang });
    } catch (_) {
      this.translationStatusError = true;
      this.translationStatusText = tr('本次设置已生效，暂时无法保存', this.uiLocale);
    }
  }

  private async saveTranslationAiConfig(): Promise<void> {
    this.translationStatusText = '';
    this.translationStatusError = false;
    const urlCheck = validateOpenAiCompletionsUrl(this.draftTranslationAiBaseUrl);
    if (!urlCheck.ok) {
      this.translationStatusError = true;
      if (urlCheck.errorCode === 'https_required') {
        this.translationStatusText = tr('远程 AI API 地址必须使用 HTTPS', this.uiLocale);
      } else if (urlCheck.errorCode === 'embedded_credentials') {
        this.translationStatusText = tr('API 地址不可包含账号密码', this.uiLocale);
      } else {
        this.translationStatusText = tr('请先填写有效的 API 地址', this.uiLocale);
      }
      return;
    }
    if (!this.draftTranslationAiModel.trim()) {
      this.translationStatusError = true;
      this.translationStatusText = tr('请先填写模型名称', this.uiLocale);
      return;
    }
    const host = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!host) {
      return;
    }
    try {
      const saved = await TranslationPreferences.save(host, {
        provider: 'openai_compatible',
        aiBaseUrl: this.draftTranslationAiBaseUrl,
        aiModel: this.draftTranslationAiModel,
        aiApiKey: this.draftTranslationAiApiKey,
        aiSystemPrompt: this.draftTranslationAiPrompt
      });
      this.syncTranslationDraft(saved);
      this.translationStatusError = false;
      this.translationStatusText = tr('翻译配置已保存', this.uiLocale);
    } catch (_) {
      this.translationStatusError = true;
      this.translationStatusText = tr('保存翻译配置失败', this.uiLocale);
    }
  }

  private async testTranslationConnection(): Promise<void> {
    if (this.translationTestBusy) {
      return;
    }
    this.translationTestBusy = true;
    this.translationStatusError = false;
    this.translationStatusText = tr('正在测试翻译…', this.uiLocale);
    this.translationPreviewText = '';
    const prov: TranslationProvider = this.translationProvider === 'bing'
      ? 'bing'
      : (this.translationProvider === 'openai_compatible' ? 'openai_compatible' : 'google');
    const cfg: TranslationConfig = {
      provider: prov,
      targetLang: this.translationTargetLang || 'auto',
      aiBaseUrl: this.draftTranslationAiBaseUrl.trim(),
      aiModel: this.draftTranslationAiModel.trim(),
      aiApiKey: this.draftTranslationAiApiKey.trim(),
      aiSystemPrompt: this.draftTranslationAiPrompt.trim()
    };
    try {
      const res = await TranslationService.translateWithConfig('Hello, welcome to Qtube!', cfg, this.uiLocale);
      if (res.ok) {
        this.translationStatusError = false;
        this.translationStatusText = tr('测试成功', this.uiLocale) + ' · ' + res.providerLabel;
        this.translationPreviewText = res.translatedText;
      } else {
        this.translationStatusError = true;
        this.translationStatusText = res.error || tr('翻译失败，请重试', this.uiLocale);
      }
    } catch (_) {
      this.translationStatusError = true;
      this.translationStatusText = tr('翻译失败，请重试', this.uiLocale);
    } finally {
      this.translationTestBusy = false;
    }
  }

  @Builder
  translationProviderCard(provider: TranslationProvider, label: string) {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.translate')).fontSize(18).fontColor([this.translationProvider === provider ? this.accent : MUTED])
        Text(label)
          .fontSize(15)
          .fontWeight(this.translationProvider === provider ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(INK)
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.translationProvider === provider) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([this.accent])
        }
      }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 }).alignItems(VerticalAlign.Center)
    }
      .width('100%')
      .backgroundColor(Color.Transparent)
      .accessibilitySelected(this.translationProvider === provider)
      .onClick(() => { this.chooseTranslationProvider(provider); })
  }

  private isSettingsBgRoute(route: string): boolean {
    return route === PROFILE_ROUTE ||
      route === LOCALE_ROUTE ||
      route === TRANSLATION_ROUTE ||
      route === PLAYBACK_ROUTE ||
      route === APPEARANCE_ROUTE ||
      route === APP_ICON_ROUTE ||
      route === BRIDGE_ROUTE ||
      route === BRIDGE_CONNECTION_ROUTE ||
      route === BRIDGE_TOKENS_ROUTE ||
      route === BRIDGE_MEDIA_ROUTE ||
      route === BRIDGE_OTA_ROUTE ||
      route === VPS_INSTALLER_ROUTE ||
      route === VPS_UPGRADE_DOMAIN_ROUTE;
  }

  private usesSettingsBackdrop(): boolean {
    if (this.watchParams && !this.watchMinimized && !this.watchSystemPip) {
      return false;
    }
    if (this.tabletSettingsOpen || this.notificationsSheetOpen || this.createSheetOpen) {
      return true;
    }
    if (this.navDepth > 0) {
      return this.isSettingsBgRoute(this.activeRouteName);
    }
    return !this.usesSideRail() && this.activeTab === 3;
  }

  onBackPress(): boolean {
    if (this.needsOnboarding()) {
      return false;
    }
    if (this.bugReporterOpen) {
      this.bugReporterOpen = false;
      return true;
    }
    if (this.createSheetOpen) {
      this.createSheetOpen = false;
      return true;
    }
    if (this.notificationsSheetOpen) {
      this.notificationsSheetOpen = false;
      return true;
    }
    if (this.closeWatchOnBack()) {
      return true;
    }
    if (this.appearanceRoutes.size() > 0) {
      this.appearanceRoutes.pop(!IS_PC_DEVICE);
      this.syncNavDepth();
      return true;
    }
    if (this.isMineSplitTabActive() && (this.mineSplitRoutes.size() > 0 || this.mineSplitRoot.length > 0)) {
      if (this.currentVisibleRouteName() === BROWSER_ROUTE && this.handleBrowserBack()) {
        return true;
      }
      this.popRoute();
      return true;
    }
    if (this.tabletSettingsOpen) {
      this.tabletSettingsOpen = false;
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

  private homeChipPartition(): HomeChipPartition {
    const labels: string[] = [];
    for (let i = 0; i < this.chips.length; i++) {
      labels.push(this.chips[i].label);
    }
    return partitionHomeFilterChips(labels, this.selectedChip, this.contentViewportWidth(), IS_PC_DEVICE);
  }

  @Builder
  buildHomeChipsPopup() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.l10n('YouTube 分类', 'YouTube Topics'))
          .fontSize(14.5)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
        Blank()
        Text(trf('{0} 个分类', [this.homeChipPartition().overflowChips.length.toString()], this.uiLocale))
          .fontSize(12)
          .fontColor(MUTED)
      }
      .width('100%')
      .padding({ left: 2, right: 2 })

      Divider().strokeWidth(0.5).color($r('app.color.page_rule'))

      Scroll() {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignItems: ItemAlign.Center }) {
          ForEach(this.homeChipPartition().overflowChips, (label: string) => {
            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Text(label)
                .fontSize(13.5)
                .fontWeight(this.selectedChip === label ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(this.selectedChip === label ? SURFACE : INK)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .height(36)
            .padding({ left: 14, right: 14 })
            .margin({ right: 8, bottom: 8 })
            .backgroundColor(this.selectedChip === label ? this.accent : LIGHT)
            .border({
              width: this.selectedChip === label ? 0 : 0.6,
              color: $r('app.color.glass_outline')
            })
            .onClick(() => {
              this.homeChipsPopupOpen = false;
              this.pickChip(label);
            })
          }, (label: string) => label + ':' + (this.selectedChip === label ? '1' : '0'))
        }
        .width('100%')
      }
      .constraintSize({ maxHeight: 340 })
      .scrollBar(BarState.Auto)
    }
    .width(Math.min(344, Math.max(276, this.contentViewportWidth() - 28)))
    .padding({ left: 14, right: 14, top: 14, bottom: 8 })
    .borderRadius(18)
    .backgroundColor($r('app.color.settings_group_surface'))
    .border({ width: 0.75, color: $r('app.color.glass_outline') })
    .shadow({ radius: 24, color: '#33000000', offsetX: 0, offsetY: 8 })
  }

  private headerBarHeight(): number {
    return IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (this.compactLandscape() ? 44 : 48);
  }

  @Builder
  homeCategoryPillGroup() {
    Row({ space: 2 }) {
      if (this.chips.length > 0) {
        ForEach(this.homeChipPartition().inlineChips, (label: string) => {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Text(label)
              .fontSize(13)
              .fontWeight(this.selectedChip === label ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.selectedChip === label ? this.accent : INK)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .height(30)
          .padding({ left: 10, right: 10 })
          .constraintSize({ maxWidth: 104 })
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.homeChipsPopupOpen = false;
            this.pickChip(label);
          })
        }, (label: string) => label + ':' + (this.selectedChip === label ? '1' : '0'))

        if (this.homeChipPartition().overflowChips.length > 0) {
          Row({ space: 3 }) {
            Text(this.homeChipPartition().selectedInOverflow
              ? this.selectedChip
              : tr('分类', this.uiLocale))
              .fontSize(13)
              .fontWeight(this.homeChipPartition().selectedInOverflow ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.homeChipPartition().selectedInOverflow ? this.accent : INK)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 86 })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(10)
              .fontColor([this.homeChipPartition().selectedInOverflow ? this.accent : INK])
          }
          .height(30)
          .padding({ left: 10, right: 8 })
          .borderRadius(15)
          .backgroundColor(Color.Transparent)
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.homeChipsPopupOpen = !this.homeChipsPopupOpen;
          })
          .bindPopup(this.homeChipsPopupOpen, {
            builder: this.buildHomeChipsPopup,
            placement: Placement.BottomLeft,
            enableArrow: false,
            backgroundBlurStyle: BlurStyle.NONE,
            popupColor: $r('app.color.settings_group_surface'),
            radius: 18,
            onStateChange: (e) => {
              if (!e.isVisible && this.homeChipsPopupOpen) {
                this.homeChipsPopupOpen = false;
              }
            }
          })
        }
      } else {
        Text(this.publicFallback ? tr('YouTube 官方频道', this.uiLocale) : tr('全部', this.uiLocale))
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.accent)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .height(30)
          .padding({ left: 12, right: 12 })
          .borderRadius(15)
          .backgroundColor(Color.Transparent)
          .textAlign(TextAlign.Center)
      }
    }
    .height(36)
    .padding({ left: 4, right: 4 })
    .borderRadius(18)
    .backgroundColor(Color.Transparent)
    .clip(true)
    .flexShrink(1)
    .alignItems(VerticalAlign.Center)
    .attributeModifier(this.headerGlassModifier)
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  shortsHeaderPillGroup() {
    Row({ space: 2 }) {
      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        Text('Shorts')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.accent)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .height(30)
      .padding({ left: 11, right: 11 })
      .backgroundColor(Color.Transparent)
      .onClick(() => this.scrollHomeToTop())

      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        Text(tr('刷新', this.uiLocale))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent)
      .opacity(this.shortsRefreshing ? 0.45 : 1)
      .enabled(!this.shortsRefreshing)
      .accessibilityText(tr('刷新', this.uiLocale))
      .onClick(() => this.loadShortsList(true))
    }
    .height(36)
    .padding({ left: 4, right: 4 })
    .borderRadius(18)
    .backgroundColor(Color.Transparent)
    .clip(true)
    .flexShrink(1)
    .alignItems(VerticalAlign.Center)
    .attributeModifier(this.headerGlassModifier)
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  subscriptionsHeaderPillGroup() {
    Row({ space: 2 }) {
      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        Text(tr('全部', this.uiLocale))
          .fontSize(13)
          .fontWeight(!this.hideSubShorts ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(!this.hideSubShorts ? this.accent : INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent)
      .accessibilitySelected(!this.hideSubShorts)
      .onClick(() => {
        if (this.hideSubShorts) {
          this.hideSubShorts = false;
          this.storeSetting('hideSubShorts', false);
        }
      })

      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        Text(tr('仅视频', this.uiLocale))
          .fontSize(13)
          .fontWeight(this.hideSubShorts ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.hideSubShorts ? this.accent : INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent)
      .accessibilitySelected(this.hideSubShorts)
      .onClick(() => {
        if (!this.hideSubShorts) {
          this.hideSubShorts = true;
          this.storeSetting('hideSubShorts', true);
        }
      })

      Button({ type: ButtonType.Capsule, stateEffect: true }) {
        Text(tr('频道', this.uiLocale))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent)
      .accessibilityText(tr('全部频道', this.uiLocale))
      .onClick(() => this.openBrowse('/feed/channels', tr('全部频道', this.uiLocale)))
    }
    .height(36)
    .padding({ left: 4, right: 4 })
    .borderRadius(18)
    .backgroundColor(Color.Transparent)
    .clip(true)
    .flexShrink(1)
    .alignItems(VerticalAlign.Center)
    .attributeModifier(this.headerGlassModifier)
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      if (this.activeTab === 0) {
        this.homeCategoryPillGroup()
      } else if (this.activeTab === 1) {
        this.shortsHeaderPillGroup()
      } else if (this.activeTab === 2) {
        this.subscriptionsHeaderPillGroup()
      }
      Blank()
        .hitTestBehavior(HitTestMode.None)
      if (this.activeTab === 0) {
        Row() {
          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(17).fontColor([INK])
          }.width(30).height(30).backgroundColor(Color.Transparent)
            .accessibilityText(tr('搜索', this.uiLocale))
            .onClick(() => {
              this.homeChipsPopupOpen = false;
              this.pushRoute(SEARCH_ROUTE);
            })
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .backgroundColor(Color.Transparent)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .attributeModifier(this.headerGlassModifier)
        .hitTestBehavior(HitTestMode.Default)
      }
    }.width('100%').height(this.headerBarHeight())
      .padding({
        left: 14,
        right: 14 + this.feedCutoutRight + (IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0)
      })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(Color.Transparent)
      .hitTestBehavior(HitTestMode.Transparent)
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
        this.setWatchMinimized(true);
      }
    }
    const route = BROWSE_PREFIX + path;
    this.browseTitles.set(route, title);
    this.pushRoute(route);
  }

  private openNativeSignIn(asMineL1Root: boolean = false): void {
    if (this.currentVisibleRouteName() === LOGIN_ROUTE) {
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
    if (asMineL1Root) {
      this.openMineL1Route(LOGIN_ROUTE);
    } else {
      this.pushRoute(LOGIN_ROUTE);
    }
  }

  private openYouTubeBrowser(rawUrl: string = DEFAULT_BROWSER_URL, returnVideoId: string = '',
    retryOnReturn: boolean = false, asMineL1Root: boolean = false): void {
    const targetUrl = resolveSafeBrowserUrl(rawUrl);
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
    this.browserUrl = targetUrl;
    this.browserDisplayHost = displayHostFromUrl(targetUrl);
    this.browserTitle = '';
    this.browserLoading = true;
    this.browserCanGoBack = false;
    this.browserCanGoForward = false;
    this.browserReturnVideoId = returnVideoId;
    this.browserRetryOnReturn = retryOnReturn && returnVideoId.length > 0;
    this.browserSyncFinished = false;
    if (this.currentVisibleRouteName() === BROWSER_ROUTE) {
      if (this.browserAttached) {
        try {
          if (this.isStudioDesktopUrl(targetUrl)) {
            this.browserWeb.setCustomUserAgent(WEB_UA);
          }
          this.browserWeb.loadUrl(targetUrl);
          return;
        } catch (_) {}
      }
      this.browserWeb = new webview.WebviewController();
      this.browserWebRevision++;
      return;
    }
    if (this.browserAttached) {
      WebPowerCoordinator.disposeController(this.browserWeb, 'browser-web');
      this.browserAttached = false;
    } else {
      WebPowerCoordinator.release('browser-web');
    }
    this.browserWeb = new webview.WebviewController();
    if (asMineL1Root) {
      this.openMineL1Route(BROWSER_ROUTE);
    } else {
      this.pushRoute(BROWSER_ROUTE);
    }
  }

  private updateBrowserNavState(urlHint?: string, titleHint?: string): void {
    try {
      if (this.browserAttached) {
        this.browserCanGoBack = this.browserWeb.accessBackward();
        this.browserCanGoForward = this.browserWeb.accessForward();
        const currentUrl = urlHint || this.browserWeb.getUrl();
        if (currentUrl) {
          this.browserUrl = resolveSafeBrowserUrl(currentUrl);
          this.browserDisplayHost = displayHostFromUrl(this.browserUrl);
        }
        const currentTitle = titleHint !== undefined ? titleHint : this.browserWeb.getTitle();
        if (currentTitle) {
          this.browserTitle = currentTitle;
        }
        return;
      }
    } catch (_) {}
    if (urlHint) {
      this.browserUrl = resolveSafeBrowserUrl(urlHint);
      this.browserDisplayHost = displayHostFromUrl(this.browserUrl);
    }
    if (titleHint) {
      this.browserTitle = titleHint;
    }
  }

  private openUrlInSystemBrowser(rawUrl: string): void {
    const clean = resolveSafeBrowserUrl(rawUrl);
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) {
      return;
    }
    const want: Want = { action: 'ohos.want.action.viewData', uri: clean };
    ctx.startAbility(want).catch(() => {
      this.getUIContext().getPromptAction().showToast({ message: tr('无法打开系统浏览器。', this.uiLocale) });
    });
  }

  private async finishBrowserSession(triggerSyncRefresh: boolean): Promise<void> {
    if (this.browserSyncFinished) {
      return;
    }
    this.browserSyncFinished = true;
    await webview.WebCookieManager.saveCookieAsync().catch(() => {});
    QtubeQidService.syncCookiesFromWebView();
    RemoteBridgeClient.clearStreamManifestCache();
    ShortsPreloader.clearAll();
    const returnId = this.browserReturnVideoId;
    const shouldRetry = this.browserRetryOnReturn && triggerSyncRefresh;
    this.browserReturnVideoId = '';
    this.browserRetryOnReturn = false;
    if (triggerSyncRefresh) {
      this.homeFallback = false;
      this.publicFallback = false;
      this.refreshNativeHome();
      if (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16 &&
        QtubeQidService.readLocalYouTubeCookies()) {
        this.uploadLocalCredentialsToBridge(true).catch(() => {});
      }
      if (this.currentVisibleRouteName() === BROWSER_ROUTE) {
        this.popRoute();
      }
      try {
        this.getUIContext().getPromptAction().showToast({ message: tr('已同步网页会话', this.uiLocale) });
      } catch (_) {}
    }
    if (returnId && this.watchParams && this.watchParams.id === returnId && !this.watchParams.shorts) {
      this.watchMinimized = false;
      if (shouldRetry) {
        AppStorage.setOrCreate('qtubeBrowserSyncSeq', (AppStorage.get<number>('qtubeBrowserSyncSeq') ?? 0) + 1);
      }
    }
  }

  private handleBrowserBack(): boolean {
    if (this.browserAttached) {
      try {
        if (this.browserWeb.accessBackward()) {
          this.browserWeb.backward();
          this.updateBrowserNavState();
          return true;
        }
      } catch (_) {}
    }
    this.finishBrowserSession(true);
    return true;
  }

  @Builder
  browserToolbar() {
    Column({ space: 0 }) {
      Row({ space: 4 }) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(19).fontColor([INK])
        }.width(36).height(36).backgroundColor(Color.Transparent)
          .accessibilityText(tr('返回', this.uiLocale))
          .onClick(() => { this.handleBrowserBack(); })
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18)
            .fontColor([this.browserCanGoForward ? INK : MUTED])
        }.width(32).height(36).backgroundColor(Color.Transparent)
          .enabled(this.browserCanGoForward)
          .accessibilityText(tr('前进', this.uiLocale))
          .onClick(() => {
            if (this.browserAttached) {
              try {
                if (this.browserWeb.accessForward()) {
                  this.browserWeb.forward();
                  this.updateBrowserNavState();
                }
              } catch (_) {}
            }
          })
        Column({ space: 1 }) {
          Text(this.browserTitle || this.browserDisplayHost)
            .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.browserDisplayHost)
            .fontSize(10.5).fontColor(MUTED)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start).padding({ left: 4, right: 4 })
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(17).fontColor([INK])
        }.width(34).height(36).backgroundColor(Color.Transparent)
          .accessibilityText(tr('刷新', this.uiLocale))
          .onClick(() => {
            if (this.browserAttached) {
              try { this.browserWeb.refresh(); } catch (_) {}
            }
          })
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.arrowshape_turn_up_right')).fontSize(17).fontColor([INK])
        }.width(34).height(36).backgroundColor(Color.Transparent)
          .accessibilityText(tr('在系统浏览器打开', this.uiLocale))
          .onClick(() => this.openUrlInSystemBrowser(this.browserUrl))
        Button(tr('完成', this.uiLocale), { type: ButtonType.Capsule })
          .height(32).padding({ left: 12, right: 12 }).fontSize(12.5).fontWeight(FontWeight.Medium)
          .backgroundColor(this.accent).fontColor(SURFACE)
          .onClick(() => { this.finishBrowserSession(true); })
      }.width('100%').height(50 + this.topSafeInset())
        .padding({ top: this.topSafeInset(), left: 8, right: 10 + this.feedCutoutRight + (IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0) })
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.page_surface'))
      if (this.browserLoading) {
        Row().width('100%').height(2).backgroundColor(this.accent).opacity(0.85)
      } else {
        Divider().strokeWidth(0.5).color($r('app.color.page_rule'))
      }
    }.width('100%')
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
                SymbolGlyph($r('sys.symbol.play_circle')).fontSize(21).fontColor([INK])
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
      if (result === 'true' && this.currentVisibleRouteName() === LOGIN_ROUTE && !this.signingInFinish) {
        this.signingInFinish = true;
        await webview.WebCookieManager.saveCookieAsync().catch(() => {});
        QtubeQidService.syncCookiesFromWebView();
        RemoteBridgeClient.clearStreamManifestCache();
        ShortsPreloader.clearAll();
        LocalStreamSolver.prewarmInBackground();
        await this.homeCache?.clearAll().catch(() => {});
        this.loginRevision++;
        this.popRoute();
        if (this.currentVisibleRouteName() === PROFILE_ROUTE) {
          this.popRoute();
        }
        this.homeFallback = false;
        this.publicFallback = false;
        this.refreshNativeHome();
        this.shortsCards = [];
        this.shortsHasMore = true;
        this.shortsBridgeLoadedAt = 0;
        this.syncShortsDataSource();
        if (this.activeTab === 1) {
          if (isNativeApiMode()) {
            this.loadShortsList(true, false);
          } else {
            this.resetShortsRefreshWeb();
          }
        }
        // Automatically sync freshly obtained local YouTube login cookies to the configured private server.
        if (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16) {
          this.uploadLocalCredentialsToBridge(true).catch(() => {});
        }
      }
    } catch (_) {
      // The official account page may still be navigating.
    }
  }

  private confirmSignOutYouTube(): void {
    if (this.youtubeSignOutBusy) {
      return;
    }
    const bridgeAdmin = isBridgeActiveNow() &&
      !isClientTerminalToken(this.bridgeToken) &&
      this.bridgeTokenRole !== 'client';
    const message = bridgeAdmin
      ? tr('将清除本机 YouTube 登录状态并退出 qCloud 上已同步的 YouTube 会话（保留 QID 登录与服务器连接配置）。', this.uiLocale)
      : tr('将清除本机 YouTube 登录状态与本地缓存，之后可随时重新登录或切换账号。', this.uiLocale);
    this.getUIContext().showAlertDialog({
      title: tr('退出 YouTube 账号', this.uiLocale),
      message,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: tr('取消', this.uiLocale),
        action: () => {}
      },
      secondaryButton: {
        value: tr('退出登录', this.uiLocale),
        fontColor: '#D93025',
        action: () => {
          this.signOutYouTube();
        }
      }
    });
  }

  private async signOutYouTube(): Promise<void> {
    if (this.youtubeSignOutBusy) {
      return;
    }
    this.youtubeSignOutBusy = true;
    let cloudCleared = false;
    let cloudFailed = false;
    const isBridgeAdmin = isBridgeActiveNow() &&
      !isClientTerminalToken(this.bridgeToken) &&
      this.bridgeTokenRole !== 'client';
    const isBridgeClient = isBridgeActiveNow() && !isBridgeAdmin;
    try {
      await QtubeQidService.clearLocalYouTubeCookies();
      if (isBridgeAdmin) {
        try {
          await RemoteBridgeClient.logoutSession();
          cloudCleared = true;
          if (this.bridgeVault) {
            this.bridgeVault = {
              qidBound: this.bridgeVault.qidBound,
              qidSub: this.bridgeVault.qidSub,
              qidName: this.bridgeVault.qidName,
              qidEmail: this.bridgeVault.qidEmail,
              qidAvatar: this.bridgeVault.qidAvatar,
              boundAt: this.bridgeVault.boundAt,
              hasCookie: false,
              account: undefined,
              proxyMedia: this.bridgeVault.proxyMedia,
              maxHeight: this.bridgeVault.maxHeight,
              updatedAt: Date.now(),
              sourceDevice: ''
            };
          }
        } catch (_) {
          cloudFailed = true;
        }
      }
      RemoteBridgeClient.clearStreamManifestCache();
      ShortsPreloader.clearAll();
      LocalStreamSolver.prewarmInBackground();
      await this.homeCache?.clearAll().catch(() => {});
      this.profileDetails = undefined;
      this.signingInFinish = false;
      this.loginWebRevision++;
      this.loginRevision++;
      if (this.currentVisibleRouteName() === PROFILE_ROUTE) {
        this.popRoute();
      }
      this.homeFallback = false;
      this.publicFallback = false;
      this.refreshNativeHome();
      this.shortsCards = [];
      this.shortsHasMore = true;
      this.shortsBridgeLoadedAt = 0;
      this.syncShortsDataSource();
      if (this.activeTab === 1) {
        if (isNativeApiMode()) {
          this.loadShortsList(true, false);
        } else {
          this.resetShortsRefreshWeb();
        }
      }
      const notice = cloudFailed
        ? tr('已清除本机登录状态，qCloud 云端退出失败，请稍后重试', this.uiLocale)
        : (isBridgeClient
          ? tr('已退出本机 YouTube 账号（云端会话需在主设备退出）', this.uiLocale)
          : (cloudCleared
            ? tr('已退出 YouTube 账号并清理 qCloud 同步会话', this.uiLocale)
            : tr('已退出 YouTube 账号', this.uiLocale)));
      this.bridgeStatusText = notice;
      try {
        this.getUIContext().getPromptAction().showToast({ message: notice });
      } catch (_) {}
      QmartBugSdk.addBreadcrumb('auth', 'Signed out of YouTube');
    } finally {
      this.youtubeSignOutBusy = false;
    }
  }

  @Builder
  pcSubpageHeader(title: string, useSettingsBg: boolean = false) {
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
      .backgroundColor(useSettingsBg ? SETTINGS_BG : $r('app.color.page_surface'))
  }

  private mineRouteTitle(name: string): string {
    if (name === DOWNLOADS_ROUTE) {
      return tr('下载', this.uiLocale);
    }
    if (name.startsWith(BROWSE_PREFIX)) {
      return this.browseTitles.get(name) ?? tr('频道', this.uiLocale);
    }
    if (name === LOGIN_ROUTE) {
      return tr('登录 YouTube', this.uiLocale);
    }
    if (name === BROWSER_ROUTE) {
      return tr('网页版 / 浏览器验证', this.uiLocale);
    }
    if (name === PROFILE_ROUTE) {
      return tr('个人详情', this.uiLocale);
    }
    if (name === LOCALE_ROUTE) {
      return tr('语言与地区', this.uiLocale);
    }
    if (name === TRANSLATION_ROUTE) {
      return tr('翻译设置', this.uiLocale);
    }
    if (name === PLAYBACK_ROUTE) {
      return tr('播放设置', this.uiLocale);
    }
    if (name === APPEARANCE_ROUTE) {
      return tr('外观', this.uiLocale);
    }
    if (name === APP_ICON_ROUTE) {
      return tr('应用图标', this.uiLocale);
    }
    if (name === BRIDGE_ROUTE) {
      return 'qCloud';
    }
    if (name === BRIDGE_CONNECTION_ROUTE) {
      return this.l10n('连接与凭据同步', 'Connection & Credential Sync');
    }
    if (name === BRIDGE_TOKENS_ROUTE) {
      return this.l10n('多终端访问令牌', 'Multi-Device Access Tokens');
    }
    if (name === BRIDGE_MEDIA_ROUTE) {
      return this.l10n('媒体传输与画质上限', 'Media Relay & Max Quality');
    }
    if (name === BRIDGE_OTA_ROUTE) {
      return this.l10n('服务端热更新（OTA）', 'Server Hot Update (OTA)');
    }
    if (name === VPS_UPGRADE_DOMAIN_ROUTE) {
      return this.l10n('为 qCloud 补绑域名与自动 HTTPS', 'Upgrade qCloud to Domain + HTTPS');
    }
    if (name === VPS_INSTALLER_ROUTE) {
      return this.l10n('一键部署 qCloud', 'Guided qCloud Deployment');
    }
    return '';
  }

  @Builder
  mineSplitHeader(title: string, useSettingsBg: boolean = true) {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
        SymbolGlyph(isRtlLocale(this.uiLocale) ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_left'))
          .fontSize(20).fontColor([INK])
      }.width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText(tr('返回', this.uiLocale))
        .onClick(() => this.popRoute())
      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(INK)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (54 + this.topSafeInset()))
    .padding({
      left: 12,
      right: 12 + this.feedCutoutRight + (IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0),
      top: IS_PC_DEVICE ? 0 : (this.topSafeInset() + 4),
      bottom: IS_PC_DEVICE ? 0 : 4
    })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(useSettingsBg ? SETTINGS_BG : $r('app.color.page_surface'))
  }

  @Builder
  mineRouteBody(name: string, inSplitPane: boolean) {
    if (name === DOWNLOADS_ROUTE) {
      Column() {
        this.downloadList()
      }.width('100%').layoutWeight(1)
    } else if (name.startsWith(BROWSE_PREFIX)) {
      NativeBrowsePage({
        path: name.slice(BROWSE_PREFIX.length),
        section: 'detail',
        viewportWidth: inSplitPane ? this.mineDetailViewportWidth() : (IS_PC_DEVICE ? this.contentViewportWidth() : this.viewportWidth),
        bottomPadding: this.pushedRouteBottomPadding(),
        onVideo: card => this.openHomeCard(card),
        onBrowse: (path, title) => this.openBrowse(path, title),
        onSignIn: () => this.openNativeSignIn()
      }).layoutWeight(1)
    } else if (name === LOGIN_ROUTE) {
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
    } else if (name === BROWSER_ROUTE) {
      Column() {
        this.browserToolbar()
        Stack() {
          ForEach([this.browserWebRevision], (rev: number) => {
            Web({ src: this.browserUrl, controller: this.browserWeb })
              .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
              .javaScriptAccess(true).domStorageAccess(true).fileAccess(true).mediaPlayGestureAccess(true)
              .enableWebAVSession(false)
              .onShowFileSelector((event?: OnShowFileSelectorEvent): boolean => this.handleBrowserFileSelector(event))
              .onControllerAttached(() => {
                if (rev !== this.browserWebRevision) {
                  return;
                }
                this.browserAttached = true;
                if (this.isStudioDesktopUrl(this.browserUrl)) {
                  try {
                    this.browserWeb.setCustomUserAgent(WEB_UA);
                  } catch (_) {}
                }
                WebPowerCoordinator.markWebReady();
                this.preconnectWebOnce();
                if (this.browserVisible && !this.inBackground) {
                  WebPowerCoordinator.wakeController(this.browserWeb, 'browser-web');
                }
              })
              .onPageBegin(event => {
                if (rev !== this.browserWebRevision) {
                  return;
                }
                this.browserLoading = true;
                this.updateBrowserNavState(event?.url);
              })
              .onPageEnd(event => {
                if (rev !== this.browserWebRevision) {
                  return;
                }
                this.browserLoading = false;
                this.updateBrowserNavState(event?.url);
              })
              .onTitleReceive(event => {
                if (rev === this.browserWebRevision && event?.title) {
                  this.browserTitle = event.title;
                }
              })
              .onRenderExited(event => {
                if (rev !== this.browserWebRevision) {
                  return;
                }
                this.browserAttached = false;
                WebPowerCoordinator.noteRendererExited('browser-web', event?.renderExitReason);
                WebPowerCoordinator.releaseOnly('browser-web');
                if (this.browserVisible && !this.inBackground) {
                  this.browserWeb = new webview.WebviewController();
                  this.browserWebRevision++;
                }
              })
              .onRenderProcessNotResponding(data => {
                if (rev === this.browserWebRevision) {
                  WebPowerCoordinator.noteRendererNotResponding(this.browserWeb, 'browser-web', data);
                }
              })
              .width('100%').height('100%')
          }, (rev: number) => rev.toString())
        }.width('100%').layoutWeight(1)
      }.width('100%').layoutWeight(1)
    } else if (name === PROFILE_ROUTE) {
      Scroll() {
        Column() {
          Column({ space: 12 }) {
            if (this.profileDetails?.avatar) {
              Image(this.profileDetails.avatar).width(72).height(72).borderRadius(36).objectFit(ImageFit.Cover)
                .sourceSize({ width: 216, height: 216 }).draggable(false)
            } else {
              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.person')).fontSize(28).fontColor([INK])
              }.width(64).height(64).borderRadius(32).backgroundColor(LIGHT)
                .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
            }
            Text(this.profileDetails?.title || tr('YouTube 账号', this.uiLocale)).fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK)
            if (this.profileDetails?.subtitle) {
              Text(this.profileDetails.subtitle).fontSize(14).fontColor(MUTED)
            }
            if (!this.profileDetails?.signedIn) {
              Button(tr('登录 YouTube', this.uiLocale)).onClick(() => this.openNativeSignIn())
            } else {
              Button(tr('退出 YouTube 账号', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(38).fontSize(13.5).fontColor('#D93025').backgroundColor(LIGHT)
                .padding({ left: 16, right: 16 })
                .enabled(!this.youtubeSignOutBusy)
                .onClick(() => this.confirmSignOutYouTube())
            }
            Button(tr('网页版 / 浏览器验证', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .height(38).fontSize(13.5).fontColor(this.accent).backgroundColor(LIGHT)
              .padding({ left: 16, right: 16 })
              .onClick(() => this.openYouTubeBrowser(DEFAULT_BROWSER_URL))
          }.width('100%').constraintSize({ maxWidth: 580 }).padding(20).alignItems(HorizontalAlign.Start)
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === LOCALE_ROUTE) {
      Scroll() {
        Column() {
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
            Column() {
              this.contentRegionPickerRow()
            }.width('100%').margin({ top: 12 })
            if (this.settingsMessage) {
              Text(this.settingsMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === TRANSLATION_ROUTE) {
      Scroll() {
        Column() {
          Column({ space: 14 }) {
            Text(tr('翻译引擎', this.uiLocale)).fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED).margin({ left: 4 })
            Column({ space: 0 }) {
              this.translationProviderCard('google', tr('Google 翻译（默认）', this.uiLocale))
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 46, right: 16 })
              this.translationProviderCard('bing', tr('Microsoft 翻译', this.uiLocale))
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 46, right: 16 })
              this.translationProviderCard('openai_compatible', tr('自定义 AI 翻译（OpenAI 兼容）', this.uiLocale))
            }.width('100%').borderRadius(18).clip(true)
              .backgroundColor($r('app.color.settings_group_surface'))
              .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

            if (this.translationProvider === 'openai_compatible') {
              Column({ space: 12 }) {
                Column({ space: 6 }) {
                  Text(tr('API 地址（OpenAI 兼容端点）', this.uiLocale)).fontSize(12.5).fontColor(MUTED)
                  TextInput({ text: this.draftTranslationAiBaseUrl, placeholder: DEFAULT_OPENAI_BASE_PLACEHOLDER })
                    .height(44).fontSize(14).fontColor(INK).placeholderColor(MUTED)
                    .backgroundColor(LIGHT).borderRadius(12)
                    .onChange((val: string) => { this.draftTranslationAiBaseUrl = val; })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Text(tr('模型名称', this.uiLocale)).fontSize(12.5).fontColor(MUTED)
                  TextInput({ text: this.draftTranslationAiModel, placeholder: DEFAULT_OPENAI_MODEL_PLACEHOLDER })
                    .height(44).fontSize(14).fontColor(INK).placeholderColor(MUTED)
                    .backgroundColor(LIGHT).borderRadius(12)
                    .onChange((val: string) => { this.draftTranslationAiModel = val; })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Text('API Key').fontSize(12.5).fontColor(MUTED)
                  TextInput({ text: this.draftTranslationAiApiKey, placeholder: tr('仅保存在本机，不会上传至 qCloud', this.uiLocale) })
                    .type(InputType.Password).showPasswordIcon(true)
                    .height(44).fontSize(14).fontColor(INK).placeholderColor(MUTED)
                    .backgroundColor(LIGHT).borderRadius(12)
                    .onChange((val: string) => { this.draftTranslationAiApiKey = val; })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Column({ space: 6 }) {
                  Text(tr('自定义系统提示词（可选）', this.uiLocale)).fontSize(12.5).fontColor(MUTED)
                  TextInput({ text: this.draftTranslationAiPrompt, placeholder: tr('留空则使用默认社交媒体翻译提示词', this.uiLocale) })
                    .height(44).fontSize(14).fontColor(INK).placeholderColor(MUTED)
                    .backgroundColor(LIGHT).borderRadius(12)
                    .onChange((val: string) => { this.draftTranslationAiPrompt = val; })
                }.width('100%').alignItems(HorizontalAlign.Start)

                Row({ space: 10 }) {
                  Button(tr('保存配置', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                    .layoutWeight(1).height(42).fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(SURFACE).backgroundColor(this.accent)
                    .onClick(() => { this.saveTranslationAiConfig(); })
                  Button(this.translationTestBusy ? tr('正在测试翻译…', this.uiLocale) : tr('测试翻译', this.uiLocale),
                    { type: ButtonType.Capsule, stateEffect: true })
                    .layoutWeight(1).height(42).fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(INK).backgroundColor(LIGHT)
                    .enabled(!this.translationTestBusy)
                    .onClick(() => { this.testTranslationConnection(); })
                }.width('100%').padding({ top: 4 })

                if (this.translationStatusText) {
                  Text(this.translationStatusText)
                    .fontSize(12.5)
                    .fontColor(this.translationStatusError ? '#D93025' : this.accent)
                }
                if (this.translationPreviewText) {
                  Text(this.translationPreviewText)
                    .fontSize(13)
                    .fontColor(INK)
                    .width('100%')
                    .padding(10)
                    .borderRadius(10)
                    .backgroundColor(LIGHT)
                }
              }.width('100%').padding(16).borderRadius(18)
                .backgroundColor($r('app.color.settings_group_surface'))
                .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
                .alignItems(HorizontalAlign.Start)
            } else {
              Row({ space: 10 }) {
                Button(this.translationTestBusy ? tr('正在测试翻译…', this.uiLocale) : tr('测试翻译', this.uiLocale),
                  { type: ButtonType.Capsule, stateEffect: true })
                  .height(38).padding({ left: 18, right: 18 }).fontSize(13.5).fontWeight(FontWeight.Medium)
                  .fontColor(INK).backgroundColor($r('app.color.settings_group_surface'))
                  .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
                  .enabled(!this.translationTestBusy)
                  .onClick(() => { this.testTranslationConnection(); })
                if (this.translationStatusText) {
                  Text(this.translationStatusText)
                    .fontSize(12.5)
                    .fontColor(this.translationStatusError ? '#D93025' : this.accent)
                    .layoutWeight(1)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }.width('100%').alignItems(VerticalAlign.Center)
              if (this.translationPreviewText) {
                Text(this.translationPreviewText)
                  .fontSize(13).fontColor(INK).width('100%').padding(12).borderRadius(14)
                  .backgroundColor($r('app.color.settings_group_surface'))
                  .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
              }
            }

            Text(tr('目标语言', this.uiLocale)).fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED).margin({ left: 4, top: 4 })
            Column({ space: 0 }) {
              ForEach(TRANSLATION_TARGET_LANGUAGES, (opt: TranslationLanguageOption, idx: number) => {
                Column({ space: 0 }) {
                  if (idx > 0) {
                    Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 16, right: 16 })
                  }
                  Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
                    Row({ space: 12 }) {
                      Text(opt.code === 'auto' ? tr(opt.name, this.uiLocale) : opt.name)
                        .fontSize(15)
                        .fontWeight(this.translationTargetLang === opt.code ? FontWeight.Medium : FontWeight.Normal)
                        .fontColor(INK).layoutWeight(1)
                      if (this.translationTargetLang === opt.code) {
                        SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([this.accent])
                      }
                    }.width('100%').padding({ left: 16, right: 16, top: 13, bottom: 13 }).alignItems(VerticalAlign.Center)
                  }
                    .width('100%')
                    .backgroundColor(Color.Transparent)
                    .accessibilitySelected(this.translationTargetLang === opt.code)
                    .onClick(() => { this.chooseTranslationTarget(opt.code); })
                }
              }, (opt: TranslationLanguageOption) => opt.code)
            }.width('100%').borderRadius(18).clip(true)
              .backgroundColor($r('app.color.settings_group_surface'))
              .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
          }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === PLAYBACK_ROUTE) {
      Scroll() {
        Column() {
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
            Text(tr('WLAN 默认清晰度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 10 })
            ForEach(NETWORK_QUALITY_CHOICES, (choice: SettingChoice) => {
              SettingChoiceButton({
                label: choice.label, selected: this.qualityWifi === choice.value,
                onSelect: () => {
                  this.qualityWifi = choice.value;
                  this.storeSetting('qualityWifi', choice.value);
                }
              })
            }, (choice: SettingChoice) => 'wifi:' + choice.value)
            Text(tr('移动数据默认清晰度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 10 })
            ForEach(NETWORK_QUALITY_CHOICES, (choice: SettingChoice) => {
              SettingChoiceButton({
                label: choice.label, selected: this.qualityCellular === choice.value,
                onSelect: () => {
                  this.qualityCellular = choice.value;
                  this.storeSetting('qualityCellular', choice.value);
                }
              })
            }, (choice: SettingChoice) => 'cell:' + choice.value)
            Column({ space: 0 }) {
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.arrow_clockwise'))
                Text(tr('首页隐藏已看视频', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.homeHideWatched }).selectedColor(this.accent)
                  .accessibilityText(tr('首页隐藏已看视频', this.uiLocale)).onChange((enabled: boolean) => {
                    this.homeHideWatched = enabled;
                    this.storeSetting('homeHideWatched', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.clock'))
                Text(tr('同步 YouTube 观看历史', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.syncYtHistory }).selectedColor(this.accent)
                  .accessibilityText(tr('同步 YouTube 观看历史', this.uiLocale)).onChange((enabled: boolean) => {
                    this.syncYtHistory = enabled;
                    this.storeSetting('syncYtHistory', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.play_circle'))
                Text(tr('在订阅页隐藏 Shorts', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.hideSubShorts }).selectedColor(this.accent)
                  .accessibilityText(tr('在订阅页隐藏 Shorts', this.uiLocale)).onChange((enabled: boolean) => {
                    this.hideSubShorts = enabled;
                    this.storeSetting('hideSubShorts', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.clock'))
                Text(tr('断点续播', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.resumeEnabled }).selectedColor(this.accent)
                  .accessibilityText(tr('断点续播', this.uiLocale)).onChange((enabled: boolean) => {
                    this.resumeEnabled = enabled;
                    this.storeSetting('resumeEnabled', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.forward_end_fill'))
                Text(tr('自动连播', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.autoplayNext }).selectedColor(this.accent)
                  .accessibilityText(tr('自动连播', this.uiLocale)).onChange((enabled: boolean) => {
                    this.autoplayNext = enabled;
                    this.storeSetting('autoplayNext', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.display'))
                Text(tr('小窗播放（悬浮窗）', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.miniPlayerEnabled }).selectedColor(this.accent)
                  .accessibilityText(tr('小窗播放（悬浮窗）', this.uiLocale)).onChange((enabled: boolean) => {
                    this.miniPlayerEnabled = enabled;
                    this.storeSetting('miniPlayerEnabled', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.translate'))
                Text(tr('自动翻译字幕', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.autoTranslateCaptions }).selectedColor(this.accent)
                  .accessibilityText(tr('自动翻译字幕', this.uiLocale)).onChange((enabled: boolean) => {
                    this.autoTranslateCaptions = enabled;
                    this.storeSetting('autoTranslateCaptions', enabled);
                  })
              }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              if (deviceInfo.deviceType !== '2in1' && deviceInfo.deviceType !== 'tv') {
                Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
                Row({ space: 12 }) {
                  this.qmartRowIconBadge($r('sys.symbol.display'))
                  Text(tr('硬件解码', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.hardwareDecode }).selectedColor(this.accent)
                    .accessibilityText(tr('硬件解码', this.uiLocale)).onChange((enabled: boolean) => {
                      this.hardwareDecode = enabled;
                      this.storeSetting('hardwareDecodeV4', enabled);
                    })
                }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
              }
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Row({ space: 12 }) {
                this.qmartRowIconBadge($r('sys.symbol.bluetooth'))
                Column({ space: 2 }) {
                  Text(tr('蓝牙音画自动同步', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
                  Text(
                    this.audioOutputRouteLabel() +
                    (this.audioAutoDelayMs !== 0 ? (' · ' + this.formatAudioDelayMs(this.audioAutoDelayMs)) : '')
                  ).fontSize(12.5).fontColor(MUTED)
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.bluetoothAutoSync }).selectedColor(this.accent)
                  .accessibilityText(tr('蓝牙音画自动同步', this.uiLocale)).onChange((enabled: boolean) => {
                    this.bluetoothAutoSync = enabled;
                    AudioSyncManager.refreshSettings(enabled, this.audioDelayMs);
                    this.storeSetting('bluetoothAutoSync', enabled);
                  })
              }.width('100%').padding({ left: 16, right: 16, top: 13, bottom: 13 }).alignItems(VerticalAlign.Center)
              Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })
              Column({ space: 10 }) {
                Row({ space: 12 }) {
                  this.qmartRowIconBadge($r('sys.symbol.waveform'))
                  Column({ space: 2 }) {
                    Text(tr('音画同步微调', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
                    Text(
                      tr('当前生效', this.uiLocale) + ' ' + this.formatAudioDelayMs(this.audioEffectiveDelayMs)
                    ).fontSize(12.5).fontColor(MUTED)
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (this.audioDelayMs !== 0) {
                    Button(tr('重置', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                      .fontSize(12)
                      .fontColor(this.accent)
                      .backgroundColor(SURFACE)
                      .height(28)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => this.resetAudioDelayMs())
                  }
                }.width('100%')
                Row({ space: 10 }) {
                  Button({ type: ButtonType.Circle, stateEffect: true }) {
                    SymbolGlyph($r('sys.symbol.minus')).fontSize(15).fontColor([INK])
                  }
                    .width(34)
                    .height(34)
                    .backgroundColor(SURFACE)
                    .enabled(this.audioDelayMs > MIN_MANUAL_AUDIO_DELAY_MS)
                    .opacity(this.audioDelayMs > MIN_MANUAL_AUDIO_DELAY_MS ? 1 : 0.4)
                    .accessibilityText('-25 ms')
                    .onClick(() => this.adjustAudioDelayMs(-25))
                  Text(this.formatAudioDelayMs(this.audioDelayMs))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(INK)
                    .layoutWeight(1)
                    .textAlign(TextAlign.Center)
                  Button({ type: ButtonType.Circle, stateEffect: true }) {
                    SymbolGlyph($r('sys.symbol.plus')).fontSize(15).fontColor([INK])
                  }
                    .width(34)
                    .height(34)
                    .backgroundColor(SURFACE)
                    .enabled(this.audioDelayMs < MAX_MANUAL_AUDIO_DELAY_MS)
                    .opacity(this.audioDelayMs < MAX_MANUAL_AUDIO_DELAY_MS ? 1 : 0.4)
                    .accessibilityText('+25 ms')
                    .onClick(() => this.adjustAudioDelayMs(25))
                }.width('100%').padding({ left: 36 })
              }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }.width('100%').backgroundColor(SETTINGS_CARD).borderRadius(22).clip(true)
              .border({ width: 0.5, color: $r('app.color.settings_group_edge') }).margin({ top: 10 })
            if (this.settingsMessage) {
              Text(this.settingsMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === APPEARANCE_ROUTE) {
      Scroll() {
        Column() {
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

            Text(tr('沉浸光感强度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 9 })
            ForEach(GLASS_INTENSITY_CHOICES, (option: SettingChoice) => {
              SettingChoiceButton({
                label: option.label,
                selected: this.glassIntensity === option.value,
                onSelect: () => this.chooseGlassIntensity(option.value as GlassIntensity)
              })
            }, (option: SettingChoice) => option.value)

            Text(tr('底栏高度', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 9 })
            Row({ space: 9 }) {
              ForEach(TAB_HEIGHTS, (height: number) => {
                Button(height.toString() + ' vp', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(44).layoutWeight(1).fontSize(14)
                  .fontWeight(this.tabHeight === height ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(this.tabHeight === height ? SURFACE : INK)
                  .backgroundColor(this.tabHeight === height ? this.accent : SETTINGS_CARD)
                  .border({ width: 0.5, color: this.tabHeight === height ? Color.Transparent : $r('app.color.settings_group_edge') })
                  .accessibilityText(height.toString() + ' vp' + (this.tabHeight === height ? tr('，已选中', this.uiLocale) : ''))
                  .onClick(() => this.chooseTabHeight(height))
              }, (height: number) => height.toString())
            }.width('100%')
            if (this.appearanceMessage) {
              Text(this.appearanceMessage).fontColor(MUTED).fontSize(12)
            }
          }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === APP_ICON_ROUTE) {
      Scroll() {
        Column() {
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
          }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16, top: 14, bottom: 28 + this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === BRIDGE_ROUTE) {
      Scroll() {
        Column() {
          this.qCloudOverviewContent()
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === BRIDGE_CONNECTION_ROUTE) {
      Scroll() {
        Column() {
          this.qCloudConnectionContent()
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === BRIDGE_TOKENS_ROUTE) {
      Scroll() {
        Column() {
          this.qCloudTokensContent()
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === BRIDGE_MEDIA_ROUTE) {
      Scroll() {
        Column() {
          this.qCloudMediaContent()
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === BRIDGE_OTA_ROUTE) {
      Scroll() {
        Column() {
          this.qCloudOtaContent()
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    } else if (name === VPS_INSTALLER_ROUTE || name === VPS_UPGRADE_DOMAIN_ROUTE) {
      Scroll() {
        Column() {
          Column() {
            VpsInstallerWizard({
              upgradeDomainOnly: name === VPS_UPGRADE_DOMAIN_ROUTE,
              onOpenLocalLogin: () => this.openNativeSignIn(),
              onRequestQidLogin: () => { this.navigateToL1Qid(); },
              onCompleted: (newUrl: string, newToken: string, newVer: string, otaCapable?: boolean) => {
                const normalizedUrl = normalizeBridgeUrl(newUrl);
                const cleanToken = (newToken || '').trim();
                if (normalizedUrl) {
                  this.bridgeUrl = normalizedUrl;
                }
                if (cleanToken) {
                  this.bridgeToken = cleanToken;
                }
                this.bridgeEnabled = true;
                if (newVer) {
                  this.evaluateBridgeApiVersion(newVer, Boolean(otaCapable), false);
                }
                this.draftSshHost = this.savedSshHost || extractHostFromBridgeUrl(normalizedUrl || newUrl);
                this.draftSshUser = this.savedSshUser || 'root';
                this.draftSshPassword = this.savedSshPassword || '';
                this.saveBridgeSettings(false).then(() => {
                  this.saveAndTestBridge().catch(() => {});
                }).catch(() => {
                  this.resetFeedsForCloudSync();
                });
                this.popRoute();
              }
            })
          }.width('100%').constraintSize({ maxWidth: 580 }).padding({ bottom: this.pushedRouteBottomPadding() })
        }.width('100%').alignItems(HorizontalAlign.Center)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }
  }

  @Builder
  mineSplitNavDestination(name: string) {
    NavDestination() {
      Column() {
        if (name !== BROWSER_ROUTE) {
          this.mineSplitHeader(this.mineRouteTitle(name), this.isSettingsBgRoute(name))
        }
        this.mineRouteBody(name, true)
      }.width('100%').height('100%')
        .backgroundColor(this.isSettingsBgRoute(name) ? SETTINGS_BG : $r('app.color.page_surface'))
    }
    .hideTitleBar(true)
    .backgroundColor(this.isSettingsBgRoute(name) ? SETTINGS_BG : $r('app.color.page_surface'))
    .onShown(() => {
      this.syncMineSplitDepth();
      this.applyMineRouteEnterEffects(name);
    })
    .onHidden(() => {
      if (name === LOGIN_ROUTE) {
        this.loginVisible = false;
        if (this.loginAttached) {
          WebPowerCoordinator.sleepController(this.loginWeb, 'login-web', false);
        } else {
          WebPowerCoordinator.release('login-web');
        }
      } else if (name === BROWSER_ROUTE) {
        this.browserVisible = false;
        if (this.browserAttached) {
          WebPowerCoordinator.sleepController(this.browserWeb, 'browser-web', false);
        } else {
          WebPowerCoordinator.release('browser-web');
        }
      }
    })
    .onDisAppear(() => {
      this.onMineRouteDisappear(name);
      this.syncMineSplitDepth();
    })
    .onBackPressed(() => {
      if (name === BROWSER_ROUTE) {
        return this.handleBrowserBack();
      }
      if (this.closeWatchOnBack()) {
        return true;
      }
      this.popRoute();
      return true;
    })
  }

  @Builder
  mineSplitEmptyDetail() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 12 }) {
        Image(appIconResource(this.appIconId))
          .width(64).height(64).borderRadius(16).objectFit(ImageFit.Cover).clip(true).draggable(false)
        Text('Qtube')
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK)
      }
      .alignItems(HorizontalAlign.Center)
    }.width('100%').height('100%').backgroundColor(SETTINGS_BG)
  }

  @Builder
  settingsLeftSidebarPane() {
    Scroll() {
      Column({ space: 14 }) {
        Text(tr('设置', this.uiLocale))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .width('100%')
          .padding({ left: 4, top: IS_PC_DEVICE ? 4 : 6, bottom: 2 })
        this.mineSettings()
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({
        top: IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : 12,
        left: 14,
        right: 14,
        bottom: this.feedBottomReserve(24)
      })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .backgroundColor(SETTINGS_BG)
  }

  @Builder
  mineLeftSidebarPane() {
    ForEach(['mine:' + this.loginRevision.toString() + ':' + this.contentLanguage + ':' + this.contentRegion],
      (_route: string) => {
        NativeBrowsePage({
          path: '/feed/you',
          section: 'mine',
          viewportWidth: this.resolvedMineSidebarWidth(),
          activeMineRoute: this.mineSplitRoot,
          topPadding: IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (this.topSafeInset() + 12),
          bottomPadding: this.feedBottomReserve(20),
          onVideo: card => this.openHomeCard(card),
          onBrowse: (path, title) => this.openMineL1Browse(path, title),
          onSignIn: () => this.openNativeSignIn(true),
          onSignOut: () => this.confirmSignOutYouTube(),
          onDownloads: () => this.openMineL1Route(DOWNLOADS_ROUTE),
          onProfile: (profile?: BrowseSnapshot) => {
            this.profileDetails = profile;
            this.openMineL1Route(PROFILE_ROUTE);
          },
          onToggleHideSubShorts: (hide: boolean) => {
            this.hideSubShorts = hide;
            this.storeSetting('hideSubShorts', hide);
          },
          mineSettings: () => { this.mineSettings(); }
        })
      }, (route: string) => route)
  }

  @Builder
  mineRightDetailPane() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.mineSplitRoot.length > 0) {
        Navigation(this.mineSplitRoutes) {
          Column() {
            ForEach([this.mineSplitRoot], (rootRoute: string) => {
              Column() {
                if (rootRoute !== BROWSER_ROUTE) {
                  this.mineSplitHeader(this.mineRouteTitle(rootRoute), this.isSettingsBgRoute(rootRoute))
                }
                this.mineRouteBody(rootRoute, true)
              }
              .width('100%')
              .height('100%')
              .backgroundColor(this.isSettingsBgRoute(rootRoute) ? SETTINGS_BG : $r('app.color.page_surface'))
              .onAppear(() => {
                this.applyMineRouteEnterEffects(rootRoute);
              })
              .onDisAppear(() => {
                this.onMineRouteDisappear(rootRoute);
              })
            }, (rootRoute: string) => 'mine-root:' + rootRoute)
          }.width('100%').height('100%')
            .backgroundColor(this.isSettingsBgRoute(this.mineSplitActiveRoute || this.mineSplitRoot) ? SETTINGS_BG : $r('app.color.page_surface'))
        }
        .mode(NavigationMode.Stack)
        .hideTitleBar(true)
        .hideToolBar(true)
        .hideBackButton(true)
        .navDestination(this.mineSplitNavDestination)
        .backgroundColor(this.isSettingsBgRoute(this.mineSplitActiveRoute || this.mineSplitRoot) ? SETTINGS_BG : $r('app.color.page_surface'))
        .width('100%')
        .height('100%')
        .translate({ x: this.mineDetailEnterOffsetX })
        .opacity(this.mineDetailEnterOpacity)
      } else {
        this.mineSplitEmptyDetail()
      }
    }.width('100%').height('100%').backgroundColor(SETTINGS_BG)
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
            routeActive: this.activeRouteName === SEARCH_ROUTE,
            onVideo: card => this.openHomeCard(card),
            onBrowse: (path, title) => this.openBrowse(path, title)
          }).layoutWeight(1)
        }.width('100%').height('100%')
      }.title(IS_PC_DEVICE ? '' : tr('搜索', this.uiLocale)).hideTitleBar(IS_PC_DEVICE)
        .backgroundColor($r('app.color.page_surface'))
        .onShown(() => this.syncNavDepth())
        .onDisAppear(() => this.syncNavDepth())
        .onBackPressed(() => this.closeWatchOnBack())
    } else if (this.isMineSplitRoute(name)) {
      NavDestination() {
        Column() {
          if (IS_PC_DEVICE && name !== BROWSER_ROUTE) {
            this.pcSubpageHeader(this.mineRouteTitle(name), this.isSettingsBgRoute(name))
          }
          this.mineRouteBody(name, false)
        }.width('100%').height('100%')
      }
      .title((IS_PC_DEVICE || name === BROWSER_ROUTE) ? '' : this.mineRouteTitle(name))
      .hideTitleBar(IS_PC_DEVICE || name === BROWSER_ROUTE)
      .backgroundColor(this.isSettingsBgRoute(name) ? SETTINGS_BG : $r('app.color.page_surface'))
      .onShown(() => {
        this.syncNavDepth();
        this.applyMineRouteEnterEffects(name);
      })
      .onHidden(() => {
        if (name === LOGIN_ROUTE) {
          this.loginVisible = false;
          if (this.loginAttached) {
            WebPowerCoordinator.sleepController(this.loginWeb, 'login-web', false);
          } else {
            WebPowerCoordinator.release('login-web');
          }
        } else if (name === BROWSER_ROUTE) {
          this.browserVisible = false;
          if (this.browserAttached) {
            WebPowerCoordinator.sleepController(this.browserWeb, 'browser-web', false);
          } else {
            WebPowerCoordinator.release('browser-web');
          }
        }
      })
      .onDisAppear(() => {
        this.syncNavDepth();
        this.onMineRouteDisappear(name);
      })
      .onBackPressed(() => name === BROWSER_ROUTE ? this.handleBrowserBack() : this.closeWatchOnBack())
    }
  }

  private l10n(zh: string, _en: string): string {
    return tr(zh, this.uiLocale);
  }

  private needsOnboarding(): boolean {
    return !this.onboardingCompleted;
  }

  private openLegalDocument(docId: LegalDocId): void {
    AppStorage.setOrCreate('qtubeLegalDialogDoc', docId);
    try {
      this.legalDocumentDialog.open();
    } catch (_) {}
  }

  private async requestOnboardingPrivacyConsent(): Promise<boolean> {
    if (this.onboardingLegalAgreed) {
      return true;
    }
    if (this.onboardingPrivacyResolve) {
      return false;
    }
    return new Promise<boolean>((resolve) => {
      this.onboardingPrivacyResolve = (accepted: boolean) => {
        if (accepted) {
          this.onboardingLegalAgreed = true;
        }
        resolve(accepted);
      };
      try {
        this.welcomePrivacyDialog.open();
      } catch (_) {
        this.finishOnboardingPrivacyConsent(false);
      }
    });
  }

  private finishOnboardingPrivacyConsent(accepted: boolean): void {
    const resolve = this.onboardingPrivacyResolve;
    if (!resolve) {
      return;
    }
    this.onboardingPrivacyResolve = null;
    try {
      this.welcomePrivacyDialog.close();
    } catch (_) {
      resolve(false);
      return;
    }
    resolve(accepted);
  }

  private async completeOnboarding(legalAccepted: boolean): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (ctx) {
      await OnboardingPreferences.markCompleted(ctx, legalAccepted);
    } else {
      AppStorage.setOrCreate(ONBOARDING_COMPLETED_KEY, true);
      if (legalAccepted) {
        AppStorage.setOrCreate(LEGAL_ACCEPTED_KEY, true);
      }
    }
    if (!this.initialFeedBootstrapped) {
      this.initialFeedBootstrapped = true;
      LocalStreamSolver.prewarmInBackground();
      this.loadCachedHome();
      this.consumePendingContinue();
    }
  }

  private async beginOnboardingQidLogin(): Promise<void> {
    if (this.qidBusy) {
      return;
    }
    if (!(await this.requestOnboardingPrivacyConsent())) {
      return;
    }
    await this.startQidLogin();
  }

  private async skipOnboardingLogin(): Promise<void> {
    if (this.qidBusy) {
      return;
    }
    if (!(await this.requestOnboardingPrivacyConsent())) {
      return;
    }
    this.stopQidPolling();
    await this.completeOnboarding(true);
  }

  private stopQidPolling(): void {
    if (this.qidPollTimer >= 0) {
      clearTimeout(this.qidPollTimer);
      this.qidPollTimer = -1;
    }
    this.qidPollInFlight = false;
    this.qidPollHandle = undefined;
    QtubeQidService.cancelPendingLogin();
  }

  private syncBridgeDraftsFromStorage(): void {
    const cfg = readBridgeConfigFromStorage();
    if (cfg.serverUrl) this.bridgeUrl = cfg.serverUrl;
    if (cfg.token) this.bridgeToken = cfg.token;
    this.bridgeTokenRole = isClientTerminalToken(this.bridgeToken) ? 'client' : 'admin';
    this.newlyCreatedToken = '';
    this.newlyCreatedTokenUrl = '';
    this.newlyCreatedTokenLabel = '';
    this.bridgeEnabled = cfg.enabled;
    this.bridgeProxyMedia = cfg.proxyMedia;
    this.bridgeMaxHeight = cfg.maxHeight;
    if (cfg.sshHost) this.draftSshHost = cfg.sshHost;
    if (cfg.sshUser) this.draftSshUser = cfg.sshUser;
    if (cfg.sshPassword) this.draftSshPassword = cfg.sshPassword;
  }

  private async startQidLogin(): Promise<void> {
    if (this.qidBusy) {
      return;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) {
      return;
    }
    this.stopQidPolling();
    this.qidBusy = true;
    this.qidSyncNotice = '';
    try {
      const outcome = await QtubeQidService.beginSignIn(ctx);
      if (outcome.via === 'qmart_broker' && outcome.session) {
        this.qidBusy = false;
        await this.onQidAuthSuccess();
        return;
      }
      if (outcome.pollHandle) {
        this.qidPollHandle = outcome.pollHandle;
        this.qidBusy = false;
        this.scheduleQidPoll(0);
      } else {
        this.qidBusy = false;
      }
    } catch (err) {
      this.qidBusy = false;
      const errMsg = String((err as Error)?.message || err);
      QmartBugSdk.recordError(errMsg, 'qid.signIn');
      this.qidSyncNotice = this.l10n('QID 登录失败：', 'QID sign-in failed: ') + errMsg;
    }
  }

  private scheduleQidPoll(attempt: number): void {
    if (!this.qidPollHandle || attempt >= 60) {
      this.stopQidPolling();
      return;
    }
    if (this.qidPollTimer >= 0) {
      clearTimeout(this.qidPollTimer);
    }
    this.qidPollTimer = setTimeout(() => {
      this.qidPollTimer = -1;
      this.pollQidLoginOnce(attempt);
    }, 2000);
  }

  private async pollQidLoginOnce(attempt: number = 0): Promise<void> {
    const handle = this.qidPollHandle;
    if (!handle || this.qidPollInFlight) {
      return;
    }
    if (this.qidPollTimer >= 0) {
      clearTimeout(this.qidPollTimer);
      this.qidPollTimer = -1;
    }
    this.qidPollInFlight = true;
    try {
      const sess = await QtubeQidService.pollSignInOnce(handle);
      if (sess) {
        this.stopQidPolling();
        await this.onQidAuthSuccess();
        return;
      }
      if (this.qidPollHandle === handle) {
        this.scheduleQidPoll(attempt + 1);
      }
    } catch (err) {
      this.stopQidPolling();
      this.qidSyncNotice = this.l10n('QID 授权已取消或超时：', 'QID login expired: ') + String((err as Error)?.message || err);
    } finally {
      this.qidPollInFlight = false;
    }
  }

  private resolveWebHubUrl(): string {
    if (this.qidCloudServer?.hubUrl) {
      return this.qidCloudServer.hubUrl;
    }
    const clean = normalizeBridgeUrl(this.bridgeUrl);
    if (isSharedSubpathBridgeUrl(clean)) {
      return buildHubUrlFromBridgeUrl(clean);
    }
    return '';
  }

  private openExternalBrowserUrl(rawUrl: string): void {
    const clean = (rawUrl || '').trim();
    if (!clean) return;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) return;
    const want: Want = { action: 'ohos.want.action.viewData', uri: clean };
    ctx.startAbility(want).catch(() => {
      this.copyPlainTextWithNotice(clean, this.l10n('已复制 Web 管理后台地址', 'Copied Web Console URL'));
    });
  }

  private async refreshQidCloudServerSummary(autoApplyIfUnconfigured: boolean = false): Promise<void> {
    if (!QtubeQidService.isSignedIn()) {
      this.qidCloudServer = null;
      return;
    }
    try {
      const srv = await QidCloudVault.getDefaultServer();
      this.qidCloudServer = srv;
      if (autoApplyIfUnconfigured && srv && !normalizeBridgeUrl(this.bridgeUrl)) {
        const deployed = srv.deployedApps[QTUBE_APP_SLUG];
        if (deployed && deployed.hasToken) {
          await this.connectFromQidCloudServer(true);
        } else if (srv.domain) {
          this.qidSyncNotice = trf(
            'QID 已登录并同步节点 {0}，前往「qCloud」可一键部署。',
            [srv.domain],
            this.uiLocale
          );
        }
      }
    } catch (_) {}
  }

  private async connectFromQidCloudServer(silent: boolean = false): Promise<void> {
    const srv = this.qidCloudServer;
    if (!srv || this.qidCloudConnectBusy) return;
    const deployed = srv.deployedApps[QTUBE_APP_SLUG];
    if (!deployed || !deployed.hasToken) return;

    this.qidCloudConnectBusy = true;
    try {
      const creds = await QidCloudVault.decryptServer(srv.id);
      const token = (creds.appTokens[QTUBE_APP_SLUG] || '').trim();
      const targetUrl = normalizeBridgeUrl(
        deployed.endpointUrl || (srv.domain ? QidCloudVault.buildSharedAppUrl(srv.domain, QTUBE_APP_SLUG) : '') || deployed.legacyRootUrl
      );
      if (!targetUrl || token.length < 16) {
        if (!silent) {
          this.bridgeStatusText = this.l10n('QID 中缺少完整的 Qtube 连接信息。', 'Incomplete Qtube credentials in QID.');
        }
        return;
      }
      this.bridgeUrl = targetUrl;
      this.bridgeToken = token;
      this.bridgeEnabled = true;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (context && creds.sshHost) {
        const sshHostPort = formatSshHostWithPort(creds.sshHost, creds.sshPort);
        await BridgePreferences.save(context, {
          enabled: true,
          serverUrl: targetUrl,
          token,
          sshHost: sshHostPort,
          sshUser: creds.sshUsername || 'root',
          sshPassword: creds.sshPassword || ''
        });
      }
      await this.pullCredentialsFromBridge(silent);
    } catch (err) {
      if (!silent) {
        const msg = this.l10n('从 QID 自动连接失败：', 'QID auto-connect failed: ') + String((err as Error)?.message || err);
        this.bridgeStatusText = msg;
        this.qidSyncNotice = msg;
      }
    } finally {
      this.qidCloudConnectBusy = false;
    }
  }

  private async onQidAuthSuccess(): Promise<void> {
    QmartBugSdk.addBreadcrumb('qid', 'QID signed in');
    if (!this.onboardingCompleted) {
      await this.completeOnboarding(true);
    }
    this.qidPulledNoticeActive = false;
    this.qidSyncNotice = this.l10n('QID 登录成功', 'Signed in with QID');
    const url = normalizeBridgeUrl(this.bridgeUrl);
    if (!url) {
      await this.refreshQidCloudServerSummary(true);
      if (!normalizeBridgeUrl(this.bridgeUrl) && !this.qidPulledNoticeActive) {
        this.qidSyncNotice = this.qidCloudServer
          ? trf('QID 已登录（同步节点 {0}），可前往「qCloud」一键部署。',
            [this.qidCloudServer.domain || this.qidCloudServer.sshHost], this.uiLocale)
          : this.l10n('QID 已登录，前往「qCloud」配置或部署后即可拉取凭据。', 'QID signed in. Configure or deploy qCloud to pull credentials.');
      }
      return;
    }
    this.refreshQidCloudServerSummary(false).catch(() => {});
    const localCookie = QtubeQidService.readLocalYouTubeCookies();
    if (isClientTerminalToken(this.bridgeToken)) {
      await this.saveAndTestBridge();
    } else if (!this.bridgeToken.trim() || !localCookie) {
      await this.pullCredentialsFromBridge(true);
    } else if (this.bridgeToken.trim().length >= 16) {
      await this.bindQidToCurrentBridge(true);
    }
  }

  private async signOutQid(): Promise<void> {
    QmartBugSdk.addBreadcrumb('qid', 'QID signed out');
    this.stopQidPolling();
    await QtubeQidService.signOut();
    this.qidCloudServer = null;
    this.clientTokens = [];
    this.newlyCreatedToken = '';
    this.newlyCreatedTokenUrl = '';
    this.newlyCreatedTokenLabel = '';
    this.clientTokenNotice = '';
    if (isClientTerminalToken(this.bridgeToken)) {
      this.bridgeToken = '';
      this.bridgeEnabled = false;
      this.bridgeTokenRole = 'admin';
      await this.saveBridgeSettings(true);
      this.qidSyncNotice = this.l10n('已退出 QID，绑定该 QID 的终端子令牌已停止使用。', 'Signed out of QID; QID-bound terminal token deactivated.');
      return;
    }
    this.qidSyncNotice = this.l10n('已退出 QID', 'Signed out of QID');
  }

  private async bindQidToCurrentBridge(silent: boolean = false): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    const token = this.bridgeToken.trim();
    if (!url || token.length < 16) {
      if (!silent) {
        this.bridgeStatusText = this.l10n('请先填写有效的 qCloud 节点地址和访问令牌。', 'Enter a valid qCloud node URL and token first.');
      }
      return;
    }
    const qid = await QtubeQidService.getValidTokens();
    if (!qid) {
      if (!silent) {
        this.bridgeStatusText = this.l10n('请先登录 QID 统一通行证。', 'Please sign in with QID first.');
      }
      return;
    }
    this.bridgeBusy = true;
    try {
      await this.saveBridgeSettings();
      const res = await RemoteBridgeClient.bindQidToBridge({
        qidIdToken: qid.idToken,
        qidAccessToken: qid.accessToken,
        proxyMedia: this.bridgeProxyMedia,
        maxHeight: this.bridgeMaxHeight,
        sourceDevice: QtubeQidService.deviceLabel()
      }, url, token);
      if (res.vault) {
        this.bridgeVault = res.vault;
      }
      const msg = this.l10n('已将 QID 绑定到 qCloud，其他设备登录 QID 后可直接拉取凭据。', 'QID bound to qCloud. Sign in on other devices to pull credentials.');
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
    } catch (err) {
      const errText = String((err as Error)?.message || err);
      QmartBugSdk.recordError(errText, 'qcloud.bindQid');
      if (!silent) {
        const msg = this.l10n('QID 绑定失败：', 'QID bind failed: ') + errText;
        this.bridgeStatusText = msg;
        this.qidSyncNotice = msg;
      }
    } finally {
      this.bridgeBusy = false;
    }
  }

  private async uploadLocalCredentialsToBridge(silent: boolean = false): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    const token = this.bridgeToken.trim();
    if (!url || token.length < 16) {
      const msg = this.l10n('请先在「qCloud > 连接与凭据同步」配置节点地址和访问令牌。', 'Configure qCloud node URL and access token first.');
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
      return;
    }
    this.bridgeBusy = true;
    if (!silent) {
      this.bridgeStatusText = '';
    }
    try {
      await this.saveBridgeSettings();
      const cookie = QtubeQidService.readLocalYouTubeCookies();
      if (!cookie) {
        const msg = this.l10n('本地未检测到 YouTube 登录凭据，请先登录 YouTube。', 'No local YouTube cookies found. Sign in to YouTube locally first.');
        this.bridgeStatusText = msg;
        this.qidSyncNotice = msg;
        return;
      }
      const qid = await QtubeQidService.getValidTokens();
      const res = await RemoteBridgeClient.syncSessionCredentials({
        cookie,
        qidIdToken: qid?.idToken || '',
        qidAccessToken: qid?.accessToken || '',
        proxyMedia: this.bridgeProxyMedia,
        maxHeight: this.bridgeMaxHeight,
        sourceDevice: QtubeQidService.deviceLabel()
      }, url, token);
      if (res.vault) {
        this.bridgeVault = res.vault;
      }
      if (res.signedIn) {
        await this.resetFeedsForCloudSync();
      }
      const acct = res.account?.name ? (' (' + res.account.name + ')') : '';
      const qidNote = res.vault?.qidBound ? this.l10n(' · 已绑定 QID', ' · QID bound') : '';
      const msg = res.signedIn
        ? (this.l10n('已上传本地 YouTube 凭据到 qCloud', 'Uploaded YouTube credentials to qCloud') + acct + qidNote)
        : this.l10n('凭据已上传，但未识别到有效登录态（请确认已完成 YouTube 登录）。', 'Uploaded, but no signed-in YouTube session detected.');
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
      QmartBugSdk.addBreadcrumb('qcloud', 'Uploaded local credentials');
      if (silent && res.signedIn) {
        try {
          this.getUIContext().getPromptAction().showToast({ message: msg });
        } catch (_) {}
      }
    } catch (err) {
      const errText = String((err as Error)?.message || err);
      QmartBugSdk.recordError(errText, 'qcloud.uploadCredentials');
      const msg = this.l10n('上传凭据失败：', 'Upload failed: ') + errText;
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
    } finally {
      this.bridgeBusy = false;
    }
  }

  private async pullCredentialsFromBridge(silent: boolean = false): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    if (!url) {
      const msg = this.l10n('请先填写 qCloud 节点地址。', 'Enter your qCloud node URL first.');
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
      if (!silent && this.currentVisibleRouteName() !== BRIDGE_CONNECTION_ROUTE) {
        this.pushRoute(BRIDGE_CONNECTION_ROUTE);
      }
      return;
    }
    this.bridgeBusy = true;
    if (!silent) {
      this.bridgeStatusText = '';
    }
    try {
      const qid = await QtubeQidService.getValidTokens();
      if (!qid && this.bridgeToken.trim().length < 16) {
        const msg = this.l10n('请先登录 QID，或填写访问令牌后再拉取。', 'Sign in with QID or enter an access token to pull.');
        this.bridgeStatusText = msg;
        this.qidSyncNotice = msg;
        return;
      }
      const pulled = await RemoteBridgeClient.pullCredentials({
        serverUrl: url,
        bridgeToken: this.bridgeToken.trim(),
        qidIdToken: qid?.idToken || '',
        qidAccessToken: qid?.accessToken || ''
      });
      if (pulled.vault) {
        this.bridgeVault = pulled.vault;
      }
      if (pulled.bridgeToken && pulled.bridgeToken.length >= 16) {
        this.bridgeToken = pulled.bridgeToken;
      }
      this.bridgeProxyMedia = pulled.proxyMedia;
      if (pulled.maxHeight >= 360 && pulled.maxHeight <= 2160) {
        this.bridgeMaxHeight = pulled.maxHeight;
      }
      this.bridgeEnabled = true;
      await this.saveBridgeSettings(false);

      let injectedCount = 0;
      if (pulled.cookie) {
        injectedCount = QtubeQidService.applyPulledYouTubeCookies(pulled.cookie);
      }
      await this.resetFeedsForCloudSync();
      const acct = pulled.account?.name ? (' (' + pulled.account.name + ')') : '';
      const via = pulled.authorizedBy === 'qid' ? ' [QID]' : '';
      const msg = pulled.signedIn
        ? (this.l10n('已从 qCloud 拉取凭据并生效', 'Pulled credentials from qCloud') + acct + via +
          (injectedCount > 0 ? this.l10n(' · 本地同步已就绪', ' · Local synced') : ''))
        : this.l10n('已拉取 qCloud 连接配置，但云端暂无 YouTube 登录态。', 'Pulled qCloud config, but no YouTube login is stored yet.');
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
      this.qidPulledNoticeActive = pulled.signedIn;
      QmartBugSdk.addBreadcrumb('qcloud', 'Pulled credentials');
    } catch (err) {
      const errText = String((err as Error)?.message || err);
      QmartBugSdk.recordError(errText, 'qcloud.pullCredentials');
      const msg = this.l10n('从 qCloud 拉取失败：', 'qCloud pull failed: ') + errText;
      this.bridgeStatusText = msg;
      this.qidSyncNotice = msg;
    } finally {
      this.bridgeBusy = false;
    }
  }

  private async resetFeedsForCloudSync(): Promise<void> {
    RemoteBridgeClient.clearStreamManifestCache();
    ShortsPreloader.clearAll();
    await this.homeCache?.clearAll().catch(() => {});
    this.requestedChip = '';
    this.homeKey = HOME_DEFAULT;
    this.selectedChip = '';
    this.chips = [];
    this.homeCards = [];
    this.recentHomeShownIds.clear();
    this.homeDataSource.replaceAll([]);
    this.shortsCards = [];
    this.shortsHasMore = true;
    this.shortsBridgeLoadedAt = 0;
    this.syncShortsDataSource();
    this.loginRevision++;
    this.refreshNativeHome();
  }

  private async clearLocalHomeCache(): Promise<void> {
    if (this.cacheClearBusy) {
      return;
    }
    this.cacheClearBusy = true;
    try {
      await this.resetFeedsForCloudSync();
      this.getUIContext().getPromptAction().showToast({
        message: this.l10n('已清理本地缓存并重新拉取数据', 'Local cache cleared')
      });
    } catch (_) {
    } finally {
      this.cacheClearBusy = false;
    }
  }

  private async saveBridgeSettings(autoRefreshOnChange: boolean = true): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return;
    }
    const prevCfg = readBridgeConfigFromStorage();
    const prevActive = isBridgeActiveNow();
    const cfg = await BridgePreferences.save(context, {
      enabled: this.bridgeEnabled,
      serverUrl: normalizeBridgeUrl(this.bridgeUrl),
      token: this.bridgeToken.trim(),
      proxyMedia: this.bridgeProxyMedia,
      maxHeight: this.bridgeMaxHeight
    });
    this.bridgeUrl = cfg.serverUrl;
    this.bridgeToken = cfg.token;
    const nowActive = isBridgeActiveNow();
    if (autoRefreshOnChange && (prevActive !== nowActive || (nowActive && prevCfg.proxyMedia !== cfg.proxyMedia))) {
      await this.resetFeedsForCloudSync();
    }
  }

  private async saveAndTestBridge(): Promise<void> {
    this.bridgeBusy = true;
    this.bridgeStatusText = '';
    try {
      const url = normalizeBridgeUrl(this.bridgeUrl);
      const token = this.bridgeToken.trim();
      if (!url || token.length < 16) {
        await this.saveBridgeSettings(false);
        this.bridgeStatusText = this.l10n('请填写有效的 qCloud 节点地址和至少 16 位访问令牌（若已绑定 QID 可直接点击上方「从云端拉取凭据」）。', 'Enter a valid qCloud node URL and 16+ char token (or tap Pull From Cloud if QID-bound).');
        return;
      }
      const qid = await QtubeQidService.getValidTokens();
      const deviceName = QtubeQidService.deviceLabel();
      const isClientTok = isClientTerminalToken(token);
      if (isClientTok) {
        if (!qid) {
          this.bridgeEnabled = false;
          await this.saveBridgeSettings(false);
          this.bridgeStatusText = this.l10n(
            '连接被拒绝：该令牌为 QID 绑定终端子令牌，必须先在本机登录同一个 QID 账号才能连接成功。',
            'Connection blocked: this is a QID-bound terminal token. Sign in to the identical QID on this device first.'
          );
          return;
        }
        try {
          await RemoteBridgeClient.activateClientToken(url, token, qid.idToken, qid.accessToken, deviceName);
        } catch (actErr) {
          this.bridgeEnabled = false;
          await this.saveBridgeSettings(false);
          this.bridgeStatusText = this.l10n('同 QID 验证失败：', 'Same-QID verification failed: ') + String((actErr as Error)?.message || actErr);
          return;
        }
      }
      await this.saveBridgeSettings(false);
      const status = await RemoteBridgeClient.testConnection(
        url,
        token,
        qid ? qid.idToken : undefined,
        qid ? qid.accessToken : undefined,
        deviceName
      );
      this.bridgeTokenRole = status.tokenRole || (isClientTok ? 'client' : 'admin');
      this.bridgeClientTokenCount = status.clientTokenCount || 0;
      if (status.vault) {
        this.bridgeVault = status.vault;
      }
      const roleNote = this.bridgeTokenRole === 'client'
        ? this.l10n(' · 同 QID 终端令牌', ' · Same-QID Terminal')
        : '';
      this.bridgeStatusText = this.l10n('连接成功 · ', 'Connected · ') + status.service + ' v' + status.version +
        (status.otaCapable ? ' · OTA' : '') +
        roleNote +
        ' · yt-dlp ' + status.ytDlpVersion +
        ' · ' + status.nodeRssMb.toString() + 'MB' +
        ' · ' + (status.signedIn ? this.l10n('已同步登录态', 'Signed in') : this.l10n('免登录模式', 'Guest'));
      if (status.version) {
        this.evaluateBridgeApiVersion(status.version, status.otaCapable, false);
      }
      if (status.ok) {
        if (isClientTok && !this.bridgeEnabled) {
          this.bridgeEnabled = true;
          await this.saveBridgeSettings(false);
        }
      }
      if (this.bridgeEnabled) {
        await this.resetFeedsForCloudSync();
      }
      if (this.currentVisibleRouteName() === BRIDGE_TOKENS_ROUTE && this.bridgeTokenRole === 'admin') {
        this.loadBridgeClientTokens(true);
      }
      QmartBugSdk.addBreadcrumb('qcloud', 'Tested qCloud connection');
    } catch (err) {
      if (isClientTerminalToken(this.bridgeToken)) {
        this.bridgeEnabled = false;
        await this.saveBridgeSettings(false);
      }
      const errText = String((err as Error)?.message || err);
      QmartBugSdk.recordError(errText, 'qcloud.testConnection');
      this.bridgeStatusText = this.l10n('连接失败：', 'Connection failed: ') + errText;
    } finally {
      this.bridgeBusy = false;
    }
  }

  private formatTokenDate(ms: number): string {
    if (!ms || ms <= 0) {
      return '';
    }
    const d = new Date(ms);
    const pad = (n: number): string => (n < 10 ? '0' + n.toString() : n.toString());
    return pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes());
  }

  private copyPlainTextWithNotice(text: string, okMsg: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.clientTokenNoticeOk = true;
        this.clientTokenNotice = okMsg;
      }).catch(() => {
        this.clientTokenNoticeOk = false;
        this.clientTokenNotice = this.l10n('复制失败，请长按上方令牌手动复制。', 'Copy failed. Long-press the token above to copy.');
      });
    } catch (_) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('复制失败，请长按上方令牌手动复制。', 'Copy failed. Long-press the token above to copy.');
    }
  }

  private async loadBridgeClientTokens(silent: boolean = false): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    const token = this.bridgeToken.trim();
    if (!url || token.length < 16 || isClientTerminalToken(token)) {
      return;
    }
    const qid = await QtubeQidService.getValidTokens();
    if (!qid) {
      if (!silent) {
        this.clientTokenNoticeOk = false;
        this.clientTokenNotice = this.l10n('请先登录与服务器一致的 QID 账号。', 'Please sign in to the same QID bound on the server.');
      }
      return;
    }
    this.clientTokensBusy = true;
    if (!silent) {
      this.clientTokenNotice = '';
    }
    try {
      const res = await RemoteBridgeClient.fetchClientTokens(url, token, qid.idToken, qid.accessToken);
      this.clientTokens = res.tokens;
      this.bridgeClientTokenCount = res.tokens.length;
      if (!silent) {
        this.clientTokenNoticeOk = true;
        this.clientTokenNotice = this.l10n('已刷新终端令牌列表', 'Refreshed terminal tokens');
      }
    } catch (err) {
      const msg = String((err as Error)?.message || err);
      this.clientTokenNoticeOk = false;
      if (msg.includes('Not found') || msg.includes('404')) {
        this.clientTokenNotice = this.l10n('当前 qCloud 服务端版本暂不支持多终端令牌，请先前往「服务端热更新（OTA）」升级至 v1.3.3+。', 'Server does not support terminal tokens yet. Upgrade via OTA to v1.3.3+.');
      } else {
        this.clientTokenNotice = this.l10n('获取令牌列表失败：', 'Failed to load tokens: ') + msg;
      }
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private async generateNewClientToken(): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    const token = this.bridgeToken.trim();
    if (!url || token.length < 16) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('请先配置 qCloud 节点地址与主访问令牌。', 'Configure qCloud node URL and admin token first.');
      return;
    }
    if (isClientTerminalToken(token)) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('当前为终端子令牌，仅主令牌可签发新令牌。', 'Only the primary admin token can issue terminal tokens.');
      return;
    }
    const qid = await QtubeQidService.getValidTokens();
    if (!qid) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('请先登录 QID 账号，仅同一 QID 可生成并验证终端令牌。', 'Sign in to QID first. Same QID is required to issue and verify terminal tokens.');
      return;
    }
    this.clientTokensBusy = true;
    this.clientTokenNotice = '';
    try {
      const created = await RemoteBridgeClient.createClientToken(
        url,
        token,
        qid.idToken,
        qid.accessToken,
        this.clientTokenLabelDraft.trim(),
        QtubeQidService.deviceLabel()
      );
      this.newlyCreatedToken = created.token;
      this.newlyCreatedTokenUrl = created.serverUrl || url;
      this.newlyCreatedTokenLabel = created.item.label;
      this.clientTokenLabelDraft = '';
      this.clientTokens = [created.item].concat(this.clientTokens.filter((t: BridgeClientTokenItem) => t.id !== created.item.id));
      this.bridgeClientTokenCount = this.clientTokens.length;
      this.clientTokenNoticeOk = true;
      this.clientTokenNotice = this.l10n(
        '已为当前 QID 生成新终端令牌，另一台 Qtube 登录同一 QID 后填入即可生效。',
        'Generated new QID-bound terminal token. Sign in with the same QID on the other Qtube to activate.'
      );
    } catch (err) {
      const msg = String((err as Error)?.message || err);
      this.clientTokenNoticeOk = false;
      if (msg.includes('Not found') || msg.includes('404')) {
        this.clientTokenNotice = this.l10n('当前 qCloud 服务端版本暂不支持多终端令牌，请先前往「服务端热更新（OTA）」升级至 v1.3.3+。', 'Upgrade qCloud server to v1.3.3+ via OTA to enable multi-terminal tokens.');
      } else {
        this.clientTokenNotice = this.l10n('生成失败：', 'Generation failed: ') + msg;
      }
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private async revokeBridgeClientToken(item: BridgeClientTokenItem): Promise<void> {
    const url = normalizeBridgeUrl(this.bridgeUrl);
    const token = this.bridgeToken.trim();
    if (!url || token.length < 16 || isClientTerminalToken(token)) {
      return;
    }
    const qid = await QtubeQidService.getValidTokens();
    if (!qid) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('请先登录同一 QID 后再撤销令牌。', 'Sign in to the same QID to revoke tokens.');
      return;
    }
    this.clientTokensBusy = true;
    this.clientTokenNotice = '';
    try {
      const ok = await RemoteBridgeClient.revokeClientToken(url, token, qid.idToken, qid.accessToken, item.id);
      if (ok) {
        this.clientTokens = this.clientTokens.filter((t: BridgeClientTokenItem) => t.id !== item.id);
        this.bridgeClientTokenCount = this.clientTokens.length;
        this.clientTokenNoticeOk = true;
        this.clientTokenNotice = this.l10n('已撤销令牌：', 'Revoked token: ') + item.label + ' (' + item.prefix + ')';
      }
    } catch (err) {
      this.clientTokenNoticeOk = false;
      this.clientTokenNotice = this.l10n('撤销失败：', 'Revoke failed: ') + String((err as Error)?.message || err);
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private hasBridgeApiUpdate(): boolean {
    const ver = (this.remoteApiVersion || '').trim();
    return ver ? isBridgeApiUpgradeAvailable(ver, BUNDLED_BRIDGE_API_VERSION) : this.apiUpdateAvailable;
  }

  private hasAnySavedSshInfo(): boolean {
    return hasSavedVpsSshCredentials(this.savedSshHost, this.savedSshUser, this.savedSshPassword);
  }

  private evaluateBridgeApiVersion(remoteVersion: string, otaCapable: boolean = false, allowAutoUpgrade: boolean = true): void {
    const cleanRemote = (remoteVersion || '').trim().replace(/^v/i, '');
    this.bridgeApiLastCheckAt = Date.now();
    this.bridgeUpgradeRemoteVer = cleanRemote;
    AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, cleanRemote);
    AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, otaCapable);
    if (otaCapable) {
      this.showSshEditor = false;
    }

    const needsUpgrade = isBridgeApiUpgradeAvailable(cleanRemote, BUNDLED_BRIDGE_API_VERSION);
    AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, needsUpgrade);

    if (!needsUpgrade) {
      if (this.bridgeUpgradePhase === 'prompt' || this.bridgeUpgradePhase === 'error') {
        this.bridgeUpgradePhase = 'idle';
        this.bridgeUpgradeError = '';
      }
      return;
    }
    if (this.bridgeUpgradePhase === 'upgrading') {
      return;
    }

    const pairKey = cleanRemote + '->' + BUNDLED_BRIDGE_API_VERSION;
    const sshHost = (AppStorage.get<string>(BRIDGE_SSH_HOST_KEY) || '').trim();
    const sshUser = (AppStorage.get<string>(BRIDGE_SSH_USER_KEY) || 'root').trim();
    const sshPwd = AppStorage.get<string>(BRIDGE_SSH_PASSWORD_KEY) || '';
    const hasSsh = hasSavedVpsSshCredentials(sshHost, sshUser, sshPwd);

    // Priority 1: Cloud API OTA hot-reload (ZERO SSH required — aligned with Qwitter v1.6.2+)
    // Priority 2: Local saved SSH credentials (fallback for legacy <= v1.2.1 servers)
    if (allowAutoUpgrade && (otaCapable || hasSsh)) {
      if (this.bridgeApiAutoTriedKey !== pairKey) {
        this.bridgeApiAutoTriedKey = pairKey;
        this.startBridgeApiAutoUpgrade().catch(() => {});
      }
      return;
    }

    if (this.bridgeUpgradeDismissedKey !== pairKey) {
      this.bridgeUpgradePhase = 'prompt';
      this.bridgeUpgradeError = '';
    }
  }

  private async checkBridgeApiUpdateNow(allowAutoUpgrade: boolean = true): Promise<void> {
    if (!isBridgeActiveNow()) {
      return;
    }
    const cfg = readBridgeConfigFromStorage();
    try {
      const status = await RemoteBridgeClient.testConnection(cfg.serverUrl, cfg.token);
      if (status.vault) {
        this.bridgeVault = status.vault;
      }
      if (status.version) {
        this.evaluateBridgeApiVersion(status.version, status.otaCapable, allowAutoUpgrade);
      }
    } catch (_) {}
  }

  private dismissBridgeUpgradeBanner(): void {
    if (this.bridgeUpgradeRemoteVer) {
      this.bridgeUpgradeDismissedKey = this.bridgeUpgradeRemoteVer + '->' + BUNDLED_BRIDGE_API_VERSION;
    }
    this.bridgeUpgradePhase = 'idle';
    this.bridgeUpgradeError = '';
  }

  private async startBridgeApiAutoUpgrade(
    overrideHost?: string,
    overrideUser?: string,
    overridePassword?: string
  ): Promise<boolean> {
    if (this.bridgeUpgradePhase === 'upgrading') {
      return false;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) {
      return false;
    }
    const explicitSshOverride = overrideHost !== undefined || overridePassword !== undefined;
    const sshHost = (overrideHost !== undefined ? overrideHost : (AppStorage.get<string>(BRIDGE_SSH_HOST_KEY) || '')).trim();
    const sshUser = (overrideUser !== undefined ? overrideUser : (AppStorage.get<string>(BRIDGE_SSH_USER_KEY) || 'root')).trim() || 'root';
    const sshPwd = overridePassword !== undefined ? overridePassword : (AppStorage.get<string>(BRIDGE_SSH_PASSWORD_KEY) || '');
    const hasSsh = hasSavedVpsSshCredentials(sshHost, sshUser, sshPwd);
    const canTryCloudOta = !explicitSshOverride && this.bridgeOtaCapable && isBridgeActiveNow();

    if (!canTryCloudOta && !hasSsh) {
      this.bridgeUpgradePhase = 'prompt';
      return false;
    }

    this.bridgeUpgradePhase = 'upgrading';
    this.bridgeUpgradeError = '';
    this.bridgeUpgradeStage = canTryCloudOta
      ? this.l10n('正在通过云端 API 免 SSH 热更新服务端…', 'Hot-reloading server via Zero-SSH Cloud OTA...')
      : this.l10n('正在连接服务器并上传最新服务端代码…', 'Uploading latest bridge code via SSH...');
    if (this.bridgeUpgradeDoneTimer >= 0) {
      clearTimeout(this.bridgeUpgradeDoneTimer);
      this.bridgeUpgradeDoneTimer = -1;
    }

    try {
      let upgradedVersion = '';
      let needSshFallback = !canTryCloudOta;

      // Priority 1: Cloud API OTA (POST /api/v1/system/upgrade, zero SSH!)
      if (canTryCloudOta) {
        const bundleBytes = await context.resourceManager.getRawFileContent('qtube-bridge.tar.gz');
        const otaRes = await RemoteBridgeClient.upgradeViaCloudApi(
          bundleBytes,
          undefined,
          undefined,
          (msg: string) => { this.bridgeUpgradeStage = msg; }
        );
        if (otaRes.ok) {
          upgradedVersion = otaRes.toVersion || BUNDLED_BRIDGE_API_VERSION;
          needSshFallback = false;
        } else if (otaRes.requiresDockerRebuild && hasSsh) {
          this.bridgeUpgradeStage = this.l10n('检测到依赖变更，自动切换本机 SSH 重建容器…', 'Dependency changed; switching to SSH container rebuild...');
          needSshFallback = true;
        } else {
          this.bridgeUpgradePhase = otaRes.requiresDockerRebuild ? 'prompt' : 'error';
          this.bridgeUpgradeError = otaRes.error || this.l10n('云端热更新失败', 'Cloud OTA upgrade failed');
          this.bridgeUpgradeStage = '';
          return false;
        }
      }

      // Priority 2: Local SSH upgrade fallback (for legacy <= v1.2.1 or Docker dependency updates)
      if (needSshFallback) {
        const out = await upgradeBridgeServiceViaSsh(context, sshHost, sshUser, sshPwd, (line: string) => {
          const clean = (line || '').trim();
          if (clean.includes('[STEP]')) {
            this.bridgeUpgradeStage = clean.replace(/^.*\[STEP\]\s*/, '');
          }
        });
        if (!out.ok) {
          this.bridgeUpgradePhase = 'error';
          this.bridgeUpgradeError = out.error || this.l10n('自动升级失败，请检查 SSH 信息或在终端手动升级', 'Auto-upgrade failed');
          this.bridgeUpgradeStage = '';
          return false;
        }
        upgradedVersion = out.version || BUNDLED_BRIDGE_API_VERSION;
      }

      this.bridgeUpgradeStage = this.l10n('升级完成，正在验证新版本 API…', 'Verifying upgraded server API...');
      let verifiedVersion = upgradedVersion || BUNDLED_BRIDGE_API_VERSION;
      let verifiedOtaCapable = this.bridgeOtaCapable;
      try {
        const cfg = readBridgeConfigFromStorage();
        const st = await RemoteBridgeClient.testConnection(cfg.serverUrl, cfg.token);
        if (st.version) verifiedVersion = st.version;
        verifiedOtaCapable = st.otaCapable;
        if (st.vault) this.bridgeVault = st.vault;
      } catch (_) {}

      const stillOutdated = isBridgeApiUpgradeAvailable(verifiedVersion, BUNDLED_BRIDGE_API_VERSION);
      this.bridgeUpgradeRemoteVer = verifiedVersion;
      AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, verifiedVersion);
      AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, verifiedOtaCapable);
      AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, stillOutdated);
      this.bridgeUpgradeStage = '';
      this.bridgeUpgradeError = '';
      this.bridgeUpgradePhase = 'done';
      try {
        this.getUIContext().getPromptAction().showToast({
          message: this.l10n('✓ qCloud 服务端已升级至 v', '✓ qCloud server upgraded to v') + verifiedVersion
        });
      } catch (_) {}
      this.resetFeedsForCloudSync().catch(() => {});

      this.bridgeUpgradeDoneTimer = setTimeout(() => {
        this.bridgeUpgradeDoneTimer = -1;
        if (this.bridgeUpgradePhase === 'done') {
          this.bridgeUpgradePhase = 'idle';
        }
      }, 4500);
      return true;
    } catch (err) {
      this.bridgeUpgradePhase = 'error';
      const errText = (err as Error)?.message || this.l10n('自动升级 qCloud 服务端发生异常', 'qCloud auto-upgrade exception');
      QmartBugSdk.recordError(errText, 'qcloud.autoOta');
      this.bridgeUpgradeError = errText;
      this.bridgeUpgradeStage = '';
      return false;
    }
  }

  private async saveSshServerInfo(): Promise<void> {
    const host = this.draftSshHost.trim();
    const user = this.draftSshUser.trim() || 'root';
    const pwd = this.draftSshPassword;
    if (!hasSavedVpsSshCredentials(host, user, pwd)) {
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = this.l10n('请完整填写 qCloud 服务器 SSH IP（可选 :端口）、用户名与密码', 'Enter qCloud SSH IP, user & password');
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) return;
    await BridgePreferences.save(context, {
      sshHost: host,
      sshUser: user,
      sshPassword: pwd,
      sshSaveCreds: true
    });
    this.showSshEditor = false;
    this.apiUpgradeOk = true;
    this.apiUpgradeNote = this.l10n('✓ 已在本机保存备用 SSH 信息（后续无需重复填写）', '✓ Fallback SSH saved locally');
  }

  private async clearSshServerInfo(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) return;
    await BridgePreferences.clearSshCredentials(context);
    this.draftSshHost = '';
    this.draftSshUser = 'root';
    this.draftSshPassword = '';
    this.showSshEditor = false;
    this.apiUpgradeOk = true;
    this.apiUpgradeNote = this.l10n('已清除本机保存的 SSH 服务器信息', 'Cleared saved SSH info');
  }

  private async triggerManualBridgeApiUpgrade(forceSsh: boolean = false): Promise<void> {
    if (this.apiUpgrading) return;
    const cfg = readBridgeConfigFromStorage();
    const cleanUrl = normalizeBridgeUrl(this.bridgeUrl || cfg.serverUrl);
    const cleanTok = (this.bridgeToken || cfg.token).trim();
    const host = (this.draftSshHost || this.savedSshHost).trim();
    const user = (this.draftSshUser || this.savedSshUser || 'root').trim() || 'root';
    const pwd = this.draftSshPassword || this.savedSshPassword;
    const hasSsh = hasSavedVpsSshCredentials(host, user, pwd);
    const canCloudOta = !forceSsh && this.bridgeOtaCapable && cleanUrl.length > 0 && cleanTok.length >= 16;

    if (!canCloudOta && !hasSsh) {
      this.showSshEditor = true;
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = this.l10n('当前 qCloud 服务端尚未开启免 SSH 热更新，请在下方填写一次 SSH 信息升级至 v1.3.0+，升级后永久支持免 SSH 热更新', 'Legacy qCloud server — enter SSH once below to upgrade to v1.3.0+ and enable permanent Zero-SSH OTA');
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context) return;
    this.apiUpgrading = true;
    this.apiUpgradeOk = false;
    this.apiUpgradeNote = '';
    this.apiUpgradeStage = canCloudOta
      ? this.l10n('正在通过云端 API 免 SSH 上传最新版升级包…', 'Uploading upgrade bundle via Zero-SSH Cloud OTA...')
      : this.l10n('正在连接服务器并上传内置最新版服务端部署包…', 'Uploading latest bridge bundle via SSH...');
    try {
      let needSshFallback = !canCloudOta;
      let outVersion = '';

      // Priority 1: Cloud API OTA (POST /api/v1/system/upgrade, zero SSH!)
      if (canCloudOta) {
        const bundleBytes = await context.resourceManager.getRawFileContent('qtube-bridge.tar.gz');
        const otaRes = await RemoteBridgeClient.upgradeViaCloudApi(
          bundleBytes,
          cleanUrl,
          cleanTok,
          (msg: string) => { this.apiUpgradeStage = msg; }
        );
        if (otaRes.ok) {
          outVersion = otaRes.toVersion || BUNDLED_BRIDGE_API_VERSION;
          needSshFallback = false;
        } else if (otaRes.requiresDockerRebuild && hasSsh) {
          this.apiUpgradeStage = this.l10n('检测到依赖变更，自动切换本机 SSH 重建容器…', 'Dependency changed; switching to SSH container rebuild...');
          needSshFallback = true;
        } else {
          if (otaRes.requiresDockerRebuild) {
            this.showSshEditor = true;
          }
          this.apiUpgradeOk = false;
          this.apiUpgradeNote = otaRes.error || this.l10n('云端热更新失败', 'Cloud OTA upgrade failed');
          return;
        }
      }

      // Priority 2: SSH fallback
      if (needSshFallback) {
        const out = await upgradeBridgeServiceViaSsh(context, host, user, pwd, (line: string) => {
          const clean = (line || '').trim();
          if (clean.includes('[STEP]')) {
            this.apiUpgradeStage = clean.replace(/^.*\[STEP\]\s*/, '');
          }
        });
        if (!out.ok) {
          this.apiUpgradeOk = false;
          this.apiUpgradeNote = out.error || this.l10n('升级失败，请检查 SSH 凭据后重试', 'Upgrade failed, please check SSH credentials and retry');
          return;
        }
        await BridgePreferences.save(context, {
          sshHost: host,
          sshUser: user,
          sshPassword: pwd,
          sshSaveCreds: true
        });
        this.showSshEditor = false;
        outVersion = out.version || BUNDLED_BRIDGE_API_VERSION;
      }

      this.apiUpgradeStage = this.l10n('正在验证服务端新版本状态…', 'Verifying upgraded server...');
      await this.saveAndTestBridge();
      const newVer = this.remoteApiVersion || outVersion || BUNDLED_BRIDGE_API_VERSION;
      this.apiUpgradeOk = true;
      this.apiUpgradeNote = canCloudOta && !needSshFallback
        ? (this.l10n('✓ 已通过 qCloud 热更新至 v', '✓ Upgraded via qCloud OTA to v') + newVer)
        : (this.l10n('✓ qCloud 服务端已无损升级至 v', '✓ qCloud server upgraded to v') + newVer);
      this.bridgeUpgradePhase = 'idle';
      QmartBugSdk.addBreadcrumb('qcloud', 'Upgraded qCloud server to v' + newVer);
    } catch (err) {
      this.apiUpgradeOk = false;
      const errText = (err as Error)?.message || this.l10n('升级 qCloud 服务端发生异常', 'qCloud upgrade error');
      QmartBugSdk.recordError(errText, 'qcloud.manualOta');
      this.apiUpgradeNote = errText;
    } finally {
      this.apiUpgrading = false;
      this.apiUpgradeStage = '';
    }
  }

  @Builder
  bridgeUpgradeBanner() {
    if (this.bridgeUpgradePhase !== 'idle' && (!this.watchParams || this.watchMinimized || this.watchSystemPip)) {
      Column() {
        Row({ space: 10 }) {
          if (this.bridgeUpgradePhase === 'upgrading') {
            LoadingProgress().width(18).height(18).color(this.accent)
          } else {
            Circle().width(8).height(8)
              .fill(this.bridgeUpgradePhase === 'done'
                ? '#188038'
                : (this.bridgeUpgradePhase === 'error' ? '#C54A50' : '#D97706'))
          }
          Column({ space: 2 }) {
            Text(this.bridgeUpgradePhase === 'upgrading'
              ? trf('正在自动热更新 qCloud（v{0} → v{1}）', [this.bridgeUpgradeRemoteVer, BUNDLED_BRIDGE_API_VERSION], this.uiLocale)
              : (this.bridgeUpgradePhase === 'done'
                ? trf('✓ qCloud 已升级至 v{0}', [this.bridgeUpgradeRemoteVer || BUNDLED_BRIDGE_API_VERSION], this.uiLocale)
                : (this.bridgeUpgradePhase === 'error'
                  ? trf('qCloud 自动升级失败（目标 v{0}）', [BUNDLED_BRIDGE_API_VERSION], this.uiLocale)
                  : trf('发现 qCloud 服务端新版本（v{0} → v{1}）', [this.bridgeUpgradeRemoteVer, BUNDLED_BRIDGE_API_VERSION], this.uiLocale))))
              .fontSize(13).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.bridgeUpgradePhase === 'upgrading'
              ? (this.bridgeUpgradeStage || this.l10n('正在上传最新服务端代码并无感重启…', 'Uploading code & hot-reloading...'))
              : (this.bridgeUpgradePhase === 'done'
                ? this.l10n('登录态、QID 保险库与 HTTPS 证书均已无损保留', 'Session, QID vault & HTTPS certs preserved')
                : (this.bridgeUpgradePhase === 'error'
                  ? (this.bridgeUpgradeError || this.l10n('请检查连接或前往 qCloud 完成升级', 'Check connection or upgrade in qCloud'))
                  : (this.bridgeOtaCapable
                    ? this.l10n('支持免 SSH qCloud 热更新，点击立即 2 秒无损升级', 'Zero-SSH qCloud OTA ready — tap to upgrade in ~2s')
                    : this.l10n('旧版服务端需升级一次至 v1.3.0+，升级后永久支持免 SSH 热更新', 'Upgrade once to v1.3.0+ for permanent Zero-SSH OTA')))))
              .fontSize(11.5).fontColor(this.bridgeUpgradePhase === 'error' ? '#C54A50' : MUTED)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)

          if (this.bridgeUpgradePhase === 'prompt' || this.bridgeUpgradePhase === 'error') {
            Button(this.bridgeOtaCapable ? this.l10n('立即热更', 'OTA Now') : this.l10n('去升级', 'Upgrade'), { type: ButtonType.Capsule })
              .height(28).fontSize(12).fontColor(SURFACE).backgroundColor(this.accent)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                if (this.bridgeOtaCapable && this.bridgeUpgradePhase === 'prompt') {
                  this.startBridgeApiAutoUpgrade().catch(() => {});
                } else {
                  this.dismissBridgeUpgradeBanner();
                  if (this.usesMineSplitLayout()) {
                    this.openSettingsFromRail(BRIDGE_ROUTE);
                    if (this.currentVisibleRouteName() !== BRIDGE_OTA_ROUTE) {
                      this.pushRoute(BRIDGE_OTA_ROUTE);
                    }
                  } else if (this.activeRouteName !== BRIDGE_OTA_ROUTE) {
                    if (this.activeRouteName !== BRIDGE_ROUTE) {
                      this.pushRoute(BRIDGE_ROUTE);
                    }
                    this.pushRoute(BRIDGE_OTA_ROUTE);
                  }
                }
              })
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(13).fontColor([MUTED])
            }.width(26).height(26).backgroundColor(Color.Transparent)
              .onClick(() => this.dismissBridgeUpgradeBanner())
          }
        }
        .width('100%').padding({ left: 14, right: 12, top: 10, bottom: 10 })
        .borderRadius(16)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.8, color: $r('app.color.page_rule') })
        .shadow({ radius: 14, color: '#26000000', offsetY: 4 })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: IS_PC_DEVICE ? 62 : (this.topSafeInset() + 58) })
      .hitTestBehavior(HitTestMode.Transparent)
    }
  }

  @Builder
  appIconPreviewCard() {
    Row({ space: 14 }) {
      Image(appIconResource(this.appIconId))
        .width(56).height(56).borderRadius(14).objectFit(ImageFit.Cover).clip(true).draggable(false)
      Text(appIconDisplayName(findAppIconById(this.appIconId), this.uiLocale))
        .fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1).layoutWeight(1)
      if (this.appIconId !== DEFAULT_APP_ICON_ID) {
        Button(this.l10n('恢复默认', 'Default'), { type: ButtonType.Capsule })
          .height(32).padding({ left: 12, right: 12 }).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor(INK).backgroundColor(LIGHT)
          .onClick(() => this.chooseAppIcon(DEFAULT_APP_ICON_ID))
      }
    }.width('100%').padding(16).borderRadius(22).backgroundColor($r('app.color.settings_group_surface'))
      .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      .alignItems(VerticalAlign.Center)
  }

  @Builder
  appIconCell(option: AppIconOption) {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Image(option.resource)
          .width('100%').height('100%').borderRadius(16).objectFit(ImageFit.Cover).clip(true).draggable(false)
          .sourceSize({ width: 136, height: 136 })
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
      }.width('100%').constraintSize({ maxWidth: 68 }).aspectRatio(1)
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
  qmartRowIconBadge(symbol: Resource) {
    Column() {
      SymbolGlyph(symbol)
        .fontSize(21)
        .fontColor([INK])
    }
    .width(24)
    .height(24)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  qmartChevron() {
    SymbolGlyph($r('sys.symbol.chevron_right'))
      .fontSize(13)
      .fontColor([$r('app.color.settings_chevron')])
  }

  @Builder
  qmartQidHeroCard() {
    Column({ space: 0 }) {
      Row({ space: 12 }) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.qidSignedIn && this.qidAvatar) {
            Image(this.qidAvatar)
              .width(48).height(48).borderRadius(24).objectFit(ImageFit.Cover).clip(true).draggable(false)
          } else if (this.qidSignedIn && (this.qidName || this.qidEmail)) {
            Text((this.qidName || this.qidEmail).slice(0, 1).toUpperCase())
              .fontSize(19).fontWeight(FontWeight.Bold).fontColor(SURFACE)
          } else {
            SymbolGlyph($r('sys.symbol.person'))
              .fontSize(22).fontColor([INK])
          }
        }
        .width(48).height(48).borderRadius(24)
        .backgroundColor(this.qidSignedIn ? this.accent : LIGHT)
        .border({ width: this.qidSignedIn ? 0 : 0.5, color: $r('app.color.settings_group_edge') })

        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(this.qidSignedIn
              ? (this.qidName || this.qidEmail || 'QID')
              : this.l10n('QID 通行证', 'QID Passport'))
              .fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.qidSignedIn) {
              Text('QID')
                .fontSize(10).fontWeight(FontWeight.Bold).fontColor('#0A59F7')
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor('#1A0A59F7').borderRadius(8)
            }
          }
          if (this.qidSignedIn && this.qidEmail && this.qidName) {
            Text(this.qidEmail)
              .fontSize(12.5).fontColor(MUTED)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        if (this.qidSignedIn) {
          Button(this.l10n('退出', 'Sign out'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .height(34).fontSize(12.5).fontColor(INK).backgroundColor(LIGHT)
            .padding({ left: 12, right: 12 })
            .onClick(() => { this.signOutQid(); })
        } else {
          Button(this.qidBusy ? '...' : this.l10n('登录 QID', 'Sign in'), { type: ButtonType.Capsule })
            .height(34).fontSize(12.5).fontColor(SURFACE).backgroundColor(this.accent)
            .padding({ left: 14, right: 14 })
            .enabled(!this.qidBusy)
            .onClick(() => { this.startQidLogin(); })
        }
      }.width('100%').padding({
        left: 16,
        right: 16,
        top: 18,
        bottom: ((!this.qidSignedIn && this.qidPollHandle !== undefined) || this.qidSyncNotice) ? 12 : 18
      })

      if (!this.qidSignedIn && this.qidPollHandle !== undefined) {
        Row({ space: 8 }) {
          LoadingProgress().width(16).height(16).color(this.accent)
          Text(this.l10n('等待浏览器完成 QID 授权…', 'Waiting for browser QID sign-in…'))
            .fontSize(12).fontColor(MUTED).layoutWeight(1)
          Text(this.l10n('刷新', 'Refresh'))
            .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.accent)
            .onClick(() => { this.pollQidLoginOnce(0); })
          Text(this.l10n('取消', 'Cancel'))
            .fontSize(12).fontColor('#D93025')
            .onClick(() => { this.stopQidPolling(); })
        }.width('100%').padding({ left: 16, right: 16, bottom: this.qidSyncNotice ? 10 : 14 })
      }

      if (this.qidSyncNotice) {
        Text(this.qidSyncNotice).fontSize(12).fontColor(MUTED).lineHeight(17)
          .width('100%').padding({ left: 16, right: 16, bottom: 14 })
      }
    }
    .width('100%')
    .borderRadius(22)
    .clip(true)
    .backgroundColor($r('app.color.settings_group_surface'))
    .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
  }

  @Builder
  qCloudOverviewContent() {
    Column({ space: 14 }) {
      // Card 1: Master Switch & Live Status
      Column({ space: 0 }) {
        Row({ space: 12 }) {
          this.qmartRowIconBadge($r('sys.symbol.cloud'))
          Text(this.l10n('启用 qCloud', 'Enable qCloud'))
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.bridgeEnabled }).selectedColor(this.accent)
            .onChange((enabled: boolean) => {
              if (enabled && isClientTerminalToken(this.bridgeToken) && !this.qidSignedIn) {
                this.bridgeEnabled = false;
                this.bridgeStatusText = this.l10n(
                  '当前为 QID 绑定终端子令牌，请先前往「设置 → QID」登录相同的 QID 后再启用。',
                  'Sign in to the identical QID in Settings → QID before enabling a terminal token.'
                );
                return;
              }
              this.bridgeEnabled = enabled;
              this.saveBridgeSettings();
            })
        }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Row({ space: 6 }) {
              Circle().width(7).height(7)
                .fill(this.bridgeEnabled && isBridgeActiveNow() ? '#10B981' : (normalizeBridgeUrl(this.bridgeUrl) ? '#F59E0B' : '#94A3B8'))
              Text(this.bridgeEnabled && isBridgeActiveNow()
                ? (this.l10n('qCloud 在线', 'qCloud Online') + ' · ' + this.bridgeMaxHeight.toString() + 'p')
                : (normalizeBridgeUrl(this.bridgeUrl) ? this.l10n('节点已配置（未启用）', 'Configured (Off)') : this.l10n('本地直连模式', 'Direct Mode')))
                .fontSize(11.5).fontWeight(FontWeight.Medium)
                .fontColor(this.bridgeEnabled && isBridgeActiveNow() ? '#10B981' : MUTED)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.padding({ left: 10, right: 10, top: 6, bottom: 6 }).backgroundColor(LIGHT).borderRadius(14)

            Row({ space: 6 }) {
              Circle().width(7).height(7)
                .fill(this.bridgeVault?.hasCookie ? '#10B981' : '#94A3B8')
              Text(this.bridgeVault?.account?.name
                ? this.bridgeVault.account.name
                : (this.bridgeVault?.hasCookie ? this.l10n('云端凭据就绪', 'Cloud Ready') : this.l10n('未上传凭据', 'Not Synced')))
                .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(MUTED)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.padding({ left: 10, right: 10, top: 6, bottom: 6 }).backgroundColor(LIGHT).borderRadius(14)
          }.width('100%')

          if (this.bridgeVault) {
            Text(this.bridgeVault.qidBound
              ? (this.l10n('已绑定 QID：', 'Bound QID: ') + (this.bridgeVault.qidName || this.bridgeVault.qidEmail || this.bridgeVault.qidSub))
              : this.l10n('尚未绑定 QID', 'QID not bound yet'))
              .fontSize(12).fontColor(MUTED).lineHeight(17).width('100%')
          }

          if (this.bridgeStatusText) {
            Text(this.bridgeStatusText).fontSize(12).fontColor(INK).lineHeight(17).width('100%')
          }

          if (this.qidSignedIn && this.qidCloudServer?.deployedApps[QTUBE_APP_SLUG]?.hasToken && !isBridgeActiveNow()) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(this.l10n('已发现 QID 同域名 /qtube 服务', 'Found Existing /qtube Service in QID'))
                  .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor('#188038')
                Text(this.qidCloudServer.deployedApps[QTUBE_APP_SLUG].endpointUrl ||
                  QidCloudVault.buildSharedAppUrl(this.qidCloudServer.domain, QTUBE_APP_SLUG))
                  .fontSize(11.5).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)

              Button(this.qidCloudConnectBusy ? this.l10n('连接中…', 'Connecting...') : this.l10n('一键连接', 'Connect'),
                { type: ButtonType.Capsule })
                .height(30).fontSize(12).fontColor(SURFACE).backgroundColor('#188038')
                .padding({ left: 12, right: 12 })
                .enabled(!this.qidCloudConnectBusy)
                .onClick(() => { this.connectFromQidCloudServer(false); })
            }
            .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(12).backgroundColor(LIGHT)
          }

          if (this.resolveWebHubUrl()) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.link')).fontSize(18).fontColor([INK])
              Column({ space: 2 }) {
                Text(this.l10n('打开 qCloud Web 管理后台', 'Open qCloud Web Console'))
                  .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(INK)
                Text(this.resolveWebHubUrl())
                  .fontSize(11.5).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              this.qmartChevron()
            }
            .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(12).backgroundColor(LIGHT)
            .onClick(() => this.openExternalBrowserUrl(this.resolveWebHubUrl()))
          }

          if (isIpOnlyBridgeUrl(this.bridgeUrl)) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.lock')).fontSize(18).fontColor([INK])
              Text(this.l10n('当前为明文 IP，点击补绑域名与自动 HTTPS', 'Plain IP detected — tap to upgrade to Domain + HTTPS'))
                .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor('#B26A00').layoutWeight(1)
              this.qmartChevron()
            }
            .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(12).backgroundColor(LIGHT)
            .onClick(() => this.pushRoute(VPS_UPGRADE_DOMAIN_ROUTE))
          }

          if (this.hasBridgeApiUpdate()) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(this.l10n('发现 qCloud 服务端新版本（v', 'qCloud update available (v') +
                  (this.remoteApiVersion || '?') + ' → v' + BUNDLED_BRIDGE_API_VERSION +
                  this.l10n('）', ')'))
                  .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor('#D97706')
                if (this.apiUpgrading) {
                  Text(this.apiUpgradeStage || this.l10n('正在热更新 qCloud 服务端…', 'Upgrading qCloud server...'))
                    .fontSize(11.5).fontColor(MUTED)
                }
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)

              Button(this.apiUpgrading
                ? this.l10n('升级中…', 'Upgrading...')
                : ((this.bridgeOtaCapable || this.hasAnySavedSshInfo()) ? this.l10n('立即升级', 'Upgrade') : this.l10n('去升级', 'Setup')),
                { type: ButtonType.Capsule })
                .height(30).fontSize(12).fontColor(SURFACE).backgroundColor(this.accent)
                .padding({ left: 12, right: 12 })
                .enabled(!this.apiUpgrading)
                .onClick(() => {
                  if (this.bridgeOtaCapable || this.hasAnySavedSshInfo()) {
                    this.triggerManualBridgeApiUpgrade(false);
                  } else {
                    this.showSshEditor = true;
                    this.pushRoute(BRIDGE_OTA_ROUTE);
                  }
                })
            }
            .width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(12).backgroundColor(LIGHT)
          }
        }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: 14 }).alignItems(HorizontalAlign.Start)
      }
      .width('100%').borderRadius(22).clip(true)
      .backgroundColor($r('app.color.settings_group_surface'))
      .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // Card 2: L3 Subpages (Connection, Tokens, Media, OTA)
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.link'),
          title: this.l10n('连接与凭据同步', 'Connection & Credential Sync'),
          detail: (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16)
            ? this.l10n('已配置', 'Configured')
            : this.l10n('未配置', 'Unset'),
          detailHexColor: (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16) ? '#10B981' : '',
          onPress: () => this.pushRoute(BRIDGE_CONNECTION_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.lock'),
          title: this.l10n('多终端访问令牌', 'Multi-Device Access Tokens'),
          detail: !normalizeBridgeUrl(this.bridgeUrl) || this.bridgeToken.trim().length < 16
            ? ''
            : (isClientTerminalToken(this.bridgeToken) || this.bridgeTokenRole === 'client'
              ? this.l10n('终端', 'Client')
              : Math.max(this.bridgeClientTokenCount, this.clientTokens.length).toString()),
          onPress: () => this.pushRoute(BRIDGE_TOKENS_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.play_circle'),
          title: this.l10n('媒体传输与画质上限', 'Media Relay & Max Quality'),
          detail: (this.bridgeProxyMedia ? this.l10n('中继', 'Proxy') : this.l10n('直连', 'Direct')) +
            ' · ' + this.bridgeMaxHeight.toString() + 'p',
          onPress: () => this.pushRoute(BRIDGE_MEDIA_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.arrow_clockwise'),
          title: this.l10n('服务端热更新（OTA）', 'Server Hot Update (OTA)'),
          detail: this.hasBridgeApiUpdate()
            ? (this.l10n('可升级 v', 'Update v') + BUNDLED_BRIDGE_API_VERSION)
            : (this.remoteApiVersion ? ('v' + this.remoteApiVersion) : ''),
          detailHexColor: this.hasBridgeApiUpdate() ? '#D97706' : '',
          onPress: () => this.pushRoute(BRIDGE_OTA_ROUTE)
        })
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // Card 3: Guided Deployment Wizard
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.paperplane'),
          title: this.l10n('一键部署 qCloud', 'Guided qCloud Deployment'),
          detail: this.qidSignedIn && this.qidCloudServer
            ? (this.qidCloudServer.domain || this.qidCloudServer.sshHost)
            : '',
          onPress: () => this.pushRoute(VPS_INSTALLER_ROUTE)
        })
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 28 + this.pushedRouteBottomPadding() })
  }

  @Builder
  qCloudConnectionContent() {
    Column({ space: 14 }) {
      // Section 1: QID Binding & Bidirectional Credential Sync (NO duplicate QID hero card)
      Column({ space: 0 }) {
        if (!this.qidSignedIn) {
          SettingsNavRow({
            symbol: $r('sys.symbol.person'),
            title: this.l10n('未登录 QID · 前往「设置 → QID」登录', 'Not signed in · Go to Settings → QID'),
            onPress: () => this.navigateToL1Qid()
          })
        } else {
          Row({ space: 12 }) {
            this.qmartRowIconBadge($r('sys.symbol.checkmark_shield'))
            Column({ space: 2 }) {
              Text(this.l10n('QID 已登录：', 'QID: ') + (this.qidName || this.qidEmail || 'QID'))
                .fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).maxLines(1)
              Text(this.bridgeVault?.qidBound
                ? this.l10n('已绑定', 'Bound')
                : this.l10n('尚未绑定 QID', 'QID not bound yet'))
                .fontSize(12).fontColor(this.bridgeVault?.qidBound ? '#10B981' : MUTED).maxLines(1)
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            if (normalizeBridgeUrl(this.bridgeUrl) && this.bridgeToken.trim().length >= 16 && !this.bridgeVault?.qidBound) {
              Button(this.l10n('绑定', 'Bind'), { type: ButtonType.Capsule })
                .height(34).fontSize(12.5).backgroundColor(this.accent).fontColor(SURFACE)
                .enabled(!this.bridgeBusy)
                .onClick(() => { this.bindQidToCurrentBridge(); })
            }
          }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 14 }).alignItems(VerticalAlign.Center)
        }

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        Row({ space: 10 }) {
          Button(this.l10n('上传本地登录凭据', 'Upload Local Login'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .height(38).layoutWeight(1).fontSize(13).fontWeight(FontWeight.Medium)
            .backgroundColor(LIGHT).fontColor(INK)
            .enabled(!this.bridgeBusy)
            .onClick(() => { this.uploadLocalCredentialsToBridge(false); })
          Button(this.l10n('从云端拉取凭据', 'Pull From qCloud'), { type: ButtonType.Capsule })
            .height(38).layoutWeight(1).fontSize(13).fontWeight(FontWeight.Medium)
            .backgroundColor(this.accent).fontColor(SURFACE)
            .enabled(!this.bridgeBusy)
            .onClick(() => { this.pullCredentialsFromBridge(false); })
        }.width('100%').padding({ left: 16, right: 16, top: 12, bottom: this.qidSyncNotice ? 10 : 14 })

        if (this.qidSyncNotice) {
          Text(this.qidSyncNotice).fontSize(12).fontColor(MUTED).lineHeight(17)
            .width('100%').padding({ left: 16, right: 16, bottom: 14 })
        }
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // Section 2: Node URL & Access Token Form
      Column({ space: 8 }) {
        Text(this.l10n('服务地址', 'Server URL'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED)
        TextInput({ placeholder: tr('https://cloud.yourdomain.com/qtube 或 https://yt.example.com', this.uiLocale), text: this.bridgeUrl })
          .height(42).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
          .onChange((val: string) => { this.bridgeUrl = val; })
        Text(this.l10n('访问令牌', 'Access Token'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED).margin({ top: 4 })
        TextInput({ placeholder: 'BRIDGE_TOKEN', text: this.bridgeToken })
          .type(InputType.Password).height(42).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
          .onChange((val: string) => { this.bridgeToken = val; })
        Button(this.bridgeBusy ? this.l10n('连接中...', 'Testing...') : this.l10n('保存并测试连接', 'Save & Test Connection'), { type: ButtonType.Capsule })
          .width('100%').height(40).margin({ top: 6 }).backgroundColor(this.accent).fontColor(SURFACE)
          .enabled(!this.bridgeBusy)
          .onClick(() => { this.saveAndTestBridge(); })
        if (this.bridgeStatusText) {
          Text(this.bridgeStatusText).fontSize(12.5).fontColor(INK).lineHeight(18).padding({ top: 4 })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
        .borderRadius(22)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // Section 3: Live Vault Status
      if (this.bridgeVault) {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Circle().width(8).height(8).fill(this.bridgeVault.hasCookie ? '#10B981' : '#94A3B8')
            Text(this.bridgeVault.account?.name
              ? (this.l10n('云端 YouTube 账号：', 'Cloud YouTube: ') + this.bridgeVault.account.name +
                (this.bridgeVault.account.handle ? ' (' + this.bridgeVault.account.handle + ')' : ''))
              : (this.bridgeVault.hasCookie ? this.l10n('qCloud 已保存 YouTube 登录态', 'qCloud YouTube session ready') : this.l10n('qCloud 尚未上传 YouTube 登录态', 'No YouTube session on qCloud')))
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
            if (this.bridgeVault.hasCookie && !isClientTerminalToken(this.bridgeToken) && this.bridgeTokenRole !== 'client') {
              Button(tr('退出登录', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(30).fontSize(12).fontColor('#D93025').backgroundColor(LIGHT)
                .padding({ left: 10, right: 10 })
                .enabled(!this.youtubeSignOutBusy)
                .onClick(() => this.confirmSignOutYouTube())
            }
          }.width('100%')
          Row({ space: 8 }) {
            Circle().width(8).height(8).fill(this.bridgeVault.qidBound ? '#0A59F7' : '#94A3B8')
            Text(this.bridgeVault.qidBound
              ? (this.l10n('绑定 QID：', 'Bound QID: ') + (this.bridgeVault.qidName || this.bridgeVault.qidEmail || this.bridgeVault.qidSub))
              : this.l10n('尚未绑定 QID', 'QID not bound yet'))
              .fontSize(12.5).fontColor(MUTED).layoutWeight(1)
          }.width('100%')
        }.width('100%').padding(16).borderRadius(22)
          .backgroundColor($r('app.color.settings_group_surface'))
          .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
      }
    }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 28 + this.pushedRouteBottomPadding() })
  }

  @Builder
  qCloudTokensContent() {
    Column({ space: 14 }) {
      Column({ space: 10 }) {
        if (!normalizeBridgeUrl(this.bridgeUrl) || this.bridgeToken.trim().length < 16) {
          SettingsNavRow({
            symbol: $r('sys.symbol.link'),
            title: this.l10n('请先配置 qCloud 地址与主访问令牌', 'Configure qCloud URL & Admin Token First'),
            onPress: () => {
              this.replaceCurrentRoute(BRIDGE_CONNECTION_ROUTE);
            }
          })
        } else if (isClientTerminalToken(this.bridgeToken) || this.bridgeTokenRole === 'client') {
          Text(this.l10n(
            '当前设备正在使用终端子令牌，无法继续签发子令牌。请在已配置主令牌的 Qtube 终端上管理。',
            'This device uses a terminal client token and cannot issue additional tokens. Manage tokens from your primary Qtube device.'
          )).fontSize(12.5).lineHeight(18).fontColor('#B26A00').width('100%')
        } else if (!this.qidSignedIn) {
          SettingsNavRow({
            symbol: $r('sys.symbol.person'),
            title: this.l10n('未登录 QID · 前往「设置 → QID」登录', 'Not signed in · Go to Settings → QID'),
            onPress: () => this.navigateToL1Qid()
          })
        } else if (this.bridgeVault && !this.bridgeVault.qidBound) {
          Button(this.l10n('先绑定当前 QID 到 qCloud', 'Bind Current QID to qCloud'), { type: ButtonType.Capsule })
            .width('100%').height(38).fontSize(13).fontColor(SURFACE).backgroundColor(this.accent)
            .enabled(!this.bridgeBusy)
            .onClick(() => { this.bindQidToCurrentBridge(false); })
        } else {
          Row({ space: 8 }) {
            TextInput({
              placeholder: this.l10n('终端备注（可选）', 'Label (optional)'),
              text: this.clientTokenLabelDraft
            })
              .layoutWeight(1).height(40).fontSize(13.5).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
              .onChange((val: string) => { this.clientTokenLabelDraft = val; })
            Button(this.clientTokensBusy ? this.l10n('生成中…', 'Creating...') : this.l10n('生成新令牌', 'Generate'), { type: ButtonType.Capsule })
              .height(40).padding({ left: 16, right: 16 }).fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(SURFACE).backgroundColor(this.accent)
              .enabled(!this.clientTokensBusy)
              .onClick(() => { this.generateNewClientToken(); })
          }.width('100%')

          if (this.newlyCreatedToken) {
            Column({ space: 8 }) {
              Row({ space: 6 }) {
                Text(this.l10n('新终端令牌已生成（仅此次完整展示）', 'New Token Generated (Shown Once)'))
                  .fontSize(12.5).fontWeight(FontWeight.Bold).fontColor('#188038').layoutWeight(1)
                Text(this.l10n('隐藏', 'Dismiss'))
                  .fontSize(12).fontColor(MUTED)
                  .onClick(() => {
                    this.newlyCreatedToken = '';
                    this.newlyCreatedTokenUrl = '';
                    this.newlyCreatedTokenLabel = '';
                  })
              }.width('100%')
              if (this.newlyCreatedTokenLabel) {
                Text(this.l10n('备注：', 'Label: ') + this.newlyCreatedTokenLabel)
                  .fontSize(12).fontColor(MUTED).width('100%')
              }
              Text(this.l10n('地址：', 'URL: ') + (this.newlyCreatedTokenUrl || normalizeBridgeUrl(this.bridgeUrl)))
                .fontSize(12).fontColor(INK).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.newlyCreatedToken)
                .fontSize(12).fontColor(INK).width('100%').padding(10).borderRadius(10)
                .backgroundColor($r('app.color.settings_group_surface'))
                .copyOption(CopyOptions.LocalDevice)
              Text(this.l10n('提示：另一台 Qtube 需先登录同一个 QID，再粘贴地址与令牌保存连接。', 'Note: Sign in to the same QID on the other Qtube before pasting URL & token.'))
                .fontSize(11.5).lineHeight(16).fontColor('#B26A00').width('100%')
              Row({ space: 8 }) {
                Button(this.l10n('复制令牌', 'Copy Token'), { type: ButtonType.Capsule })
                  .layoutWeight(1).height(36).fontSize(12.5).fontColor(SURFACE).backgroundColor('#188038')
                  .onClick(() => {
                    this.copyPlainTextWithNotice(
                      this.newlyCreatedToken,
                      this.l10n('已复制新令牌（仅同一 QID 终端可用）', 'Token copied (same QID required)')
                    );
                  })
                Button(this.l10n('复制地址+令牌', 'Copy URL + Token'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .layoutWeight(1.1).height(36).fontSize(12.5).fontColor(INK).backgroundColor($r('app.color.settings_group_surface'))
                  .onClick(() => {
                    const u = this.newlyCreatedTokenUrl || normalizeBridgeUrl(this.bridgeUrl);
                    const full = this.l10n('qCloud 地址: ', 'qCloud URL: ') + u + '\n' +
                      this.l10n('访问令牌: ', 'Access Token: ') + this.newlyCreatedToken;
                    this.copyPlainTextWithNotice(
                      full,
                      this.l10n('已复制节点地址与新令牌', 'Copied qCloud URL and new token')
                    );
                  })
              }.width('100%')
            }.width('100%').padding(12).borderRadius(14).backgroundColor(LIGHT)
          }

          if (this.clientTokenNotice) {
            Text(this.clientTokenNotice)
              .fontSize(12).lineHeight(17)
              .fontColor(this.clientTokenNoticeOk ? '#188038' : '#C54A50')
              .width('100%')
          }

          if (this.clientTokens.length > 0) {
            Column({ space: 8 }) {
              Row() {
                Text(this.l10n('已签发终端列表', 'Issued Terminal Tokens'))
                  .fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(MUTED).layoutWeight(1)
                Text(this.l10n('刷新', 'Refresh'))
                  .fontSize(12).fontColor(this.accent)
                  .onClick(() => { this.loadBridgeClientTokens(false); })
              }.width('100%')

              ForEach(this.clientTokens, (item: BridgeClientTokenItem) => {
                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Row({ space: 6 }) {
                      Text(item.label)
                        .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(item.activated
                        ? this.l10n('已同QID激活', 'Active')
                        : this.l10n('待同QID激活', 'Pending QID'))
                        .fontSize(10.5)
                        .fontColor(item.activated ? '#188038' : '#B26A00')
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6)
                        .backgroundColor(LIGHT)
                    }
                    Text(item.prefix +
                      (item.activatedDevice ? (' · ' + item.activatedDevice) : '') +
                      (item.createdAt ? (' · ' + this.formatTokenDate(item.createdAt)) : ''))
                      .fontSize(11.5).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)

                  Button(this.l10n('撤销', 'Revoke'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                    .height(30).padding({ left: 10, right: 10 }).fontSize(12)
                    .fontColor('#DC2626').backgroundColor(LIGHT)
                    .enabled(!this.clientTokensBusy)
                    .onClick(() => { this.revokeBridgeClientToken(item); })
                }.width('100%').padding({ top: 6, bottom: 6 })
              }, (item: BridgeClientTokenItem) => item.id + '|' + (item.activated ? '1' : '0') + '|' + item.activatedDevice)
            }.width('100%').padding({ top: 4 })
          } else if (!this.clientTokensBusy) {
            Row() {
              Text(this.l10n('暂无已签发的其他终端令牌', 'No terminal tokens issued yet'))
                .fontSize(12).fontColor(MUTED).layoutWeight(1)
              Text(this.l10n('刷新', 'Refresh'))
                .fontSize(12).fontColor(this.accent)
                .onClick(() => { this.loadBridgeClientTokens(false); })
            }.width('100%')
          }
        }
      }.width('100%').padding(16).borderRadius(22)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 28 + this.pushedRouteBottomPadding() })
  }

  @Builder
  qCloudMediaContent() {
    Column({ space: 14 }) {
      Column({ space: 0 }) {
        Row({ space: 12 }) {
          this.qmartRowIconBadge($r('sys.symbol.play_circle'))
          Text(this.l10n('通过 qCloud 中继视频与封面流', 'Proxy Video & Thumbnail Streams'))
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.bridgeProxyMedia }).selectedColor(this.accent)
            .onChange((enabled: boolean) => {
              this.bridgeProxyMedia = enabled;
              this.saveBridgeSettings();
            })
        }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        Column({ space: 10 }) {
          Row() {
            Text(this.l10n('qCloud 解析画质上限', 'Max Stream Resolution')).fontSize(14.5).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
            Text(this.bridgeMaxHeight.toString() + 'p').fontSize(13).fontColor(MUTED)
          }.width('100%')
          Row({ space: 8 }) {
            ForEach(BRIDGE_MAX_HEIGHTS, (h: number) => {
              Button(h.toString() + 'p', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(36).layoutWeight(1).fontSize(13)
                .fontWeight(this.bridgeMaxHeight === h ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(this.bridgeMaxHeight === h ? SURFACE : INK)
                .backgroundColor(this.bridgeMaxHeight === h ? this.accent : LIGHT)
                .onClick(() => {
                  this.bridgeMaxHeight = h;
                  this.saveBridgeSettings();
                })
            }, (h: number) => h.toString())
          }.width('100%')
        }.width('100%').padding({ left: 16, right: 16, top: 14, bottom: 16 })
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 28 + this.pushedRouteBottomPadding() })
  }

  @Builder
  qCloudOtaContent() {
    Column({ space: 14 }) {
      Column({ space: 12 }) {
        Row({ space: 12 }) {
          this.qmartRowIconBadge($r('sys.symbol.arrow_clockwise'))
          Column({ space: 2 }) {
            Text(this.remoteApiVersion
              ? trf('当前 v{0} · 内置 v{1}', [this.remoteApiVersion, BUNDLED_BRIDGE_API_VERSION], this.uiLocale)
              : trf('内置 v{0}', [BUNDLED_BRIDGE_API_VERSION], this.uiLocale))
              .fontSize(15).fontWeight(FontWeight.Bold)
              .fontColor(this.hasBridgeApiUpdate() ? '#D97706' : INK)
            if (this.bridgeOtaCapable) {
              Text(this.l10n('免 SSH 热更', 'Zero-SSH OTA'))
                .fontSize(12).fontColor('#10B981')
            } else if (this.hasAnySavedSshInfo()) {
              Text(`${this.savedSshUser || 'root'}@${this.savedSshHost}`)
                .fontSize(12).fontColor(MUTED)
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.apiUpgrading && this.apiUpgradeStage) {
          Row({ space: 8 }) {
            LoadingProgress().width(15).height(15).color(this.accent)
            Text(this.apiUpgradeStage).fontSize(12).fontColor(INK).layoutWeight(1)
          }.width('100%')
        }

        if (this.apiUpgradeNote) {
          Text(this.apiUpgradeNote).fontSize(12).lineHeight(17)
            .fontColor(this.apiUpgradeOk ? '#188038' : '#C54A50').width('100%')
        }

        Row({ space: 8 }) {
          Button(this.apiUpgrading
            ? this.l10n('升级中…', 'Upgrading...')
            : (this.bridgeOtaCapable
              ? trf('免 SSH 热更新至 v{0}', [BUNDLED_BRIDGE_API_VERSION], this.uiLocale)
              : trf('一键升级至 v{0}', [BUNDLED_BRIDGE_API_VERSION], this.uiLocale)),
            { type: ButtonType.Capsule })
            .layoutWeight(1.4).height(38).fontSize(13).fontWeight(FontWeight.Medium)
            .fontColor(SURFACE).backgroundColor(this.accent)
            .enabled(!this.apiUpgrading)
            .onClick(() => this.triggerManualBridgeApiUpgrade(false))

          Button(this.showSshEditor
            ? this.l10n('收起 SSH', 'Hide SSH')
            : this.l10n('备用 SSH', 'Fallback SSH'),
            { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .layoutWeight(0.9).height(38).fontSize(12.5)
            .fontColor(INK).backgroundColor(LIGHT)
            .onClick(() => { this.showSshEditor = !this.showSshEditor; })
        }.width('100%')

        if (this.showSshEditor || !this.bridgeOtaCapable) {
          TextInput({ text: this.draftSshHost, placeholder: this.l10n('服务器 IP 或 IP:端口', 'Server IP or IP:Port') })
            .width('100%').height(40).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
            .onChange((val: string) => { this.draftSshHost = val; })

          Row({ space: 8 }) {
            TextInput({ text: this.draftSshUser, placeholder: 'root' })
              .layoutWeight(1).height(40).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
              .onChange((val: string) => { this.draftSshUser = val; })
            TextInput({ text: this.draftSshPassword, placeholder: this.l10n('SSH 密码', 'SSH Password') })
              .type(InputType.Password)
              .layoutWeight(1.4).height(40).fontColor(INK).backgroundColor(LIGHT).borderRadius(12)
              .onChange((val: string) => { this.draftSshPassword = val; })
          }.width('100%')

          Row({ space: 8 }) {
            Button(this.l10n('仅保存 SSH', 'Save SSH'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .layoutWeight(1).height(36).fontSize(12.5)
              .fontColor(INK).backgroundColor(LIGHT)
              .enabled(!this.apiUpgrading)
              .onClick(() => this.saveSshServerInfo())

            if (this.bridgeOtaCapable) {
              Button(this.l10n('通过 SSH 重建容器', 'SSH Rebuild'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .layoutWeight(1.2).height(36).fontSize(12.5)
                .fontColor(INK).backgroundColor(LIGHT)
                .enabled(!this.apiUpgrading)
                .onClick(() => this.triggerManualBridgeApiUpgrade(true))
            }
          }.width('100%')
        }

        if (this.hasAnySavedSshInfo()) {
          Button(this.l10n('清除已保存 SSH', 'Clear Saved SSH'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .width('100%').height(36).fontSize(12.5)
            .fontColor('#DC2626').backgroundColor(LIGHT)
            .enabled(!this.apiUpgrading)
            .onClick(() => this.clearSshServerInfo())
        }
      }.width('100%').padding(16).borderRadius(22)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    }.width('100%').constraintSize({ maxWidth: 580 }).alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 28 + this.pushedRouteBottomPadding() })
  }

  @Builder
  bugReporterSheet() {
    Column() {
      QmartBugReporterSheet({
        appDisplayName: 'Qtube',
        darkMode: this.resolvedDark,
        accentColor: this.accent,
        locale: this.uiLocale,
        bottomSafeInset: (IS_PC_DEVICE || this.viewportWidth >= 700) ? 0 : this.feedBottomInset,
        onClose: () => { this.bugReporterOpen = false; },
        onSubmitted: (bugKey: string) => {
          try {
            this.getUIContext().getPromptAction().showToast({
              message: trf('反馈已提交（{0}）', [bugKey], this.uiLocale)
            });
          } catch (_) {}
        }
      })
    }.width('100%').height('100%')
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }

  @Builder
  mineSettings() {
    Column({ space: 14 }) {
      // 2. QID Unified Passport Card (1. YouTube Account is rendered above via NativeBrowsePage.profileHeader)
      this.qmartQidHeroCard()

      // 3. qCloud Group (single authoritative L1 entry -> L2/L3 hierarchy)
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.cloud'),
          title: 'qCloud',
          subtitle: normalizeBridgeUrl(this.bridgeUrl)
            ? normalizeBridgeUrl(this.bridgeUrl).replace(/^https?:\/\//, '')
            : '',
          detail: this.hasBridgeApiUpdate()
            ? (this.l10n('可升级 v', 'Update v') + BUNDLED_BRIDGE_API_VERSION)
            : (this.bridgeEnabled && isBridgeActiveNow() ? this.l10n('在线', 'Online') : this.l10n('未启用', 'Off')),
          detailHexColor: this.hasBridgeApiUpdate()
            ? '#D97706'
            : (this.bridgeEnabled && isBridgeActiveNow() ? '#10B981' : ''),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === BRIDGE_ROUTE,
          onPress: () => this.openMineL1Route(BRIDGE_ROUTE)
        })
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // 4. Personalization Group
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.square_grid_2x2'),
          title: tr('应用图标', this.uiLocale),
          detail: appIconDisplayName(findAppIconById(this.appIconId), this.uiLocale),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === APP_ICON_ROUTE,
          onPress: () => this.openMineL1Route(APP_ICON_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.paintpalette'),
          title: tr('外观', this.uiLocale),
          detail: tr(COLOR_MODES.find(choice => choice.value === this.colorMode)?.label ?? '', this.uiLocale),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === APPEARANCE_ROUTE,
          onPress: () => this.openMineL1Route(APPEARANCE_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.translate'),
          title: tr('语言与地区', this.uiLocale),
          detail: this.activeContentRegionLabel(),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === LOCALE_ROUTE,
          onPress: () => this.openMineL1Route(LOCALE_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.translate'),
          title: tr('翻译设置', this.uiLocale),
          detail: this.activeTranslationProviderSummary(),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === TRANSLATION_ROUTE,
          onPress: () => {
            this.syncTranslationDraft(TranslationPreferences.get());
            this.translationStatusText = '';
            this.translationPreviewText = '';
            this.openMineL1Route(TRANSLATION_ROUTE);
          }
        })
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // 5. Playback & Cache Management Group
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.play_circle'),
          title: tr('播放设置', this.uiLocale),
          detail: tr(QUALITY_CHOICES.find(choice => choice.value === this.quality)?.label ?? '', this.uiLocale),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === PLAYBACK_ROUTE,
          onPress: () => this.openMineL1Route(PLAYBACK_ROUTE)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.website'),
          title: tr('网页版 / 浏览器验证', this.uiLocale),
          selected: this.isMineSplitTabActive() && this.mineSplitRoot === BROWSER_ROUTE,
          onPress: () => this.openYouTubeBrowser(DEFAULT_BROWSER_URL, '', false, true)
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        Row({ space: 12 }) {
          this.qmartRowIconBadge($r('sys.symbol.trash'))
          Text(this.l10n('缓存管理', 'Cache Management'))
            .fontSize(15.5).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          Button(this.cacheClearBusy ? '...' : this.l10n('清理', 'Clear'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .height(32).fontSize(12.5).fontColor(INK).backgroundColor(LIGHT)
            .padding({ left: 12, right: 12 })
            .enabled(!this.cacheClearBusy)
            .onClick(() => { this.clearLocalHomeCache(); })
        }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16, top: 12, bottom: 12 }).alignItems(VerticalAlign.Center)
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

      // 6. App Info & Feedback Group
      Column({ space: 0 }) {
        SettingsNavRow({
          symbol: $r('sys.symbol.questionmark_circle'),
          title: tr('问题与故障反馈', this.uiLocale),
          onPress: () => {
            QmartBugSdk.addBreadcrumb('ui', 'Open bug reporter');
            this.bugReporterOpen = true;
          }
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.lock'),
          title: qtubeLegalTitle('privacy', this.uiLocale),
          onPress: () => this.openLegalDocument('privacy')
        })

        Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

        SettingsNavRow({
          symbol: $r('sys.symbol.doc_plaintext'),
          title: qtubeLegalTitle('terms', this.uiLocale),
          onPress: () => this.openLegalDocument('terms')
        })

        if (this.appVersion) {
          Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 52, right: 16 })

          SettingsNavRow({
            symbol: $r('sys.symbol.info_circle'),
            title: tr('应用版本', this.uiLocale),
            detail: this.appVersion,
            showChevron: false,
            onPress: () => {}
          })
        }
      }.width('100%').borderRadius(22).clip(true)
        .backgroundColor($r('app.color.settings_group_surface'))
        .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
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
    }.height(44).layoutWeight(1).backgroundColor(SETTINGS_CARD)
      .border({ width: this.accent === color.value ? 1.5 : 0.5, color: this.accent === color.value ? color.value : $r('app.color.settings_group_edge') })
      .accessibilityText(tr(color.label, this.uiLocale) + (this.accent === color.value ? tr('，已选中', this.uiLocale) : ''))
      .onClick(() => this.chooseAccent(color.value))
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
    const gridWidth = this.contentViewportWidth() - 2 * HOME_GRID_INSET;
    return computeFeedGridColumns(gridWidth, this.preferredHomeCardWidth, this.minimumHomeColumns());
  }

  private resizeHomeCards(): void {
    if (this.homePinchScale > 0.88 && this.homePinchScale < 1.12) {
      return;
    }
    const current = this.homeColumnCount();
    if (TELEVISION) {
      const columns = current + (this.homePinchScale >= 1.12 ? -1 : 1);
      this.tvHomeColumns = Math.max(3, Math.min(6, columns));
      return;
    }
    const gridWidth = this.contentViewportWidth() - 2 * HOME_GRID_INSET;
    const resized = computeResizedFeedCardWidth(gridWidth, current, this.homePinchScale, this.minimumHomeColumns());
    if (resized !== undefined) {
      this.preferredHomeCardWidth = resized;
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

  private homeTopSpacerHeight(): number {
    return Math.max(1, this.topSafeInset() + this.headerBarHeight() + 6 - 19);
  }

  @Builder
  homeFeed() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.homeBooted && (!isNativeApiMode() || this.homeBridgeFallbackWeb)) {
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
        if (this.homeCards.length > 0) {
          Refresh({ refreshing: $$this.homeRefreshing }) {
            Grid(this.homeScroller, this.homeGridOptions) {
              // Keep top offset inside the regular Grid flow so Row 0 stays anchored below the floating header
              // across dynamic column counts and Refresh bounces, while still scrolling behind status blur.
              GridItem() {
                Row()
                  .width('100%')
                  .height(this.homeTopSpacerHeight())
                  .hitTestBehavior(HitTestMode.None)
              }
              .focusable(false)
              .hitTestBehavior(HitTestMode.None)
              .accessibilityLevel('no')
              LazyForEach(this.homeDataSource, (card: HomeCard, index: number) => {
                GridItem() {
                  VideoCardView({
                    card: card,
                    aspect: 16 / 9,
                    firstTvCard: TELEVISION && index === 0,
                    compactShort: false,
                    watchProgress: this.cardProgressMap[card.id] ?? 0,
                    canDismiss: true,
                    onOpen: () => this.openHomeGridCard(card),
                    onDismiss: () => this.dismissVideoCard(card),
                    onMuteChannel: () => this.muteVideoChannel(card)
                  })
                }.align(Alignment.Top)
              }, (card: HomeCard, index: number) => card.id + '|' + card.title + '|' + card.duration +
                '|' + (card.shorts ? '1' : '0') +
                '|p' + Math.round((this.cardProgressMap[card.id] ?? 0) * 100).toString() +
                (TELEVISION && index === 0 ? '|tv0' : ''))
            }.columnsTemplate('1fr '.repeat(this.homeColumnCount()).trim()).columnsGap(HOME_GRID_GAP).rowsGap(19)
              .cachedCount(2)
              .width('100%').height('100%')
              .onAppear(() => this.focusTvHomeCard())
              .padding({
                top: 0,
                left: HOME_GRID_INSET,
                right: HOME_GRID_INSET + this.feedCutoutRight,
                bottom: this.feedBottomReserve(16)
              })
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
              Row({ space: 10 }) {
                this.homeRetryButton()
                Button(tr('网页验证', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(40).fontColor(this.accent).padding({ left: 14, right: 14 })
                  .backgroundColor(LIGHT).border({ width: 0.7, color: $r('app.color.glass_outline') })
                  .onClick(() => this.openYouTubeBrowser(DEFAULT_BROWSER_URL))
              }
            }
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).padding({ top: this.topSafeInset() + this.headerBarHeight() })
        }
      }.width('100%').height('100%').backgroundColor($r('app.color.page_surface'))
        .linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())
      if (this.homeCards.length > 0 && (this.homeNotice || (this.homeLoading && !this.homeRefreshing && !this.inBackground && this.activeTab === 0))) {
        Column({ space: 6 }) {
          if (this.homeNotice) {
            Row({ space: 8 }) {
              Text(this.homeNotice).fontSize(12).fontColor(MUTED).layoutWeight(1)
              Button(tr('网页验证', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(34).fontSize(12).fontColor(this.accent)
                .backgroundColor(LIGHT).border({ width: 0.7, color: $r('app.color.glass_outline') })
                .padding({ left: 10, right: 10 })
                .onClick(() => this.openYouTubeBrowser(DEFAULT_BROWSER_URL))
              this.homeRetryButton()
            }
            .width('100%')
            .padding({ left: 12, right: 8, top: 6, bottom: 6 })
            .borderRadius(16)
            .backgroundColor($r('app.color.settings_group_surface'))
            .border({ width: 0.7, color: $r('app.color.glass_outline') })
            .shadow({ radius: 10, color: '#26000000', offsetY: 2 })
            .hitTestBehavior(HitTestMode.Default)
          }
          if (this.homeLoading && !this.homeRefreshing && !this.inBackground && this.activeTab === 0) {
            Row({ space: 6 }) {
              LoadingProgress().width(15).height(15).color(this.accent)
              Text(tr('正在加载首页', this.uiLocale)).fontSize(12).fontColor(MUTED)
            }
            .padding({ left: 12, right: 14, top: 6, bottom: 6 })
            .borderRadius(16)
            .backgroundColor($r('app.color.settings_group_surface'))
            .border({ width: 0.7, color: $r('app.color.glass_outline') })
            .shadow({ radius: 10, color: '#26000000', offsetY: 2 })
            .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({
          top: this.topSafeInset() + this.headerBarHeight() + 4,
          left: HOME_GRID_INSET,
          right: HOME_GRID_INSET + this.feedCutoutRight
        })
        .hitTestBehavior(HitTestMode.Transparent)
      }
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
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }

  private floatingPillWidth(): number {
    return this.viewportWidth > 0
      ? Math.min(FLOATING_TAB_WIDTH, Math.max(200, this.viewportWidth - 24))
      : FLOATING_TAB_WIDTH;
  }

  private floatingTabsOuterWidth(): number {
    return this.viewportWidth > 0
      ? Math.min(FLOATING_TAB_OUTER_WIDTH, this.viewportWidth)
      : FLOATING_TAB_OUTER_WIDTH;
  }

  @Builder
  floatingTabItem(index: number, icon: Resource, selectedIcon: Resource, labelKey: string, localizeLabel: boolean = true) {
    Column({ space: 2 }) {
      SymbolGlyph(this.activeTab === index ? selectedIcon : icon)
        .fontSize(this.tabHeight === 48 ? 20 : this.tabHeight === 64 ? 23 : 21)
        .fontWeight(this.activeTab === index ? FontWeight.Bold : FontWeight.Medium)
        .fontColor([this.activeTab === index ? this.accent : TAB_INACTIVE])
      Text(localizeLabel ? tr(labelKey, this.uiLocale) : labelKey)
        .width('100%')
        .fontSize(this.tabHeight === 48 ? 10 : 10.5)
        .lineHeight(12)
        .textAlign(TextAlign.Center)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.activeTab === index ? this.accent : TAB_INACTIVE)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityText(localizeLabel ? tr(labelKey, this.uiLocale) : labelKey)
  }

  private tabStyle(icon: Resource, selectedIcon: Resource, label: string, height: number, accent: string): BottomTabBarStyle {
    const iconSize = height === 48 ? 20 : height === 64 ? 24 : 22;
    const symbols: TabBarSymbol = {
      normal: new SymbolGlyphModifier(icon).fontSize(iconSize).fontWeight(FontWeight.Medium).fontColor([TAB_INACTIVE]),
      selected: new SymbolGlyphModifier(selectedIcon).fontSize(iconSize).fontWeight(FontWeight.Bold).fontColor([accent])
    };
    return BottomTabBarStyle.of(symbols, label).labelStyle({
      font: { size: height === 48 ? 10 : 11, weight: FontWeight.Medium },
      selectedColor: accent,
      unselectedColor: TAB_INACTIVE
    });
  }

  @Builder
  tabletRailNavButton(
    icon: Resource,
    labelKey: string,
    localizeLabel: boolean,
    selected: boolean,
    darkVideo: boolean,
    showDot: boolean,
    onPress: () => void
  ) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        SymbolGlyph(icon)
          .fontSize(this.compactLandscape() ? 19 : 20)
          .fontWeight(selected ? FontWeight.Bold : FontWeight.Medium)
          .fontColor([
            selected
              ? this.accent
              : (darkVideo ? '#FFFFFF' : TAB_INACTIVE)
          ])
        if (showDot) {
          Circle()
            .width(6.5)
            .height(6.5)
            .fill(this.accent)
            .margin({ top: -1, right: -1 })
        }
      }
    }
    .width(40)
    .height(this.compactLandscape() ? 34 : 38)
    .borderRadius(this.compactLandscape() ? 17 : 19)
    .padding(0)
    .backgroundColor(Color.Transparent)
    .accessibilityText(localizeLabel ? tr(labelKey, this.uiLocale) : labelKey)
    .accessibilitySelected(selected)
    .onClick(() => onPress())
  }

  @Builder
  buildTabletTopRailContent(darkVideo: boolean) {
    Column() {
      Column({ space: 2 }) {
        Image(appIconResource(this.appIconId))
          .width(28)
          .height(28)
          .objectFit(ImageFit.Cover)
          .syncLoad(true)
          .clip(true)
          .draggable(false)
          .borderRadius(8)
          .margin({ top: 2, bottom: 4 })
          .accessibilityText($r('app.string.app_name'))
          .onClick(() => this.handleSideRailTabPress(0))

        Row()
          .width(22)
          .height(0.5)
          .backgroundColor(darkVideo ? '#33FFFFFF' : $r('app.color.glass_outline'))
          .margin({ bottom: 2 })

        this.tabletRailNavButton(
          $r('sys.symbol.house_fill'), '首页', true,
          !darkVideo && !this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen && this.activeTab === 0,
          darkVideo, false,
          () => this.handleSideRailTabPress(0)
        )
        this.tabletRailNavButton(
          $r('sys.symbol.play_circle_fill'), 'Shorts', false,
          darkVideo || (!this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen && this.activeTab === 1),
          darkVideo, false,
          () => this.handleSideRailTabPress(1)
        )
        this.tabletRailNavButton(
          $r('sys.symbol.square_stack_3d_fill'), '订阅', true,
          !darkVideo && !this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen && this.activeTab === 2,
          darkVideo, false,
          () => this.handleSideRailTabPress(2)
        )
        this.tabletRailNavButton(
          $r('sys.symbol.person_fill'), '我的', true,
          !darkVideo && !this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen && this.activeTab === 3,
          darkVideo, false,
          () => this.handleSideRailTabPress(3)
        )
      }
      .width(this.tabletRailPillWidth())
      .padding({ top: 6, bottom: 6, left: 2, right: 2 })
      .borderRadius(23)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Color.Transparent)
      .attributeModifier(darkVideo ? this.videoGlassModifier : this.headerGlassModifier)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(Color.Transparent)
  }

  @Builder
  buildTabletBottomRailContent(darkVideo: boolean) {
    Column() {
      Column({ space: 2 }) {
        // Exact requested order: 通知 -> 新增 -> 设置
        this.tabletRailNavButton(
          $r('sys.symbol.bell_fill'), '通知', true,
          this.notificationsSheetOpen || this.cloudUnreadNotificationCount > 0,
          darkVideo,
          this.cloudUnreadNotificationCount > 0,
          () => this.openNotificationsFromRail()
        )
        this.tabletRailNavButton(
          $r('sys.symbol.plus_circle_fill'), '新增', true,
          this.createSheetOpen,
          darkVideo,
          false,
          () => this.openCreateFromRail()
        )
        this.tabletRailNavButton(
          $r('sys.symbol.gearshape_fill'), '设置', true,
          this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen,
          darkVideo,
          false,
          () => this.openSettingsFromRail()
        )
      }
      .width(this.tabletRailPillWidth())
      .padding({ top: 6, bottom: 6, left: 2, right: 2 })
      .borderRadius(23)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Color.Transparent)
      .attributeModifier(darkVideo ? this.videoGlassModifier : this.headerGlassModifier)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(Color.Transparent)
  }

  @Builder
  buildTabletPageTopRailTitle() {
    this.buildTabletTopRailContent(false);
  }

  @Builder
  buildTabletPageBottomRailTitle() {
    this.buildTabletBottomRailContent(false);
  }

  @Builder
  buildTabletShortsTopRailTitle() {
    this.buildTabletTopRailContent(true);
  }

  @Builder
  buildTabletShortsBottomRailTitle() {
    this.buildTabletBottomRailContent(true);
  }

  @Builder
  buildTabletPageLeftRails() {
    Column() {
      Navigation()
        .mode(NavigationMode.Stack)
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .hideToolBar(true)
        .title(
          {
            builder: this.buildTabletPageTopRailTitle,
            height: this.tabletTopRailHeight()
          },
          { backgroundColor: Color.Transparent }
        )
        .width(this.tabletRailOuterWidth())
        .height(this.tabletTopRailHeight())
        .backgroundColor(Color.Transparent)
        .clip(false)

      Blank()
        .hitTestBehavior(HitTestMode.None)

      Navigation()
        .mode(NavigationMode.Stack)
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .hideToolBar(true)
        .title(
          {
            builder: this.buildTabletPageBottomRailTitle,
            height: this.tabletBottomRailHeight()
          },
          { backgroundColor: Color.Transparent }
        )
        .width(this.tabletRailOuterWidth())
        .height(this.tabletBottomRailHeight())
        .backgroundColor(Color.Transparent)
        .clip(false)
    }
    .width(this.tabletRailOuterWidth())
    .height('100%')
    .padding({
      top: Math.max(10, this.topSafeInset() + (this.compactLandscape() ? 6 : 12)),
      bottom: Math.max(14, this.feedTabInset() + 10)
    })
    .margin({ left: 10 + this.feedCutoutLeft })
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
    .zIndex(4)
  }

  @Builder
  buildTabletShortsLeftRails() {
    Column() {
      Navigation()
        .mode(NavigationMode.Stack)
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .hideToolBar(true)
        .title(
          {
            builder: this.buildTabletShortsTopRailTitle,
            height: this.tabletTopRailHeight()
          },
          { backgroundColor: Color.Transparent }
        )
        .width(this.tabletRailOuterWidth())
        .height(this.tabletTopRailHeight())
        .backgroundColor(Color.Transparent)
        .clip(false)

      Blank()
        .hitTestBehavior(HitTestMode.None)

      Navigation()
        .mode(NavigationMode.Stack)
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .hideToolBar(true)
        .title(
          {
            builder: this.buildTabletShortsBottomRailTitle,
            height: this.tabletBottomRailHeight()
          },
          { backgroundColor: Color.Transparent }
        )
        .width(this.tabletRailOuterWidth())
        .height(this.tabletBottomRailHeight())
        .backgroundColor(Color.Transparent)
        .clip(false)
    }
    .width(this.tabletRailOuterWidth())
    .height('100%')
    .padding({
      top: Math.max(16, this.feedTopInset + 8),
      bottom: Math.max(14, this.feedBottomInset + 10)
    })
    .margin({ left: 10 + this.feedCutoutLeft })
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
    .zIndex(4)
  }

  @Builder
  sideRail(inShortsOverlay: boolean = false) {
    Column({ space: this.compactLandscape() ? 6 : 8 }) {
      Row() {
        Image(appIconResource(this.appIconId))
          .width(IS_PC_DEVICE ? 28 : (this.compactLandscape() ? 26 : 30))
          .height(IS_PC_DEVICE ? 28 : (this.compactLandscape() ? 26 : 30))
          .objectFit(ImageFit.Cover)
          .syncLoad(true)
          .clip(true)
          .draggable(false)
          .borderRadius(7)
          .accessibilityText($r('app.string.app_name'))
      }
      .width('100%')
      .height(IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (this.compactLandscape() ? 42 : 50))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.handleSideRailTabPress(0))

      SideRailItem({
        index: 0, activeTab: inShortsOverlay ? 1 : (this.tabletSettingsOpen || this.notificationsSheetOpen ? -1 : this.activeTab), compact: this.compactLandscape(), iconOnly: true,
        icon: $r('sys.symbol.house_fill'), selectedIcon: $r('sys.symbol.house_fill'),
        labelKey: '首页', localizeLabel: true,
        onPress: () => this.handleSideRailTabPress(0)
      })
      SideRailItem({
        index: 1, activeTab: inShortsOverlay ? 1 : (this.tabletSettingsOpen || this.notificationsSheetOpen ? -1 : this.activeTab), compact: this.compactLandscape(), iconOnly: true,
        icon: $r('sys.symbol.play_circle_fill'), selectedIcon: $r('sys.symbol.play_circle_fill'),
        labelKey: 'Shorts', localizeLabel: false,
        onPress: () => this.handleSideRailTabPress(1)
      })
      SideRailItem({
        index: 2, activeTab: inShortsOverlay ? 1 : (this.tabletSettingsOpen || this.notificationsSheetOpen ? -1 : this.activeTab), compact: this.compactLandscape(), iconOnly: true,
        icon: $r('sys.symbol.square_stack_3d_fill'), selectedIcon: $r('sys.symbol.square_stack_3d_fill'),
        labelKey: '订阅', localizeLabel: true,
        onPress: () => this.handleSideRailTabPress(2)
      })
      SideRailItem({
        index: 3, activeTab: inShortsOverlay ? 1 : (this.tabletSettingsOpen || this.notificationsSheetOpen ? -1 : this.activeTab), compact: this.compactLandscape(), iconOnly: true,
        icon: $r('sys.symbol.person_fill'), selectedIcon: $r('sys.symbol.person_fill'),
        labelKey: '我的', localizeLabel: true,
        onPress: () => this.handleSideRailTabPress(3)
      })
      Blank()

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        Stack({ alignContent: Alignment.TopEnd }) {
          SymbolGlyph($r('sys.symbol.bell_fill'))
            .fontSize(19)
            .fontColor([this.notificationsSheetOpen || this.cloudUnreadNotificationCount > 0 ? this.accent : TAB_INACTIVE])
          if (this.cloudUnreadNotificationCount > 0) {
            Circle().width(7).height(7).fill(this.accent).margin({ top: -1, right: -1 })
          }
        }
      }
      .width(40).height(40)
      .backgroundColor(this.notificationsSheetOpen ? LIGHT : Color.Transparent)
      .accessibilityText(tr('通知', this.uiLocale))
      .onClick(() => this.openNotificationsFromRail())

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.plus_circle_fill'))
          .fontSize(20)
          .fontColor([this.createSheetOpen ? this.accent : TAB_INACTIVE])
      }
      .width(40).height(40)
      .backgroundColor(this.createSheetOpen ? LIGHT : Color.Transparent)
      .accessibilityText(tr('新增', this.uiLocale))
      .onClick(() => this.openCreateFromRail())

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.gearshape_fill'))
          .fontSize(19)
          .fontColor([this.tabletSettingsOpen && !this.notificationsSheetOpen ? this.accent : TAB_INACTIVE])
      }
      .width(40).height(40)
      .backgroundColor(this.tabletSettingsOpen && !this.notificationsSheetOpen ? LIGHT : Color.Transparent)
      .accessibilityText(tr('设置', this.uiLocale))
      .onClick(() => this.openSettingsFromRail())
    }.width(this.activeSideRailWidth() + this.feedCutoutLeft).height('100%')
      .padding({
        top: this.topSafeInset(),
        left: 6 + this.feedCutoutLeft,
        right: 6,
        bottom: (this.compactLandscape() ? 10 : 20) + (inShortsOverlay ? this.feedBottomInset : this.feedTabInset())
      })
      .backgroundColor($r('app.color.page_surface'))
      .border({ width: { right: 0.5 }, color: $r('app.color.page_rule') })
      .alignItems(HorizontalAlign.Center)
  }

  @Builder
  mainBody() {
    Stack({ alignContent: Alignment.Top }) {
      Stack({ alignContent: Alignment.Bottom }) {
        Stack() {
          this.homeFeed()
        }.width('100%').height('100%').visibility(this.activeTab === 0 ? Visibility.Visible : Visibility.Hidden)
        if (this.activeTab === 2 || this.activeTab === 3) {
          ForEach([this.activeTab.toString() + ':' + this.loginRevision.toString() + ':' +
            (this.usesSideRail() ? 'rail' : 'tab') + ':' +
            (this.activeTab === 2 ? effectiveYouTubeLanguage() : this.contentLanguage) + ':' + this.contentRegion],
            (_route: string) => {
              NativeBrowsePage({
                path: this.activeTab === 2 ? '/feed/subscriptions' : '/feed/you',
                section: this.activeTab === 2 ? 'subscriptions' : 'mine',
                viewportWidth: this.contentViewportWidth(),
                includeMineSettings: !this.usesSideRail(),
                topPadding: this.activeTab === 3 ? (IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : (this.topSafeInset() + 12)) : (this.topSafeInset() + this.headerBarHeight() + 8),
                bottomPadding: this.feedBottomReserve(20),
                onVideo: card => this.openHomeCard(card),
                onBrowse: (path, title) => this.openBrowse(path, title),
                onSignIn: () => this.openNativeSignIn(),
                onSignOut: () => this.confirmSignOutYouTube(),
                onDownloads: () => this.pushRoute(DOWNLOADS_ROUTE),
                onProfile: (profile?: BrowseSnapshot) => {
                  this.profileDetails = profile;
                  this.pushRoute(PROFILE_ROUTE);
                },
                onToggleHideSubShorts: (hide: boolean) => {
                  this.hideSubShorts = hide;
                  this.storeSetting('hideSubShorts', hide);
                },
                mineSettings: () => { this.mineSettings(); }
              }).linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())
            }, (route: string) => route)
        }
        if (this.activeTab === 1) {
          this.shortsList()
        }
        if (this.usesSideRail() && this.tabletSettingsOpen) {
          QtubeResizableWorkspace({
            showSideBar: true,
            rightSide: isRtlLocale(this.uiLocale),
            initialWidth: this.resolvedMineSidebarWidth(),
            minWidth: this.mineSidebarMinWidth(),
            maxWidth: MINE_SIDEBAR_WIDTH_MAX,
            defaultWidth: this.mineSidebarDefaultWidth(),
            accentColor: this.accent,
            dividerLabel: tr('拖动调整侧栏宽度', this.uiLocale),
            onWidthSettled: (width: number) => this.saveMineSidebarWidth(width),
            sidebarContent: () => { this.settingsLeftSidebarPane(); },
            content: () => { this.mineRightDetailPane(); }
          }).width('100%').height('100%').zIndex(3)
        }
        if (this.notificationsSheetOpen) {
          CloudNotificationsSheet({
            topInset: this.topSafeInset(),
            bottomInset: this.feedTabInset(),
            hasLeftRail: this.usesSideRail(),
            pcHeaderAvoidRight: IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0,
            onClose: () => { this.notificationsSheetOpen = false; },
            onOpenQCloudSettings: () => { this.openQCloudFromNotifications(); },
            onUpgradeQCloud: () => {
              this.notificationsSheetOpen = false;
              if (this.bridgeOtaCapable || this.hasAnySavedSshInfo()) {
                this.triggerManualBridgeApiUpgrade(false);
              } else {
                this.openQCloudFromNotifications();
              }
            },
            onOpenNotification: (item: CloudNotificationItem) => { this.handleNotificationItemTap(item); },
            onUnreadCountChange: (count: number) => { this.cloudUnreadNotificationCount = count; }
          }).width('100%').height('100%').zIndex(4)
        }
        if (this.createSheetOpen) {
          YouTubeCreateSheet({
            topInset: this.topSafeInset(),
            bottomInset: this.feedTabInset(),
            pcHeaderAvoidRight: IS_PC_DEVICE ? PC_WINDOW_CONTROLS_AVOID_RIGHT : 0,
            onClose: () => { this.createSheetOpen = false; },
            onOpenWebUpload: (url: string) => {
              this.createSheetOpen = false;
              this.openYouTubeBrowser(url);
            },
            onOpenExternalUrl: (url: string) => {
              this.createSheetOpen = false;
              this.openExternalBrowserUrl(url);
            },
            onOpenSignIn: () => {
              this.createSheetOpen = false;
              this.openNativeSignIn();
            }
          }).width('100%').height('100%').zIndex(5)
        }
        if (!this.usesSideRail()) {
          if (SUPPORTS_FLOATING_TABS && hasSystemGlass()) {
            Tabs({ barPosition: BarPosition.End, controller: this.tabs, index: this.activeTab }) {
              TabContent() {}.hitTestBehavior(HitTestMode.None)
                .tabBar(this.floatingTabItem(0, $r('sys.symbol.house_fill'), $r('sys.symbol.house_fill'), '首页', true))
              TabContent() {}.hitTestBehavior(HitTestMode.None)
                .tabBar(this.floatingTabItem(1, $r('sys.symbol.play_circle_fill'), $r('sys.symbol.play_circle_fill'), 'Shorts', false))
              TabContent() {}.hitTestBehavior(HitTestMode.None)
                .tabBar(this.floatingTabItem(2, $r('sys.symbol.square_stack_3d_fill'), $r('sys.symbol.square_stack_3d_fill'), '订阅', true))
              TabContent() {}.hitTestBehavior(HitTestMode.None)
                .tabBar(this.floatingTabItem(3, $r('sys.symbol.person_fill'), $r('sys.symbol.person_fill'), '我的', true))
            }
            .width(this.floatingTabsOuterWidth())
            .height(this.tabHeight + 11 + this.feedTabInset())
            .scrollable(false)
            .animationMode(AnimationMode.NO_ANIMATION)
            .animationDuration(0)
            .barMode(BarMode.Fixed)
            .barHeight(this.tabHeight)
            .barOverlap(true)
            .barFloatingStyle({
              barWidth: {
                smallBarWidth: this.floatingPillWidth(),
                mediumBarWidth: this.floatingPillWidth(),
                largeBarWidth: this.floatingPillWidth()
              },
              barSideMargin: 12,
              barBottomMargin: TAB_BOTTOM_MARGIN + this.feedTabInset(),
              maskHeight: 0,
              maskColor: Color.Transparent,
              systemMaterial: this.resolveTabMaterial(),
              adaptToHandedness: false
            })
            .backgroundColor(Color.Transparent)
            .hitTestBehavior(HitTestMode.Transparent)
            .onTabBarClick(index => this.homeTabTapped(index))
            .onChange(index => this.switchTab(index))
          } else if (SUPPORTS_FLOATING_TABS) {
            Row() {
              Row() {
                this.floatingTabItem(0, $r('sys.symbol.house_fill'), $r('sys.symbol.house_fill'), '首页', true)
              }
              .layoutWeight(1)
              .height('100%')
              .onClick(() => this.handleFloatingTabTap(0))

              Row() {
                this.floatingTabItem(1, $r('sys.symbol.play_circle_fill'), $r('sys.symbol.play_circle_fill'), 'Shorts', false)
              }
              .layoutWeight(1)
              .height('100%')
              .onClick(() => this.handleFloatingTabTap(1))

              Row() {
                this.floatingTabItem(2, $r('sys.symbol.square_stack_3d_fill'), $r('sys.symbol.square_stack_3d_fill'), '订阅', true)
              }
              .layoutWeight(1)
              .height('100%')
              .onClick(() => this.handleFloatingTabTap(2))

              Row() {
                this.floatingTabItem(3, $r('sys.symbol.person_fill'), $r('sys.symbol.person_fill'), '我的', true)
              }
              .layoutWeight(1)
              .height('100%')
              .onClick(() => this.handleFloatingTabTap(3))
            }
            .width(this.floatingPillWidth())
            .height(this.tabHeight)
            .borderRadius(this.tabHeight / 2)
            .backgroundColor(this.resolvedDark ? '#EB1C1C1E' : '#F2FFFFFF')
            .border({ width: 0.75, color: this.resolvedDark ? '#2EFFFFFF' : '#1F000000' })
            .shadow({ radius: 14, color: this.resolvedDark ? '#55000000' : '#1F000000', offsetX: 0, offsetY: 4 })
            .margin({ bottom: TAB_BOTTOM_MARGIN + this.feedTabInset() })
          } else {
            Tabs({ barPosition: BarPosition.End, controller: this.tabs, index: this.activeTab }) {
              TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.house_fill'), $r('sys.symbol.house_fill'),
                tr('首页', this.uiLocale), this.tabHeight, this.accent))
              TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.play_circle_fill'), $r('sys.symbol.play_circle_fill'),
                'Shorts', this.tabHeight, this.accent))
              TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.square_stack_3d_fill'), $r('sys.symbol.square_stack_3d_fill'),
                tr('订阅', this.uiLocale), this.tabHeight, this.accent))
              TabContent() {}.tabBar(this.tabStyle($r('sys.symbol.person_fill'), $r('sys.symbol.person_fill'),
                tr('我的', this.uiLocale), this.tabHeight, this.accent))
            }.width('100%').height(this.tabHeight + this.feedTabInset())
              .barHeight(this.tabHeight)
              .barOverlap(false)
              .barBackgroundColor(this.activeTab === 3 ? SETTINGS_BG : $r('app.color.page_surface'))
              .backgroundColor(this.activeTab === 3 ? SETTINGS_BG : $r('app.color.page_surface'))
              .padding({ bottom: this.feedTabInset() })
              .scrollable(false)
              .onTabBarClick(index => this.homeTabTapped(index))
              .onChange(index => this.switchTab(index))
          }
        }
      }.width('100%').height('100%')

      // Qwitter-style floating transparent Navigation().title(...) hosting Liquid Glass header button groups below transparent blurred status bar
      if (this.activeTab !== 3 && !this.tabletSettingsOpen && !this.notificationsSheetOpen && !this.createSheetOpen) {
        Navigation()
          .mode(NavigationMode.Stack)
          .titleMode(NavigationTitleMode.Mini)
          .hideBackButton(true)
          .hideToolBar(true)
          .title({ builder: this.header, height: this.headerBarHeight() }, { backgroundColor: Color.Transparent })
          .width('100%')
          .height(this.headerBarHeight())
          .margin({ top: this.topSafeInset() })
          .backgroundColor(Color.Transparent)
          .clip(false)
          .hitTestBehavior(HitTestMode.Transparent)
      }
    }.width('100%').height('100%').layoutWeight(1)
      .backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))
  }

  @Builder
  mainPage() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row() {
        if (this.useTabletButtonGroupRail()) {
          // Tablet rail lane: reserves exact space for the two aligned Liquid Glass button groups (Qgram pattern).
          Column()
            .width(this.tabletRailStripWidth() + this.feedCutoutLeft)
            .height('100%')
            .backgroundColor(this.tabletRailStripBg())
        } else if (this.usesSideRail()) {
          this.sideRail()
        }
        this.mainBody()
      }.width('100%').height('100%')
        .backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))

      if (this.useTabletButtonGroupRail()) {
        this.buildTabletPageLeftRails()
      }
    }.width('100%').height('100%')
      .backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))
      .visibility(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? Visibility.Hidden : Visibility.Visible)
      .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
  }

  @Builder
  contentLayer() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.activeTab === 1 && !this.watchParams?.shorts && (!isNativeApiMode() || this.shortsBridgeFallbackWeb)) {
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
                this.loadShortsList(forceRefresh, false, true);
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
      if (this.watchParams?.shorts && (!isNativeApiMode() || this.shortsBridgeFallbackWeb)) {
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
            .backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))
            .navDestination(this.appearanceDestination)
        }.width('100%').height('100%').backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))
          .visibility(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
      } else {
        Navigation(this.appearanceRoutes) {
          this.mainPage()
        }.width('100%').height('100%').mode(NavigationMode.Stack).hideTitleBar(true)
          .backgroundColor(this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface'))
          .navDestination(this.appearanceDestination)
          .accessibilityLevel(this.watchParams && !this.watchMinimized && !this.watchSystemPip ? 'no-hide-descendants' : 'auto')
      }

      ForEach(this.playerItems(), (params: WatchParams) => {
        this.watchSlot(params, this.slotKeyFor(params))
      }, (params: WatchParams) => this.slotKeyFor(params))

      if (this.isShortsSideRailMode()) {
        if (this.useTabletButtonGroupRail()) {
          Column() {
            this.buildTabletShortsLeftRails()
          }.position({ x: 0, y: 0 }).height('100%').zIndex(4)
            .hitTestBehavior(HitTestMode.Transparent)
        } else {
          Column() {
            this.sideRail(true)
          }.position({ x: 0, y: 0 }).height('100%').zIndex(4)
        }
      }
    }.width('100%').height(LayoutPolicy.matchParent).clip(true)
      .ignoreLayoutSafeArea(this.contentIgnoreSafeAreaEdges().length > 0 ? [LayoutSafeAreaType.SYSTEM] : [],
        this.contentIgnoreSafeAreaEdges())
      .onSizeChange((_oldSize, size) => {
        const nextW = Math.round(Number(size.width) || 0);
        const nextH = Math.round(Number(size.height) || 0);
        if (nextW > 0 && Math.abs(nextW - this.viewportWidth) >= 1) {
          this.viewportWidth = nextW;
        }
        if (nextH > 0 && Math.abs(nextH - this.viewportHeight) >= 1) {
          this.viewportHeight = nextH;
        }
        this.syncMineSplitForViewportChange();
        this.syncSystemBarColors();
        this.miniOffsetX = this.clampMiniOffsetX(this.miniOffsetX);
        this.miniOffsetY = this.clampMiniOffsetY(this.miniOffsetY);
      })
  }

  @Builder
  watchSlot(params: WatchParams, slotKey: string) {
    WatchPage({
      initialVideo: params,
      shortsCounts: this.shortsCounts,
      shortsDesktopLayout: this.isShortsSideRailMode(),
      minimized: this.$watchMinimized,
      systemPip: this.$watchSystemPip,
      topInset: IS_PC_DEVICE ? 0 : ((this.isShortsSideRailMode() || !this.watchFullscreen) ? this.feedTopInset : (this.windowLayoutFullScreen ? this.liveTopInset : 0)),
      navigationInset: (this.extendsWatchBottom() || this.isShortsSideRailMode()) ? this.feedBottomInset : 0,
      standby: !this.isActiveSlot(slotKey),
      shortResume: this.shortProgressCache.get(params.id),
      onShortProgress: (id: string, seconds: number, duration?: number, completed?: boolean, explicit?: boolean) => {
        this.recordShortProgress(id, seconds, duration ?? 0, completed === true, explicit === true);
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
      onOpenChannel: (path: string, title: string) => this.openBrowse(path, title),
      onOpenBrowser: (url: string, returnVideoId: string, retryOnReturn: boolean) =>
        this.openYouTubeBrowser(url, returnVideoId, retryOnReturn)
    }).width(this.watchMinimized
      ? this.miniPlayerWidth()
      : (this.isShortsSideRailMode() ? this.shortsWatchStageWidth() : '100%'))
      .height(this.watchMinimized ? this.miniPlayerHeight() : '100%')
      .borderRadius(this.watchMinimized ? 12 : 0)
      .clip(this.watchMinimized)
      .shadow(this.watchMinimized ? { radius: 16, color: '#55000000', offsetY: 4 } : { radius: 0, color: Color.Transparent })
      .margin({ bottom: this.watchMinimized ? this.miniDefaultBottomMargin() : 0, right: this.watchMinimized ? MINI_PLAYER_MARGIN : 0 })
      .animation(!this.miniDragging && !this.watchSystemPip && !this.inBackground && !params.shorts
        ? { duration: 280, curve: Curve.FastOutSlowIn }
        : { duration: 0 })
      .translate({ x: this.watchTranslateXForSlot(slotKey), y: this.watchTranslateYForSlot(slotKey, params) })
      .zIndex(this.watchSystemPip || !this.watchParams ? -1 : (this.isActiveSlot(slotKey) ? 1 : 2))
      .hitTestBehavior(this.isActiveSlot(slotKey) && !this.shortsSliding ? HitTestMode.Default : HitTestMode.None)
      .accessibilityLevel(this.watchSystemPip || !this.isActiveSlot(slotKey) ? 'no-hide-descendants' : 'auto')
      .transition(params.shorts || this.watchSystemPip
        ? TransitionEffect.IDENTITY
        : TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut })
          .combine(TransitionEffect.translate({ y: 28 }).animation({ duration: 240, curve: Curve.FastOutSlowIn })))
  }

  pageTransition() {
    if (IS_PC_DEVICE) {
      PageTransitionEnter({ duration: 0 })
      PageTransitionExit({ duration: 0 })
    } else {
      PageTransitionEnter({ duration: 240, curve: Curve.FastOutSlowIn })
        .slide(SlideEffect.Right)
      PageTransitionExit({ duration: 220, curve: Curve.FastOutSlowIn })
        .opacity(0.92)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.needsOnboarding()) {
        WelcomeOnboardingPage({
          appIconId: this.appIconId,
          busy: this.qidBusy,
          pending: this.qidPollHandle !== undefined,
          status: this.qidSyncNotice,
          agreed: this.onboardingLegalAgreed,
          topInset: IS_PC_DEVICE ? PC_TITLE_BAR_HEIGHT : this.feedTopInset,
          bottomInset: this.feedBottomInset,
          onQidLogin: () => { this.beginOnboardingQidLogin(); },
          onRefreshPoll: () => { this.pollQidLoginOnce(0); },
          onCancelPoll: () => { this.stopQidPolling(); },
          onSkipLogin: () => { this.skipOnboardingLogin(); },
          onOpenLegal: (docId: LegalDocId) => { this.openLegalDocument(docId); },
          onAgreedChange: (agreed: boolean) => { this.onboardingLegalAgreed = agreed; }
        }).width('100%').height('100%')
      } else {
        Stack() {}
          .width('100%').height('100%')
          .backgroundColor((this.isShortsSideRailMode() || this.isActiveWatchOverlay())
            ? '#000000'
            : (this.usesSettingsBackdrop() ? SETTINGS_BG : $r('app.color.page_surface')))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
          .hitTestBehavior(HitTestMode.None)
        this.contentLayer()
        this.bridgeUpgradeBanner()
        Row() {}
          .width(1)
          .height(1)
          .position({ x: 0, y: 0 })
          .opacity(0)
          .hitTestBehavior(HitTestMode.None)
          .id('qtube-bug-reporter-anchor')
          .bindSheet(
            $$this.bugReporterOpen,
            this.bugReporterSheet(),
            QmartBugSdk.nativeSheetOptions(
              this.resolvedDark,
              IS_PC_DEVICE || this.viewportWidth >= 700,
              () => { this.bugReporterOpen = false; }
            )
          )
      }
    }.width('100%').height('100%')
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
