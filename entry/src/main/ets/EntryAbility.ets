import { webview } from '@kit.ArkWeb';
import { UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { updateSystemUiLanguage } from './i18n/UiLanguage';
import { BackgroundPlayback } from './player/BackgroundPlayback';
import { WebPowerCoordinator } from './player/WebPowerCoordinator';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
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
  }

  onForeground(): void {
    AppStorage.setOrCreate('qtubeInBackground', false);
    updateSystemUiLanguage(this.context);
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

  onDestroy(): void {
    BackgroundPlayback.stopContinuousTaskIfIdle(this.context);
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.loadMainPage(stage);
  }

  private async loadMainPage(stage: window.WindowStage): Promise<void> {
    if (deviceInfo.deviceType !== 'tv') {
      try {
        const main = await stage.getMainWindow();
        await main.setPreferredOrientation(window.Orientation.AUTO_ROTATION_RESTRICTED);
      } catch (_) {
        hilog.warn(0x0, 'VideoLink', 'Could not enable rotation for the main window');
      }
    }
    try {
      await stage.loadContent('pages/Index');
    } catch (_) {
      hilog.error(0x0, 'VideoLink', 'Player page failed to load');
    }
  }
}
