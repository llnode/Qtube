import { webview } from '@kit.ArkWeb';
import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { updateSystemUiLanguage } from './i18n/UiLanguage';
import { BackgroundPlayback } from './player/BackgroundPlayback';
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

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('qtubeInBackground', false);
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
    this.restoreContinuationFromWant(want, launchParam);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.restoreContinuationFromWant(want, launchParam);
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    const videoId = AppStorage.get<string>('qtubeContinueVideoId') ?? '';
    if (videoId.length > 0) {
      wantParam[CONTINUE_KEY_VIDEO_ID] = videoId;
      wantParam[CONTINUE_KEY_TITLE] = AppStorage.get<string>('qtubeContinueTitle') ?? 'YouTube';
      wantParam[CONTINUE_KEY_KIDS] = AppStorage.get<boolean>('qtubeContinueKids') === true;
      wantParam[CONTINUE_KEY_SHORTS] = AppStorage.get<boolean>('qtubeContinueShorts') === true;
      wantParam[CONTINUE_KEY_POSITION] = Math.max(0, Math.floor(AppStorage.get<number>('qtubeContinuePosition') ?? 0));
    }
    return AbilityConstant.OnContinueResult.AGREE;
  }

  onForeground(): void {
    AppStorage.setOrCreate('qtubeInBackground', false);
    updateSystemUiLanguage(this.context);
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  onBackground(): void {
    if (AppStorage.get<boolean>('qtubePlaybackActive') === true) {
      BackgroundPlayback.ensureContinuousTaskOnBackground(this.context);
    } else {
      BackgroundPlayback.stopContinuousTaskIfIdle(this.context);
    }
    AppStorage.setOrCreate('qtubeInBackground', true);
    WebPowerCoordinator.flushIfIdle();
    webview.WebCookieManager.saveCookieAsync().catch(() => {
      hilog.warn(0x0, 'VideoLink', 'ArkWeb session could not be flushed');
    });
  }

  onWindowStageDestroy(): void {
    WindowDisplayAdapter.detach();
  }

  onDestroy(): void {
    WindowDisplayAdapter.detach();
    BackgroundPlayback.stopContinuousTaskIfIdle(this.context);
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.loadMainPage(stage);
  }

  onWindowStageRestore(stage: window.WindowStage): void {
    this.loadMainPage(stage);
  }

  private restoreContinuationFromWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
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
    if (launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION) {
      try {
        this.context.restoreWindowStage(new LocalStorage());
      } catch (_) {
        hilog.warn(0x0, 'VideoLink', 'restoreWindowStage unavailable');
      }
    }
  }

  private async loadMainPage(stage: window.WindowStage): Promise<void> {
    try {
      await stage.loadContent('pages/Index');
    } catch (_) {
      hilog.error(0x0, 'VideoLink', 'Player page failed to load');
    }
    try {
      const main = await stage.getMainWindow();
      await WindowDisplayAdapter.attach(main);
    } catch (_) {
      hilog.warn(0x0, 'VideoLink', 'Could not attach window display adapter');
    }
  }
}
