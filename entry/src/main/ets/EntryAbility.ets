import { webview } from '@kit.ArkWeb';
import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want, wantConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { QmartBugSdk } from '@qmart/bug-sdk';
import { AUTOPLAY_NEXT_KEY, DEFAULT_GLASS_INTENSITY, GLASS_INTENSITY_KEY } from './player/PlaybackPreferences';
import { initializeUiLanguage, resolveSystemUiLocale, updateSystemUiLanguage } from './i18n/UiLanguage';
import { OnboardingPreferences } from './legal/OnboardingPreferences';
import {
  AUDIO_DELAY_MS_KEY,
  AUDIO_EFFECTIVE_DELAY_MS_KEY,
  AUDIO_OUTPUT_ROUTE_KEY,
  AudioSyncManager,
  BLUETOOTH_AUTO_SYNC_KEY
} from './player/AudioSyncManager';
import { BackgroundPlayback } from './player/BackgroundPlayback';
import {
  BRIDGE_MAX_HEIGHT_KEY,
  BRIDGE_PROXY_MEDIA_KEY,
  BRIDGE_REMOTE_API_VERSION_KEY,
  BridgePreferences,
  isBridgeActiveNow
} from './player/BridgePreferences';
import { QID_SIGNED_IN_KEY, QtubeQidService } from './qid/QtubeQidService';
import {
  CONTINUE_KEY_KIDS,
  CONTINUE_KEY_POSITION,
  CONTINUE_KEY_SHORTS,
  CONTINUE_KEY_TITLE,
  CONTINUE_KEY_VIDEO_ID,
  parseContinuePayload
} from './player/DisplayLayoutPolicy';
import { WebPowerCoordinator } from './player/WebPowerCoordinator';
import { WindowDisplayAdapter } from './player/WindowDisplayAdapter';

const PC_WINDOW_DECOR_HEIGHT = 56;

function isPcDevice(): boolean {
  const deviceType = (deviceInfo.deviceType || '').toLowerCase();
  return deviceType === '2in1' || deviceType === 'pc';
}

export default class EntryAbility extends UIAbility {
  private windowStageLoaded: boolean = false;
  private inConfigUpdate: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('qtubeInBackground', false);
    AppStorage.setOrCreate('qtubeWatchFullscreen', false);
    AppStorage.setOrCreate('qtubeContinueVideoId', '');
    AppStorage.setOrCreate('qtubeContinuePosition', 0);
    AppStorage.setOrCreate(AUTOPLAY_NEXT_KEY, true);
    AppStorage.setOrCreate(GLASS_INTENSITY_KEY, DEFAULT_GLASS_INTENSITY);
    this.syncResolvedDark();
    AudioSyncManager.init();
    BridgePreferences.load(this.context).catch(() => {});
    QtubeQidService.init(this.context).catch(() => {});
    QmartBugSdk.init(this.context, {
      endpoint: 'https://mart.qabc.net',
      ingestKey: 'qmb_live_WojYb_d_VW8yHO1Vfk43_eRso1_Rm9Je',
      authTokenProvider: () => QtubeQidService.getBearerToken(),
      localeProvider: () => AppStorage.get<string>('qtubeUiLocale') || resolveSystemUiLocale(),
      diagnosticProvider: () => ({
        'app': 'Qtube',
        'locale': AppStorage.get<string>('qtubeUiLocale') || resolveSystemUiLocale(),
        'colorMode': AppStorage.get<string>('qtubeColorMode') ?? 'system',
        'darkMode': AppStorage.get<boolean>('qtubeResolvedDark') === true,
        'qCloudEnabled': isBridgeActiveNow(),
        'qCloudProxyMedia': AppStorage.get<boolean>(BRIDGE_PROXY_MEDIA_KEY) !== false,
        'qCloudMaxHeight': AppStorage.get<number>(BRIDGE_MAX_HEIGHT_KEY) ?? 1080,
        'qCloudRemoteVersion': AppStorage.get<string>(BRIDGE_REMOTE_API_VERSION_KEY) ?? '',
        'playerMode': isBridgeActiveNow() ? 'qCloud-native' : (AppStorage.get<string>('qtubeMseSource') || 'local-native'),
        'hardwareDecode': AppStorage.get<boolean>('qtubeHardwareDecode') === true,
        'audioRoute': AppStorage.get<string>(AUDIO_OUTPUT_ROUTE_KEY) ?? 'speaker',
        'bluetoothAutoSync': AppStorage.get<boolean>(BLUETOOTH_AUTO_SYNC_KEY) !== false,
        'audioDelayMs': AppStorage.get<number>(AUDIO_DELAY_MS_KEY) ?? 0,
        'effectiveAudioDelayMs': AppStorage.get<number>(AUDIO_EFFECTIVE_DELAY_MS_KEY) ?? 0,
        'playbackQuality': AppStorage.get<string>('qtubePlaybackQuality') ?? '',
        'qidSignedIn': AppStorage.get<boolean>(QID_SIGNED_IN_KEY) === true,
        'bigScreenLandscape': AppStorage.get<boolean>('qtubeBigScreenLandscape') === true,
        'autoplayNext': AppStorage.get<boolean>(AUTOPLAY_NEXT_KEY) !== false,
        'glassIntensity': AppStorage.get<string>(GLASS_INTENSITY_KEY) ?? DEFAULT_GLASS_INTENSITY
      })
    });
    QmartBugSdk.addBreadcrumb('app', 'EntryAbility created');
    this.context.setMissionContinueState(AbilityConstant.ContinueState.INACTIVE).catch(() => {});
    this.sweepStaleRelayDirs();
    const shaderCacheDir = this.context.cacheDir + '/mpv-shaders';
    try {
      if (!fs.accessSync(shaderCacheDir)) {
        fs.mkdirSync(shaderCacheDir);
      }
      AppStorage.setOrCreate('qtubeShaderCacheDir', shaderCacheDir);
    } catch (_) {
      AppStorage.setOrCreate('qtubeShaderCacheDir', '');
    }
    const source = want.parameters?.qtubeMseSource;
    const explicitProbe = this.context.applicationInfo.debug &&
      (source === 'youtube' || source === 'fixture' || source === 'rolling' || source === 'audio');
    const mseProbe = explicitProbe ? source : 'rolling';
    AppStorage.setOrCreate('qtubeDeferredRelay', explicitProbe && source === 'audio');
    AppStorage.setOrCreate('qtubeMseSource', mseProbe);
    const video = want.parameters?.qtubeMseVideo;
    AppStorage.setOrCreate('qtubeMseVideo',
      (mseProbe === 'rolling' || mseProbe === 'audio') && typeof video === 'string' && /^[A-Za-z0-9_-]{11}$/.test(video) ? video : '');
    AppStorage.setOrCreate('qtubeNativeProbe',
      mseProbe !== '');
    AppStorage.setOrCreate('videoLinkFixture',
      this.context.applicationInfo.debug && want.parameters?.videoLinkFixture === true);
    AppStorage.setOrCreate('videoLinkCacheOnly',
      this.context.applicationInfo.debug && want.parameters?.videoLinkCacheOnly === true);
    if (this.context.applicationInfo.debug && want.parameters?.videoLinkInspect === true) {
      webview.WebviewController.setWebDebuggingAccess(true);
    }
    this.restoreContinuationFromWant(want, launchParam, false);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.restoreContinuationFromWant(want, launchParam, true);
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  private sweepStaleRelayDirs(): void {
    const cacheDir = this.context.cacheDir;
    fs.listFile(cacheDir).then((entries: string[]) => {
      for (const name of entries) {
        if (name.startsWith('qtube-stream-')) {
          fs.rmdir(cacheDir + '/' + name).catch(() => {});
        }
      }
    }).catch(() => {});
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    // Qtube is a single-page ArkUI app; disable automatic router page-stack restoration so onWindowStageRestore
    // does not double-load pages/Index and drop qtubePendingContinue.
    wantParam[wantConstant.Params.SUPPORT_CONTINUE_PAGE_STACK_KEY] = false;
    const videoId = AppStorage.get<string>('qtubeContinueVideoId') ?? '';
    if (videoId.length === 0) {
      return AbilityConstant.OnContinueResult.REJECT;
    }
    const livePos = WindowDisplayAdapter.readLiveContinuePosition();
    const pos = livePos !== undefined ? livePos : (AppStorage.get<number>('qtubeContinuePosition') ?? 0);
    wantParam[CONTINUE_KEY_VIDEO_ID] = videoId;
    wantParam[CONTINUE_KEY_TITLE] = AppStorage.get<string>('qtubeContinueTitle') ?? 'YouTube';
    wantParam[CONTINUE_KEY_KIDS] = AppStorage.get<boolean>('qtubeContinueKids') === true;
    wantParam[CONTINUE_KEY_SHORTS] = AppStorage.get<boolean>('qtubeContinueShorts') === true;
    wantParam[CONTINUE_KEY_POSITION] = Math.max(0, Math.floor(Number.isFinite(pos) ? pos : 0));
    return AbilityConstant.OnContinueResult.AGREE;
  }

  private syncResolvedDark(colorMode?: ConfigurationConstant.ColorMode): void {
    const mode = colorMode !== undefined ? colorMode : this.context.config.colorMode;
    AppStorage.setOrCreate('qtubeResolvedDark', mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    if (this.inConfigUpdate) {
      return;
    }
    this.inConfigUpdate = true;
    try {
      this.syncResolvedDark(newConfig.colorMode);
      updateSystemUiLanguage(this.context);
    } finally {
      this.inConfigUpdate = false;
    }
  }

  onForeground(): void {
    AppStorage.setOrCreate('qtubeInBackground', false);
    this.syncResolvedDark();
    updateSystemUiLanguage(this.context);
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  onBackground(): void {
    const activePlayback = BackgroundPlayback.isActuallyPlaying() || BackgroundPlayback.isFocusHeld() ||
      BackgroundPlayback.isHandoffPreserved() ||
      AppStorage.get<boolean>('qtubePlaybackActive') === true;
    if (activePlayback) {
      BackgroundPlayback.ensureContinuousTaskOnBackground(this.context);
    } else {
      BackgroundPlayback.stopContinuousTaskIfIdle(this.context);
    }
    AppStorage.setOrCreate('qtubeInBackground', true);
    // Defer idle flush by one tick so @Watch('backgroundChanged') handlers on Index/Watch can release
    // their foreground WebPower owners first.
    setTimeout(() => {
      if (AppStorage.get<boolean>('qtubeInBackground') === true) {
        WebPowerCoordinator.flushIfIdle();
      }
    }, 50);
    webview.WebCookieManager.saveCookieAsync().catch(() => {
      hilog.warn(0x0, 'VideoLink', 'ArkWeb session could not be flushed');
    });
  }

  onWindowStageDestroy(): void {
    this.windowStageLoaded = false;
    AppStorage.setOrCreate('qtubeWatchFullscreen', false);
    AppStorage.setOrCreate('qtubeContinueVideoId', '');
    AppStorage.setOrCreate('qtubeContinuePosition', 0);
    this.context.setMissionContinueState(AbilityConstant.ContinueState.INACTIVE).catch(() => {});
    WindowDisplayAdapter.detach();
  }

  onDestroy(): void {
    this.windowStageLoaded = false;
    AppStorage.setOrCreate('qtubeWatchFullscreen', false);
    AppStorage.setOrCreate('qtubeContinueVideoId', '');
    AppStorage.setOrCreate('qtubeContinuePosition', 0);
    WindowDisplayAdapter.detach();
    BackgroundPlayback.shutdown(this.context);
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.loadMainPage(stage);
  }

  onWindowStageRestore(stage: window.WindowStage): void {
    this.loadMainPage(stage);
  }

  private restoreContinuationFromWant(want: Want, launchParam: AbilityConstant.LaunchParam, _warmStart: boolean): void {
    if (launchParam.launchReason !== AbilityConstant.LaunchReason.CONTINUATION &&
      !want.parameters?.[CONTINUE_KEY_VIDEO_ID]) {
      return;
    }
    const payload = parseContinuePayload(want.parameters as Record<string, Object> | undefined);
    if (payload) {
      AppStorage.setOrCreate('qtubePendingContinue', JSON.stringify(payload));
      const seq = (AppStorage.get<number>('qtubePendingContinueSeq') ?? 0) + 1;
      AppStorage.setOrCreate('qtubePendingContinueSeq', seq);
    }
    // Invoke restoreWindowStage whenever windowStage is not yet loaded during continuation
    // (covers both cold onCreate and background-kept ability resumed via onNewWant after stage destroy).
    if (!this.windowStageLoaded && launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION) {
      try {
        this.context.restoreWindowStage(new LocalStorage());
      } catch (_) {
        hilog.warn(0x0, 'VideoLink', 'restoreWindowStage unavailable');
      }
    }
  }

  private applyPcWindowDecor(mainWindow: window.Window | undefined): void {
    if (!mainWindow || !isPcDevice()) {
      return;
    }
    try {
      mainWindow.setWindowDecorVisible(false);
      mainWindow.setWindowDecorHeight(PC_WINDOW_DECOR_HEIGHT);
    } catch (_) {
      hilog.warn(0x0, 'VideoLink', 'PC window decor fusion unavailable');
    }
  }

  private syncStatusBarInset(mainWindow: window.Window | undefined): void {
    if (isPcDevice()) {
      AppStorage.setOrCreate('statusBarInset', 0);
      return;
    }
    if (!mainWindow) {
      return;
    }
    try {
      const topHeight = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
      AppStorage.setOrCreate('statusBarInset', topHeight);
    } catch (_) {
      AppStorage.setOrCreate('statusBarInset', 0);
    }
  }

  private async loadMainPage(stage: window.WindowStage): Promise<void> {
    let main: window.Window | undefined = undefined;
    try {
      main = await stage.getMainWindow();
      this.applyPcWindowDecor(main);
      this.syncStatusBarInset(main);
    } catch (_) {
      hilog.warn(0x0, 'VideoLink', 'Could not fetch main window before loadContent');
    }
    if (!this.windowStageLoaded) {
      this.windowStageLoaded = true;
      try {
        await BridgePreferences.load(this.context).catch(() => {});
        await QtubeQidService.init(this.context).catch(() => {});
        await OnboardingPreferences.load(this.context).catch(() => {});
        await initializeUiLanguage(this.context).catch(() => {});
        await stage.loadContent('pages/Index');
        if (!main) {
          main = await stage.getMainWindow();
        }
        this.applyPcWindowDecor(main);
        this.syncStatusBarInset(main);
      } catch (_) {
        this.windowStageLoaded = false;
        hilog.error(0x0, 'VideoLink', 'Player page failed to load');
      }
    }
    try {
      if (!main) {
        main = await stage.getMainWindow();
      }
      this.applyPcWindowDecor(main);
      this.syncStatusBarInset(main);
      await WindowDisplayAdapter.attach(main);
    } catch (_) {
      hilog.warn(0x0, 'VideoLink', 'Could not attach window display adapter');
    }
  }
}
