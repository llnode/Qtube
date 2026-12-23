import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'QtubePower';
const IDLE_TIMER_PAUSE_DELAY_MS = 5000;
const RENDER_TERMINATE_COOLDOWN_MS = 10000;
const SCRAPING_MEDIA_URL_PATTERN = /^https?:\/\/[^/]*\.googlevideo\.com\/(?:videoplayback|initplayback)(?:[/?#]|$)/i;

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
      try {
        return Promise.reject(new DOMException('Media playback blocked in scraping view', 'AbortError'));
      } catch (_) {
        return Promise.reject(new Error('Media playback blocked in scraping view'));
      }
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
    const pauseTarget = event => {
      const target = event?.target;
      if (target && typeof target.pause === 'function') {
        try {
          target.muted = true;
          target.pause();
        } catch (_) {}
      }
    };
    addEventListener('play', pauseTarget, true);
    addEventListener('playing', pauseTarget, true);
  } catch (_) {}
})();`;

export const NO_MEDIA_PLAY_ORIGINS: string[] = [
  'https://www.youtube.com',
  'https://m.youtube.com',
  'https://www.youtube-nocookie.com'
];

function passthroughWebResponse(): WebResourceResponse | null {
  return null;
}

export function isScrapingMediaUrl(url: string): boolean {
  return typeof url === 'string' && SCRAPING_MEDIA_URL_PATTERN.test(url);
}

/**
 * Reference-counted ArkWeb power coordinator + bounded JS execution & render-recovery helpers.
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
  private static lastRenderExitAt: number = 0;
  private static lastRenderTerminateAt: number = 0;

  static isWebInitialized(): boolean {
    return WebPowerCoordinator.webReady;
  }

  static markWebReady(): void {
    WebPowerCoordinator.webReady = true;
    if (WebPowerCoordinator.owners.size === 0 && !WebPowerCoordinator.timersPaused) {
      const inBackground = AppStorage.get<boolean>('qtubeInBackground') === true;
      WebPowerCoordinator.schedulePause(inBackground ? 0 : IDLE_TIMER_PAUSE_DELAY_MS);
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
        // Keep timersPaused=true so the next acquire() retries resumeAllTimers().
        hilog.warn(0x0, TAG, 'ArkWeb resumeAllTimers failed for %{public}s; will retry', owner);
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

  /**
   * Use inside `Web.onDisAppear()` where the native NWeb node is already detaching;
   * avoids synchronous IPCs (`stop`/`stopAllMedia`/`onInactive`) against `instanceId=-1`.
   */
  static releaseOnly(owner?: string, immediate: boolean = false): void {
    if (owner) {
      WebPowerCoordinator.release(owner, immediate);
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
    try {
      controller.resumeAllMedia();
    } catch (_) {
      // Controller may not be attached yet or have no paused media.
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

  static interceptScrapingMedia(event?: OnInterceptRequestEvent): WebResourceResponse {
    try {
      const requestUrl = event?.request?.getRequestUrl() ?? '';
      if (!isScrapingMediaUrl(requestUrl)) {
        return passthroughWebResponse() as WebResourceResponse;
      }
      const response = new WebResourceResponse();
      response.setResponseData('');
      response.setResponseEncoding('utf-8');
      response.setResponseMimeType('application/octet-stream');
      response.setResponseCode(204);
      response.setReasonMessage('No Content');
      response.setResponseIsReady(true);
      return response;
    } catch (_) {
      return passthroughWebResponse() as WebResourceResponse;
    }
  }

  static noteRendererExited(source: string, reason?: number): void {
    // A fresh renderer process starts with unpaused Blink timers.
    WebPowerCoordinator.timersPaused = false;
    WebPowerCoordinator.clearPauseTimer();
    const now = Date.now();
    hilog.warn(0x0, TAG, 'ArkWeb renderer exited source=%{public}s reason=%{public}d', source, reason ?? -1);
    if (now - WebPowerCoordinator.lastRenderExitAt >= 300) {
      WebPowerCoordinator.lastRenderExitAt = now;
      const epoch = (AppStorage.get<number>('qtubeWebRenderEpoch') ?? 0) + 1;
      AppStorage.setOrCreate('qtubeWebRenderEpoch', epoch);
    }
    if (WebPowerCoordinator.webReady && WebPowerCoordinator.owners.size === 0) {
      WebPowerCoordinator.schedulePause(
        AppStorage.get<boolean>('qtubeInBackground') === true ? 0 : IDLE_TIMER_PAUSE_DELAY_MS
      );
    }
  }

  static noteRendererNotResponding(controller: webview.WebviewController | undefined, source: string,
    data?: RenderProcessNotRespondingData): void {
    const now = Date.now();
    hilog.warn(0x0, TAG, 'ArkWeb renderer not responding source=%{public}s pid=%{public}d reason=%{public}d',
      source, data?.pid ?? -1, data?.reason ?? -1);
    if (!controller || now - WebPowerCoordinator.lastRenderTerminateAt < RENDER_TERMINATE_COOLDOWN_MS) {
      return;
    }
    WebPowerCoordinator.lastRenderTerminateAt = now;
    try {
      const terminated = controller.terminateRenderProcess();
      hilog.warn(0x0, TAG, 'ArkWeb terminateRenderProcess source=%{public}s ok=%{public}s',
        source, terminated ? 'true' : 'false');
    } catch (_) {
      // Ignore if controller is already detaching.
    }
  }

  static runJs(controller: webview.WebviewController, script: string, timeoutMs: number = 3000): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      let settled = false;
      const timer = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        reject(new Error('JS_TIMEOUT'));
      }, timeoutMs);
      try {
        controller.runJavaScript(script).then((result: string) => {
          if (settled) {
            return;
          }
          settled = true;
          clearTimeout(timer);
          resolve(result);
        }).catch((error: Object) => {
          if (settled) {
            return;
          }
          settled = true;
          clearTimeout(timer);
          reject(error instanceof Error ? error : new Error(String(error)));
        });
      } catch (error) {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          reject(error instanceof Error ? error : new Error(String(error)));
        }
      }
    });
  }

  static runJsExt(controller: webview.WebviewController, script: string,
    timeoutMs: number = 4500): Promise<webview.JsMessageExt> {
    return new Promise<webview.JsMessageExt>((resolve, reject) => {
      let settled = false;
      const timer = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        reject(new Error('JS_TIMEOUT'));
      }, timeoutMs);
      try {
        controller.runJavaScriptExt(script).then((result: webview.JsMessageExt) => {
          if (settled) {
            return;
          }
          settled = true;
          clearTimeout(timer);
          resolve(result);
        }).catch((error: Object) => {
          if (settled) {
            return;
          }
          settled = true;
          clearTimeout(timer);
          reject(error instanceof Error ? error : new Error(String(error)));
        });
      } catch (error) {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          reject(error instanceof Error ? error : new Error(String(error)));
        }
      }
    });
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
