// @qseries/qmediakit — Global Decoder & Surface Pool Coordinator.
// Enforces a strict hardware OHCodec / Vulkan / AVPlayer surface budget across feed, fullscreen,
// story, and Picture-in-Picture owners with configurable foreground-idle and background reclamation.

import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0xD010;
const TAG = 'QMediaPool';

export interface QFeedPoolDelegate {
  releaseStandbySlots: () => void;
  enterLightweightPause: () => void;
  releaseAllSlots: () => void;
  isSystemPipActive: () => boolean;
}

export interface QPlayerPoolConfig {
  /** Idle delay after leaving the primary feed tab before releasing its active decoder (default 30s). */
  feedIdleReleaseMs?: number;
  /** Delay after app backgrounding (when bg audio is inactive) before releasing active decoder (default 10s). */
  backgroundIdleReleaseMs?: number;
}

export class QPlayerPoolCoordinator {
  private static feedDelegate: QFeedPoolDelegate | null = null;
  private static unmountFeedHostCb: (() => void) | null = null;
  private static idleTimer: number = -1;
  private static activeOwner: string = '';
  private static appInBackground: boolean = false;
  private static feedIdleReleaseMs: number = 30 * 1000;
  private static backgroundIdleReleaseMs: number = 10 * 1000;

  static configure(config: QPlayerPoolConfig): void {
    if (config.feedIdleReleaseMs !== undefined && config.feedIdleReleaseMs >= 0) {
      QPlayerPoolCoordinator.feedIdleReleaseMs = config.feedIdleReleaseMs;
    }
    if (config.backgroundIdleReleaseMs !== undefined && config.backgroundIdleReleaseMs >= 0) {
      QPlayerPoolCoordinator.backgroundIdleReleaseMs = config.backgroundIdleReleaseMs;
    }
  }

  static registerFeed(delegate: QFeedPoolDelegate): void {
    QPlayerPoolCoordinator.feedDelegate = delegate;
  }

  static unregisterFeed(delegate: QFeedPoolDelegate): void {
    if (QPlayerPoolCoordinator.feedDelegate === delegate) {
      QPlayerPoolCoordinator.feedDelegate = null;
    }
    QPlayerPoolCoordinator.cancelIdleTimer();
  }

  static registerUnmountFeedHost(cb: (() => void) | null): void {
    QPlayerPoolCoordinator.unmountFeedHostCb = cb;
  }

  static cancelIdleTimer(): void {
    if (QPlayerPoolCoordinator.idleTimer >= 0) {
      clearTimeout(QPlayerPoolCoordinator.idleTimer);
      QPlayerPoolCoordinator.idleTimer = -1;
    }
  }

  private static notifyUnmountFeedHost(): void {
    const cb = QPlayerPoolCoordinator.unmountFeedHostCb;
    if (!cb) return;
    try {
      cb();
    } catch (_) {}
  }

  static onFeedActivated(): void {
    QPlayerPoolCoordinator.activeOwner = 'feed';
    QPlayerPoolCoordinator.cancelIdleTimer();
  }

  static onFeedDeactivated(): void {
    if (QPlayerPoolCoordinator.activeOwner === 'feed') {
      QPlayerPoolCoordinator.activeOwner = '';
    }
    const del = QPlayerPoolCoordinator.feedDelegate;
    if (!del || del.isSystemPipActive()) {
      return;
    }
    del.releaseStandbySlots();
    del.enterLightweightPause();
    QPlayerPoolCoordinator.cancelIdleTimer();
    QPlayerPoolCoordinator.idleTimer = setTimeout(() => {
      QPlayerPoolCoordinator.idleTimer = -1;
      const latest = QPlayerPoolCoordinator.feedDelegate;
      if (latest && !latest.isSystemPipActive() && QPlayerPoolCoordinator.activeOwner !== 'feed') {
        hilog.info(DOMAIN, TAG, 'Releasing idle feed active decoder & surfaces');
        latest.releaseAllSlots();
        QPlayerPoolCoordinator.notifyUnmountFeedHost();
      }
    }, QPlayerPoolCoordinator.feedIdleReleaseMs);
  }

  static onAppBackgrounded(bgAudioActive: boolean): void {
    QPlayerPoolCoordinator.appInBackground = true;
    const del = QPlayerPoolCoordinator.feedDelegate;
    if (!del || del.isSystemPipActive()) {
      return;
    }
    del.releaseStandbySlots();
    if (bgAudioActive) {
      QPlayerPoolCoordinator.cancelIdleTimer();
      return;
    }
    QPlayerPoolCoordinator.cancelIdleTimer();
    if (QPlayerPoolCoordinator.activeOwner !== 'feed') {
      hilog.info(DOMAIN, TAG, 'App backgrounded off-feed: releasing all feed slots immediately');
      del.releaseAllSlots();
      QPlayerPoolCoordinator.notifyUnmountFeedHost();
      return;
    }
    del.enterLightweightPause();
    QPlayerPoolCoordinator.idleTimer = setTimeout(() => {
      QPlayerPoolCoordinator.idleTimer = -1;
      const latest = QPlayerPoolCoordinator.feedDelegate;
      if (latest && QPlayerPoolCoordinator.appInBackground && !latest.isSystemPipActive()) {
        hilog.info(DOMAIN, TAG, 'Releasing backgrounded feed decoder & surfaces');
        latest.releaseAllSlots();
        QPlayerPoolCoordinator.notifyUnmountFeedHost();
      }
    }, QPlayerPoolCoordinator.backgroundIdleReleaseMs);
  }

  static onAppForegrounded(): void {
    QPlayerPoolCoordinator.appInBackground = false;
    if (QPlayerPoolCoordinator.activeOwner === 'feed') {
      QPlayerPoolCoordinator.cancelIdleTimer();
    }
  }

  static onForegroundOwnerActivated(owner: string): void {
    QPlayerPoolCoordinator.activeOwner = owner;
    const del = QPlayerPoolCoordinator.feedDelegate;
    if (del && !del.isSystemPipActive()) {
      del.releaseStandbySlots();
      del.enterLightweightPause();
    }
  }

  static onForegroundOwnerReleased(owner: string): void {
    if (QPlayerPoolCoordinator.activeOwner === owner) {
      QPlayerPoolCoordinator.activeOwner = '';
    }
  }
}
