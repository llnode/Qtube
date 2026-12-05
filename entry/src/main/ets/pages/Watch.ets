import { tr } from '../i18n/UiLanguage';
import { isNativeBrowsePath } from '../feed/NativeBrowseData';
import { qtubeVideoCard } from '../components/VideoCard';
import { HAS_SYSTEM_GLASS, SystemGlassModifier } from '../components/SystemGlass';
import { CommentCache } from '../player/CommentCache';
import { decodeLiveChat, LiveChatMessage, readLiveChat } from '../player/LiveChat';
import { MessageRun } from '../player/MessageRuns';
import { webview } from '@kit.ArkWeb';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { common, Want } from '@kit.AbilityKit';
import { PiPWindow, uiMaterial, window } from '@kit.ArkUI';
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
import { DEFAULT_QUALITY, SettingChoice, STREAM_QUALITIES, youtubeLocalizedUrl, youtubeLocaleParams } from '../player/PlaybackPreferences';
import { MpvControlPlayer } from '../player/MpvControlPlayer';
import { NativeSabrSource, SABR_QUALITY_HEIGHT, SabrBootstrap, bestSabrHeight, hasSabrHdr, hasSabrQuality, sabrQualities } from '../player/sabr/NativeSabrSource';
import { HttpError } from '../player/sabr/upstream/network/HttpDownloader';
import { FragmentPlaylist } from '../player/FragmentPlaylist';
import { LiveHlsSource } from '../player/LiveHlsSource';
import { BackgroundPlayback } from '../player/BackgroundPlayback';
import { NO_MEDIA_PLAY_ORIGINS, NO_MEDIA_PLAY_SCRIPT, WebPowerCoordinator } from '../player/WebPowerCoordinator';
import { WindowDisplayAdapter } from '../player/WindowDisplayAdapter';
import { EMBED_ORIGIN, parseVideoId } from '../player/YouTubeLink';
import { WatchParams } from '../catalog/Models';
import { ShortsCounts } from '../feed/ShortsFeed';
import { decodeWatchComments, decodeWatchDetails, readWatchComments, readWatchDetails, readWatchReplies, RelatedVideo,
  postWatchReply, requestWatchComments, toggleWatchAction, watchCommentAction, WatchCommentsPage, WatchDetails, WebComment }
  from '../player/WatchDetails';
import { PIP_FRAME_SCRIPT, PIP_ORIGINS } from '../player/PictureInPicture';
import { decodePlayer, playerPage, PlayerState, READ_PLAYER } from '../player/OfficialPlayer';

const TAG = 'VideoLink';
const BACKGROUND = '#000000';
const VIDEO_CONTROL_FALLBACK = '#99212121';
const TELEVISION = deviceInfo.deviceType === 'tv';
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
let nextWatchOwnerSeq = 0;

export class WatchNavigation {
  back: () => boolean = () => false;
  switchInPip: (video: WatchParams, shortPosition: number) => boolean = () => false;
  owner: string = '';
  fullscreen: boolean = false;
  private windowTransition: Promise<void> = Promise.resolve();

  applyWindowMode(context: common.Context, immersive: boolean,
    orientation?: window.Orientation): void {
    AppStorage.setOrCreate('qtubeWatchFullscreen', immersive);
    this.windowTransition = this.windowTransition.then(async () => {
      const mainWindow = await window.getLastWindow(context);
      await mainWindow.setWindowLayoutFullScreen(immersive);
      await mainWindow.setWindowSystemBarEnable(immersive ? [] : ['status', 'navigation']);
      if (!TELEVISION) {
        const targetOrientation = orientation ?? WindowDisplayAdapter.preferredBrowseOrientation();
        await mainWindow.setPreferredOrientation(targetOrientation);
      }
    }).catch(() => {
      hilog.warn(0x0, TAG, 'Fullscreen window transition unavailable');
    });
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
  @Prop initialVideo: WatchParams;
  @Prop shortsCounts: ShortsCounts | undefined = undefined;
  @Prop @Watch('standbyChanged') standby: boolean = false;
  @Prop shortResume: number = 0;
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
  onVideoAspect: (aspect: number) => void = () => {};
  onPlaybackReady: (id: string) => void = () => {};
  onShortProgress: (id: string, seconds: number) => void = () => {};
  onOpenChannel: (path: string, title: string) => void = () => {};
  @State title: string = 'YouTube';
  @StorageProp('qtubeInBackground') @Watch('backgroundChanged') inBackground: boolean = false;
  @StorageProp('videoLinkAccent') accent: string = '#16634F';
  @State playerError: string = '';
  @State embeddingBlocked: boolean = false;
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
  @State videoControlsVisible: boolean = TELEVISION;
  @State availableHeight: number = 0;
  @State availableWidth: number = 0;
  private shortsWindowActive: boolean = false;
  private shortsImmersive?: boolean;
  private localCompleted: boolean = false;
  @State officialControls: boolean = false;
  @State menu: string = '';
  @State rate: number = 1;
  @State rates: number[] = [1];
  @State captionSize: number = -9;
  @State captionsRequested: boolean = false;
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
  @State replyParent: WebComment | undefined = undefined;
  @State replies: WebComment[] = [];
  @State repliesHasMore: boolean = false;
  @State replyDraftTo: WebComment | undefined = undefined;
  @State replyDraft: string = '';
  @State commentFeedback: string = '';
  @State commentActionBusy: boolean = false;
  @State commentsBusy: boolean = false;
  @State commentsHasMore: boolean = false;
  @State commentsRetry: boolean = false;
  @State commentCount: string = '';
  @State commentNotice: string = '';

  // Disable continuous touch/sensor lightEffect & per-frame backdrop luminance colorInvert readbacks (Qmart pattern).
  private transportGlass: uiMaterial.ImmersiveMaterial | undefined = HAS_SYSTEM_GLASS ? new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: Color.Transparent,
    colorInvert: false, applyShadow: false, interactive: false, lightEffect: null
  }) : undefined;
  private playGlass: uiMaterial.ImmersiveMaterial | undefined = HAS_SYSTEM_GLASS ? new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: Color.Transparent,
    colorInvert: false, applyShadow: false, interactive: false, lightEffect: null
  }) : undefined;
  private menuGlass: uiMaterial.ImmersiveMaterial | undefined = HAS_SYSTEM_GLASS ? new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THICK, materialColor: $r('app.color.popup_material'),
    colorInvert: false, interactive: false, lightEffect: null
  }) : undefined;
  private readonly watchOwnerId: string = 'watch-' + (++nextWatchOwnerSeq).toString();
  private readonly sourceWebOwner: string = this.watchOwnerId + ':source';
  private readonly detailsWebOwner: string = this.watchOwnerId + ':details';
  private readonly qualityWebOwner: string = this.watchOwnerId + ':quality';
  private readonly downloadWebOwner: string = this.watchOwnerId + ':download';
  private sourceAttached: boolean = false;
  private detailsAttached: boolean = false;
  private downloadAttached: boolean = false;
  private detailsFetching: boolean = false;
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
  private detailsMountTimer: number = -1;
  private detailsReady: boolean = false;
  private videoAspectKnown: boolean = false;

  private params?: WatchParams;
  private surfaceAssetId: string = '';
  private origin: string = EMBED_ORIGIN;
  private controller: webview.WebviewController = new webview.WebviewController();
  private fullScreenExit?: FullScreenExitHandler;
  private nativeFullscreen: boolean = false;
  private pendingSeekUntil: number = 0;
  private restartingAudioForSeek: boolean = false;
  private resumeUntil: number = 0;
  private generation: number = 0;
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
  private videoCodec: string = '';
  private tvFormatSummary: string = '';
  private sabrSource?: NativeSabrSource;
  private sabrManifestUrl: string = '';
  private sabrHardware: boolean = false;
  private sabrHdrFallback: boolean = false;
  private embeddedPlaybackFallback: boolean = false;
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
  private webRecoveryUntil: number = 0;
  private nativeSurfaceId: string = '';
  private nativeSurfaceWidth: number = 0;
  private nativeSurfaceHeight: number = 0;
  private nativePip?: PiPWindow.PiPController;
  private openingNativePip: boolean = false;
  private pipControls: string = '';
  private pendingFragments?: Uint8Array;
  private readingFragments: boolean = false;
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

  aboutToAppear(): void {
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
  }

  private activatePlaybackContext(): void {
    if (this.params?.id && !this.params.localPath && !this.detailsMounted && !this.inBackground) {
      this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
    }
    this.navigation.owner = this.surfaceAssetId;
    this.navigation.back = () => this.handleBack();
    this.navigation.switchInPip = (video, position) => this.switchPipVideo(video, position);
    if (this.initialVideo.shorts) {
      this.shortsWindowActive = true;
      this.syncShortsWindow();
    } else if (this.navigation.fullscreen) {
      this.nativeFullscreen = true;
      this.setFullscreen(true);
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
        if (playing && this.localCompleted) {
          this.openLocalVideo(0, true);
          return;
        }
        if (this.nativeControl?.isActive()) {
          this.setNativePlaying(playing);
          return;
        }
        if (this.usesNativePlayback()) {
          this.requestedAutoplay = playing;
          return;
        }
        if (playing) {
          this.resuming = true;
          this.resumeUntil = Date.now() + 2200;
          this.isPaused = false;
          this.syncSourceWebPower();
          if (this.timer < 0 && !this.usingDirectPlayer && !this.playerError) {
            this.pollPlayer(this.generation, 0, this.requestedStart, true);
          }
        }
        this.controlPlayer(playing ? 'window.videoLinkPlayer?.setPlaying(true)' :
          'window.videoLinkPlayer?.setPlaying(false)');
        if (!playing) {
          this.isPaused = true;
          this.isPlaying = false;
          this.resuming = false;
          this.syncSourceWebPower();
        }
      }, seconds => this.seekPlayback(seconds));
      this.backgroundPlayback.claimHandoff();
    }
  }

  private standbyChanged(): void {
    this.hideShortControls();
    if (this.standby) {
      const native = this.nativeControl;
      const pip = this.nativePip;
      this.nativePip = undefined;
      pip?.stopPiP().catch(() => {});
      this.shortsWindowActive = false;
      this.shortsImmersive = undefined;
      if (this.nativeVisible && native?.isActive()) {
        this.onShortProgress(this.params?.id ?? this.initialVideo.id, native.currentTime());
        native.setPlayingFromSession(false);
        if (native instanceof MpvControlPlayer) {
          native.setBackgroundPlayback(undefined);
        }
        this.pausePlayerPolling();
      }
      this.backgroundPlayback?.close();
      this.backgroundPlayback = undefined;
      this.syncSourceWebPower();
      this.syncDetailsWebPower();
      return;
    }
    this.activatePlaybackContext();
    const native = this.nativeControl;
    if (native instanceof MpvControlPlayer && native.isActive()) {
      native.setBackgroundPlayback(this.backgroundPlayback);
      this.setNativePlaying(true);
      this.publishMediaPresentation();
      if (this.nativeVisible) {
        this.onPlaybackReady(this.params?.id ?? this.initialVideo.id);
        hilog.info(0, 'QtubeShorts', 'Promoted buffered media');
      }
    } else if (this.playerError) {
      this.openLink(this.params?.id || '');
    }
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

  private mountDetails(): void {
    clearTimeout(this.detailsMountTimer);
    this.detailsMountTimer = -1;
    if (this.detailsMounted || !this.params?.id || this.params.localPath || this.standby || this.inBackground) {
      return;
    }
    this.detailsFetching = true;
    WebPowerCoordinator.acquire(this.detailsWebOwner);
    this.detailsMounted = true;
  }

  private needsDetailsWeb(): boolean {
    return !this.inBackground && !this.standby && this.detailsMounted &&
      (this.detailsFetching || this.commentsBusy || this.liveChatOpen || this.detailsActionsActive > 0);
  }

  private wakeDetailsWeb(): void {
    if (this.inBackground || this.standby) {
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
    if (!this.usesNativePlayback()) {
      return !this.inBackground || !this.playerReady || this.isPlaying || !this.isPaused || this.resuming;
    }
    if (this.standby && this.nativeVisible) {
      return false;
    }
    if (this.liveHlsRelay !== undefined || this.sabrSource !== undefined) {
      return false;
    }
    if (this.nativeVisible && this.nativeControl?.isActive()) {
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
    const stopMedia = Boolean(this.liveHlsRelay || this.sabrSource || this.relay?.isFinished() ||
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

  private pausePlayerPolling(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private ensurePlaybackPolling(): void {
    if (this.timer >= 0 || !this.nativeControl?.isActive()) {
      return;
    }
    if (this.params?.localPath) {
      this.pollLocalVideo(this.generation);
    } else {
      this.pollPlayer(this.generation, 0, this.requestedStart, this.requestedAutoplay);
    }
  }

  private setNativePlaying(playing: boolean): void {
    const native = this.nativeControl;
    if (!native?.isActive()) {
      return;
    }
    this.requestedAutoplay = playing;
    this.isPaused = !playing;
    if (!playing) {
      this.isPlaying = false;
      this.saveCheckpoint(true);
    }
    native.setPlayingFromSession(playing);
    this.syncSourceWebPower();
    this.syncPipControls();
    if (playing) {
      this.ensurePlaybackPolling();
      if (!this.inBackground && this.videoControlsVisible && !this.initialVideo.shorts) {
        this.showVideoControls();
      }
    } else {
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
      if (this.nativeVisible) {
        this.pausePlayerPolling();
      }
    }
  }

  aboutToDisappear(): void {
    clearTimeout(this.detailsMountTimer);
    this.detailsMountTimer = -1;
    this.stopLiveChat();
    this.videoDownload?.cancel();
    if (this.initialVideo.shorts && this.nativeVisible && this.nativeControl?.isActive()) {
      this.onShortProgress(this.params?.id ?? this.initialVideo.id, this.nativeControl.currentTime());
    }
    this.saveCheckpoint(true);
    this.stopPlayerPolling();
    this.backgroundPlayback?.close();
    this.artworkUrl = '';
    this.mediaArtwork = undefined;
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
    const artwork = this.mediaArtwork ?? (this.artworkUrl || undefined);
    this.backgroundPlayback?.setPresentation(this.title, this.channel, artwork);
    this.nativeControl?.setPresentation(this.title, this.channel, artwork);
  }

  private updateMediaArtwork(): void {
    const url = this.channelAvatar;
    if (/^https:\/\/(?:yt3\.ggpht\.com|yt3\.googleusercontent\.com|lh3\.googleusercontent\.com)\//i.test(url) &&
      url !== this.artworkUrl) {
      this.artworkUrl = url;
      this.mediaArtwork = undefined;
      this.loadMediaArtwork(url);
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
          this.mediaArtwork = artwork;
          this.publishMediaPresentation();
        } else {
          await artwork.release();
        }
      } finally {
        await source.release();
      }
    } catch (_) {
      // The session already has the creator's HTTPS artwork URI.
    } finally {
      request.destroy();
    }
  }

  private stopDetails(): void {
    this.detailGeneration++;
    this.detailsFetching = false;
    if (this.detailTimer >= 0) {
      clearTimeout(this.detailTimer);
      this.detailTimer = -1;
    }
    this.syncDetailsWebPower();
  }

  private beginDetails(): void {
    this.stopDetails();
    if (this.inBackground || this.standby) {
      return;
    }
    this.detailsFetching = true;
    this.wakeDetailsWeb();
    this.loadDetails(this.detailGeneration, 0);
  }

  private async loadDetails(generation: number, attempt: number): Promise<void> {
    if (generation !== this.detailGeneration || !this.params?.id || !this.detailsReady || this.inBackground) {
      if (generation === this.detailGeneration) {
        this.detailsFetching = false;
        this.syncDetailsWebPower();
      }
      return;
    }
    const id = this.params.id;
    try {
      if (this.comments.length === 0 && !this.commentNotice && attempt % 3 === 0) {
        await this.detailsController.runJavaScript(requestWatchComments(id));
      }
      const details = decodeWatchDetails(await this.detailsController.runJavaScript(readWatchDetails(id)));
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
    const wantsComments = (!this.commentCount || this.comments.length === 0) && !this.commentNotice;
    if (!this.inBackground && attempt < 16 && (!this.title || !this.channel || !this.channelAvatar || !this.likes || !this.videoAspectKnown || wantsComments)) {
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
    this.description = details.description;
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
  }

  private openLiveChat(): void {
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
      const messages = decodeLiveChat(await this.detailsController.runJavaScript(readLiveChat(id)));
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
      if (generation === this.liveChatGeneration && this.liveMessages.length > 0 && this.followLiveChat) {
        this.liveChatScroller.scrollEdge(Edge.Bottom);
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

  private openComments(): void {
    if (this.liveChat || this.isLiveStream) {
      this.openLiveChat();
      return;
    }
    this.commentsOpen = true;
    this.replyParent = undefined;
    this.restoreComments();
  }

  private closeComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.commentsOpen = false;
    this.commentsRetry = false;
  }

  private openReplies(parent: WebComment): void {
    this.stopComments();
    this.replies = [];
    this.repliesHasMore = false;
    this.replyParent = parent;
    this.restoreComments(parent);
  }

  private backToComments(): void {
    this.stopComments();
    this.cancelReply();
    this.commentFeedback = '';
    this.replyParent = undefined;
    this.commentsRetry = false;
    if (this.comments.length < COMMENT_PAGE_SIZE && !this.commentNotice) {
      this.loadCommentPage(COMMENT_PAGE_SIZE);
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
    if (!this.commentsOpen || this.commentsBusy || !this.params?.id || this.inBackground) {
      return;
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
    if (!this.commentsOpen || this.commentGeneration !== generation || this.inBackground) {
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
      const page = this.detailsReady ? decodeWatchComments(await this.detailsController.runJavaScript(script)) : undefined;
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
          await this.detailsController.runJavaScript(readWatchComments(id, Math.max(target, this.comments.length), true));
        }
      } else if (parent && this.detailsReady && requestMore) {
        await this.detailsController.runJavaScript(readWatchComments(id, this.comments.length, true));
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
    if (!this.params?.id || this.commentActionBusy) {
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    this.commentFeedback = '';
    try {
      const result = await this.detailsController.runJavaScript(watchCommentAction(this.params.id, comment.id, action));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.includes('sent')) {
        const parent = this.replyParent;
        if (parent?.id === comment.id) {
          const raw = await this.detailsController.runJavaScript(readWatchComments(this.params.id,
            Math.max(COMMENT_PAGE_SIZE, this.comments.length), false));
          const fresh = decodeWatchComments(raw)?.comments.find(item => item.id === parent.id);
          if (fresh && generation === this.commentGeneration) {
            this.replyParent = fresh;
          }
        } else {
          this.loadCommentPage(Math.max(COMMENT_PAGE_SIZE, parent ? this.replies.length : this.comments.length));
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
    if (!recipient || !message || this.commentActionBusy || !this.params?.id) {
      return;
    }
    const generation = this.commentGeneration;
    this.commentActionBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    try {
      const result = await this.detailsController.runJavaScriptExt(postWatchReply(this.params.id, recipient.id, message));
      if (generation !== this.commentGeneration) {
        return;
      }
      if (result.getString() === 'sent') {
        this.cancelReply();
        this.commentFeedback = tr('已提交给 YouTube', this.uiLocale);
        this.loadCommentPage(Math.max(COMMENT_PAGE_SIZE, this.replies.length));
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
    if (this.likeBusy || !this.params?.id) {
      return;
    }
    if (!this.detailsReady) {
      this.feedback = tr('正在连接 YouTube，请稍后再试。', this.uiLocale);
      return;
    }
    const label = action === 'subscribe' ? tr('订阅', this.uiLocale) : (action === 'dislike' ? tr('点踩', this.uiLocale) : tr('点赞', this.uiLocale));
    this.feedback = '';
    this.likeBusy = true;
    this.detailsActionsActive++;
    this.wakeDetailsWeb();
    try {
      const result = await this.detailsController.runJavaScript(toggleWatchAction(this.params.id, action));
      if (result === '"sign-in"' || result === 'sign-in') {
        this.feedback = tr('登录 YouTube 后可以', this.uiLocale) + label + '。';
      } else if (result === '"sent"' || result === 'sent') {
        const previous = this.interactionState(action);
        for (let attempt = 0; attempt < 4; attempt++) {
          await new Promise<void>(resolve => { setTimeout(resolve, 350); });
          const updated = decodeWatchDetails(
            await this.detailsController.runJavaScript(readWatchDetails(this.params.id)));
          if (updated) {
            this.showDetails(updated);
            if (this.interactionState(action) !== previous) {
              return;
            }
          }
        }
        this.feedback = tr('YouTube 暂未确认', this.uiLocale) + label + tr('状态。', this.uiLocale);
      } else {
        this.feedback = tr('YouTube 暂时无法处理', this.uiLocale) + label + '。';
      }
    } catch (_) {
      this.feedback = tr('YouTube 暂时无法处理', this.uiLocale) + label + '。';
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

  private async openInitialVideo(shortPosition: number = this.shortResume): Promise<void> {
    const id = this.params?.id || '';
    const generation = this.generation;
    this.playbackOpenAt = Date.now();
    this.initialQualityPending = true;
    let start = this.initialVideo.shorts ? shortPosition : 0;
    const continuedStart = this.initialVideo.startPosition;
    if (typeof continuedStart === 'number' && Number.isFinite(continuedStart) && continuedStart > 0) {
      start = continuedStart;
    } else if (id && !this.initialVideo.shorts && AppStorage.get<boolean>('qtubeResumeEnabled') !== false) {
      start = await this.progressStore?.read(id).catch(() => 0) ?? 0;
    }
    if (id && !this.standby && !this.params?.localPath) {
      AppStorage.setOrCreate('qtubeContinueVideoId', id);
      AppStorage.setOrCreate('qtubeContinueTitle', this.title || this.params?.title || 'YouTube');
      AppStorage.setOrCreate('qtubeContinueKids', this.params?.kids === true);
      AppStorage.setOrCreate('qtubeContinueShorts', this.initialVideo.shorts === true);
      AppStorage.setOrCreate('qtubeContinuePosition', Math.max(0, Math.floor(start)));
    }
    if (generation === this.generation) {
      this.openLink(id, start);
    }
  }

  private saveCheckpoint(force: boolean = false): void {
    const id = this.params?.id;
    if (!id || this.isLiveStream || !this.playbackStarted || this.duration <= 0 ||
      AppStorage.get<boolean>('qtubeResumeEnabled') === false) {
      return;
    }
    const now = Date.now();
    if (force || now - this.checkpointAt >= 5000) {
      this.checkpointAt = now;
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.playbackTime : this.playbackTime;
      this.progressStore?.save(id, position, this.duration).catch(() => {});
      if (!this.standby && !this.params?.localPath) {
        AppStorage.setOrCreate('qtubeContinueVideoId', id);
        AppStorage.setOrCreate('qtubeContinueTitle', this.title || this.params?.title || 'YouTube');
        AppStorage.setOrCreate('qtubeContinuePosition', Math.max(0, Math.floor(position)));
      }
    }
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
    this.localCompleted = false;
    this.stopPlayerPolling();
    this.closeRelay(this.systemPip && this.nativePip !== undefined);
    this.requestedStart = start;
    this.requestedAutoplay = autoplay;
    this.playerError = '';
    this.playbackTime = start;
    this.duration = this.params?.localDuration ?? 0;
    this.playerReady = false;
    this.isPaused = !autoplay;
    this.isPlaying = false;
    if (!this.startSurfacePlayback(this.generation)) {
      this.playerError = tr('无法打开此下载', this.uiLocale);
      return;
    }
    this.pollLocalVideo(this.generation);
  }

  private pollLocalVideo(generation: number): void {
    this.timer = -1;
    const native = this.nativeControl;
    if (generation !== this.generation || !(native instanceof MpvControlPlayer) || !native.isActive()) {
      return;
    }
    this.playerReady = this.nativeVisible;
    this.playbackStarted = this.nativeVisible;
    if (this.localCompleted) {
      return;
    }
    this.playbackTime = this.nativeVisible ? native.currentTime() : this.requestedStart;
    this.isPlaying = native.isPlaying();
    this.isPaused = !native.shouldPlay();
    this.syncPipControls();
    const aspect = native.videoAspect();
    if (aspect > 0 && Number.isFinite(aspect)) {
      this.videoAspect = aspect;
    }
    if (this.isPlaying) {
      this.backgroundPlayback?.reportTimeline(this.playbackTime, this.duration, this.rate);
      this.recordWatch();
      this.saveCheckpoint();
    } else if (this.nativeVisible && this.isPaused) {
      // Zero timer wakeups while local playback is paused.
      return;
    }
    const interval = this.inBackground && !this.systemPip ? 1500 : 350;
    this.timer = setTimeout(() => this.pollLocalVideo(generation), interval);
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
    this.stopPlayerPolling();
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
    this.requestedStart = start;
    this.playerOpeningAt = Date.now();
    this.requestedAutoplay = autoplay;
    this.restartingAudioForSeek = keepAudio;
    this.foregroundHandoffAt = 0;
    this.nextStarted = false;
    this.backgroundPlayback?.reportTimeline(start);
    if (!this.standby && !this.nativePip) {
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
    this.rates = [1];
    this.captionSize = -9;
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
      this.pollPlayer(this.generation, 0, start, autoplay);
    } catch (_) {
      if (this.usesNativePlayback()) {
        this.failNativePlayback();
      } else {
        this.loadDirectPlayer(id, appOrigin, start, autoplay);
      }
    }
  }

  private loadDirectPlayer(id: string, appOrigin: string, start: number, autoplay: boolean): void {
    this.stopPlayerPolling();
    this.usingDirectPlayer = true;
    try {
      this.controller.loadUrl(this.origin + '/embed/' + id + '?playsinline=1&fs=1&controls=1&start=' +
        Math.floor(start).toString() + '&autoplay=' + (autoplay ? '1' : '0') +
        (this.captionsRequested ? '&cc_load_policy=1' : ''),
        [{ headerKey: 'Referer', headerValue: appOrigin }]);
    } catch (_) {
      this.playerError = tr('播放器加载失败，请重试。', this.uiLocale);
    }
  }

  private stopPlayerPolling(): void {
    this.generation++;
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
      const bytes = context.resourceManager.getRawFileContentSync('fragment-probe.js');
      let flag = '';
      if (mode === 'rolling' || mode === 'audio') {
        flag = 'globalThis.qtubeRolling = true;\n';
      }
      if (mode === 'audio') {
        flag += 'globalThis.qtubeAudioRelay = true;\n';
        const requests = context.resourceManager.getRawFileContentSync('audio-only-request.js');
        scripts.push({ script: new util.TextDecoder().decodeToString(requests),
          scriptRules: ['https://www.youtube.com'] });
      }
      scripts.push({ script: flag + new util.TextDecoder().decodeToString(bytes), scriptRules:
        ['https://com.cex.qtube', 'https://www.youtube.com', 'http://127.0.0.1:39334'] });
    }
    return scripts;
  }

  private syncNativeVideoOutput(): void {
    const native = this.nativeControl;
    if (!(native instanceof MpvControlPlayer) || !native.isActive() || this.standby) {
      return;
    }
    const wantVideo = !this.inBackground || this.systemPip;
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
      // Never toggle vid=auto on a running vid=no HLS/DASH libmpv instance: mpv pauses audio
      // while waiting for discarded video packets. Stage a fresh video player on the alternate
      // surface instead so audio continues uninterrupted until the decoded video frame swaps in.
      if (this.foregroundRestoreTarget === native) {
        return;
      }
      native.syncNow();
      this.restoreForegroundVideo(this.generation, native, offMs);
      return;
    }
    if (offMs > 3000 && this.isLiveStream && this.liveAtEdge && this.liveHlsSource) {
      this.seekLive(this.liveEdge);
    }
  }

  private backgroundChanged(): void {
    if (this.liveChatOpen) {
      if (this.inBackground) {
        this.stopLiveChat();
      } else {
        this.wakeDetailsWeb();
        this.pollLiveChat(++this.liveChatGeneration);
      }
    }
    this.foregroundHandoffAt = 0;
    if (this.inBackground) {
      this.cancelQualityStage();
    }
    this.syncNativeVideoOutput();
    if (this.inBackground) {
      clearTimeout(this.controlsTimer);
      this.controlsTimer = -1;
      clearTimeout(this.detailsMountTimer);
      this.detailsMountTimer = -1;
      this.stopDetails();
      this.stopComments();
      this.syncDetailsWebPower(true);
      this.saveCheckpoint(true);
      const native = this.nativeControl;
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
      if (this.params?.id && !this.params.localPath && !this.standby) {
        if (!this.detailsMounted) {
          this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
        } else if (this.detailsReady && (!this.title || !this.related.length)) {
          this.beginDetails();
        }
      }
      this.syncDetailsWebPower();
      this.syncSourceWebPower();
      if (this.nativeControl?.isActive() && this.nativeControl.shouldPlay()) {
        this.pausePlayerPolling();
        this.ensurePlaybackPolling();
      } else if (!this.usesNativePlayback() && this.timer < 0 && !this.usingDirectPlayer &&
        !this.playerError && this.params?.id) {
        this.pollPlayer(this.generation, 0, this.requestedStart, this.requestedAutoplay);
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
    if (generation !== this.generation || this.usingFragments || (this.systemPip && !this.standby) ||
      (this.minimized && !this.usesNativePlayback()) || this.officialControls ||
      !this.relay || !this.relayUrl) {
      return;
    }
    if (this.usesNativePlayback()) {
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
      const result = await this.controller.runJavaScriptExt('window.qtubeStartRelay?.(' + JSON.stringify(FRAGMENT_SOURCE) + ') ?? false');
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
    useTvHardware: boolean = false, prepared?: MpvControlPlayer): boolean {
    const source = manifest || this.params?.localPath || this.relayUrl;
    const surface = this.alternateSurfaceActive ? this.alternateSurfaceId : this.nativeSurfaceId;
    if (!surface || !source) {
      return false;
    }
    const standaloneManifest = !!manifest && !sabr && this.liveHlsRelay !== undefined;
    const native = prepared ?? new MpvControlPlayer(source, surface, this.requestedAutoplay && !this.standby,
      standaloneManifest ? 0 : this.relayTimelineBase, standaloneManifest || this.isLiveStream ? 0 : this.requestedStart,
      this.nativeSurfaceWidth, this.nativeSurfaceHeight, this.backgroundPlayback, useTvHardware, false,
      sabr ? this.sabrSource?.outputFrameRateLimit() ?? 0 : 0);
    hilog.info(0x0, 'QtubeRelay', 'Starting libmpv directly at %{public}d ms, source starts at %{public}d ms',
      Math.round(this.requestedStart * 1000), Math.round(this.relayTimelineBase * 1000));
    this.nativeControl = native;
    if (this.inBackground && !this.systemPip && !this.standby) {
      native.setVideoOutput(false);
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
    native.setStartHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (!this.isLiveStream && this.previousQuality !== undefined &&
          (Math.abs(native.currentTime() - this.requestedStart) > 1.25 ||
          (sabr && this.sabrSource && !this.sabrSource.matchesDecodedFrame(native.videoHeight(), native.videoAspect())))) {
          this.restorePreviousQuality();
          return;
        }
        this.restartingAudioForSeek = false;
        this.nativeVisible = true;
        if (this.standby) {
          hilog.info(0, 'QtubeShorts', 'Next media buffered');
        } else {
          this.onPlaybackReady(this.params?.id ?? this.initialVideo.id);
          this.mountDetails();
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
        if (this.standby) {
          this.pausePlayerPolling();
        }
        hilog.info(0x0, 'QtubeRelay', 'libmpv output ready at %{public}d ms, engine startup %{public}d ms',
          Math.round(native.currentTime() * 1000), Date.now() - this.nativeStartAt);
      }
    });
    native.setCompletionHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
        if (this.isLiveStream) {
          this.resumeStalledNativePlayback(0);
        } else {
          this.finishNativePlayback(native);
        }
      }
    });
    native.setFailureHandler(() => {
      if (generation === this.generation && this.nativeControl === native) {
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
          hilog.warn(0x0, 'QtubeRelay', 'Live manifest failed; trying collected live media');
        } else {
          this.resumeStalledNativePlayback(this.isLiveStream ? 0 : Math.max(this.requestedStart, native.currentTime()));
        }
      }
    });
    this.publishMediaPresentation();
    return true;
  }

  private failNativePlayback(embedError: number = 0): void {
    this.embeddingBlocked = embedError === 101 || embedError === 150;
    if (this.embeddingBlocked && this.params?.id && !this.firstPartySource && !this.params.kids &&
      AppStorage.get<string>('qtubeMseSource') === 'rolling') {
      this.firstPartySource = true;
      this.supportedQualities = [];
      this.embeddedPlaybackFallback = false;
      if (!this.standby && !this.detailsMounted) {
        clearTimeout(this.detailsMountTimer);
        this.detailsMountTimer = setTimeout(() => this.mountDetails(), DETAILS_STARTUP_TIMEOUT_MS);
      }
      hilog.info(0, TAG, 'Trying top-level watch source in the native player');
      this.openLink(this.params.id, this.requestedStart, this.requestedAutoplay);
      return;
    }
    if (this.firstPartySource) {
      this.embeddingBlocked = true;
    }
    if (!this.embeddingBlocked && this.restorePreviousQuality()) {
      return;
    }
    if (!this.embeddingBlocked && this.params?.id && !this.params.localPath && !this.initialVideo.shorts &&
      !this.embeddedPlaybackFallback && embedError !== 100 && embedError !== 153) {
      const position = this.nativeVisible ? this.nativeControl?.currentTime() ?? this.requestedStart : this.requestedStart;
      this.embeddedPlaybackFallback = true;
      this.preferAvc = false;
      this.requestedQuality = 'auto';
      hilog.warn(0x0, TAG, 'Retrying with the embedded player, error=%{public}d', embedError);
      this.openLink(this.params.id, position, this.requestedAutoplay);
      return;
    }
    this.stopPlayerPolling();
    this.closeRelay();
    this.backgroundPlayback?.update(false, this.title);
    this.playerError = tr(this.embeddingBlocked ? '发布者已关闭站外播放。' :
      '原生播放器暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
    this.syncSourceWebPower();
    this.showVideoControls();
  }

  private finishNativePlayback(native: NativeControlPlayer | MpvControlPlayer): void {
    const time = native.currentTime();
    if (!this.params?.localPath && this.duration > 0 && time + 0.85 < this.duration) {
      this.resumeStalledNativePlayback(time);
      return;
    }
    this.playbackStarted = true;
    if (this.params?.localPath && this.params.id) {
      this.localCompleted = true;
      this.progressStore?.save(this.params.id, this.duration, this.duration).catch(() => {});
      this.playbackTime = this.duration;
      this.setNativePlaying(false);
      this.showVideoControls();
      return;
    }
    this.saveCheckpoint(true);
    if (this.initialVideo.shorts) {
      native.setPlayingFromSession(false);
      this.playNextRecommendation();
    } else if (!this.playNextRecommendation()) {
      this.setNativePlaying(false);
    }
  }

  private checkNativePlayback(native: NativeControlPlayer | MpvControlPlayer): boolean {
    const now = Date.now();
    const time = native.currentTime();
    if (!this.nativeVisible && native.shouldPlay() && now - this.nativeStartAt >= 16000) {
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
    if (this.manualQualityAttempt === this.qualityAttempt && !finished && !this.inBackground) {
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
    this.pollPlayer(this.generation, 0, this.requestedStart, playing);
    return true;
  }

  private resumeStalledNativePlayback(time: number): void {
    if (this.restorePreviousQuality()) {
      return;
    }
    hilog.warn(0x0, 'QtubeRelay', 'Native stream stalled at %{public}d of %{public}d',
      Math.floor(time), Math.floor(this.duration));
    if (this.usesNativePlayback()) {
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
      AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.readingFragments) {
      return false;
    }
    const time = native.currentTime();
    const playing = native.shouldPlay();
    const now = Date.now();
    if (!this.foregroundHandoffAt || now - this.foregroundHandoffAt > 3200) {
      this.foregroundHandoffAt = now;
      const target = Math.min(Math.max(time, this.duration ? this.duration - 0.4 : time), time + (playing ? 0.7 : 0));
      await this.controller.runJavaScript('window.qtubePrepareForeground?.(' + target + ',' + playing + ')');
    }
    const restored = await this.controller.runJavaScriptExt('window.qtubeCommitForeground?.(' + time + ',' + playing + ') ?? false');
    if (generation !== this.generation || this.inBackground || !restored.getBoolean()) {
      return false;
    }
    this.usingFragments = false;
    this.foregroundHandoffAt = 0;
    this.closeRelay();
    hilog.info(0x0, 'QtubeRelay', 'Foreground handoff resumed at seconds=%{public}d', Math.floor(time));
    return true;
  }

  private closeRelay(keepPip: boolean = false): void {
    this.nativeVisible = false;
    this.sabrSource?.close();
    this.sabrSource = undefined;
    this.sabrManifestUrl = '';
    this.sabrHardware = false;
    this.cancelQualityStage();
    this.alternateSurfaceActive = false;
    this.liveContinuityBase = 0;
    this.startupBootstrap = undefined;
    this.sabrSampleStart = -1;
    if (!keepPip) {
      const pip = this.nativePip;
      this.nativePip = undefined;
      if (pip) {
        pip.off('controlEvent');
        pip.off('stateChange');
        pip.stopPiP().catch(() => {});
      }
    }
    const relay = this.relay;
    const liveRelay = this.liveHlsRelay;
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
  }

  private async readFragmentBytes(object: string, size: number, generation: number,
    controller: webview.WebviewController = this.playbackSourceController()): Promise<Uint8Array> {
    const bytes = new Uint8Array(size);
    let offset = 0;
    while (offset < size && generation === this.generation) {
      const length = Math.min(this.fragmentBridgeChunkSize, size - offset);
      try {
        const result = await controller.runJavaScriptExt(object + '.read(' + offset + ',' + length + ')');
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
    if (this.readingFragments || this.relaySuppressed || (!duration && !this.isLiveStream)) {
      return;
    }
    this.readingFragments = true;
    const sourceController = this.playbackSourceController();
    const startSurface = !this.isLiveStream && this.usesNativePlayback() && !this.usingFragments && !!this.nativeSurfaceId;
    const startupRunway = this.standby ? 4 : 2;
    try {
      for (let n = 0; n < 6 && generation === this.generation; n++) {
        const reply = await sourceController.runJavaScript(
          'JSON.stringify(window.qtubeRollingProbe?.next(' + duration + ') ?? [])');
        if (generation !== this.generation) {
          return;
        }
        const body = reply.startsWith('"') ? JSON.parse(reply) as string : reply;
        const packet = JSON.parse(body) as Array<number | boolean>;
        const size = Number(packet[0]);
        if (size === 0 && packet[3] === true && this.relay) {
          this.relay.finish();
          await sourceController.runJavaScript('window.qtubeRollingProbe?.commit()');
          this.syncSourceWebPower();
          break;
        }
        const maximumPacketSize = TELEVISION ? 32 * 1024 * 1024 : 12 * 1024 * 1024;
        if (!Number.isInteger(size) || size <= 0 || size > maximumPacketSize) {
          break;
        }
        const init = packet[2] === true;
        const discontinuity = packet[8] === true;
        const bytes = await this.readFragmentBytes('window.qtubeRollingProbe', size, generation);
        if (generation !== this.generation) {
          return;
        }
        if (init && discontinuity && this.relay) {
          this.relay.setDiscontinuityInit(bytes);
        } else if (init) {
          hilog.info(0x0, 'QtubeRelay', 'Opening stream for initialization bytes=%{public}d', size);
          const context = this.getUIContext().getHostContext();
          const relay = new FragmentPlaylist(this.usesNativePlayback() && !this.isLiveStream ? context?.cacheDir : undefined);
          this.relay = relay;
          try {
            this.relayUrl = await relay.open();
          } catch (error) {
            relay.close();
            if (this.relay === relay) {
              this.relay = undefined;
            }
            throw new Error(String(error));
          }
          if (generation !== this.generation) {
            relay.close();
            return;
          }
          relay.setInit(bytes, Number(packet[5]) || 0);
          hilog.info(0x0, 'QtubeRelay', 'Loopback stream opened');
        } else {
          await this.relay?.append(bytes, Number(packet[1]), packet[3] === true);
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
        }
        await sourceController.runJavaScript('window.qtubeRollingProbe?.commit()');
        if (startSurface && this.relay?.hasStartupNear(this.requestedStart, startupRunway, duration)) {
          // Start playback as soon as there is enough data. The next poll drains the remaining fragments.
          break;
        }
      }
      if (generation !== this.generation || !this.relay) {
        return;
      }
      if (startSurface && !this.usingFragments && this.relay.hasStartupNear(this.requestedStart, startupRunway, duration)) {
        if (this.sabrSource) {
          if (this.previousQuality !== undefined || Date.now() - this.playerOpeningAt < PREFERRED_STREAM_HEAD_START_MS) {
            return;
          }
          this.useBufferedStartup();
        }
        await sourceController.runJavaScript('window.qtubeIdleSource?.()');
        if (this.standby) {
          hilog.info(0, 'QtubeShorts', 'Next source has startup fragments');
        }
      }
      await this.startAudioHandoff(generation);
      const native = this.nativeControl;
      const mode = AppStorage.get<string>('qtubeMseSource');
      if (generation === this.generation && !this.isLiveStream && this.usingFragments &&
        (mode === 'rolling' ? native?.shouldPlay() : native?.isPlaying()) &&
        (mode === 'rolling' ? this.nativeVisible :
          AppStorage.get<boolean>('qtubeDeferredRelay') !== true || this.inBackground)) {
        await sourceController.runJavaScript('window.qtubeRollingProbe?.requestMore(' + (native?.currentTime() ?? 0) +
          ',' + duration + ')');
      }
    } catch (error) {
      hilog.warn(0x0, 'QtubeRelay', 'Fragment feed error %{public}s', String(error));
    } finally {
      this.readingFragments = false;
    }
  }

  private async tryFragmentPlayback(generation: number): Promise<void> {
    if (!AppStorage.get<string>('qtubeMseSource') || this.readingFragments || this.usingFragments) {
      return;
    }
    this.readingFragments = true;
    try {
      const size = (await this.controller.runJavaScriptExt('window.qtubeFragmentProbe?.prepare() || 0')).getNumber();
      if (!Number.isInteger(size) || size <= 0 || size > 24 * 1024 * 1024) {
        return;
      }
      const merged = await this.readFragmentBytes('window.qtubeFragmentProbe', size, generation);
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
      this.readingFragments = false;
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

  private playNextRecommendation(): boolean {
    if (this.nextStarted || !this.playbackStarted || this.isLiveStream || this.params?.localPath) {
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
      return false;
    }
    this.nextStarted = true;
    hilog.info(0x0, 'QtubeRelay', 'Autoplaying next recommendation');
    this.onOpenRelated({ id: next.id, title: next.title, kids: false }, this.systemPip);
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

  private seekLive(value: number): void {
    const live = this.liveHlsSource;
    if (!this.liveHlsRelay || !live?.canSeek() || !Number.isFinite(value)) {
      return;
    }
    const native = this.nativeControl;
    this.requestedAutoplay = native?.shouldPlay() ?? this.requestedAutoplay;
    this.nativeControl = undefined;
    this.nativeVisible = false;
    this.isWaitingToPlay = this.requestedAutoplay;
    this.liveHlsRelay.close();
    native?.release();
    this.cancelQualityStage();
    this.liveContinuityBase = 0;
    this.liveDvrBase = live.seek(value);
    this.liveAtEdge = live.entryFile() === 'live.m3u8';
    this.playbackTime = this.liveDvrBase;
    this.openLiveRelay(this.generation, live);
  }

  private async pollPlayer(generation: number, attempt: number, start: number, autoplay: boolean): Promise<void> {
    this.timer = -1;
    if (generation !== this.generation) {
      return;
    }
    try {
      await this.restoreAudioRelayVideo(generation);
      if (generation !== this.generation) {
        return;
      }
      const skipWebStateRead = this.usesNativePlayback() && this.nativeVisible && this.nativeControl?.isActive() === true &&
        (this.sourceWebSleeping || this.sabrSource !== undefined || this.liveHlsRelay !== undefined ||
          this.relay?.isFinished() === true || !this.nativeControl.shouldPlay() ||
          (!this.isLiveStream && this.duration > 0 && (this.inBackground || this.supportedQualities.length > 0)));
      let sample: PlayerState | undefined = undefined;
      if (!skipWebStateRead) {
        const sourceId = JSON.stringify(this.params?.id || '');
        const read = this.firstPartySource ?
          '(location.origin === "https://www.youtube.com" && location.pathname === "/watch" && ' +
          'window.videoLinkPlayer?.sourceId === ' + sourceId + ') ? ' +
          READ_PLAYER + ' : "null"' : READ_PLAYER;
        sample = decodePlayer(await this.playbackSourceController().runJavaScript(read));
        if (generation !== this.generation) {
          return;
        }
      }
      if (sample?.isLive) {
        this.isLiveStream = true;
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
      let waitForSabr = highResolution > 0;
      const canPreferHdr = canUseSabr && !this.initialQualityPending &&
        !this.sabrHdrFallback && (preference === DEFAULT_QUALITY || preference === 'auto');
      if (canUseSabr && sample?.sabrBootstrap) {
        const bootstrap = await this.readSabrBootstrap(this.playbackSourceController(), this.params?.id || '');
        if (generation !== this.generation) {
          return;
        }
        if (bootstrap) {
          this.sabrOptions = sabrQualities(bootstrap);
          this.startupBootstrap = bootstrap;
          hilog.info(0x0, 'QtubeTvFormats', 'Native quality options %{public}s requested %{public}d',
            this.sabrOptions.join(','), highResolution);
          if (!this.sabrSource && !this.nativeControl?.isActive()) {
            if (highResolution && this.sabrOptions.includes(preference)) {
              this.openSabrPlayback(generation, bootstrap, highResolution);
            } else if (highResolution) {
              // A configured UHD preference must not reject an ordinary HD or SD capture.
              waitForSabr = false;
              this.requestedQuality = 'auto';
              this.previousQuality = undefined;
              await this.playbackSourceController().runJavaScript('window.qtubeRequestedVideoHeight = 0');
            } else if (canPreferHdr && hasSabrHdr(bootstrap, 1080)) {
              this.openSabrPlayback(generation, bootstrap, 1080, true);
            }
          }
        }
      }
      if (generation !== this.generation) {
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
      } else if (!this.embeddedPlaybackFallback && (mode === 'rolling' || mode === 'audio')) {
        if ((!this.foregroundHandoffAt || this.inBackground) && !this.liveHlsRelay && !this.relay?.isFinished() &&
          (!this.nativeVisible || !this.nativeControl?.isActive() || this.nativeControl.shouldPlay())) {
          this.feedRollingPlayback(generation, this.isLiveStream ? 0 : (sample?.duration || this.duration));
        }
      } else if (!this.embeddedPlaybackFallback && attempt % 4 === 0) {
        this.tryFragmentPlayback(generation);
      }
      if (!this.usesNativePlayback() && this.preferAvc && !this.usingFragments && (sample?.error === 5 ||
        (autoplay && attempt >= 26 && sample?.state === 3 && sample.seconds === 0))) {
        hilog.info(0x0, TAG, 'AVC startup unavailable; using default codecs');
        this.preferAvc = false;
        this.openLink(this.params?.id || '', start, autoplay);
        return;
      }
      if (sample?.qualities?.length || this.sabrOptions.length) {
        const levels = sample?.qualities ?? [];
        const options = STREAM_QUALITIES.filter(option => this.sabrOptions.includes(option.value) ||
          (levels.includes(option.value) && (!this.firstPartySource || !SABR_QUALITY_HEIGHT[option.value])));
        if (options.map(option => option.value).join(',') !== this.supportedQualities.map(option => option.value).join(',')) {
          this.supportedQualities = options;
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
        if (!this.isLiveStream && sample?.duration) {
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
          this.syncPipControls();
          this.isWaitingToPlay = !this.nativeVisible && !paused;
          this.playbackStarted = this.playbackStarted || this.nativeVisible;
          if (this.isLiveStream && this.liveHlsSource?.canSeek() && this.liveHlsRelay) {
            this.liveDvrAvailable = true;
            this.liveEdge = this.liveHlsSource.edge();
            this.playbackTime = this.liveAtEdge ? this.liveEdge :
              Math.min(this.liveEdge, this.liveDvrBase + native.currentTime());
            this.backgroundPlayback?.reportTimeline(this.playbackTime, this.liveEdge, this.rate);
          } else {
            this.playbackTime = this.nativeVisible ? native.currentTime() : this.requestedStart;
            this.backgroundPlayback?.reportTimeline(this.playbackTime, this.duration, this.rate);
          }
          if (this.nativeVisible && native.isPlaying()) {
            this.recordWatch();
            this.saveCheckpoint();
          }
        } else if (!this.liveHlsRelay &&
          Date.now() - this.playerOpeningAt >= (this.previousQuality !== undefined ? 18000 : 12500)) {
          if (waitForSabr || this.sabrSource) {
            this.fallBackFromSabr();
          } else {
            this.failNativePlayback();
          }
          return;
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
        this.timer = setTimeout(() => this.pollPlayer(generation, attempt + 1, start, autoplay), interval);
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
        this.backgroundPlayback?.update(false, this.title);
        this.playerError = tr('YouTube 暂时无法播放此视频，可在 YouTube 打开。', this.uiLocale);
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
        this.backgroundPlayback?.reportTimeline(sample.seconds, sample.duration, sample.rate);
        if (sample.state === 1 && sample.seconds > 0) {
          this.playbackStarted = true;
          this.recordWatch();
        }
        if (sample.state === 0 && this.playNextRecommendation()) {
          return;
        }
        this.playerReady = true;
        this.isPlaying = sample.state === 1 || sample.state === 3;
        const keepingAudioTask = this.restartingAudioForSeek || (this.relay && (this.usingFragments ||
          (mode === 'audio' && AppStorage.get<boolean>('qtubeInBackground') === true &&
            this.backgroundHandoffRequested && !this.systemPip && !this.minimized)));
        if (!this.nativeControl?.isActive() && !keepingAudioTask) {
          this.backgroundPlayback?.update(this.isPlaying && (sample.state === 1 || sample.seconds > 0),
            this.title || 'YouTube');
        }
        if (sample.state === 2 && !this.isPaused && !this.officialControls) {
          this.showVideoControls();
        }
        this.isPaused = sample.state === 2;
        this.isWaitingToPlay = sample.state <= 0 || sample.state === 5;
        if (this.resuming && (this.isPlaying || Date.now() >= this.resumeUntil)) {
          this.resuming = false;
        }
        this.duration = sample.duration;
        this.rate = sample.rate;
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
    }
    if (generation === this.generation) {
      this.syncSourceWebPower();
      if (!this.playerReady && attempt >= 20) {
        this.fallbackPlayer(start, autoplay);
      } else if (this.inBackground && !this.systemPip && this.playerReady && this.isPaused &&
        !this.isPlaying && !this.resuming && !this.usingFragments) {
        // Zero timer wakeups while embedded fallback playback is paused in the background.
        return;
      } else {
        const interval = this.inBackground && !this.systemPip ? 1000 : 500;
        this.timer = setTimeout(() => this.pollPlayer(generation, attempt + 1, start, autoplay), interval);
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
    if (!this.initialQualityPending || !this.nativeVisible || !native.isPlaying() || this.standby ||
      this.systemPip || this.inBackground || this.nativeVideoHeight <= 0) {
      return false;
    }
    const currentHeight = Math.round(this.nativeVideoHeight * Math.min(1, native.videoAspect() || 1));
    const position = native.currentTime();
    if (this.isLiveStream) {
      const current = this.liveHlsSource;
      const desired = this.activeQualityPreference();
      const target = desired === 'auto' ? Number.MAX_SAFE_INTEGER :
        Number.parseInt(STREAM_QUALITIES.find(option => option.value === desired)?.label || '1080');
      if (current && this.liveAtEdge && target > this.nativeVideoHeight && position >= 1.5) {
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
    if (this.firstPartySource && !bootstrap?.playbackNonce && position - this.requestedStart < 6) {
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
    syncTolerance: number = 0.12, explicitStart?: number): Promise<MpvControlPlayer | undefined> {
    const surface = this.alternateSurfaceActive ? this.nativeSurfaceId : this.alternateSurfaceId;
    if (!surface || !this.qualityStageValid(generation, attempt, current)) {
      return undefined;
    }
    const startedAt = Date.now();
    const playing = current.shouldPlay();
    let start = explicitStart !== undefined ? Math.max(base, explicitStart) :
      Math.max(base, current.currentTime() + (current.isPlaying() ? leadSeconds : 0));
    if (!this.isLiveStream && this.duration > 0) {
      start = Math.min(start, Math.max(base, this.duration - 0.5));
    }
    const candidate = new MpvControlPlayer(source, surface, playing, base, start,
      this.nativeSurfaceWidth, this.nativeSurfaceHeight, undefined, hardware, true);
    this.qualityCandidate = candidate;
    candidate.setCover(this.fullscreen ? this.fullscreenZoom >= 0 : this.shortsFitsWindow());
    candidate.setZoom(this.fullscreen ? Math.max(0, this.fullscreenZoom) : 0);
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
        const now = Date.now();
        const delta = candidate.estimatedTime(now) - current.estimatedTime(now);
        if (candidate.isReady() && (!playing || candidate.isPlaying())) {
          if (!playing || Math.abs(delta) <= syncTolerance) {
            clearInterval(timer);
            candidate.setSpeed(this.rate > 0 ? this.rate : 1);
            hilog.info(0, 'QtubeStartup', 'New rendition decoded before handoff, position delta=%{public}d ms',
              Math.round(delta * 1000));
            resolve(candidate);
          } else if (playing) {
            candidate.setSpeed(delta < -0.5 ? 1.55 : delta < 0 ? 1.2 : delta > 0.35 ? 0.55 : 0.75);
          }
        }
      }, 75);
    });
  }

  private promoteQuality(current: MpvControlPlayer, candidate: MpvControlPlayer, closeOldSource: () => void): boolean {
    if (!candidate.setVolume(0)) {
      return false;
    }
    this.finishQualityTransition?.();
    this.qualityCandidate = undefined;
    this.alternateSurfaceActive = !this.alternateSurfaceActive;
    candidate.setBackgroundPlayback(this.backgroundPlayback);
    current.setBackgroundPlayback(undefined);
    let step = 0;
    const timer = setInterval(() => {
      step++;
      // Both renderers share app audio focus (INTERRUPT_MODE_SHARE). Crossfade smoothly while candidate ramps up.
      if (step <= 4) {
        candidate.setVolume(step * 25);
        current.setVolume(100 - step * 25);
      } else if (step >= 9) {
        this.finishQualityTransition?.();
      }
    }, 75);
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
      if (this.isLiveStream && this.liveAtEdge && offMs > 3000 && this.liveHlsSource && this.liveHlsRelay) {
        this.foregroundRestoreTarget = undefined;
        this.seekLive(this.liveEdge);
        restored = true;
        return;
      }
      let source = '';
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
        lead = 0.8;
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
      if (!source) {
        return;
      }
      const candidate = await this.stageQuality(generation, attempt, current, source, base, hardware, lead, 5500, 0.16,
        explicitStart);
      if (candidate && this.qualityStageValid(generation, attempt, current) &&
        this.promoteQuality(current, candidate, () => {})) {
        restored = true;
        if (this.relay && !this.sabrSource && !this.liveHlsRelay && !this.params?.localPath) {
          this.relayTimelineBase = base;
        }
        this.requestedStart = candidate.currentTime();
        this.requestedAutoplay = candidate.shouldPlay();
        this.usingFragments = this.startSurfacePlayback(generation, manifestArg, isSabr, hardware, candidate);
        if (this.rate > 0 && this.rate !== 1) {
          candidate.setSpeed(this.rate);
        }
        hilog.info(0, 'QtubeStartup', 'Foreground video restored seamlessly in %{public}d ms', Date.now() - startedAt);
        return;
      }
      if (this.qualityStageValid(generation, attempt, current) && current.shouldPlay() !== initialPlaying) {
        retryAfterPlayToggle = true;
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
      } else if (this.isLiveStream && this.liveHlsSource && this.liveHlsRelay) {
        this.seekLive(this.liveAtEdge ? this.liveEdge : this.playbackTime);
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
      if (ready && oldAnchor !== undefined && newAnchor !== undefined && this.liveAtEdge &&
        live.height() > 0 && live.height() !== this.nativeVideoHeight &&
        (!interactive || quality === 'auto' || live.height() === height)) {
        const base = this.liveContinuityBase + newAnchor - oldAnchor;
        candidate = await this.stageQuality(generation, attempt, current, entry, base, false);
        const previousRelay = this.liveHlsRelay;
        if (candidate && this.qualityStageValid(generation, attempt, current) &&
          this.promoteQuality(current, candidate, () => { previousRelay?.close(); })) {
          this.requestedAutoplay = candidate.shouldPlay();
          this.requestedQuality = quality;
          this.liveContinuityBase = base;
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
    if (interactive && this.qualityStageValid(generation, attempt, current)) {
      this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
    }
  }

  private async readSabrBootstrap(source: webview.WebviewController, videoId: string, firstParty: boolean = false): Promise<SabrBootstrap | undefined> {
    const read = 'JSON.stringify(window.qtubeTakeSabrBootstrap?.() || "")';
    const script = firstParty ? '(() => { if (window.videoLinkPlayer?.sourceId !== ' + JSON.stringify(videoId) +
      ') return ""; window.videoLinkPlayer.state(); return ' + read + '; })()' : read;
    const value = await source.runJavaScript(script);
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

  private async refreshQualityBootstrap(generation: number, attempt: number, current: MpvControlPlayer,
    denied: SabrBootstrap, height: number): Promise<SabrBootstrap | undefined> {
    this.qualitySourceMounted = true;
    const source = this.usingAlternateSource ? this.controller : this.qualitySourceController;
    const deadline = Date.now() + 7500;
    let opened = false;
    WebPowerCoordinator.acquire(this.qualityWebOwner);
    try {
      while (Date.now() < deadline && this.qualityStageValid(generation, attempt, current)) {
        if (this.alternateSourceAttached) {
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
      if (this.alternateSourceAttached && source === this.qualitySourceController) {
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
    this.qualitySourceMounted = true;
    const attachmentDeadline = Date.now() + 2000;
    while (!this.alternateSourceAttached && Date.now() < attachmentDeadline &&
      this.qualityStageValid(generation, attempt, current)) {
      await new Promise<void>(resolve => { setTimeout(resolve, 100); });
    }
    if (!this.qualityStageValid(generation, attempt, current)) {
      return;
    }
    if (!this.alternateSourceAttached) {
      if (interactive) {
        this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
      }
      return;
    }
    const nextIsAlternate = !this.usingAlternateSource;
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
          const result = await source.runJavaScript('JSON.stringify((() => { if (window.videoLinkPlayer?.sourceId !== ' +
            JSON.stringify(id) + ' || window.videoLinkPlayer.qualitySourceKey !== ' +
            JSON.stringify(captureKey) + ') return []; window.videoLinkPlayer.state(); return window.qtubeRollingProbe?.next(' +
            this.duration + ') ?? []; })())');
          packet = JSON.parse(result.startsWith('"') ? JSON.parse(result) as string : result) as number[];
        } catch (_) {
          continue;
        }
        const size = Array.isArray(packet) ? Number(packet[0]) : 0;
        if (!size || size > 32 * 1024 * 1024 || !this.qualityStageValid(generation, attempt, current)) {
          continue;
        }
        const bytes = await this.readFragmentBytes('window.qtubeRollingProbe', size, generation, source);
        if (!this.qualityStageValid(generation, attempt, current)) {
          break;
        }
        if (Boolean(packet[2]) && Boolean(packet[8])) {
          relay.setDiscontinuityInit(bytes);
        } else if (Boolean(packet[2])) {
          relay.setInit(bytes, Number(packet[5]) || 0);
        } else {
          await relay.append(bytes, Number(packet[1]), Boolean(packet[3]));
        }
        await source.runJavaScript('window.qtubeRollingProbe?.commit()');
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
        while (this.readingFragments && this.qualityStageValid(generation, attempt, current)) {
          await new Promise<void>(resolve => { setTimeout(resolve, 30); });
        }
        const actualHeight = candidate ? Math.round(candidate.videoHeight() * Math.min(1, candidate.videoAspect() || 1)) : 0;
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
          source.runJavaScript('window.qtubeIdleSource?.()').catch(() => {});
          oldSource.loadUrl('about:blank');
          WebPowerCoordinator.sleepController(oldSource, undefined, true);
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
            const sourceState = await source.runJavaScript(`JSON.stringify((() => {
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
            WebPowerCoordinator.sleepController(source, this.qualityWebOwner, true);
            return;
          }
          source.runJavaScript('window.qtubeIdleSource?.()').catch(() => {});
          hilog.warn(0, 'QtubeTvFormats', 'Top-level watch source could not prepare %{public}d p at %{public}s: %{public}s',
            height, stage, failure);
          if (interactive) {
            this.showPipMessage(tr('片源未能切换到所选画质，已恢复原画质', this.uiLocale));
          }
        }
        WebPowerCoordinator.sleepController(source, this.qualityWebOwner, true);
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
      stage = 'buffer';
      await upgrade.warm(current.currentTime());
      if (interactive && !tracks.hardware && height >= 1440 && this.qualityStageValid(generation, attempt, current)) {
        const previousSource = this.sabrSource;
        const previousRelay = this.relay;
        const currentHeight = Math.round(current.videoHeight() * Math.min(1, current.videoAspect() || 1));
        this.previousQuality = STREAM_QUALITIES.find(option => Number.parseInt(option.label) === currentHeight)?.value ??
          this.requestedQuality;
        this.requestedStart = current.currentTime();
        this.requestedAutoplay = current.shouldPlay();
        this.requestedQuality = quality;
        this.preparingUpgrade = undefined;
        this.sabrSource = upgrade;
        this.sabrManifestUrl = tracks.video;
        this.sabrHardware = tracks.hardware;
        this.relay = undefined;
        this.relayTimelineBase = 0;
        this.nativeVisible = false;
        current.release();
        previousSource?.close();
        previousRelay?.close();
        hilog.info(0, 'QtubeStartup', 'Starting %{public}d p on a single player at %{public}d ms, play=%{public}s',
          height, Math.round(this.requestedStart * 1000), this.requestedAutoplay ? 'yes' : 'no');
        this.usingFragments = this.startSurfacePlayback(generation, tracks.video, true, tracks.hardware);
        if (!this.usingFragments) {
          this.fallBackFromSabr();
        }
        return;
      }
      stage = 'align';
      candidate = await this.stageQuality(generation, attempt, current, tracks.video, 0, tracks.hardware);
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
        this.relay = undefined;
        this.relayTimelineBase = 0;
        this.usingFragments = this.startSurfacePlayback(generation, tracks.video, true, tracks.hardware, candidate);
        hilog.info(0, 'QtubeStartup', 'Switched to %{public}d p at %{public}d ms',
          height, Math.round(this.requestedStart * 1000));
        return;
      }
    } catch (error) {
      failure = (error as Error).message?.replace(/https?:\/\/[^\s)]+/g, '[url]').slice(0, 120) ?? '';
      rejected = error instanceof HttpError && (error.responseCode === 403 || error.responseCode === 410);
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
      if (!this.requestedQuality && !source.meetsDecoderRequirements()) {
        const lower = this.sabrOptions.find(quality => SABR_QUALITY_HEIGHT[quality] < height);
        this.requestedQuality = lower ?? DEFAULT_QUALITY;
        source.close();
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
      if (generation !== this.generation || this.sabrSource !== source) {
        source.close();
        return;
      }
      this.sabrManifestUrl = tracks.video;
      this.sabrHardware = tracks.hardware;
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
    const current = SABR_QUALITY_HEIGHT[this.activeQualityPreference()] || 0;
    if (dropRatio < (current >= 2160 ? 0.40 : 0.55)) {
      return false;
    }
    if (!current) {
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
    if (this.sabrSource && !this.nativeControl && this.previousQuality === undefined) {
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
      await this.playbackSourceController().runJavaScript(script);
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
    if (this.params?.localPath) {
      if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() &&
        this.nativeControl.isVideoOutputEnabled() && !this.localCompleted &&
        this.nativeControl.seek(target)) {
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
      return;
    }
    if (this.nativeControl instanceof MpvControlPlayer && this.nativeControl.isActive() &&
      this.nativeControl.isVideoOutputEnabled() &&
      ((this.sabrSource !== undefined) || (this.relay?.containsTime(target) === true && target >= this.relayTimelineBase)) &&
      this.nativeControl.seek(target)) {
      hilog.info(0x0, TAG, 'Direct native seek to %{public}d ms', Math.round(target * 1000));
      this.sabrSource?.updatePosition(target);
      this.playbackTime = target;
      this.lastNativeProgress = target;
      this.nativeProgressAt = Date.now();
      this.sabrSampleStart = -1;
      this.backgroundPlayback?.reportTimeline(target, this.duration, this.rate);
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
        this.usingFragments = this.startSurfacePlayback(this.generation, resume.url, false, false);
        if (this.usingFragments) {
          this.backgroundPlayback?.reportTimeline(target, this.duration, this.rate);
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
      return;
    }
    this.playbackTime = target;
    this.pendingSeekUntil = Date.now() + 1800;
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
      this.videoControlsVisible = false;
      this.menu = '';
    }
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
    if (this.localCompleted) {
      this.openLocalVideo(0, true);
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
    this.openingNativePip = true;
    const generation = this.generation;
    try {
      const pip = await PiPWindow.create({ context,
        componentController: this.alternateSurfaceActive ? this.alternateSurface : this.nativeSurface,
        contentWidth: Math.max(1, Math.round(720 * this.videoAspect)), contentHeight: 720,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY, defaultWindowSizeType: 1,
        controlGroups: [PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT] });
      if (generation !== this.generation) {
        return;
      }
      pip.setAutoStartEnabled(false);
      this.nativePip = pip;
      this.pipControls = '';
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
          this.systemPip = true;
          this.syncPipControls();
          if (this.fullscreen) {
            this.nativeFullscreen = false;
            this.setFullscreen(false);
          }
        } else if (state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR) {
          pip.off('controlEvent');
          pip.off('stateChange');
          this.nativePip = undefined;
          this.systemPip = false;
        }
        hilog.info(0x0, TAG, 'Native PiP state=%{public}d', state);
      });
      await pip.startPiP();
    } catch (_) {
      if (generation === this.generation) {
        this.nativePip?.off('controlEvent');
        this.nativePip?.off('stateChange');
        this.nativePip = undefined;
        this.systemPip = false;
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
          if (this.nativeControl?.isActive()) {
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
    if (!this.nativePip || !this.systemPip || this.standby || !!video.localPath !== !!this.params?.localPath ||
      !!video.shorts !== !!this.params?.shorts) {
      return false;
    }
    this.saveCheckpoint(true);
    this.stopPlayerPolling();
    if (this.params?.shorts && this.nativeControl) {
      this.onShortProgress(this.params.id, this.nativeControl.currentTime());
    }
    this.videoDownload?.cancel();
    this.closeLiveChat();
    this.closeComments();
    this.stopDetails();
    this.params = video;
    this.origin = video.kids ? 'https://www.youtube-nocookie.com' : EMBED_ORIGIN;
    this.title = video.title;
    this.historyStartedAt = 0;
    this.historyMetadata = '';
    this.checkpointAt = 0;
    this.isLiveStream = false;
    this.liveChat = false;
    this.liveMessages = [];
    this.comments = [];
    this.commentCount = '';
    this.commentNotice = '';
    this.detailsReady = false;
    this.related = [];
    this.channel = '';
    this.channelAvatar = '';
    this.channelPath = '';
    this.artworkUrl = '';
    this.mediaArtwork = undefined;
    this.videoAspectKnown = false;
    this.views = '';
    this.likes = '';
    this.liked = false;
    this.disliked = false;
    this.subscribed = false;
    this.description = '';
    this.descriptionOpen = false;
    this.supportedQualities = [];
    this.sabrOptions = [];
    this.sabrHdrFallback = false;
    this.embeddedPlaybackFallback = false;
    this.firstPartySource = false;
    this.qualitySourceMounted = false;
    this.alternateSourceAttached = false;
    this.requestedQuality = '';
    this.previousQuality = undefined;
    this.backgroundPlayback?.setAsset(video.id, video.title);
    if (video.localPath) {
      this.channel = video.localChannel || '';
    } else {
      this.readCommentPreview(video.id);
    }
    if (!video.localPath && !this.inBackground) {
      if (this.detailsMounted && this.detailsAttached) {
        try {
          this.detailsFetching = true;
          this.wakeDetailsWeb();
          this.detailsController.loadUrl(youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + video.id));
        } catch (_) {
          this.detailsFetching = false;
          this.syncDetailsWebPower();
        }
      } else {
        this.mountDetails();
      }
    }
    this.openInitialVideo(shortPosition);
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
      this.showVideoControls();
      return;
    }
    const wasPlaying = this.isPlaying;
    const generation = this.generation;
    if (this.minimized) {
      if (this.followingMiniDrag || Date.now() - this.miniDragEndedAt < 250) {
        return;
      }
      this.minimized = false;
    } else {
      this.showVideoControls();
    }
    if (this.usingDirectPlayer || !this.playerReady) {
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
    return this.initialVideo.shorts === true && !this.minimized && this.availableWidth > 0 &&
      this.availableHeight > 0 && (this.availableWidth >= this.availableHeight) === (this.videoAspect >= 1);
  }

  private syncShortsWindow(): void {
    this.syncNativeVideoOutput();
    if (!this.shortsWindowActive || this.standby || this.navigation.owner !== this.surfaceAssetId || this.fullscreen) {
      return;
    }
    const immersive = !this.systemPip && this.shortsFitsWindow();
    if (this.shortsImmersive === immersive) {
      return;
    }
    this.shortsImmersive = immersive;
    const context = this.getUIContext().getHostContext();
    if (context) {
      this.navigation.applyWindowMode(context, immersive);
    }
  }

  private setFullscreen(entered: boolean): void {
    if (this.standby || this.navigation.owner !== this.surfaceAssetId) {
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
    const immerseShort = !entered && this.shortsWindowActive && !this.systemPip && this.shortsFitsWindow();
    this.shortsImmersive = immerseShort;
    const orientation = entered ?
      (this.initialVideo.shorts && this.videoAspect < 1 ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE) :
      WindowDisplayAdapter.preferredBrowseOrientation();
    this.navigation.applyWindowMode(context, entered || immerseShort, orientation);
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
    const naturalHeight = this.availableWidth / this.videoAspect;
    if (this.videoAspect < 1) {
      return Math.min(naturalHeight, this.availableHeight * 0.68);
    }
    return this.availableWidth > this.availableHeight ? Math.max(naturalHeight, this.availableHeight) : naturalHeight;
  }

  private watchBodyHeight(): Length {
    if (this.availableHeight <= 0) {
      return '100%';
    }
    const video = this.wideWatchVideoHeight();
    return video === undefined ? this.availableHeight :
      Math.max(this.availableHeight, video + Math.min(350, this.availableHeight * 0.46));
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
    if (this.liveChatOpen && !this.fullscreen) {
      this.closeLiveChat();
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
      this.minimized = false;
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
    this.onClose();
    return true;
  }

  private handleVideoSwipe(offset: number): void {
    if (Math.abs(offset) < 32) {
      return;
    }
    if (offset > 0) {
      this.minimizePlayer();
    } else if (this.minimized) {
      this.minimized = false;
    } else if (!this.fullscreen) {
      this.nativeFullscreen = true;
      this.setFullscreen(true);
    }
  }

  private minimizePlayer(): void {
    this.menu = '';
    if (this.fullscreen) {
      this.handleBack();
    }
    this.minimized = true;
  }

  private switchPlayerControls(official: boolean): void {
    this.menu = '';
    this.officialControls = official;
    if (!official) {
      this.captionsRequested = false;
    }
    this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
  }

  @Builder
  videoHeader() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([SURFACE])
      }.width(36).height(36).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.transportGlass, VIDEO_CONTROL_FALLBACK))
        .accessibilityText(this.fullscreen ? tr('退出全屏', this.uiLocale) : tr('返回', this.uiLocale)).onClick(() => this.handleBack())
      Blank()
      if (this.officialControls && !this.usingDirectPlayer) {
        Button(tr('返回应用控件', this.uiLocale), { type: ButtonType.Capsule })
          .height(34).fontSize(12).fontColor(SURFACE)
          .backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.transportGlass, VIDEO_CONTROL_FALLBACK))
          .onClick(() => this.switchPlayerControls(false))
      } else if (!this.usingDirectPlayer && this.videoControlsVisible) {
        this.playerButtonGroup()
      }
    }.width('100%').height('100%').padding({ left: 20, right: 20 })
  }

  @Builder
  centerPlaybackButton() {
    Row({ space: 63 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.backward_end_fill')).fontSize(22).fontColor([SURFACE])
      }.width(49).height(49).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK))
        .enabled(this.hasPreviousVideo).accessibilityText(tr('上一条', this.uiLocale)).onClick(() => this.onPreviousVideo())
      Button({ type: ButtonType.Circle }) {
        if (this.isPlaying) {
          SymbolGlyph($r('sys.symbol.pause_fill')).fontSize(31).fontColor([SURFACE])
        } else {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(32).fontColor([SURFACE])
        }
      }.width(68).height(68).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK))
        .accessibilityText(this.isPlaying ? tr('暂停播放', this.uiLocale) : tr('继续播放', this.uiLocale)).onClick(() => this.togglePlayback())
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.forward_end_fill')).fontSize(22).fontColor([SURFACE])
      }.width(49).height(49).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK))
        .enabled(this.hasNextVideo())
        .accessibilityText(tr('下一条', this.uiLocale)).onClick(() => this.openNextVideo())
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  miniCloseButton() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([SURFACE])
      }.width(32).height(32).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK))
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
    this.nativeSurfaceWidth = width;
    this.nativeSurfaceHeight = height;
    if (this.nativeControl instanceof MpvControlPlayer) {
      this.nativeControl.resize(width, height);
      this.qualityCandidate?.resize(width, height);
      this.applyVideoFraming();
    }
  }

  private shortCommentLabel(label: string, fallback: string): string {
    const count = label.match(/[0-9]+(?:[.,，][0-9]+)*(?:\s*[万萬亿億KMB])?/i)?.[0] || fallback;
    if (!count) {
      return tr('评论', this.uiLocale);
    }
    return /[万萬亿億KMB]/i.test(count) || Number(count.replace(/[,，]/g, '')) > 99 ? '99+' : count;
  }

  @Builder
  shortOverlay() {
    Row() {
      Column({ space: 6 }) {
        if (this.channel) {
          Row({ space: 7 }) {
            if (this.channelAvatar) {
              Image(this.channelAvatar).width(27).height(27).borderRadius(14).objectFit(ImageFit.Cover)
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
          label: this.downloadMounted ? this.downloadPercent.toString() + '%' : tr('下载', this.uiLocale), spoken: tr('下载', this.uiLocale),
          onPress: () => this.requestVideoDownload() })
      }
    }.width('100%').padding({ left: 18, right: 12 })
      .alignItems(VerticalAlign.Bottom).hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  nativeVideoLayer(alternate: boolean) {
    XComponent({ id: 'qtube-native-video-' + this.surfaceAssetId + (alternate ? '-alternate' : ''),
      type: XComponentType.SURFACE, controller: alternate ? this.alternateSurface : this.nativeSurface })
      .onLoad(() => {
        if (alternate) {
          this.alternateSurfaceId = this.alternateSurface.getXComponentSurfaceId();
        } else {
          this.nativeSurfaceId = this.nativeSurface.getXComponentSurfaceId();
          if (this.params?.localPath) {
            this.openInitialVideo();
          }
        }
      })
      .width('100%').height('100%').renderFit(RenderFit.RESIZE_CONTAIN)
      .onAreaChange((_oldArea: Area, area: Area) => { if (!alternate) { this.updateNativeSurface(area); } })
      .zIndex(this.usesNativePlayback() ? (alternate === this.alternateSurfaceActive ? 1 : 0) : -1)
      .hitTestBehavior(alternate === this.alternateSurfaceActive ? HitTestMode.Default : HitTestMode.None)
      .gesture(TapGesture({ distanceThreshold: (this.initialVideo.shorts || this.minimized) ? 6 : undefined }).onAction(() => {
        if (alternate !== this.alternateSurfaceActive) {
          return;
        }
        if (this.minimized) {
          if (this.followingMiniDrag || Date.now() - this.miniDragEndedAt < 250) {
            return;
          }
          this.minimized = false;
          this.showVideoControls();
        } else if (this.initialVideo.shorts) {
          this.tapVideo();
        } else {
          this.showVideoControls();
        }
      }))
  }

  @Builder
  playback() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (TELEVISION) {
        Button()
          .id(TV_PLAYBACK_SURFACE).width(1).height(1).position({ x: 0, y: 0 })
          .backgroundColor(Color.Transparent).opacity(0.01).focusable(true)
          .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
          .onKeyEvent((event: KeyEvent): boolean => this.handleTvPlaybackKey(event))
      }
      Stack({ alignContent: Alignment.Center }) {
        if (this.initialVideo.shorts && !this.nativeVisible) {
          Image('https://i.ytimg.com/vi/' + (this.params?.id ?? this.initialVideo.id) + '/hqdefault.jpg')
            .width('100%').height('100%').objectFit(this.shortsFitsWindow() ? ImageFit.Cover : ImageFit.Contain)
            .zIndex(2).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
        }
        if (this.firstPartySource || this.qualitySourceMounted) {
          Web({ src: '', controller: this.qualitySourceController })
            .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
            .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None)
            .accessibilityLevel('no-hide-descendants').focusable(false)
            .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(false)
            .enableWebAVSession(false).javaScriptOnDocumentStart(this.fragmentScripts())
            .onControllerAttached(() => {
              this.alternateSourceAttached = true;
              WebPowerCoordinator.markWebReady();
              this.qualitySourceController.setAudioMuted(true);
            })
            .onDisAppear(() => {
              if (this.alternateSourceAttached) {
                WebPowerCoordinator.disposeController(this.qualitySourceController, this.qualityWebOwner);
              } else {
                WebPowerCoordinator.release(this.qualityWebOwner);
              }
              this.alternateSourceAttached = false;
            })
        }
        if (!this.params?.localPath) {
        Web({ src: '', controller: this.controller })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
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
            this.openInitialVideo();
          })
          .onErrorReceive(event => {
            if (event?.request.isMainFrame()) {
              this.playerError = tr('无法连接 YouTube，请检查网络后重试', this.uiLocale);
              this.syncSourceWebPower();
              hilog.warn(0x0, TAG, 'Main-frame load error %{public}d', event.error.getErrorCode());
            }
          })
          .onDisAppear(() => {
            if (this.sourceAttached) {
              WebPowerCoordinator.disposeController(this.controller, this.sourceWebOwner);
            } else {
              WebPowerCoordinator.release(this.sourceWebOwner);
            }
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
          .parallelGesture(TapGesture({ distanceThreshold: (this.initialVideo.shorts || this.minimized) ? 6 : undefined })
            .onAction(() => this.tapVideo()))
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
          (this.embeddingBlocked || this.initialVideo.shorts || this.params?.localPath)) {
          Column({ space: 8 }) {
            Text(this.playerError).fontSize(14).fontColor(SURFACE).textAlign(TextAlign.Center)
            if (this.embeddingBlocked) {
              Button(tr('在 YouTube 打开', this.uiLocale)).onClick(() => this.openOfficialVideo())
            } else {
              Button(tr('重试', this.uiLocale)).onClick(() => this.openLink(this.params?.id || ''))
            }
          }.padding(16).zIndex(3)
        }
        if (this.showsPauseCover()) {
          Image('https://i.ytimg.com/vi/' + (this.params?.id || '') + '/mqdefault.jpg')
            .width('100%').height('100%').objectFit(ImageFit.Contain).accessibilityLevel('no').zIndex(2)
            .onClick(() => this.showVideoControls())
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
            .width(304).height(76).backgroundColor(Color.Transparent).zIndex(2)
        }
      }.width('100%').height('100%')
      if (this.initialVideo.shorts && this.videoControlsVisible && !this.minimized && !this.systemPip && !this.commentsOpen) {
        Column() {
          this.shortOverlay()
        }.width('100%').margin({ bottom: this.videoControlsVisible ? 58 : 24 })
          .zIndex(2).hitTestBehavior(HitTestMode.Transparent)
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
          .title({ builder: this.videoHeader, height: 42 }, { backgroundColor: Color.Transparent })
          .height(42).width('100%').position({ x: 0, y: 25 }).backgroundColor(Color.Transparent)
          .transition(TransitionEffect.OPACITY)
          .onTouch(() => this.showVideoControls())
      }
      if (!this.minimized && !this.officialControls && !this.usingDirectPlayer &&
        this.videoControlsVisible) {
        Row() {
          this.playbackProgress()
        }.height(36).width('94%').constraintSize({ maxWidth: 540 })
          .margin({ bottom: this.fullscreen ? 20 : Math.max(1, this.navigationInset) })
          .transition(TransitionEffect.OPACITY).zIndex(3)
          .onTouch(() => this.showVideoControls())
      }
    }.width('100%').height(this.wideWatchVideoHeight())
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
          .onActionEnd(() => { this.pinchStartZoom = undefined; })
          .onActionCancel(() => { this.pinchStartZoom = undefined; }),
        PanGesture({ direction: PanDirection.All, distance: 4 })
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
        PanGesture({ direction: PanDirection.Vertical, distance: this.initialVideo.shorts ? 6 : 18 })
        .onActionStart(event => {
          if (event && this.pinchStartZoom === undefined && this.initialVideo.shorts && !this.standby && !this.minimized &&
            !this.commentsOpen && !this.menu && !this.dragging) {
            this.followingShortDrag = this.onShortDragStart();
            if (this.followingShortDrag) {
              this.hideShortControls();
              this.onShortDragMove(event.offsetY);
            }
          }
        })
        .onActionUpdate(event => {
          if (event && this.followingShortDrag) {
            this.onShortDragMove(event.offsetY);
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
          } else if (event && this.pinchStartZoom === undefined && !this.dragging && !this.minimized && !this.initialVideo.shorts) {
            this.handleVideoSwipe(event.offsetY);
          }
        })
        .onActionCancel(() => {
          if (this.followingShortDrag) {
            this.followingShortDrag = false;
            this.onShortDragCancel();
          }
        })))
  }

  @Builder
  speedMenu() {
    Column({ space: 5 }) {
      Text(tr('播放速度', this.uiLocale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      ForEach(this.rates, (rate: number) => {
        Button(rate.toString() + '×' + (this.rate === rate ? '  ✓' : ''), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .width('100%').height(36).fontColor(this.rate === rate ? this.accent : INK)
          .onClick(() => {
            this.controlPlayer('window.videoLinkPlayer?.setRate(' + rate.toString() + ')');
            this.menu = '';
          })
      }, (rate: number) => rate.toString())
    }.width(155).padding(12)
  }

  @Builder
  captionsMenu() {
    Column({ space: 8 }) {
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
            this.openLink(this.params?.id || '', this.playbackTime, this.isPlaying);
          })
      } else {
        Text(tr('当前播放器未报告可调字幕。字幕是否可用取决于片源。', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
      }
      Button(tr('在 YouTube 管理字幕', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(36).fontSize(13)
        .fontColor(this.accent).onClick(() => this.openOfficialVideo())
    }.width(234).padding(14)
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
    const currentHeight = Math.round(this.nativeVideoHeight * Math.min(1, native.videoAspect() || 1));
    this.cancelQualityStage();
    hilog.info(0, 'QtubeTvFormats', 'Requested %{public}d p from %{public}d p; stream options=%{public}d',
      height, currentHeight, this.startupBootstrap?.formats.length ?? 0);
    if (height === currentHeight) {
      this.requestedQuality = value;
    } else if (this.isLiveStream && this.liveAtEdge && this.liveHlsSource) {
      this.prepareLiveUpgrade(this.generation, native, value === 'auto' ? Number.MAX_SAFE_INTEGER : height, value, true);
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

  @Builder
  qualityOption(value: string, label: string) {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row() {
        Text(label).fontSize(14).fontColor(INK)
        Blank()
        if (value === this.activeQualityPreference()) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.accent])
        }
      }.width('100%')
    }.height(34).width('100%')
      .accessibilityText(label + (value === this.activeQualityPreference() ? tr('，已选中', this.uiLocale) : ''))
      .onClick(() => this.choosePlaybackQuality(value))
  }

  @Builder
  qualityMenu() {
    Column({ space: 4 }) {
      Text(this.nativeVideoHeight > 0 ? tr('当前画质 · ', this.uiLocale) + this.nativeVideoHeight.toString() + 'p' + (this.nativeHdrOutput ? ' HDR' : '') : tr('画质', this.uiLocale))
        .fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK).margin({ bottom: 4 })
      Scroll() {
        Column({ space: 2 }) {
          this.qualityOption('auto', tr('自动', this.uiLocale))
          ForEach(this.supportedQualities, (option: SettingChoice) => {
            this.qualityOption(option.value, option.label)
          }, (option: SettingChoice) => option.value)
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: 190 }).scrollBar(BarState.Auto)
      if (this.supportedQualities.length === 0) {
        Text(tr('等待片源提供可选清晰度', this.uiLocale)).fontSize(12).fontColor(SECONDARY)
      }
    }.width(185).padding(12)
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
    Button(tr('画质', this.uiLocale), { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13).fontColor(SURFACE)
      .backgroundColor(Color.Transparent).enabled(this.playerReady && (!this.usesNativePlayback() || this.nativeVisible))
      .onClick(() => { this.menu = 'quality'; })
      .bindPopup(this.menu === 'quality', {
        builder: this.qualityMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'quality') { this.menu = ''; this.showVideoControls(); } }
      })
    Button(this.rate.toString() + '×', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13)
      .fontColor(SURFACE).backgroundColor(Color.Transparent)
      .enabled(this.playerReady).accessibilityText(tr('播放速度', this.uiLocale))
      .onClick(() => { this.menu = 'speed'; })
      .bindPopup(this.menu === 'speed', {
        builder: this.speedMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'speed') { this.menu = ''; this.showVideoControls(); } }
      })
    Button('CC', { type: ButtonType.Capsule }).height(40).padding({ left: 9, right: 9 }).fontSize(13).fontColor(SURFACE)
      .backgroundColor(Color.Transparent).enabled(this.playerReady)
      .accessibilityText(tr('字幕', this.uiLocale)).onClick(() => { this.menu = 'cc'; })
      .bindPopup(this.menu === 'cc', {
        builder: this.captionsMenu, placement: Placement.Bottom, enableArrow: false,
        systemMaterial: this.menuGlass,
        onStateChange: event => { if (!event.isVisible && this.menu === 'cc') { this.menu = ''; this.showVideoControls(); } }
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
      .id(TELEVISION ? TV_FULLSCREEN_CONTROL : '')
      .defaultFocus(TELEVISION)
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
    }.height(42).borderRadius(21).backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.transportGlass, VIDEO_CONTROL_FALLBACK))
  }

  @Builder
  playbackProgress() {
    Row({ space: 5 }) {
      if (this.isLiveStream && this.liveDvrAvailable) {
        Button(tr('从头看', this.uiLocale)).fontSize(12).fontColor(SURFACE).height(30)
          .backgroundColor(Color.Transparent).attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK)).onClick(() => this.seekLive(0))
        Text(this.clockLabel(this.dragging ? this.seekPreview : this.playbackTime)).fontSize(11).fontColor(SURFACE)
        Slider({ value: this.dragging ? this.seekPreview : this.playbackTime, min: 0,
          max: Math.max(1, this.liveEdge), step: 1, style: SliderStyle.OutSet })
          .layoutWeight(1).height(36).selectedColor(SURFACE).trackColor('#99505A67')
          .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK_UP)
          .accessibilityText(tr('播放进度', this.uiLocale)).onChange((value, mode) => this.seek(value, mode))
        Button(this.liveAtEdge ? '● ' + tr('直播', this.uiLocale) : tr('回到直播', this.uiLocale))
          .fontSize(12).fontColor(SURFACE).height(30).backgroundColor(Color.Transparent)
          .attributeModifier(new SystemGlassModifier(this.playGlass, VIDEO_CONTROL_FALLBACK)).onClick(() => {
            if (!this.liveAtEdge) {
              this.seekLive(this.liveEdge);
            }
          })
      } else if (this.isLiveStream) {
        Text('●  ' + tr('直播', this.uiLocale)).fontSize(12).fontColor(SURFACE)
      } else {
        Text(this.clockLabel(this.dragging ? this.seekPreview : this.playbackTime)).fontSize(11).fontColor(SURFACE).textShadow({ radius: 3, color: '#80000000', offsetY: 1 }).padding({ left: 3, right: 3 })
        Slider({ value: this.dragging ? this.seekPreview : this.playbackTime, min: 0, max: Math.max(1, this.duration),
          step: 1, style: SliderStyle.OutSet })
          .layoutWeight(1).height(36).selectedColor(SURFACE).trackColor('#99505A67')
          .enabled(this.playerReady && this.duration > 0)
          .sliderInteractionMode(SliderInteraction.SLIDE_AND_CLICK_UP)
          .accessibilityText(tr('播放进度', this.uiLocale)).onChange((value, mode) => this.seek(value, mode))
        Text(this.duration > 0 ? this.clockLabel(this.duration) : '—')
          .fontSize(11).fontColor(SURFACE).textShadow({ radius: 3, color: '#80000000', offsetY: 1 }).padding({ left: 3, right: 3 })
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
    const quality = this.supportedQualities.find(option => option.label === this.nativeVideoHeight.toString() + 'p')
      ?.value ?? '';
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
      if (this.downloadAttached) {
        WebPowerCoordinator.disposeController(this.downloadController, this.downloadWebOwner);
      } else {
        WebPowerCoordinator.release(this.downloadWebOwner);
      }
      if (this.videoDownload === task) {
        this.downloadMounted = false;
        this.videoDownload = undefined;
      }
    }
  }

  @Builder
  actionButton(symbol: Resource, label: string, spoken: string, run: () => void) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 5 }) {
        SymbolGlyph(symbol).fontSize(17).fontColor([$r('sys.color.ohos_id_color_text_primary')])
        if (label) {
          Text(label).fontSize(13).fontColor($r('sys.color.ohos_id_color_text_primary'))
        }
      }.padding({ left: 7, right: 7 })
    }.height(40).backgroundColor(Color.Transparent).accessibilityText(spoken).onClick(run)
  }

  @Builder
  actionGroup() {
    Row({ space: 6 }) {
      if (this.channel) {
        Row() {
          Stack() {
            Row({ space: 6 }) {
              if (this.channelAvatar) {
                Image(this.channelAvatar).width(28).height(28).borderRadius(14).objectFit(ImageFit.Cover)
              } else {
                SymbolGlyph($r('sys.symbol.person')).fontColor([$r('sys.color.ohos_id_color_text_primary')])
                  .fontSize(17)
              }
              Text(this.channel).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.ohos_id_color_text_primary')).flexShrink(1)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.height(42).padding({ left: 7, right: 10 }).borderRadius(21).backgroundColor(PALE)
          }.constraintSize({ maxWidth: '100%' }).height(42).borderRadius(21)
            .border({ width: 1, color: DETAIL_GLASS_BORDER })
            .accessibilityText(tr('打开频道·', this.uiLocale) + this.channel).onClick(() => this.openChannel())
        }.layoutWeight(1)
      } else {
        Blank()
      }
      Stack() {
        Row() {
          this.actionButton(this.liked ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'),
            this.likes ? this.likes : tr('点赞', this.uiLocale), this.liked ? tr('取消点赞', this.uiLocale) : tr('点赞', this.uiLocale), () => this.interact('like'))
          this.actionButton(this.disliked ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'),
            '', this.disliked ? tr('取消点踩', this.uiLocale) : tr('点踩', this.uiLocale), () => this.interact('dislike'))
          this.actionButton($r('sys.symbol.share'), '', tr('分享', this.uiLocale), () => this.shareVideo())
          this.actionButton($r('sys.symbol.arrow_down_to_line'), '', tr('下载', this.uiLocale), () => this.requestVideoDownload())
          this.actionButton($r('sys.symbol.arrowshape_turn_up_right'), '', tr('在 YouTube 打开', this.uiLocale), () => this.openOfficialVideo())
        }.height(42).borderRadius(21).backgroundColor(PALE)
      }.height(42).borderRadius(21).border({ width: 1, color: DETAIL_GLASS_BORDER })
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
      .margin({ top: '15px' })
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
          Button(this.subscribed ? tr('已订阅', this.uiLocale) : tr('订阅', this.uiLocale), { type: ButtonType.Capsule })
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
              Row({ space: 8 }) {
                Text(this.playerError).fontSize(13).fontColor(SECONDARY).layoutWeight(1)
                Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent)
                  .onClick(() => { this.openLink(this.params?.id || ''); })
              }.width('100%')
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
                  Text(this.downloadPercent >= 100 ? tr('正在保存到 Qflick', this.uiLocale) : tr('正在下载 ', this.uiLocale) + this.downloadPercent.toString() + '%')
                    .fontSize(13).fontColor(SECONDARY).layoutWeight(1)
                  Button(tr('取消', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).height(32)
                    .onClick(() => this.videoDownload?.cancel())
                }.width('100%')
              }
              if (this.feedback) {
                Text(this.feedback).fontSize(13).fontColor(SECONDARY)
              }

              this.collapsedCommentPreview()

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
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 17 })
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
    const width = this.availableWidth - 2 * DETAIL_SIDE_INSET;
    return Math.max(this.hasWideWatchLayout() ? 3 : 2, Math.ceil((width + RELATED_CARD_GAP) / (235 + RELATED_CARD_GAP)));
  }

  private relatedCardWidth(): number {
    const columns = this.relatedColumnCount();
    const width = Math.max(320, this.availableWidth) - 2 * DETAIL_SIDE_INSET;
    return (width - (columns - 1) * RELATED_CARD_GAP) / columns;
  }

  @Builder
  commentRow(comment: WebComment, nested: boolean) {
    Row({ space: 10 }) {
      if (comment.avatar) {
        Image(comment.avatar).width(nested ? 24 : 32).height(nested ? 24 : 32)
          .borderRadius(16).objectFit(ImageFit.Cover).accessibilityLevel('no')
      } else {
        Text(comment.author.slice(0, 1)).width(nested ? 24 : 32).height(nested ? 24 : 32)
          .fontSize(12).fontColor(this.accent).textAlign(TextAlign.Center).borderRadius(16).backgroundColor(PALE)
      }
      Column({ space: 5 }) {
        Row({ space: 7 }) {
          Text(comment.author).fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (comment.date) {
            Text(comment.date).fontSize(11).fontColor(SECONDARY).maxLines(1)
          }
        }.width('100%')
        this.messageText(comment.message, comment.runs)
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
    }.width('100%').padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  commentsFooter(count: number, more: boolean, nested: boolean) {
    if (this.commentsBusy) {
      Row({ space: 9 }) {
        if (!this.inBackground) {
          LoadingProgress().width(19).height(19).color(this.accent)
        }
        Text(nested ? tr('正在加载回复', this.uiLocale) : tr('正在加载评论', this.uiLocale)).fontSize(13).fontColor(SECONDARY)
      }.height(38)
    } else if (this.commentsRetry) {
      Button(tr('重试', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontColor(this.accent).height(38)
        .onClick(() => this.loadCommentPage(count + COMMENT_PAGE_SIZE))
    } else if (more) {
      ForEach([count], (loaded: number) => {
        Blank().width('100%').height(18)
          .onVisibleAreaChange([0.25], (visible, ratio) => {
            if (visible && ratio >= 0.25 && nested === Boolean(this.replyParent)) {
              this.loadCommentPage(loaded + COMMENT_PAGE_SIZE);
            }
          }, true)
      }, (loaded: number) => loaded.toString())
    }
  }

  @Builder
  commentsPanel() {
    Column() {
      Row({ space: 10 }) {
        if (this.replyParent) {
          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([INK])
          }.width(38).height(38).accessibilityText(tr('返回评论', this.uiLocale)).onClick(() => this.backToComments())
        }
        Text(this.replyParent ? tr('回复', this.uiLocale) : tr('评论', this.uiLocale)).fontSize(19).fontColor(INK).fontWeight(FontWeight.Bold)
        if (!this.replyParent && this.commentCount && !['评论', '評論'].includes(this.commentCount)) {
          Text(this.commentCount).fontSize(12).fontColor(SECONDARY)
        }
        Blank()
        Button(tr('关闭', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontSize(13).fontColor(this.accent).height(40)
          .accessibilityText(tr('关闭评论', this.uiLocale)).onClick(() => this.closeComments())
      }.width('100%').height(52).padding({ left: 17, right: 12 })
      Divider().color(COMMENT_LINE)
      Stack({ alignContent: Alignment.TopStart }) {
        Scroll(this.commentsScroller) {
          Column({ space: 16 }) {
            if (!this.commentsBusy && !this.commentsRetry && this.comments.length === 0) {
              Text(this.commentNotice || tr('暂无评论', this.uiLocale)).fontSize(14).fontColor(SECONDARY)
            }
            ForEach(this.comments, (comment: WebComment) => {
              this.commentRow(comment, false)
            }, (comment: WebComment) => comment.id + comment.repliesLabel + comment.likes + comment.liked + comment.disliked)
            if (!this.replyParent) {
              this.commentsFooter(this.comments.length, this.commentsHasMore, false)
            }
          }.width('100%').padding(17).alignItems(HorizontalAlign.Start)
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
              this.commentRow(this.replyParent, false)
              Column() {
                ForEach(this.replies, (reply: WebComment, index: number) => {
                  this.replyBranch(reply, index === this.replies.length - 1 && !this.repliesHasMore)
                }, (reply: WebComment, index: number) => reply.id + reply.likes + reply.liked + reply.disliked +
                  (index === this.replies.length - 1 && !this.repliesHasMore))
                this.commentsFooter(this.replies.length, this.repliesHasMore, true)
              }.width('100%').padding({ left: 15 }).alignItems(HorizontalAlign.Start)
            }.width('100%').padding(17).alignItems(HorizontalAlign.Start)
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
      }
    }.width('100%').layoutWeight(1).backgroundColor($r('app.color.page_surface'))
  }

  @Builder
  messageText(plain: string, runs?: MessageRun[], overlay: boolean = false) {
    Text() {
      if (runs && runs.length) {
        ForEach(runs, (run: MessageRun) => {
          if (run.image) {
            ImageSpan(run.image).width(20).height(20).objectFit(ImageFit.Contain).verticalAlign(ImageSpanAlignment.CENTER)
          } else {
            Span(run.text)
          }
        }, (run: MessageRun, index: number) => index + ':' + (run.image || run.text))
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
                }
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Row({ space: 4 }) {
                      Text(message.author).fontColor(overlay ? '#DDFFFFFF' : SECONDARY).fontWeight(FontWeight.Medium).fontSize(12)
                        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: '70%' })
                      ForEach(message.badges, (badge: MessageRun) => {
                        if (badge.image) {
                          Image(badge.image).width(15).height(15).objectFit(ImageFit.Contain).accessibilityText(badge.text)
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
                      .accessibilityText(message.stickerLabel)
                  } else if (message.stickerLabel) {
                    Text(message.stickerLabel).fontSize(14).fontColor(overlay ? SURFACE : INK)
                  }
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }.width('100%').alignItems(VerticalAlign.Top)
            }
          }, (message: LiveChatMessage) => message.id)
        }.width('100%').layoutWeight(1).padding({ left: 16, right: 16, bottom: 12 })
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
          .height(37).onClick(() => this.scrollToLiveEdge())
      }
    }.width('100%').layoutWeight(1).backgroundColor(overlay ? Color.Transparent : $r('app.color.page_surface'))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.downloadMounted) {
        Web({ src: '', controller: this.downloadController })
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
          .onDisAppear(() => {
            if (this.downloadAttached) {
              WebPowerCoordinator.disposeController(this.downloadController, this.downloadWebOwner);
            } else {
              WebPowerCoordinator.release(this.downloadWebOwner);
            }
            this.downloadAttached = false;
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
          .accessibilityLevel('no-hide-descendants')
      }
      if (this.params?.id && !this.params.localPath && !this.standby && this.detailsMounted) {
        Web({ src: youtubeLocalizedUrl(EMBED_ORIGIN + '/watch?v=' + this.params.id), controller: this.detailsController })
          .mediaOptions({ audioExclusive: false, audioSessionType: AudioSessionType.AMBIENT })
          .javaScriptAccess(true).domStorageAccess(true).fileAccess(false).mediaPlayGestureAccess(true)
          .enableWebAVSession(false)
          .javaScriptOnDocumentStart([{ script: NO_MEDIA_PLAY_SCRIPT, scriptRules: NO_MEDIA_PLAY_ORIGINS }])
          .onControllerAttached(() => {
            this.detailsAttached = true;
            WebPowerCoordinator.markWebReady();
            this.detailsController.setAudioMuted(true);
            this.syncDetailsWebPower();
          })
          .onDisAppear(() => {
            if (this.detailsAttached) {
              WebPowerCoordinator.disposeController(this.detailsController, this.detailsWebOwner);
            } else {
              WebPowerCoordinator.release(this.detailsWebOwner);
            }
            this.detailsAttached = false;
          })
          .onPageEnd(event => {
            if (event?.url.startsWith(EMBED_ORIGIN + '/watch?')) {
              this.detailsReady = true;
              this.beginDetails();
            }
          })
          .onErrorReceive(event => {
            if (event?.request.isMainFrame()) {
              this.commentsBusy = false;
              this.detailsFetching = false;
              this.commentNotice = tr('暂时无法从 YouTube 加载评论。', this.uiLocale);
              this.syncDetailsWebPower();
            }
          })
          .width('100%').height('100%').opacity(0).hitTestBehavior(HitTestMode.None).focusable(false)
          .accessibilityLevel('no-hide-descendants')
      }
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
            } else if (this.commentsOpen) {
              this.commentsPanel()
            } else {
              this.videoInfo()
            }
          }
        }.width('100%').height(this.watchBodyHeight())
      }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
        .enableScrollInteraction(!this.fullscreen && !this.minimized && this.hasWideWatchLayout())
        .backgroundColor(this.fullscreen || this.initialVideo.shorts ? BACKGROUND : $r('app.color.page_surface'))
        .onSizeChange((_previous, current) => {
          this.availableHeight = Number(current.height);
          this.availableWidth = Number(current.width);
          this.syncShortsWindow();
        })
      if (this.fullscreen && this.liveChatOpen && !this.minimized && !this.systemPip && this.availableHeight > 142) {
        Column() {
          this.liveChatPanel(true)
        }.width(this.fullscreenChatWidth()).height(this.availableHeight - 142)
          .position({ x: this.availableWidth - this.fullscreenChatWidth() - 14, y: 76 })
          .backgroundColor('#C2151515').borderRadius(16).clip(true).zIndex(5)
      }
      if (this.initialVideo.shorts && !this.minimized && !this.systemPip && this.commentsOpen) {
        Column() {
          this.commentsPanel()
        }.width('100%').height('68%').borderRadius({ topLeft: 24, topRight: 24 })
          .clip(true).backgroundColor($r('app.color.page_surface')).zIndex(5)
      }
    }.width('100%').height('100%')
  }
}
