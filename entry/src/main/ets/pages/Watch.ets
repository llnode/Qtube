import { isRtlLocale, tr, trf } from '../i18n/UiLanguage';
import { isNativeBrowsePath } from '../feed/NativeBrowseData';
import { qtubeVideoCard } from '../components/VideoCard';
import {
  createPlayerGlassMaterial,
  DEFAULT_GLASS_INTENSITY,
  GLASS_INTENSITY_KEY,
  normalizeGlassIntensity,
  playerGlassFallbackColor,
  SystemGlassModifier
} from '../components/SystemGlass';
import { CommentCache } from '../player/CommentCache';
import { decodeLiveChat, LiveChatMessage, readLiveChat } from '../player/LiveChat';
import { MessageRun } from '../player/MessageRuns';
import { webview } from '@kit.ArkWeb';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { common, Want } from '@kit.AbilityKit';
import { PiPWindow, window } from '@kit.ArkUI';
import { audio, AVVolumePanel } from '@kit.AudioKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { KeyCode } from '@kit.InputKit';
import { FRAGMENT_FIXTURE, FRAGMENT_SOURCE, FRAGMENT_VIDEO_ID, NativeControlPlayer,
  probeNativeTakeover } from '../player/NativeTakeoverProbe';
import { util } from '@kit.ArkTS';
import { VideoDownload } from '../player/VideoDownload';
import { PlaybackProgress } from '../player/PlaybackProgress';
import { HomeCard } from '../feed/HomeSnapshot';
import { AUTOPLAY_NEXT_KEY, DEFAULT_QUALITY, resolvePreferredPlaybackHeight, SettingChoice, STREAM_QUALITIES, SYNC_YT_HISTORY_KEY, youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';
import { LocalStreamSolver } from '../player/LocalStreamSolver';
import { isHardwareDecodeAllowed, MpvControlPlayer } from '../player/MpvControlPlayer';
import { NativeSabrSource, SABR_QUALITY_HEIGHT, SabrBootstrap, bestSabrHeight, hasSabrHdr, hasSabrQuality, sabrQualities } from '../player/sabr/NativeSabrSource';
import { SabrProtocolException } from '../player/sabr/upstream/extractor/sabr/SabrProtocolException';
import { HttpError } from '../player/sabr/upstream/network/HttpDownloader';
import { FragmentPlaylist } from '../player/FragmentPlaylist';
import { LiveHlsSource } from '../player/LiveHlsSource';
import { BackgroundPlayback } from '../player/BackgroundPlayback';
import { buildBridgeMediaProxyUrl, isBridgeActiveNow, isNativeApiMode, readBridgeConfigFromStorage } from '../player/BridgePreferences';
import {
  BridgeCaptionCatalog,
  BridgeCaptionCue,
  BridgeCaptionTrack,
  BridgeCaptionTranslationLang,
  BridgeLocale,
  BridgeStreamFormat,
  BridgeStreamManifest,
  parseBridgeLocale,
  PlaybackStatsReport,
  RemoteBridgeClient
} from '../player/RemoteBridgeClient';
import {
  buildEmojiPreservingTranslatePayload,
  hasTranslatableCommentText,
  normalizeCommentTranslateTarget,
  resolveCommentEmojiRuns,
  restoreTranslatedRuns
} from '../player/LocalApiHelpers';
import { ShortsPreloader } from '../player/ShortsPreloader';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';
import {
  computeShortsCommentsSidebarWidth,
  computeWatchCommentsSidebarWidth
} from '../player/DisplayLayoutPolicy';
import { WindowDisplayAdapter } from '../player/WindowDisplayAdapter';
import { EMBED_ORIGIN, parseVideoId } from '../player/YouTubeLink';
import {
  classifyVerticalGestureZone,
  computeBrightnessFromDrag,
  computeVolumeFromDrag,
  DEFAULT_BRIGHTNESS_START,
  VerticalGestureSide,
  volumePercent,
  youtubeBrowserUrlForVideo
} from '../player/PlayerGesturePolicy';
import { WatchParams } from '../catalog/Models';
import { ShortsCounts } from '../feed/ShortsFeed';
import { decodeWatchComments, decodeWatchDetails, readWatchComments, readWatchDetails, readWatchReplies, RelatedVideo,
  postWatchReply, requestWatchComments, toggleWatchAction, watchCommentAction, WatchCommentsPage, WatchDetails, WebComment }
  from '../player/WatchDetails';
import { PIP_FRAME_SCRIPT, PIP_ORIGINS } from '../player/PictureInPicture';
import { decodePlayer, playerPage, PlayerState, READ_PLAYER } from '../player/OfficialPlayer';

const TAG = 'VideoLink';
const BACKGROUND = '#000000';
const VIDEO_CONTROL_FALLBACK = '#A6141416';
const VIDEO_CONTROL_BORDER = '#29FFFFFF';
const TELEVISION = deviceInfo.deviceType === 'tv';
const IS_PC_DEVICE: boolean = ((deviceInfo.deviceType || '').toLowerCase() === '2in1' ||
  (deviceInfo.deviceType || '').toLowerCase() === 'pc');
const PC_WINDOW_CONTROLS_AVOID_RIGHT = 152;
const TV_FULLSCREEN_CONTROL = 'qtube-tv-fullscreen';
const TV_PLAYBACK_SURFACE = 'qtube-tv-playback-surface';

const INK = $r('app.color.page_text');
const SURFACE = '#FFFFFF';
const SECONDARY = $r('app.color.page_secondary');
const PALE = $r('app.color.page_raised');
const COMMENT_PAGE_SIZE = 20;
const COMMENT_LINE = $r('app.color.page_rule');
const DETAIL_GLASS_BORDER = $r('app.color.glass_outline');
const VIDEO_CONTROLS_TIMEOUT = 3500;
const DETAILS_STARTUP_TIMEOUT_MS = 1800;
const FRAGMENT_BRIDGE_FALLBACK_SIZE = 128 * 1024;
const PREFERRED_STREAM_HEAD_START_MS = 4500;
const FULLSCREEN_FIT = -1;
const PINCH_THRESHOLD = 0.035;
const DETAIL_SIDE_INSET = 17;
const RELATED_CARD_GAP = 10;
const CAPTION_SIZES: number[] = [-1, 0, 1, 2, 3];
const NATIVE_CAPTION_SIZE_VALUES: number[] = [0, 1, 2, 3];
const PINNED_TRANSLATE_LANG_CODES: string[] = [
  'zh-Hans', 'zh-Hant', 'en', 'ja', 'ko', 'es', 'fr', 'de', 'ru', 'pt'
];
const FALLBACK_TRANSLATE_LANGS: BridgeCaptionTranslationLang[] = [
  { langCode: 'zh-Hans', name: '中文（简体）' },
  { langCode: 'zh-Hant', name: '中文（繁體）' },
  { langCode: 'en', name: 'English' },
  { langCode: 'ja', name: '日本語' },
  { langCode: 'ko', name: '한국어' },
  { langCode: 'es', name: 'Español' },
  { langCode: 'fr', name: 'Français' },
  { langCode: 'de', name: 'Deutsch' },
  { langCode: 'ru', name: 'Русский' },
  { langCode: 'pt', name: 'Português' }
];
const NATIVE_PLAYBACK_RATES: number[] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];
let nextWatchOwnerSeq = 0;
let cachedFragmentProbeScript: string = '';
let cachedAudioOnlyRequestScript: string = '';

interface PendingOpenLink {
  id: string;
  start: number;
  autoplay: boolean;
  keepAudio: boolean;
}

interface CommentTranslationState {
  busy: boolean;
  showingTranslated: boolean;
  translatedText: string;
  translatedRuns?: MessageRun[];
  error: string;
  targetLang: string;
}

const MAX_COMMENT_TRANSLATION_CACHE = 300;

function nominalQualityHeight(height: number, aspect: number): number {
  if (height <= 0 || !Number.isFinite(height)) {
    return 0;
  }
  const ratio = aspect > 0 && Number.isFinite(aspect) ? aspect : (16 / 9);
  const nominal = ratio < 1
    ? Math.round(height * ratio)
    : Math.max(height, Math.round(height * ratio * 9 / 16));
  const tiers: number[] = [144, 240, 360, 480, 720, 1080, 1440, 2160];
  let nearest = tiers[0];
  let minDiff = Math.abs(nominal - nearest);
  for (let i = 1; i < tiers.length; i++) {
    const diff = Math.abs(nominal - tiers[i]);
    if (diff < minDiff) {
      minDiff = diff;
      nearest = tiers[i];
    }
  }
  return minDiff <= Math.max(24, nearest * 0.08) ? nearest : nominal;
}

export class WatchNavigation {
  back: () => boolean = () => false;
  switchInPip: (video: WatchParams, shortPosition: number) => boolean = () => false;
  stopPip: () => void = () => {};
  seekTo: (seconds: number) => void = () => {};
  owner: string = '';
  fullscreen: boolean = false;
  private keepScreenOnOwner: string = '';

  setKeepScreenOn(context: common.Context, owner: string, keepOn: boolean): void {
    if (keepOn) {
      this.keepScreenOnOwner = owner;
    } else if (this.keepScreenOnOwner !== owner) {
      return;
    } else {
      this.keepScreenOnOwner = '';
    }
    window.getLastWindow(context).then(mainWindow => {
      mainWindow.setWindowKeepScreenOn(keepOn).catch(() => {});
    }).catch(() => {});
  }

  applyWindowMode(context: common.Context, immersive: boolean,
    orientation?: window.Orientation, explicitFullscreen: boolean = false): void {
    AppStorage.setOrCreate('qtubeWatchFullscreen', explicitFullscreen);
    AppStorage.setOrCreate('qtubeWindowLayoutFullScreen', immersive);
    WindowDisplayAdapter.runWindowTransition(async () => {
      let mainWindow: window.Window | undefined = undefined;
      try {
        mainWindow = await window.getLastWindow(context);
      } catch (_) {
        hilog.warn(0x0, TAG, 'Fullscreen window lookup unavailable');
        return;
      }
      try {
        await mainWindow.setWindowLayoutFullScreen(immersive);
      } catch (_) {
        // Not all window modes allow toggling layout fullscreen.
      }
      try {
        await mainWindow.setWindowSystemBarEnable(immersive ? [] : ['status', 'navigation']);
      } catch (_) {
        // System bar visibility can be host-managed on TV/PC/projected displays.
      }
      if (!TELEVISION && deviceInfo.deviceType !== 'car' && orientation !== undefined) {
        let status = window.WindowStatusType.UNDEFINED;
        try {
          status = mainWindow.getWindowStatus();
        } catch (_) {
          status = window.WindowStatusType.UNDEFINED;
        }
        const multiWindow = status === window.WindowStatusType.FLOATING ||
          status === window.WindowStatusType.SPLIT_SCREEN;
        if (!multiWindow) {
          try {
            await mainWindow.setPreferredOrientation(orientation);
            WindowDisplayAdapter.syncAppliedOrientation(orientation);
          } catch (_) {
            hilog.warn(0x0, TAG, 'Fullscreen orientation transition unavailable');
          }
        }
      }
      if (!explicitFullscreen && !immersive) {
        WindowDisplayAdapter.scheduleRefresh(false);
      }
    });
  }
}

@Component
struct WatchActionButton {
  @Prop symbol: Resource;
  @Prop label: string = '';
  @Prop spoken: string = '';
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 5 }) {
        SymbolGlyph(this.symbol).fontSize(17).fontColor([$r('sys.color.ohos_id_color_text_primary')])
        if (this.label) {
          Text(this.label).fontSize(13).fontColor($r('sys.color.ohos_id_color_text_primary'))
        }
      }.padding({ left: 7, right: 7 })
    }.height(40).backgroundColor(Color.Transparent).accessibilityText(this.spoken).onClick(() => this.onPress())
  }
}

@Component
struct ShortAction {
  @Prop icon: Resource;
  @Prop label: string;
  @Prop spoken: string;
  onPress: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Column({ space: 4 }) {
        SymbolGlyph(this.icon).fontSize(25).fontColor([SURFACE])
        Text(this.label).fontSize(11).fontColor(SURFACE).maxLines(1)
          .textShadow({ radius: 5, color: BACKGROUND, offsetY: 1 })
      }
    }.width(52).height(58).backgroundColor(Color.Transparent)
      .hitTestBehavior(HitTestMode.Block).accessibilityText(this.spoken).onClick(() => this.onPress())
  }
}

function fragmentPlayerPage(): string {
  return `<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body,video{margin:0;width:100%;height:100%;display:block;background:#000}</style>
<video playsinline autoplay src="${FRAGMENT_SOURCE}"></video>
<script>
const video = document.querySelector('video');
window.videoLinkPlayer = {
  state() {
    return { ready: video.readyState >= 2, state: video.paused ? 2 : 1, seconds: video.currentTime,
      duration: video.duration || 0, error: video.error?.code || 0, rate: 1, rates: [1], captionSize: -9,
      videoCodec:'avc', pipReady:false, pipStatus:'', pipDetail:'', pipSequence:0 };
  },
  setPlaying(playing) { if (playing) video.play().catch(() => {}); else video.pause(); return true; },
  seek(seconds) { if (Number.isFinite(seconds)) video.currentTime = seconds; }
};
</script>`;
}

@Component
export struct WatchPage {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('qtubeBridgeActive') bridgeActive: boolean = false;
  @State private bridgeFallbackWeb: boolean = false;
  @State private apiFallbackWeb: boolean = false;
  @Prop initialVideo: WatchParams;
  @Prop shortsCounts: ShortsCounts | undefined = undefined;
  @Prop @Watch('shortsDesktopLayoutChanged') shortsDesktopLayout: boolean = false;
  @Prop @Watch('standbyChanged') standby: boolean = false;
  @Prop shortResume: number = 0;
  @Prop topInset: number = 0;
  @Prop navigationInset: number = 0;
  @Link @Watch('syncShortsWindow') minimized: boolean;
  @Link @Watch('syncShortsWindow') systemPip: boolean;
  @State @Watch('videoAspectChanged') videoAspect: number = 16 / 9;
  navigation: WatchNavigation = new WatchNavigation();
  onClose: () => void = () => {};
  onOpenRelated: (params: WatchParams, keepPip: boolean) => void = () => {};
  onNextShort: () => boolean = () => false;
  @Prop @Watch('syncPipControls') hasPreviousVideo: boolean = false;
  @Prop @Watch('syncPipControls') hasQueuedVideo: boolean = false;
  onPreviousVideo: () => void = () => {};
  onQueuedVideo: () => void = () => {};
  onShortDragStart: () => boolean = () => false;
  onShortDragMove: (offset: number) => void = () => {};
  onShortDragEnd: (offset: number, velocity: number) => void = () => {};
  onShortDragCancel: () => void = () => {};
  onMiniDragStart: (globalX: number, globalY: number) => void = () => {};
  onMiniDragMove: (globalX: number, globalY: number, offsetX: number, offsetY: number) => void = () => {};
  onMiniDragEnd: () => void = () => {};
  private followingShortDrag: boolean = false;
  private followingMiniDrag: boolean = false;
  private miniDragEndedAt: number = 0;
  private backgroundVideoOffAt: number = 0;
  private backgroundSabrTried: boolean = false;
  private backgroundSkipFailures: number = 0;
  private lastReportedShortId: string = '';
  private lastReportedShortPos: number = -1;
  onVideoAspect: (aspect: number) => void = () => {};
  onPlaybackReady: (id: string) => void = () => {};
  onShortProgress: (id: string, seconds: number, duration?: number, completed?: boolean, explicit?: boolean) => void = () => {};
  onOpenChannel: (path: string, title: string) => void = () => {};
  onOpenBrowser: (url: string, returnVideoId: string, retryOnReturn: boolean) => void = () => {};
  @StorageProp('qtubeBrowserSyncSeq') @Watch('onBrowserSyncChanged') browserSyncSeq: number = 0;
  @State title: string = 'YouTube';
  @StorageProp('qtubeInBackground') @Watch('backgroundChanged') inBackground: boolean = false;
  @StorageProp(GLASS_INTENSITY_KEY) @Watch('syncGlassMaterials') glassIntensity: string = DEFAULT_GLASS_INTENSITY;
  @StorageProp('videoLinkAccent') accent: string = '#16634F';
  @State playerError: string = '';
  @State embeddingBlocked: boolean = false;
  private embedDenied: boolean = false;
  @State private firstPartySource: boolean = false;
  @State private qualitySourceMounted: boolean = false;
  private qualitySourceController: webview.WebviewController = new webview.WebviewController();
  private alternateSourceAttached: boolean = false;
  private usingAlternateSource: boolean = false;
  @State playerReady: boolean = false;
  @State nativeVideoHeight: number = 0;
  @State nativeHdrOutput: boolean = false;
  @State supportedQualities: SettingChoice[] = [];
  @State requestedQuality: string = '';
  private previousQuality?: string;
  private initialQualityPending: boolean = false;
  private startupBootstrap?: SabrBootstrap;
  private preparingUpgrade?: NativeSabrSource;
  private qualityCandidate?: MpvControlPlayer;
  private finishQualityTransition?: () => void;
  private qualityAttempt: number = 0;
  private manualQualityAttempt: number = -1;
  private officialCaptureSequence: number = 0;
  private liveContinuityBase: number = 0;
  @State nativeVisible: boolean = false;
  @State @Watch('syncFullscreenChat') isLiveStream: boolean = false;
  @State liveDvrAvailable: boolean = false;
  @State liveEdge: number = 0;
  @State liveAtEdge: boolean = true;
  private liveManifest: string = '';
  private livePlayerScript: string = '';
  private liveScriptPrewarmed: boolean = false;
  private liveHlsSource?: LiveHlsSource;
  private liveDvrBase: number = 0;
  private liveHlsRelay?: FragmentPlaylist;
  private triedLiveManifest: boolean = false;
  @State isPlaying: boolean = false;
  @State isPaused: boolean = false;
  @State isWaitingToPlay: boolean = false;
  @State resuming: boolean = false;
  @State playbackTime: number = 0;
  @State duration: number = 0;
  @State dragging: boolean = false;
  @State seekPreview: number = 0;
  @State usingDirectPlayer: boolean = false;
  @State fullscreen: boolean = false;
  private fullscreenZoom: number = FULLSCREEN_FIT;
  private pinchStartZoom?: number;
  private pinchEndedAt: number = 0;
  @State videoControlsVisible: boolean = TELEVISION;
  @State availableHeight: number = 0;
  @State availableWidth: number = 0;
  private shortsWindowActive: boolean = false;
  private shortsImmersive?: boolean;
  private nativeCompleted: boolean = false;
  private keepScreenOnActive: boolean = false;
  @State officialControls: boolean = false;
  @State menu: string = '';
  @State rate: number = 1;
  @State rates: number[] = [1];
  @State captionSize: number = -9;
  @State captionsRequested: boolean = false;
  @State nativeCaptionSize: number = AppStorage.get<number>('qtubeNativeCaptionSize') ?? 1;
  @State captionTracks: BridgeCaptionTrack[] = [];
  @State captionTransLangs: BridgeCaptionTranslationLang[] = [];
  @State captionTracksVideoId: string = '';
  @State captionTracksLoaded: boolean = false;
  @State captionTracksLoading: boolean = false;
  @State captionCuesLoading: boolean = false;
  @State captionError: string = '';
  @State captionUpgradeNeeded: boolean = false;
  @State captionMenuView: string = 'tracks';
  @State activeCaptionVssId: string = '';
  @State activeCaptionTlang: string = '';
  @State activeCaptionLabel: string = '';
  @State activeCaptionText: string = '';
  private captionCues: BridgeCaptionCue[] = [];
  private captionRequestSeq: number = 0;
  private captionSyncTimer: number = -1;
  @State channel: string = '';
  @State channelAvatar: string = '';
  private channelPath: string = '';
  @State description: string = '';
  @State descriptionOpen: boolean = false;
  @State subscribed: boolean = false;
  @State disliked: boolean = false;
  @State @Watch('syncFullscreenChat') liveChat: boolean = false;
  @State liveChatOpen: boolean = false;
  @State liveMessages: LiveChatMessage[] = [];
  @State followLiveChat: boolean = true;
  private liveChatTimer: number = -1;
  private liveChatGeneration: number = 0;
  private liveChatScroller: Scroller = new Scroller();
  private fullscreenChatDismissed: boolean = false;
  private restoreInlineLiveChat: boolean = false;
  @State related: RelatedVideo[] = [];
  @State views: string = '';
  @State likes: string = '';
  @State liked: boolean = false;
  @State likeBusy: boolean = false;
  @State feedback: string = '';
  @State downloadMounted: boolean = false;
  @State downloadPercent: number = 0;
  private downloadController: webview.WebviewController = new webview.WebviewController();
  private videoDownload?: VideoDownload;
  @State comments: WebComment[] = [];
  @State commentsOpen: boolean = false;
  @State private wideWatchCommentsCollapsed: boolean = false;
  @State replyParent: WebComment | undefined = undefined;
  @State replies: WebComment[] = [];
  @State repliesHasMore: boolean = false;
  @State replyDraftTo: WebComment | undefined = undefined;
  @State replyDraft: string = '';
  @State commentDraft: string = '';
  @State commentFeedback: string = '';
  @State commentActionBusy: boolean = false;
  @State commentsBusy: boolean = false;
  @State commentsHasMore: boolean = false;
  @State commentsRetry: boolean = false;
  @State commentCount: string = '';
  @State commentNotice: string = '';
  @State private failedEmojiImages: Record<string, boolean> = {};
  @State private commentTranslations: Record<string, CommentTranslationState> = {};
  private static commentTranslationMemory: Map<string, CommentTranslationState> = new Map();
  @State private longPressSpeedActive: boolean = false;
  @State private longPressBadgeRate: number = 2;
  private longPressSavedRate: number = 1;
  private longPressEndedAt: number = 0;
  @State private horizontalSeekActive: boolean = false;
  @State private horizontalSeekStart: number = 0;
  @State private horizontalSeekLimit: number = 0;
  private horizontalSeekEndedAt: number = 0;
  private playbackSurfaceWidth: number = 0;
  private playbackSurfaceHeight: number = 0;
  private playbackSurfaceGlobalX: number = 0;
  private playbackSurfaceGlobalY: number = 0;
  private playbackTouchActive: boolean = false;
  private playbackTouchDownSig: string = '';
  private playbackTouchDownAt: number = 0;
  private playbackTouchDownWindowX: number = Number.NaN;
  private playbackTouchDownWindowY: number = Number.NaN;
  private controlSurfaceTouch: boolean = false;
  private controlSurfaceTouchDownSig: string = '';
  private controlSurfaceTouchDownAt: number = 0;
  @State private verticalHudKind: string = '';
  @State private verticalHudPercent: number = 0;
  @State private volumePanelMounted: boolean = false;
  @State private gestureVolumeLevel: number = 0;
  private verticalGestureActive: boolean = false;
  private verticalGestureSide: VerticalGestureSide = 'none';
  private verticalGestureEndedAt: number = 0;
  private verticalHudHideTimer: number = -1;
  private volumeInitTimer: number = -1;
  private gestureBrightnessStart: number = DEFAULT_BRIGHTNESS_START;
  private gestureBrightnessValue: number = -1;
  private cachedWindowBrightness: number = -1;
  private windowBrightnessModified: boolean = false;
  private gestureVolumeStart: number = 0;
  private gestureVolumeMin: number = 0;
  private gestureVolumeMax: number = 15;
  private mainWindowRef?: window.Window;
  private lastHandledBrowserSyncSeq: number = 0;
  private browserRetryPending: boolean = false;

  private static buildPlayerGlassModifier(rawIntensity: string): SystemGlassModifier {
    const intensity = normalizeGlassIntensity(rawIntensity);
    return new SystemGlassModifier(
      createPlayerGlassMaterial(intensity),
      playerGlassFallbackColor(intensity),
      VIDEO_CONTROL_BORDER
    );
  }

  @State private transportGlassModifier: SystemGlassModifier = WatchPage.buildPlayerGlassModifier(
    AppStorage.get<string>(GLASS_INTENSITY_KEY) ?? DEFAULT_GLASS_INTENSITY
  );
  @State private playGlassModifier: SystemGlassModifier = WatchPage.buildPlayerGlassModifier(
    AppStorage.get<string>(GLASS_INTENSITY_KEY) ?? DEFAULT_GLASS_INTENSITY
  );

  private syncGlassMaterials(): void {
    const next = WatchPage.buildPlayerGlassModifier(this.glassIntensity);
    this.transportGlassModifier = next;
    this.playGlassModifier = WatchPage.buildPlayerGlassModifier(this.glassIntensity);
  }
  private readonly watchOwnerId: string = 'watch-' + (++nextWatchOwnerSeq).toString();
  private readonly sourceWebOwner: string = this.watchOwnerId + ':source';
  private readonly detailsWebOwner: string = this.watchOwnerId + ':details';
  private readonly qualityWebOwner: string = this.watchOwnerId + ':quality';
  private readonly downloadWebOwner: string = this.watchOwnerId + ':download';
  private sourceAttached: boolean = false;
  private detailsAttached: boolean = false;
  private downloadAttached: boolean = false;
  private detailsFetching: boolean = false;
  private detailsFetchTimer: number = -1;
  private detailsActionsActive: number = 0;
  private sourceWebSleeping: boolean = false;
  private infoScroller: Scroller = new Scroller();
  private commentsScroller: Scroller = new Scroller();
  private repliesScroller: Scroller = new Scroller();
  private commentCache?: CommentCache;
  private detailsController: webview.WebviewController = new webview.WebviewController();
  private detailTimer: number = -1;
  private commentTimer: number = -1;
  private commentGeneration: number = 0;
  private detailGeneration: number = 0;
  @State private detailsMounted: boolean = false;
  @State private detailsWebRevision: number = 0;
  private detailsMountTimer: number = -1;
  private detailsReady: boolean = false;
  private detailsWebReady: boolean = false;
  private detailsLoadedId: string = '';
  private detailsSrcId: string = '';
  private detailsRenderRetries: number = 0;
  private videoAspectKnown: boolean = false;

  private params?: WatchParams;
  private surfaceAssetId: string = '';
  private origin: string = EMBED_ORIGIN;
  private controller: webview.WebviewController = new webview.WebviewController();
  @State private sourceWebRevision: number = 0;
  @State private qualitySourceRevision: number = 0;
  private pendingOpenLink?: PendingOpenLink;
  private sourceRenderRetries: number = 0;
  private standbyStopped: boolean = false;
  private restoringFromPip: boolean = false;
  private restoringFromPipTimer: number = -1;
  private fullScreenExit?: FullScreenExitHandler;
  private nativeFullscreen: boolean = false;
  private pendingSeekUntil: number = 0;
  private restartingAudioForSeek: boolean = false;
  private resumeUntil: number = 0;
  private webPauseUntil: number = 0;
  private generation: number = 0;
  private pollEpoch: number = 0;
  private pollInFlightEpoch: number = -1;
  private adElapsedMs: number = 0;
  private lastPollAt: number = 0;
  private timer: number = -1;
  private controlsTimer: number = -1;
  private playerTapTimer: number = -1;
  private pipBridgeReady: boolean = false;
  private progressStore?: PlaybackProgress;
  private checkpointAt: number = 0;
  private historyStartedAt: number = 0;
  private historyMetadata: string = '';
  private requestedStart: number = 0;
  private playerOpeningAt: number = 0;
  private playbackOpenAt: number = 0;
  private fragmentBridgeChunkSize: number = 512 * 1024;
  private requestedAutoplay: boolean = true;
  private preferAvc: boolean = AppStorage.get<string>('qtubeMseSource') !== 'audio';
  private triedNonAvcFallback: boolean = false;
  private videoCodec: string = '';
  private tvFormatSummary: string = '';
  private sabrSource?: NativeSabrSource;
  private sabrManifestUrl: string = '';
  private sabrHardware: boolean = false;
  private sabrHdrFallback: boolean = false;
  @State private embeddedPlaybackFallback: boolean = false;
  private sabrOptions: string[] = [];
  private sabrDropBaseline: number = 0;
  private sabrSampleStart: number = -1;
  private backgroundPlayback?: BackgroundPlayback;
  private nativeControl?: NativeControlPlayer | MpvControlPlayer;
  private nativeSurface: XComponentController = new XComponentController();
  private alternateSurface: XComponentController = new XComponentController();
  private alternateSurfaceId: string = '';
  @State private alternateSurfaceActive: boolean = false;
  private nativeProgressAt: number = 0;
  private nativeStartAt: number = 0;
  private lastNativeProgress: number = 0;
  private retriedNativePlayback: boolean = false;
  private hwdecFallbackForCurrentVideo: boolean = false;
  private triedLocalAfterBridgeMediaFail: boolean = false;
  private webRecoveryUntil: number = 0;
  private nativeSurfaceId: string = '';
  private bridgeManifest?: BridgeStreamManifest;
  private ytStatsVideoId: string = '';
  private ytStatsCpn: string = '';
  private ytStatsPlaybackSent: boolean = false;
  private ytStatsSegmentStart: number = 0;
  private ytStatsLastReportAt: number = 0;
  private ytStatsFinalSent: boolean = false;
  private activeBridgeVideoUrl: string = '';
  private activeBridgeAudioUrl: string = '';
  private bridgeInitialStartedGen: number = -1;
  private bridgeChannelId: string = '';
  private bridgeCommentsContinuation: string = '';
  private commentsLoadedId: string = '';
  private bridgeRepliesContinuation: string = '';
  private bridgeCanComment: boolean = false;
  private bridgeSignedIn: boolean = false;
  private nativeSurfaceWidth: number = 0;
  private nativeSurfaceHeight: number = 0;
  private nativePip?: PiPWindow.PiPController;
  private openingNativePip: boolean = false;
  private pipControls: string = '';
  private pendingFragments?: Uint8Array;
  private readingFragmentsGen: number = -1;
  private usingFragments: boolean = false;
  private relay?: FragmentPlaylist;
  private relayUrl: string = '';
  private liveHlsUrl: string = '';
  private foregroundRestoreTarget?: MpvControlPlayer;
  private relayTimelineBase: number = 0;
  private relaySuppressed: boolean = false;
  private backgroundHandoffRequested: boolean = false;
  private foregroundHandoffAt: number = 0;
  private playbackStarted: boolean = false;
  private nextStarted: boolean = false;
  private pipSequence: number = 0;
  private artworkUrl: string = '';
  private mediaArtwork?: image.PixelMap;

  private shouldUseBridgeMedia(): boolean {
    // Always use native API resolution (qCloud proxy when enabled & proxyMedia=true,
    // hybrid VPS metadata + LocalStreamSolver when proxyMedia=false, or LocalStreamSolver standalone).
    return !this.params?.localPath && isNativeApiMode();
  }

  private effectiveTopOverlayY(baseFullscreenY: number, baseNormalY: number): number {
    if (IS_PC_DEVICE) {
      return baseNormalY;
    }
    if (this.topInset > 0) {
      return this.topInset + 6;
    }
    return this.fullscreen ? baseFullscreenY : baseNormalY;
  }

  private wrapBridgeImage(url: string): string {
    if (!url || !isBridgeActiveNow()) {
      return url;
    }
    const cfg = readBridgeConfigFromStorage();
    return buildBridgeMediaProxyUrl(url, cfg.serverUrl, cfg.token, cfg.proxyMedia);
  }

  aboutToAppear(): void {
    this.lastHandledBrowserSyncSeq = AppStorage.get<number>('qtubeBrowserSyncSeq') ?? 0;
    const hostContext = this.getUIContext().getHostContext();
    if (hostContext) {
      window.getLastWindow(hostContext).then(win => {
        this.mainWindowRef = win;
        try {
          const b = win.getWindowProperties().brightness;
          if (Number.isFinite(b) && b >= 0 && b <= 1) {
            this.cachedWindowBrightness = b;
          }
        } catch (_) {}
      }).catch(() => {});
    }
    this.surfaceAssetId = this.initialVideo.id;
    if (this.initialVideo.shorts) {
      this.videoAspect = 9 / 16;
    }
    this.params = this.initialVideo;
    const selected = AppStorage.get<string>('qtubeMseVideo');
    if (selected) {
      this.params = { id: selected, title: '', kids: false };
      AppStorage.set<string>('qtubeMseVideo', '');
    }
    const fragmentMode = AppStorage.get<string>('qtubeMseSource');
    this.title = fragmentMode === 'youtube' ? 'Big Buck Bunny · © Blender Foundation · CC BY 3.0' :
      this.params?.title || '';
    if (!this.standby) {
      this.activatePlaybackContext();
    }
    if (this.params?.kids) {
      this.origin = 'https://www.youtube-nocookie.com';
    }
    if (this.shouldUseBridgeMedia() && !(this.inBackground && this.standby)) {
      this.bridgeFallbackWeb = false;
      this.apiFallbackWeb = false;
      this.bridgeInitialStartedGen = this.generation;
      this.openInitialVideo();
    }
  }

  private activatePlaybackContext(): void {
    // Do NOT auto-mount detailsController for Shorts (prevents a 2nd heavy YouTube watch WebView
    // per swipe); Shorts mounts details lazily on Comments/Like/Subscribe tap.
    if (this.params?.id && !this.params.localPath && !this.initialVideo.shorts && !this.detailsMounted && !this.inBackground) {
      if (isNativeApiMode() && !this.apiFallbackWeb) {
        const gen = this.generation;
        const vid = this.params.id;
        this.detailsFetching = true;
        this.loadDetailsViaBridge(gen, vid).then((ok: boolean) => {
          if (!ok && gen === this.generation && this.params?.id === vid && !this.detailsMounted && !this.inBackground) {
            this.apiFallbackWeb = true;
            this.mountDetails();
          }
        });
      } else {
        clearTimeout(this.detailsMountTimer);
        this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
      }
    }
    this.navigation.owner = this.watchOwnerId;
    this.navigation.back = () => this.handleBack();
    this.navigation.switchInPip = (video, position) => this.switchPipVideo(video, position);
    this.navigation.stopPip = () => this.stopSystemPip();
    this.navigation.seekTo = (seconds: number) => this.seekPlayback(seconds);
    WindowDisplayAdapter.setContinuePositionReader(this.watchOwnerId, () => {
      if (this.standby || this.params?.localPath || (!this.playbackStarted && this.playbackTime <= 0)) {
        return Number.NaN;
      }
      return this.nativeVisible ? (this.nativeControl?.currentTime() ?? this.playbackTime) : this.playbackTime;
    });
    if (this.initialVideo.shorts) {
      this.shortsWindowActive = true;
      this.syncShortsWindow();
      this.ensureDockedShortsCommentsLoaded();
    } else if (this.navigation.fullscreen) {
      this.nativeFullscreen = true;
      this.setFullscreen(true);
    } else {
      this.ensureDockedShortsCommentsLoaded();
    }
    this.onVideoAspect(this.videoAspect);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context && this.params?.id && !this.backgroundPlayback) {
      this.progressStore = new PlaybackProgress(context);
      if (!this.params.localPath) {
        this.commentCache = new CommentCache(context);
        this.readCommentPreview(this.params.id);
      } else {
        this.channel = this.params.localChannel || '';
      }
      this.backgroundPlayback = new BackgroundPlayback(context, this.params.id, playing => {
        if (playing && this.nativeCompleted) {
          this.replayNativePlayback();
          return;
        }
        if (this.nativeControl?.isActive()) {
          this.setNativePlaying(playing);
          return;
        }
        if (this.usesNativePlayback()) {
          this.requestedAutoplay = playing;
          if (!playing) {
            this.isPaused = true;
            this.isPlaying = false;
            this.backgroundPlayback?.update(false, this.title);
            this.syncKeepScreenOn();
          }
          return;
        }
        if (playing) {
          this.webPauseUntil = 0;
          this.resuming = true;
          this.resumeUntil = Date.now() + 2200;
          this.isPaused = false;
          this.syncSourceWebPower();
          this.controlPlayer('window.videoLinkPlayer?.setPlaying(true)');
          if (this.timer < 0 && !this.usingDirectPlayer && !this.playerError) {
            this.pollPlayer(this.generation, 0, this.requestedStart, true, ++this.pollEpoch);
          }
        } else {
          this.webPauseUntil = Date.now() + 1500;
          this.isPaused = true;
          this.isPlaying = false;
          this.resuming = false;
          this.controlPlayer('window.videoLinkPlayer?.setPlaying(false)');
          this.backgroundPlayback?.update(false, this.title);
          this.syncSourceWebPower();
          this.syncKeepScreenOn();
          if (this.inBackground && !this.systemPip && this.playerReady) {
            this.pausePlayerPolling();
          } else if (!this.usingDirectPlayer && !this.playerError) {
            const generation = this.generation;
            const epoch = ++this.pollEpoch;
            this.scheduleTimer(() => this.pollPlayer(generation, 0, this.requestedStart, false, epoch), 300);
          }
        }
      }, seconds => this.seekPlayback(seconds),
      () => this.openNextVideo(),
      () => {
        if (this.hasPreviousVideo) {
          this.onPreviousVideo();
        }
      });
      this.backgroundPlayback.claimHandoff();
    }
  }

  private flipSurfaceIfSafe(): void {
    if (!this.systemPip && !this.openingNativePip && this.alternateSurfaceId && this.nativeSurfaceId) {
      this.alternateSurfaceActive = !this.alternateSurfaceActive;
    }
  }

  private replayNativePlayback(): void {
    this.nativeCompleted = false;
    this.nextStarted = false;
    if (this.params?.localPath) {
      this.openLocalVideo(0, true);
      return;
    }
    if (this.bridgeManifest && this.activeBridgeVideoUrl) {
      this.cancelQualityStage();
      this.requestedStart = 0;
      this.requestedAutoplay = true;
      this.relayTimelineBase = 0;
      this.playbackTime = 0;
      this.isPaused = false;
      if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() && this.nativeControl.seek(0)) {
        this.setNativePlaying(true);
        this.ensurePlaybackPolling();
        return;
      }
      const previous = this.nativeControl;
      this.nativeControl = undefined;
      this.nativeVisible = false;
      previous?.release();
      this.flipSurfaceIfSafe();
      this.usingFragments = this.startSurfacePlayback(this.generation, this.activeBridgeVideoUrl, false, false, undefined, this.activeBridgeAudioUrl);
      if (this.usingFragments) {
        this.ensurePlaybackPolling();
        return;
      }
    }
    if (this.sabrSource && this.sabrManifestUrl) {
      this.cancelQualityStage();
      const previous = this.nativeControl;
      this.nativeControl = undefined;
      this.nativeVisible = false;
      previous?.release();
      this.flipSurfaceIfSafe();
      this.sabrSource.updatePosition(0);
      this.requestedStart = 0;
      this.requestedAutoplay = true;
      this.playbackTime = 0;
      this.isPaused = false;
      this.usingFragments = this.startSurfacePlayback(this.generation, this.sabrManifestUrl, true, this.sabrHardware);
      if (this.usingFragments) {
        this.ensurePlaybackPolling();
        return;
      }
    }
    if (!this.sabrSource && !this.liveHlsRelay && this.relay?.containsTime(0) === true) {
      const resume = this.relay.resumeManifestAt(0);
      if (resume) {
        this.cancelQualityStage();
        const previous = this.nativeControl;
        this.nativeControl = undefined;
        this.nativeVisible = false;
        previous?.release();
        this.flipSurfaceIfSafe();
        this.requestedStart = 0;
        this.requestedAutoplay = true;
        this.relayTimelineBase = resume.base;
        this.playbackTime = 0;
        this.isPaused = false;
        this.usingFragments = this.startSurfacePlayback(this.generation, resume.url, false, false);
        if (this.usingFragments) {
          this.ensurePlaybackPolling();
          return;
        }
      }
    }
    if (this.params?.id) {
      this.openLink(this.params.id, 0, true);
    }
  }

  private syncKeepScreenOn(): void {
    const keepOn = !this.inBackground && !this.standby && !this.systemPip && this.isPlaying;
    if (keepOn === this.keepScreenOnActive) {
      return;
    }
    this.keepScreenOnActive = keepOn;
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    this.navigation.setKeepScreenOn(context, this.watchOwnerId, keepOn);
  }

  private releaseMediaArtwork(): void {
    const old = this.mediaArtwork;
    this.mediaArtwork = undefined;
    BackgroundPlayback.releaseArtworkDeferred(old);
  }

  private stopSystemPip(): void {
    const pip = this.nativePip;
    this.nativePip = undefined;
    if (pip) {
      pip.off('controlEvent');
      pip.off('stateChange');
      pip.stopPiP().catch(() => {});
      this.systemPip = false;
      this.syncNativeVideoOutput();
      this.syncKeepScreenOn();
    } else if (this.navigation.owner === this.watchOwnerId && this.systemPip) {
      this.systemPip = false;
      this.syncNativeVideoOutput();
      this.syncKeepScreenOn();
    }
  }

  private reportShortProgress(id: string | undefined, seconds: number, completed: boolean = false,
    explicit: boolean = false): void {
    if (!this.initialVideo.shorts || !id || !Number.isFinite(seconds) || seconds < 0) {
      return;
    }
    if (!completed && !explicit && seconds < 0.35) {
      return;
    }
    const rounded = completed ? 0 : Math.round(seconds * 100) / 100;
    if (!completed && !explicit && id === this.lastReportedShortId &&
      Math.abs(rounded - this.lastReportedShortPos) < 0.4) {
      return;
    }
    this.lastReportedShortId = id;
    this.lastReportedShortPos = rounded;
    this.onShortProgress(id, rounded, this.duration, completed, explicit);
  }

  private standbyChanged(): void {
    this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    this.resetVerticalGestureState(true);
    this.hideShortControls();
    if (this.standby) {
      const native = this.nativeControl;
      const pip = this.nativePip;
      this.nativePip = undefined;
      if (pip || this.navigation.owner === this.watchOwnerId) {
        this.systemPip = false;
      }
      if (pip) {
        pip.off('controlEvent');
        pip.off('stateChange');
        pip.stopPiP().catch(() => {});
      }
      WindowDisplayAdapter.setContinuePositionReader(this.watchOwnerId, undefined);
      clearTimeout(this.detailsMountTimer);
      this.detailsMountTimer = -1;
      clearTimeout(this.detailsFetchTimer);
      this.detailsFetchTimer = -1;
      this.stopLiveChat();
      this.stopCaptionSyncTimer();
      this.stopDetails();
      this.stopComments();
      this.cancelQualityStage();
      this.shortsWindowActive = false;
      this.shortsImmersive = undefined;
      this.detailsMounted = false;
      this.detailsAttached = false;
      this.detailsReady = false;
      this.detailsWebReady = false;
      this.detailsLoadedId = '';
      this.artworkUrl = '';
      this.releaseMediaArtwork();
      if (this.nativeVisible && native?.isActive()) {
        if (this.playbackStarted) {
          const completed = this.nativeCompleted || (native instanceof MpvControlPlayer && native.isCompleted());
          this.reportShortProgress(this.params?.id ?? this.initialVideo.id, completed ? 0 : native.currentTime(),
            completed, completed);
        }
        native.setPlayingFromSession(false);
        if (native instanceof MpvControlPlayer) {
          native.setBackgroundPlayback(undefined);
        }
        this.pausePlayerPolling();
      } else {
        this.standbyStopped = true;
        this.stopPlayerPolling();
        this.closeRelay();
      }
      this.backgroundPlayback?.close();
      this.backgroundPlayback = undefined;
      this.syncSourceWebPower(true);
      this.syncDetailsWebPower(true);
      this.syncKeepScreenOn();
      return;
    }
    const wasStopped = this.standbyStopped;
    this.standbyStopped = false;
    this.nextStarted = false;
    this.activatePlaybackContext();
    if (this.captionCues.length > 0 && !this.inBackground && !this.minimized) {
      this.updateActiveCaptionAtCurrentTime();
      this.ensureCaptionSyncTimer();
    }
    if (this.detailsMounted && !this.detailsReady && !this.params?.localPath && !this.inBackground &&
      (!this.initialVideo.shorts || this.isCommentsVisible() || this.liveChatOpen)) {
      this.detailsFetching = true;
      this.wakeDetailsWeb();
    }
    const native = this.nativeControl;
    if (native instanceof MpvControlPlayer && native.isActive()) {
      if (this.nativeCompleted || native.isCompleted()) {
        this.replayNativePlayback();
        return;
      }
      if (this.initialVideo.shorts && !this.playbackStarted && this.shortResume >= 0.5 &&
        Math.abs(native.currentTime() - this.shortResume) > 0.75) {
        native.seek(this.shortResume);
        this.requestedStart = this.shortResume;
        this.playbackTime = this.shortResume;
      }
      const now = Date.now();
      this.nativeProgressAt = now;
      this.nativeStartAt = now;
      this.lastNativeProgress = native.currentTime();
      native.setBackgroundPlayback(this.backgroundPlayback);
      this.setNativePlaying(true);
      this.publishMediaPresentation();
      if (this.nativeVisible) {
        this.playbackStarted = true;
        this.onPlaybackReady(this.params?.id ?? this.initialVideo.id);
        hilog.info(0, 'QtubeShorts', 'Promoted buffered media');
      }
    } else if (this.playerError) {
      this.retryCurrentVideo();
    } else if (wasStopped || (this.bridgeInitialStartedGen !== this.generation &&
      !this.sabrSource && !this.liveHlsRelay && !this.relay && !this.bridgeManifest)) {
      if (this.sourceAttached || this.params?.localPath || (this.shouldUseBridgeMedia() && !this.bridgeFallbackWeb)) {
        this.bridgeInitialStartedGen = this.generation;
        this.openInitialVideo();
      } else {
        this.controller = new webview.WebviewController();
        this.sourceWebRevision++;
      }
    }
    this.syncKeepScreenOn();
  }

  private videoAspectChanged(): void {
    if (!this.standby) {
      this.onVideoAspect(this.videoAspect);
      this.syncShortsWindow();
      if (this.nativePip && this.systemPip) {
        try {
          this.nativePip.updateContentSize(Math.max(1, Math.round(720 * this.videoAspect)), 720);
        } catch (_) {
          // The system window may be stopping.
        }
      }
    }
  }

  private armDetailsFetchTimeout(): void {
    clearTimeout(this.detailsFetchTimer);
    this.detailsFetchTimer = setTimeout(() => {
      this.detailsFetchTimer = -1;
      if (this.detailsFetching && !this.detailsWebReady) {
        this.detailsFetching = false;
        this.syncDetailsWebPower();
      }
    }, 12000);
  }

  private mountDetails(allowInPip: boolean = false): void {
    clearTimeout(this.detailsMountTimer);
    this.detailsMountTimer = -1;
    if (this.detailsMounted || !this.params?.id || this.params.localPath || this.standby ||
      (this.inBackground && !(allowInPip && this.systemPip))) {
      return;
    }
    this.detailsController = new webview.WebviewController();
    this.detailsAttached = false;
    this.detailsReady = false;
    this.detailsWebReady = false;
    this.detailsSrcId = this.params.id;
    this.detailsFetching = true;
    this.armDetailsFetchTimeout();
    WebPowerCoordinator.acquire(this.detailsWebOwner);
    this.detailsWebRevision++;
    this.detailsMounted = true;
  }

  private needsDetailsWeb(): boolean {
    return (!this.inBackground || this.systemPip) && !this.standby && this.detailsMounted &&
      (this.detailsFetching || this.commentsBusy || (!this.inBackground && this.liveChatOpen) ||
        this.detailsActionsActive > 0);
  }

  private wakeDetailsWeb(): void {
    if ((this.inBackground && !this.systemPip) || this.standby) {
      return;
    }
    if (this.detailsAttached) {
      WebPowerCoordinator.wakeController(this.detailsController, this.detailsWebOwner);
    } else {
      WebPowerCoordinator.acquire(this.detailsWebOwner);
    }
  }

  private syncDetailsWebPower(immediate: boolean = false): void {
    if (this.needsDetailsWeb()) {
      this.wakeDetailsWeb();
      return;
    }
    if (this.detailsAttached) {
      WebPowerCoordinator.sleepController(this.detailsController, this.detailsWebOwner, true, immediate);
    } else {
      WebPowerCoordinator.release(this.detailsWebOwner, immediate);
    }
  }

  private needsSourceWeb(): boolean {
    if (this.params?.localPath || this.playerError || this.embeddingBlocked) {
      return false;
    }
    if ((this.shouldUseBridgeMedia() && !this.bridgeFallbackWeb) || this.bridgeManifest !== undefined) {
      return false;
    }
    if (!this.usesNativePlayback()) {
      return !this.inBackground || !this.playerReady || this.isPlaying || this.resuming;
    }
    if (this.standby && (this.nativeVisible || this.standbyStopped)) {
      return false;
    }
    if (this.nativeVisible && this.nativeControl?.isActive()) {
      if (!(this.usingAlternateSource ? this.alternateSourceAttached : this.sourceAttached)) {
        return false;
      }
      if (this.liveHlsRelay !== undefined || this.sabrSource !== undefined) {
        return false;
      }
      if (!this.nativeControl.shouldPlay()) {
        return false;
      }
      if (this.relay?.isFinished() === true) {
        return false;
      }
      return true;
    }
    return true;
  }

  private syncSourceWebPower(immediate: boolean = false): void {
    const source = this.playbackSourceController();
    const attached = this.usingAlternateSource ? this.alternateSourceAttached : this.sourceAttached;
    if (this.needsSourceWeb()) {
      this.sourceWebSleeping = false;
      if (attached) {
        WebPowerCoordinator.wakeController(source, this.sourceWebOwner);
      } else {
        WebPowerCoordinator.acquire(this.sourceWebOwner);
      }
      return;
    }
    const nativeReady = this.nativeVisible && this.nativeControl?.isActive() === true;
    const stopMedia = Boolean((nativeReady && (this.liveHlsRelay || this.sabrSource)) || this.relay?.isFinished() ||
      this.playerError || this.embeddingBlocked);
    if (!this.sourceWebSleeping || stopMedia) {
      this.sourceWebSleeping = true;
      if (attached) {
        WebPowerCoordinator.sleepController(source, this.sourceWebOwner, stopMedia, immediate || this.inBackground);
      } else {
        WebPowerCoordinator.release(this.sourceWebOwner, immediate || this.inBackground);
      }
    }
  }

  private scheduleTimer(fn: () => void, delayMs: number): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
    }
    this.timer = setTimeout(fn, delayMs);
  }

  private pausePlayerPolling(): void {
    this.pollEpoch++;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private ensurePlaybackPolling(): void {
    if (this.timer >= 0 || this.pollInFlightEpoch === this.pollEpoch ||
      !this.nativeControl?.isActive() || this.nativeCompleted) {
      return;
    }
    const epoch = ++this.pollEpoch;
    if (this.params?.localPath) {
      this.pollLocalVideo(this.generation, epoch);
    } else {
      this.pollPlayer(this.generation, 0, this.requestedStart, this.requestedAutoplay, epoch);
    }
  }

  private setNativePlaying(playing: boolean): void {
    if (playing && this.nativeCompleted) {
      this.replayNativePlayback();
      return;
    }
    const native = this.nativeControl;
    if (!native?.isActive()) {
      return;
    }
    this.requestedAutoplay = playing;
    this.isPaused = !playing;
    if (playing) {
      const now = Date.now();
      this.nativeProgressAt = now;
      this.nativeStartAt = now;
      this.lastNativeProgress = native.currentTime();
    } else {
      this.isPlaying = false;
      this.saveCheckpoint(true);
      this.reportYtPlaybackProgress('paused', false);
      if (this.initialVideo.shorts && !this.standby && this.nativeVisible && this.playbackStarted) {
        this.reportShortProgress(this.params?.id ?? this.initialVideo.id, native.currentTime());
      }
    }
    native.setPlayingFromSession(playing);
    this.syncSourceWebPower();
    this.syncPipControls();
    this.syncKeepScreenOn();
    if (playing) {
      this.ensurePlaybackPolling();
      if (!this.inBackground && this.videoControlsVisible && !this.initialVideo.shorts) {
        this.showVideoControls();
      }
    } else {
      this.endLongPressSpeed();
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
      if (this.nativeVisible) {
        this.pausePlayerPolling();
      }
    }
  }

  aboutToDisappear(): void {
    this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    this.resetVerticalGestureState(true);
    this.mainWindowRef = undefined;
    WindowDisplayAdapter.setContinuePositionReader(this.watchOwnerId, undefined);
    if (this.keepScreenOnActive) {
      this.keepScreenOnActive = false;
      const context = this.getUIContext().getHostContext();
      if (context) {
        this.navigation.setKeepScreenOn(context, this.watchOwnerId, false);
      }
    }
    clearTimeout(this.detailsMountTimer);
    this.detailsMountTimer = -1;
    clearTimeout(this.detailsFetchTimer);
    this.detailsFetchTimer = -1;
    clearTimeout(this.restoringFromPipTimer);
    this.restoringFromPipTimer = -1;
    this.restoringFromPip = false;
    this.stopLiveChat();
    this.resetNativeCaptions(true);
    this.videoDownload?.cancel();
    if (this.initialVideo.shorts && this.nativeVisible && this.playbackStarted && this.nativeControl?.isActive()) {
      const completed = this.nativeCompleted || (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isCompleted());
      this.reportShortProgress(this.params?.id ?? this.initialVideo.id,
        completed ? 0 : this.nativeControl.currentTime(), completed, completed);
    }
    this.saveCheckpoint(true);
    this.reportYtPlaybackProgress('paused', true);
    this.stopPlayerPolling();
    this.backgroundPlayback?.close();
    this.artworkUrl = '';
    this.releaseMediaArtwork();
    this.pendingFragments = undefined;
    this.closeRelay();
    this.stopDetails();
    this.stopComments();
    clearTimeout(this.controlsTimer);
    this.controlsTimer = -1;
    clearTimeout(this.playerTapTimer);
    this.playerTapTimer = -1;
    if (this.sourceAttached) {
      WebPowerCoordinator.disposeController(this.controller, this.sourceWebOwner);
    } else {
      WebPowerCoordinator.release(this.sourceWebOwner);
    }
    this.sourceAttached = false;
    if (this.alternateSourceAttached) {
      WebPowerCoordinator.disposeController(this.qualitySourceController, this.qualityWebOwner);
    } else {
      WebPowerCoordinator.release(this.qualityWebOwner);
    }
    this.alternateSourceAttached = false;
    if (this.detailsAttached) {
      WebPowerCoordinator.disposeController(this.detailsController, this.detailsWebOwner);
    } else {
      WebPowerCoordinator.release(this.detailsWebOwner);
    }
    this.detailsAttached = false;
    if (this.downloadAttached) {
      WebPowerCoordinator.disposeController(this.downloadController, this.downloadWebOwner);
    } else {
      WebPowerCoordinator.release(this.downloadWebOwner);
    }
    this.downloadAttached = false;
  }

  private publishMediaPresentation(): void {
    // Only publish decoded local PixelMap artwork; never hand a raw HTTPS URL string to AVSession.
    const artwork = this.mediaArtwork;
    this.backgroundPlayback?.setPresentation(this.title, this.channel, artwork);
    this.nativeControl?.setPresentation(this.title, this.channel, artwork);
  }

  private updateMediaArtwork(): void {
    const url = this.channelAvatar;
    if ((/^https:\/\/(?:yt[1-4]\.(?:ggpht\.com|googleusercontent\.com)|lh3\.googleusercontent\.com)\//i.test(url) ||
      url.includes('/api/v1/media/proxy?')) &&
      url !== this.artworkUrl) {
      this.artworkUrl = url;
      const previous = this.mediaArtwork;
      this.mediaArtwork = undefined;
      this.publishMediaPresentation();
      BackgroundPlayback.releaseArtworkDeferred(previous);
      this.loadMediaArtwork(url);
      return;
    }
    this.publishMediaPresentation();
  }

  private async loadMediaArtwork(url: string): Promise<void> {
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 3500, readTimeout: 3500
      });
      const bytes = response.result;
      if (response.responseCode !== 200 || !(bytes instanceof ArrayBuffer) || bytes.byteLength > 1024 * 1024 ||
        url !== this.artworkUrl) {
        return;
      }
      const source = image.createImageSource(bytes);
      try {
        const artwork = await source.createPixelMap({ desiredSize: { width: 128, height: 128 } });
        if (this.artworkUrl === url) {
          const previous = this.mediaArtwork;
          this.mediaArtwork = artwork;
          this.publishMediaPresentation();
          BackgroundPlayback.releaseArtworkDeferred(previous);
        } else {
          await artwork.release();
        }
      } finally {
        await source.release();
      }
    } catch (_) {
      // Metadata title/channel remains published without thumbnail artwork.
    } finally {
      request.destroy();
    }
  }

  private stopDetails(): void {
    this.detailGeneration++;
    this.detailsFetching = false;
    clearTimeout(this.detailsFetchTimer);
    this.detailsFetchTimer = -1;
    if (this.detailTimer >= 0) {
      clearTimeout(this.detailTimer);
      this.detailTimer = -1;
    }
    this.syncDetailsWebPower();
  }

  private beginDetails(): void {
    this.stopDetails();
    if ((this.inBackground && !this.systemPip) || this.standby) {
      return;
    }
    this.detailsFetching = true;
    this.wakeDetailsWeb();
    this.loadDetails(this.detailGeneration, 0);
  }

  private async loadDetails(generation: number, attempt: number): Promise<void> {
    if (generation !== this.detailGeneration || !this.params?.id || !this.detailsWebReady ||
      (this.inBackground && !this.systemPip)) {
      if (generation === this.detailGeneration) {
        this.detailsFetching = false;
        this.syncDetailsWebPower();
      }
      return;
    }
    const id = this.params.id;
    try {
      if (!this.inBackground && this.comments.length === 0 && !this.commentNotice && attempt % 3 === 0) {
        await WebPowerCoordinator.runJs(this.detailsController, requestWatchComments(id));
      }
      const details = decodeWatchDetails(await WebPowerCoordinator.runJs(this.detailsController, readWatchDetails(id)));
      if (generation !== this.detailGeneration) {
        return;
      }
      if (details) {
        this.showDetails(details);
      }
    } catch (_) {
      // The page can still be loading the metadata and comment elements.
    }
    if (generation !== this.detailGeneration) {
      return;
    }
    const wantsComments = !this.inBackground && (!this.commentCount || this.comments.length === 0) && !this.commentNotice;
    const needMore = this.inBackground
      ? (this.systemPip && attempt < 8 && (!this.title || !this.related.length))
      : (attempt < 16 && (!this.title || !this.channel || !this.channelAvatar || !this.likes || !this.videoAspectKnown || wantsComments));
    if (needMore) {
      this.detailTimer = setTimeout(() => this.loadDetails(generation, attempt + 1), 650);
    } else {
      this.detailsFetching = false;
      this.syncDetailsWebPower();
    }
  }

  private showDetails(details: WatchDetails): void {
    this.title = details.title || this.title;
    this.channel = details.channel;
    if (details.channelPath && isNativeBrowsePath(details.channelPath)) {
      this.channelPath = details.channelPath;
    }
    if (details.channelAvatar) {
      this.channelAvatar = details.channelAvatar;
    }
    this.updateMediaArtwork();
    if (details.description) {
      this.description = details.description;
    }
    this.subscribed = details.subscribed;
    this.disliked = details.disliked;
    this.liveChat = details.liveChat;
    this.related = details.related;
    this.syncPipControls();
    this.views = details.views;
    if (details.videoAspect > 0 && Number.isFinite(details.videoAspect)) {
      this.videoAspectKnown = true;
      this.videoAspect = details.videoAspect;
    }
    this.likes = details.likes || this.likes;
    this.liked = details.liked;
    this.commentCount = details.commentCount || this.commentCount;
    this.commentNotice = details.commentNotice;
    if (!this.commentsOpen && this.comments.length < details.comments.length) {
      this.comments = details.comments;
    }
    this.syncContinueState();
  }

  private openLiveChat(): void {
    this.mountDetails();
    this.closeComments();
    this.liveChatOpen = true;
    this.followLiveChat = true;
    this.wakeDetailsWeb();
    this.pollLiveChat(++this.liveChatGeneration);
    this.scrollToLiveEdge();
  }

  private closeLiveChat(): void {
    if (this.fullscreen) {
      this.fullscreenChatDismissed = true;
    }
    this.liveChatOpen = false;
    this.stopLiveChat();
    this.syncDetailsWebPower();
  }

  private syncFullscreenChat(): void {
    if (this.fullscreen && !this.fullscreenChatDismissed && !this.liveChatOpen && (this.liveChat || this.isLiveStream)) {
      this.openLiveChat();
    }
  }

  private fullscreenChatWidth(): number {
    // Leave room for the next-video button and its touch target.
    return Math.min(330, this.availableWidth * 0.30, Math.max(130, this.availableWidth / 2 - 166));
  }

  private stopLiveChat(): void {
    this.liveChatGeneration++;
    clearTimeout(this.liveChatTimer);
  }

  private async pollLiveChat(generation: number): Promise<void> {
    const id = this.params?.id;
    if (!id || !this.liveChatOpen || this.inBackground || generation !== this.liveChatGeneration) {
      return;
    }
    try {
      const messages = decodeLiveChat(await WebPowerCoordinator.runJs(this.detailsController, readLiveChat(id)));
      if (generation !== this.liveChatGeneration) {
        return;
      }
      const known = new Set(this.liveMessages.map(message => message.id));
      const added = messages.filter(message => {
        if (known.has(message.id)) {
          return false;
        }
        known.add(message.id);
        return true;
      });
      if (added.length) {
        this.liveMessages = this.liveMessages.concat(added).slice(-160);
        if (this.followLiveChat) {
          this.scrollToLiveEdge();
        }
      }
    } catch (_) {
      // The chat frame can still be loading while the video is ready.
    }
    if (generation === this.liveChatGeneration) {
      this.liveChatTimer = setTimeout(() => this.pollLiveChat(generation), 2400);
    }
  }

  private scrollToLiveEdge(): void {
    this.followLiveChat = true;
    const generation = this.liveChatGeneration;
    setTimeout(() => {
      if (generation === this.liveChatGeneration && this.liveChatOpen && !this.minimized && !this.systemPip &&
        this.liveMessages.length > 0 && this.followLiveChat) {
        try {
          this.liveChatScroller.scrollEdge(Edge.Bottom);
        } catch (_) {}
      }
    }, 70);
  }

  private stopComments(): void {
    this.commentGeneration++;
    if (this.commentTimer >= 0) {
      clearTimeout(this.commentTimer);
      this.commentTimer = -1;
    }
    this.commentsBusy = false;
    this.syncDetailsWebPower();
  }

  private async readCommentPreview(id: string): Promise<void> {
    try {
      const cached = await this.commentCache?.read(id, '');
      if (!this.commentsOpen && !this.commentNotice && this.params?.id === id &&
        cached && cached.comments.length > this.comments.length) {
        this.comments = cached.comments;
        this.commentsHasMore = cached.hasMore;
      }
    } catch (_) {
      // Comments remain available from the web source when local storage is unavailable.
    }
  }

  private shortsDockedCommentsWidth(): number {
    if (!this.initialVideo.shorts || !this.shortsDesktopLayout || this.minimized || this.systemPip || this.fullscreen) {
      return 0;
    }
    return computeShortsCommentsSidebarWidth(this.availableWidth);
  }

  private hasDockedShortsComments(): boolean {
    return this.shortsDockedCommentsWidth() > 0;
  }

  private canDockWatchComments(): boolean {
    if (this.initialVideo.shorts || this.minimized || this.systemPip || this.fullscreen || this.params?.localPath) {
      return false;
    }
    return computeWatchCommentsSidebarWidth(this.availableWidth, this.availableHeight, IS_PC_DEVICE, TELEVISION) > 0;
  }

  private watchDockedCommentsWidth(): number {
    if (!this.canDockWatchComments() || this.wideWatchCommentsCollapsed || this.liveChatOpen) {
      return 0;
    }
    return computeWatchCommentsSidebarWidth(this.availableWidth, this.availableHeight, IS_PC_DEVICE, TELEVISION);
  }

  private hasDockedWatchComments(): boolean {
    return this.watchDockedCommentsWidth() > 0;
  }

  private dockedCommentsWidth(): number {
    return this.initialVideo.shorts ? this.shortsDockedCommentsWidth() : this.watchDockedCommentsWidth();
  }

  private hasDockedComments(): boolean {
    return this.dockedCommentsWidth() > 0;
  }

  private watchVideoStageWidth(): number {
    return Math.max(0, this.availableWidth - this.dockedCommentsWidth());
  }

  private isCommentsVisible(): boolean {
    return this.commentsOpen || this.hasDockedComments();
  }

  private commentsOverlayPlayer(): boolean {
    return this.commentsOpen && this.initialVideo.shorts === true && !this.hasDockedShortsComments();
  }

  private shortsDesktopLayoutChanged(): void {
    if (this.hasDockedComments() && this.commentsOpen) {
      this.commentsOpen = false;
    }
    this.syncShortsWindow();
    this.ensureDockedShortsCommentsLoaded();
  }

  private triggerShortsDetailsQuietly(gen: number, vid: string): void {
    if (!this.initialVideo.shorts || this.detailsReady || this.detailsFetching ||
      !isNativeApiMode() || this.apiFallbackWeb || this.inBackground || this.standby) {
      return;
    }
    this.detailsFetching = true;
    this.loadDetailsViaBridge(gen, vid).catch(() => {
      if (gen === this.generation && this.params?.id === vid) {
        this.detailsFetching = false;
      }
    });
  }

  private ensureDockedShortsCommentsLoaded(forceRetry: boolean = false): void {
    if (!this.hasDockedComments() || this.standby || this.inBackground ||
      !this.params?.id || this.params.localPath) {
      return;
    }
    if (this.commentsBusy) {
      return;
    }
    const vid = this.params.id;
    if (!forceRetry && (this.comments.length > 0 || this.commentsLoadedId === vid)) {
      return;
    }
    if (isNativeApiMode() && !this.apiFallbackWeb) {
      const gen = this.generation;
      const locale = parseBridgeLocale(youtubeLocaleParams());
      if (!forceRetry) {
        const cached = RemoteBridgeClient.getCachedCommentsPage(vid, locale.hl, locale.gl);
        if (cached) {
          if (cached.commentCount) {
            this.commentCount = cached.commentCount;
          }
          this.comments = cached.comments;
          this.bridgeCommentsContinuation = cached.continuation;
          this.commentsHasMore = cached.hasMore;
          this.bridgeCanComment = cached.canComment;
          this.commentsLoadedId = vid;
          this.commentsBusy = false;
          this.commentsRetry = false;
          this.triggerShortsDetailsQuietly(gen, vid);
          return;
        }
      }
      this.loadBridgeComments(vid, true).then((ok: boolean) => {
        if (gen !== this.generation || this.params?.id !== vid || !this.isCommentsVisible()) {
          return;
        }
        if (ok) {
          this.triggerShortsDetailsQuietly(gen, vid);
          return;
        }
        if (this.comments.length === 0) {
          this.mountDetails();
          this.restoreComments();
        }
      });
      return;
    }
    this.mountDetails();
    this.restoreComments();
  }

  private openComments(): void {
    if (this.liveChat || this.isLiveStream) {
      this.mountDetails();
      this.openLiveChat();
      return;
    }
    if (this.hasDockedShortsComments() || this.canDockWatchComments()) {
      this.wideWatchCommentsCollapsed = false;
      this.commentsOpen = false;
      this.replyParent = undefined;
      try {
        this.commentsScroller.scrollEdge(Edge.Top);
      } catch (_) {}
      this.ensureDockedShortsCommentsLoaded(this.comments.length === 0 || this.commentsRetry);
      return;
    }
    this.commentsOpen = true;
    this.replyParent = undefined;
    if (isNativeApiMode() && !this.apiFallbackWeb && this.params?.id) {
      const gen = this.generation;
      const vid = this.params.id;
      if (this.comments.length > 0 && (this.commentsLoadedId === vid || this.detailsReady)) {
        this.commentsBusy = false;
        this.commentsRetry = false;
        return;
      }
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const cached = RemoteBridgeClient.getCachedCommentsPage(vid, locale.hl, locale.gl);
      if (cached) {
        if (cached.commentCount) {
          this.commentCount = cached.commentCount;
        }
        this.comments = cached.comments;
        this.bridgeCommentsContinuation = cached.continuation;
        this.commentsHasMore = cached.hasMore;
        this.bridgeCanComment = cached.canComment;
        this.commentsLoadedId = vid;
        this.commentsBusy = false;
        this.commentsRetry = false;
        this.triggerShortsDetailsQuietly(gen, vid);
        return;
      }
      this.loadBridgeComments(vid, true).then((ok: boolean) => {
        if (gen !== this.generation || this.params?.id !== vid || !this.isCommentsVisible()) {
          return;
        }
        if (ok) {
          this.triggerShortsDetailsQuietly(gen, vid);
          return;
        }
        if (this.comments.length === 0) {
          this.mountDetails();
          this.restoreComments();
        }
      });
      return;
    }
    this.mountDetails();
    this.restoreComments();
  }

  private closeComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.commentsOpen = false;
    this.commentsRetry = false;
    if (this.hasDockedWatchComments()) {
      this.wideWatchCommentsCollapsed = true;
    }
  }

  private openReplies(parent: WebComment): void {
    this.stopComments();
    this.replies = [];
    this.repliesHasMore = false;
    this.bridgeRepliesContinuation = '';
    this.replyParent = parent;
    if (isNativeApiMode() && !this.apiFallbackWeb && this.params?.id) {
      this.loadBridgeReplies(this.params.id, parent, true);
      return;
    }
    this.restoreComments(parent);
  }

  private backToComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.bridgeRepliesContinuation = '';
    this.commentsRetry = false;
    if (this.comments.length < COMMENT_PAGE_SIZE && !this.commentNotice) {
      this.loadCommentPage(COMMENT_PAGE_SIZE);
    }
  }

  private async loadBridgeComments(id: string, reset: boolean): Promise<boolean> {
    const generation = ++this.commentGeneration;
    this.commentsBusy = true;
    this.commentsRetry = false;
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const cont = reset ? '' : this.bridgeCommentsContinuation;
      if (!reset && !cont) {
        this.commentsHasMore = false;
        return true;
      }
      const res = await RemoteBridgeClient.fetchCommentsPage(id, cont, locale.hl, locale.gl);
      if (generation !== this.commentGeneration || this.params?.id !== id) {
        return true;
      }
      if (res.commentCount) {
        this.commentCount = res.commentCount;
      }
      this.bridgeCommentsContinuation = res.continuation;
      this.commentsHasMore = res.hasMore;
      this.bridgeCanComment = res.canComment;
      if (reset) {
        this.comments = res.comments;
        this.commentsLoadedId = id;
        if (res.comments.length > 0) {
          const cachedPage: WatchCommentsPage = {
            comments: res.comments,
            hasMore: res.hasMore
          };
          this.commentCache?.write(id, '', cachedPage).catch(() => {});
        }
      } else {
        const seen = new Set(this.comments.map(c => c.id));
        const fresh = res.comments.filter(c => c.id && !seen.has(c.id));
        this.comments = this.comments.concat(fresh);
      }
      return true;
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentsRetry = true;
      }
      return false;
    } finally {
      if (generation === this.commentGeneration) {
        this.commentsBusy = false;
      }
    }
  }

  private async loadBridgeReplies(id: string, parent: WebComment, reset: boolean): Promise<void> {
    const generation = ++this.commentGeneration;
    this.commentsBusy = true;
    this.commentsRetry = false;
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const cont = reset ? '' : this.bridgeRepliesContinuation;
      const res = await RemoteBridgeClient.fetchRepliesPage(id, parent.id, cont, locale.hl, locale.gl);
      if (generation !== this.commentGeneration || this.params?.id !== id || this.replyParent?.id !== parent.id) {
        return;
      }
      this.bridgeRepliesContinuation = res.continuation;
      this.repliesHasMore = res.hasMore;
      if (reset) {
        this.replies = res.replies;
      } else {
        const seen = new Set(this.replies.map(r => r.id));
        const fresh = res.replies.filter(r => r.id && !seen.has(r.id));
        this.replies = this.replies.concat(fresh);
      }
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentsRetry = true;
      }
    } finally {
      if (generation === this.commentGeneration) {
        this.commentsBusy = false;
      }
    }
  }

  private async submitComment(): Promise<void> {
    const message = this.commentDraft.trim();
    const videoId = this.params?.id;
    if (!message || this.commentActionBusy || !videoId) {
      return;
    }
    if (!isNativeApiMode() || this.apiFallbackWeb) {
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    this.commentFeedback = '';
    try {
      const res = await RemoteBridgeClient.interactComment(videoId, message);
      if (generation !== this.commentGeneration || this.params?.id !== videoId) {
        return;
      }
      if (res.ok) {
        this.commentDraft = '';
        this.commentFeedback = tr('已提交给 YouTube', this.uiLocale);
        if (res.comment) {
          this.comments = [res.comment].concat(this.comments);
        }
      } else {
        this.commentFeedback = tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } catch (err) {
      if (generation === this.commentGeneration) {
        const em = String((err as Error)?.message || err);
        this.commentFeedback = em.includes('SIGN_IN_REQUIRED')
          ? tr('登录 YouTube 后可回复', this.uiLocale)
          : tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } finally {
      this.commentActionBusy = false;
    }
  }

  private markEmojiImageFailed(url: string): void {
    if (!url || this.failedEmojiImages[url]) {
      return;
    }
    const next: Record<string, boolean> = {};
    const keys = Object.keys(this.failedEmojiImages);
    for (let i = 0; i < keys.length; i++) {
      next[keys[i]] = this.failedEmojiImages[keys[i]];
    }
    next[url] = true;
    this.failedEmojiImages = next;
  }

  private resolvedCommentRuns(comment: WebComment): MessageRun[] {
    const resolved = resolveCommentEmojiRuns(comment.message, comment.runs);
    if (resolved.length === 0) {
      return [];
    }
    const out: MessageRun[] = [];
    for (let i = 0; i < resolved.length; i++) {
      const r = resolved[i];
      out.push({
        text: r.text,
        image: r.image ? this.wrapBridgeImage(r.image) : ''
      });
    }
    return out;
  }

  private commentTranslationKey(comment: WebComment): string {
    const tl = normalizeCommentTranslateTarget(this.uiLocale);
    let h = 2166136261;
    const msg = comment.message || '';
    for (let i = 0; i < msg.length; i++) {
      h ^= msg.charCodeAt(i);
      h = Math.imul(h, 16777619) >>> 0;
    }
    return comment.id + '|' + tl + '|' + msg.length.toString() + '|' + h.toString(16);
  }

  private commentTranslationStateFor(comment: WebComment): CommentTranslationState | undefined {
    const key = this.commentTranslationKey(comment);
    return this.commentTranslations[key] ?? WatchPage.commentTranslationMemory.get(key);
  }

  private setCommentTranslationState(key: string, next: CommentTranslationState): void {
    if (!next.busy && next.translatedText) {
      if (WatchPage.commentTranslationMemory.has(key)) {
        WatchPage.commentTranslationMemory.delete(key);
      }
      WatchPage.commentTranslationMemory.set(key, next);
      while (WatchPage.commentTranslationMemory.size > MAX_COMMENT_TRANSLATION_CACHE) {
        const oldestIter = WatchPage.commentTranslationMemory.keys().next();
        if (oldestIter.done) break;
        WatchPage.commentTranslationMemory.delete(oldestIter.value);
      }
    }
    const copy: Record<string, CommentTranslationState> = {};
    const keys = Object.keys(this.commentTranslations);
    for (let i = 0; i < keys.length; i++) {
      copy[keys[i]] = this.commentTranslations[keys[i]];
    }
    copy[key] = next;
    this.commentTranslations = copy;
  }

  private commentDisplayTextFor(comment: WebComment): string {
    const st = this.commentTranslationStateFor(comment);
    if (st && st.showingTranslated && st.translatedText) {
      return st.translatedText;
    }
    return comment.message;
  }

  private commentDisplayRunsFor(comment: WebComment): MessageRun[] | undefined {
    const st = this.commentTranslationStateFor(comment);
    if (st && st.showingTranslated && st.translatedText) {
      return st.translatedRuns && st.translatedRuns.length > 0 ? st.translatedRuns : undefined;
    }
    const resolved = this.resolvedCommentRuns(comment);
    return resolved.length > 0 ? resolved : undefined;
  }

  private commentCanTranslate(comment: WebComment): boolean {
    if (this.params?.localPath) {
      return false;
    }
    return hasTranslatableCommentText(comment.message, comment.runs);
  }

  private commentForEachKey(comment: WebComment, extra: string = ''): string {
    const st = this.commentTranslationStateFor(comment);
    const trTag = !st ? '0' : (st.busy ? 'b' : (st.showingTranslated ? 't' : (st.error ? 'e' : 'o')));
    return comment.id + '|' + comment.avatar + '|' + comment.repliesLabel + '|' + comment.likes + '|' +
      comment.liked + '|' + comment.disliked + '|' + trTag + '|' +
      Object.keys(this.failedEmojiImages).length.toString() + extra;
  }

  private async toggleCommentTranslation(comment: WebComment): Promise<void> {
    const key = this.commentTranslationKey(comment);
    const targetLang = normalizeCommentTranslateTarget(this.uiLocale);
    const existing = this.commentTranslations[key] ?? WatchPage.commentTranslationMemory.get(key);
    if (existing?.busy) {
      return;
    }
    if (existing && existing.translatedText) {
      this.setCommentTranslationState(key, {
        busy: false,
        showingTranslated: !existing.showingTranslated,
        translatedText: existing.translatedText,
        translatedRuns: existing.translatedRuns,
        error: '',
        targetLang: existing.targetLang || targetLang
      });
      return;
    }
    this.setCommentTranslationState(key, {
      busy: true,
      showingTranslated: false,
      translatedText: '',
      error: '',
      targetLang
    });
    const generation = this.commentGeneration;
    try {
      const dbCached = await this.commentCache?.readTranslation(key);
      if (dbCached && dbCached.translatedText) {
        let parsedRuns: MessageRun[] | undefined = undefined;
        try {
          const arr = JSON.parse(dbCached.runsJson) as MessageRun[];
          if (Array.isArray(arr) && arr.length > 0) {
            parsedRuns = arr.map((r: MessageRun): MessageRun => ({
              text: r.text || '',
              image: r.image ? this.wrapBridgeImage(r.image) : ''
            }));
          }
        } catch (_) {}
        if (generation === this.commentGeneration) {
          this.setCommentTranslationState(key, {
            busy: false,
            showingTranslated: true,
            translatedText: dbCached.translatedText,
            translatedRuns: parsedRuns,
            error: '',
            targetLang
          });
        }
        return;
      }

      const baseRuns = this.resolvedCommentRuns(comment);
      const payload = buildEmojiPreservingTranslatePayload(comment.message, baseRuns);
      const res = await RemoteBridgeClient.translateText(payload.templateText || comment.message, targetLang);
      if (generation !== this.commentGeneration) {
        return;
      }
      let translatedRuns: MessageRun[] | undefined = undefined;
      let displayText = res.translatedText || comment.message;
      if (payload.imageRuns.length > 0) {
        const restored = restoreTranslatedRuns(displayText, payload.imageRuns);
        if (restored.length > 0) {
          translatedRuns = restored;
          displayText = restored.map((r: MessageRun): string => r.text).join('');
        }
      }
      this.setCommentTranslationState(key, {
        busy: false,
        showingTranslated: true,
        translatedText: displayText,
        translatedRuns,
        error: '',
        targetLang
      });
      this.commentCache?.writeTranslation(key, displayText, JSON.stringify(translatedRuns ?? [])).catch(() => {});
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.setCommentTranslationState(key, {
          busy: false,
          showingTranslated: false,
          translatedText: '',
          error: tr('翻译失败，请重试', this.uiLocale),
          targetLang
        });
      }
    }
  }

  private async restoreComments(parent?: WebComment): Promise<void> {
    this.stopComments();
    this.commentsBusy = true;
    this.commentsRetry = false;
    const generation = this.commentGeneration;
    const id = this.params?.id || '';
    try {
      const cached = await this.commentCache?.read(id, parent?.id || '');
      if (generation !== this.commentGeneration) {
        return;
      }
      if (cached && cached.comments.length >= (parent ? this.replies.length : this.comments.length)) {
        this.showCommentPage(cached, parent);
        hilog.info(0x0, TAG, 'Read %{public}d cached %{public}s', cached.comments.length, parent ? 'replies' : 'comments');
      }
    } catch (_) {
      // Continue with a refresh from YouTube.
    }
    if (generation === this.commentGeneration) {
      const target = Math.max(COMMENT_PAGE_SIZE, parent ? this.replies.length : this.comments.length);
      this.wakeDetailsWeb();
      this.pollComments(id, target, generation, 0, parent);
    }
  }

  private loadCommentPage(target: number): void {
    if (!this.isCommentsVisible() || this.commentsBusy || !this.params?.id || this.inBackground) {
      return;
    }
    if (isNativeApiMode() && !this.apiFallbackWeb) {
      if (this.replyParent) {
        this.loadBridgeReplies(this.params.id, this.replyParent, this.replies.length === 0);
      } else {
        this.loadBridgeComments(this.params.id, this.comments.length === 0);
      }
      return;
    }
    if (!this.detailsMounted) {
      this.mountDetails();
    }
    this.commentsBusy = true;
    this.commentsRetry = false;
    this.wakeDetailsWeb();
    this.pollComments(this.params.id, target, this.commentGeneration, 0, this.replyParent);
  }

  private showCommentPage(page: WatchCommentsPage, parent?: WebComment): void {
    if (parent) {
      this.replies = page.comments;
      this.repliesHasMore = page.hasMore;
    } else {
      this.comments = page.comments;
      this.commentsHasMore = page.hasMore;
    }
  }

  private async pollComments(id: string, target: number, generation: number, attempt: number,
    parent?: WebComment): Promise<void> {
    if (!this.isCommentsVisible() || this.commentGeneration !== generation || this.inBackground) {
      if (this.commentGeneration === generation) {
        this.commentsBusy = false;
        this.syncDetailsWebPower();
      }
      return;
    }
    try {
      const requestMore = attempt % 3 === 0;
      const script = parent ? readWatchReplies(id, parent, target, requestMore) :
        readWatchComments(id, target, requestMore);
      const page = this.detailsWebReady ? decodeWatchComments(await WebPowerCoordinator.runJs(this.detailsController, script)) : undefined;
      if (this.commentGeneration !== generation) {
        return;
      }
      if (page) {
        if (page.comments.length >= (parent ? this.replies.length : this.comments.length)) {
          this.showCommentPage(page, parent);
        }
        if (page.comments.length >= target || (page.comments.length > 0 && !page.hasMore && attempt >= 2)) {
          this.showCommentPage(page, parent);
          this.commentsBusy = false;
          this.syncDetailsWebPower();
          this.commentCache?.write(id, parent?.id || '', page).catch(() => {});
          hilog.info(0x0, TAG, 'Loaded %{public}d %{public}s, more=%{public}s',
            page.comments.length, parent ? 'replies' : 'comments', page.hasMore ? 'yes' : 'no');
          return;
        }
        if (requestMore && parent && !page.comments.length) {
          // Rehydrate the source thread if the user opened it from a cached later page.
          await WebPowerCoordinator.runJs(this.detailsController, readWatchComments(id, Math.max(target, this.comments.length), true));
        }
      } else if (parent && this.detailsWebReady && requestMore) {
        await WebPowerCoordinator.runJs(this.detailsController, readWatchComments(id, this.comments.length, true));
      }
    } catch (_) {
      // The web source builds comment continuations asynchronously.
    }
    if (this.commentGeneration !== generation) {
      return;
    }
    if (attempt >= 14 || (!parent && this.commentNotice) || this.inBackground) {
      this.commentsBusy = false;
      this.commentsRetry = parent ? this.repliesHasMore || this.replies.length === 0 :
        !this.commentNotice && (this.commentsHasMore || this.comments.length === 0);
      this.syncDetailsWebPower();
      return;
    }
    this.commentTimer = setTimeout(() => this.pollComments(id, target, generation, attempt + 1, parent), 500);
  }

  private async reactToComment(comment: WebComment, action: string): Promise<void> {
    const videoId = this.params?.id;
    if (!videoId || this.commentActionBusy) {
      return;
    }
    if (isNativeApiMode() && !this.apiFallbackWeb) {
      const generation = this.commentGeneration;
      this.commentActionBusy = true;
      this.commentFeedback = '';
      const serverAction = action === 'dislike'
        ? (comment.disliked ? 'undislike' : 'dislike')
        : (comment.liked ? 'unlike' : 'like');
      try {
        const res = await RemoteBridgeClient.interactCommentAction(videoId, comment.id, serverAction);
        if (generation !== this.commentGeneration || this.params?.id !== videoId) {
          return;
        }
        const applyVote = (item: WebComment): WebComment => {
          if (item.id !== comment.id) {
            return item;
          }
          return {
            id: item.id,
            avatar: item.avatar,
            repliesLabel: item.repliesLabel,
            liked: res.liked,
            disliked: res.disliked,
            author: item.author,
            message: item.message,
            date: item.date,
            likes: item.likes
          };
        };
        this.comments = this.comments.map(applyVote);
        this.replies = this.replies.map(applyVote);
        if (this.replyParent?.id === comment.id) {
          this.replyParent = applyVote(this.replyParent);
        }
      } catch (err) {
        if (generation === this.commentGeneration) {
          const em = String((err as Error)?.message || err);
          this.commentFeedback = em.includes('SIGN_IN_REQUIRED')
            ? tr('登录 YouTube 后可互动', this.uiLocale)
            : tr('暂时无法操作这条评论', this.uiLocale);
        }
      } finally {
        this.commentActionBusy = false;
      }
      return;
    }
    if (!this.detailsWebReady) {
      this.mountDetails();
      this.commentFeedback = tr('正在连接 YouTube，请稍后再试。', this.uiLocale);
      return;
    }
    const generation = this.commentGeneration;
    const prevState = action === 'dislike' ? comment.disliked : comment.liked;
    this.commentActionBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    this.commentFeedback = '';
    try {
      const result = await WebPowerCoordinator.runJs(this.detailsController, watchCommentAction(videoId, comment.id, action));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.includes('sent')) {
        const parent = this.replyParent;
        for (let attempt = 0; attempt < 4; attempt++) {
          await new Promise<void>(resolve => { setTimeout(resolve, 350); });
          if (generation !== this.commentGeneration || this.params?.id !== videoId) {
            return;
          }
          if (parent?.id === comment.id) {
            const raw = await WebPowerCoordinator.runJs(this.detailsController,
              readWatchComments(videoId, Math.max(COMMENT_PAGE_SIZE, this.comments.length), false));
            const page = decodeWatchComments(raw);
            const fresh = page?.comments.find(item => item.id === parent.id);
            if (fresh && generation === this.commentGeneration) {
              this.replyParent = fresh;
              this.comments = this.comments.map(item => item.id === fresh.id ? fresh : item);
              const nextState = action === 'dislike' ? fresh.disliked : fresh.liked;
              if (nextState !== prevState) {
                return;
              }
            }
          } else {
            const script = parent
              ? readWatchReplies(videoId, parent, Math.max(COMMENT_PAGE_SIZE, this.replies.length), false)
              : readWatchComments(videoId, Math.max(COMMENT_PAGE_SIZE, this.comments.length), false);
            const page = decodeWatchComments(await WebPowerCoordinator.runJs(this.detailsController, script));
            if (page && generation === this.commentGeneration) {
              this.showCommentPage(page, parent);
              const fresh = page.comments.find(item => item.id === comment.id);
              if (fresh && (action === 'dislike' ? fresh.disliked : fresh.liked) !== prevState) {
                return;
              }
            }
          }
        }
      } else {
        this.commentFeedback = result.includes('sign-in') ? tr('登录 YouTube 后可互动', this.uiLocale) : tr('暂时无法操作这条评论', this.uiLocale);
      }
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentFeedback = tr('暂时无法操作这条评论', this.uiLocale);
      }
    } finally {
      this.commentActionBusy = false;
      this.detailsActionsActive = Math.max(0, this.detailsActionsActive - 1);
      this.syncDetailsWebPower();
    }
  }

  private beginReply(comment: WebComment): void {
    if (!this.replyParent) {
      this.openReplies(comment);
    }
    this.replyDraftTo = comment;
    this.replyDraft = '';
    this.commentFeedback = '';
  }

  private cancelReply(): void {
    this.replyDraft = '';
    this.replyDraftTo = undefined;
  }

  private async submitReply(): Promise<void> {
    const recipient = this.replyDraftTo;
    const message = this.replyDraft.trim();
    const videoId = this.params?.id;
    if (!recipient || !message || this.commentActionBusy || !videoId) {
      return;
    }
    if (isNativeApiMode() && !this.apiFallbackWeb) {
      const generation = this.commentGeneration;
      this.commentActionBusy = true;
      this.commentFeedback = '';
      try {
        const targetId = this.replyParent?.id || recipient.id;
        const res = await RemoteBridgeClient.interactCommentReply(videoId, targetId, message);
        if (generation !== this.commentGeneration || this.params?.id !== videoId) {
          return;
        }
        if (res.ok) {
          this.cancelReply();
          this.commentFeedback = tr('已提交给 YouTube', this.uiLocale);
          if (res.comment) {
            this.replies = this.replies.concat([res.comment]);
          }
        } else {
          this.commentFeedback = tr('暂时无法发送回复，草稿已保留', this.uiLocale);
        }
      } catch (err) {
        if (generation === this.commentGeneration) {
          const em = String((err as Error)?.message || err);
          this.commentFeedback = em.includes('SIGN_IN_REQUIRED')
            ? tr('登录 YouTube 后可回复', this.uiLocale)
            : tr('暂时无法发送回复，草稿已保留', this.uiLocale);
        }
      } finally {
        this.commentActionBusy = false;
      }
      return;
    }
    if (!this.detailsWebReady) {
      this.mountDetails();
      this.commentFeedback = tr('正在连接 YouTube，请稍后再试。', this.uiLocale);
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    try {
      const result = await WebPowerCoordinator.runJsExt(this.detailsController, postWatchReply(videoId, recipient.id, message));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.getString() === 'sent') {
        this.cancelReply();
        this.commentFeedback = tr('已提交给 YouTube', this.uiLocale);
        const target = Math.max(COMMENT_PAGE_SIZE, this.replies.length + 1);
        this.stopComments();
        this.loadCommentPage(target);
      } else {
        this.commentFeedback = result.getString() === 'sign-in' ? tr('登录 YouTube 后可回复', this.uiLocale) : tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } catch (_) {
      if (generation === this.commentGeneration) {
        this.commentFeedback = tr('暂时无法发送回复，草稿已保留', this.uiLocale);
      }
    } finally {
      this.commentActionBusy = false;
      this.detailsActionsActive = Math.max(0, this.detailsActionsActive - 1);
      this.syncDetailsWebPower();
    }
  }

  private async interact(action: string): Promise<void> {
    const videoId = this.params?.id;
    if (this.likeBusy || !videoId) {
      return;
    }
    const signInMessage = action === 'subscribe' ? tr('登录 YouTube 后可订阅。', this.uiLocale) :
      (action === 'dislike' ? tr('登录 YouTube 后可点踩。', this.uiLocale) : tr('登录 YouTube 后可点赞。', this.uiLocale));
    const failedMessage = action === 'subscribe' ? tr('YouTube 暂时无法处理订阅。', this.uiLocale) :
      (action === 'dislike' ? tr('YouTube 暂时无法处理点踩。', this.uiLocale) : tr('YouTube 暂时无法处理点赞。', this.uiLocale));
    if (isNativeApiMode() && !this.apiFallbackWeb) {
      const detailGen = this.detailGeneration;
      this.feedback = '';
      this.likeBusy = true;
      try {
        if (action === 'subscribe') {
          const res = await RemoteBridgeClient.interactSubscribe(this.bridgeChannelId, videoId, this.channelPath, !this.subscribed);
          if (this.params?.id === videoId && this.detailGeneration === detailGen) {
            this.subscribed = res.subscribed;
            if (res.channelId) {
              this.bridgeChannelId = res.channelId;
            }
          }
        } else {
          const targetRating = action === 'dislike'
            ? (this.disliked ? 'remove' : 'dislike')
            : (this.liked ? 'remove' : 'like');
          const res = await RemoteBridgeClient.interactRating(videoId, targetRating);
          if (this.params?.id === videoId && this.detailGeneration === detailGen) {
            this.liked = res.liked;
            this.disliked = res.disliked;
          }
        }
      } catch (err) {
        if (this.params?.id === videoId && this.detailGeneration === detailGen) {
          const em = String((err as Error)?.message || err);
          this.feedback = em.includes('SIGN_IN_REQUIRED') ? signInMessage : failedMessage;
        }
      } finally {
        this.likeBusy = false;
      }
      return;
    }
    if (!this.detailsWebReady) {
      this.mountDetails();
      this.feedback = tr('正在连接 YouTube，请稍后再试。', this.uiLocale);
      return;
    }
    const detailGen = this.detailGeneration;
    const unconfirmedMessage = action === 'subscribe' ? tr('YouTube 暂未确认订阅状态。', this.uiLocale) :
      (action === 'dislike' ? tr('YouTube 暂未确认点踩状态。', this.uiLocale) : tr('YouTube 暂未确认点赞状态。', this.uiLocale));
    this.feedback = '';
    this.likeBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    try {
      const result = await WebPowerCoordinator.runJs(this.detailsController, toggleWatchAction(videoId, action));
      if (this.params?.id !== videoId || this.detailGeneration !== detailGen) {
        return;
      }
      if (result === '"sign-in"' || result === 'sign-in') {
        this.feedback = signInMessage;
      } else if (result === '"sent"' || result === 'sent') {
        const previous = this.interactionState(action);
        for (let attempt = 0; attempt < 4; attempt++) {
          await new Promise<void>(resolve => { setTimeout(resolve, 350); });
          if (this.params?.id !== videoId || this.detailGeneration !== detailGen) {
            return;
          }
          const updated = decodeWatchDetails(
            await WebPowerCoordinator.runJs(this.detailsController, readWatchDetails(videoId)));
          if (this.params?.id !== videoId || this.detailGeneration !== detailGen) {
            return;
          }
          if (updated) {
            this.showDetails(updated);
            if (this.interactionState(action) !== previous) {
              return;
            }
          }
        }
        this.feedback = unconfirmedMessage;
      } else {
        this.feedback = failedMessage;
      }
    } catch (_) {
      if (this.params?.id === videoId && this.detailGeneration === detailGen) {
        this.feedback = failedMessage;
      }
    } finally {
      this.likeBusy = false;
      this.detailsActionsActive = Math.max(0, this.detailsActionsActive - 1);
      this.syncDetailsWebPower();
    }
  }

  private interactionState(action: string): boolean {
    if (action === 'subscribe') {
      return this.subscribed;
    }
    return action === 'dislike' ? this.disliked : this.liked;
  }

  private async shareVideo(): Promise<void> {
    const id = this.params?.id;
    if (!id) {
      return;
    }
    try {
      const data = new systemShare.SharedData({
        utd: uniformTypeDescriptor.UniformDataType.HYPERLINK,
        content: EMBED_ORIGIN + '/watch?v=' + id,
        title: this.title || 'YouTube'
      });
      const controller = new systemShare.ShareController(data);
      await controller.show(this.getUIContext().getHostContext() as common.UIAbilityContext, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      });
    } catch (_) {
      this.feedback = tr('暂时无法打开系统分享。', this.uiLocale);
    }
  }

  private openRelated(video: RelatedVideo): void {
    this.onOpenRelated({ id: video.id, title: video.title, kids: false }, this.systemPip);
  }

  private openInAppBrowser(retryOnReturn: boolean = false): void {
    const id = this.params?.id || '';
    if (this.params?.localPath) {
      return;
    }
    const url = youtubeBrowserUrlForVideo(id, this.params?.shorts === true);
    this.browserRetryPending = retryOnReturn && !this.params?.shorts && id.length > 0;
    this.lastHandledBrowserSyncSeq = AppStorage.get<number>('qtubeBrowserSyncSeq') ?? 0;
    this.onOpenBrowser(url, this.params?.shorts ? '' : id, retryOnReturn && !this.params?.shorts && id.length > 0);
  }

  private onBrowserSyncChanged(): void {
    if (this.standby || this.browserSyncSeq <= this.lastHandledBrowserSyncSeq) {
      return;
    }
    this.lastHandledBrowserSyncSeq = this.browserSyncSeq;
    if (this.browserRetryPending) {
      this.browserRetryPending = false;
      if (this.playerError || this.embeddingBlocked) {
        this.retryCurrentVideo();
      }
    }
  }

  private async openOfficialVideo(): Promise<void> {
    const id = this.params?.id;
    if (!id) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const want: Want = { action: 'ohos.want.action.viewData', uri: EMBED_ORIGIN + '/watch?v=' + id };
    try {
      await context.startAbility(want);
    } catch (_) {
      this.feedback = tr('无法打开 YouTube 网页。', this.uiLocale);
    }
  }

  private syncContinueState(position?: number): void {
    const id = this.params?.id;
    if (!id || this.standby || this.params?.localPath) {
      return;
    }
    const pos = position !== undefined ? position :
      (this.nativeVisible ? this.nativeControl?.currentTime() ?? this.playbackTime : this.playbackTime);
    AppStorage.setOrCreate('qtubeContinueVideoId', id);
    AppStorage.setOrCreate('qtubeContinueTitle', this.title || this.params?.title || 'YouTube');
    AppStorage.setOrCreate('qtubeContinueKids', this.params?.kids === true);
    AppStorage.setOrCreate('qtubeContinueShorts', this.params?.shorts === true);
    AppStorage.setOrCreate('qtubeContinuePosition', Math.max(0, Math.floor(Number.isFinite(pos) ? pos : 0)));
  }

  private async openInitialVideo(shortPosition: number = this.shortResume, reuseMpv?: MpvControlPlayer): Promise<void> {
    const id = this.params?.id || '';
    const generation = this.generation;
    this.playbackOpenAt = Date.now();
    this.initialQualityPending = true;
    if (this.params?.localPath) {
      AppStorage.setOrCreate('qtubeContinueVideoId', '');
    }
    const isShorts = this.params?.shorts === true;
    const useBridge = this.shouldUseBridgeMedia();
    const bridgeCfg = useBridge ? readBridgeConfigFromStorage() : undefined;
    const preferredHeight = bridgeCfg ? resolvePreferredPlaybackHeight(bridgeCfg.maxHeight) : 1080;
    // Start stream fetch immediately in parallel with local resume-progress lookup to shave startup latency.
    let prefetchFailed = false;
    let prefetchError: Error | undefined = undefined;
    const bridgeManifestPromise: Promise<BridgeStreamManifest | undefined> | undefined =
      (useBridge && id && bridgeCfg)
        ? RemoteBridgeClient.fetchStreamManifest(id, preferredHeight, false, false).catch((err: Error) => {
            prefetchFailed = true;
            prefetchError = err instanceof Error ? err : new Error(String(err));
            hilog.warn(0x0, 'QtubeBridge', 'Prefetch manifest error for %{public}s: %{public}s', id, String(err?.message || err));
            return undefined;
          })
        : undefined;
    let start = isShorts ? shortPosition : 0;
    const continuedStart = this.params?.startPosition;
    if (typeof continuedStart === 'number' && Number.isFinite(continuedStart) && continuedStart >= 0) {
      start = continuedStart;
    } else if (id && !isShorts && AppStorage.get<boolean>('qtubeResumeEnabled') !== false && this.progressStore) {
      let readTimeout: number = -1;
      const timeoutPromise = new Promise<number>(resolve => {
        readTimeout = setTimeout(() => {
          readTimeout = -1;
          resolve(0);
        }, 300);
      });
      const readPromise = this.progressStore.read(id).catch(() => 0).finally(() => {
        if (readTimeout >= 0) {
          clearTimeout(readTimeout);
          readTimeout = -1;
        }
      });
      start = await Promise.race([readPromise, timeoutPromise]);
    }
    if (generation === this.generation) {
      this.syncContinueState(start);
      if (useBridge) {
        this.bridgeFallbackWeb = false;
        this.bridgeInitialStartedGen = generation;
        this.openBridgePlayback(generation, id, start, bridgeManifestPromise, reuseMpv, false,
          () => prefetchFailed ? (prefetchError ?? new Error('Prefetch stream manifest failed')) : undefined).then((ok: boolean) => {
          if (!ok && generation === this.generation && (!this.nativeControl?.isActive() || this.nativeControl === reuseMpv)) {
            if (this.initialVideo.shorts && (this.inBackground || this.systemPip) && this.backgroundSkipFailures < 2) {
              this.backgroundSkipFailures++;
              hilog.warn(0x0, 'QtubeBridge', 'Background/PiP Short %{public}s failed; skipping to next Short (attempt=%{public}d)',
                id, this.backgroundSkipFailures);
              if (this.onNextShort()) {
                return;
              }
            }
            hilog.warn(0x0, 'QtubeBridge', 'Falling back to local engine for %{public}s', id);
            this.bridgeFallbackWeb = true;
            this.openLink(id, start);
          }
        });
      } else {
        this.bridgeFallbackWeb = true;
        this.openLink(id, start);
      }
    }
  }

  private async openBridgePlayback(generation: number, id: string, start: number,
    prefetchedManifest?: Promise<BridgeStreamManifest | undefined>, reuseMpv?: MpvControlPlayer,
    forceRefresh: boolean = false, getPrefetchError?: () => Error | undefined,
    forceLocalFallback: boolean = false): Promise<boolean> {
    if (!id) {
      return false;
    }
    const t0 = Date.now();
    if (this.params?.shorts && !this.standby) {
      ShortsPreloader.prioritize(id);
    }
    try {
      const cfg = readBridgeConfigFromStorage();
      const targetHeight = resolvePreferredPlaybackHeight(cfg.maxHeight);
      const bridgeActive = isBridgeActiveNow();
      let streamSource = forceLocalFallback
        ? 'local-fallback-after-bridge-media-error'
        : (bridgeActive ? (cfg.proxyMedia ? 'qcloud-proxy' : 'hybrid-local') : 'local-solver');
      let manifest: BridgeStreamManifest;
      try {
        if (forceLocalFallback) {
          manifest = await LocalStreamSolver.resolveStream(id, targetHeight, forceRefresh, false);
        } else if (!forceRefresh && prefetchedManifest) {
          const prefetched = await prefetchedManifest;
          if (prefetched) {
            manifest = prefetched;
          } else {
            const pErr = getPrefetchError ? getPrefetchError() : undefined;
            if (pErr) {
              throw pErr;
            }
            manifest = await RemoteBridgeClient.fetchStreamManifest(id, targetHeight, false, false);
          }
        } else {
          manifest = await RemoteBridgeClient.fetchStreamManifest(id, targetHeight, forceRefresh, false);
        }
      } catch (bridgeErr) {
        if (!forceLocalFallback && bridgeActive && cfg.proxyMedia) {
          // If VPS datacenter IP hits 403/timeout, try on-device LocalStreamSolver before dropping to slow WebView.
          hilog.warn(0x0, 'QtubeBridge', 'qCloud stream failed for %{public}s; trying LocalStreamSolver: %{public}s',
            id, String((bridgeErr as Error)?.message || bridgeErr));
          manifest = await LocalStreamSolver.resolveStream(id, targetHeight, forceRefresh, false);
          streamSource = 'local-fallback-after-bridge-error';
        } else {
          throw bridgeErr instanceof Error ? bridgeErr : new Error(String(bridgeErr));
        }
      }
      const canReuse = reuseMpv !== undefined && this.nativeControl === reuseMpv && reuseMpv.isActive();
      if (generation !== this.generation || (!canReuse && this.nativeControl?.isActive())) {
        return true;
      }
      const fetchMs = Date.now() - t0;
      if (manifest.title && (!this.title || this.title === 'YouTube')) {
        this.title = manifest.title;
      }
      if (manifest.channel && !this.channel) {
        this.channel = manifest.channel;
      }
      if (manifest.durationSec > 0) {
        this.duration = manifest.durationSec;
      }
      if (manifest.aspect > 0) {
        this.videoAspect = manifest.aspect;
        this.videoAspectKnown = true;
        this.onVideoAspect(manifest.aspect);
      }
      this.isLiveStream = manifest.isLive;
      this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    this.requestedStart = start;
      this.relayTimelineBase = 0;
      this.playerOpeningAt = Date.now();

      let primaryUrl = '';
      let audioUrl = '';
      if (manifest.isLive) {
        primaryUrl = manifest.hlsUrl || manifest.playUrl;
      } else if (manifest.videoUrl && manifest.audioUrl) {
        primaryUrl = manifest.videoUrl;
        audioUrl = manifest.audioUrl;
      } else if (manifest.muxedUrl) {
        primaryUrl = manifest.muxedUrl;
      } else if (manifest.playUrl) {
        primaryUrl = manifest.playUrl;
      }
      if (!primaryUrl) {
        hilog.warn(0x0, 'QtubeBridge', 'No playable URL in manifest for %{public}s', id);
        return false;
      }
      let usedLocalPreload = false;
      if (this.params?.shorts && !manifest.isLive) {
        const localPreload = ShortsPreloader.getReadyLocalFiles(id, Boolean(audioUrl));
        if (localPreload) {
          primaryUrl = localPreload.videoPath;
          audioUrl = localPreload.audioPath;
          usedLocalPreload = true;
        }
      }
      // Wait briefly for XComponent surface ID on cold Watch open so MPV attaches cleanly on first try.
      const surfaceDeadline = Date.now() + 1500;
      while (!(this.alternateSurfaceActive ? this.alternateSurfaceId : this.nativeSurfaceId) &&
        Date.now() < surfaceDeadline && generation === this.generation) {
        await new Promise<void>(resolve => { setTimeout(resolve, 25); });
      }
      const stillReusable = reuseMpv !== undefined && this.nativeControl === reuseMpv && reuseMpv.isActive();
      if (generation !== this.generation || (!stillReusable && this.nativeControl?.isActive())) {
        return true;
      }
      const activeSurface = this.alternateSurfaceActive ? this.alternateSurfaceId : this.nativeSurfaceId;
      if (!activeSurface) {
        hilog.warn(0x0, 'QtubeBridge', 'XComponent surface unavailable after 1500ms for %{public}s', id);
        return false;
      }
      this.bridgeManifest = manifest;
      if (this.ytStatsVideoId !== id) {
        this.resetYtStats(id, start);
      }
      this.activeBridgeVideoUrl = primaryUrl;
      this.activeBridgeAudioUrl = audioUrl;
      let started = false;
      if (stillReusable && reuseMpv && !manifest.isLive) {
        const wantVideo = !(this.inBackground && !this.systemPip && !this.standby);
        if (reuseMpv.isVideoOutputEnabled() !== wantVideo) {
          reuseMpv.setVideoOutput(wantVideo);
        }
        if (!wantVideo && !this.backgroundVideoOffAt) {
          this.backgroundVideoOffAt = Date.now();
        }
        this.nativeCompleted = false;
        this.nativeStartAt = Date.now();
        this.nativeProgressAt = this.nativeStartAt;
        this.lastNativeProgress = start;
        reuseMpv.setSuppressTimelineReport(false);
        if (reuseMpv.replaceMedia(primaryUrl, audioUrl, start, this.requestedAutoplay && !this.standby)) {
          this.attachNativeMpvHandlers(generation, reuseMpv, this.initialVideo.shorts ? 'short' : 'video', false, false);
          if (this.rate > 0 && this.rate !== 1) {
            reuseMpv.setSpeed(this.rate);
          }
          this.applyVideoFraming();
          this.publishMediaPresentation();
          this.syncPipControls();
          started = true;
        }
      }
      if (!started) {
        started = this.startSurfacePlayback(generation, primaryUrl, false, false, undefined, audioUrl);
      }
      if (started) {
        this.initialQualityPending = false;
        this.usingFragments = true;
        this.playerReady = true;
        this.isPlaying = this.requestedAutoplay && !this.standby;
        this.isPaused = !this.isPlaying;
        this.isWaitingToPlay = !this.nativeVisible && this.isPlaying;
        this.playerError = '';
        if (manifest.height > 0) {
          this.nativeVideoHeight = manifest.height;
        }
        if (manifest.formats.length > 0) {
          const choices: SettingChoice[] = [];
          const seenLabels = new Set<string>();
          for (let i = 0; i < manifest.formats.length; i++) {
            const fmt = manifest.formats[i];
            const val = fmt.height.toString() + 'p';
            if (!seenLabels.has(val)) {
              seenLabels.add(val);
              choices.push({ label: fmt.label || val, value: val });
            }
          }
          this.supportedQualities = choices;
        }
        this.ensurePlaybackPolling();
        this.syncSourceWebPower(true);
        hilog.warn(0x0, 'QtubeBridge', 'Stream started id=%{public}s source=%{public}s h=%{public}d fetch=%{public}dms cache=%{public}s local=%{public}s audio=%{public}s standby=%{public}s',
          id, streamSource, manifest.height, fetchMs, manifest.fromCache ? 'hit' : 'miss', usedLocalPreload ? 'disk' : 'net', audioUrl ? 'separate' : 'muxed', this.standby ? '1' : '0');
        return true;
      }
      this.bridgeManifest = undefined;
      this.activeBridgeVideoUrl = '';
      this.activeBridgeAudioUrl = '';
      hilog.warn(0x0, 'QtubeBridge', 'startSurfacePlayback returned false for %{public}s', id);
      return false;
    } catch (err) {
      this.bridgeManifest = undefined;
      this.activeBridgeVideoUrl = '';
      this.activeBridgeAudioUrl = '';
      hilog.warn(0x0, 'QtubeBridge', 'Bridge stream fallback for %{public}s after %{public}dms: %{public}s',
        id, Date.now() - t0, String((err as Error)?.message || err));
      return false;
    }
  }

  private async loadDetailsViaBridge(generation: number, id: string): Promise<boolean> {
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const ext = await RemoteBridgeClient.fetchWatchDetailsExtended(id, locale.hl, locale.gl);
      if (generation !== this.generation || this.params?.id !== id) {
        return true;
      }
      const details = ext.details;
      if (details.title) this.title = details.title;
      if (details.channel) this.channel = details.channel;
      if (details.channelAvatar) this.channelAvatar = details.channelAvatar;
      if (details.channelPath) this.channelPath = details.channelPath;
      if (details.description) this.description = details.description;
      if (details.views) this.views = details.views;
      if (details.likes) this.likes = details.likes;
      this.liked = details.liked;
      this.disliked = details.disliked;
      this.subscribed = details.subscribed;
      this.liveChat = details.liveChat;
      if (details.related.length > 0) this.related = details.related;
      if (details.commentCount) this.commentCount = details.commentCount;
      if (this.comments.length === 0 && details.comments.length > 0) {
        this.comments = details.comments;
        this.bridgeCommentsContinuation = ext.commentsContinuation;
        this.commentsHasMore = ext.commentsHasMore;
        this.commentsLoadedId = id;
      } else if (!this.bridgeCommentsContinuation && ext.commentsContinuation) {
        this.bridgeCommentsContinuation = ext.commentsContinuation;
        this.commentsHasMore = ext.commentsHasMore;
      }
      this.bridgeChannelId = ext.channelId;
      this.bridgeCanComment = ext.canComment;
      this.bridgeSignedIn = ext.signedIn;
      this.detailsReady = true;
      this.detailsLoadedId = id;
      this.detailsFetching = false;
      this.backgroundPlayback?.setAsset(id, this.title);
      this.updateMediaArtwork();
      return true;
    } catch (err) {
      hilog.warn(0x0, 'QtubeBridge', 'Bridge details fallback for %{public}s: %{public}s',
        id, String((err as Error)?.message || err));
      return false;
    }
  }

  private saveCheckpoint(force: boolean = false): void {
    const id = this.params?.id;
    if (!id || this.isLiveStream || !this.playbackStarted || this.duration <= 0) {
      return;
    }
    const now = Date.now();
    if (force || now - this.checkpointAt >= 5000) {
      this.checkpointAt = now;
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.playbackTime : this.playbackTime;
      if (AppStorage.get<boolean>('qtubeResumeEnabled') !== false) {
        this.progressStore?.save(id, position, this.duration).then(() => {
          if (force) {
            AppStorage.setOrCreate('qtubeHistoryRevision', (AppStorage.get<number>('qtubeHistoryRevision') ?? 0) + 1);
          }
        }).catch(() => {});
      }
      this.syncContinueState(position);
    }
  }

  private generateYtCpn(): string {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    let out = '';
    for (let i = 0; i < 16; i++) {
      out += alphabet.charAt(Math.floor(Math.random() * alphabet.length));
    }
    return out;
  }

  private resetYtStats(videoId: string, startSec: number = 0): void {
    this.ytStatsVideoId = videoId;
    this.ytStatsCpn = this.generateYtCpn();
    this.ytStatsPlaybackSent = false;
    this.ytStatsSegmentStart = Math.max(0, Number.isFinite(startSec) ? startSec : 0);
    this.ytStatsLastReportAt = 0;
    this.ytStatsFinalSent = false;
  }

  private reportYtPlaybackProgress(state: 'playing' | 'paused', isFinal: boolean = false): void {
    if (AppStorage.get<boolean>(SYNC_YT_HISTORY_KEY) === false) {
      return;
    }
    if (this.standby || this.params?.localPath || this.params?.kids || !this.playbackStarted) {
      return;
    }
    const id = this.params?.id || '';
    if (!/^[A-Za-z0-9_-]{11}$/.test(id)) {
      return;
    }
    if (this.ytStatsVideoId !== id) {
      this.resetYtStats(id, this.requestedStart);
    }
    if (isFinal && this.ytStatsFinalSent) {
      return;
    }
    const rawPos = this.nativeVisible ? (this.nativeControl?.currentTime() ?? this.playbackTime) : this.playbackTime;
    const cmt = Math.max(0, Number.isFinite(rawPos) ? rawPos : 0);
    const dur = this.duration > 0 && Number.isFinite(this.duration) ? this.duration : 0;
    const now = Date.now();
    const locale = parseBridgeLocale(youtubeLocaleParams());

    if (!this.ytStatsPlaybackSent) {
      const watchedEnough = cmt >= 3 ||
        (this.historyStartedAt > 0 && now - this.historyStartedAt >= 3000) ||
        (isFinal && this.nativeCompleted);
      if (!watchedEnough) {
        return;
      }
      this.ytStatsPlaybackSent = true;
      this.ytStatsLastReportAt = now;
      const playbackReport: PlaybackStatsReport = {
        videoId: id,
        trackingUrl: this.bridgeManifest?.playbackTrackingUrl || '',
        kind: 'playback',
        cpn: this.ytStatsCpn,
        st: this.ytStatsSegmentStart,
        et: cmt,
        cmt: cmt,
        duration: dur,
        state: state,
        hl: locale.hl,
        gl: locale.gl
      };
      RemoteBridgeClient.reportPlaybackStats(playbackReport).catch(() => {});
      if (!isFinal) {
        return;
      }
    }

    if (!isFinal && state === 'playing' && now - this.ytStatsLastReportAt < 25000) {
      return;
    }
    if (isFinal) {
      this.ytStatsFinalSent = true;
    }
    let st = this.ytStatsSegmentStart;
    if (st > cmt || (state === 'playing' && cmt - st > 120)) {
      st = Math.max(0, cmt - 25);
    }
    const et = Math.max(st, cmt);
    this.ytStatsLastReportAt = now;
    this.ytStatsSegmentStart = cmt;
    const watchtimeReport: PlaybackStatsReport = {
      videoId: id,
      trackingUrl: this.bridgeManifest?.watchtimeTrackingUrl || '',
      kind: 'watchtime',
      cpn: this.ytStatsCpn,
      st: st,
      et: et,
      cmt: cmt,
      duration: dur,
      state: state,
      final: isFinal,
      hl: locale.hl,
      gl: locale.gl
    };
    RemoteBridgeClient.reportPlaybackStats(watchtimeReport).catch(() => {});
  }

  private recordWatch(): void {
    const store = this.progressStore;
    const id = this.params?.id;
    if (this.standby || !store || !id || this.params?.kids || !this.playbackStarted) {
      return;
    }
    this.historyStartedAt ||= Date.now();
    const title = this.title || this.params?.title;
    if (!title || title === 'YouTube') {
      return;
    }
    const card: HomeCard = {
      id, title, author: this.channel, avatar: this.channelAvatar, stats: '',
      image: 'https://i.ytimg.com/vi/' + id + '/mqdefault.jpg',
      duration: this.duration > 0 && !this.isLiveStream ? this.clockLabel(this.duration) : '',
      shorts: this.initialVideo.shorts === true
    };
    const metadata = JSON.stringify(card);
    if (metadata === this.historyMetadata) {
      return;
    }
    this.historyMetadata = metadata;
    store.saveHistory(card, this.historyStartedAt).then(() => {
      AppStorage.setOrCreate('qtubeHistoryRevision', (AppStorage.get<number>('qtubeHistoryRevision') ?? 0) + 1);
    }).catch(() => {
      if (this.historyMetadata === metadata) {
        this.historyMetadata = '';
      }
    });
  }

  private usesNativePlayback(): boolean {
    return !!this.params?.localPath ||
      (AppStorage.get<string>('qtubeMseSource') === 'rolling' && !this.officialControls && !this.embeddedPlaybackFallback);
  }

  private usesSabr(): boolean {
    return this.usesNativePlayback() && !this.params?.localPath && !this.params?.kids;
  }

  private openLocalVideo(start: number, autoplay: boolean): void {
    this.nativeCompleted = false;
    this.stopPlayerPolling();
    this.closeRelay(this.systemPip && this.nativePip !== undefined);
    this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    this.requestedStart = start;
    this.requestedAutoplay = autoplay;
    this.playerError = '';
    this.playbackTime = start;
    this.duration = this.params?.localDuration ?? 0;
    this.playerReady = false;
    this.isPaused = !autoplay;
    this.isPlaying = false;
    this.syncKeepScreenOn();
    if (!this.startSurfacePlayback(this.generation)) {
      this.backgroundPlayback?.update(false, this.title);
      this.playerError = tr('无法打开此下载', this.uiLocale);
      return;
    }
    this.pollLocalVideo(this.generation, ++this.pollEpoch);
  }

  private pollLocalVideo(generation: number, epoch: number): void {
    this.timer = -1;
    const native = this.nativeControl;
    if (generation !== this.generation || epoch !== this.pollEpoch ||
      !(native instanceof MpvControlPlayer) || !native.isActive()) {
      return;
    }
    this.playerReady = this.nativeVisible;
    this.playbackStarted = this.nativeVisible;
    if (this.nativeCompleted) {
      return;
    }
    const nextTime = this.nativeVisible ? native.currentTime() : this.requestedStart;
    if (this.videoControlsVisible || this.dragging || (!this.inBackground && Math.abs(nextTime - this.playbackTime) >= 0.5) ||
      Math.abs(nextTime - this.playbackTime) >= 1.5) {
      this.playbackTime = nextTime;
    }
    this.isPlaying = native.isPlaying();
    this.isPaused = !native.shouldPlay();
    this.syncKeepScreenOn();
    this.syncPipControls();
    const aspect = native.videoAspect();
    if (aspect > 0 && Number.isFinite(aspect)) {
      this.videoAspect = aspect;
    }
    if (this.isPlaying) {
      this.backgroundPlayback?.reportTimeline(nextTime, this.duration, this.rate);
      this.recordWatch();
      this.saveCheckpoint();
    } else if (this.nativeVisible && this.isPaused) {
      // Zero timer wakeups while local playback is paused.
      return;
    }
    const interval = this.inBackground && !this.systemPip ? 1500 : 350;
    this.scheduleTimer(() => this.pollLocalVideo(generation, epoch), interval);
  }

  private playbackSourceController(): webview.WebviewController {
    return this.usingAlternateSource ? this.qualitySourceController : this.controller;
  }

  private firstPartyUrl(id: string, start: number, quality: string = '', captureKey: string = ''): string {
    const height = Number.parseInt(STREAM_QUALITIES.find(option => option.value === quality)?.label || '0');
    const time = Math.max(0, Math.floor(start - (height > 1080 ? 0 : quality ? 6 : 3)));
    const flags = height > 1080 ? '&qtube-webm' : '&qtube-avc';
    const selection = quality ? '&qtube-quality=' + quality + '&qtube-height=' + height : '';
    const capture = captureKey ? '&qtube-capture=' + captureKey : '';
    return youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + id + '&autoplay=1' +
      (time ? '&t=' + time.toString() : '') + (captureKey ? '&qtube_capture=' + captureKey : '')) +
      '#qtube-source=' + id + '&qtube-sabr' + flags + selection + capture;
  }

  private openLink(link: string, start: number = 0, autoplay: boolean = true, keepAudio: boolean = false): void {
    this.embeddingBlocked = false;
    this.webPauseUntil = 0;
    this.usingAlternateSource = false;
    if (this.alternateSourceAttached) {
      try {
        this.qualitySourceController.loadUrl('about:blank');
      } catch (_) {
        // The spare view may be detaching.
      }
      WebPowerCoordinator.sleepController(this.qualitySourceController, this.qualityWebOwner, true);
    }
    if (this.params?.localPath) {
      this.openLocalVideo(start, autoplay);
      return;
    }
    const fragmentMode = AppStorage.get<string>('qtubeMseSource');
    const id = fragmentMode === 'youtube' ? FRAGMENT_VIDEO_ID : parseVideoId(link);
    if (!id) {
      this.playerError = tr('此视频链接无效', this.uiLocale);
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    if (!this.sourceAttached) {
      // Ensure the source WebView actually mounts when a fallback enters openLink while Bridge was active.
      if (isNativeApiMode() && !this.bridgeFallbackWeb) {
        this.bridgeFallbackWeb = true;
      }
      this.bridgeManifest = undefined;
      this.activeBridgeVideoUrl = '';
      this.activeBridgeAudioUrl = '';
      this.pendingOpenLink = { id, start, autoplay, keepAudio };
      this.stopPlayerPolling();
      this.closeRelay(this.systemPip && this.nativePip !== undefined);
      this.isPlaying = false;
      this.isPaused = false;
      this.playerError = '';
      this.syncKeepScreenOn();
      this.controller = new webview.WebviewController();
      this.sourceWebRevision++;
      return;
    }
    this.pendingOpenLink = undefined;
    this.stopPlayerPolling();
    this.readingFragmentsGen = -1;
    this.adElapsedMs = 0;
    this.lastPollAt = 0;
    this.nativeCompleted = false;
    this.webRecoveryUntil = 0;
    this.playbackStarted = false;
    this.liveManifest = '';
    this.livePlayerScript = '';
    this.liveScriptPrewarmed = false;
    this.triedLiveManifest = false;
    this.backgroundVideoOffAt = 0;
    if (!keepAudio) {
      this.backgroundSabrTried = false;
    }
    if (this.isLiveStream) {
      start = 0;
    }
    this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    this.requestedStart = start;
    this.playerOpeningAt = Date.now();
    this.requestedAutoplay = autoplay;
    this.restartingAudioForSeek = keepAudio;
    this.foregroundHandoffAt = 0;
    this.nextStarted = false;
    this.backgroundPlayback?.reportTimeline(start);
    if (!this.standby && !this.nativePip && this.navigation.owner === this.watchOwnerId) {
      this.systemPip = false;
    }
    this.pipBridgeReady = false;
    this.videoCodec = '';
    this.pipSequence = 0;
    this.playerReady = false;
    this.nativeVideoHeight = 0;
    this.nativeHdrOutput = false;
    if (!keepAudio && !(this.systemPip && this.nativePip) && !(this.inBackground && autoplay)) {
      this.backgroundPlayback?.update(false, this.title, autoplay);
    }
    this.isPlaying = false;
    this.isPaused = false;
    this.isWaitingToPlay = false;
    this.resuming = false;
    this.playbackTime = start;
    this.rate = 1;
    this.rates = this.usesNativePlayback() ? NATIVE_PLAYBACK_RATES.slice() : [1];
    this.captionSize = -9;
    this.syncKeepScreenOn();
    if (!keepAudio) {
      this.duration = 0;
    }
    this.dragging = false;
    this.pendingSeekUntil = 0;
    this.playerError = '';
    this.usingDirectPlayer = false;
    this.usingFragments = false;
    this.pendingFragments = undefined;
    this.closeRelay(this.systemPip && this.nativePip !== undefined);
    this.sourceWebSleeping = false;
    this.syncSourceWebPower();
    const appOrigin = 'https://' + context.applicationInfo.name.toLowerCase();
    try {
      this.controller.setAudioMuted(this.usesNativePlayback());
      if (fragmentMode === 'fixture') {
        this.controller.loadUrl(FRAGMENT_FIXTURE);
      } else if (this.firstPartySource) {
        this.controller.loadUrl(this.firstPartyUrl(id, start, this.requestedQuality === 'auto' ? '' : this.requestedQuality));
      } else {
        const preroll = this.requestedQuality && this.requestedQuality !== 'auto' ? 22 : 3;
        const sourceStart = this.usesNativePlayback() ? Math.max(0, start - preroll) : start;
        this.controller.loadData(playerPage(id, this.origin, appOrigin, this.officialControls, sourceStart, autoplay,
          this.captionsRequested, this.preferAvc, this.usesNativePlayback(), youtubeLocaleParams(),
          this.requestedQuality, start, false, TELEVISION && this.usesNativePlayback(), this.usesSabr(),
          this.initialQualityPending && !this.requestedQuality && this.usesNativePlayback() ?
            this.startupQuality() : ''), 'text/html', 'UTF-8',
          appOrigin + '/watch-player', appOrigin + '/watch-player');
      }
      this.pollPlayer(this.generation, 0, start, autoplay, ++this.pollEpoch);
    } catch (_) {
      if (this.usesNativePlayback()) {
        this.failNativePlayback();
      } else {
        this.loadDirectPlayer(id, appOrigin, start, autoplay);
      }
    }
  }

  private retryCurrentVideo(): void {
    this.sourceRenderRetries = 0;
    this.retriedNativePlayback = false;
    this.hwdecFallbackForCurrentVideo = false;
    this.triedLocalAfterBridgeMediaFail = false;
    this.triedNonAvcFallback = false;
    this.preferAvc = AppStorage.get<string>('qtubeMseSource') !== 'audio';
    this.relaySuppressed = false;
    this.embeddedPlaybackFallback = false;
    this.firstPartySource = false;
    this.embedDenied = false;
    this.nativeCompleted = false;
    const start = this.isLiveStream ? 0 : Math.max(0, this.playbackTime);
    const id = this.params?.id || '';
    if (id && this.shouldUseBridgeMedia()) {
      this.bridgeFallbackWeb = false;
      this.bridgeManifest = undefined;
      this.activeBridgeVideoUrl = '';
      this.activeBridgeAudioUrl = '';
      this.playerError = '';
      this.bridgeInitialStartedGen = this.generation;
      this.openBridgePlayback(this.generation, id, start, undefined, undefined, true).then((ok: boolean) => {
        if (!ok && !this.nativeControl?.isActive()) {
          this.bridgeFallbackWeb = true;
          this.openLink(id, start, true);
        }
      });
      return;
    }
    this.openLink(id, start, true);
  }

  private loadDirectPlayer(id: string, appOrigin: string, start: number, autoplay: boolean): void {
    this.stopPlayerPolling();
    this.usingAlternateSource = false;
    this.usingDirectPlayer = true;
    this.firstPartySource = false;
    if (!this.initialVideo.shorts) {
      this.embeddedPlaybackFallback = true;
    }
    this.stopSystemPip();
    try {
      this.controller.setAudioMuted(false);
      this.backgroundPlayback?.update(autoplay, this.title || 'YouTube');
      this.controller.loadUrl(this.origin + '/embed/' + id + '?playsinline=1&fs=1&controls=1&start=' +
        Math.floor(start).toString() + '&autoplay=' + (autoplay ? '1' : '0') +
        (this.captionsRequested ? '&cc_load_policy=1' : ''),
        [{ headerKey: 'Referer', headerValue: appOrigin }]);
    } catch (_) {
      this.isPlaying = false;
      this.backgroundPlayback?.update(false, this.title);
      this.playerError = tr('播放器加载失败，请重试。', this.uiLocale);
      this.syncSourceWebPower();
      this.syncKeepScreenOn();
    }
  }

  private stopPlayerPolling(): void {
    this.generation++;
    this.pollEpoch++;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private fragmentScripts(): ScriptItem[] {
    const quality = AppStorage.get<string>('qtubePlaybackQuality') ?? DEFAULT_QUALITY;
    const context = this.getUIContext().getHostContext();
    const logFormats = context?.applicationInfo.debug === true;
    const playerScript = 'globalThis.qtubePreferredQuality = ' + JSON.stringify(quality) + ';\n' +
      'globalThis.qtubeLogTvFormats = ' + JSON.stringify(logFormats) + ';\n' + PIP_FRAME_SCRIPT;
    const scripts: ScriptItem[] = [{ script: playerScript, scriptRules: PIP_ORIGINS }];
    const mode = AppStorage.get<string>('qtubeMseSource');
    if (!mode) {
      return scripts;
    }
    if (context) {
      if (!cachedFragmentProbeScript) {
        const bytes = context.resourceManager.getRawFileContentSync('fragment-probe.js');
        cachedFragmentProbeScript = new util.TextDecoder().decodeToString(bytes);
      }
      let flag = '';
      if (mode === 'rolling' || mode === 'audio') {
        flag = 'globalThis.qtubeRolling = true;\n';
      }
      if (mode === 'audio') {
        flag += 'globalThis.qtubeAudioRelay = true;\n';
        if (!cachedAudioOnlyRequestScript) {
          const requests = context.resourceManager.getRawFileContentSync('audio-only-request.js');
          cachedAudioOnlyRequestScript = new util.TextDecoder().decodeToString(requests);
        }
        scripts.push({ script: cachedAudioOnlyRequestScript,
          scriptRules: ['https://www.youtube.com', 'https://m.youtube.com', 'https://www.youtube-nocookie.com'] });
      }
      scripts.push({ script: flag + cachedFragmentProbeScript, scriptRules:
        ['https://com.cex.qtube', 'https://www.youtube.com', 'https://m.youtube.com', 'https://www.youtube-nocookie.com', 'http://127.0.0.1:39334'] });
    }
    return scripts;
  }

  private syncNativeVideoOutput(): void {
    const native = this.nativeControl;
    if (!(native instanceof MpvControlPlayer) || !native.isActive() || this.standby) {
      return;
    }
    const wantVideo = !this.inBackground || this.systemPip || this.restoringFromPip;
    if (!wantVideo) {
      if (!this.backgroundVideoOffAt) {
        this.backgroundVideoOffAt = Date.now();
      }
      if (native.isVideoOutputEnabled()) {
        native.setVideoOutput(false);
      }
      return;
    }
    const offMs = this.backgroundVideoOffAt ? Date.now() - this.backgroundVideoOffAt : 0;
    this.backgroundVideoOffAt = 0;
    if (!native.isVideoOutputEnabled()) {
      // If system PiP is active, stream hasn't started yet, or is completing a transition, re-enable video directly.
      if (this.systemPip || !native.isReady() || native.isCompleted()) {
        native.setVideoOutput(true);
        return;
      }
      // For Shorts, restore video in-place (skipping replaceMedia/seek while actively playing audio
      // so audio never cuts out). For regular non-live VODs, always use dual-surface restoreForegroundVideo()
      // so background audio continues uninterrupted until the decoded video frame swaps in (fixes BUG-000153).
      if (this.initialVideo.shorts && !this.isLiveStream && (this.bridgeManifest !== undefined || this.params?.localPath)) {
        const startGen = this.generation;
        this.cancelQualityStage();
        native.syncNow();
        if (this.generation !== startGen || this.nativeControl !== native || !native.isActive() || native.isCompleted()) {
          return;
        }
        const pos = Math.max(0, native.currentTime());
        const seekTarget = this.duration > 0 ? Math.max(0, Math.min(pos, Math.max(0, this.duration - 0.25))) : pos;
        const shouldSeek = offMs >= 500 && native.shouldPlay();
        if (!native.shouldPlay()) {
          const id = this.params?.id || '';
          const localPreload = (!this.params?.localPath && id)
            ? ShortsPreloader.getReadyLocalFiles(id, Boolean(this.activeBridgeAudioUrl))
            : undefined;
          if (localPreload && this.activeBridgeVideoUrl !== localPreload.videoPath) {
            this.activeBridgeVideoUrl = localPreload.videoPath;
            this.activeBridgeAudioUrl = localPreload.audioPath;
            native.setVideoOutput(true);
            if (native.replaceMedia(localPreload.videoPath, localPreload.audioPath, seekTarget, false)) {
              this.attachNativeMpvHandlers(this.generation, native, 'short', false, false);
              this.applyVideoFraming();
              this.playbackTime = seekTarget;
              this.nativeProgressAt = Date.now();
              this.lastNativeProgress = seekTarget;
              hilog.info(0, 'QtubeStartup', 'Fast Shorts foreground restore from local cache at %{public}d ms (off=%{public}d ms)',
                Math.round(seekTarget * 1000), offMs);
              return;
            }
          }
        }
        native.setVideoOutput(true);
        let restoredInPlace = shouldSeek ? native.seek(seekTarget) : true;
        if (!restoredInPlace && this.activeBridgeVideoUrl) {
          if (native.replaceMedia(this.activeBridgeVideoUrl, this.activeBridgeAudioUrl, seekTarget, native.shouldPlay())) {
            this.attachNativeMpvHandlers(this.generation, native, 'short', false, false);
            restoredInPlace = true;
          }
        }
        if (restoredInPlace) {
          this.applyVideoFraming();
          this.playbackTime = seekTarget;
          this.nativeProgressAt = Date.now();
          this.lastNativeProgress = seekTarget;
          hilog.info(0, 'QtubeStartup', 'Fast Shorts foreground restore in-place at %{public}d ms (seek=%{public}s off=%{public}d ms)',
            Math.round(seekTarget * 1000), shouldSeek ? '1' : '0', offMs);
          return;
        }
      }
      // For HLS/DASH fallback streams without a direct seekable MP4 source, stage a fresh video player on
      // the alternate surface so audio continues uninterrupted until the decoded video frame swaps in.
      if (this.foregroundRestoreTarget === native) {
        return;
      }
      native.syncNow();
      this.restoreForegroundVideo(this.generation, native, offMs);
      return;
    }
    if (offMs > 3000 && this.isLiveStream && this.liveAtEdge && this.liveHlsSource) {
      this.seekLive(this.liveEdge, true);
    }
  }

  private backgroundChanged(): void {
    if (!this.inBackground) {
      this.restoringFromPip = false;
      clearTimeout(this.restoringFromPipTimer);
      this.restoringFromPipTimer = -1;
    }
    this.syncKeepScreenOn();
    if (this.liveChatOpen) {
      if (this.inBackground) {
        this.stopLiveChat();
      } else {
        if (!this.detailsMounted) {
          this.mountDetails();
        }
        this.wakeDetailsWeb();
        this.pollLiveChat(++this.liveChatGeneration);
      }
    }
    this.foregroundHandoffAt = 0;
    if (this.inBackground) {
      this.endLongPressSpeed();
      this.finishHorizontalSeek(false);
      this.resetVerticalGestureState(false);
      this.cancelQualityStage();
      this.stopCaptionSyncTimer();
    } else if (this.captionCues.length > 0 && !this.standby && !this.minimized) {
      this.updateActiveCaptionAtCurrentTime();
      this.ensureCaptionSyncTimer();
    }
    this.syncNativeVideoOutput();
    if (this.inBackground) {
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
      clearTimeout(this.detailsMountTimer);
      this.detailsMountTimer = -1;
      if (!this.systemPip) {
        this.stopDetails();
      }
      this.stopComments();
      this.syncDetailsWebPower(true);
      if (this.alternateSourceAttached && !this.usingAlternateSource) {
        WebPowerCoordinator.sleepController(this.qualitySourceController, this.qualityWebOwner, true, true);
      }
      if (this.downloadAttached && !this.videoDownload) {
        WebPowerCoordinator.sleepController(this.downloadController, this.downloadWebOwner, true, true);
      }
      this.saveCheckpoint(true);
      const native = this.nativeControl;
      if (this.initialVideo.shorts && !this.standby && this.nativeVisible && this.playbackStarted && native?.isActive()) {
        const completed = this.nativeCompleted || (native instanceof MpvControlPlayer && native.isCompleted());
        this.reportShortProgress(this.params?.id ?? this.initialVideo.id, completed ? 0 : native.currentTime(),
          completed, completed);
      }
      if (native instanceof MpvControlPlayer && native.isActive() && native.shouldPlay()) {
        this.backgroundPlayback?.update(true, this.title);
        this.backgroundPlayback?.confirmPlayback();
        this.ensurePlaybackPolling();
      } else if (this.nativeVisible && native?.isActive() && !native.shouldPlay()) {
        this.pausePlayerPolling();
      }
      this.syncSourceWebPower(true);
    }
    if (!this.inBackground) {
      this.backgroundHandoffRequested = false;
      this.detailsRenderRetries = 0;
      this.syncShortsWindow();
      if (this.params?.id && !this.params.localPath && !this.initialVideo.shorts && !this.standby &&
        (!isNativeApiMode() || this.bridgeFallbackWeb)) {
        if (!this.detailsMounted) {
          clearTimeout(this.detailsMountTimer);
          this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
        } else if (this.detailsAttached && this.detailsLoadedId !== this.params.id) {
          try {
            this.detailsReady = false;
            this.detailsWebReady = false;
            this.detailsFetching = true;
            this.armDetailsFetchTimeout();
            this.detailsSrcId = this.params.id;
            this.wakeDetailsWeb();
            this.detailsController.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + this.params.id));
          } catch (_) {
            this.detailsFetching = false;
            this.syncDetailsWebPower();
          }
        } else if (this.detailsWebReady && (!this.title || !this.related.length)) {
          this.beginDetails();
        }
      }
      this.syncDetailsWebPower();
      this.syncSourceWebPower();
      if (this.initialVideo.shorts && !this.standby && this.nativeCompleted && !this.nextStarted) {
        if (this.isAutoplayNextEnabled()) {
          if (!this.playNextRecommendation()) {
            this.replayNativePlayback();
          }
        }
        return;
      }
      if (this.nativeControl?.isActive() && this.nativeControl.shouldPlay()) {
        this.pausePlayerPolling();
        this.ensurePlaybackPolling();
      } else if (!this.params?.localPath && !this.sourceAttached && !this.standby &&
        !this.nativeControl?.isActive() && !this.sabrSource && !this.liveHlsRelay && !this.bridgeManifest &&
        (!this.shouldUseBridgeMedia() || this.bridgeFallbackWeb) &&
        !this.playerError && !this.embeddingBlocked && this.params?.id) {
        this.sourceRenderRetries = 0;
        this.controller = new webview.WebviewController();
        this.sourceWebRevision++;
      } else if (!this.usesNativePlayback() && this.timer < 0 && !this.usingDirectPlayer &&
        !this.playerError && this.params?.id) {
        this.pollPlayer(this.generation, 0, this.requestedStart, this.requestedAutoplay, ++this.pollEpoch);
      }
      return;
    }
    this.backgroundHandoffRequested = this.playbackStarted && this.isPlaying && !this.isPaused;
    if (this.backgroundHandoffRequested) {
      hilog.info(0x0, 'QtubeRelay', 'Background transition requested');
      this.startAudioHandoff(this.generation);
    }
  }

  private async startAudioHandoff(generation: number): Promise<void> {
    if (generation !== this.generation || this.usingFragments || (!this.usesNativePlayback() && this.systemPip && !this.standby) ||
      (this.minimized && !this.usesNativePlayback()) || this.officialControls ||
      !this.relay || !this.relayUrl) {
      return;
    }
    if (this.usesNativePlayback()) {
      if (this.nativeControl?.isActive() || this.sabrSource || this.liveHlsRelay) {
        return;
      }
      if (!this.relay.hasStartupNear(this.requestedStart, this.standby ? 4 : 2, this.duration)) {
        return;
      }
      this.relayTimelineBase = this.relay.beginNear(this.requestedStart, true, this.previousQuality !== undefined ? 8 : 3);
      this.usingFragments = this.startSurfacePlayback(generation);
      return;
    }
    if (!this.relay.hasStartupWindow(this.isLiveStream ? 4 : 12)) {
      return;
    }
    const deferred = AppStorage.get<boolean>('qtubeDeferredRelay') === true;
    if (!deferred && !this.restartingAudioForSeek && (!this.playbackStarted || this.isPaused)) {
      return;
    }
    if (deferred && (!this.inBackground || (!this.backgroundHandoffRequested && !this.restartingAudioForSeek))) {
      return;
    }
    this.relayTimelineBase = this.relay.beginNear(this.playbackTime);
    this.usingFragments = true;
    hilog.info(0x0, 'QtubeRelay', 'Starting native playback at seconds=%{public}d', Math.floor(this.playbackTime));
    try {
      const result = await WebPowerCoordinator.runJsExt(this.controller,
        'window.qtubeStartRelay?.(' + JSON.stringify(FRAGMENT_SOURCE) + ') ?? false');
      if (generation === this.generation && !result.getBoolean()) {
        this.usingFragments = false;
      }
    } catch (_) {
      if (generation === this.generation) {
        this.usingFragments = false;
      }
    }
  }

  private startSurfacePlayback(generation: number, manifest: string = '', sabr: boolean = false,
    useTvHardware: boolean = false, prepared?: MpvControlPlayer, audioUrl: string = ''): boolean {
    const source = manifest || this.params?.localPath || this.relayUrl;
    const surface = this.alternateSurfaceActive ? this.alternateSurfaceId : this.nativeSurfaceId;
    if (!surface || !source) {
      return false;
    }
    const standaloneManifest = !!manifest && !sabr && this.liveHlsRelay !== undefined;
    const videoOutputEnabled = !(this.inBackground && !this.systemPip && !this.standby);
    const allowHardwareOverride = this.hwdecFallbackForCurrentVideo
      ? false
      : (sabr ? (this.sabrSource?.supportsVideoHardware() ?? useTvHardware) : undefined);
    // Release any previous player BEFORE creating a new one on the same surface so mpv_bridge's
    // WaitForSurfaceRetirement(surface) actually waits for VkSwapchainKHR / BufferQueue teardown.
    if (!prepared && this.nativeControl) {
      const oldNative = this.nativeControl;
      this.nativeControl = undefined;
      oldNative.release();
    }
    const native = prepared ?? new MpvControlPlayer(source, surface, this.requestedAutoplay && !this.standby,
      standaloneManifest ? 0 : this.relayTimelineBase, standaloneManifest || this.isLiveStream ? 0 : this.requestedStart,
      this.nativeSurfaceWidth, this.nativeSurfaceHeight, this.backgroundPlayback, useTvHardware, false,
      sabr ? this.sabrSource?.outputFrameRateLimit() ?? 0 : 0, videoOutputEnabled, allowHardwareOverride, audioUrl);
    if (!native.isActive()) {
      native.release();
      return false;
    }
    hilog.info(0x0, 'QtubeRelay', 'Starting libmpv directly at %{public}d ms, source starts at %{public}d ms',
      Math.round(this.requestedStart * 1000), Math.round(this.relayTimelineBase * 1000));
    this.nativeControl = native;
    native.setSuppressTimelineReport(this.isLiveStream);
    this.nativeCompleted = false;
    this.sabrSampleStart = -1;
    this.sabrDropBaseline = 0;
    this.rates = NATIVE_PLAYBACK_RATES.slice();
    if (this.rate > 0 && this.rate !== 1) {
      native.setSpeed(this.rate);
    }
    if (!videoOutputEnabled) {
      if (native.isVideoOutputEnabled()) {
        native.setVideoOutput(false);
      }
      if (!this.backgroundVideoOffAt) {
        this.backgroundVideoOffAt = Date.now();
      }
    }
    this.applyVideoFraming();
    this.nativeStartAt = Date.now();
    const sourceKind = this.params?.localPath ? 'local' : standaloneManifest ? 'live' :
      this.initialVideo.shorts ? 'short' : sabr ? 'dash' : 'video';
    this.nativeProgressAt = this.nativeStartAt;
    this.lastNativeProgress = this.relayTimelineBase;
    this.attachNativeMpvHandlers(generation, native, sourceKind, standaloneManifest, sabr);
    this.publishMediaPresentation();
    return true;
  }

  private attachNativeMpvHandlers(generation: number, native: MpvControlPlayer, sourceKind: string,
    standaloneManifest: boolean, sabr: boolean): void {
    native.setPlaybackStateHandler((playing: boolean) => {
      if (generation !== this.generation || this.nativeControl !== native) {
        return;
      }
      if (this.standby) {
        if (playing) {
          native.setPlayingFromSession(false);
        }
        return;
      }
      this.requestedAutoplay = playing;
      this.isPaused = !playing;
      if (playing) {
        const now = Date.now();
        this.nativeProgressAt = now;
        this.nativeStartAt = now;
        this.lastNativeProgress = native.currentTime();
        this.ensurePlaybackPolling();
      } else {
        this.isPlaying = false;
        this.saveCheckpoint(true);
        this.reportYtPlaybackProgress('paused', false);
        if (this.initialVideo.shorts && this.nativeVisible && this.playbackStarted) {
          this.reportShortProgress(this.params?.id ?? this.initialVideo.id, native.currentTime());
        }
        if (this.nativeVisible) {
          this.pausePlayerPolling();
        }
      }
      this.syncSourceWebPower();
      this.syncPipControls();
      this.syncKeepScreenOn();
    });
    native.setStartHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (!this.isLiveStream && this.previousQuality !== undefined &&
          (Math.abs(native.currentTime() - this.requestedStart) > 1.25 ||
          (sabr && this.sabrSource && native.videoHeight() > 0 &&
            !this.sabrSource.matchesDecodedFrame(native.videoHeight(), native.videoAspect())))) {
          this.restorePreviousQuality();
          return;
        }
        this.restartingAudioForSeek = false;
        this.sourceRenderRetries = 0;
        this.backgroundSkipFailures = 0;
        this.nativeVisible = true;
        if (this.standby) {
          if (native.shouldPlay()) {
            native.setPlayingFromSession(false);
          }
          hilog.info(0, 'QtubeShorts', 'Next media buffered');
        } else {
          this.playbackStarted = true;
          this.onPlaybackReady(this.params?.id ?? this.initialVideo.id);
          if (!this.initialVideo.shorts && (!isNativeApiMode() || this.bridgeFallbackWeb)) {
            this.mountDetails();
          }
        }
        if (this.playbackOpenAt > 0) {
          const now = Date.now();
          hilog.info(0, 'QtubeStartup',
            '%{public}s output ready total=%{public}d ms source=%{public}d ms engine=%{public}d ms',
            sourceKind, now - this.playbackOpenAt, this.nativeStartAt - this.playbackOpenAt, now - this.nativeStartAt);
          this.playbackOpenAt = 0;
        }
        this.previousQuality = undefined;
        if (TELEVISION && this.videoControlsVisible) {
          this.showVideoControls();
        }
        if (standaloneManifest || sabr) {
          this.controlPlayer('window.qtubeCommitBackground?.(true)');
        }
        this.syncSourceWebPower();
        this.syncPipControls();
        this.syncKeepScreenOn();
        if (this.standby) {
          this.pausePlayerPolling();
        }
        hilog.info(0x0, 'QtubeRelay', 'libmpv output ready at %{public}d ms, engine startup %{public}d ms',
          Math.round(native.currentTime() * 1000), Date.now() - this.nativeStartAt);
      }
    });
    native.setCompletionHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (this.standby) {
          this.nativeCompleted = true;
          this.isPlaying = false;
          this.isPaused = true;
          return;
        }
        if (this.isLiveStream) {
          this.resumeStalledNativePlayback(0);
        } else {
          this.finishNativePlayback(native);
        }
      }
    });
    native.setFailureHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (this.standby) {
          this.standbyStopped = true;
          this.stopPlayerPolling();
          this.closeRelay();
          this.syncSourceWebPower(true);
          return;
        }
        if (this.params?.localPath) {
          this.stopPlayerPolling();
          this.closeRelay();
          this.backgroundPlayback?.update(false, this.title);
          this.playerError = tr('无法播放此下载', this.uiLocale);
        } else if (sabr) {
          this.fallBackFromSabr();
        } else if (standaloneManifest && !this.nativeVisible) {
          this.nativeControl = undefined;
          this.usingFragments = false;
          this.liveHlsRelay?.close();
          this.liveHlsRelay = undefined;
          this.liveHlsSource?.close();
          this.liveHlsSource = undefined;
          this.liveHlsUrl = '';
          this.playerOpeningAt = Date.now();
          this.syncSourceWebPower();
          hilog.warn(0x0, 'QtubeRelay', 'Live manifest failed; trying collected live media');
        } else if (this.bridgeManifest !== undefined && this.params?.id) {
          if (this.initialVideo.shorts && (this.inBackground || this.systemPip) &&
            !this.nativeVisible && this.backgroundSkipFailures < 2) {
            this.backgroundSkipFailures++;
            hilog.warn(0x0, 'QtubeBridge', 'Background/PiP Short stream error; advancing to next Short (attempt=%{public}d)',
              this.backgroundSkipFailures);
            if (this.onNextShort()) {
              return;
            }
          }
          const resumeAt = this.isLiveStream ? 0 : Math.max(this.requestedStart, native.currentTime());
          const vid = this.params.id;
          const gen = this.generation;
          if (isHardwareDecodeAllowed() && !this.hwdecFallbackForCurrentVideo) {
            this.hwdecFallbackForCurrentVideo = true;
            hilog.warn(0x0, 'QtubeBridge', 'Bridge MPV stream failed with hardware decode; retrying with software decode at %{public}d s',
              Math.round(resumeAt));
            this.stopPlayerPolling();
            this.closeRelay(this.systemPip && this.nativePip !== undefined);
            this.bridgeManifest = undefined;
            this.activeBridgeVideoUrl = '';
            this.activeBridgeAudioUrl = '';
            this.openBridgePlayback(gen, vid, resumeAt, undefined, undefined, false).then((ok: boolean) => {
              if (!ok && gen === this.generation && !this.nativeControl?.isActive()) {
                this.bridgeFallbackWeb = true;
                this.openLink(vid, resumeAt, !this.isPaused);
              }
            });
            return;
          }
          if (!this.retriedNativePlayback) {
            hilog.warn(0x0, 'QtubeBridge', 'Bridge MPV stream failed at %{public}d s; refreshing cloud stream', Math.round(resumeAt));
            this.resumeStalledNativePlayback(resumeAt);
            return;
          }
          if (isBridgeActiveNow() && readBridgeConfigFromStorage().proxyMedia && !this.triedLocalAfterBridgeMediaFail) {
            this.triedLocalAfterBridgeMediaFail = true;
            hilog.warn(0x0, 'QtubeBridge', 'Bridge MPV stream failed after refresh at %{public}d s; trying LocalStreamSolver',
              Math.round(resumeAt));
            this.stopPlayerPolling();
            this.closeRelay(this.systemPip && this.nativePip !== undefined);
            this.bridgeManifest = undefined;
            this.activeBridgeVideoUrl = '';
            this.activeBridgeAudioUrl = '';
            this.openBridgePlayback(gen, vid, resumeAt, undefined, undefined, true, undefined, true).then((ok: boolean) => {
              if (!ok && gen === this.generation && !this.nativeControl?.isActive()) {
                this.bridgeFallbackWeb = true;
                this.openLink(vid, resumeAt, !this.isPaused);
              }
            });
            return;
          }
          hilog.warn(0x0, 'QtubeBridge', 'Bridge MPV stream failed after refresh at %{public}d s; falling back to local engine', Math.round(resumeAt));
          this.bridgeManifest = undefined;
          this.nativeControl = undefined;
          this.usingFragments = false;
          this.bridgeFallbackWeb = true;
          this.openLink(this.params.id, resumeAt, !this.isPaused);
        } else {
          this.resumeStalledNativePlayback(this.isLiveStream ? 0 : Math.max(this.requestedStart, native.currentTime()));
        }
      }
    });
  }

  private failNativePlayback(embedError: number = 0): void {
    const blocked = embedError === 101 || embedError === 150;
    this.embedDenied = this.embedDenied || blocked;
    this.embeddingBlocked = blocked;
    if (this.embeddingBlocked && this.params?.id && !this.firstPartySource && !this.params.kids &&
      AppStorage.get<string>('qtubeMseSource') === 'rolling') {
      this.firstPartySource = true;
      this.supportedQualities = [];
      this.embeddedPlaybackFallback = false;
      if (!this.standby && !this.initialVideo.shorts && !this.detailsMounted) {
        clearTimeout(this.detailsMountTimer);
        this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
      }
      hilog.info(0, TAG, 'Trying top-level watch source in the native player');
      this.openLink(this.params.id, this.requestedStart, this.requestedAutoplay);
      return;
    }
    if (!this.embeddingBlocked && this.restorePreviousQuality()) {
      return;
    }
    // Retry once without the AVC filter so VP9/AV1-only videos and Shorts play natively.
    if (!this.embeddingBlocked && this.preferAvc && !this.triedNonAvcFallback &&
      this.params?.id && !this.params.localPath && embedError !== 100 && embedError !== 153) {
      this.triedNonAvcFallback = true;
      this.preferAvc = false;
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.requestedStart : this.requestedStart;
      hilog.warn(0x0, TAG, 'Retrying native playback without AVC filter, error=%{public}d', embedError);
      this.openLink(this.params.id, position, this.requestedAutoplay);
      return;
    }
    if (!this.embedDenied && !this.embeddingBlocked && this.params?.id && !this.params.localPath && !this.initialVideo.shorts &&
      !this.embeddedPlaybackFallback && embedError !== 100 && embedError !== 153) {
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.requestedStart : this.requestedStart;
      this.embeddedPlaybackFallback = true;
      this.firstPartySource = false;
      this.preferAvc = false;
      this.requestedQuality = 'auto';
      this.stopSystemPip();
      hilog.warn(0x0, TAG, 'Retrying with the embedded player, error=%{public}d', embedError);
      this.openLink(this.params.id, position, this.requestedAutoplay);
      return;
    }
    this.stopPlayerPolling();
    this.closeRelay();
    this.isPlaying = false;
    this.isPaused = false;
    this.backgroundPlayback?.update(false, this.title);
    this.playerError = tr(this.embeddingBlocked ? '发布者已关闭站外播放。' :
      '原生播放器暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
    this.syncSourceWebPower();
    this.syncKeepScreenOn();
    this.showVideoControls();
  }

  private finishNativePlayback(native: NativeControlPlayer | MpvControlPlayer): void {
    const time = native.currentTime();
    const nearEnd = this.duration <= 0 || time + 1.5 >= this.duration ||
      this.relay?.isFinished() === true ||
      (this.bridgeManifest !== undefined && (time + 3.0 >= this.duration ||
        (this.initialVideo.shorts && time >= this.duration * 0.9))) ||
      (this.sabrSource !== undefined && time + 2.5 >= this.duration);
    if (!this.params?.localPath && !nearEnd) {
      this.resumeStalledNativePlayback(time);
      return;
    }
    this.playbackStarted = true;
    this.nativeCompleted = true;
    this.endLongPressSpeed();
    this.finishHorizontalSeek(false);
    if (this.params?.localPath && this.params.id) {
      this.progressStore?.save(this.params.id, this.duration, this.duration).catch(() => {});
      this.playbackTime = this.duration;
      this.setNativePlaying(false);
      this.showVideoControls();
      return;
    }
    this.saveCheckpoint(true);
    this.reportYtPlaybackProgress('paused', true);
    if (this.initialVideo.shorts) {
      this.reportShortProgress(this.params?.id ?? this.initialVideo.id, 0, true, true);
      const willAdvance = this.isAutoplayNextEnabled();
      if (willAdvance && (this.inBackground || this.systemPip)) {
        // Keep the audioPlayback continuous task and AVSession active across background/PiP Short transitions.
        this.backgroundPlayback?.update(true, this.title || 'YouTube', true);
      }
      if (!willAdvance || !this.playNextRecommendation()) {
        this.setNativePlaying(false);
        this.showVideoControls(true);
      }
    } else if (!this.playNextRecommendation()) {
      if (this.duration > 0) {
        this.playbackTime = this.duration;
      }
      this.setNativePlaying(false);
      this.showVideoControls();
    }
  }

  private checkNativePlayback(native: NativeControlPlayer | MpvControlPlayer): boolean {
    const now = Date.now();
    const time = native.currentTime();
    if (this.nativeVisible && time > this.requestedStart + 5) {
      this.retriedNativePlayback = false;
    }
    if (!this.nativeVisible && this.standby && now - this.nativeStartAt >= 16000) {
      hilog.warn(0, 'QtubeShorts', 'Standby preloader timed out before first frame; releasing');
      this.standbyStopped = true;
      this.stopPlayerPolling();
      this.closeRelay();
      this.syncSourceWebPower(true);
      return true;
    }
    const startupGraceMs = this.isLiveStream ? 22000 : (this.initialVideo.shorts ? 10000 : 16000);
    if (!this.nativeVisible && native.shouldPlay() && now - this.nativeStartAt >= startupGraceMs) {
      this.resumeStalledNativePlayback(Math.max(this.requestedStart, time));
      return true;
    }
    if (!this.nativeVisible || !native.shouldPlay() || time > this.lastNativeProgress + 0.1 ||
      time < this.lastNativeProgress || (!this.isLiveStream && this.duration <= 0)) {
      this.lastNativeProgress = time;
      this.nativeProgressAt = now;
      return false;
    }
    const finished = this.relay?.isFinished() === true;
    if (now - this.nativeProgressAt < (finished ? 4500 : 12000)) {
      return false;
    }
    if (this.manualQualityAttempt === this.qualityAttempt && !finished && !this.inBackground &&
      this.bridgeManifest === undefined) {
      return false;
    }
    if (finished && time + 0.85 >= this.duration) {
      const generation = this.generation;
      this.finishNativePlayback(native);
      return generation !== this.generation;
    }
    this.resumeStalledNativePlayback(time);
    return true;
  }

  private handoffToBackgroundSabr(time: number): boolean {
    const bootstrap = this.startupBootstrap;
    if (!bootstrap || this.isLiveStream || this.params?.localPath) {
      return false;
    }
    const targetHeight = bestSabrHeight(bootstrap, this.nativeVideoHeight || 1080);
    if (!targetHeight) {
      return false;
    }
    this.backgroundSabrTried = true;
    const playing = this.nativeControl?.shouldPlay() ?? this.requestedAutoplay;
    this.stopPlayerPolling();
    this.closeRelay(this.systemPip && this.nativePip !== undefined);
    this.startupBootstrap = bootstrap;
    this.requestedStart = Math.max(0, time);
    this.requestedAutoplay = playing;
    this.playerOpeningAt = Date.now();
    this.usingFragments = false;
    hilog.info(0x0, 'QtubeRelay', 'Switching background playback to native SABR %{public}dp at %{public}d ms',
      targetHeight, Math.round(this.requestedStart * 1000));
    this.openSabrPlayback(this.generation, bootstrap, targetHeight);
    this.pollPlayer(this.generation, 0, this.requestedStart, playing, ++this.pollEpoch);
    return true;
  }

  private resumeStalledNativePlayback(time: number): void {
    if (this.restorePreviousQuality()) {
      return;
    }
    hilog.warn(0x0, 'QtubeRelay', 'Native stream stalled at %{public}d of %{public}d',
      Math.floor(time), Math.floor(this.duration));
    if (this.usesNativePlayback()) {
      if (this.bridgeManifest !== undefined && this.params?.id) {
        const vid = this.params.id;
        const gen = this.generation;
        const resumeAt = this.isLiveStream ? 0 : Math.max(0, time);
        if (isHardwareDecodeAllowed() && !this.hwdecFallbackForCurrentVideo) {
          this.hwdecFallbackForCurrentVideo = true;
          hilog.warn(0x0, 'QtubeBridge', 'Bridge stream stalled with hardware decode; retrying with software decode at %{public}d s',
            Math.round(resumeAt));
          this.stopPlayerPolling();
          this.closeRelay(this.systemPip && this.nativePip !== undefined);
          this.bridgeManifest = undefined;
          this.activeBridgeVideoUrl = '';
          this.activeBridgeAudioUrl = '';
          this.openBridgePlayback(gen, vid, resumeAt, undefined, undefined, false).then((ok: boolean) => {
            if (!ok && gen === this.generation && !this.nativeControl?.isActive()) {
              this.bridgeFallbackWeb = true;
              this.openLink(vid, resumeAt, this.requestedAutoplay);
            }
          });
          return;
        }
        if (!this.retriedNativePlayback) {
          this.retriedNativePlayback = true;
          this.stopPlayerPolling();
          this.closeRelay(this.systemPip && this.nativePip !== undefined);
          this.bridgeManifest = undefined;
          this.activeBridgeVideoUrl = '';
          this.activeBridgeAudioUrl = '';
          this.openBridgePlayback(gen, vid, resumeAt, undefined, undefined, true).then((ok: boolean) => {
            if (!ok && gen === this.generation && !this.nativeControl?.isActive()) {
              this.bridgeFallbackWeb = true;
              this.openLink(vid, resumeAt, this.requestedAutoplay);
            }
          });
          return;
        }
        if (isBridgeActiveNow() && readBridgeConfigFromStorage().proxyMedia && !this.triedLocalAfterBridgeMediaFail) {
          this.triedLocalAfterBridgeMediaFail = true;
          hilog.warn(0x0, 'QtubeBridge', 'Bridge stream stalled after refresh at %{public}d s; trying LocalStreamSolver',
            Math.round(resumeAt));
          this.stopPlayerPolling();
          this.closeRelay(this.systemPip && this.nativePip !== undefined);
          this.bridgeManifest = undefined;
          this.activeBridgeVideoUrl = '';
          this.activeBridgeAudioUrl = '';
          this.openBridgePlayback(gen, vid, resumeAt, undefined, undefined, true, undefined, true).then((ok: boolean) => {
            if (!ok && gen === this.generation && !this.nativeControl?.isActive()) {
              this.bridgeFallbackWeb = true;
              this.openLink(vid, resumeAt, this.requestedAutoplay);
            }
          });
          return;
        }
        this.bridgeManifest = undefined;
        this.activeBridgeVideoUrl = '';
        this.activeBridgeAudioUrl = '';
        this.bridgeFallbackWeb = true;
        this.openLink(this.params.id, this.isLiveStream ? 0 : time, this.requestedAutoplay, false);
        return;
      }
      if (this.inBackground && !this.sabrSource && !this.backgroundSabrTried && this.handoffToBackgroundSabr(time)) {
        return;
      }
      if (this.retriedNativePlayback) {
        if (this.sabrSource) {
          this.fallBackFromSabr();
        } else {
          this.failNativePlayback();
        }
      } else {
        const keepAudio = this.inBackground && this.nativeControl?.shouldPlay() === true;
        this.retriedNativePlayback = true;
        this.openLink(this.params?.id || '', this.isLiveStream ? 0 : time, this.requestedAutoplay, keepAudio);
      }
      return;
    }
    const retryNative = this.inBackground && !this.retriedNativePlayback;
    this.retriedNativePlayback = true;
    this.relaySuppressed = !retryNative;
    this.openLink(this.params?.id || '', time, true, retryNative);
    if (!retryNative) {
      this.webRecoveryUntil = Date.now() + 12000;
    }
  }

  private async restoreAudioRelayVideo(generation: number): Promise<boolean> {
    const native = this.nativeControl;
    if (this.inBackground || !this.usingFragments || !this.relay || !native?.isActive() ||
      AppStorage.get<string>('qtubeMseSource') !== 'audio' ||
      AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.readingFragmentsGen >= 0) {
      return false;
    }
    const time = native.currentTime();
    const playing = native.shouldPlay();
    const now = Date.now();
    if (!this.foregroundHandoffAt || now - this.foregroundHandoffAt > 3200) {
      this.foregroundHandoffAt = now;
      const target = Math.min(Math.max(time, this.duration ? this.duration - 0.4 : time), time + (playing ? 0.7 : 0));
      await WebPowerCoordinator.runJs(this.controller, 'window.qtubePrepareForeground?.(' + target + ',' + playing + ')');
    }
    const restored = await WebPowerCoordinator.runJsExt(this.controller,
      'window.qtubeCommitForeground?.(' + time + ',' + playing + ') ?? false');
    if (generation !== this.generation || this.inBackground || !restored.getBoolean()) {
      return false;
    }
    this.usingFragments = false;
    this.foregroundHandoffAt = 0;
    this.closeRelay();
    hilog.info(0x0, 'QtubeRelay', 'Foreground handoff resumed at seconds=%{public}d', Math.floor(time));
    return true;
  }

  private closeRelayForReuse(): void {
    this.readingFragmentsGen = -1;
    this.sabrSource?.close();
    this.sabrSource = undefined;
    this.sabrManifestUrl = '';
    this.sabrHardware = false;
    this.cancelQualityStage();
    this.liveContinuityBase = 0;
    this.startupBootstrap = undefined;
    this.sabrSampleStart = -1;
    const relay = this.relay;
    const liveRelay = this.liveHlsRelay;
    const liveSource = this.liveHlsSource;
    this.relay = undefined;
    this.liveHlsRelay = undefined;
    this.liveHlsSource = undefined;
    this.liveHlsUrl = '';
    this.liveDvrAvailable = false;
    this.liveEdge = 0;
    this.liveAtEdge = true;
    this.liveDvrBase = 0;
    this.relayUrl = '';
    this.relayTimelineBase = 0;
    relay?.close();
    liveRelay?.close();
    liveSource?.close();
  }

  private closeRelay(keepPip: boolean = false): void {
    this.readingFragmentsGen = -1;
    this.usingFragments = false;
    this.nativeVisible = false;
    this.sabrSource?.close();
    this.sabrSource = undefined;
    this.sabrManifestUrl = '';
    this.sabrHardware = false;
    this.cancelQualityStage();
    if (!keepPip) {
      this.alternateSurfaceActive = false;
      const pip = this.nativePip;
      this.nativePip = undefined;
      if (pip || this.navigation.owner === this.watchOwnerId) {
        this.systemPip = false;
      }
      if (pip) {
        pip.off('controlEvent');
        pip.off('stateChange');
        pip.stopPiP().catch(() => {});
      }
    }
    this.liveContinuityBase = 0;
    this.startupBootstrap = undefined;
    this.sabrSampleStart = -1;
    const relay = this.relay;
    const liveRelay = this.liveHlsRelay;
    const liveSource = this.liveHlsSource;
    this.relay = undefined;
    this.liveHlsRelay = undefined;
    this.liveHlsSource = undefined;
    this.liveHlsUrl = '';
    this.liveDvrAvailable = false;
    this.liveEdge = 0;
    this.liveAtEdge = true;
    this.liveDvrBase = 0;
    this.relayUrl = '';
    this.relayTimelineBase = 0;
    const native = this.nativeControl;
    this.nativeControl = undefined;
    native?.release();
    relay?.close();
    liveRelay?.close();
    liveSource?.close();
  }

  private async readFragmentBytes(object: string, size: number, generation: number,
    controller: webview.WebviewController = this.playbackSourceController()): Promise<Uint8Array> {
    const bytes = new Uint8Array(size);
    let offset = 0;
    while (offset < size && generation === this.generation) {
      const length = Math.min(this.fragmentBridgeChunkSize, size - offset);
      try {
        const result = await WebPowerCoordinator.runJsExt(controller, object + '.read(' + offset + ',' + length + ')');
        if (generation !== this.generation) {
          return bytes;
        }
        const part = new Uint8Array(result.getArrayBuffer());
        if (part.length !== length) {
          throw new Error('Incomplete fragment transfer');
        }
        bytes.set(part, offset);
        offset += length;
      } catch (error) {
        if (generation !== this.generation) {
          return bytes;
        }
        if (length <= FRAGMENT_BRIDGE_FALLBACK_SIZE) {
          throw new Error(String(error));
        }
        // Some ArkWeb versions limit the size of a single JavaScript result.
        this.fragmentBridgeChunkSize = FRAGMENT_BRIDGE_FALLBACK_SIZE;
        hilog.info(0, 'QtubeStartup', 'Using smaller ArkWeb media transfers');
      }
    }
    return bytes;
  }

  private async feedRollingPlayback(generation: number, duration: number): Promise<void> {
    if (this.readingFragmentsGen === generation || this.relaySuppressed || (!duration && !this.isLiveStream)) {
      return;
    }
    this.readingFragmentsGen = generation;
    const sourceController = this.playbackSourceController();
    const startupRunway = this.standby ? 4 : 2;
    try {
      for (let n = 0; n < 6 && generation === this.generation; n++) {
        const reply = await WebPowerCoordinator.runJs(sourceController,
          'JSON.stringify(window.qtubeRollingProbe?.next(' + duration + ') ?? [])');
        if (generation !== this.generation) {
          return;
        }
        const body = reply.startsWith('"') ? JSON.parse(reply) as string : reply;
        const packet = JSON.parse(body) as Array<number | boolean>;
        const size = Number(packet[0]);
        if (size === 0 && packet[3] === true && this.relay) {
          this.relay.finish();
          await WebPowerCoordinator.runJs(sourceController, 'window.qtubeRollingProbe?.commit()');
          this.syncSourceWebPower();
          break;
        }
        const maximumPacketSize = TELEVISION ? 32 * 1024 * 1024 : 12 * 1024 * 1024;
        if (!Number.isInteger(size) || size <= 0 || size > maximumPacketSize) {
          break;
        }
        const init = packet[2] === true;
        const discontinuity = packet[8] === true;
        const bytes = await this.readFragmentBytes('window.qtubeRollingProbe', size, generation, sourceController);
        if (generation !== this.generation) {
          return;
        }
        let appendedOk = true;
        if (init && discontinuity && this.relay) {
          this.relay.setDiscontinuityInit(bytes);
        } else if (init) {
          hilog.info(0x0, 'QtubeRelay', 'Opening stream for initialization bytes=%{public}d', size);
          const context = this.getUIContext().getHostContext();
          const relay = new FragmentPlaylist(this.usesNativePlayback() && !this.isLiveStream ? context?.cacheDir : undefined);
          let openedUrl = '';
          try {
            openedUrl = await relay.open();
          } catch (error) {
            relay.close();
            throw new Error(String(error));
          }
          if (generation !== this.generation) {
            relay.close();
            return;
          }
          if (this.relay && this.nativeControl?.isActive() && !this.sabrSource && !this.liveHlsRelay) {
            const oldNative = this.nativeControl;
            this.nativeControl = undefined;
            this.nativeVisible = false;
            this.usingFragments = false;
            oldNative.release();
          }
          this.relay?.close();
          this.relay = relay;
          this.relayUrl = openedUrl;
          relay.setInit(bytes, Number(packet[5]) || 0);
          hilog.info(0x0, 'QtubeRelay', 'Loopback stream opened');
        } else if (this.relay) {
          appendedOk = await this.relay.append(bytes, Number(packet[1]), packet[3] === true);
          if (generation !== this.generation) {
            return;
          }
          if (this.usesNativePlayback() && (Math.abs(Number(packet[6])) > 0.04 || Math.abs(Number(packet[7])) > 0.04)) {
            hilog.warn(0x0, 'QtubeRelay', 'Fragment gap video=%{public}d ms audio=%{public}d ms',
              Math.round(Number(packet[6]) * 1000), Math.round(Number(packet[7]) * 1000));
          }
          if (packet[4] === true) {
            hilog.info(0x0, 'QtubeRelay', 'Published audio-only fragment');
          }
        } else {
          appendedOk = false;
        }
        if (!appendedOk) {
          break;
        }
        await WebPowerCoordinator.runJs(sourceController, 'window.qtubeRollingProbe?.commit()');
        const canStartSurface = !this.isLiveStream && this.usesNativePlayback() && !this.usingFragments && !!this.nativeSurfaceId;
        if (canStartSurface && this.relay?.hasStartupNear(this.requestedStart, startupRunway, duration)) {
          // Start playback as soon as there is enough data. The next poll drains the remaining fragments.
          break;
        }
      }
      if (generation !== this.generation || !this.relay) {
        return;
      }
      const canStartNow = !this.isLiveStream && this.usesNativePlayback() && !this.usingFragments && !!this.nativeSurfaceId;
      let readyToIdleSource = false;
      if (canStartNow && this.relay.hasStartupNear(this.requestedStart, startupRunway, duration)) {
        if (this.sabrSource) {
          if (this.previousQuality !== undefined || Date.now() - this.playerOpeningAt < PREFERRED_STREAM_HEAD_START_MS) {
            return;
          }
          this.useBufferedStartup();
        }
        readyToIdleSource = true;
      }
      await this.startAudioHandoff(generation);
      if (readyToIdleSource && generation === this.generation && this.usingFragments && this.nativeControl?.isActive()) {
        await WebPowerCoordinator.runJs(sourceController, 'window.qtubeIdleSource?.()');
        if (this.standby) {
          hilog.info(0, 'QtubeShorts', 'Next source has startup fragments');
        }
      }
      const native = this.nativeControl;
      const mode = AppStorage.get<string>('qtubeMseSource');
      if (generation === this.generation && !this.isLiveStream && this.usingFragments &&
        (mode === 'rolling' ? native?.shouldPlay() : native?.isPlaying()) &&
        (mode === 'rolling' ? this.nativeVisible :
          AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.inBackground)) {
        await WebPowerCoordinator.runJs(sourceController, 'window.qtubeRollingProbe?.requestMore(' +
          (native?.currentTime() ?? 0) + ',' + duration + ')');
      }
    } catch (error) {
      hilog.warn(0x0, 'QtubeRelay', 'Fragment feed error %{public}s', String(error));
    } finally {
      if (this.readingFragmentsGen === generation) {
        this.readingFragmentsGen = -1;
      }
    }
  }

  private async tryFragmentPlayback(generation: number): Promise<void> {
    if (!AppStorage.get<string>('qtubeMseSource') || this.readingFragmentsGen === generation || this.usingFragments) {
      return;
    }
    this.readingFragmentsGen = generation;
    try {
      const size = (await WebPowerCoordinator.runJsExt(this.controller, 'window.qtubeFragmentProbe?.prepare() || 0')).getNumber();
      if (!Number.isInteger(size) || size <= 0 || size > 24 * 1024 * 1024) {
        return;
      }
      const merged = await this.readFragmentBytes('window.qtubeFragmentProbe', size, generation, this.controller);
      if (generation === this.generation) {
        this.usingFragments = true;
        this.pendingFragments = merged;
        this.backgroundPlayback?.update(false, this.title);
        hilog.info(0x0, 'QtubeTakeover', 'Assembled MP4 in app bytes=%{public}d mode=%{public}s', size,
          AppStorage.get<string>('qtubeMseSource') ?? '');
        this.controller.loadData(fragmentPlayerPage(), 'text/html', 'UTF-8',
          'https://com.cex.qtube/fragment-player', 'https://com.cex.qtube/fragment-player');
      }
    } catch (error) {
      hilog.warn(0x0, 'QtubeTakeover', 'Fragment transfer failed %{public}s', (error as Error).message);
    } finally {
      if (this.readingFragmentsGen === generation) {
        this.readingFragmentsGen = -1;
      }
    }
  }

  private openNextVideo(): void {
    if (this.initialVideo.shorts) {
      this.onNextShort();
    } else if (this.hasQueuedVideo) {
      this.onQueuedVideo();
    } else {
      const next = this.related.find(video => video.id !== this.params?.id);
      if (next) {
        this.openRelated(next);
      }
    }
  }

  private hasNextVideo(): boolean {
    return this.initialVideo.shorts || this.hasQueuedVideo || this.related.some(video => video.id !== this.params?.id);
  }

  private isAutoplayNextEnabled(): boolean {
    return AppStorage.get<boolean>(AUTOPLAY_NEXT_KEY) !== false;
  }

  private playNextRecommendation(): boolean {
    if (!this.isAutoplayNextEnabled() || this.nextStarted || !this.playbackStarted || this.isLiveStream || this.params?.localPath) {
      return false;
    }
    if (this.initialVideo.shorts) {
      this.nextStarted = this.onNextShort();
      return this.nextStarted;
    }
    if (this.hasQueuedVideo) {
      this.nextStarted = true;
      this.onQueuedVideo();
      return true;
    }
    const current = this.params?.id;
    const next = this.related.find(video => video.id !== current);
    if (!next) {
      // In background audio mode with Cloud Bridge, fetch related videos on demand if they weren't loaded yet.
      if (current && isNativeApiMode() && !this.bridgeFallbackWeb) {
        const gen = this.generation;
        this.nextStarted = true;
        this.loadDetailsViaBridge(gen, current).then((ok: boolean) => {
          if (gen !== this.generation || this.params?.id !== current) {
            return;
          }
          const fetchedNext = ok ? this.related.find(video => video.id !== current) : undefined;
          if (fetchedNext) {
            hilog.warn(0x0, 'QtubeBridge', 'Background auto-next fetched recommendation id=%{public}s', fetchedNext.id);
            this.onOpenRelated({ id: fetchedNext.id, title: fetchedNext.title, kids: false }, this.systemPip || this.inBackground);
          } else {
            this.nextStarted = false;
          }
        }).catch(() => {
          if (gen === this.generation) {
            this.nextStarted = false;
          }
        });
        return true;
      }
      return false;
    }
    this.nextStarted = true;
    hilog.info(0x0, 'QtubeRelay', 'Autoplaying next recommendation (bg=%{public}s)', this.inBackground ? '1' : '0');
    this.onOpenRelated({ id: next.id, title: next.title, kids: false }, this.systemPip || this.inBackground);
    return true;
  }

  private async openLiveHls(generation: number): Promise<void> {
    this.triedLiveManifest = true;
    const desired = STREAM_QUALITIES.find(option => option.value === this.activeQualityPreference());
    const targetHeight = this.activeQualityPreference() === 'auto' ? Number.MAX_SAFE_INTEGER :
      Number.parseInt(desired?.label || '1080');
    const maxHeight = this.initialQualityPending ? Math.min(720, targetHeight) : targetHeight;
    const source = new LiveHlsSource(this.liveManifest, maxHeight, this.livePlayerScript);
    this.liveHlsSource = source;
    await this.openLiveRelay(generation, source);
  }

  private async openLiveRelay(generation: number, live: LiveHlsSource): Promise<void> {
    const relay = new FragmentPlaylist(undefined, live);
    this.liveHlsRelay = relay;
    try {
      const source = await relay.open();
      if (generation === this.generation && this.liveHlsRelay === relay && source && !this.nativeControl?.isActive()) {
        this.liveHlsUrl = source;
        this.usingFragments = this.startSurfacePlayback(generation, source);
        if (this.usingFragments) {
          return;
        }
      }
    } catch (_) {
      hilog.warn(0x0, 'QtubeRelay', 'Could not start the live HLS relay');
    }
    if (this.liveHlsRelay === relay) {
      this.liveHlsRelay = undefined;
    }
    relay.close();
    this.syncSourceWebPower();
  }

  private seekLive(value: number, forceReopenLiveEdge: boolean = false): void {
    const live = this.liveHlsSource;
    if (!this.liveHlsRelay || !live || (!live.canSeek() && !forceReopenLiveEdge) || !Number.isFinite(value)) {
      return;
    }
    const native = this.nativeControl;
    this.requestedAutoplay = native?.shouldPlay() ?? this.requestedAutoplay;
    this.nativeControl = undefined;
    this.nativeVisible = false;
    this.isWaitingToPlay = this.requestedAutoplay;
    this.liveHlsRelay.close();
    native?.release();
    this.flipSurfaceIfSafe();
    this.cancelQualityStage();
    this.liveContinuityBase = 0;
    this.playerOpeningAt = Date.now();
    if (live.canSeek()) {
      this.liveDvrBase = live.seek(forceReopenLiveEdge ? live.edge() : value);
      this.liveAtEdge = live.entryFile() === 'live.m3u8';
    } else {
      live.resetLiveAnchor();
      this.liveDvrBase = 0;
      this.liveAtEdge = true;
    }
    this.playbackTime = this.liveDvrBase;
    this.openLiveRelay(this.generation, live);
    if (this.timer < 0 && this.pollInFlightEpoch !== this.pollEpoch) {
      this.pollPlayer(this.generation, 0, 0, this.requestedAutoplay, ++this.pollEpoch);
    }
  }

  private async pollPlayer(generation: number, attempt: number, start: number, autoplay: boolean,
    epoch: number = this.pollEpoch): Promise<void> {
    this.timer = -1;
    if (generation !== this.generation || epoch !== this.pollEpoch) {
      return;
    }
    this.pollInFlightEpoch = epoch;
    let sample: PlayerState | undefined = undefined;
    let waitForSabr = false;
    const now = Date.now();
    const pollDelta = this.lastPollAt > 0 ? Math.min(2000, Math.max(0, now - this.lastPollAt)) : 0;
    this.lastPollAt = now;
    try {
      await this.restoreAudioRelayVideo(generation);
      if (generation !== this.generation || epoch !== this.pollEpoch) {
        return;
      }
      const bridgeMode = this.bridgeManifest !== undefined || (this.shouldUseBridgeMedia() && !this.bridgeFallbackWeb);
      const startupMetadataNeeded = !bridgeMode && !this.inBackground && !this.sourceWebSleeping &&
        !this.sabrSource && !this.liveHlsRelay &&
        now - this.playerOpeningAt < 15000 &&
        (!this.startupBootstrap || this.supportedQualities.length === 0) &&
        (!this.nativeVisible || attempt % 4 === 0);
      const skipWebStateRead = bridgeMode || (this.usesNativePlayback() && this.nativeVisible && this.nativeControl?.isActive() === true &&
        !startupMetadataNeeded &&
        (this.sourceWebSleeping || this.sabrSource !== undefined || this.liveHlsRelay !== undefined ||
          this.relay?.isFinished() === true || !this.nativeControl.shouldPlay() ||
          (!this.isLiveStream && this.duration > 0 && (this.inBackground || this.supportedQualities.length > 0))));
      if (!skipWebStateRead) {
        try {
          const sourceId = JSON.stringify(this.params?.id || '');
          const read = this.firstPartySource ?
            '((location.origin === "https://www.youtube.com" || location.origin === "https://m.youtube.com") && location.pathname === "/watch" && ' +
            'window.videoLinkPlayer?.sourceId === ' + sourceId + ') ? ' +
            READ_PLAYER + ' : "null"' : READ_PLAYER;
          sample = decodePlayer(await WebPowerCoordinator.runJs(this.playbackSourceController(), read));
        } catch (_) {
          // ArkWeb can reject/time out between navigations; keep the native playback state machine running.
          sample = undefined;
        }
        if (generation !== this.generation || epoch !== this.pollEpoch) {
          return;
        }
      }
      if (sample?.isLive) {
        this.isLiveStream = true;
      }
      if (sample?.adShowing && !this.nativeVisible && this.adElapsedMs < 45000 && pollDelta > 0) {
        this.adElapsedMs += pollDelta;
        this.playerOpeningAt += pollDelta;
      }
      if (sample?.livePlayerScript) {
        this.livePlayerScript = sample.livePlayerScript;
      }
      if (!this.isLiveStream && this.nativeVisible && !this.standby && !this.liveScriptPrewarmed && this.livePlayerScript) {
        this.liveScriptPrewarmed = true;
        LiveHlsSource.prewarm(this.livePlayerScript).catch(() => {});
      }
      if (sample?.liveManifest?.startsWith('https://manifest.googlevideo.com/api/manifest/hls_')) {
        this.liveManifest = sample.liveManifest;
      }
      if (this.usesNativePlayback() && this.liveManifest && !this.triedLiveManifest &&
        !this.nativeControl?.isActive() && this.nativeSurfaceId) {
        this.openLiveHls(generation);
      }
      const preference = this.activeQualityPreference();
      const canUseSabr = this.usesSabr() && !this.isLiveStream;
      const highResolution = canUseSabr && !this.initialQualityPending ?
        SABR_QUALITY_HEIGHT[preference] || 0 : 0;
      waitForSabr = highResolution > 0;
      const canPreferHdr = canUseSabr && !this.initialQualityPending &&
        !this.sabrHdrFallback && (preference === DEFAULT_QUALITY || preference === 'auto');
      if (canUseSabr && sample?.sabrBootstrap) {
        let bootstrap: SabrBootstrap | undefined = undefined;
        try {
          bootstrap = await this.readSabrBootstrap(this.playbackSourceController(), this.params?.id || '');
        } catch (_) {
          bootstrap = undefined;
        }
        // qtubeTakeSabrBootstrap() is destructive: persist bootstrap whenever generation still matches,
        // even if pollEpoch bumped concurrently.
        if (generation !== this.generation) {
          return;
        }
        if (bootstrap) {
          this.sabrOptions = sabrQualities(bootstrap);
          this.startupBootstrap = bootstrap;
          hilog.info(0x0, 'QtubeTvFormats', 'Native quality options %{public}s requested %{public}d',
            this.sabrOptions.join(','), highResolution);
        }
        if (epoch !== this.pollEpoch) {
          return;
        }
        if (bootstrap && !this.sabrSource && !this.nativeControl?.isActive()) {
          if (highResolution && this.sabrOptions.includes(preference)) {
            this.openSabrPlayback(generation, bootstrap, highResolution);
          } else if (highResolution) {
            // A configured UHD preference must not reject an ordinary HD or SD capture.
            waitForSabr = false;
            this.requestedQuality = 'auto';
            this.previousQuality = undefined;
            await WebPowerCoordinator.runJs(this.playbackSourceController(),
              'window.qtubeRequestedVideoHeight = 0').catch(() => {});
          } else if (canPreferHdr && hasSabrHdr(bootstrap, 1080)) {
            this.openSabrPlayback(generation, bootstrap, 1080, true);
          }
        }
      }
      if (generation !== this.generation || epoch !== this.pollEpoch) {
        return;
      }
      const mode = AppStorage.get<string>('qtubeMseSource');
      const elapsed = Date.now() - this.playerOpeningAt;
      const waitingForPreferredStream = this.sabrSource &&
        (this.previousQuality !== undefined || this.nativeControl?.isActive() || elapsed < PREFERRED_STREAM_HEAD_START_MS);
      if (waitingForPreferredStream && this.nativeControl?.isActive()) {
        if (this.nativeVisible) {
          this.sabrSource?.updatePosition(this.nativeControl.currentTime());
        }
      } else if (!bridgeMode && !this.embeddedPlaybackFallback && (mode === 'rolling' || mode === 'audio')) {
        if ((!this.foregroundHandoffAt || this.inBackground) && !this.liveHlsRelay &&
          (!this.nativeVisible || !this.nativeControl?.isActive() || this.nativeControl.shouldPlay())) {
          if (this.relay?.isFinished() === true) {
            if (!this.usingFragments && !this.sabrSource && !this.nativeControl?.isActive()) {
              this.startAudioHandoff(generation);
            }
          } else {
            this.feedRollingPlayback(generation, this.isLiveStream ? 0 :
              ((!sample?.adShowing ? sample?.duration : 0) || this.duration));
          }
        }
      } else if (!bridgeMode && !this.embeddedPlaybackFallback && attempt % 4 === 0) {
        this.tryFragmentPlayback(generation);
      }
      if (!this.usesNativePlayback() && this.preferAvc && !this.usingFragments && (sample?.error === 5 ||
        (autoplay && attempt >= 26 && sample?.state === 3 && sample.seconds === 0))) {
        hilog.info(0x0, TAG, 'AVC startup unavailable; using default codecs');
        this.preferAvc = false;
        this.openLink(this.params?.id || '', start, autoplay);
        return;
      }
      const liveHeights = this.isLiveStream && this.liveHlsSource ? this.liveHlsSource.availableHeights() : [];
      if (sample?.qualities?.length || this.sabrOptions.length || liveHeights.length) {
        const levels = sample?.qualities ?? [];
        const options = STREAM_QUALITIES.filter(option => {
          if (liveHeights.length > 0) {
            const h = Number.parseInt(option.label);
            return liveHeights.includes(h);
          }
          return this.sabrOptions.includes(option.value) ||
            (levels.includes(option.value) && (!this.firstPartySource || !SABR_QUALITY_HEIGHT[option.value]));
        });
        if (options.map(option => option.value).join(',') !== this.supportedQualities.map(option => option.value).join(',')) {
          this.supportedQualities = options;
          if (!this.nativeVisible && this.requestedQuality && this.requestedQuality !== 'auto' &&
            options.length > 0 && !options.some(option => option.value === this.requestedQuality)) {
            WebPowerCoordinator.runJs(this.playbackSourceController(),
              'window.qtubeRequestedVideoHeight = 0').catch(() => {});
          }
        }
      }
      if (sample?.formatSummary && sample.formatSummary !== this.tvFormatSummary) {
        this.tvFormatSummary = sample.formatSummary;
        hilog.info(0x0, 'QtubeTvFormats', '%{public}s', sample.formatSummary);
      }
      if (this.usesNativePlayback()) {
        if (sample?.error && !this.nativeControl?.isActive() && !this.sabrSource) {
          hilog.warn(0x0, TAG, 'Embedded media error %{public}d before native startup', sample.error);
          this.failNativePlayback(sample.error);
          return;
        }
        if (!this.isLiveStream && !sample?.adShowing && sample?.duration) {
          this.duration = sample.duration;
        }
        const native = this.nativeControl;
        if (native?.isActive()) {
          if (this.checkNativePlayback(native)) {
            return;
          }
          this.playerReady = true;
          if (native instanceof MpvControlPlayer) {
            if (this.reduceUnstableQuality(native)) {
              return;
            }
            this.nativeVideoHeight = native.videoHeight();
            this.nativeHdrOutput = native.isHdrOutput();
            if (this.tryInitialQualityUpgrade(native)) {
              return;
            }
            const aspect = native.videoAspect();
            if (aspect > 0 && Number.isFinite(aspect)) {
              this.videoAspectKnown = true;
              if (Math.abs(this.videoAspect - aspect) > 0.001) {
                this.videoAspect = aspect;
              }
            }
            if (this.initialVideo.shorts) {
              this.applyVideoFraming();
            }
          }
          this.isPlaying = native.isPlaying();
          const paused = !native.shouldPlay();
          if (paused && !this.isPaused) {
            this.showVideoControls();
          }
          this.isPaused = paused;
          this.syncKeepScreenOn();
          this.syncPipControls();
          this.isWaitingToPlay = !this.nativeVisible && !paused;
          this.playbackStarted = this.playbackStarted || this.nativeVisible;
          let currentClock = 0;
          if (this.isLiveStream && this.liveHlsSource?.canSeek() && this.liveHlsRelay) {
            this.liveDvrAvailable = true;
            this.liveEdge = this.liveHlsSource.edge();
            currentClock = this.liveAtEdge ? this.liveEdge :
              Math.min(this.liveEdge, this.liveDvrBase + native.currentTime());
            this.backgroundPlayback?.reportTimeline(currentClock, this.liveEdge, this.rate, true);
          } else {
            currentClock = this.nativeVisible ? native.currentTime() : this.requestedStart;
            this.backgroundPlayback?.reportTimeline(currentClock, this.duration, this.rate, this.isLiveStream);
          }
          if (this.videoControlsVisible || this.dragging ||
            (!this.inBackground && Math.abs(currentClock - this.playbackTime) >= 1.0) ||
            Math.abs(currentClock - this.playbackTime) >= 2.5) {
            this.playbackTime = currentClock;
          }
          if (this.nativeVisible && native.isPlaying()) {
            this.recordWatch();
            this.saveCheckpoint();
            this.reportYtPlaybackProgress('playing', false);
            if (this.initialVideo.shorts && !this.standby && this.playbackStarted) {
              this.reportShortProgress(this.params?.id ?? this.initialVideo.id, currentClock);
            }
          }
        } else {
          const openTimeout = this.liveHlsRelay ? 14000 : ((this.previousQuality !== undefined || this.firstPartySource) ? 15000 : 8500);
          if (Date.now() - this.playerOpeningAt >= openTimeout) {
            if (this.liveHlsRelay) {
              hilog.warn(0x0, 'QtubeRelay', 'Live HLS open timed out; falling back');
              this.liveHlsRelay.close();
              this.liveHlsRelay = undefined;
              this.liveHlsSource?.close();
              this.liveHlsSource = undefined;
              this.liveHlsUrl = '';
              this.playerOpeningAt = Date.now();
              this.syncSourceWebPower();
            } else if (waitForSabr || this.sabrSource) {
              this.fallBackFromSabr();
              return;
            } else {
              this.failNativePlayback();
              return;
            }
          }
        }
        this.syncSourceWebPower();
        if (this.nativeVisible && native?.isActive() &&
          (this.standby || (!native.shouldPlay() && !native.isPlaying()))) {
          // Zero timer wakeups while native playback is paused or buffered in standby.
          return;
        }
        const interval = !this.nativeVisible ? 100 :
          (this.inBackground && !this.systemPip ?
            (this.sabrSource || this.liveHlsRelay || this.relay?.isFinished() ? 1500 : 1000) : 500);
        this.scheduleTimer(() => this.pollPlayer(generation, attempt + 1, start, autoplay, epoch), interval);
        return;
      }
      if (sample?.error === 153) {
        this.fallbackPlayer(start, autoplay);
        return;
      }
      if (sample?.error === 101 || sample?.error === 150) {
        this.failNativePlayback(sample.error);
        return;
      }
      if (sample && sample.error && this.usingFragments && this.relay) {
        this.relaySuppressed = true;
        this.openLink(this.params?.id || '', this.playbackTime);
        return;
      }
      if (sample && sample.error) {
        this.isPlaying = false;
        this.backgroundPlayback?.update(false, this.title);
        this.playerError = tr('YouTube 暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
        this.syncSourceWebPower();
        this.syncKeepScreenOn();
        return;
      }
      if (sample) {
        this.updatePictureInPicture(sample);
      }
      const native = this.nativeControl;
      if (native?.isActive() && this.checkNativePlayback(native)) {
        return;
      }
      if (sample && this.relay && this.usingFragments && native?.isActive() &&
        (mode === 'rolling' ? this.nativeVisible : native.isPlaying())) {
        sample.ready = true;
        sample.state = native.isPlaying() ? 1 : native.shouldPlay() ? 3 : 2;
        sample.seconds = native.currentTime();
      }
      if (sample?.ready) {
        if (this.webRecoveryUntil) {
          if (sample.state === 1 || Date.now() >= this.webRecoveryUntil) {
            if (sample.state === 1) {
              hilog.info(0x0, 'QtubeRelay', 'Web recovery playing at %{public}d', Math.floor(sample.seconds));
            }
            this.webRecoveryUntil = 0;
          } else if (!this.inBackground && attempt % 3 === 0 && sample.state !== 3) {
            this.controlPlayer('window.videoLinkPlayer?.setPlaying(true)');
          }
        }
        this.backgroundPlayback?.reportTimeline(sample.seconds, sample.duration, sample.rate, this.isLiveStream);
        if (sample.state === 1 && sample.seconds > 0) {
          this.playbackStarted = true;
          this.recordWatch();
          this.saveCheckpoint();
          this.reportYtPlaybackProgress('playing', false);
        }
        if (sample.state === 0 && this.playNextRecommendation()) {
          return;
        }
        this.playerReady = true;
        this.sourceRenderRetries = 0;
        let webPausePending = false;
        if (this.webPauseUntil > 0) {
          if (sample.state === 2 || Date.now() >= this.webPauseUntil) {
            this.webPauseUntil = 0;
          } else {
            webPausePending = true;
          }
        }
        this.isPlaying = !webPausePending && (sample.state === 1 || sample.state === 3);
        this.syncKeepScreenOn();
        const keepingAudioTask = this.restartingAudioForSeek || (this.relay && (this.usingFragments ||
          (mode === 'audio' && AppStorage.get<boolean>('qtubeInBackground') === true &&
            this.backgroundHandoffRequested && !this.systemPip && !this.minimized)));
        const webPlaying = this.isPlaying && (sample.state === 1 || sample.seconds > 0);
        if (!this.nativeControl?.isActive() && !keepingAudioTask && !webPausePending &&
          (webPlaying || (!this.resuming && !(this.isPaused && BackgroundPlayback.isFocusHeld())))) {
          this.backgroundPlayback?.update(webPlaying, this.title || 'YouTube');
        }
        if (sample.state === 2 && !this.isPaused && !this.officialControls) {
          this.showVideoControls();
        }
        this.isPaused = webPausePending || sample.state === 2;
        this.isWaitingToPlay = sample.state <= 0 || sample.state === 5;
        if (this.resuming && (this.isPlaying || Date.now() >= this.resumeUntil)) {
          this.resuming = false;
        }
        if (!sample.adShowing && sample.duration > 0) {
          this.duration = sample.duration;
        }
        if (!this.longPressSpeedActive) {
          this.rate = sample.rate;
        }
        this.captionSize = sample.captionSize;
        if (this.rates.join(',') !== sample.rates.join(',')) {
          this.rates = sample.rates;
        }
        if (Date.now() >= this.pendingSeekUntil) {
          this.playbackTime = sample.seconds;
        }
      }
    } catch (_) {
      // The document can be between navigations.
    } finally {
      if (this.pollInFlightEpoch === epoch) {
        this.pollInFlightEpoch = -1;
      }
    }
    if (generation === this.generation && epoch === this.pollEpoch) {
      this.syncSourceWebPower();
      if (this.usesNativePlayback()) {
        if (!this.nativeControl?.isActive() &&
          Date.now() - this.playerOpeningAt >= ((this.previousQuality !== undefined || this.firstPartySource) ? 15000 : 8500)) {
          if (waitForSabr || this.sabrSource) {
            this.fallBackFromSabr();
          } else {
            this.failNativePlayback();
          }
          return;
        }
        const interval = !this.nativeVisible ? 100 : (this.inBackground && !this.systemPip ? 1000 : 500);
        this.scheduleTimer(() => this.pollPlayer(generation, attempt + 1, start, autoplay, epoch), interval);
        return;
      }
      if (!this.playerReady && attempt >= 20) {
        this.fallbackPlayer(start, autoplay);
      } else if (this.inBackground && !this.systemPip && this.playerReady &&
        !this.isPlaying && !this.resuming && !this.usingFragments) {
        // Zero timer wakeups while embedded fallback playback is paused/idle/ended in the background.
        return;
      } else {
        const interval = this.inBackground && !this.systemPip ? 1000 : 500;
        this.scheduleTimer(() => this.pollPlayer(generation, attempt + 1, start, autoplay, epoch), interval);
      }
    }
  }

  private startupQuality(): string {
    const desired = this.activeQualityPreference();
    const index = STREAM_QUALITIES.findIndex(option => option.value === desired);
    const defaultIndex = STREAM_QUALITIES.findIndex(option => option.value === DEFAULT_QUALITY);
    return index > defaultIndex ? desired : DEFAULT_QUALITY;
  }

  private tryInitialQualityUpgrade(native: MpvControlPlayer): boolean {
    if (this.bridgeManifest || !this.initialQualityPending || !this.nativeVisible || !native.isPlaying() || this.standby ||
      this.systemPip || this.inBackground || this.nativeVideoHeight <= 0) {
      return false;
    }
    const currentHeight = nominalQualityHeight(this.nativeVideoHeight, native.videoAspect());
    const position = native.currentTime();
    if (this.isLiveStream) {
      const current = this.liveHlsSource;
      const desired = this.activeQualityPreference();
      const target = desired === 'auto' ? Number.MAX_SAFE_INTEGER :
        Number.parseInt(STREAM_QUALITIES.find(option => option.value === desired)?.label || '1080');
      if (current && this.liveAtEdge && target > currentHeight && position >= 1.5) {
        this.initialQualityPending = false;
        this.prepareLiveUpgrade(this.generation, native, target);
      }
      return false;
    }
    // Let the first stream establish a stable clock before attempting an upgrade.
    if (position - this.requestedStart < 1.5 || this.duration - position <= 8) {
      return false;
    }
    const preference = this.activeQualityPreference();
    const option = preference === 'auto' ? this.supportedQualities[0] :
      this.supportedQualities.find(quality => quality.value === preference) ??
      this.supportedQualities.find(quality => Number.parseInt(quality.label) <=
        Number.parseInt(STREAM_QUALITIES.find(target => target.value === preference)?.label || '1080'));
    if (!option || option.value === 'auto') {
      return false;
    }
    const height = Number.parseInt(option.label);
    const bootstrap = this.startupBootstrap;
    const hdr = bootstrap !== undefined && (preference === DEFAULT_QUALITY || preference === 'auto') &&
      !this.nativeHdrOutput && hasSabrHdr(bootstrap, height);
    if ((!bootstrap || (this.firstPartySource && !bootstrap.playbackNonce)) && position - this.requestedStart < 6) {
      return false;
    }
    this.initialQualityPending = false;
    if (this.firstPartySource && height > currentHeight && !SABR_QUALITY_HEIGHT[option.value]) {
      this.prepareFirstPartyQuality(this.generation, native, option.value, height, false);
    } else if (bootstrap && ((!this.firstPartySource && hdr) || (height > currentHeight && hasSabrQuality(bootstrap, height)))) {
      this.prepareSabrUpgrade(this.generation, native, bootstrap, option.value, height, hdr);
      return false;
    }
    return false;
  }

  private cancelQualityStage(): void {
    this.qualityAttempt++;
    this.finishQualityTransition?.();
    this.foregroundRestoreTarget = undefined;
    this.qualityCandidate?.release();
    this.qualityCandidate = undefined;
    this.preparingUpgrade?.close();
    this.preparingUpgrade = undefined;
  }

  private qualityStageValid(generation: number, attempt: number, current: MpvControlPlayer): boolean {
    return generation === this.generation && attempt === this.qualityAttempt && this.nativeControl === current &&
      current.isActive() && !this.inBackground && !this.systemPip && !this.openingNativePip && !this.standby;
  }

  private async stageQuality(generation: number, attempt: number, current: MpvControlPlayer, source: string,
    base: number, hardware: boolean, leadSeconds: number = 1.4, timeoutMs: number = 12000,
    syncTolerance: number = 0.12, explicitStart?: number, frameRateLimit: number = 0,
    allowHardwareOverride?: boolean, audioUrl: string = '', allowResyncSeek: boolean = false): Promise<MpvControlPlayer | undefined> {
    const surface = this.alternateSurfaceActive ? this.nativeSurfaceId : this.alternateSurfaceId;
    if (!surface || !this.qualityStageValid(generation, attempt, current)) {
      return undefined;
    }
    const startedAt = Date.now();
    const playing = current.shouldPlay();
    const baseRate = this.rate > 0 ? this.rate : 1;
    const scaledLead = leadSeconds * Math.max(1, baseRate);
    current.syncNow();
    let start = explicitStart !== undefined ? Math.max(base, explicitStart) :
      Math.max(base, current.currentTime() + (current.isPlaying() ? scaledLead : 0));
    if (!this.isLiveStream && this.duration > 0) {
      start = Math.min(start, Math.max(base, this.duration - 0.5));
    }
    const candidate = new MpvControlPlayer(source, surface, playing, base, start,
      this.nativeSurfaceWidth, this.nativeSurfaceHeight, undefined, hardware, true, frameRateLimit, true,
      allowHardwareOverride, audioUrl);
    this.qualityCandidate = candidate;
    candidate.setCover(this.fullscreen ? this.fullscreenZoom >= 0 : this.shortsFitsWindow());
    candidate.setZoom(this.fullscreen ? Math.max(0, this.fullscreenZoom) : 0);
    if (baseRate !== 1) {
      candidate.setSpeed(baseRate);
    }
    let holdingAhead = false;
    let resyncSeeked = false;
    return new Promise<MpvControlPlayer | undefined>(resolve => {
      const timer = setInterval(() => {
        if (!this.qualityStageValid(generation, attempt, current) || !candidate.isActive() ||
          current.shouldPlay() !== playing || Date.now() - startedAt > timeoutMs) {
          clearInterval(timer);
          candidate.release();
          if (this.qualityCandidate === candidate) {
            this.qualityCandidate = undefined;
          }
          resolve(undefined);
          return;
        }
        const curPos = current.syncNow();
        const candPos = candidate.syncNow();
        if (!candidate.isReady() || candidate.isSeeking()) {
          return;
        }
        const targetRate = this.rate > 0 ? this.rate : 1;
        const delta = candPos - curPos;
        if (!playing) {
          clearInterval(timer);
          candidate.setSpeed(targetRate);
          resolve(candidate);
          return;
        }
        // Hold-at-Frame: when candidate opened ahead of current, keep it paused on its decoded frame
        // until current reaches it at full 1x speed, then release and swap with <60ms A/V sync.
        if (holdingAhead) {
          const releaseWindow = 0.06 * Math.max(1, targetRate);
          const behindLimit = -Math.max(0.12, syncTolerance);
          if (delta <= releaseWindow && delta >= behindLimit) {
            holdingAhead = false;
            candidate.setSpeed(targetRate);
            candidate.setPlayingFromSession(true);
            clearInterval(timer);
            hilog.info(0, 'QtubeStartup', 'Staged player released from frame hold, delta=%{public}d ms elapsed=%{public}d ms',
              Math.round(delta * 1000), Date.now() - startedAt);
            resolve(candidate);
          } else if (delta < behindLimit) {
            // Current jumped ahead (e.g. external seek during foreground return): resume catch-up.
            holdingAhead = false;
            candidate.setPlayingFromSession(true);
          } else if (delta > 2.2 && allowResyncSeek && !resyncSeeked) {
            holdingAhead = false;
            resyncSeeked = true;
            let target = curPos + 0.55 * Math.max(1, targetRate);
            if (!this.isLiveStream && this.duration > 0) {
              target = Math.min(target, Math.max(base, this.duration - 0.5));
            }
            candidate.setSpeed(targetRate);
            candidate.setPlayingFromSession(true);
            candidate.seek(Math.max(base, target));
          }
          return;
        }
        if (!candidate.isPlaying()) {
          return;
        }
        if (Math.abs(delta) <= syncTolerance) {
          clearInterval(timer);
          candidate.setSpeed(targetRate);
          hilog.info(0, 'QtubeStartup', 'New rendition decoded before handoff, position delta=%{public}d ms elapsed=%{public}d ms',
            Math.round(delta * 1000), Date.now() - startedAt);
          resolve(candidate);
        } else if (delta > syncTolerance) {
          if (delta <= 2.0) {
            // Pause muted hidden candidate at its decoded frame instead of crawling at 0.8x speed.
            holdingAhead = true;
            candidate.setSpeed(targetRate);
            candidate.setPlayingFromSession(false);
          } else if (allowResyncSeek && !resyncSeeked) {
            resyncSeeked = true;
            let target = curPos + 0.55 * Math.max(1, targetRate);
            if (!this.isLiveStream && this.duration > 0) {
              target = Math.min(target, Math.max(base, this.duration - 0.5));
            }
            candidate.setSpeed(targetRate);
            candidate.seek(Math.max(base, target));
          } else {
            candidate.setSpeed(Math.max(0.25, targetRate * 0.5));
          }
        } else if (delta < -1.1 && allowResyncSeek && !resyncSeeked) {
          // Far behind after slow open/keyframe decode: one warm seek ahead beats 4-5s of speed catch-up.
          resyncSeeked = true;
          let target = curPos + 0.65 * Math.max(1, targetRate);
          if (!this.isLiveStream && this.duration > 0) {
            target = Math.min(target, Math.max(base, this.duration - 0.5));
          }
          candidate.setSpeed(targetRate);
          candidate.seek(Math.max(base, target));
        } else {
          // Aggressive catch-up on muted, invisible candidate (closes -0.8s gap in ~0.5s instead of 3.5s).
          const factor = delta < -0.45 ? 2.5 : delta < -0.20 ? 1.85 : 1.4;
          candidate.setSpeed(Math.max(0.25, Math.min(3.0, targetRate * factor)));
        }
      }, 35);
    });
  }

  private promoteQuality(current: MpvControlPlayer, candidate: MpvControlPlayer, closeOldSource: () => void): boolean {
    if (!candidate.setVolume(0)) {
      return false;
    }
    this.finishQualityTransition?.();
    this.qualityCandidate = undefined;
    if (this.nativeSurfaceWidth > 0 && this.nativeSurfaceHeight > 0) {
      candidate.resize(this.nativeSurfaceWidth, this.nativeSurfaceHeight);
    }
    this.alternateSurfaceActive = !this.alternateSurfaceActive;
    candidate.setBackgroundPlayback(this.backgroundPlayback);
    current.setBackgroundPlayback(undefined);
    if (candidate.shouldPlay()) {
      this.backgroundPlayback?.update(true, this.title);
      this.backgroundPlayback?.confirmPlayback();
    } else {
      candidate.setVolume(100);
      current.release();
      closeOldSource();
      return true;
    }
    let step = 0;
    const timer = setInterval(() => {
      step++;
      // Both renderers share app audio focus (INTERRUPT_MODE_SHARE). Crossfade smoothly over 200ms.
      if (step <= 4) {
        candidate.setVolume(step * 25);
        current.setVolume(100 - step * 25);
      } else if (step >= 7) {
        this.finishQualityTransition?.();
      }
    }, 50);
    this.finishQualityTransition = () => {
      clearInterval(timer);
      this.finishQualityTransition = undefined;
      candidate.setVolume(100);
      current.release();
      closeOldSource();
    };
    return true;
  }

  private async restoreForegroundVideo(generation: number, current: MpvControlPlayer, offMs: number): Promise<void> {
    this.cancelQualityStage();
    const attempt = this.qualityAttempt;
    const startedAt = Date.now();
    const initialPlaying = current.shouldPlay();
    this.foregroundRestoreTarget = current;
    let restored = false;
    let retryAfterPlayToggle = false;
    try {
      if (this.isLiveStream && this.liveAtEdge && this.liveHlsSource && this.liveHlsRelay) {
        this.foregroundRestoreTarget = undefined;
        this.seekLive(this.liveEdge, true);
        restored = true;
        return;
      }
      let source = '';
      let audioUrl = '';
      let base = 0;
      let hardware = false;
      let manifestArg = '';
      let isSabr = false;
      let lead = 0.55;
      let explicitStart: number | undefined = undefined;
      const pos = current.currentTime();
      if (this.params?.localPath) {
        source = this.params.localPath;
        base = 0;
        lead = 0.4;
      } else if (this.bridgeManifest && this.activeBridgeVideoUrl) {
        source = this.activeBridgeVideoUrl;
        audioUrl = this.activeBridgeAudioUrl;
        manifestArg = this.activeBridgeVideoUrl;
        base = 0;
        lead = 0.85;
      } else if (this.liveHlsRelay && this.liveHlsUrl) {
        source = this.liveHlsUrl;
        manifestArg = this.liveHlsUrl;
        base = 0;
        lead = 0.7;
      } else if (this.sabrSource && this.sabrManifestUrl) {
        this.sabrSource.updatePosition(pos);
        source = this.sabrManifestUrl;
        manifestArg = this.sabrManifestUrl;
        hardware = this.sabrHardware;
        isSabr = true;
        base = 0;
        lead = 1.2;
      } else if (this.relay) {
        lead = 0.55;
        let targetStart = current.isPlaying() ? pos + lead : pos;
        if (!this.isLiveStream && this.duration > 0) {
          targetStart = Math.min(targetStart, Math.max(0, this.duration - 0.5));
        }
        const resume = this.relay.resumeManifestAt(targetStart);
        if (resume) {
          source = resume.url;
          base = resume.base;
          explicitStart = Math.max(base, targetStart);
        }
      }
      if (source) {
        const frameRateLimit = isSabr ? (this.sabrSource?.outputFrameRateLimit() ?? 0) : 0;
        const allowHardwareOverride = this.hwdecFallbackForCurrentVideo ? false : (isSabr ? hardware : undefined);
        const restoreLead = this.initialVideo.shorts ? Math.min(lead, 0.35) : lead;
        const restoreTimeout = this.initialVideo.shorts ? 2500 : 7500;
        const restoreTolerance = this.initialVideo.shorts ? 0.2 : 0.1;
        const allowResyncSeek = !this.isLiveStream &&
          (this.bridgeManifest !== undefined || Boolean(this.params?.localPath) || isSabr);
        const candidate = await this.stageQuality(generation, attempt, current, source, base, hardware, restoreLead,
          restoreTimeout, restoreTolerance, explicitStart, frameRateLimit, allowHardwareOverride, audioUrl, allowResyncSeek);
        if (candidate && this.qualityStageValid(generation, attempt, current) &&
          this.promoteQuality(current, candidate, () => {})) {
          restored = true;
          if (this.relay && !this.sabrSource && !this.liveHlsRelay && !this.params?.localPath) {
            this.relayTimelineBase = base;
          }
          this.requestedStart = candidate.currentTime();
          this.requestedAutoplay = candidate.shouldPlay();
          this.usingFragments = this.startSurfacePlayback(generation, manifestArg, isSabr, hardware, candidate, audioUrl);
          if (this.rate > 0 && this.rate !== 1) {
            candidate.setSpeed(this.rate);
          }
          hilog.info(0, 'QtubeStartup', 'Foreground video restored seamlessly in %{public}d ms', Date.now() - startedAt);
          return;
        }
        if (candidate) {
          candidate.release();
          if (this.qualityCandidate === candidate) {
            this.qualityCandidate = undefined;
          }
        }
        if (this.qualityStageValid(generation, attempt, current) && current.shouldPlay() !== initialPlaying) {
          retryAfterPlayToggle = true;
        }
      }
    } finally {
      if (this.foregroundRestoreTarget === current) {
        this.foregroundRestoreTarget = undefined;
      }
    }
    if (retryAfterPlayToggle && this.nativeControl === current && current.isActive() &&
      !this.inBackground && !this.standby && !current.isVideoOutputEnabled()) {
      this.restoreForegroundVideo(generation, current, 0);
      return;
    }
    if (!restored && generation === this.generation && this.nativeControl === current && current.isActive() &&
      !this.inBackground && !this.standby && !this.systemPip && !current.isVideoOutputEnabled()) {
      hilog.warn(0x0, 'QtubeRelay', 'Seamless foreground restore fallback at %{public}d ms',
        Math.round(current.currentTime() * 1000));
      if (this.params?.localPath) {
        this.openLocalVideo(current.currentTime(), current.shouldPlay());
      } else if (this.bridgeManifest && this.activeBridgeVideoUrl) {
        current.setVideoOutput(true);
        current.seek(Math.max(0, current.currentTime()));
      } else if (this.isLiveStream && this.liveHlsSource && this.liveHlsRelay) {
        this.seekLive(this.liveAtEdge ? this.liveEdge : this.playbackTime, this.liveAtEdge);
      } else if (this.params?.id) {
        this.openLink(this.params.id, current.currentTime(), current.shouldPlay(), false);
      }
    }
  }

  private async prepareLiveUpgrade(generation: number, current: MpvControlPlayer, height: number,
    quality: string = '', interactive: boolean = false): Promise<void> {
    const attempt = this.qualityAttempt;
    const live = new LiveHlsSource(this.liveManifest, height, this.livePlayerScript);
    const relay = new FragmentPlaylist(undefined, live);
    let candidate: MpvControlPlayer | undefined;
    try {
      const entry = await relay.open();
      const ready = await live.warm(entry);
      const oldAnchor = this.liveHlsSource?.anchor();
      const newAnchor = live.anchor();
      const oldAnchorKind = this.liveHlsSource?.anchorKind();
      const newAnchorKind = live.anchorKind();
      const base = (oldAnchor !== undefined && newAnchor !== undefined)
        ? (this.liveContinuityBase + newAnchor - oldAnchor)
        : Number.NaN;
      const anchorsComparable = Number.isFinite(base) &&
        oldAnchorKind !== undefined && oldAnchorKind === newAnchorKind &&
        Math.abs(base - current.currentTime()) <= 120;
      const currentLiveHeight = this.liveHlsSource?.height() ||
        nominalQualityHeight(this.nativeVideoHeight, current.videoAspect());
      if (ready && anchorsComparable && this.liveAtEdge &&
        live.height() > 0 && live.height() !== currentLiveHeight &&
        (!interactive || quality === 'auto' || live.height() === height)) {
        candidate = await this.stageQuality(generation, attempt, current, entry, base, false);
        const previousRelay = this.liveHlsRelay;
        const previousSource = this.liveHlsSource;
        if (candidate && this.qualityStageValid(generation, attempt, current) &&
          this.promoteQuality(current, candidate, () => { previousRelay?.close(); previousSource?.close(); })) {
          this.requestedAutoplay = candidate.shouldPlay();
          this.requestedQuality = quality;
          this.liveContinuityBase = base;
          this.liveDvrAvailable = live.canSeek();
          this.liveHlsSource = live;
          this.liveHlsRelay = relay;
          this.liveHlsUrl = entry;
          this.usingFragments = this.startSurfacePlayback(generation, entry, false, false, candidate);
          hilog.info(0, 'QtubeStartup', 'Switched to live %{public}d p', live.height());
          return;
        }
      }
    } catch (_) {
      // The active live rendition keeps playing.
    }
    candidate?.release();
    if (this.qualityCandidate === candidate) {
      this.qualityCandidate = undefined;
    }
    relay.close();
    live.close();
    if (interactive && this.qualityStageValid(generation, attempt, current)) {
      this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    }
  }

  private async readSabrBootstrap(source: webview.WebviewController, videoId: string, firstParty: boolean = false): Promise<SabrBootstrap | undefined> {
    const read = 'JSON.stringify(window.qtubeTakeSabrBootstrap?.() || "")';
    const script = firstParty ? '(() => { if (window.videoLinkPlayer?.sourceId !== ' + JSON.stringify(videoId) +
      ') return ""; window.videoLinkPlayer.state(); return ' + read + '; })()' : read;
    const value = await WebPowerCoordinator.runJs(source, script);
    let payload = JSON.parse(value) as string;
    if (typeof payload !== 'string') {
      return undefined;
    }
    if (payload.startsWith('"')) {
      payload = JSON.parse(payload) as string;
    }
    if (payload) {
      const bootstrap = JSON.parse(payload) as SabrBootstrap;
      return bootstrap.videoId === videoId ? bootstrap : undefined;
    }
    return undefined;
  }

  private ensureQualitySourceMounted(): void {
    if (!this.usingAlternateSource && (!this.qualitySourceMounted || !this.alternateSourceAttached)) {
      this.qualitySourceController = new webview.WebviewController();
      this.alternateSourceAttached = false;
      this.qualitySourceMounted = true;
      this.qualitySourceRevision++;
    }
  }

  private async refreshQualityBootstrap(generation: number, attempt: number, current: MpvControlPlayer,
    denied: SabrBootstrap, height: number): Promise<SabrBootstrap | undefined> {
    this.ensureQualitySourceMounted();
    const source = this.usingAlternateSource ? this.controller : this.qualitySourceController;
    const deadline = Date.now() + 7500;
    let opened = false;
    WebPowerCoordinator.acquire(this.qualityWebOwner);
    try {
      while (Date.now() < deadline && this.qualityStageValid(generation, attempt, current)) {
        const isAttached = source === this.qualitySourceController ? this.alternateSourceAttached : this.sourceAttached;
        if (isAttached) {
          try {
            if (!opened) {
              WebPowerCoordinator.wakeController(source, this.qualityWebOwner);
              source.setAudioMuted(true);
              source.loadUrl(this.firstPartyUrl(denied.videoId, current.currentTime()));
              opened = true;
            } else {
              const refreshed = await this.readSabrBootstrap(source, denied.videoId, true);
              if (refreshed?.playbackNonce && (refreshed.url !== denied.url || refreshed.playbackNonce !== denied.playbackNonce) &&
                hasSabrQuality(refreshed, height) && this.qualityStageValid(generation, attempt, current)) {
                return refreshed;
              }
            }
          } catch (_) {
            // ArkWeb can reject script evaluation while navigation is committing.
          }
        }
        await new Promise<void>(resolve => { setTimeout(resolve, 200); });
      }
      return undefined;
    } finally {
      const isAttached = source === this.qualitySourceController ? this.alternateSourceAttached : this.sourceAttached;
      if (isAttached && source !== this.playbackSourceController()) {
        WebPowerCoordinator.sleepController(source, this.qualityWebOwner, true);
      } else {
        WebPowerCoordinator.release(this.qualityWebOwner);
      }
    }
  }

  private async prepareFirstPartyQuality(generation: number, current: MpvControlPlayer,
    quality: string, height: number, interactive: boolean = true): Promise<void> {
    const attempt = this.qualityAttempt;
    const id = this.params?.id;
    if (!id) {
      return;
    }
    this.ensureQualitySourceMounted();
    const nextIsAlternate = !this.usingAlternateSource;
    const attachmentDeadline = Date.now() + 2000;
    while (!(nextIsAlternate ? this.alternateSourceAttached : this.sourceAttached) &&
      Date.now() < attachmentDeadline && this.qualityStageValid(generation, attempt, current)) {
      await new Promise<void>(resolve => { setTimeout(resolve, 100); });
    }
    if (!this.qualityStageValid(generation, attempt, current)) {
      return;
    }
    if (!(nextIsAlternate ? this.alternateSourceAttached : this.sourceAttached)) {
      if (interactive) {
        this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
      }
      return;
    }
    const source = nextIsAlternate ? this.qualitySourceController : this.controller;
    const oldSource = this.playbackSourceController();
    const relay = new FragmentPlaylist(this.getUIContext().getHostContext()?.cacheDir);
    let candidate: MpvControlPlayer | undefined;
    let staging: Promise<MpvControlPlayer | undefined> | undefined;
    let stageFinished = false;
    let abandoned = false;
    let base = 0;
    let committed = false;
    let stage = 'open';
    let failure = '';
    const deadline = Date.now() + (height > 1080 ? 20000 : 14000);
    WebPowerCoordinator.wakeController(source, this.qualityWebOwner);
    try {
      const entry = await relay.open();
      source.setAudioMuted(true);
      const position = current.currentTime();
      const sourceHasRunway = !this.relay || this.relay.hasStartupNear(position, 8, this.duration);
      const backlog = height > 1080 && current.isPlaying() && sourceHasRunway && this.duration - position > 16;
      const preload = height > 1080 ? Math.max(0, position + (backlog ? 6 : -3)) : position;
      const captureKey = (++this.officialCaptureSequence).toString();
      source.loadUrl(this.firstPartyUrl(id, preload, quality, captureKey));
      stage = 'capture';
      while (!stageFinished && (staging !== undefined || Date.now() < deadline) &&
        this.qualityStageValid(generation, attempt, current)) {
        await new Promise<void>(resolve => { setTimeout(resolve, 180); });
        let packet: number[];
        try {
          const result = await WebPowerCoordinator.runJs(source, 'JSON.stringify((() => { if (window.videoLinkPlayer?.sourceId !== ' +
            JSON.stringify(id) + ' || window.videoLinkPlayer.qualitySourceKey !== ' +
            JSON.stringify(captureKey) + ') return []; window.videoLinkPlayer.state(); return window.qtubeRollingProbe?.next(' +
            this.duration + ') ?? []; })())');
          packet = JSON.parse(result.startsWith('"') ? JSON.parse(result) as string : result) as number[];
        } catch (_) {
          continue;
        }
        const size = Array.isArray(packet) ? Number(packet[0]) : 0;
        if (!size || size > 32 * 1024 * 1024 || !this.qualityStageValid(generation, attempt, current)) {
          if (staging) {
            WebPowerCoordinator.runJs(source, 'window.qtubeRollingProbe?.requestMore(' +
              current.currentTime() + ',' + this.duration + ')').catch(() => {});
          }
          continue;
        }
        const bytes = await this.readFragmentBytes('window.qtubeRollingProbe', size, generation, source);
        if (!this.qualityStageValid(generation, attempt, current)) {
          break;
        }
        let appendedOk = true;
        if (Boolean(packet[2]) && Boolean(packet[8])) {
          relay.setDiscontinuityInit(bytes);
        } else if (Boolean(packet[2])) {
          relay.setInit(bytes, Number(packet[5]) || 0);
        } else {
          appendedOk = await relay.append(bytes, Number(packet[1]), Boolean(packet[3]));
        }
        if (!appendedOk) {
          continue;
        }
        await WebPowerCoordinator.runJs(source, 'window.qtubeRollingProbe?.commit()');
        if (!staging && relay.hasStartupNear(current.currentTime(), 3, this.duration)) {
          base = relay.beginNear(current.currentTime(), true, height > 1080 ? 10 : 3);
          stage = 'align';
          // Keep feeding the candidate while libmpv starts and aligns its clock.
          staging = this.stageQuality(generation, attempt, current, entry, base, false).then(player => {
            stageFinished = true;
            if (abandoned) {
              player?.release();
              if (this.qualityCandidate === player) {
                this.qualityCandidate = undefined;
              }
              return undefined;
            }
            return player;
          });
        }
      }
      if (staging) {
        candidate = await staging;
        while (this.readingFragmentsGen >= 0 && this.qualityStageValid(generation, attempt, current)) {
          await new Promise<void>(resolve => { setTimeout(resolve, 30); });
        }
        const actualHeight = candidate ? nominalQualityHeight(candidate.videoHeight(), candidate.videoAspect()) : 0;
        const previousRelay = this.relay;
        const previousSabr = this.sabrSource;
        if (candidate && actualHeight === height && this.qualityStageValid(generation, attempt, current) &&
          this.promoteQuality(current, candidate, () => { previousRelay?.close(); previousSabr?.close(); })) {
          committed = true;
          this.firstPartySource = true;
          this.usingAlternateSource = nextIsAlternate;
          this.sabrSource = undefined;
          this.relay = relay;
          this.relayUrl = entry;
          this.relayTimelineBase = base;
          this.requestedQuality = quality;
          this.requestedStart = candidate.currentTime();
          this.requestedAutoplay = candidate.shouldPlay();
          this.usingFragments = this.startSurfacePlayback(generation, '', false, false, candidate);
          WebPowerCoordinator.runJs(source, 'window.qtubeIdleSource?.()').catch(() => {});
          try {
            oldSource.loadUrl('about:blank');
          } catch (_) {
            // The prior source controller may already be detaching.
          }
          WebPowerCoordinator.sleepController(oldSource, undefined, true);
          this.sourceWebSleeping = false;
          this.syncSourceWebPower();
          hilog.info(0, 'QtubeStartup', 'Switched top-level watch source to %{public}d p', height);
        }
      }
    } catch (error) {
      failure = (error as Error).message?.replace(/https?:\/\/[^\s)]+/g, '[url]').slice(0, 120) ?? '';
    } finally {
      if (!committed) {
        abandoned = true;
        candidate?.release();
        if (candidate && this.qualityCandidate === candidate) {
          this.qualityCandidate = undefined;
        }
        relay.close();
        if (this.qualityStageValid(generation, attempt, current)) {
          try {
            const sourceState = await WebPowerCoordinator.runJs(source, `JSON.stringify((() => {
              const player = document.getElementById('movie_player');
              const video = player?.querySelector('video');
              const probe = window.qtubeRollingProbe?.state();
              return { levels: player?.getAvailableQualityLevels?.(), current: player?.getPlaybackQuality?.(),
                height: video?.videoHeight, audio: probe?.audioBytes, video: probe?.videoBytes, dropped: probe?.droppedVideoBytes,
                timing: probe?.captureTiming, packet: probe?.packetBytes, videoEnd: probe?.videoEnd, audioEnd: probe?.audioEnd,
                segments: probe?.sequence, waiting: probe?.qualityWait, captureError: probe?.error };
            })())`);
            hilog.info(0, 'QtubeTvFormats', 'Official player capture %{public}s', sourceState.slice(0, 600));
          } catch (_) {
            // The candidate page can disappear while a newer selection is loading.
          }
          if (!this.qualityStageValid(generation, attempt, current)) {
            if (source !== this.playbackSourceController()) {
              WebPowerCoordinator.sleepController(source, this.qualityWebOwner, true);
            } else {
              WebPowerCoordinator.release(this.qualityWebOwner);
            }
            return;
          }
          WebPowerCoordinator.runJs(source, 'window.qtubeIdleSource?.()').catch(() => {});
          hilog.warn(0, 'QtubeTvFormats', 'Top-level watch source could not prepare %{public}d p at %{public}s: %{public}s',
            height, stage, failure);
          if (interactive) {
            this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
          }
        }
        if (source !== this.playbackSourceController()) {
          WebPowerCoordinator.sleepController(source, this.qualityWebOwner, true);
        } else {
          WebPowerCoordinator.release(this.qualityWebOwner);
        }
      } else {
        WebPowerCoordinator.release(this.qualityWebOwner);
      }
    }
  }

  private async prepareSabrUpgrade(generation: number, current: MpvControlPlayer, bootstrap: SabrBootstrap,
    quality: string, height: number, hdrOnly: boolean, interactive: boolean = false, retried: boolean = false): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    const attempt = this.qualityAttempt;
    let upgrade: NativeSabrSource | undefined;
    let candidate: MpvControlPlayer | undefined;
    let stage = 'select track';
    let failure = '';
    let rejected = false;
    try {
      upgrade = new NativeSabrSource(bootstrap, height, context, hdrOnly);
      hilog.info(0, 'QtubeTvFormats', 'Selected candidate %{public}s', upgrade.renditionDescription());
      if (!interactive && !upgrade.meetsDecoderRequirements()) {
        throw new Error('Target rendition requires hardware decoding');
      }
      this.preparingUpgrade = upgrade;
      stage = 'open';
      const tracks = await upgrade.open(current.currentTime());
      if (this.duration <= 0 && upgrade.durationSeconds() > 0) {
        this.duration = upgrade.durationSeconds();
      }
      stage = 'buffer';
      await upgrade.warm(current.currentTime());
      if (interactive && !tracks.hardware && height >= 1440 && this.qualityStageValid(generation, attempt, current)) {
        const previousSource = this.sabrSource;
        const previousRelay = this.relay;
        const currentHeight = nominalQualityHeight(current.videoHeight(), current.videoAspect());
        this.previousQuality = STREAM_QUALITIES.find(option => Number.parseInt(option.label) === currentHeight)?.value ||
          this.requestedQuality || 'auto';
        this.requestedStart = current.currentTime();
        this.requestedAutoplay = current.shouldPlay();
        this.requestedQuality = quality;
        this.preparingUpgrade = undefined;
        this.sabrSource = upgrade;
        this.sabrManifestUrl = tracks.video;
        this.sabrHardware = tracks.hardware;
        this.sabrSampleStart = -1;
        this.sabrDropBaseline = 0;
        this.relay = undefined;
        this.relayTimelineBase = 0;
        this.nativeVisible = false;
        current.release();
        this.flipSurfaceIfSafe();
        previousSource?.close();
        previousRelay?.close();
        hilog.info(0, 'QtubeStartup', 'Starting %{public}d p on a single player at %{public}d ms, play=%{public}s',
          height, Math.round(this.requestedStart * 1000), this.requestedAutoplay ? 'yes' : 'no');
        this.usingFragments = this.startSurfacePlayback(generation, tracks.video, true, tracks.hardware);
        if (!this.usingFragments) {
          this.fallBackFromSabr();
        } else {
          this.ensurePlaybackPolling();
        }
        return;
      }
      stage = 'align';
      candidate = await this.stageQuality(generation, attempt, current, tracks.video, 0, tracks.hardware,
        1.4, 12000, 0.12, undefined, upgrade.outputFrameRateLimit(), tracks.hardware);
      if (candidate && !upgrade.matchesDecodedFrame(candidate.videoHeight(), candidate.videoAspect())) {
        stage = 'verify decoded resolution';
        throw new Error('Decoded rendition dimensions differ from the selected track');
      }
      const previousSource = this.sabrSource;
      const previousRelay = this.relay;
      if (candidate && this.qualityStageValid(generation, attempt, current) &&
        this.promoteQuality(current, candidate, () => { previousSource?.close(); previousRelay?.close(); })) {
        this.requestedStart = candidate.currentTime();
        this.requestedAutoplay = candidate.shouldPlay();
        this.requestedQuality = quality;
        this.preparingUpgrade = undefined;
        this.sabrSource = upgrade;
        this.sabrManifestUrl = tracks.video;
        this.sabrHardware = tracks.hardware;
        this.sabrSampleStart = -1;
        this.sabrDropBaseline = 0;
        this.relay = undefined;
        this.relayTimelineBase = 0;
        this.usingFragments = this.startSurfacePlayback(generation, tracks.video, true, tracks.hardware, candidate);
        hilog.info(0, 'QtubeStartup', 'Switched to %{public}d p at %{public}d ms',
          height, Math.round(this.requestedStart * 1000));
        return;
      }
    } catch (error) {
      failure = (error as Error).message?.replace(/https?:\/\/[^\s)]+/g, '[url]').slice(0, 120) ?? '';
      rejected = (error instanceof HttpError && (error.responseCode === 403 || error.responseCode === 410)) ||
        (error instanceof SabrProtocolException &&
          (error.kind === 'protection' || error.kind === 'attestation_required' || error.kind === 'reload_exhausted'));
    }
    candidate?.release();
    if (this.qualityCandidate === candidate) {
      this.qualityCandidate = undefined;
    }
    upgrade?.close();
    if (this.preparingUpgrade === upgrade) {
      this.preparingUpgrade = undefined;
    }
    if (this.qualityStageValid(generation, attempt, current)) {
      hilog.warn(0, 'QtubeTvFormats', 'Rendition %{public}d p was not ready at %{public}s: %{public}s', height, stage, failure);
      if (interactive) {
        if (rejected && !retried) {
          const refreshed = await this.refreshQualityBootstrap(generation, attempt, current, bootstrap, height);
          if (!this.qualityStageValid(generation, attempt, current)) {
            return;
          }
          if (refreshed) {
            hilog.info(0, 'QtubeTvFormats', 'Retrying %{public}d p with a fresh playback session', height);
            await this.prepareSabrUpgrade(generation, current, refreshed, quality, height, hdrOnly, true, true);
            return;
          }
        }
        if (rejected && this.alternateSourceAttached) {
          await this.prepareFirstPartyQuality(generation, current, quality === 'auto' ?
            (STREAM_QUALITIES.find(option => Number.parseInt(option.label) === height)?.value ?? DEFAULT_QUALITY) : quality,
            height);
          return;
        }
        this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
      }
    }
  }

  private async openSabrPlayback(generation: number, bootstrap: SabrBootstrap, height: number, hdrOnly: boolean = false): Promise<void> {
    let source: NativeSabrSource | undefined;
    try {
      const context = this.getUIContext().getHostContext();
      if (!context) {
        return;
      }
      source = new NativeSabrSource(bootstrap, height, context, hdrOnly);
      if (hdrOnly && !source.meetsDecoderRequirements()) {
        this.sabrHdrFallback = true;
        source.close();
        source = undefined;
        source = new NativeSabrSource(bootstrap, height, context, false);
      }
      if (!this.requestedQuality && !source.meetsDecoderRequirements()) {
        const lower = this.sabrOptions.find(quality => SABR_QUALITY_HEIGHT[quality] < height);
        this.requestedQuality = lower ?? DEFAULT_QUALITY;
        source.close();
        source = undefined;
        if (!lower) {
          this.openLink(bootstrap.videoId, this.requestedStart, this.requestedAutoplay);
          return;
        }
        height = SABR_QUALITY_HEIGHT[lower];
        source = new NativeSabrSource(bootstrap, height, context);
      }
      hilog.info(0x0, 'QtubeTvFormats', 'Opening native track %{public}s', source.renditionDescription());
      this.sabrSource = source;
      const tracks = await source.open(this.requestedStart);
      if (generation !== this.generation || this.sabrSource !== source || this.nativeControl?.isActive()) {
        source.close();
        if (this.sabrSource === source) {
          this.sabrSource = undefined;
        }
        return;
      }
      if (this.duration <= 0 && source.durationSeconds() > 0) {
        this.duration = source.durationSeconds();
      }
      this.sabrManifestUrl = tracks.video;
      this.sabrHardware = tracks.hardware;
      this.sabrSampleStart = -1;
      this.sabrDropBaseline = 0;
      this.relayTimelineBase = 0;
      this.usingFragments = this.startSurfacePlayback(generation, tracks.video, true, tracks.hardware);
      if (!this.usingFragments) {
        this.fallBackFromSabr();
      }
    } catch (error) {
      if (generation === this.generation && this.sabrSource === source) {
        const failure = error as Error;
        hilog.warn(0x0, 'QtubeTvFormats', 'Native track startup %{public}s',
          failure.message?.replace(/https?:\/\/[^\s)]+/g, '[url]').slice(0, 180) || failure.name);
        this.fallBackFromSabr();
      }
    }
  }

  private reduceUnstableQuality(native: MpvControlPlayer): boolean {
    const source = this.sabrSource;
    if (!source || !this.nativeVisible || !native.isPlaying() || !this.params?.id) {
      return false;
    }
    const position = native.currentTime();
    const dropped = native.droppedFrameCount();
    if (this.sabrSampleStart < 0) {
      this.sabrSampleStart = position;
      this.sabrDropBaseline = dropped;
      return false;
    }
    const elapsed = position - this.sabrSampleStart;
    if (elapsed < 3) {
      return false;
    }
    const dropRatio = (dropped - this.sabrDropBaseline) / (elapsed * (source.outputFrameRateLimit() || source.frameRate()));
    if (elapsed < 8 && dropRatio < 0.70) {
      return false;
    }
    this.sabrSampleStart = position;
    this.sabrDropBaseline = dropped;
    const current = source.height() || SABR_QUALITY_HEIGHT[this.activeQualityPreference()];
    if (dropRatio < (current >= 2160 ? 0.40 : 0.55)) {
      return false;
    }
    if (!current || current <= 1080) {
      this.fallBackFromSabr();
      return true;
    }
    const lower = this.sabrOptions.find(quality => SABR_QUALITY_HEIGHT[quality] < current) ?? DEFAULT_QUALITY;
    hilog.info(0x0, 'QtubeTvFormats', 'Reducing %{public}dp to %{public}s after %{public}d percent dropped',
      current, lower, Math.round(dropRatio * 100));
    this.previousQuality = undefined;
    this.requestedQuality = lower;
    this.retriedNativePlayback = false;
    this.openLink(this.params.id, position, true);
    this.showPipMessage(tr('当前画质掉帧过多，已降低画质以继续播放', this.uiLocale));
    return true;
  }

  private useBufferedStartup(): void {
    this.sabrSource?.close();
    this.sabrSource = undefined;
    this.sabrHdrFallback = true;
    this.requestedQuality = 'auto';
    this.syncSourceWebPower();
    hilog.info(0x0, 'QtubeTvFormats', 'Continuing startup with the current buffered stream');
  }

  private fallBackFromSabr(): void {
    hilog.warn(0x0, 'QtubeTvFormats', 'Native SABR playback unavailable');
    if (this.sabrSource && !this.nativeControl && this.previousQuality === undefined && this.relay !== undefined) {
      this.useBufferedStartup();
      this.playerOpeningAt = Date.now();
      return;
    }
    if (!SABR_QUALITY_HEIGHT[this.activeQualityPreference()]) {
      this.sabrHdrFallback = true;
    }
    if (!this.restorePreviousQuality() && this.params?.id) {
      const position = this.nativeVisible ? (this.nativeControl?.currentTime() ?? this.requestedStart) : this.requestedStart;
      this.requestedQuality = 'auto';
      this.openLink(this.params.id, position, this.requestedAutoplay);
      this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    }
  }

  private fallbackPlayer(start: number, autoplay: boolean): void {
    const id = this.params?.id;
    const context = this.getUIContext().getHostContext();
    if (id && context) {
      this.loadDirectPlayer(id, 'https://' + context.applicationInfo.name.toLowerCase(), start, autoplay);
    }
  }

  private async controlPlayer(script: string): Promise<void> {
    try {
      await WebPowerCoordinator.runJs(this.playbackSourceController(), script);
    } catch (_) {
      this.feedback = tr('播放器正在加载，请稍后再试。', this.uiLocale);
    }
  }

  private seek(value: number, mode: SliderChangeMode): void {
    const limit = this.isLiveStream ? this.liveEdge : this.duration;
    if (!this.playerReady || !Number.isFinite(value) || limit <= 0) {
      return;
    }
    this.seekPreview = Math.max(0, Math.min(value, limit));
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.dragging = true;
      return;
    }
    if (mode === SliderChangeMode.Click && this.dragging) {
      return;
    }
    this.dragging = false;
    this.seekPlayback(this.seekPreview);
    this.showVideoControls();
  }

  private seekPlayback(value: number): void {
    if (this.isLiveStream) {
      this.seekLive(value);
      return;
    }
    if (!Number.isFinite(value) || this.duration <= 0 || (!this.playerReady && !this.restartingAudioForSeek)) {
      return;
    }
    const target = Math.max(0, Math.min(value, Math.max(0, this.duration - 0.25)));
    if (this.initialVideo.shorts && !this.standby) {
      this.reportShortProgress(this.params?.id ?? this.initialVideo.id, target, false, true);
    }
    if (this.nativeCompleted) {
      this.nativeCompleted = false;
      this.nextStarted = false;
      if (this.params?.localPath) {
        this.openLocalVideo(target, true);
      } else if (this.params?.id) {
        if (this.bridgeManifest !== undefined) {
          this.openBridgePlayback(this.generation, this.params.id, target);
        } else {
          this.openLink(this.params.id, target, true);
        }
      }
      this.syncContinueState(target);
      return;
    }
    if (this.params?.localPath) {
      if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() &&
        !this.nativeCompleted &&
        this.nativeControl.seek(target)) {
        this.cancelQualityStage();
        this.playbackTime = target;
        this.backgroundPlayback?.reportTimeline(target, this.duration, this.rate);
        if (this.nativeControl.shouldPlay()) {
          this.ensurePlaybackPolling();
        }
        return;
      }
      this.openLocalVideo(target, !this.isPaused);
      return;
    }
    if (this.usingDirectPlayer) {
      this.openLink(this.params?.id || '', target, !this.isPaused);
      this.syncContinueState(target);
      return;
    }
    if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() &&
      ((this.bridgeManifest !== undefined) || (this.sabrSource !== undefined) ||
        (this.relay?.containsTime(target) === true && target >= this.relayTimelineBase)) &&
      this.nativeControl.seek(target)) {
      hilog.info(0x0, TAG, 'Direct native seek to %{public}d ms', Math.round(target * 1000));
      this.cancelQualityStage();
      this.sabrSource?.updatePosition(target);
      this.playbackTime = target;
      this.lastNativeProgress = target;
      this.nativeProgressAt = Date.now();
      this.sabrSampleStart = -1;
      this.backgroundPlayback?.reportTimeline(target, this.duration, this.rate);
      this.syncContinueState(target);
      this.updateActiveCaptionAtTime(target);
      if (this.nativeControl.shouldPlay()) {
        this.ensurePlaybackPolling();
      }
      return;
    }
    if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() &&
      !this.sabrSource && !this.liveHlsRelay && this.relay?.containsTime(target) === true) {
      const resume = this.relay.resumeManifestAt(target);
      if (resume) {
        hilog.info(0x0, TAG, 'Local relay seek to %{public}d ms', Math.round(target * 1000));
        this.cancelQualityStage();
        const previous = this.nativeControl;
        this.requestedStart = target;
        this.requestedAutoplay = !this.isPaused;
        this.relayTimelineBase = resume.base;
        this.playbackTime = target;
        this.lastNativeProgress = target;
        this.nativeProgressAt = Date.now();
        this.nativeControl = undefined;
        this.nativeVisible = false;
        previous.release();
        this.flipSurfaceIfSafe();
        this.usingFragments = this.startSurfacePlayback(this.generation, resume.url, false, false);
        if (this.usingFragments) {
          this.backgroundPlayback?.reportTimeline(target, this.duration, this.rate);
          this.syncContinueState(target);
          this.ensurePlaybackPolling();
          return;
        }
      }
    }
    if (this.restartingAudioForSeek || (this.nativeControl?.isActive() && (this.relay || this.sabrSource))) {
      hilog.info(0x0, TAG, 'Seek to %{public}d ms', Math.round(target * 1000));
      const keepAudio = AppStorage.get<boolean>('qtubeInBackground') === true &&
        (this.restartingAudioForSeek || this.nativeControl?.isPlaying() === true);
      this.openLink(this.params?.id || '', target, keepAudio || !this.isPaused, keepAudio);
      this.syncContinueState(target);
      return;
    }
    this.playbackTime = target;
    this.pendingSeekUntil = Date.now() + 1800;
    this.syncContinueState(target);
    this.controlPlayer('window.videoLinkPlayer?.seek(' + target.toString() + ')');
  }

  private clockLabel(seconds: number): string {
    const whole = Math.max(0, Math.floor(seconds));
    const minutes = Math.floor(whole / 60);
    const remainder = (whole % 60).toString().padStart(2, '0');
    return minutes < 60 ? minutes.toString() + ':' + remainder :
      Math.floor(minutes / 60).toString() + ':' + (minutes % 60).toString().padStart(2, '0') + ':' + remainder;
  }

  private hideShortControls(): void {
    if (this.initialVideo.shorts) {
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
      this.videoControlsVisible = false;
      this.menu = '';
    }
  }

  private hideVideoControls(): void {
    clearTimeout(this.controlsTimer);
    this.controlsTimer = -1;
    if (this.menu) {
      this.menu = '';
      this.captionMenuView = 'tracks';
    }
    if (this.videoControlsVisible) {
      this.getUIContext().animateTo({ duration: 150 }, () => { this.videoControlsVisible = false; });
    }
  }

  private toggleVideoControls(): void {
    if (this.longPressSpeedActive || Date.now() - this.longPressEndedAt < 300 ||
      this.horizontalSeekActive || Date.now() - this.horizontalSeekEndedAt < 250) {
      return;
    }
    if (this.menu) {
      this.closePlayerMenu();
      return;
    }
    if (this.videoControlsVisible) {
      this.hideVideoControls();
    } else {
      this.showVideoControls();
    }
  }

  private applyPlaybackSpeed(rate: number, updateUiRate: boolean = true): void {
    if (updateUiRate) {
      this.rate = rate;
    }
    if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive()) {
      this.nativeControl.setSpeed(rate);
      this.backgroundPlayback?.reportTimeline(
        this.playbackTime,
        this.isLiveStream ? this.liveEdge : this.duration,
        rate,
        this.isLiveStream
      );
    } else if (this.nativeControl instanceof NativeControlPlayer && this.nativeControl.isActive()) {
      this.nativeControl.setPlaybackRate(rate);
    } else {
      this.controlPlayer('window.videoLinkPlayer?.setRate(' + rate.toString() + ')');
    }
  }

  private canUseLongPressSpeed(): boolean {
    return !this.minimized && !this.standby && !this.inBackground && !this.officialControls &&
      !this.usingDirectPlayer && !this.menu && !this.commentsOverlayPlayer() && !this.isLiveStream &&
      !this.dragging && !this.horizontalSeekActive && !this.verticalGestureActive && !this.followingShortDrag &&
      !this.followingMiniDrag && !this.controlSurfaceTouch &&
      this.pinchStartZoom === undefined && this.playerReady && !this.isPaused && !this.nativeCompleted;
  }

  private startLongPressSpeed(): void {
    if (this.longPressSpeedActive || !this.canUseLongPressSpeed()) {
      return;
    }
    this.longPressSavedRate = this.rate > 0 ? this.rate : 1;
    const boostRate = this.longPressSavedRate > 2 ? this.longPressSavedRate : 2;
    this.longPressBadgeRate = boostRate;
    this.longPressSpeedActive = true;
    this.applyPlaybackSpeed(boostRate, false);
  }

  private endLongPressSpeed(): void {
    if (!this.longPressSpeedActive) {
      return;
    }
    this.longPressSpeedActive = false;
    this.longPressEndedAt = Date.now();
    const restore = this.longPressSavedRate > 0 ? this.longPressSavedRate : 1;
    this.applyPlaybackSpeed(restore, false);
  }

  private longPressDisplayLabel(): string {
    return this.longPressBadgeRate.toString() + '× ' + tr('倍速播放中', this.uiLocale);
  }

  private activeSeekLimit(): number {
    if (this.isLiveStream) {
      return this.liveDvrAvailable && this.liveEdge > 0 ? this.liveEdge : 0;
    }
    return this.duration > 0 ? this.duration : 0;
  }

  private isEdgeOrControlTouch(event: GestureEvent): boolean {
    if (this.controlSurfaceTouch || this.dragging) {
      return true;
    }
    const finger = event.fingerList && event.fingerList.length > 0 ? event.fingerList[0] : undefined;
    if (!finger) {
      return false;
    }
    const w = this.playbackSurfaceWidth > 0 ? this.playbackSurfaceWidth : this.availableWidth;
    const h = this.playbackSurfaceHeight;
    if (w > 64 && (finger.localX < 28 || finger.localX > w - 28)) {
      return true;
    }
    if (this.videoControlsVisible && h > 110 &&
      (finger.localY < 52 || finger.localY > h - (this.fullscreen ? 72 : 52))) {
      return true;
    }
    return false;
  }

  private startHorizontalSeek(event: GestureEvent): void {
    const limit = this.activeSeekLimit();
    if (!this.playerReady || limit <= 0 || this.minimized || this.standby || this.inBackground ||
      this.officialControls || this.usingDirectPlayer || this.menu || this.commentsOverlayPlayer() ||
      this.followingShortDrag || this.followingMiniDrag || this.longPressSpeedActive ||
      this.verticalGestureActive || Date.now() - this.verticalGestureEndedAt <= 150 ||
      this.pinchStartZoom !== undefined || Date.now() - this.pinchEndedAt <= 250 ||
      this.isEdgeOrControlTouch(event)) {
      return;
    }
    if (Math.abs(event.offsetY) > Math.abs(event.offsetX)) {
      return;
    }
    this.horizontalSeekActive = true;
    this.horizontalSeekLimit = limit;
    this.horizontalSeekStart = Math.max(0, Math.min(limit, this.playbackTime));
    this.dragging = true;
    this.updateHorizontalSeek(event.offsetX);
  }

  private updateHorizontalSeek(offsetX: number): void {
    if (!this.horizontalSeekActive || this.horizontalSeekLimit <= 0) {
      return;
    }
    const width = Math.max(240, this.playbackSurfaceWidth || this.availableWidth || 360);
    const span = Math.min(this.horizontalSeekLimit, Math.max(30, Math.min(240, this.horizontalSeekLimit * 0.35)));
    const delta = (offsetX / width) * span;
    this.seekPreview = Math.max(0, Math.min(this.horizontalSeekLimit, this.horizontalSeekStart + delta));
  }

  private finishHorizontalSeek(commit: boolean): void {
    if (!this.horizontalSeekActive) {
      return;
    }
    const target = this.seekPreview;
    this.horizontalSeekActive = false;
    this.horizontalSeekEndedAt = Date.now();
    this.dragging = false;
    if (commit) {
      this.seekPlayback(target);
      if (this.videoControlsVisible) {
        this.showVideoControls();
      }
    }
  }

  private horizontalSeekDeltaLabel(): string {
    const diff = Math.round(this.seekPreview - this.horizontalSeekStart);
    return (diff >= 0 ? '+' : '-') + Math.abs(diff).toString() + 's';
  }

  private horizontalSeekFraction(): number {
    if (this.horizontalSeekLimit <= 0) {
      return 0;
    }
    return Math.max(0, Math.min(1, this.seekPreview / this.horizontalSeekLimit));
  }

  private showVideoControls(openShortOverlay: boolean = false): void {
    if (this.initialVideo.shorts && (this.standby || this.followingShortDrag ||
      (!TELEVISION && !openShortOverlay && !this.videoControlsVisible))) {
      return;
    }
    if (!this.videoControlsVisible) {
      this.getUIContext().animateTo({ duration: 150 }, () => { this.videoControlsVisible = true; });
    }
    clearTimeout(this.controlsTimer);
    this.controlsTimer = -1;
    if (this.initialVideo.shorts || this.inBackground || this.menu || this.dragging || (this.isPaused && !this.resuming)) {
      // Never spin a recursive 3.5s timer while paused, dragging, menu open, or backgrounded.
      return;
    }
    this.controlsTimer = setTimeout(() => {
      this.controlsTimer = -1;
      if (this.inBackground || this.menu || this.dragging || (this.isPaused && !this.resuming)) {
        return;
      }
      if (TELEVISION && !this.minimized && !this.standby) {
        try {
          this.getUIContext().getFocusController().requestFocus(TV_PLAYBACK_SURFACE);
        } catch (_) {
          // The video page can close before the timer runs.
        }
      }
      this.getUIContext().animateTo({ duration: 180 }, () => { this.videoControlsVisible = false; });
    }, VIDEO_CONTROLS_TIMEOUT);
  }

  private handleTvPlaybackKey(event: KeyEvent): boolean {
    if (!TELEVISION || this.standby || this.minimized || event.type !== KeyType.Down || this.menu ||
      (this.fullscreen && this.liveChatOpen)) {
      return false;
    }
    const code = event.keyCode;
    if (code !== KeyCode.KEYCODE_DPAD_UP && code !== KeyCode.KEYCODE_DPAD_DOWN &&
      code !== KeyCode.KEYCODE_DPAD_LEFT && code !== KeyCode.KEYCODE_DPAD_RIGHT &&
      code !== KeyCode.KEYCODE_DPAD_CENTER && code !== KeyCode.KEYCODE_ENTER) {
      return false;
    }
    const wasHidden = !this.videoControlsVisible;
    this.showVideoControls();
    return wasHidden;
  }

  private showsPauseCover(): boolean {
    return this.isPaused && !this.resuming && !this.minimized && !this.officialControls &&
      !this.usingDirectPlayer && !this.params?.localPath && !this.initialVideo.shorts &&
      !(this.fullscreen && this.nativeVisible);
  }

  private togglePlayback(): void {
    this.webRecoveryUntil = 0;
    clearTimeout(this.playerTapTimer);
    if (this.nativeCompleted) {
      this.replayNativePlayback();
      return;
    }
    if (this.nativeControl?.isActive()) {
      this.setNativePlaying(!this.nativeControl.shouldPlay());
      return;
    }
    if (this.usesNativePlayback()) {
      return;
    }
    if (!this.isPaused) {
      this.controlPlayer('window.videoLinkPlayer?.toggle()');
      return;
    }
    if (this.resuming) {
      return;
    }
    this.webPauseUntil = 0;
    this.resuming = true;
    this.resumeUntil = Date.now() + 2200;
    const generation = this.generation;
    this.playerTapTimer = setTimeout(() => {
      if (generation === this.generation) {
        this.controlPlayer('window.videoLinkPlayer?.setPlaying(true)');
      }
    }, 100);
  }

  private updatePictureInPicture(sample: PlayerState): void {
    this.pipBridgeReady = sample.pipReady;
    this.videoCodec = sample.videoCodec;
    if (sample.pipSequence === this.pipSequence) {
      return;
    }
    this.pipSequence = sample.pipSequence;
    hilog.info(0x0, TAG, 'PiP %{public}s %{public}s', sample.pipStatus, sample.pipDetail);
    if (sample.pipStatus === 'entered') {
      this.systemPip = true;
      if (this.fullscreen) {
        this.nativeFullscreen = false;
        this.setFullscreen(false);
      }
    } else if (sample.pipStatus === 'left') {
      this.systemPip = false;
    } else if (sample.pipStatus === 'fallback') {
      this.openInAppMiniPlayer();
    } else if (sample.pipStatus === 'gesture-needed') {
      this.showPipMessage(tr('请再触摸一次视频画面，以开启系统画中画', this.uiLocale));
    }
  }

  private requestSystemPip(): void {
    if (this.nativeVisible && this.nativeControl?.isActive()) {
      this.startNativePip();
      return;
    }
    if (this.usesNativePlayback()) {
      this.showPipMessage(tr('播放器正在加载，请稍后开启画中画', this.uiLocale));
      return;
    }
    if (this.relay && this.usingFragments) {
      this.relaySuppressed = true;
      this.openLink(this.params?.id || '', this.playbackTime);
      this.showPipMessage(tr('已恢复网页播放，画面起播后可开启系统画中画', this.uiLocale));
      return;
    }
    if (this.pipBridgeReady && this.isPlaying) {
      if (!this.preferAvc && this.videoCodec && this.videoCodec !== 'avc') {
        this.preferAvc = true;
        this.openLink(this.params?.id || '', this.playbackTime);
        this.showPipMessage(tr('正在切换画中画兼容格式，起播后再点一次画中画', this.uiLocale));
        return;
      }
      this.controlPlayer('window.videoLinkPlayer?.requestPip()');
    } else {
      this.openInAppMiniPlayer();
    }
  }

  private async startNativePip(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (!context || this.nativePip || this.openingNativePip) {
      return;
    }
    if (this.nativeControl instanceof MpvControlPlayer && !this.nativeControl.isVideoOutputEnabled()) {
      this.showPipMessage(tr('播放器正在加载，请稍后开启画中画', this.uiLocale));
      return;
    }
    this.openingNativePip = true;
    const generation = this.generation;
    let createdPip: PiPWindow.PiPController | undefined;
    try {
      const pip = await PiPWindow.create({ context,
        componentController: this.alternateSurfaceActive ? this.alternateSurface : this.nativeSurface,
        contentWidth: Math.max(1, Math.round(720 * this.videoAspect)), contentHeight: 720,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY, defaultWindowSizeType: 1,
        controlGroups: [PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT] });
      createdPip = pip;
      if (generation !== this.generation || this.standby || this.navigation.owner !== this.watchOwnerId) {
        pip.stopPiP().catch(() => {});
        return;
      }
      pip.setAutoStartEnabled(false);
      this.nativePip = pip;
      this.pipControls = '';
      let pipRestored = false;
      pip.on('controlEvent', control => {
        if (this.nativePip === pip) {
          this.handlePipControl(control);
        }
      });
      pip.on('stateChange', state => {
        if (this.nativePip !== pip) {
          return;
        }
        if (state === PiPWindow.PiPState.STARTED) {
          pipRestored = false;
          this.systemPip = true;
          this.syncPipControls();
          this.syncKeepScreenOn();
          if (this.fullscreen) {
            this.nativeFullscreen = false;
            this.setFullscreen(false);
          }
        } else if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE) {
          pipRestored = true;
        } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
          pip.off('controlEvent');
          pip.off('stateChange');
          this.nativePip = undefined;
          this.systemPip = false;
          if (state === PiPWindow.PiPState.STOPPED && pipRestored && this.inBackground) {
            // HarmonyOS can deliver PiP STOPPED slightly before EntryAbility.onForeground() clears inBackground;
            // hold video output briefly so we don't flip vid=no and force an unnecessary reload.
            this.restoringFromPip = true;
            clearTimeout(this.restoringFromPipTimer);
            this.restoringFromPipTimer = setTimeout(() => {
              this.restoringFromPipTimer = -1;
              if (this.restoringFromPip) {
                this.restoringFromPip = false;
                this.syncNativeVideoOutput();
              }
            }, 1500);
          }
          if (state === PiPWindow.PiPState.STOPPED && !pipRestored) {
            if (this.nativeControl?.isActive() && this.nativeControl.shouldPlay()) {
              this.setNativePlaying(false);
            } else if (this.requestedAutoplay) {
              this.requestedAutoplay = false;
              this.isPaused = true;
              this.isPlaying = false;
              this.backgroundPlayback?.update(false, this.title);
            }
          }
          this.syncNativeVideoOutput();
          this.syncKeepScreenOn();
        }
        hilog.info(0x0, TAG, 'Native PiP state=%{public}d', state);
      });
      await pip.startPiP();
      if (this.nativePip !== pip || generation !== this.generation || this.standby ||
        this.navigation.owner !== this.watchOwnerId) {
        pip.off('controlEvent');
        pip.off('stateChange');
        pip.stopPiP().catch(() => {});
        if (this.nativePip === pip) {
          this.nativePip = undefined;
          if (!this.standby && this.navigation.owner === this.watchOwnerId) {
            this.systemPip = false;
          }
          this.syncNativeVideoOutput();
          this.syncKeepScreenOn();
        }
        return;
      }
    } catch (_) {
      const failedPip = createdPip;
      if (failedPip) {
        failedPip.off('controlEvent');
        failedPip.off('stateChange');
        failedPip.stopPiP().catch(() => {});
        if (this.nativePip === failedPip) {
          this.nativePip = undefined;
        }
      }
      if (!this.standby && this.navigation.owner === this.watchOwnerId) {
        this.systemPip = false;
      }
      this.syncNativeVideoOutput();
      this.syncKeepScreenOn();
      if (generation === this.generation && !this.standby && this.navigation.owner === this.watchOwnerId) {
        this.openInAppMiniPlayer();
      }
    } finally {
      this.openingNativePip = false;
    }
  }

  private syncPipControls(): void {
    const pip = this.nativePip;
    if (!pip || !this.systemPip || this.standby) {
      return;
    }
    const playing = this.nativeControl?.shouldPlay() ?? this.requestedAutoplay;
    const next = this.hasNextVideo();
    const state = [playing, this.hasPreviousVideo, next].join(',');
    if (state === this.pipControls) {
      return;
    }
    try {
      pip.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
      pip.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_PREVIOUS, this.hasPreviousVideo);
      pip.setPiPControlEnabled(PiPWindow.PiPControlType.VIDEO_NEXT, next);
      this.pipControls = state;
    } catch (_) {
      // The system window may be starting or stopping.
    }
  }

  private handlePipControl(control: PiPWindow.ControlEventParam): void {
    switch (control.controlType) {
      case PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE:
        if (control.status !== undefined) {
          const playing = control.status === PiPWindow.PiPControlStatus.PLAY;
          if (playing && this.nativeCompleted) {
            this.replayNativePlayback();
          } else if (this.nativeControl?.isActive()) {
            this.setNativePlaying(playing);
          } else {
            this.requestedAutoplay = playing;
          }
        }
        break;
      case PiPWindow.PiPControlType.VIDEO_PREVIOUS:
        if (this.hasPreviousVideo) {
          this.onPreviousVideo();
        }
        break;
      case PiPWindow.PiPControlType.VIDEO_NEXT:
        this.openNextVideo();
        break;
    }
    this.syncPipControls();
  }

  private switchPipVideo(video: WatchParams, shortPosition: number): boolean {
    const canReuseInBackground = this.inBackground && !this.standby && !this.params?.localPath && !video.localPath;
    if (((!this.nativePip || !this.systemPip) && !canReuseInBackground) || this.standby ||
      !!video.localPath !== !!this.params?.localPath || !!video.shorts !== !!this.params?.shorts) {
      return false;
    }
    this.saveCheckpoint(true);
    this.reportYtPlaybackProgress('paused', true);
    this.stopPlayerPolling();
    if (this.params?.shorts && this.nativeControl && this.playbackStarted) {
      const completed = this.nativeCompleted || (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isCompleted());
      this.reportShortProgress(this.params.id, completed ? 0 : this.nativeControl.currentTime(), completed, completed);
    }
    this.generation++;
    const reusableMpv = this.shouldUseBridgeMedia() && !video.localPath &&
      this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive()
      ? this.nativeControl
      : undefined;
    if (reusableMpv) {
      this.closeRelayForReuse();
    } else {
      this.closeRelay(true);
      this.backgroundVideoOffAt = 0;
    }
    this.lastReportedShortId = '';
    this.lastReportedShortPos = -1;
    this.requestedAutoplay = true;
    this.requestedStart = shortPosition;
    this.playbackTime = shortPosition;
    this.playbackStarted = false;
    this.videoDownload?.cancel();
    this.downloadMounted = false;
    this.videoDownload = undefined;
    this.closeLiveChat();
    this.resetNativeCaptions(true);
    this.closeComments();
    this.stopDetails();
    this.params = video;
    this.origin = video.kids ? 'https://www.youtube-nocookie.com' : EMBED_ORIGIN;
    this.title = video.title;
    this.historyStartedAt = 0;
    this.historyMetadata = '';
    this.resetYtStats(video.id, shortPosition);
    this.checkpointAt = 0;
    this.isLiveStream = false;
    this.liveChat = false;
    this.liveMessages = [];
    this.comments = [];
    this.commentTranslations = {};
    this.commentCount = '';
    this.commentNotice = '';
    this.detailsReady = false;
    this.detailsWebReady = false;
    this.bridgeFallbackWeb = false;
    this.apiFallbackWeb = false;
    this.detailsLoadedId = '';
    this.detailsRenderRetries = 0;
    this.sourceRenderRetries = 0;
    this.related = [];
    this.channel = '';
    this.channelAvatar = '';
    this.channelPath = '';
    this.artworkUrl = '';
    this.releaseMediaArtwork();
    this.videoAspectKnown = false;
    this.views = '';
    this.likes = '';
    this.liked = false;
    this.disliked = false;
    this.subscribed = false;
    this.description = '';
    this.descriptionOpen = false;
    this.feedback = '';
    this.supportedQualities = [];
    this.bridgeManifest = undefined;
    this.activeBridgeVideoUrl = '';
    this.activeBridgeAudioUrl = '';
    this.bridgeInitialStartedGen = -1;
    this.bridgeChannelId = '';
    this.bridgeCommentsContinuation = '';
    this.commentsLoadedId = '';
    this.wideWatchCommentsCollapsed = false;
    this.bridgeRepliesContinuation = '';
    this.bridgeCanComment = false;
    this.bridgeSignedIn = false;
    this.commentDraft = '';
    this.sabrOptions = [];
    this.sabrHdrFallback = false;
    this.embeddedPlaybackFallback = false;
    this.firstPartySource = false;
    this.embedDenied = false;
    this.retriedNativePlayback = false;
    this.hwdecFallbackForCurrentVideo = false;
    this.triedLocalAfterBridgeMediaFail = false;
    this.triedNonAvcFallback = false;
    this.relaySuppressed = false;
    this.preferAvc = AppStorage.get<string>('qtubeMseSource') !== 'audio';
    this.nativeCompleted = false;
    this.nextStarted = false;
    if (this.alternateSourceAttached) {
      try {
        this.qualitySourceController.loadUrl('about:blank');
      } catch (_) {}
      WebPowerCoordinator.sleepController(this.qualitySourceController, this.qualityWebOwner, true);
    }
    this.usingAlternateSource = false;
    this.qualitySourceMounted = false;
    this.alternateSourceAttached = false;
    this.requestedQuality = '';
    this.previousQuality = undefined;
    this.backgroundPlayback?.setAsset(video.id, video.title);
    if (this.inBackground) {
      // Keep the HarmonyOS audioPlayback continuous task and AVSession alive across background auto-next transitions.
      this.backgroundPlayback?.update(true, video.title || 'YouTube', true);
    }
    this.syncPipControls();
    if (video.localPath) {
      this.channel = video.localChannel || '';
    } else {
      this.readCommentPreview(video.id);
    }
    // Fetch details/related for non-Shorts even when in background System PiP so "Next" stays populated.
    if (!video.localPath && !video.shorts) {
      if (isNativeApiMode()) {
        const gen = this.generation;
        this.detailsFetching = true;
        this.ensureDockedShortsCommentsLoaded();
        this.loadDetailsViaBridge(gen, video.id).then((ok: boolean) => {
          if (!ok && gen === this.generation && this.params?.id === video.id) {
            this.mountDetails(true);
          }
        });
      } else if (this.detailsMounted && this.detailsAttached) {
        try {
          this.detailsFetching = true;
          this.armDetailsFetchTimeout();
          this.detailsSrcId = video.id;
          this.wakeDetailsWeb();
          this.detailsController.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + video.id));
        } catch (_) {
          this.detailsFetching = false;
          this.syncDetailsWebPower();
        }
      } else if (this.detailsMounted) {
        this.detailsFetching = true;
        this.armDetailsFetchTimeout();
        WebPowerCoordinator.acquire(this.detailsWebOwner);
      } else {
        this.mountDetails(true);
      }
    } else if (this.detailsMounted) {
      if (this.detailsAttached) {
        WebPowerCoordinator.disposeController(this.detailsController, this.detailsWebOwner);
      } else {
        WebPowerCoordinator.release(this.detailsWebOwner);
      }
      this.detailsWebRevision++;
      this.detailsMounted = false;
      this.detailsAttached = false;
      this.detailsSrcId = '';
    }
    this.openInitialVideo(shortPosition, reusableMpv);
    return true;
  }

  private showPipMessage(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (_) {
      // The watch page may have left the foreground.
    }
  }

  private openInAppMiniPlayer(): void {
    this.showPipMessage(tr('系统画中画暂不可用，已切换到应用内小窗', this.uiLocale));
    this.minimizePlayer();
  }

  private tapVideo(): void {
    if (this.longPressSpeedActive || Date.now() - this.longPressEndedAt < 300 ||
      this.horizontalSeekActive || Date.now() - this.horizontalSeekEndedAt < 250 ||
      this.verticalGestureActive || Date.now() - this.verticalGestureEndedAt < 250) {
      return;
    }
    if (this.initialVideo.shorts && !this.minimized) {
      if (this.standby || this.followingShortDrag) {
        return;
      }
      if (this.videoControlsVisible) {
        this.hideShortControls();
      } else {
        this.showVideoControls(true);
      }
      return;
    }
    if (this.showsPauseCover() || this.resuming) {
      this.toggleVideoControls();
      return;
    }
    const wasPlaying = this.isPlaying;
    const generation = this.generation;
    if (this.minimized) {
      if (this.followingMiniDrag || Date.now() - this.miniDragEndedAt < 250) {
        return;
      }
      this.setMinimizedAnimated(false);
      this.showVideoControls();
    } else {
      this.toggleVideoControls();
    }
    if (this.usingDirectPlayer || this.officialControls || !this.playerReady) {
      return;
    }
    // ArkWeb also forwards the tap to the embed. Keep the prior playback state after it handles the tap.
    clearTimeout(this.playerTapTimer);
    this.playerTapTimer = setTimeout(() => {
      if (this.generation === generation) {
        this.controlPlayer('window.videoLinkPlayer?.setPlaying(' + (wasPlaying ? 'true' : 'false') + ')');
      }
    }, 230);
  }

  private shortsFitsWindow(): boolean {
    if (this.initialVideo.shorts !== true || this.minimized || this.availableHeight <= 0) {
      return false;
    }
    const stageWidth = this.watchVideoStageWidth();
    if (stageWidth <= 0) {
      return false;
    }
    if (this.hasDockedShortsComments()) {
      // Match Qgram ReelsView.shouldFillStage: fill portrait/near-square video stages edge-to-edge,
      // while keeping wide landscape stages uncropped top-to-bottom.
      const stageIsPortrait = stageWidth < this.availableHeight * 0.82;
      return stageIsPortrait && this.videoAspect < 0.85;
    }
    return (stageWidth >= this.availableHeight) === (this.videoAspect >= 1);
  }

  private syncShortsWindow(): void {
    this.syncNativeVideoOutput();
    this.syncKeepScreenOn();
    this.applyVideoFraming();
    if (this.minimized) {
      this.resetVerticalGestureState(true);
      this.stopCaptionSyncTimer();
    } else if (this.captionCues.length > 0 && !this.inBackground && !this.standby) {
      this.updateActiveCaptionAtCurrentTime();
      this.ensureCaptionSyncTimer();
    }
    if (this.inBackground || !this.shortsWindowActive || this.standby || this.navigation.owner !== this.watchOwnerId || this.fullscreen) {
      return;
    }
    const immersive = !this.systemPip && !this.hasDockedShortsComments() && this.shortsFitsWindow();
    if (this.shortsImmersive === immersive) {
      return;
    }
    this.shortsImmersive = immersive;
    const context = this.getUIContext().getHostContext();
    if (context) {
      this.navigation.applyWindowMode(context, immersive, undefined, false);
    }
  }

  private setFullscreen(entered: boolean): void {
    if (this.standby || this.navigation.owner !== this.watchOwnerId) {
      return;
    }
    if (entered !== this.fullscreen) {
      this.fullscreenZoom = FULLSCREEN_FIT;
      this.pinchStartZoom = undefined;
    }
    if (entered !== this.fullscreen && entered) {
      this.restoreInlineLiveChat = this.liveChatOpen;
      this.fullscreenChatDismissed = false;
    }
    this.fullscreen = entered;
    this.navigation.fullscreen = entered;
    this.applyVideoFraming();
    if (entered) {
      this.syncFullscreenChat();
      this.scrollToLiveEdge();
    } else if (this.liveChatOpen && !this.restoreInlineLiveChat) {
      this.closeLiveChat();
    } else if (this.liveChatOpen) {
      this.scrollToLiveEdge();
    }
    clearTimeout(this.controlsTimer);
    this.videoControlsVisible = TELEVISION;
    this.menu = '';
    if (TELEVISION || (entered && this.isPaused && !this.officialControls)) {
      this.showVideoControls();
    }
    const context = this.getUIContext().getHostContext();
    if (!context) {
      return;
    }
    const immerseShort = !entered && this.shortsWindowActive && !this.systemPip &&
      !this.hasDockedShortsComments() && this.shortsFitsWindow();
    this.shortsImmersive = immerseShort;
    const landscapeFullscreen = WindowDisplayAdapter.isExternalProjectedDisplay()
      ? window.Orientation.LANDSCAPE
      : window.Orientation.AUTO_ROTATION_LANDSCAPE;
    const orientation = entered ?
      (this.initialVideo.shorts && this.videoAspect < 1 && !WindowDisplayAdapter.isExternalProjectedDisplay()
        ? window.Orientation.PORTRAIT : landscapeFullscreen) :
      WindowDisplayAdapter.preferredBrowseOrientation();
    this.navigation.applyWindowMode(context, entered || immerseShort, orientation, entered);
  }

  private applyVideoFraming(): void {
    const native = this.nativeControl;
    if (!(native instanceof MpvControlPlayer)) {
      return;
    }
    const fullscreen = this.fullscreen && !this.systemPip && !this.minimized;
    native.setCover(!this.systemPip && (fullscreen ? this.fullscreenZoom >= 0 : this.shortsFitsWindow()));
    native.setZoom(fullscreen ? Math.max(0, this.fullscreenZoom) : 0);
  }

  private hasWideWatchLayout(): boolean {
    return !this.initialVideo.shorts && this.availableWidth >= 600 && this.availableHeight > 0;
  }

  private wideWatchVideoHeight(): number | undefined {
    if (this.fullscreen || this.minimized || !this.hasWideWatchLayout()) {
      return undefined;
    }
    const stageWidth = this.watchVideoStageWidth() || this.availableWidth;
    const naturalHeight = stageWidth / this.videoAspect;
    if (this.videoAspect < 1) {
      return Math.min(naturalHeight, this.availableHeight * 0.68);
    }
    if (this.availableWidth > this.availableHeight) {
      // Cap non-fullscreen wide landscape video so transport controls and title/actions stay visible
      // on SuperDesktop / tablets / 2in1 instead of overflowing >=100% of viewport height.
      return Math.min(naturalHeight, Math.max(220, this.availableHeight * 0.72));
    }
    return Math.min(naturalHeight, Math.max(240, this.availableHeight * 0.62));
  }

  private watchBodyHeight(): Length {
    const video = this.wideWatchVideoHeight();
    if (video === undefined || this.availableHeight <= 0) {
      return '100%';
    }
    return Math.max(this.availableHeight, video + Math.min(350, this.availableHeight * 0.46));
  }

  private startFullscreenPinch(): void {
    if (this.fullscreen && this.nativeVisible && this.nativeControl instanceof MpvControlPlayer && !this.menu && !this.dragging) {
      this.pinchStartZoom = this.fullscreenZoom;
      if (this.followingShortDrag) {
        this.followingShortDrag = false;
        this.onShortDragCancel();
      }
    }
  }

  private updateFullscreenPinch(scale: number): void {
    const start = this.pinchStartZoom;
    if (start === undefined || !Number.isFinite(scale) || scale <= 0) {
      return;
    }
    const delta = Math.log2(scale);
    if (start === FULLSCREEN_FIT) {
      // The first outward gesture snaps to cover without adding extra crop.
      if (delta < PINCH_THRESHOLD || this.fullscreenZoom !== FULLSCREEN_FIT) {
        return;
      }
      this.fullscreenZoom = 0;
    } else {
      const next = start + delta;
      this.fullscreenZoom = next < -PINCH_THRESHOLD ? FULLSCREEN_FIT : Math.max(0, Math.min(2, next));
    }
    this.applyVideoFraming();
  }

  private handleBack(): boolean {
    if (this.menu) {
      this.closePlayerMenu();
      return true;
    }
    if (this.liveChatOpen && !this.fullscreen) {
      this.closeLiveChat();
      return true;
    }
    if (this.hasDockedComments() && this.replyParent) {
      this.backToComments();
      return true;
    }
    if (this.initialVideo.shorts && this.commentsOpen) {
      if (this.replyParent) {
        this.backToComments();
      } else {
        this.closeComments();
      }
      return true;
    }
    if (this.fullscreen && this.fullScreenExit) {
      this.fullScreenExit.exitFullScreen();
      return true;
    }
    if (this.nativeFullscreen) {
      this.nativeFullscreen = false;
      this.setFullscreen(false);
      return true;
    }
    if (this.minimized) {
      this.setMinimizedAnimated(false);
      return true;
    }
    if (this.replyParent) {
      this.backToComments();
      return true;
    }
    if (this.commentsOpen) {
      this.closeComments();
      return true;
    }
    if (!TELEVISION && !this.initialVideo.shorts && !this.playerError && !this.embeddingBlocked) {
      this.minimizePlayer();
      return true;
    }
    this.onClose();
    return true;
  }

  private handleVideoSwipe(offset: number): void {
    if (Math.abs(offset) < 32) {
      return;
    }
    if (offset > 0) {
      if (this.fullscreen) {
        if (this.fullScreenExit) {
          this.fullScreenExit.exitFullScreen();
        } else {
          this.nativeFullscreen = false;
          this.setFullscreen(false);
        }
      } else {
        this.minimizePlayer();
      }
    } else if (this.minimized) {
      this.setMinimizedAnimated(false);
    } else if (!this.fullscreen) {
      this.nativeFullscreen = true;
      this.setFullscreen(true);
    }
  }

  private clearVerticalHudTimer(): void {
    if (this.verticalHudHideTimer >= 0) {
      clearTimeout(this.verticalHudHideTimer);
      this.verticalHudHideTimer = -1;
    }
  }

  private applyWindowBrightness(value: number): void {
    const target = Math.max(0.01, Math.min(1.0, value));
    this.gestureBrightnessValue = target;
    this.cachedWindowBrightness = target;
    this.windowBrightnessModified = true;
    if (this.mainWindowRef) {
      try {
        this.mainWindowRef.setWindowBrightness(target).catch(() => {});
      } catch (_) {}
      return;
    }
    const hostContext = this.getUIContext().getHostContext();
    if (!hostContext) {
      return;
    }
    window.getLastWindow(hostContext).then(win => {
      this.mainWindowRef = win;
      if (this.windowBrightnessModified) {
        win.setWindowBrightness(this.gestureBrightnessValue).catch(() => {});
      }
    }).catch(() => {});
  }

  private restoreWindowBrightness(): void {
    if (!this.windowBrightnessModified) {
      return;
    }
    this.windowBrightnessModified = false;
    this.gestureBrightnessValue = -1;
    this.cachedWindowBrightness = -1;
    if (this.mainWindowRef) {
      try {
        this.mainWindowRef.setWindowBrightness(-1).catch(() => {});
      } catch (_) {}
      return;
    }
    const hostContext = this.getUIContext().getHostContext();
    if (!hostContext) {
      return;
    }
    window.getLastWindow(hostContext).then(win => {
      this.mainWindowRef = win;
      win.setWindowBrightness(-1).catch(() => {});
    }).catch(() => {});
  }

  private touchDownSignature(event: TouchEvent): string {
    const t = event.touches && event.touches.length > 0 ? event.touches[0] : undefined;
    if (!t) {
      return '';
    }
    const wx = Number.isFinite(Number(t.windowX)) ? Math.round(Number(t.windowX) * 10) : 0;
    const wy = Number.isFinite(Number(t.windowY)) ? Math.round(Number(t.windowY) * 10) : 0;
    return t.id.toString() + ':' + wx.toString() + ':' + wy.toString();
  }

  private clearVolumeInitTimer(): void {
    if (this.volumeInitTimer >= 0) {
      clearTimeout(this.volumeInitTimer);
      this.volumeInitTimer = -1;
    }
  }

  private resetVerticalGestureState(restoreBrightness: boolean): void {
    this.clearVerticalHudTimer();
    this.clearVolumeInitTimer();
    this.verticalGestureActive = false;
    this.verticalGestureSide = 'none';
    this.verticalHudKind = '';
    this.volumePanelMounted = false;
    this.controlSurfaceTouch = false;
    this.playbackTouchActive = false;
    this.playbackTouchDownWindowX = Number.NaN;
    this.playbackTouchDownWindowY = Number.NaN;
    if (restoreBrightness) {
      this.restoreWindowBrightness();
    }
  }

  private startVerticalPlayerGesture(event: GestureEvent): void {
    if (TELEVISION || this.initialVideo.shorts || this.minimized || this.standby || this.inBackground ||
      this.officialControls || this.usingDirectPlayer || this.menu || this.commentsOverlayPlayer() ||
      this.dragging || this.horizontalSeekActive || Date.now() - this.horizontalSeekEndedAt <= 150 ||
      this.longPressSpeedActive || this.pinchStartZoom !== undefined ||
      Date.now() - this.pinchEndedAt <= 250 || this.controlSurfaceTouch) {
      return;
    }
    if (Math.abs(event.offsetX) > Math.abs(event.offsetY) * 1.15) {
      return;
    }
    const finger = event.fingerList && event.fingerList.length > 0 ? event.fingerList[0] : undefined;
    const areaW = Number(event.target?.area?.width);
    const areaH = Number(event.target?.area?.height);
    const width = Number.isFinite(areaW) && areaW > 0
      ? areaW
      : (this.playbackSurfaceWidth > 0 ? this.playbackSurfaceWidth : this.availableWidth);
    const height = Number.isFinite(areaH) && areaH > 0
      ? areaH
      : (this.playbackSurfaceHeight > 0 ? this.playbackSurfaceHeight : 220);
    const gp = event.target?.area?.globalPosition;
    const originX = gp && Number.isFinite(Number(gp.x)) ? Number(gp.x) : this.playbackSurfaceGlobalX;
    const originY = gp && Number.isFinite(Number(gp.y)) ? Number(gp.y) : this.playbackSurfaceGlobalY;
    let localX = finger ? finger.localX : Number.NaN;
    let localY = finger ? finger.localY : Number.NaN;
    if (Number.isFinite(this.playbackTouchDownWindowX) && Number.isFinite(this.playbackTouchDownWindowY)) {
      const dx = this.playbackTouchDownWindowX - originX;
      const dy = this.playbackTouchDownWindowY - originY;
      if (dx >= 0 && dx <= width && dy >= 0 && dy <= height) {
        localX = dx;
        localY = dy;
      }
    }
    if (!Number.isFinite(localX) || !Number.isFinite(localY)) {
      return;
    }
    const zone = classifyVerticalGestureZone(localX, localY, width, height,
      this.videoControlsVisible, this.fullscreen);
    if (zone === 'none') {
      return;
    }
    if (zone === 'fullscreen') {
      this.verticalGestureActive = true;
      this.verticalGestureSide = 'fullscreen';
      return;
    }
    this.clearVerticalHudTimer();
    this.clearVolumeInitTimer();
    if (zone === 'brightness') {
      let startBrightness = this.gestureBrightnessValue;
      if (this.mainWindowRef) {
        try {
          const prop = this.mainWindowRef.getWindowProperties().brightness;
          if (Number.isFinite(prop) && prop >= 0 && prop <= 1) {
            this.cachedWindowBrightness = prop;
            startBrightness = prop;
          }
        } catch (_) {}
      }
      if (!Number.isFinite(startBrightness) || startBrightness < 0 || startBrightness > 1) {
        startBrightness = this.cachedWindowBrightness >= 0 && this.cachedWindowBrightness <= 1
          ? this.cachedWindowBrightness
          : DEFAULT_BRIGHTNESS_START;
      }
      this.gestureBrightnessStart = startBrightness;
      this.verticalGestureActive = true;
      this.verticalGestureSide = 'brightness';
      this.verticalHudKind = 'brightness';
      this.volumePanelMounted = false;
      this.verticalHudPercent = Math.round(startBrightness * 100);
      this.updateVerticalPlayerGesture(event.offsetY);
      return;
    }
    try {
      const vm = audio.getAudioManager().getVolumeManager();
      const usage = audio.StreamUsage.STREAM_USAGE_MOVIE;
      const minVol = vm.getMinVolumeByStream(usage);
      const maxVol = vm.getMaxVolumeByStream(usage);
      const currentVol = vm.getVolumeByStream(usage);
      if (!Number.isFinite(minVol) || !Number.isFinite(maxVol) || maxVol <= minVol) {
        return;
      }
      const clampedStart = Math.max(minVol, Math.min(maxVol, Number.isFinite(currentVol) ? currentVol : minVol));
      const wasMounted = this.volumePanelMounted;
      this.gestureVolumeMin = minVol;
      this.gestureVolumeMax = maxVol;
      this.gestureVolumeStart = clampedStart;
      this.gestureVolumeLevel = clampedStart;
      this.volumePanelMounted = true;
      this.verticalGestureActive = true;
      this.verticalGestureSide = 'volume';
      this.verticalHudKind = 'volume';
      this.verticalHudPercent = volumePercent(clampedStart, minVol, maxVol);
      const initialLevel = computeVolumeFromDrag(clampedStart, minVol, maxVol, event.offsetY, height);
      if (wasMounted) {
        if (initialLevel !== clampedStart) {
          this.gestureVolumeLevel = initialLevel;
          this.verticalHudPercent = volumePercent(initialLevel, minVol, maxVol);
        }
      } else if (initialLevel !== clampedStart) {
        this.verticalHudPercent = volumePercent(initialLevel, minVol, maxVol);
        this.volumeInitTimer = setTimeout(() => {
          this.volumeInitTimer = -1;
          if (this.verticalGestureActive && this.verticalGestureSide === 'volume' && this.volumePanelMounted) {
            this.gestureVolumeLevel = initialLevel;
          }
        }, 16);
      }
    } catch (_) {
      this.verticalGestureActive = false;
      this.verticalGestureSide = 'none';
      this.volumePanelMounted = false;
    }
  }

  private updateVerticalPlayerGesture(offsetY: number): void {
    if (!this.verticalGestureActive) {
      return;
    }
    const height = this.playbackSurfaceHeight > 0 ? this.playbackSurfaceHeight : 220;
    if (this.verticalGestureSide === 'brightness') {
      const next = computeBrightnessFromDrag(this.gestureBrightnessStart, offsetY, height);
      const nextPercent = Math.round(next * 100);
      if (nextPercent !== this.verticalHudPercent || !this.windowBrightnessModified) {
        this.verticalHudPercent = nextPercent;
        this.applyWindowBrightness(next);
      }
    } else if (this.verticalGestureSide === 'volume') {
      const nextLevel = computeVolumeFromDrag(
        this.gestureVolumeStart,
        this.gestureVolumeMin,
        this.gestureVolumeMax,
        offsetY,
        height
      );
      this.clearVolumeInitTimer();
      if (nextLevel !== this.gestureVolumeLevel) {
        this.gestureVolumeLevel = nextLevel;
        this.verticalHudPercent = volumePercent(nextLevel, this.gestureVolumeMin, this.gestureVolumeMax);
      }
    }
  }

  private finishVerticalPlayerGesture(offsetY: number = 0, cancelled: boolean = false): void {
    if (!this.verticalGestureActive) {
      return;
    }
    const side = this.verticalGestureSide;
    this.clearVolumeInitTimer();
    this.verticalGestureActive = false;
    this.verticalGestureSide = 'none';
    this.verticalGestureEndedAt = Date.now();
    if (side === 'fullscreen') {
      if (!cancelled) {
        this.handleVideoSwipe(offsetY);
      }
      return;
    }
    if (side === 'volume' && !cancelled) {
      const height = this.playbackSurfaceHeight > 0 ? this.playbackSurfaceHeight : 220;
      const finalLevel = computeVolumeFromDrag(
        this.gestureVolumeStart,
        this.gestureVolumeMin,
        this.gestureVolumeMax,
        offsetY,
        height
      );
      if (finalLevel !== this.gestureVolumeLevel) {
        this.gestureVolumeLevel = finalLevel;
        this.verticalHudPercent = volumePercent(finalLevel, this.gestureVolumeMin, this.gestureVolumeMax);
      }
    }
    this.clearVerticalHudTimer();
    this.verticalHudHideTimer = setTimeout(() => {
      this.verticalHudHideTimer = -1;
      this.verticalHudKind = '';
      this.volumePanelMounted = false;
    }, 650);
  }

  private verticalHudIcon(): Resource {
    if (this.verticalHudKind === 'brightness') {
      return this.verticalHudPercent <= 35 ? $r('sys.symbol.sun_min') : $r('sys.symbol.sun_max_fill');
    }
    if (this.verticalHudPercent <= 0) {
      return $r('sys.symbol.speaker_slash_fill');
    }
    if (this.verticalHudPercent <= 33) {
      return $r('sys.symbol.speaker_wave_1_fill');
    }
    if (this.verticalHudPercent <= 66) {
      return $r('sys.symbol.speaker_wave_2_fill');
    }
    return $r('sys.symbol.speaker_wave_3_fill');
  }

  private verticalHudLabel(): string {
    const title = this.verticalHudKind === 'brightness' ? tr('亮度', this.uiLocale) : tr('音量', this.uiLocale);
    return title + ' ' + this.verticalHudPercent.toString() + '%';
  }

  private setMinimizedAnimated(next: boolean): void {
    if (this.minimized === next) {
      return;
    }
    if (this.systemPip || this.inBackground || this.initialVideo.shorts) {
      this.minimized = next;
      return;
    }
    this.getUIContext().animateTo({ duration: 280, curve: Curve.FastOutSlowIn }, () => {
      this.minimized = next;
    });
  }

  private minimizePlayer(): void {
    this.menu = '';
    if (this.fullscreen) {
      if (this.fullScreenExit) {
        this.fullScreenExit.exitFullScreen();
      } else {
        this.nativeFullscreen = false;
        this.setFullscreen(false);
      }
    }
    this.setMinimizedAnimated(true);
  }

  private switchPlayerControls(official: boolean): void {
    this.menu = '';
    this.officialControls = official;
    if (official) {
      this.firstPartySource = false;
      this.stopSystemPip();
    } else {
      this.captionsRequested = false;
    }
    this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
  }

  @Builder
  videoHeader() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([SURFACE])
      }.width(36).height(36).backgroundColor(Color.Transparent).attributeModifier(this.transportGlassModifier)
        .accessibilityText(this.fullscreen
          ? tr('退出全屏', this.uiLocale)
          : ((!TELEVISION && !this.initialVideo.shorts && !this.playerError && !this.embeddingBlocked)
            ? tr('最小化为小窗', this.uiLocale)
            : tr('返回', this.uiLocale)))
        .onClick(() => this.handleBack())
      Blank()
      if (this.officialControls && !this.usingDirectPlayer) {
        Button(tr('返回应用控件', this.uiLocale), { type: ButtonType.Capsule })
          .height(34).fontSize(12).fontColor(SURFACE)
          .backgroundColor(Color.Transparent).attributeModifier(this.transportGlassModifier)
          .onClick(() => this.switchPlayerControls(false))
      } else if (!this.usingDirectPlayer && this.videoControlsVisible) {
        this.playerButtonGroup()
      }
    }.width('100%').height('100%').padding({
      left: 20,
      right: (IS_PC_DEVICE && !this.hasDockedComments()) ? (20 + PC_WINDOW_CONTROLS_AVOID_RIGHT) : 20
    })
  }

  @Builder
  centerPlaybackButton() {
    Row({ space: 63 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.backward_end_fill')).fontSize(22).fontColor([SURFACE])
      }.width(49).height(49).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)
        .enabled(this.hasPreviousVideo).accessibilityText(tr('上一条', this.uiLocale)).onClick(() => this.onPreviousVideo())
      Button({ type: ButtonType.Circle }) {
        if (this.isPlaying) {
          SymbolGlyph($r('sys.symbol.pause_fill')).fontSize(31).fontColor([SURFACE])
        } else {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(32).fontColor([SURFACE])
        }
      }.width(68).height(68).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)
        .accessibilityText(this.isPlaying ? tr('暂停播放', this.uiLocale) : tr('继续播放', this.uiLocale)).onClick(() => this.togglePlayback())
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.forward_end_fill')).fontSize(22).fontColor([SURFACE])
      }.width(49).height(49).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)
        .enabled(this.hasNextVideo())
        .accessibilityText(tr('下一条', this.uiLocale)).onClick(() => this.openNextVideo())
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  miniCloseButton() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([SURFACE])
      }.width(32).height(32).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)
        .accessibilityText(tr('关闭', this.uiLocale)).onClick(() => this.onClose())
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  private updateNativeSurface(area: Area): void {
    const ui = this.getUIContext();
    const width = Math.round(ui.vp2px(Number(area.width)));
    const height = Math.round(ui.vp2px(Number(area.height)));
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
      return;
    }
    if (width === this.nativeSurfaceWidth && height === this.nativeSurfaceHeight) {
      return;
    }
    this.nativeSurfaceWidth = width;
    this.nativeSurfaceHeight = height;
    if (this.nativeControl instanceof MpvControlPlayer) {
      this.nativeControl.resize(width, height);
      this.qualityCandidate?.resize(width, height);
      this.applyVideoFraming();
    }
  }

  private shortCommentLabel(label: string, fallback: string): string {
    const count = label.match(/[0-9]+(?:[.,，\s\u00A0][0-9]+)*(?:[\s\u00A0]*(?:(?:тыс|млн|млрд|Tsd|Mio|Mrd|tys|mln|mld|mila|mil)\.?|[千万萬亿億천만]|[KMB])(?![A-Za-z\u0400-\u04FF]))?/i)?.[0] || fallback;
    if (!count) {
      return tr('评论', this.uiLocale);
    }
    return /(?:(?:тыс|млн|млрд|Tsd|Mio|Mrd|tys|mln|mld|mila|mil)\.?|[千万萬亿億천만]|[KMB])(?![A-Za-z\u0400-\u04FF])/i.test(count) ||
      Number(count.replace(/[.,，\s\u00A0]/g, '')) > 99 ? '99+' : count;
  }

  @Builder
  shortOverlay() {
    Row() {
      Column({ space: 6 }) {
        if (this.channel) {
          Row({ space: 7 }) {
            if (this.channelAvatar) {
              Image(this.channelAvatar).width(27).height(27).borderRadius(14).objectFit(ImageFit.Cover)
                .draggable(false).sourceSize({ width: 84, height: 84 })
            }
            Text(this.channel).fontSize(14).fontWeight(FontWeight.Bold).fontColor(SURFACE)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .textShadow({ radius: 5, color: BACKGROUND, offsetY: 1 })
          }.onClick(() => this.openChannel())
        }
        Text(this.title).fontSize(14).fontColor(SURFACE).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textShadow({ radius: 6, color: BACKGROUND, offsetY: 1 })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding({ right: 12, bottom: 4 })
        .hitTestBehavior(HitTestMode.Transparent)
      Column({ space: 8 }) {
        ShortAction({ icon: this.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'),
          label: this.likes || this.shortsCounts?.likes || tr('点赞', this.uiLocale), spoken: this.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale),
          onPress: () => this.interact('like') })
        ShortAction({ icon: $r('sys.symbol.message'),
          label: this.shortCommentLabel(this.commentCount, this.shortsCounts?.comments || ''),
          spoken: tr('展开评论', this.uiLocale), onPress: () => this.openComments() })
        ShortAction({ icon: $r('sys.symbol.share'), label: tr('分享', this.uiLocale), spoken: tr('分享', this.uiLocale), onPress: () => this.shareVideo() })
        ShortAction({ icon: $r('sys.symbol.arrow_down_to_line'),
          label: this.downloadMounted ? this.downloadPercent.toString() + '%' : tr('下载视频', this.uiLocale), spoken: tr('下载视频', this.uiLocale),
          onPress: () => this.requestVideoDownload() })
      }
    }.width('100%').padding({ left: 18, right: 12 })
      .alignItems(VerticalAlign.Bottom).hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  nativeVideoLayer(alternate: boolean) {
    XComponent({ id: 'qtube-native-video-' + this.watchOwnerId + (alternate ? '-alternate' : ''),
      type: XComponentType.SURFACE, controller: alternate ? this.alternateSurface : this.nativeSurface })
      .onLoad(() => {
        if (alternate) {
          this.alternateSurfaceId = this.alternateSurface.getXComponentSurfaceId();
        } else {
          this.nativeSurfaceId = this.nativeSurface.getXComponentSurfaceId();
          if (this.params?.localPath) {
            this.openInitialVideo();
          } else if (this.shouldUseBridgeMedia() && !this.bridgeFallbackWeb && !this.nativeControl?.isActive() &&
            this.bridgeInitialStartedGen !== this.generation && !(this.inBackground && this.standby)) {
            this.bridgeInitialStartedGen = this.generation;
            this.openInitialVideo();
          } else if (this.usesNativePlayback() && !this.nativeControl?.isActive()) {
            if (this.liveManifest && !this.triedLiveManifest) {
              this.openLiveHls(this.generation);
            } else if (!this.usingFragments && this.relay) {
              this.startAudioHandoff(this.generation);
            }
          }
        }
      })
      .width('100%').height('100%').renderFit(RenderFit.RESIZE_CONTAIN)
      .onAreaChange((_oldArea: Area, area: Area) => { if (alternate === this.alternateSurfaceActive) { this.updateNativeSurface(area); } })
      .visibility(this.usesNativePlayback() ? Visibility.Visible : Visibility.None)
      .zIndex(this.usesNativePlayback() ? (alternate === this.alternateSurfaceActive ? 1 : 0) : -1)
      .hitTestBehavior(alternate === this.alternateSurfaceActive ? HitTestMode.Default : HitTestMode.None)
      .gesture(TapGesture({ distanceThreshold: 8 }).onAction(() => {
        if (alternate !== this.alternateSurfaceActive) {
          return;
        }
        if (this.longPressSpeedActive || Date.now() - this.longPressEndedAt < 300 ||
          this.horizontalSeekActive || Date.now() - this.horizontalSeekEndedAt < 250 ||
          this.verticalGestureActive || Date.now() - this.verticalGestureEndedAt < 250) {
          return;
        }
        if (this.minimized) {
          if (this.followingMiniDrag || Date.now() - this.miniDragEndedAt < 250) {
            return;
          }
          this.setMinimizedAnimated(false);
          this.showVideoControls();
        } else if (this.initialVideo.shorts) {
          this.tapVideo();
        } else {
          this.toggleVideoControls();
        }
      }))
  }

  @Builder
  playback() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (TELEVISION && !this.standby) {
        Button()
          .id(TV_PLAYBACK_SURFACE).width(1).height(1).position({ x: 0, y: 0 })
          .backgroundColor(Color.Transparent).opacity(0.01).focusable(true)
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
          .onKeyEvent((event: KeyEvent): boolean => this.handleTvPlaybackKey(event))
      }
      Stack({ alignContent: Alignment.Center }) {
        if (this.initialVideo.shorts && !this.nativeVisible) {
          Image(this.wrapBridgeImage('https://i.ytimg.com/vi/' + (this.params?.id ?? this.initialVideo.id) + '/hqdefault.jpg'))
            .width('100%').height('100%').objectFit(this.shortsFitsWindow() ? ImageFit.Cover : ImageFit.Contain)
            .draggable(false).sourceSize({ width: 480, height: 360 })
            .zIndex(2).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
        }
        if (this.qualitySourceMounted) {
          ForEach([this.qualitySourceRevision], (rev: number) => {
          Web({ src: 'about:blank', controller: this.qualitySourceController })
            .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
            .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None)
            .accessibilityLevel('no-hide-descendants').focusable(false)
            .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(false)
            .enableWebAVSession(false).javaScriptOnDocumentStart(this.fragmentScripts())
            .onControllerAttached(() => {
              if (rev !== this.qualitySourceRevision) {
                return;
              }
              this.alternateSourceAttached = true;
              WebPowerCoordinator.markWebReady();
              this.qualitySourceController.setAudioMuted(true);
            })
            .onRenderExited(event => {
              if (rev !== this.qualitySourceRevision) {
                return;
              }
              WebPowerCoordinator.noteRendererExited(this.qualityWebOwner, event?.renderExitReason);
              this.alternateSourceAttached = false;
              this.cancelQualityStage();
              if (!this.usingAlternateSource) {
                this.qualitySourceMounted = false;
              } else if (!this.nativeControl?.isActive() && !this.sabrSource && !this.liveHlsRelay) {
                this.usingAlternateSource = false;
                this.qualitySourceMounted = false;
                this.stopPlayerPolling();
                this.readingFragmentsGen = -1;
                this.sourceWebSleeping = true;
                WebPowerCoordinator.releaseOnly(this.sourceWebOwner, true);
              } else {
                this.sourceWebSleeping = true;
                WebPowerCoordinator.releaseOnly(this.sourceWebOwner, true);
              }
            })
            .onRenderProcessNotResponding(data => {
              if (rev === this.qualitySourceRevision) {
                WebPowerCoordinator.noteRendererNotResponding(this.qualitySourceController, this.qualityWebOwner, data);
              }
            })
            .onDisAppear(() => {
              if (rev !== this.qualitySourceRevision) {
                return;
              }
              WebPowerCoordinator.releaseOnly(this.qualityWebOwner);
              this.alternateSourceAttached = false;
            })
          }, (rev: number) => rev.toString())
        }
        if (!this.params?.localPath && (!this.shouldUseBridgeMedia() || this.bridgeFallbackWeb)) {
        ForEach([this.sourceWebRevision], (rev: number) => {
        Web({ src: 'about:blank', controller: this.controller })
          .mediaOptions(this.usesNativePlayback() ?
            { audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT } :
            { audioExclusive: true })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .fileAccess(false)
          .mediaPlayGestureAccess(false)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart(this.fragmentScripts())
          .enableNativeMediaPlayer({
            enable: AppStorage.get<boolean>('qtubeNativeProbe') === true, shouldOverlay: false
          })
          .onControllerAttached(() => {
            if (rev !== this.sourceWebRevision) {
              return;
            }
            this.sourceAttached = true;
            WebPowerCoordinator.markWebReady();
            const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
            if (context && AppStorage.get<boolean>('qtubeNativeProbe') === true) {
              this.controller.onCreateNativeMediaPlayer((handler, info) => {
                const native = probeNativeTakeover(handler, info, context, this.pendingFragments,
                  this.relayUrl || undefined, this.backgroundPlayback);
                if (native) {
                  this.nativeControl = native;
                  this.restartingAudioForSeek = false;
                  native.setTimelineBase(this.relayTimelineBase);
                  const generation = this.generation;
                  if (this.relay) {
                    native.setStartHandler(() => {
                      if (generation === this.generation && this.nativeControl === native &&
                        (this.inBackground || AppStorage.get<boolean>('qtubeDeferredRelay') !== true)) {
                        this.controlPlayer('window.qtubeCommitBackground?.()');
                      }
                    });
                  }
                  native.setCompletionHandler(() => {
                    if (generation === this.generation) {
                      this.playbackStarted = true;
                      this.playNextRecommendation();
                    }
                  });
                  this.publishMediaPresentation();
                  this.pendingFragments = undefined;
                }
                return native;
              });
            }
            if (this.pendingOpenLink) {
              const pending = this.pendingOpenLink;
              this.pendingOpenLink = undefined;
              if (this.inBackground && this.standby) {
                this.standbyStopped = true;
                this.syncSourceWebPower(true);
              } else {
                this.openLink(pending.id, pending.start, pending.autoplay, pending.keepAudio);
              }
            } else if (this.inBackground && this.standby) {
              this.standbyStopped = true;
              this.syncSourceWebPower(true);
            } else if (!(this.shouldUseBridgeMedia() && !this.bridgeFallbackWeb &&
              this.bridgeInitialStartedGen === this.generation)) {
              this.openInitialVideo();
            }
          })
          .onRenderExited(event => {
            if (rev !== this.sourceWebRevision) {
              return;
            }
            WebPowerCoordinator.noteRendererExited(this.sourceWebOwner, event?.renderExitReason);
            this.sourceAttached = false;
            if (!this.nativeControl?.isActive() && !this.sabrSource && !this.liveHlsRelay) {
              this.stopPlayerPolling();
              this.readingFragmentsGen = -1;
              if (!this.standby && !this.inBackground && !this.playerError && !this.embeddingBlocked &&
                this.params?.id && this.sourceRenderRetries < 2) {
                this.sourceRenderRetries++;
                hilog.warn(0x0, TAG, 'Source WebView renderer exited before native start; remounting controller');
                this.controller = new webview.WebviewController();
                this.sourceWebRevision++;
              } else if (this.standby) {
                this.standbyStopped = true;
                this.closeRelay();
                this.syncSourceWebPower(true);
              } else {
                if (!this.inBackground && !this.playerError && !this.embeddingBlocked && this.params?.id) {
                  this.isPlaying = false;
                  this.isPaused = false;
                  this.backgroundPlayback?.update(false, this.title);
                  this.playerError = tr('播放器加载失败，请重试。', this.uiLocale);
                  this.syncKeepScreenOn();
                  this.showVideoControls();
                }
                this.sourceWebSleeping = true;
                WebPowerCoordinator.releaseOnly(this.sourceWebOwner, true);
              }
            } else if (!this.usingAlternateSource) {
              this.sourceWebSleeping = true;
              WebPowerCoordinator.releaseOnly(this.sourceWebOwner, true);
            }
          })
          .onRenderProcessNotResponding(data => {
            if (rev === this.sourceWebRevision) {
              WebPowerCoordinator.noteRendererNotResponding(this.controller, this.sourceWebOwner, data);
            }
          })
          .onErrorReceive(event => {
            if (rev !== this.sourceWebRevision) {
              return;
            }
            if (event?.request.isMainFrame()) {
              if (this.nativeControl?.isActive() || this.sabrSource || this.liveHlsRelay || this.usingAlternateSource) {
                hilog.warn(0x0, TAG, 'Ignoring web main-frame error %{public}d during active native playback', event.error.getErrorCode());
                return;
              }
              this.stopPlayerPolling();
              this.backgroundPlayback?.update(false, this.title);
              this.playerError = tr('无法连接 YouTube，请检查网络后重试', this.uiLocale);
              this.syncSourceWebPower();
              this.syncKeepScreenOn();
              hilog.warn(0x0, TAG, 'Main-frame load error %{public}d', event.error.getErrorCode());
            }
          })
          .onDisAppear(() => {
            if (rev !== this.sourceWebRevision) {
              return;
            }
            WebPowerCoordinator.releaseOnly(this.sourceWebOwner);
            this.sourceAttached = false;
          })
          .onFullScreenEnter(event => {
            this.fullScreenExit = event.handler;
            this.setFullscreen(true);
          })
          .onFullScreenExit(() => {
            this.fullScreenExit = undefined;
            this.setFullscreen(false);
          })
          .width('100%').height('100%').backgroundColor(BACKGROUND)
          .opacity(this.usesNativePlayback() ? 0 : 1)
          .visibility(this.showsPauseCover() && !this.usesNativePlayback() ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.usesNativePlayback() ? 'no-hide-descendants' : 'auto')
          .focusable(!TELEVISION && !this.usesNativePlayback())
          .hitTestBehavior(this.usesNativePlayback() ? HitTestMode.None : HitTestMode.Default)
          .parallelGesture(TapGesture({ distanceThreshold: 8 })
            .onAction(() => this.tapVideo()))
        }, (rev: number) => rev.toString())
        }
        if (this.params?.localPath || AppStorage.get<string>('qtubeMseSource') === 'rolling') {
          this.nativeVideoLayer(false)
          this.nativeVideoLayer(true)
        }
        if (this.usesNativePlayback() && !this.nativeVisible && !this.playerError && !this.isPaused && !this.minimized &&
          !this.standby && !this.inBackground) {
          LoadingProgress().width(36).height(36).color(SURFACE).zIndex(3)
            .accessibilityText(tr('正在缓冲视频', this.uiLocale))
        }
        if (this.playerError && !this.minimized && !this.standby &&
          (this.embeddingBlocked || this.initialVideo.shorts || this.params?.localPath || this.fullscreen)) {
          Column({ space: 8 }) {
            Text(this.playerError).fontSize(14).fontColor(SURFACE).textAlign(TextAlign.Center)
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center }) {
              Button(tr('重试', this.uiLocale)).margin({ left: 4, right: 4, top: 4, bottom: 4 })
                .onClick(() => this.retryCurrentVideo())
              if (!this.params?.localPath) {
                Button(tr('网页验证', this.uiLocale)).margin({ left: 4, right: 4, top: 4, bottom: 4 })
                  .onClick(() => this.openInAppBrowser(true))
                Button(tr('在 YouTube 打开', this.uiLocale)).margin({ left: 4, right: 4, top: 4, bottom: 4 })
                  .onClick(() => this.openOfficialVideo())
              }
            }
          }.padding(16).zIndex(3)
        }
        if (this.showsPauseCover()) {
          Image(this.wrapBridgeImage('https://i.ytimg.com/vi/' + (this.params?.id || '') + '/mqdefault.jpg'))
            .width('100%').height('100%').objectFit(ImageFit.Contain).accessibilityLevel('no').zIndex(2)
            .draggable(false).sourceSize({ width: 320, height: 180 })
            .onClick(() => this.toggleVideoControls())
        }
        if (!this.minimized && !this.officialControls && !this.usingDirectPlayer &&
          (this.videoControlsVisible || this.playerError)) {
          Column() {
            Row()
              .width('100%')
              .height(76)
              .linearGradient({
                direction: GradientDirection.Bottom,
                colors: [['#80000000', 0.0], ['#38000000', 0.55], ['#00000000', 1.0]]
              })
            if (this.videoControlsVisible) {
              Row()
                .width('100%')
                .height(this.initialVideo.shorts ? 140 : 84)
                .linearGradient({
                  direction: GradientDirection.Top,
                  colors: [['#94000000', 0.0], ['#48000000', 0.55], ['#00000000', 1.0]]
                })
            } else {
              Blank()
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.SpaceBetween)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
          .zIndex(2)
        }
        if (!this.minimized && !this.officialControls && !this.usingDirectPlayer && !this.embeddingBlocked &&
          (this.videoControlsVisible || (!this.initialVideo.shorts &&
            (this.showsPauseCover() || (this.playerReady && this.isPaused) ||
              (!this.usesNativePlayback() && this.isWaitingToPlay && this.playerReady))))) {
          Navigation()
            .mode(NavigationMode.Stack)
            .titleMode(NavigationTitleMode.Mini)
            .hideBackButton(true)
            .hideToolBar(true)
            .title({ builder: this.centerPlaybackButton, height: 76 }, { backgroundColor: Color.Transparent })
            .width(304).height(76).backgroundColor(Color.Transparent).zIndex(3)
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down) {
                this.controlSurfaceTouchDownSig = this.touchDownSignature(event);
                this.controlSurfaceTouchDownAt = Date.now();
                this.controlSurfaceTouch = true;
              } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                this.controlSurfaceTouch = false;
              }
            })
        }
      }.width('100%').height('100%')
      if (this.longPressSpeedActive && !this.minimized && !this.standby) {
        Row() {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.fast_fill')).fontSize(14).fontColor([SURFACE])
            Text(this.longPressDisplayLabel())
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(SURFACE)
          }.height(32).padding({ left: 14, right: 14 }).borderRadius(16)
            .backgroundColor('#C8181818').border({ width: 0.75, color: '#33FFFFFF' })
        }.width('100%').justifyContent(FlexAlign.Center)
          .position({ x: 0, y: this.effectiveTopOverlayY(20, 12) })
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no').zIndex(4)
      }
      if (this.volumePanelMounted && !this.minimized && !this.standby && !this.inBackground) {
        AVVolumePanel({
          volumeLevel: this.gestureVolumeLevel,
          volumeParameter: { position: { x: -1, y: -1 } }
        })
          .width(1).height(1)
          .position({ x: -10, y: -10 })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
      }
      if (this.verticalHudKind && !this.horizontalSeekActive && !this.minimized && !this.standby) {
        Column({ space: 7 }) {
          Row({ space: 7 }) {
            SymbolGlyph(this.verticalHudIcon()).fontSize(18).fontColor([SURFACE])
            Text(this.verticalHudLabel())
              .fontSize(14).fontWeight(FontWeight.Bold).fontColor(SURFACE)
          }
          Stack({ alignContent: Alignment.Start }) {
            Row().width(124).height(3).borderRadius(1.5).backgroundColor('#4DFFFFFF')
            Row().width(Math.round(124 * Math.max(0, Math.min(1, this.verticalHudPercent / 100)))).height(3)
              .borderRadius(1.5).backgroundColor(SURFACE)
          }
        }.padding({ left: 16, right: 16, top: 11, bottom: 11 }).borderRadius(14)
          .backgroundColor('#CC181818').border({ width: 0.75, color: '#33FFFFFF' })
          .position({ x: '50%', y: '50%' }).translate({ x: '-50%', y: '-50%' })
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no').zIndex(4)
      }
      if (this.horizontalSeekActive && !this.minimized && !this.standby) {
        Column({ space: 6 }) {
          Row({ space: 6 }) {
            Text(this.clockLabel(this.seekPreview))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(SURFACE)
            Text('/ ' + this.clockLabel(this.horizontalSeekLimit))
              .fontSize(13).fontColor('#CCFFFFFF')
            Text(this.horizontalSeekDeltaLabel())
              .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.accent)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(8)
              .backgroundColor('#28FFFFFF')
          }
          Stack({ alignContent: Alignment.Start }) {
            Row().width(156).height(3).borderRadius(1.5).backgroundColor('#4DFFFFFF')
            Row().width(Math.round(156 * this.horizontalSeekFraction())).height(3).borderRadius(1.5)
              .backgroundColor(SURFACE)
          }
        }.padding({ left: 16, right: 16, top: 10, bottom: 10 }).borderRadius(14)
          .backgroundColor('#CC181818').border({ width: 0.75, color: '#33FFFFFF' })
          .position({ x: '50%', y: '50%' }).translate({ x: '-50%', y: '-50%' })
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no').zIndex(4)
      }
      if (!this.minimized && !this.standby && !this.inBackground && !this.officialControls && !this.usingDirectPlayer &&
        (this.activeCaptionText.length > 0 || (this.captionCuesLoading && this.activeCaptionVssId.length > 0))) {
        Column() {
          Text(this.activeCaptionText.length > 0
            ? this.activeCaptionText
            : (this.activeCaptionTlang
              ? tr('正在翻译字幕…', this.uiLocale)
              : tr('正在加载字幕…', this.uiLocale)))
            .fontSize(this.nativeCaptionFontSize())
            .lineHeight(this.nativeCaptionFontSize() + 5)
            .fontColor(SURFACE)
            .textAlign(TextAlign.Center)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(6)
            .backgroundColor('#B8000000')
            .textShadow({ radius: 2, color: '#CC000000', offsetY: 1 })
            .constraintSize({ maxWidth: '88%' })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .margin({ bottom: this.nativeCaptionBottomMargin() })
        .zIndex(3)
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
      }
      if (this.initialVideo.shorts && this.videoControlsVisible && !this.minimized && !this.systemPip && !this.commentsOpen) {
        Column() {
          this.shortOverlay()
        }.width('100%').margin({ bottom: (this.videoControlsVisible ? 58 : 24) + this.navigationInset })
          .zIndex(3).hitTestBehavior(HitTestMode.Transparent)
      }
      if (this.minimized && !this.systemPip && !this.standby) {
        Navigation()
          .mode(NavigationMode.Stack)
          .titleMode(NavigationTitleMode.Mini)
          .hideBackButton(true)
          .hideToolBar(true)
          .title({ builder: this.miniCloseButton, height: 36 }, { backgroundColor: Color.Transparent })
          .width(36).height(36).backgroundColor(Color.Transparent).position({ x: 7, y: 7 }).zIndex(4)
      }
      if (!this.minimized && (this.videoControlsVisible || this.officialControls || this.usingDirectPlayer ||
        this.playerError)) {
        Navigation()
          .mode(NavigationMode.Stack)
          .titleMode(NavigationTitleMode.Mini)
          .hideBackButton(true)
          .hideToolBar(true)
          .title({ builder: this.videoHeader, height: IS_PC_DEVICE ? 40 : 42 }, { backgroundColor: Color.Transparent })
          .height(IS_PC_DEVICE ? 40 : 42).width('100%')
          .position({ x: 0, y: this.effectiveTopOverlayY(16, 8) }).backgroundColor(Color.Transparent).zIndex(3)
          .transition(TransitionEffect.OPACITY)
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              this.controlSurfaceTouchDownSig = this.touchDownSignature(event);
              this.controlSurfaceTouchDownAt = Date.now();
              this.controlSurfaceTouch = true;
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.controlSurfaceTouch = false;
            }
            this.showVideoControls();
          })
      }
      if (!this.minimized && !this.officialControls && !this.usingDirectPlayer &&
        this.videoControlsVisible) {
        Row() {
          this.playbackProgress()
        }.height(36).width('94%').constraintSize({ maxWidth: 540 })
          .margin({ bottom: this.fullscreen ? 20 : Math.max(1, this.navigationInset) })
          .transition(TransitionEffect.OPACITY).zIndex(3)
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              this.controlSurfaceTouchDownSig = this.touchDownSignature(event);
              this.controlSurfaceTouchDownAt = Date.now();
              this.controlSurfaceTouch = true;
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.controlSurfaceTouch = false;
            }
            this.showVideoControls();
          })
      }
    }.width('100%').height(this.wideWatchVideoHeight())
      .onAreaChange((_oldArea: Area, area: Area) => {
        this.playbackSurfaceWidth = Number(area.width) || 0;
        this.playbackSurfaceHeight = Number(area.height) || 0;
        const gp = area.globalPosition;
        this.playbackSurfaceGlobalX = gp && Number.isFinite(Number(gp.x)) ? Number(gp.x) : 0;
        this.playbackSurfaceGlobalY = gp && Number.isFinite(Number(gp.y)) ? Number(gp.y) : 0;
      })
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          const sig = this.touchDownSignature(event);
          const now = Date.now();
          if (!this.controlSurfaceTouch || sig !== this.controlSurfaceTouchDownSig || now - this.controlSurfaceTouchDownAt > 50) {
            this.controlSurfaceTouch = false;
          }
          this.playbackTouchDownSig = sig;
          this.playbackTouchDownAt = now;
          this.playbackTouchActive = true;
          const t = event.touches && event.touches.length > 0 ? event.touches[0] : undefined;
          if (t && Number.isFinite(Number(t.windowX)) && Number.isFinite(Number(t.windowY))) {
            this.playbackTouchDownWindowX = Number(t.windowX);
            this.playbackTouchDownWindowY = Number(t.windowY);
          } else {
            this.playbackTouchDownWindowX = Number.NaN;
            this.playbackTouchDownWindowY = Number.NaN;
          }
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.playbackTouchActive = false;
          this.controlSurfaceTouch = false;
          this.playbackTouchDownWindowX = Number.NaN;
          this.playbackTouchDownWindowY = Number.NaN;
          this.endLongPressSpeed();
        }
      })
      .layoutWeight(this.fullscreen || this.minimized || this.initialVideo.shorts ? 1 : 0)
      .aspectRatio(this.fullscreen || this.minimized || this.initialVideo.shorts || this.hasWideWatchLayout() ?
        undefined : this.videoAspect)
      .constraintSize({
        minHeight: this.fullscreen || this.minimized || this.initialVideo.shorts || this.hasWideWatchLayout() ? undefined : 200,
        maxHeight: this.fullscreen || this.minimized || this.initialVideo.shorts ||
          this.hasWideWatchLayout() || !this.availableHeight ? undefined :
          Math.max(200, this.availableHeight * 0.58)
      }).backgroundColor(BACKGROUND)
      .onKeyEventDispatch(event => this.handleTvPlaybackKey(event))
      .parallelGesture(GestureGroup(GestureMode.Parallel,
        PinchGesture({ fingers: 2, distance: 5 })
          .onActionStart((event: GestureEvent) => {
            this.startFullscreenPinch();
            this.updateFullscreenPinch(event.scale);
          })
          .onActionUpdate((event: GestureEvent) => this.updateFullscreenPinch(event.scale))
          .onActionEnd(() => { this.pinchStartZoom = undefined; this.pinchEndedAt = Date.now(); })
          .onActionCancel(() => { this.pinchStartZoom = undefined; this.pinchEndedAt = Date.now(); }),
        PanGesture({ direction: this.minimized ? PanDirection.All : PanDirection.None, distance: 4 })
          .onActionStart((event: GestureEvent) => {
            if (event && this.minimized && !this.systemPip && !this.standby) {
              this.followingMiniDrag = true;
              const finger = event.fingerList?.[0];
              this.onMiniDragStart(finger ? finger.globalX : Number.NaN, finger ? finger.globalY : Number.NaN);
            }
          })
          .onActionUpdate((event: GestureEvent) => {
            if (event && this.followingMiniDrag && this.minimized) {
              const finger = event.fingerList?.[0];
              this.onMiniDragMove(finger ? finger.globalX : Number.NaN, finger ? finger.globalY : Number.NaN,
                event.offsetX, event.offsetY);
            }
          })
          .onActionEnd(() => {
            if (this.followingMiniDrag) {
              this.followingMiniDrag = false;
              this.miniDragEndedAt = Date.now();
              this.onMiniDragEnd();
            }
          })
          .onActionCancel(() => {
            if (this.followingMiniDrag) {
              this.followingMiniDrag = false;
              this.miniDragEndedAt = Date.now();
              this.onMiniDragEnd();
            }
          }),
        LongPressGesture({ repeat: false, duration: 350 })
          .onAction(() => this.startLongPressSpeed())
          .onActionEnd(() => this.endLongPressSpeed())
          .onActionCancel(() => this.endLongPressSpeed()),
        PanGesture({
          direction: (this.minimized || this.officialControls || this.usingDirectPlayer || this.menu || this.commentsOverlayPlayer())
            ? PanDirection.None
            : PanDirection.Horizontal,
          distance: 12
        })
          .onActionStart((event: GestureEvent) => {
            if (event) {
              this.startHorizontalSeek(event);
            }
          })
          .onActionUpdate((event: GestureEvent) => {
            if (event && this.horizontalSeekActive) {
              this.updateHorizontalSeek(event.offsetX);
            }
          })
          .onActionEnd(() => {
            this.finishHorizontalSeek(true);
          })
          .onActionCancel(() => {
            this.finishHorizontalSeek(false);
          }),
        PanGesture({
          direction: (this.minimized || this.officialControls || this.usingDirectPlayer || this.menu || this.commentsOverlayPlayer() || this.standby)
            ? PanDirection.None
            : PanDirection.Vertical,
          distance: this.initialVideo.shorts ? 6 : 10
        })
        .onActionStart(event => {
          if (event && this.pinchStartZoom === undefined && this.initialVideo.shorts && !this.standby && !this.minimized &&
            !this.commentsOverlayPlayer() && !this.menu && !this.dragging && !this.horizontalSeekActive &&
            !this.longPressSpeedActive) {
            this.followingShortDrag = this.onShortDragStart();
            if (this.followingShortDrag) {
              this.hideShortControls();
              this.onShortDragMove(event.offsetY);
            }
          } else if (event && !this.initialVideo.shorts) {
            this.startVerticalPlayerGesture(event);
          }
        })
        .onActionUpdate(event => {
          if (event && this.followingShortDrag) {
            this.onShortDragMove(event.offsetY);
          } else if (event && this.verticalGestureActive) {
            this.updateVerticalPlayerGesture(event.offsetY);
          } else if (event && !this.initialVideo.shorts &&
            Math.abs(event.offsetY) >= 12 && Math.abs(event.offsetY) >= Math.abs(event.offsetX)) {
            this.startVerticalPlayerGesture(event);
          }
        })
        .onActionEnd(event => {
          if (this.followingShortDrag) {
            this.followingShortDrag = false;
            if (event && !this.dragging) {
              this.onShortDragEnd(event.offsetY, event.velocityY);
            } else {
              this.onShortDragCancel();
            }
          } else if (this.verticalGestureActive) {
            this.finishVerticalPlayerGesture(event ? event.offsetY : 0, false);
          }
        })
        .onActionCancel(() => {
          if (this.followingShortDrag) {
            this.followingShortDrag = false;
            this.onShortDragCancel();
          } else if (this.verticalGestureActive) {
            this.finishVerticalPlayerGesture(0, true);
          }
        })))
  }

  @Builder
  speedMenu() {
    Column({ space: 4 }) {
      Text(tr('播放速度', this.uiLocale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      Scroll() {
        Column({ space: 2 }) {
          ForEach(this.rates, (rate: number) => {
            Button(rate.toString() + '×' + (this.rate === rate ? '  ✓' : ''), { buttonStyle: ButtonStyleMode.TEXTUAL })
              .width('100%').height(34).fontSize(14).fontColor(this.rate === rate ? this.accent : INK)
              .onClick(() => {
                this.endLongPressSpeed();
                this.applyPlaybackSpeed(rate, true);
                this.closePlayerMenu();
              })
          }, (rate: number) => rate.toString())
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: this.playerMenuMaxListHeight() }).scrollBar(BarState.Auto)
    }.width(164).padding(12)
  }

  private usesNativeCaptionOverlay(): boolean {
    return this.usesNativePlayback() || this.bridgeManifest !== undefined || this.nativeControl?.isActive() === true;
  }

  private captionRequestLocale(): BridgeLocale {
    const parsed = parseBridgeLocale(youtubeLocaleParams());
    const explicitLang = AppStorage.get<string>('qtubeContentLanguage') || '';
    if (!explicitLang) {
      if (this.uiLocale === 'zh-Hant') {
        parsed.hl = 'zh-TW';
      } else if (this.uiLocale.startsWith('zh')) {
        parsed.hl = 'zh-CN';
      } else if (this.uiLocale) {
        parsed.hl = this.uiLocale;
      }
    }
    return parsed;
  }

  private nativeCaptionFontSize(): number {
    const base = this.fullscreen ? 16 : 13;
    const step = this.fullscreen ? 3 : 2;
    const idx = Math.max(0, Math.min(3, Math.round(this.nativeCaptionSize)));
    return base + idx * step;
  }

  private nativeCaptionBottomMargin(): number {
    if (this.initialVideo.shorts) {
      return this.videoControlsVisible ? 128 : 48;
    }
    if (this.fullscreen) {
      return this.videoControlsVisible ? 66 : 24;
    }
    return this.videoControlsVisible ? 48 : 12;
  }

  private nativeCaptionSizeLabel(size: number): string {
    if (size === 0) return tr('小', this.uiLocale);
    if (size === 1) return tr('中', this.uiLocale);
    if (size === 2) return tr('大', this.uiLocale);
    return tr('特大', this.uiLocale);
  }

  private orderedTranslationLanguages(): BridgeCaptionTranslationLang[] {
    const byCode = new Map<string, BridgeCaptionTranslationLang>();
    for (let i = 0; i < this.captionTransLangs.length; i++) {
      const item = this.captionTransLangs[i];
      if (item.langCode && !byCode.has(item.langCode)) {
        byCode.set(item.langCode, item);
      }
    }
    const out: BridgeCaptionTranslationLang[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < PINNED_TRANSLATE_LANG_CODES.length; i++) {
      const code = PINNED_TRANSLATE_LANG_CODES[i];
      const found = byCode.get(code) ?? FALLBACK_TRANSLATE_LANGS.find((f: BridgeCaptionTranslationLang): boolean => f.langCode === code);
      if (found && !seen.has(found.langCode)) {
        seen.add(found.langCode);
        out.push(found);
      }
    }
    for (let i = 0; i < this.captionTransLangs.length; i++) {
      const item = this.captionTransLangs[i];
      if (item.langCode && !seen.has(item.langCode)) {
        seen.add(item.langCode);
        out.push(item);
      }
    }
    return out;
  }

  private stopCaptionSyncTimer(): void {
    if (this.captionSyncTimer >= 0) {
      clearInterval(this.captionSyncTimer);
      this.captionSyncTimer = -1;
    }
  }

  private ensureCaptionSyncTimer(): void {
    if (this.captionSyncTimer >= 0) {
      return;
    }
    if (this.captionCues.length === 0 || this.inBackground || this.standby || this.minimized) {
      return;
    }
    this.captionSyncTimer = setInterval(() => {
      if (this.captionCues.length === 0 || this.inBackground || this.standby || this.minimized) {
        this.stopCaptionSyncTimer();
        return;
      }
      this.updateActiveCaptionAtCurrentTime();
    }, 120);
  }

  private updateActiveCaptionAtCurrentTime(): void {
    const nowSec = this.nativeVisible && this.nativeControl?.isActive()
      ? this.nativeControl.currentTime()
      : this.playbackTime;
    this.updateActiveCaptionAtTime(nowSec);
  }

  private updateActiveCaptionAtTime(seconds: number): void {
    const cues = this.captionCues;
    if (cues.length === 0 || !Number.isFinite(seconds) || seconds < 0) {
      if (this.activeCaptionText !== '') {
        this.activeCaptionText = '';
      }
      return;
    }
    const nowMs = Math.round(seconds * 1000);
    let lo = 0;
    let hi = cues.length - 1;
    let rightMost = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= nowMs) {
        rightMost = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (rightMost < 0) {
      if (this.activeCaptionText !== '') {
        this.activeCaptionText = '';
      }
      return;
    }
    const activeLines: string[] = [];
    const scanMin = Math.max(0, rightMost - 16);
    for (let i = rightMost; i >= scanMin; i--) {
      const cue = cues[i];
      if (nowMs - cue.startMs > 30000) {
        break;
      }
      if (cue.startMs <= nowMs && nowMs < cue.endMs) {
        activeLines.push(cue.text);
      }
    }
    activeLines.reverse();
    const deduped: string[] = [];
    for (let i = 0; i < activeLines.length; i++) {
      const txt = activeLines[i];
      if (txt && !deduped.includes(txt)) {
        deduped.push(txt);
      }
    }
    const nextText = deduped.length > 2 ? deduped.slice(deduped.length - 2).join('\n') : deduped.join('\n');
    if (nextText !== this.activeCaptionText) {
      this.activeCaptionText = nextText;
    }
  }

  private resetNativeCaptions(clearOverlay: boolean = true): void {
    this.captionRequestSeq++;
    this.stopCaptionSyncTimer();
    this.captionTracks = [];
    this.captionTransLangs = [];
    this.captionTracksVideoId = '';
    this.captionTracksLoaded = false;
    this.captionTracksLoading = false;
    this.captionCuesLoading = false;
    this.captionError = '';
    this.captionUpgradeNeeded = false;
    this.captionMenuView = 'tracks';
    this.activeCaptionVssId = '';
    this.activeCaptionTlang = '';
    this.activeCaptionLabel = '';
    this.captionCues = [];
    if (clearOverlay) {
      this.activeCaptionText = '';
    }
  }

  private turnOffNativeCaptions(): void {
    this.captionRequestSeq++;
    this.stopCaptionSyncTimer();
    this.captionCues = [];
    this.activeCaptionText = '';
    this.activeCaptionVssId = '';
    this.activeCaptionTlang = '';
    this.activeCaptionLabel = '';
    this.captionCuesLoading = false;
    this.captionError = '';
    this.captionMenuView = 'tracks';
    this.menu = '';
    this.showVideoControls();
  }

  private async loadCaptionTracks(force: boolean = false): Promise<void> {
    const id = this.params?.id || '';
    if (!id || this.params?.localPath) {
      return;
    }
    if (!force && this.captionTracksLoaded && this.captionTracksVideoId === id && !this.captionError && !this.captionUpgradeNeeded) {
      return;
    }
    if (this.captionTracksLoading && this.captionTracksVideoId === id && !force) {
      return;
    }
    const seq = ++this.captionRequestSeq;
    this.captionTracksVideoId = id;
    this.captionTracksLoading = true;
    this.captionError = '';
    this.captionUpgradeNeeded = false;
    try {
      const loc = this.captionRequestLocale();
      const catalog: BridgeCaptionCatalog = await RemoteBridgeClient.fetchCaptionCatalog(id, loc.hl, loc.gl, force);
      if (seq !== this.captionRequestSeq || this.params?.id !== id) {
        return;
      }
      this.captionTracksLoading = false;
      this.captionTracksLoaded = true;
      if (catalog.upgradeRequired) {
        this.captionUpgradeNeeded = true;
        this.captionTracks = [];
        this.captionTransLangs = [];
        return;
      }
      this.captionTracks = catalog.tracks;
      this.captionTransLangs = catalog.translationLanguages;
    } catch (err) {
      if (seq !== this.captionRequestSeq || this.params?.id !== id) {
        return;
      }
      this.captionTracksLoading = false;
      this.captionTracksLoaded = false;
      this.captionError = tr('字幕列表加载失败，请重试', this.uiLocale);
      hilog.warn(0x0, TAG, 'Failed to fetch caption catalog for %{public}s: %{public}s', id, String((err as Error)?.message || err));
    }
  }

  private async selectNativeCaptionTrack(track: BridgeCaptionTrack, tlang: string = '', tlangName: string = ''): Promise<void> {
    const id = this.params?.id || '';
    if (!id) {
      return;
    }
    // Never reload or pause active native/cloud playback when choosing or translating subtitles.
    const seq = ++this.captionRequestSeq;
    this.menu = '';
    this.captionMenuView = 'tracks';
    this.showVideoControls();
    this.captionCuesLoading = true;
    this.captionError = '';
    this.captionUpgradeNeeded = false;
    this.activeCaptionVssId = track.vssId;
    this.activeCaptionTlang = tlang;
    this.activeCaptionLabel = tlang ? (tlangName || tlang) : track.name;
    this.captionCues = [];
    this.activeCaptionText = '';
    this.stopCaptionSyncTimer();
    try {
      const loc = this.captionRequestLocale();
      const res = await RemoteBridgeClient.fetchCaptionCues(id, track.vssId, track.langCode, tlang, loc.hl, loc.gl);
      if (seq !== this.captionRequestSeq || this.params?.id !== id) {
        return;
      }
      this.captionCuesLoading = false;
      if (res.upgradeRequired) {
        this.captionUpgradeNeeded = true;
        this.activeCaptionVssId = '';
        this.activeCaptionTlang = '';
        this.activeCaptionLabel = '';
        this.showPipMessage(tr('qCloud 服务端需升级至 v1.3.9 以启用字幕（前往「我的」→「qCloud」热更新）', this.uiLocale));
        return;
      }
      if (res.cues.length === 0) {
        this.activeCaptionVssId = '';
        this.activeCaptionTlang = '';
        this.activeCaptionLabel = '';
        this.captionError = tr('该字幕轨暂无内容', this.uiLocale);
        this.showPipMessage(this.captionError);
        return;
      }
      this.captionCues = res.cues;
      this.updateActiveCaptionAtCurrentTime();
      this.ensureCaptionSyncTimer();
      this.showPipMessage(
        tlang
          ? trf('自动翻译 · {0}', [tlangName || tlang], this.uiLocale)
          : trf('字幕 · {0}', [track.name], this.uiLocale)
      );
    } catch (err) {
      if (seq !== this.captionRequestSeq || this.params?.id !== id) {
        return;
      }
      this.captionCuesLoading = false;
      this.activeCaptionVssId = '';
      this.activeCaptionTlang = '';
      this.activeCaptionLabel = '';
      this.captionError = tlang
        ? tr('自动翻译字幕加载失败，请重试', this.uiLocale)
        : tr('字幕加载失败，请重试', this.uiLocale);
      this.showPipMessage(this.captionError);
      hilog.warn(0x0, TAG, 'Failed to fetch caption cues for %{public}s: %{public}s', id, String((err as Error)?.message || err));
    }
  }

  private selectAutoTranslateLanguage(lang: BridgeCaptionTranslationLang): void {
    if (this.captionTracks.length === 0) {
      return;
    }
    const baseTrack =
      this.captionTracks.find((t: BridgeCaptionTrack): boolean => t.vssId === this.activeCaptionVssId && t.isTranslatable) ??
      this.captionTracks.find((t: BridgeCaptionTrack): boolean => !t.isAuto && t.isTranslatable) ??
      this.captionTracks.find((t: BridgeCaptionTrack): boolean => t.isTranslatable) ??
      this.captionTracks[0];
    this.selectNativeCaptionTrack(baseTrack, lang.langCode, lang.name);
  }

  @Builder
  captionsMenu() {
    Column({ space: 8 }) {
      if (this.usesNativeCaptionOverlay()) {
        if (this.captionMenuView === 'translate') {
          Row({ space: 6 }) {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16).fontColor([INK])
            }.width(30).height(30).onClick(() => { this.captionMenuView = 'tracks'; })
            Text(tr('自动翻译', this.uiLocale))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          }.width('100%')
          Scroll() {
            Column({ space: 2 }) {
              ForEach(this.orderedTranslationLanguages(), (lang: BridgeCaptionTranslationLang) => {
                Button(lang.name + (this.activeCaptionTlang === lang.langCode ? '  ✓' : ''), { buttonStyle: ButtonStyleMode.TEXTUAL })
                  .width('100%').height(36).fontSize(13)
                  .fontColor(this.activeCaptionTlang === lang.langCode ? this.accent : INK)
                  .onClick(() => this.selectAutoTranslateLanguage(lang))
              }, (lang: BridgeCaptionTranslationLang) => lang.langCode)
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: this.playerMenuMaxListHeight() }).scrollBar(BarState.Auto)
        } else {
          Row({ space: 6 }) {
            Text(tr('字幕', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
            if (this.captionTracksLoading || this.captionCuesLoading) {
              LoadingProgress().width(16).height(16).color(this.accent)
            }
          }.width('100%')

          if (this.captionUpgradeNeeded) {
            Text(tr('当前 qCloud 服务端尚未升级到 v1.3.9，暂不支持云端字幕与自动翻译。请前往「我的」→「qCloud」一键热更新（当前视频不受影响）。', this.uiLocale))
              .fontSize(12).lineHeight(18).fontColor(SECONDARY)
          } else if (this.captionTracksLoading && this.captionTracks.length === 0) {
            Text(tr('正在获取可用字幕…', this.uiLocale))
              .fontSize(13).fontColor(SECONDARY).padding({ top: 4, bottom: 4 })
          } else if (this.captionError && this.captionTracks.length === 0) {
            Text(this.captionError).fontSize(12).fontColor(SECONDARY)
            Button(tr('重试', this.uiLocale), { type: ButtonType.Capsule }).height(34).fontSize(13)
              .backgroundColor(this.accent).fontColor(SURFACE)
              .onClick(() => this.loadCaptionTracks(true))
          } else if (this.captionTracksLoaded && this.captionTracks.length === 0) {
            Text(tr('当前视频暂无可用字幕', this.uiLocale))
              .fontSize(13).fontColor(SECONDARY).padding({ top: 4, bottom: 4 })
          } else {
            Scroll() {
              Column({ space: 2 }) {
                Button(tr('关闭字幕', this.uiLocale) + (!this.activeCaptionVssId ? '  ✓' : ''),
                  { buttonStyle: ButtonStyleMode.TEXTUAL })
                  .width('100%').height(36).fontSize(13)
                  .fontColor(!this.activeCaptionVssId ? this.accent : INK)
                  .onClick(() => this.turnOffNativeCaptions())

                ForEach(this.captionTracks, (track: BridgeCaptionTrack) => {
                  Button(track.name + (this.activeCaptionVssId === track.vssId && !this.activeCaptionTlang ? '  ✓' : ''),
                    { buttonStyle: ButtonStyleMode.TEXTUAL })
                    .width('100%').height(36).fontSize(13)
                    .fontColor(this.activeCaptionVssId === track.vssId && !this.activeCaptionTlang ? this.accent : INK)
                    .onClick(() => this.selectNativeCaptionTrack(track, '', ''))
                }, (track: BridgeCaptionTrack) => track.vssId)

                if (this.captionTracks.some((t: BridgeCaptionTrack): boolean => t.isTranslatable)) {
                  Divider().color(COMMENT_LINE).margin({ top: 4, bottom: 4 })
                  Button(
                    this.activeCaptionTlang
                      ? (trf('自动翻译 · {0}', [this.activeCaptionLabel || this.activeCaptionTlang], this.uiLocale) + '  ›')
                      : (tr('自动翻译', this.uiLocale) + '  ›'),
                    { buttonStyle: ButtonStyleMode.TEXTUAL }
                  )
                    .width('100%').height(36).fontSize(13)
                    .fontColor(this.activeCaptionTlang ? this.accent : INK)
                    .onClick(() => { this.captionMenuView = 'translate'; })
                }
              }.width('100%')
            }.width('100%').constraintSize({ maxHeight: Math.max(100, this.playerMenuMaxListHeight() - 56) }).scrollBar(BarState.Auto)

            Divider().color(COMMENT_LINE).margin({ top: 2, bottom: 2 })
            Text(tr('字号', this.uiLocale)).fontSize(12).fontColor(SECONDARY).width('100%')
            Row({ space: 4 }) {
              ForEach(NATIVE_CAPTION_SIZE_VALUES, (size: number) => {
                Button(this.nativeCaptionSizeLabel(size), { buttonStyle: ButtonStyleMode.TEXTUAL })
                  .layoutWeight(1).height(34).padding(0).fontSize(12)
                  .fontColor(this.nativeCaptionSize === size ? SURFACE : INK)
                  .backgroundColor(this.nativeCaptionSize === size ? this.accent : Color.Transparent)
                  .borderRadius(8)
                  .onClick(() => {
                    this.nativeCaptionSize = size;
                    AppStorage.setOrCreate('qtubeNativeCaptionSize', size);
                  })
              }, (size: number) => size.toString())
            }.width('100%')
          }
        }
      } else {
        Text(tr('字幕', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK)
        if (this.captionSize >= -1) {
          Text(tr('字号', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
          Row() {
            ForEach(CAPTION_SIZES, (size: number) => {
              Button((size + 2).toString(), { buttonStyle: ButtonStyleMode.TEXTUAL })
                .layoutWeight(1).height(38).padding(0).fontSize(14)
                .fontColor(this.captionSize === size ? SURFACE : INK)
                .backgroundColor(this.captionSize === size ? this.accent : Color.Transparent)
                .accessibilityText(tr('字幕字号 ', this.uiLocale) + (size + 2).toString())
                .onClick(() => this.controlPlayer('window.videoLinkPlayer?.setCaptionSize(' + size.toString() + ')'))
            }, (size: number) => size.toString())
          }.width('100%')
        } else if (!this.captionsRequested) {
          Button(tr('开启字幕', this.uiLocale), { type: ButtonType.Capsule }).height(38).fontSize(13)
            .backgroundColor(this.accent).fontColor(SURFACE)
            .onClick(() => {
              this.captionsRequested = true;
              this.menu = '';
              this.showVideoControls();
              this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
            })
        } else {
          Text(tr('当前播放器未报告可调字幕。字幕是否可用取决于片源。', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
        }
        Button(tr('在 YouTube 管理字幕', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(36).fontSize(13)
          .fontColor(this.accent).onClick(() => this.openOfficialVideo())
      }
    }.width(248).padding(14)
  }

  private activeQualityPreference(): string {
    return this.requestedQuality || (AppStorage.get<string>('qtubePlaybackQuality') ?? DEFAULT_QUALITY);
  }

  private trackManualQualityChange(job: Promise<void>): void {
    const attempt = this.qualityAttempt;
    this.manualQualityAttempt = attempt;
    job.finally(() => {
      if (this.manualQualityAttempt === attempt) {
        this.manualQualityAttempt = -1;
      }
    }).catch(() => {});
  }

  private choosePlaybackQuality(value: string): void {
    this.menu = '';
    this.showVideoControls();
    this.initialQualityPending = false;
    const native = this.nativeControl;
    if (!this.params?.id || !(native instanceof MpvControlPlayer) || !this.nativeVisible) {
      return;
    }
    if (value !== 'auto' && !this.supportedQualities.some(option => option.value === value)) {
      return;
    }
    const quality = value === 'auto' ? this.supportedQualities[0]?.value ?? DEFAULT_QUALITY : value;
    const height = Number.parseInt(STREAM_QUALITIES.find(option => option.value === quality)?.label || '1080');
    const currentHeight = nominalQualityHeight(this.nativeVideoHeight, native.videoAspect());
    this.cancelQualityStage();
    hilog.info(0, 'QtubeTvFormats', 'Requested %{public}d p from %{public}d p; stream options=%{public}d',
      height, currentHeight, this.startupBootstrap?.formats.length ?? 0);
    if (this.bridgeManifest && this.bridgeManifest.formats.length > 0 && !this.isLiveStream) {
      const targetHeight = value === 'auto'
        ? resolvePreferredPlaybackHeight(readBridgeConfigFromStorage().maxHeight)
        : Number.parseInt(value);
      const chosenFmt: BridgeStreamFormat | undefined =
        this.bridgeManifest.formats.find(f => f.height === targetHeight) ??
        this.bridgeManifest.formats.find(f => f.height <= targetHeight) ??
        this.bridgeManifest.formats[this.bridgeManifest.formats.length - 1];
      if (chosenFmt && chosenFmt.videoUrl) {
        this.requestedQuality = value;
        const pos = Math.max(0, native.currentTime());
        this.requestedStart = pos;
        this.relayTimelineBase = 0;
        const audio = chosenFmt.audioUrl || this.bridgeManifest.audioUrl;
        // Seamless in-place switch on the existing libmpv instance & Vulkan surface (zero black flash!).
        let ok = native.replaceMedia(chosenFmt.videoUrl, audio, pos);
        if (!ok) {
          ok = this.startSurfacePlayback(this.generation, chosenFmt.videoUrl, false, false, undefined, audio);
        }
        if (ok) {
          this.activeBridgeVideoUrl = chosenFmt.videoUrl;
          this.activeBridgeAudioUrl = audio;
          this.nativeVideoHeight = chosenFmt.height;
          this.showPipMessage(tr('当前画质 · ', this.uiLocale) + (chosenFmt.label || (chosenFmt.height.toString() + 'p')));
        } else {
          this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
        }
      }
      return;
    }
    if (height === currentHeight) {
      this.requestedQuality = value;
    } else if (this.isLiveStream && this.liveHlsSource) {
      const targetHeight = value === 'auto' ? Number.MAX_SAFE_INTEGER : height;
      if (this.liveAtEdge) {
        this.prepareLiveUpgrade(this.generation, native, targetHeight, value, true);
      } else {
        this.switchLiveDvrQuality(this.generation, native, targetHeight, value, this.playbackTime);
      }
    } else if (this.firstPartySource && !this.isLiveStream && !SABR_QUALITY_HEIGHT[quality]) {
      this.trackManualQualityChange(this.prepareFirstPartyQuality(this.generation, native, quality, height));
    } else if (!this.isLiveStream && this.startupBootstrap && hasSabrQuality(this.startupBootstrap, height)) {
      this.trackManualQualityChange(this.prepareSabrUpgrade(this.generation, native, this.startupBootstrap, value, height, false, true));
    } else if (!this.isLiveStream && height <= 1080) {
      this.trackManualQualityChange(this.prepareFirstPartyQuality(this.generation, native, quality, height));
    } else {
      this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    }
  }

  private async switchLiveDvrQuality(generation: number, current: MpvControlPlayer, targetHeight: number,
    value: string, pos: number): Promise<void> {
    const attempt = this.qualityAttempt;
    const nextLive = new LiveHlsSource(this.liveManifest, targetHeight, this.livePlayerScript);
    const nextRelay = new FragmentPlaylist(undefined, nextLive);
    try {
      const entry = await nextRelay.open();
      if (!entry || !this.qualityStageValid(generation, attempt, current)) {
        nextRelay.close();
        nextLive.close();
        return;
      }
      const dvrBase = await nextLive.prepareDvrAt(entry, pos);
      if (!this.qualityStageValid(generation, attempt, current)) {
        nextRelay.close();
        nextLive.close();
        return;
      }
      if (dvrBase === undefined || nextLive.height() <= 0 ||
        (value !== 'auto' && nextLive.height() !== targetHeight)) {
        nextRelay.close();
        nextLive.close();
        this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
        return;
      }
      const wantedPlay = current.shouldPlay();
      const previousSource = this.liveHlsSource;
      const previousRelay = this.liveHlsRelay;
      this.requestedQuality = value;
      this.requestedAutoplay = wantedPlay;
      this.playerOpeningAt = Date.now();
      this.isWaitingToPlay = wantedPlay;
      this.liveContinuityBase = 0;
      this.liveDvrAvailable = nextLive.canSeek();
      this.liveHlsSource = nextLive;
      this.liveHlsRelay = nextRelay;
      this.liveDvrBase = dvrBase;
      this.liveAtEdge = nextLive.entryFile() === 'live.m3u8';
      this.playbackTime = this.liveDvrBase;
      this.nativeControl = undefined;
      this.nativeVisible = false;
      previousRelay?.close();
      previousSource?.close();
      current.release();
      this.flipSurfaceIfSafe();
      const targetUrl = entry.slice(0, entry.lastIndexOf('/') + 1) + nextLive.entryFile();
      this.liveHlsUrl = targetUrl;
      this.usingFragments = this.startSurfacePlayback(generation, targetUrl);
      if (this.timer < 0 && this.pollInFlightEpoch !== this.pollEpoch) {
        this.pollPlayer(generation, 0, 0, this.requestedAutoplay, ++this.pollEpoch);
      }
    } catch (_) {
      nextRelay.close();
      nextLive.close();
      if (this.qualityStageValid(generation, attempt, current)) {
        this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
      }
    }
  }

  private restorePreviousQuality(): boolean {
    if (this.previousQuality === undefined || !this.params?.id) {
      return false;
    }
    const value = this.requestedQuality;
    this.requestedQuality = this.previousQuality;
    this.previousQuality = undefined;
    const position = this.requestedStart;
    const playing = this.requestedAutoplay;
    this.openLink(this.params.id, position, playing);
    this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    hilog.warn(0x0, TAG, 'Requested quality unavailable %{public}s', value);
    return true;
  }

  private togglePlayerMenu(target: 'quality' | 'speed' | 'cc'): void {
    if (this.menu === target) {
      this.closePlayerMenu();
      return;
    }
    clearTimeout(this.controlsTimer);
    this.controlsTimer = -1;
    if (target === 'cc') {
      this.captionMenuView = 'tracks';
      if (this.usesNativeCaptionOverlay()) {
        this.loadCaptionTracks(false);
      }
    }
    this.menu = target;
  }

  private closePlayerMenu(): void {
    if (this.menu === '') {
      return;
    }
    this.menu = '';
    this.captionMenuView = 'tracks';
    this.showVideoControls();
  }

  private playerMenuMaxListHeight(): number {
    const avail = this.availableHeight > 0 ? this.availableHeight - 136 : 210;
    return Math.max(124, Math.min(220, avail));
  }

  private safeQualityChoices(): SettingChoice[] {
    const list: SettingChoice[] = [];
    const seen = new Set<string>();
    const raw = this.supportedQualities;
    if (Array.isArray(raw)) {
      for (let i = 0; i < raw.length; i++) {
        const item = raw[i];
        if (!item || typeof item.value !== 'string' || item.value.length === 0 || seen.has(item.value)) {
          continue;
        }
        seen.add(item.value);
        list.push({
          value: item.value,
          label: (typeof item.label === 'string' && item.label.length > 0) ? item.label : item.value
        });
      }
    }
    return list;
  }

  @Builder
  qualityMenu() {
    Column({ space: 4 }) {
      Text(this.nativeVideoHeight > 0
        ? tr('当前画质 · ', this.uiLocale) + this.nativeVideoHeight.toString() + 'p' + (this.nativeHdrOutput ? ' HDR' : '')
        : tr('画质', this.uiLocale))
        .fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      Scroll() {
        Column({ space: 2 }) {
          Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            Row({ space: 6 }) {
              Text(tr('自动', this.uiLocale))
                .fontSize(14)
                .fontWeight(this.activeQualityPreference() === 'auto' ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.activeQualityPreference() === 'auto' ? this.accent : INK)
                .layoutWeight(1)
              if (this.activeQualityPreference() === 'auto') {
                SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.accent])
              }
            }.width('100%')
          }.height(34).width('100%')
            .accessibilityText(tr('自动', this.uiLocale) + (this.activeQualityPreference() === 'auto' ? tr('，已选中', this.uiLocale) : ''))
            .onClick(() => this.choosePlaybackQuality('auto'))

          ForEach(this.safeQualityChoices(), (option: SettingChoice) => {
            Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              Row({ space: 6 }) {
                Text(option.label)
                  .fontSize(14)
                  .fontWeight(option.value === this.activeQualityPreference() ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(option.value === this.activeQualityPreference() ? this.accent : INK)
                  .layoutWeight(1)
                if (option.value === this.activeQualityPreference()) {
                  SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.accent])
                }
              }.width('100%')
            }.height(34).width('100%')
              .accessibilityText(option.label + (option.value === this.activeQualityPreference() ? tr('，已选中', this.uiLocale) : ''))
              .onClick(() => this.choosePlaybackQuality(option.value))
          }, (option: SettingChoice) => option.value)
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: this.playerMenuMaxListHeight() }).scrollBar(BarState.Auto)
      if (this.safeQualityChoices().length === 0) {
        Text(tr('等待片源提供可选清晰度', this.uiLocale)).fontSize(12).fontColor(SECONDARY)
      }
    }.width(196).padding(12)
  }

  @Builder
  playerMenuOverlay() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#01000000')
        .onClick(() => this.closePlayerMenu())

      Column() {
        if (this.menu === 'quality') {
          this.qualityMenu()
        } else if (this.menu === 'speed') {
          this.speedMenu()
        } else if (this.menu === 'cc') {
          this.captionsMenu()
        }
      }
      .backgroundColor(normalizeGlassIntensity(this.glassIntensity) === 'off' ? $r('app.color.settings_group_surface') : $r('app.color.popup_material'))
      .backgroundBlurStyle(normalizeGlassIntensity(this.glassIntensity) === 'off' ? BlurStyle.NONE : BlurStyle.COMPONENT_ULTRA_THICK)
      .borderRadius(18)
      .border({ width: 0.75, color: DETAIL_GLASS_BORDER })
      .shadow({ radius: 24, color: '#40000000', offsetY: 8 })
      .clip(true)
      .margin({
        top: IS_PC_DEVICE ? 54 : (this.topInset > 0 ? this.topInset + 52 : (this.fullscreen ? 64 : 56)),
        right: this.hasDockedComments()
          ? (16 + this.dockedCommentsWidth())
          : (IS_PC_DEVICE ? (16 + PC_WINDOW_CONTROLS_AVOID_RIGHT) : 16)
      })
    }
    .width('100%')
    .height('100%')
    .zIndex(12)
  }

  @Builder
  playerButtonGroup() {
    Row() {
    if (this.fullscreen && (this.isLiveStream || this.liveChat) && !this.liveChatOpen) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.message')).fontSize(18).fontColor([SURFACE])
      }.width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText(tr('直播聊天', this.uiLocale)).onClick(() => {
          this.fullscreenChatDismissed = false;
          this.openLiveChat();
        })
    }
    if (!this.params?.localPath) {
    Button(tr('画质', this.uiLocale), { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13)
      .fontColor(this.menu === 'quality' ? this.accent : SURFACE)
      .fontWeight(this.menu === 'quality' ? FontWeight.Bold : FontWeight.Normal)
      .backgroundColor(Color.Transparent).enabled(this.playerReady && (!this.usesNativePlayback() || this.nativeVisible))
      .onClick(() => { this.togglePlayerMenu('quality'); })
    Button(this.rate.toString() + '×', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13)
      .fontColor(this.menu === 'speed' ? this.accent : SURFACE)
      .fontWeight(this.menu === 'speed' ? FontWeight.Bold : FontWeight.Normal)
      .backgroundColor(Color.Transparent)
      .enabled(this.playerReady).accessibilityText(tr('播放速度', this.uiLocale))
      .onClick(() => { this.togglePlayerMenu('speed'); })
    Button('CC', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13)
      .fontColor((this.activeCaptionVssId || this.menu === 'cc') ? this.accent : SURFACE)
      .fontWeight((this.activeCaptionVssId || this.menu === 'cc') ? FontWeight.Bold : FontWeight.Normal)
      .backgroundColor(Color.Transparent).enabled(this.playerReady)
      .accessibilityText(tr('字幕', this.uiLocale)).onClick(() => {
        this.togglePlayerMenu('cc');
      })
    }
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.rectangle_on_rectangle')).fontSize(18).fontColor([SURFACE])
    }.width(40).height(40).backgroundColor(Color.Transparent)
      .accessibilityText(tr('系统画中画', this.uiLocale))
      .onClick(() => this.requestSystemPip())
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.fullscreen')).fontSize(19).fontColor([SURFACE])
    }.width(40).height(40).backgroundColor(Color.Transparent)
      .id(TELEVISION && !this.standby ? TV_FULLSCREEN_CONTROL : '')
      .defaultFocus(TELEVISION && !this.standby)
      .onAppear(() => {
        if (TELEVISION && !this.standby) {
          setTimeout(() => {
            try {
              this.getUIContext().getFocusController().requestFocus(TV_FULLSCREEN_CONTROL);
            } catch (error) {
              hilog.warn(0x0, TAG, 'Could not focus the TV fullscreen control: %{public}s', String(error));
            }
          }, 0);
        }
      })
      .accessibilityText(this.fullscreen ? tr('退出全屏', this.uiLocale) : tr('全屏', this.uiLocale))
      .onClick(() => {
        this.nativeFullscreen = !this.fullscreen;
        this.setFullscreen(this.nativeFullscreen);
      })
    }.height(42).borderRadius(21).backgroundColor(Color.Transparent).attributeModifier(this.transportGlassModifier)
  }

  @Builder
  playbackProgress() {
    Row({ space: 5 }) {
      if (this.isLiveStream && this.liveDvrAvailable) {
        Button(tr('从头看', this.uiLocale)).fontSize(12).fontColor(SURFACE).height(30).borderRadius(15)
          .backgroundColor(VIDEO_CONTROL_FALLBACK).onClick(() => this.seekLive(0))
        Text(this.clockLabel(this.dragging ? this.seekPreview : this.playbackTime)).fontSize(11).fontColor(SURFACE)
          .textShadow({ radius: 4, color: '#CC000000', offsetY: 1 })
        Slider({ value: this.dragging ? this.seekPreview : this.playbackTime, min: 0,
          max: Math.max(1, this.liveEdge), step: 1, style: SliderStyle.OutSet })
          .layoutWeight(1).height(36).selectedColor(SURFACE).trackColor('#59FFFFFF')
          .blockColor(SURFACE).blockBorderColor('#4D000000').blockBorderWidth(1)
          .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK_UP)
          .accessibilityText(tr('播放进度', this.uiLocale)).onChange((value, mode) => this.seek(value, mode))
        Button(this.liveAtEdge ? '● ' + tr('直播', this.uiLocale) : tr('回到直播', this.uiLocale))
          .fontSize(12).fontColor(SURFACE).height(30).borderRadius(15).backgroundColor(VIDEO_CONTROL_FALLBACK)
          .onClick(() => {
            if (!this.liveAtEdge) {
              this.seekLive(this.liveEdge, true);
            }
          })
      } else if (this.isLiveStream) {
        Text('●  ' + tr('直播', this.uiLocale)).fontSize(12).fontColor(SURFACE)
          .textShadow({ radius: 4, color: '#CC000000', offsetY: 1 })
      } else {
        Text(this.clockLabel(this.dragging ? this.seekPreview : this.playbackTime)).fontSize(11).fontColor(SURFACE)
          .textShadow({ radius: 4, color: '#CC000000', offsetY: 1 }).padding({ left: 3, right: 3 })
        Slider({ value: this.dragging ? this.seekPreview : this.playbackTime, min: 0, max: Math.max(1, this.duration),
          step: 1, style: SliderStyle.OutSet })
          .layoutWeight(1).height(36).selectedColor(SURFACE).trackColor('#59FFFFFF')
          .blockColor(SURFACE).blockBorderColor('#4D000000').blockBorderWidth(1)
          .enabled(this.playerReady && this.duration > 0)
          .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK_UP)
          .accessibilityText(tr('播放进度', this.uiLocale)).onChange((value, mode) => this.seek(value, mode))
        Text(this.duration > 0 ? this.clockLabel(this.duration) : '—')
          .fontSize(11).fontColor(SURFACE).textShadow({ radius: 4, color: '#CC000000', offsetY: 1 }).padding({ left: 3, right: 3 })
      }
    }.width('100%').height(36).padding({ left: 14, right: 14 })
  }

  private requestVideoDownload(): void {
    if (this.videoDownload) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!context || !this.params?.id || this.duration <= 0 || this.isLiveStream || this.liveChat) {
      this.showPipMessage(tr('此视频暂时无法下载', this.uiLocale));
      return;
    }
    this.downloadPercent = 0;
    hilog.info(0, 'QtubeDownloads', 'Download started');
    this.downloadController = new webview.WebviewController();
    this.videoDownload = new VideoDownload(context);
    this.downloadMounted = true;
  }

  private async collectDownload(): Promise<void> {
    const task = this.videoDownload;
    const id = this.params?.id;
    if (!task || !id) {
      return;
    }
    const avcHeight = Math.min(1080, nominalQualityHeight(this.nativeVideoHeight, this.videoAspect) || 1080);
    const quality = this.supportedQualities.find(option => {
      const parsed = Number.parseInt(option.label);
      return parsed > 0 && parsed <= avcHeight && !SABR_QUALITY_HEIGHT[option.value];
    })?.value ?? DEFAULT_QUALITY;
    try {
      WebPowerCoordinator.wakeController(this.downloadController, this.downloadWebOwner);
      const page = playerPage(id, this.origin, 'https://com.cex.qtube', false, 0, true, false, true, true,
        youtubeLocaleParams(), quality, 0, true);
      this.downloadController.loadData(page, 'text/html', 'UTF-8', 'https://com.cex.qtube/watch-player',
        'https://com.cex.qtube/watch-player');
      const saved = await task.save(this.downloadController, id, this.title, this.channel, (percent: number) => {
        this.downloadPercent = percent;
      });
      if (saved) {
        hilog.info(0, 'QtubeDownloads', 'Download saved in private storage');
        this.showPipMessage(tr('已保存到「我的」→「下载」', this.uiLocale));
      }
    } catch (error) {
      hilog.warn(0, 'QtubeDownloads', 'Download did not complete: %{public}s', String(error));
      this.showPipMessage(tr('无法完成此视频的下载', this.uiLocale));
    } finally {
      if (this.videoDownload === task) {
        if (this.downloadAttached) {
          WebPowerCoordinator.disposeController(this.downloadController, this.downloadWebOwner);
        } else {
          WebPowerCoordinator.release(this.downloadWebOwner);
        }
        this.downloadMounted = false;
        this.videoDownload = undefined;
      }
    }
  }

  @Builder
  actionGroup() {
    Row({ space: 6 }) {
      if (this.channel) {
        Row() {
          Row({ space: 6 }) {
            if (this.channelAvatar) {
              Image(this.channelAvatar).width(28).height(28).borderRadius(14).objectFit(ImageFit.Cover)
                .draggable(false).sourceSize({ width: 84, height: 84 }).flexShrink(0)
            } else {
              SymbolGlyph($r('sys.symbol.person')).fontColor([$r('sys.color.ohos_id_color_text_primary')])
                .fontSize(17).flexShrink(0)
            }
            Text(this.channel).fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.ohos_id_color_text_primary')).flexShrink(1)
              .constraintSize({ minWidth: 0 })
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.constraintSize({ maxWidth: '100%' }).height(42).padding({ left: 7, right: 10 })
            .borderRadius(21).backgroundColor(PALE)
            .border({ width: 1, color: DETAIL_GLASS_BORDER })
            .clip(true)
            .accessibilityText(tr('打开频道·', this.uiLocale) + this.channel).onClick(() => this.openChannel())
        }.layoutWeight(1).constraintSize({ minWidth: 0 }).justifyContent(FlexAlign.Start)
      } else {
        Blank()
      }
      Stack() {
        Row() {
          WatchActionButton({
            symbol: this.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'),
            label: this.likes ? this.likes : tr('点赞', this.uiLocale),
            spoken: this.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale),
            onPress: () => this.interact('like')
          })
          WatchActionButton({
            symbol: this.disliked ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'),
            label: '',
            spoken: this.disliked ? tr('取消点踩', this.uiLocale) : tr('点踩', this.uiLocale),
            onPress: () => this.interact('dislike')
          })
          WatchActionButton({
            symbol: $r('sys.symbol.share'),
            label: '',
            spoken: tr('分享', this.uiLocale),
            onPress: () => this.shareVideo()
          })
          WatchActionButton({
            symbol: $r('sys.symbol.arrow_down_to_line'),
            label: '',
            spoken: tr('下载视频', this.uiLocale),
            onPress: () => this.requestVideoDownload()
          })
        }.height(42).borderRadius(21).backgroundColor(PALE)
      }.height(42).borderRadius(21).border({ width: 1, color: DETAIL_GLASS_BORDER }).flexShrink(0)
    }.width('100%').height(46)
  }

  private openChannel(): void {
    if (this.channelPath) {
      const path = this.channelPath.endsWith('/featured') ? this.channelPath.slice(0, -9) : this.channelPath;
      this.onOpenChannel(path.endsWith('/videos') ? path : path + '/videos', this.channel);
    }
  }

  @Builder
  actionHeader() {
    Row() {
      this.actionGroup()
    }.width('100%').height(46).backgroundColor($r('app.color.page_surface'))
  }

  @Builder
  collapsedCommentPreview() {
    Stack() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(tr(this.liveChat || this.isLiveStream ? '直播聊天' : '评论', this.uiLocale))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('sys.color.ohos_id_color_text_primary'))
          if (!this.liveChat && !this.isLiveStream && this.commentCount && !['评论', '評論'].includes(this.commentCount)) {
            Text(this.commentCount).fontSize(12).fontColor($r('sys.color.ohos_id_color_text_secondary'))
          }
          Blank()
          Text(tr('展开', this.uiLocale)).fontSize(13).fontColor($r('sys.color.ohos_id_color_text_primary'))
        }.width('100%')
        if (!this.liveChat && !this.isLiveStream && this.comments.length > 0) {
          Text(this.comments[0].message).fontSize(13).lineHeight(19).fontColor($r('sys.color.ohos_id_color_text_secondary'))
            .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.width('100%').height('100%').padding(12).alignItems(HorizontalAlign.Start)
        .backgroundColor(PALE).borderRadius(17)
    }.width('100%').height(!this.liveChat && !this.isLiveStream && this.comments.length ? 88 : 48)
      .borderRadius(17).border({ width: 1, color: DETAIL_GLASS_BORDER })
      .margin({ top: 5 })
      .onClick(() => this.openComments())
      .accessibilityText(tr(this.liveChat || this.isLiveStream ? '直播聊天' : '展开评论', this.uiLocale))
  }

  @Builder
  videoMetadataRow() {
    Row({ space: 6 }) {
      Text(this.views).fontSize(12).fontColor(SECONDARY).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.description) {
        Button(this.descriptionOpen ? tr('收起简介', this.uiLocale) : tr('简介', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .fontColor(this.accent).fontSize(12).height(28)
          .onClick(() => { this.descriptionOpen = !this.descriptionOpen; })
      }
      if (this.channel) {
        Stack() {
          Button(this.subscribed ? tr('已订阅', this.uiLocale) : tr('订阅频道', this.uiLocale), { type: ButtonType.Capsule })
            .height(32).padding({ left: 12, right: 12 }).fontSize(12)
            .fontColor($r('sys.color.ohos_id_color_text_primary')).backgroundColor(PALE)
            .enabled(!this.likeBusy && !this.subscribed)
            .onClick(() => this.interact('subscribe'))
        }.height(32).borderRadius(16).border({ width: 1, color: DETAIL_GLASS_BORDER })
      }
    }.width('100%').height(36)
  }

  @Builder
  videoInfo() {
    Column() {
      List({ scroller: this.infoScroller, space: 13 }) {
        ListItem() {
          Column({ space: 13 }) {
            if (this.playerError && !this.embeddingBlocked) {
              Column({ space: 6 }) {
                Text(this.playerError).fontSize(13).fontColor(SECONDARY).width('100%')
                Row({ space: 8 }) {
                  Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent)
                    .height(34).onClick(() => { this.retryCurrentVideo(); })
                  if (!this.params?.localPath) {
                    Button(tr('网页验证', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent)
                      .height(34).onClick(() => { this.openInAppBrowser(true); })
                    Button(tr('在 YouTube 打开', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(SECONDARY)
                      .height(34).onClick(() => { this.openOfficialVideo(); })
                  }
                }.width('100%')
              }.width('100%').alignItems(HorizontalAlign.Start)
            }
            Text(this.title || tr('视频详情', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
              .width('100%').textAlign(TextAlign.Start).maxLines(this.descriptionOpen ? 7 : 2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.views || this.description || this.channel) {
              this.videoMetadataRow()
            }
            if (this.descriptionOpen && this.description) {
              Text(this.description).fontSize(13).lineHeight(19).fontColor(SECONDARY)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        }

        ListItemGroup({ header: this.actionHeader, space: 13 }) {
          ListItem() {
            Column({ space: 13 }) {
              if (this.downloadMounted) {
                Row() {
                  Text(this.downloadPercent >= 100 ? tr('正在保存到 Qtube', this.uiLocale) : tr('正在下载 ', this.uiLocale) + this.downloadPercent.toString() + '%')
                    .fontSize(13).fontColor(SECONDARY).layoutWeight(1)
                  Button(tr('取消', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(32)
                    .onClick(() => this.videoDownload?.cancel())
                }.width('100%')
              }
              if (this.feedback) {
                Text(this.feedback).fontSize(13).fontColor(SECONDARY)
              }

              if (!this.hasDockedWatchComments() || this.liveChat || this.isLiveStream) {
                this.collapsedCommentPreview()
              }

              if (this.related.length > 0) {
                Text(tr('接着看', this.uiLocale)).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).margin({ top: 4 })
                ForEach(this.relatedRows(), (cards: RelatedVideo[]) => {
                  Row({ space: RELATED_CARD_GAP }) {
                    ForEach(cards, (video: RelatedVideo) => {
                      Column() {
                        qtubeVideoCard(video, () => this.openRelated(video), 16 / 9, this.uiLocale)
                      }.width(this.relatedCardWidth())
                    }, (video: RelatedVideo) => video.id)
                  }.width('100%').alignItems(VerticalAlign.Top)
                }, (cards: RelatedVideo[]) => cards.map(video => video.id).join('|'))
              }
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 17 + this.navigationInset })
          }
        }
      }.width('100%').layoutWeight(1)
        .padding({ left: DETAIL_SIDE_INSET, right: DETAIL_SIDE_INSET }).scrollBar(BarState.Off)
        .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    }.width('100%').layoutWeight(1).padding({ top: 20 }).backgroundColor($r('app.color.page_surface'))
  }

  private relatedRows(): RelatedVideo[][] {
    const rows: RelatedVideo[][] = [];
    const columns = this.relatedColumnCount();
    for (let index = 0; index < this.related.length; index += columns) {
      rows.push(this.related.slice(index, index + columns));
    }
    return rows;
  }

  private relatedColumnCount(): number {
    const stageWidth = this.watchVideoStageWidth() || this.availableWidth;
    const width = stageWidth - 2 * DETAIL_SIDE_INSET;
    return Math.max(this.hasWideWatchLayout() && !this.hasDockedWatchComments() ? 3 : 2,
      Math.ceil((width + RELATED_CARD_GAP) / (235 + RELATED_CARD_GAP)));
  }

  private relatedCardWidth(): number {
    const columns = this.relatedColumnCount();
    const stageWidth = this.watchVideoStageWidth() || this.availableWidth;
    const width = Math.max(320, stageWidth) - 2 * DETAIL_SIDE_INSET;
    return (width - (columns - 1) * RELATED_CARD_GAP) / columns;
  }

  @Builder
  commentRow(comment: WebComment, nested: boolean) {
    Row({ space: 10 }) {
      if (comment.avatar) {
        Image(comment.avatar).width(nested ? 24 : 32).height(nested ? 24 : 32)
          .borderRadius(16).objectFit(ImageFit.Cover).accessibilityLevel('no')
          .draggable(false).sourceSize({ width: 96, height: 96 })
      } else {
        Text(comment.author.replace(/^@+/, '').slice(0, 1) || '@').width(nested ? 24 : 32).height(nested ? 24 : 32)
          .fontSize(12).fontColor(this.accent).textAlign(TextAlign.Center).borderRadius(16).backgroundColor(PALE)
      }
      Column({ space: 5 }) {
        Row({ space: 7 }) {
          Text(comment.author).fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
          if (comment.date) {
            Text(comment.date).fontSize(11).fontColor(SECONDARY).maxLines(1)
          }
        }.width('100%')
        this.messageText(this.commentDisplayTextFor(comment), this.commentDisplayRunsFor(comment))
        if (this.commentTranslationStateFor(comment)?.error) {
          Text(this.commentTranslationStateFor(comment)?.error || '')
            .fontSize(11).fontColor('#D97706')
        }
        this.commentActions(comment)
        if (!nested && !this.replyParent && comment.repliesLabel) {
          Button(comment.repliesLabel, { buttonStyle: ButtonStyleMode.TEXTUAL })
            .fontSize(13).height(35).fontColor(this.accent)
            .onClick(() => this.openReplies(comment))
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  commentActions(comment: WebComment) {
    Row({ space: 8 }) {
      Row({ space: 2 }) {
        Button({ type: ButtonType.Capsule }) {
          Row({ space: 4 }) {
            SymbolGlyph(comment.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'))
              .fontSize(14).fontColor([comment.liked ? this.accent : INK])
            if (comment.likes) {
              Text(comment.likes).fontSize(11).fontColor(INK)
            }
          }.padding({ left: 7, right: 7 })
        }.height(30).backgroundColor(Color.Transparent).accessibilityText(comment.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale))
          .enabled(!this.commentActionBusy).onClick(() => this.reactToComment(comment, 'like'))
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(comment.disliked ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'))
            .fontSize(14).fontColor([comment.disliked ? this.accent : INK])
        }.width(32).height(30).backgroundColor(Color.Transparent).accessibilityText(comment.disliked ? tr('取消点踩', this.uiLocale) : tr('点踩', this.uiLocale))
          .enabled(!this.commentActionBusy).onClick(() => this.reactToComment(comment, 'dislike'))
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.message')).fontSize(14).fontColor([INK])
        }.width(32).height(30).backgroundColor(Color.Transparent).accessibilityText(tr('回复这条评论', this.uiLocale))
          .onClick(() => this.beginReply(comment))
      }.height(32).padding({ left: 2, right: 2 }).borderRadius(16).backgroundColor(PALE)
        .border({ width: 0.5, color: DETAIL_GLASS_BORDER })

      if (this.commentCanTranslate(comment)) {
        Button({ type: ButtonType.Capsule }) {
          Row({ space: 4 }) {
            if (this.commentTranslationStateFor(comment)?.busy) {
              LoadingProgress().width(13).height(13).color(this.accent)
            } else {
              SymbolGlyph($r('sys.symbol.translate')).fontSize(13)
                .fontColor([this.commentTranslationStateFor(comment)?.showingTranslated ? this.accent : INK])
            }
            Text(this.commentTranslationStateFor(comment)?.busy
              ? tr('翻译中…', this.uiLocale)
              : (this.commentTranslationStateFor(comment)?.showingTranslated
                ? tr('显示原文', this.uiLocale)
                : tr('翻译', this.uiLocale)))
              .fontSize(11.5)
              .fontColor(this.commentTranslationStateFor(comment)?.showingTranslated ? this.accent : INK)
          }.padding({ left: 9, right: 9 })
        }.height(32).backgroundColor(PALE)
          .border({ width: 0.5, color: DETAIL_GLASS_BORDER })
          .enabled(!this.commentTranslationStateFor(comment)?.busy)
          .accessibilityText(this.commentTranslationStateFor(comment)?.showingTranslated
            ? tr('显示原文', this.uiLocale)
            : tr('翻译', this.uiLocale))
          .onClick(() => { this.toggleCommentTranslation(comment); })
      }
    }.width('100%')
  }

  @Builder
  replyBranch(reply: WebComment, last: boolean) {
    Row({ space: 0 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (last) {
          Divider().vertical(true).color(COMMENT_LINE).strokeWidth(1).height(20)
        }
        Divider().color(COMMENT_LINE).strokeWidth(1).width(14).margin({ top: 19 })
      }.width(15).height(31)
      Column() {
        this.commentRow(reply, true)
      }.layoutWeight(1).padding({ top: 7, bottom: 10 })
    }.width('100%').alignItems(VerticalAlign.Top)
      .border({ width: { left: last ? 0 : 1 }, color: COMMENT_LINE })
  }

  @Builder
  commentComposer() {
    Row({ space: 8 }) {
      TextArea({ placeholder: tr('添加公开评论…', this.uiLocale), text: this.commentDraft })
        .layoutWeight(1).height(42).fontSize(14).maxLength(10000)
        .onChange(value => { this.commentDraft = value; })
      Button(tr('发送', this.uiLocale), { type: ButtonType.Capsule }).height(36).fontSize(13).backgroundColor(this.accent)
        .enabled(Boolean(this.commentDraft.trim()) && !this.commentActionBusy)
        .onClick(() => this.submitComment())
    }.width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 + this.navigationInset })
      .border({ width: { top: 0.5 }, color: COMMENT_LINE })
  }

  @Builder
  replyComposer() {
    Column({ space: 6 }) {
      Row() {
        Text(tr('回复 ', this.uiLocale) + this.replyDraftTo?.author).fontSize(12).fontColor(SECONDARY).layoutWeight(1).maxLines(1)
        Button(tr('取消', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(32).fontColor(SECONDARY)
          .onClick(() => this.cancelReply())
      }.width('100%')
      Row({ space: 8 }) {
        TextArea({ placeholder: tr('写回复', this.uiLocale), text: this.replyDraft }).layoutWeight(1).height(42).fontSize(14)
          .maxLength(10000).onChange(value => { this.replyDraft = value; })
        Button(tr('发送', this.uiLocale), { type: ButtonType.Capsule }).height(36).fontSize(13).backgroundColor(this.accent)
          .enabled(Boolean(this.replyDraft.trim()) && !this.commentActionBusy).onClick(() => this.submitReply())
      }.width('100%')
    }.width('100%').padding({ left: 16, right: 16, bottom: 8 + this.navigationInset })
  }

  @Builder
  commentsFooter(nested: boolean) {
    if (this.commentsBusy) {
      Row({ space: 9 }) {
        if (!this.inBackground) {
          LoadingProgress().width(19).height(19).color(this.accent)
        }
        Text(nested ? tr('正在加载回复', this.uiLocale) : tr('正在加载评论', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
      }.height(38)
    } else if (this.commentsRetry) {
      Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent).height(38)
        .onClick(() => this.loadCommentPage((nested ? this.replies.length : this.comments.length) + COMMENT_PAGE_SIZE))
    } else if (nested ? this.repliesHasMore : this.commentsHasMore) {
      ForEach([nested ? this.replies.length : this.comments.length], (loaded: number) => {
        Blank().width('100%').height(18)
          .onVisibleAreaChange([0.25], (visible, ratio) => {
            if (visible && ratio >= 0.25 && nested === Boolean(this.replyParent)) {
              this.loadCommentPage(loaded + COMMENT_PAGE_SIZE);
            }
          }, true)
      }, (loaded: number) => (nested ? 'r:' : 'c:') + loaded.toString())
    }
  }

  @Builder
  commentsPanel(docked: boolean = false) {
    Column() {
      Row({ space: 10 }) {
        if (this.replyParent) {
          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([INK])
          }.width(38).height(38).accessibilityText(tr('返回评论', this.uiLocale)).onClick(() => this.backToComments())
        }
        Text(this.replyParent ? tr('回复', this.uiLocale) : tr('评论', this.uiLocale)).fontSize(19).fontColor(INK).fontWeight(FontWeight.Bold)
        if (!this.replyParent && (this.commentCount || (this.initialVideo.shorts ? (this.shortsCounts?.comments || '') : '')) &&
          !['评论', '評論'].includes(this.commentCount)) {
          Text(this.commentCount || (this.initialVideo.shorts ? (this.shortsCounts?.comments || '') : '')).fontSize(12).fontColor(SECONDARY)
        }
        Blank()
        if (!docked || !this.initialVideo.shorts) {
          Button(tr('关闭', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontSize(13).fontColor(this.accent).height(40)
            .accessibilityText(tr('关闭评论', this.uiLocale)).onClick(() => this.closeComments())
        }
      }.width('100%').height(docked && IS_PC_DEVICE ? 56 : 52)
        .padding({
          left: docked ? 14 : 17,
          right: docked && IS_PC_DEVICE ? (12 + PC_WINDOW_CONTROLS_AVOID_RIGHT) : (docked ? 10 : 12)
        })
      Divider().color(COMMENT_LINE)
      Stack({ alignContent: Alignment.TopStart }) {
        Scroll(this.commentsScroller) {
          Column({ space: 16 }) {
            if (!this.commentsBusy && !this.commentsRetry && this.comments.length === 0 && !(docked && this.standby)) {
              Text(this.commentNotice || tr('暂无评论', this.uiLocale)).fontSize(14).fontColor(SECONDARY)
            }
            ForEach(this.comments, (comment: WebComment) => {
              this.commentRow(comment, false)
            }, (comment: WebComment) => this.commentForEachKey(comment))
            if (!this.replyParent) {
              this.commentsFooter(false)
            }
          }.width('100%').padding({ left: docked ? 14 : 17, right: docked ? 14 : 17, top: 14, bottom: 17 + this.navigationInset }).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
          .visibility(this.replyParent ? Visibility.Hidden : Visibility.Visible)
          .accessibilityLevel(this.replyParent ? 'no-hide-descendants' : 'auto')
          .onReachEnd(() => {
            if (!this.replyParent && this.commentsHasMore && !this.commentsRetry) {
              this.loadCommentPage(this.comments.length + COMMENT_PAGE_SIZE);
            }
          })

        if (this.replyParent) {
          Scroll(this.repliesScroller) {
            Column({ space: 16 }) {
              ForEach([this.replyParent], (parent: WebComment) => {
                this.commentRow(parent, false)
              }, (parent: WebComment) => this.commentForEachKey(parent))
              Column() {
                ForEach(this.replies, (reply: WebComment, index: number) => {
                  this.replyBranch(reply, index === this.replies.length - 1 && !this.repliesHasMore)
                }, (reply: WebComment, index: number) => this.commentForEachKey(reply,
                  ':' + (index === this.replies.length - 1 && !this.repliesHasMore).toString()))
                this.commentsFooter(true)
              }.width('100%').padding({ left: 15 }).alignItems(HorizontalAlign.Start)
            }.width('100%').padding({ left: docked ? 14 : 17, right: docked ? 14 : 17, top: 14, bottom: 17 + this.navigationInset }).alignItems(HorizontalAlign.Start)
          }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
            .onReachEnd(() => {
              if (this.repliesHasMore && !this.commentsRetry) {
                this.loadCommentPage(this.replies.length + COMMENT_PAGE_SIZE);
              }
            })
        }
      }.width('100%').layoutWeight(1)
      if (this.commentFeedback) {
        Text(this.commentFeedback).width('100%').fontSize(12).fontColor(SECONDARY)
          .padding({ left: 16, bottom: 5 })
      }
      if (this.replyDraftTo) {
        this.replyComposer()
      } else if (!this.replyParent && isNativeApiMode() && !this.apiFallbackWeb) {
        this.commentComposer()
      }
    }.width('100%').layoutWeight(1).backgroundColor($r('app.color.page_surface'))
      .padding({ top: (docked && !IS_PC_DEVICE && this.topInset > 0) ? this.topInset : 0 })
  }

  @Builder
  messageText(plain: string, runs?: MessageRun[], overlay: boolean = false) {
    Text() {
      if (runs && runs.length) {
        ForEach(runs, (run: MessageRun) => {
          if (run.image && !this.failedEmojiImages[run.image]) {
            ImageSpan(run.image)
              .width(20)
              .height(20)
              .objectFit(ImageFit.Contain)
              .verticalAlign(ImageSpanAlignment.CENTER)
              .onError(() => this.markEmojiImageFailed(run.image))
          } else {
            Span(run.text)
          }
        }, (run: MessageRun, index: number) =>
          index + ':' + (run.image || run.text) + ':' + (run.image && this.failedEmojiImages[run.image] ? 'err' : 'ok'))
      } else {
        Span(plain)
      }
    }.width('100%').fontColor(overlay ? SURFACE : INK).fontSize(14).lineHeight(22).copyOption(CopyOptions.LocalDevice)
  }

  @Builder
  liveChatPanel(overlay: boolean = false) {
    Column() {
      Row() {
        Text(tr('直播聊天', this.uiLocale)).fontSize(overlay ? 15 : 18).fontWeight(FontWeight.Bold)
          .fontColor(overlay ? SURFACE : INK).layoutWeight(1)
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(20).fontColor([overlay ? SURFACE : INK])
        }.width(40).height(40).accessibilityText(tr('关闭', this.uiLocale)).onClick(() => this.closeLiveChat())
      }.width('100%').padding({ left: 16, right: 9 })
      if (this.liveMessages.length > 0) {
        List({ scroller: this.liveChatScroller, space: 10 }) {
          ForEach(this.liveMessages, (message: LiveChatMessage) => {
            ListItem() {
              Row({ space: 9 }) {
                if (message.avatar) {
                  Image(message.avatar).width(25).height(25).borderRadius(13).objectFit(ImageFit.Cover)
                    .draggable(false).sourceSize({ width: 75, height: 75 })
                }
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Row({ space: 4 }) {
                      Text(message.author).fontColor(overlay ? '#DDFFFFFF' : SECONDARY).fontWeight(FontWeight.Medium).fontSize(12)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '70%' })
                      ForEach(message.badges, (badge: MessageRun) => {
                        if (badge.image) {
                          Image(badge.image).width(15).height(15).objectFit(ImageFit.Contain).accessibilityText(badge.text)
                            .draggable(false).sourceSize({ width: 45, height: 45 })
                        } else if (badge.text) {
                          Text(badge.text).fontSize(10).fontColor(this.accent).maxLines(1)
                        }
                      }, (badge: MessageRun, index: number) => index + ':' + (badge.image || badge.text))
                    }.layoutWeight(1)
                    Text(message.time).fontSize(11).fontColor(overlay ? '#B3FFFFFF' : SECONDARY)
                  }.width('100%')
                  if (message.runs.length) {
                    this.messageText(message.message, message.runs, overlay)
                  }
                  if (message.sticker) {
                    Image(message.sticker).width(78).height(78).objectFit(ImageFit.Contain)
                      .draggable(false).sourceSize({ width: 234, height: 234 })
                      .accessibilityText(message.stickerLabel)
                  } else if (message.stickerLabel) {
                    Text(message.stickerLabel).fontSize(14).fontColor(overlay ? SURFACE : INK)
                  }
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }.width('100%').alignItems(VerticalAlign.Top)
            }
          }, (message: LiveChatMessage) => message.id)
        }.width('100%').layoutWeight(1).padding({ left: 16, right: 16, bottom: 12 + (overlay ? 0 : this.navigationInset) })
          .onReachEnd(() => { this.followLiveChat = true; })
          .onScrollFrameBegin((offset: number, state: ScrollState) => {
            if (offset < 0 && state === ScrollState.Scroll) {
              this.followLiveChat = false;
            }
            return { offsetRemain: offset };
          })
      } else {
        Text(tr('等待直播消息…', this.uiLocale)).fontSize(14).fontColor(overlay ? '#DDFFFFFF' : SECONDARY)
          .width('100%').padding(20).layoutWeight(1)
      }
      if (!this.followLiveChat) {
        Button(tr('最新消息', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .fontColor(overlay ? SURFACE : this.accent).height(37).margin({ bottom: overlay ? 0 : this.navigationInset })
          .onClick(() => this.scrollToLiveEdge())
      }
    }.width('100%').layoutWeight(1).backgroundColor(overlay ? Color.Transparent : $r('app.color.page_surface'))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.downloadMounted) {
        Web({ src: 'about:blank', controller: this.downloadController })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(false)
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptOnDocumentStart(this.fragmentScripts())
          .enableWebAVSession(false)
          .onControllerAttached(() => {
            this.downloadAttached = true;
            WebPowerCoordinator.markWebReady();
            this.downloadController.setAudioMuted(true);
            this.collectDownload();
          })
          .onRenderExited(event => {
            WebPowerCoordinator.noteRendererExited(this.downloadWebOwner, event?.renderExitReason);
            this.downloadAttached = false;
            this.videoDownload?.cancel();
          })
          .onRenderProcessNotResponding(data => {
            WebPowerCoordinator.noteRendererNotResponding(this.downloadController, this.downloadWebOwner, data);
          })
          .onDisAppear(() => {
            WebPowerCoordinator.releaseOnly(this.downloadWebOwner);
            this.downloadAttached = false;
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
          .accessibilityLevel('no-hide-descendants')
      }
      if (this.params?.id && !this.params.localPath && !this.standby && this.detailsMounted) {
        ForEach([this.detailsWebRevision], (rev: number) => {
        Web({ src: youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + (this.params?.id || '')), controller: this.detailsController })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
          .onInterceptRequest(event => WebPowerCoordinator.interceptScrapingMedia(event))
          .onControllerAttached(() => {
            if (rev !== this.detailsWebRevision) {
              return;
            }
            this.detailsAttached = true;
            WebPowerCoordinator.markWebReady();
            this.detailsController.setAudioMuted(true);
            if (this.params?.id && this.detailsSrcId !== this.params.id) {
              try {
                this.detailsSrcId = this.params.id;
                this.detailsController.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + this.params.id));
              } catch (_) {}
            }
            this.syncDetailsWebPower();
          })
          .onRenderExited(event => {
            if (rev !== this.detailsWebRevision) {
              return;
            }
            WebPowerCoordinator.noteRendererExited(this.detailsWebOwner, event?.renderExitReason);
            this.detailsAttached = false;
            this.detailsReady = false;
            this.detailsWebReady = false;
            this.detailsFetching = false;
            this.detailsLoadedId = '';
            this.detailsSrcId = '';
            this.detailsMounted = false;
            clearTimeout(this.detailsFetchTimer);
            this.detailsFetchTimer = -1;
            this.stopDetails();
            this.stopComments();
            this.stopLiveChat();
            if (!this.inBackground && !this.standby && this.params?.id && !this.params.localPath &&
              this.detailsRenderRetries < 2 && (!this.initialVideo.shorts || this.isCommentsVisible() || this.liveChatOpen)) {
              this.detailsRenderRetries++;
              clearTimeout(this.detailsMountTimer);
              this.detailsMountTimer = setTimeout(() => {
                this.detailsMountTimer = -1;
                this.mountDetails();
              }, 300);
            }
          })
          .onRenderProcessNotResponding(data => {
            if (rev === this.detailsWebRevision) {
              WebPowerCoordinator.noteRendererNotResponding(this.detailsController, this.detailsWebOwner, data);
            }
          })
          .onDisAppear(() => {
            if (rev !== this.detailsWebRevision) {
              return;
            }
            WebPowerCoordinator.releaseOnly(this.detailsWebOwner);
            this.detailsAttached = false;
          })
          .onPageEnd(event => {
            if (rev !== this.detailsWebRevision) {
              return;
            }
            if (event?.url.startsWith(EMBED_ORIGIN + '/watch?') &&
              parseVideoId(event.url) === (this.params?.id || '')) {
              clearTimeout(this.detailsFetchTimer);
              this.detailsFetchTimer = -1;
              this.detailsReady = true;
              this.detailsWebReady = true;
              this.detailsRenderRetries = 0;
              this.detailsLoadedId = this.params?.id || '';
              this.beginDetails();
              if (this.liveChatOpen && !this.inBackground && !this.standby) {
                this.pollLiveChat(++this.liveChatGeneration);
              }
              if (this.isCommentsVisible() && !this.commentsBusy && !this.inBackground && !this.standby &&
                (this.replyParent ? this.replies.length === 0 : this.comments.length === 0)) {
                this.loadCommentPage(COMMENT_PAGE_SIZE);
              }
            }
          })
          .onErrorReceive(event => {
            if (rev !== this.detailsWebRevision) {
              return;
            }
            if (event?.request.isMainFrame()) {
              clearTimeout(this.detailsFetchTimer);
              this.detailsFetchTimer = -1;
              this.commentsBusy = false;
              this.detailsFetching = false;
              this.commentNotice = tr('暂时无法从 YouTube 加载评论。', this.uiLocale);
              this.syncDetailsWebPower();
            }
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
          .accessibilityLevel('no-hide-descendants')
        }, (rev: number) => rev.toString())
      }
      Row() {
        Scroll() {
          Column() {
            this.playback()
            if (!this.fullscreen && !this.minimized && !this.initialVideo.shorts) {
              if (this.params?.localPath) {
                Column({ space: 8 }) {
                  Text(this.title).fontSize(17).fontColor(INK).fontWeight(FontWeight.Bold)
                  Text(this.channel).fontSize(13).fontColor(SECONDARY)
                }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
              } else if (this.liveChatOpen) {
                this.liveChatPanel()
              } else if (this.commentsOpen && !this.hasDockedWatchComments()) {
                this.commentsPanel()
              } else {
                this.videoInfo()
              }
            }
          }.width('100%').height(this.watchBodyHeight())
        }.layoutWeight(1).height('100%').align(Alignment.Top).scrollBar(BarState.Off)
          .enableScrollInteraction(!this.fullscreen && !this.minimized && this.hasWideWatchLayout())
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              const sig = this.touchDownSignature(event);
              const now = Date.now();
              if (!this.playbackTouchActive || sig !== this.playbackTouchDownSig || now - this.playbackTouchDownAt > 50) {
                this.playbackTouchActive = false;
              }
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.playbackTouchActive = false;
            }
          })
          .onGestureRecognizerJudgeBegin((_event: BaseGestureEvent, current: GestureRecognizer) => {
            if (current.isBuiltIn() && current.getType() === GestureControl.GestureType.PAN_GESTURE &&
              this.playbackTouchActive && !this.fullscreen && !this.minimized && !this.initialVideo.shorts &&
              !this.officialControls && !this.usingDirectPlayer && !this.menu && !this.commentsOverlayPlayer()) {
              return GestureJudgeResult.REJECT;
            }
            return GestureJudgeResult.CONTINUE;
          })
          .backgroundColor(this.fullscreen || this.initialVideo.shorts ? BACKGROUND : $r('app.color.page_surface'))

        if (this.hasDockedComments()) {
          Column() {
            this.commentsPanel(true)
          }.width(this.dockedCommentsWidth()).height('100%')
            .backgroundColor($r('app.color.page_surface'))
            .border({ width: { left: 0.5 }, color: $r('app.color.page_rule') })
        }
      }.width('100%').height('100%')
        .backgroundColor(this.fullscreen || this.initialVideo.shorts ? BACKGROUND : $r('app.color.page_surface'))
        .onSizeChange((_previous, current) => {
          const nextH = Math.round(Number(current.height) || 0);
          const nextW = Math.round(Number(current.width) || 0);
          if (Math.abs(nextH - this.availableHeight) < 1 && Math.abs(nextW - this.availableWidth) < 1) {
            return;
          }
          if (nextH > 0) this.availableHeight = nextH;
          if (nextW > 0) this.availableWidth = nextW;
          this.syncShortsWindow();
          this.ensureDockedShortsCommentsLoaded();
        })
      if (this.fullscreen && this.liveChatOpen && !this.minimized && !this.systemPip && this.availableHeight > 142) {
        Column() {
          this.liveChatPanel(true)
        }.width(this.fullscreenChatWidth()).height(this.availableHeight - 142)
          .position({
            x: isRtlLocale(this.uiLocale) ? 14 : (this.availableWidth - this.fullscreenChatWidth() - 14),
            y: 76
          })
          .backgroundColor('#C2151515').borderRadius(16).clip(true).zIndex(5)
          .transition(TransitionEffect.move(TransitionEdge.END).animation({ duration: 220, curve: Curve.FastOutSlowIn }))
      }
      if (this.initialVideo.shorts && !this.hasDockedShortsComments() && !this.minimized && !this.systemPip && this.commentsOpen) {
        Column() {
          this.commentsPanel()
        }.width('100%').height('68%').borderRadius({ topLeft: 24, topRight: 24 })
          .clip(true).backgroundColor($r('app.color.page_surface')).zIndex(5)
          .transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation({ duration: 240, curve: Curve.FastOutSlowIn }))
      }
      if (this.menu && !this.minimized && !this.systemPip && !this.standby) {
        Column() {
          this.playerMenuOverlay()
        }.width('100%').height('100%').zIndex(6)
          .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
      }
    }.width('100%').height('100%')
      .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
