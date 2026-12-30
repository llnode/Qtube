import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import type {
  QBackgroundPlaybackConfig,
  QBackgroundPlaybackHandlers
} from '@qseries/qmediakit';
import { QBackgroundPlayback } from '@qseries/qmediakit';

export class BackgroundPlayback {
  private static configured: boolean = false;
  private readonly delegate: QBackgroundPlayback;

  private static ensureConfigured(): void {
    if (BackgroundPlayback.configured) {
      return;
    }
    BackgroundPlayback.configured = true;
    const config: QBackgroundPlaybackConfig = {
      appName: 'Qtube',
      sessionTag: 'Qtube',
      sessionType: 'video',
      playbackActiveStorageKey: 'qtubePlaybackActive',
      sessionPinStorageKey: '__qtube_avsession_pin',
      logTag: 'QtubeRelay',
      holdCpuWakeLock: true
    };
    QBackgroundPlayback.configure(config);
  }

  constructor(
    context: common.UIAbilityContext,
    assetId: string,
    control: (playing: boolean) => void,
    seekTo?: (seconds: number) => void,
    nextHandler?: () => void,
    previousHandler?: () => void
  ) {
    BackgroundPlayback.ensureConfigured();
    const handlers: QBackgroundPlaybackHandlers = {
      control: control,
      seekTo: seekTo,
      nextHandler: nextHandler,
      previousHandler: previousHandler
    };
    this.delegate = new QBackgroundPlayback(context, assetId, handlers);
  }

  static isAudioSessionReady(): boolean {
    BackgroundPlayback.ensureConfigured();
    return QBackgroundPlayback.isAudioSessionReady();
  }

  static isActuallyPlaying(): boolean {
    BackgroundPlayback.ensureConfigured();
    return QBackgroundPlayback.isActuallyPlaying();
  }

  static isFocusHeld(): boolean {
    BackgroundPlayback.ensureConfigured();
    return QBackgroundPlayback.isFocusHeld();
  }

  static isHandoffPreserved(): boolean {
    BackgroundPlayback.ensureConfigured();
    return QBackgroundPlayback.isHandoffPreserved();
  }

  static releaseArtworkDeferred(artwork?: image.PixelMap | string): void {
    BackgroundPlayback.ensureConfigured();
    QBackgroundPlayback.releaseArtworkDeferred(artwork);
  }

  static shutdown(context: common.UIAbilityContext): void {
    BackgroundPlayback.ensureConfigured();
    QBackgroundPlayback.shutdown(context);
  }

  static ensureContinuousTaskOnBackground(context: common.UIAbilityContext): void {
    BackgroundPlayback.ensureConfigured();
    QBackgroundPlayback.ensureContinuousTaskOnBackground(context);
  }

  static stopContinuousTaskIfIdle(context: common.UIAbilityContext): void {
    BackgroundPlayback.ensureConfigured();
    QBackgroundPlayback.stopContinuousTaskIfIdle(context);
  }

  claimHandoff(): void {
    this.delegate.claimHandoff();
  }

  prepareAudioFocus(): Promise<void> {
    return this.delegate.prepareAudioFocus();
  }

  pauseForFocus(): Promise<void> {
    return this.delegate.pauseForFocus();
  }

  setAsset(assetId: string, title: string = ''): void {
    this.delegate.setAsset(assetId, title);
  }

  setPresentation(title: string, artist: string, artwork?: image.PixelMap | string): void {
    this.delegate.setPresentation(title, artist, artwork);
  }

  reportTimeline(seconds: number, duration: number = 0, speed: number = 1, isLive: boolean = false): void {
    this.delegate.reportTimeline(seconds, duration, speed, isLive);
  }

  reportEnd(): void {
    this.delegate.reportEnd();
  }

  update(playing: boolean, title: string, preserveAudioSession: boolean = false): Promise<void> {
    return this.delegate.update(playing, title, preserveAudioSession);
  }

  confirmPlayback(): void {
    this.delegate.confirmPlayback();
  }

  close(): void {
    this.delegate.close();
  }
}
