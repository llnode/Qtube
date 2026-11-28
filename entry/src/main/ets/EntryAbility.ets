import { webview } from '@kit.ArkWeb';
import { UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { updateSystemUiLanguage } from './i18n/UiLanguage';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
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
    AppStorage.setOrCreate('qtubeInBackground', true);
    webview.WebCookieManager.saveCookieAsync().catch(() => {
      hilog.warn(0x0, 'VideoLink', 'ArkWeb session could not be flushed');
    });
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index').catch(() => {
      hilog.error(0x0, 'VideoLink', 'Player page failed to load');
    });
  }
}
