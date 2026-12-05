import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'QtubePower';
const IDLE_TIMER_PAUSE_DELAY_MS = 400;

/**
 * Document-start script for hidden scraping WebViews (home feed, Shorts list/feed,
 * NativeBrowsePage, Watch details) so YouTube inline previews, channel trailers,
 * and hidden watch/Shorts players never spin up video/audio decoders at opacity 0.
 */
export const NO_MEDIA_PLAY_SCRIPT: string = `(() => {
  try {
    const proto = HTMLMediaElement.prototype;
    proto.play = function() {
      try { this.pause(); } catch (_) {}
      return Promise.resolve();
    };
    try {
      Object.defineProperty(proto, 'autoplay', {
        get() { return false; },
        set() {},
        configurable: true
      });
    } catch (_) {}
    try {
      Object.defineProperty(proto, 'preload', {
        get() { return 'none'; },
        set() {},
        configurable: true
      });
    } catch (_) {}
    addEventListener('play', event => {
      const target = event?.target;
      if (target && typeof target.pause === 'function') {
        try { target.pause(); } catch (_) {}
      }
    }, true);
  } catch (_) {}
})();`;

export const NO_MEDIA_PLAY_ORIGINS: string[] = [
  'https://www.youtube.com',
  'https://m.youtube.com',
  'https://www.youtube-nocookie.com'
];

/**
 * Reference-counted ArkWeb power coordinator (modeled on Qmart's owner-set lifecycle).
 *
 * HarmonyOS `WebviewController.onInactive()` pauses compositor/animations/rendering on a
 * single Web component, while `WebviewController.pauseAllTimers()` pauses Blink/V8 JS timers
 * globally. By leasing owners only during active scrapes or active Web/MSE media playback,
 * idle foreground browsing, paused playback, local/SABR/Live-HLS playback, and non-playing
 * background standby all drop ArkWeb JS timer wakeups to zero without interrupting active
 * background MSE/Web playback.
 */
export class WebPowerCoordinator {
  private static owners: Set<string> = new Set();
  private static webReady: boolean = false;
  private static timersPaused: boolean = false;
  private static pauseTimer: number = -1;

  static markWebReady(): void {
    WebPowerCoordinator.webReady = true;
    if (WebPowerCoordinator.owners.size === 0 && !WebPowerCoordinator.timersPaused) {
      WebPowerCoordinator.schedulePause(IDLE_TIMER_PAUSE_DELAY_MS);
    }
  }

  static acquire(owner: string): void {
    if (!owner) {
      return;
    }
    WebPowerCoordinator.owners.add(owner);
    WebPowerCoordinator.clearPauseTimer();
    if (WebPowerCoordinator.timersPaused) {
      try {
        webview.WebviewController.resumeAllTimers();
        WebPowerCoordinator.timersPaused = false;
        hilog.info(0x0, TAG, 'ArkWeb timers resumed by %{public}s', owner);
      } catch (_) {
        WebPowerCoordinator.timersPaused = false;
      }
    }
  }

  static release(owner: string, immediate: boolean = false): void {
    if (!owner) {
      return;
    }
    WebPowerCoordinator.owners.delete(owner);
    if (WebPowerCoordinator.owners.size > 0 || !WebPowerCoordinator.webReady || WebPowerCoordinator.timersPaused) {
      return;
    }
    const inBackground = AppStorage.get<boolean>('qtubeInBackground') === true;
    if (immediate || inBackground) {
      WebPowerCoordinator.pauseTimersNow();
    } else {
      WebPowerCoordinator.schedulePause(IDLE_TIMER_PAUSE_DELAY_MS);
    }
  }

  static wakeController(controller: webview.WebviewController | undefined, owner: string): void {
    WebPowerCoordinator.acquire(owner);
    if (!controller) {
      return;
    }
    try {
      controller.onActive();
    } catch (_) {
      // Controller may not be attached yet.
    }
  }

  static sleepController(controller: webview.WebviewController | undefined, owner?: string,
    stopMedia: boolean = false, immediate: boolean = false): void {
    if (controller) {
      try {
        if (stopMedia) {
          controller.stopAllMedia();
        } else {
          controller.pauseAllMedia();
        }
      } catch (_) {
        // Ignore if controller is not attached or detaching.
      }
      try {
        controller.onInactive();
      } catch (_) {
        // Ignore if controller is not attached or detaching.
      }
    }
    if (owner) {
      WebPowerCoordinator.release(owner, immediate);
    }
  }

  static disposeController(controller: webview.WebviewController | undefined, owner?: string): void {
    if (controller) {
      try {
        controller.stop();
      } catch (_) {}
      try {
        controller.stopAllMedia();
      } catch (_) {}
      try {
        controller.onInactive();
      } catch (_) {}
    }
    if (owner) {
      WebPowerCoordinator.release(owner, false);
    }
  }

  static flushIfIdle(): void {
    if (!WebPowerCoordinator.webReady || WebPowerCoordinator.owners.size > 0 || WebPowerCoordinator.timersPaused) {
      return;
    }
    WebPowerCoordinator.pauseTimersNow();
  }

  static hasActiveOwners(): boolean {
    return WebPowerCoordinator.owners.size > 0;
  }

  private static clearPauseTimer(): void {
    if (WebPowerCoordinator.pauseTimer !== -1) {
      clearTimeout(WebPowerCoordinator.pauseTimer);
      WebPowerCoordinator.pauseTimer = -1;
    }
  }

  private static schedulePause(delayMs: number): void {
    WebPowerCoordinator.clearPauseTimer();
    WebPowerCoordinator.pauseTimer = setTimeout(() => {
      WebPowerCoordinator.pauseTimer = -1;
      if (WebPowerCoordinator.owners.size === 0 && WebPowerCoordinator.webReady && !WebPowerCoordinator.timersPaused) {
        WebPowerCoordinator.pauseTimersNow();
      }
    }, delayMs);
  }

  private static pauseTimersNow(): void {
    WebPowerCoordinator.clearPauseTimer();
    if (!WebPowerCoordinator.webReady || WebPowerCoordinator.owners.size > 0 || WebPowerCoordinator.timersPaused) {
      return;
    }
    try {
      webview.WebviewController.pauseAllTimers();
      WebPowerCoordinator.timersPaused = true;
      hilog.info(0x0, TAG, 'ArkWeb timers paused (idle standby)');
    } catch (_) {
      // ArkWeb core may not have an attached controller yet.
    }
  }
}
