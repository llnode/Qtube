import { audio } from '@kit.AudioKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AUDIO_DEVICE_SPEAKER,
  audioRouteKindFromDeviceType,
  clampManualAudioDelayMs,
  computeAutoAudioDelayMs,
  computeEffectiveAudioDelayMs
} from './LocalApiHelpers';

const TAG = 'QtubeAudioSync';

export const BLUETOOTH_AUTO_SYNC_KEY = 'qtubeBluetoothAutoSync';
export const AUDIO_DELAY_MS_KEY = 'qtubeAudioDelayMs';
export const AUDIO_OUTPUT_ROUTE_KEY = 'qtubeAudioOutputRoute';
export const AUDIO_AUTO_DELAY_MS_KEY = 'qtubeAudioAutoDelayMs';
export const AUDIO_EFFECTIVE_DELAY_MS_KEY = 'qtubeAudioEffectiveDelayMs';

type AudioDelayListener = (effectiveDelaySec: number, routeKind: string) => void;

const MOVIE_RENDERER_INFO: audio.AudioRendererInfo = {
  usage: audio.StreamUsage.STREAM_USAGE_MOVIE,
  rendererFlags: 0
};

/**
 * Tracks the active HarmonyOS movie audio output route (Speaker / Wired / Bluetooth A2DP / SCO / NearLink)
 * and computes the effective `mpv` `audio-delay` compensation (auto wireless offset + user manual fine-tune),
 * pushing updates live to all active `MpvControlPlayer` instances whenever headphones connect/disconnect
 * or the user adjusts sync settings.
 */
export class AudioSyncManager {
  private static initialized: boolean = false;
  private static routingManager?: audio.AudioRoutingManager;
  private static currentDeviceType: number = AUDIO_DEVICE_SPEAKER;
  private static currentRouteKind: string = 'speaker';
  private static effectiveDelayMs: number = 0;
  private static listeners: Set<AudioDelayListener> = new Set();

  private static readonly onPreferredOutputDeviceChange = (devices: audio.AudioDeviceDescriptors): void => {
    AudioSyncManager.applyDetectedDevices(devices, 'route-change');
  };

  static init(): void {
    if (AudioSyncManager.initialized) {
      return;
    }
    AudioSyncManager.initialized = true;
    AppStorage.setOrCreate<boolean>(BLUETOOTH_AUTO_SYNC_KEY,
      AppStorage.get<boolean>(BLUETOOTH_AUTO_SYNC_KEY) !== false);
    AppStorage.setOrCreate<number>(AUDIO_DELAY_MS_KEY,
      clampManualAudioDelayMs(AppStorage.get<number>(AUDIO_DELAY_MS_KEY) ?? 0));
    AppStorage.setOrCreate<string>(AUDIO_OUTPUT_ROUTE_KEY, AudioSyncManager.currentRouteKind);
    AppStorage.setOrCreate<number>(AUDIO_AUTO_DELAY_MS_KEY, 0);
    AppStorage.setOrCreate<number>(AUDIO_EFFECTIVE_DELAY_MS_KEY, 0);

    try {
      const audioMgr = audio.getAudioManager();
      const routingMgr = audioMgr.getRoutingManager();
      AudioSyncManager.routingManager = routingMgr;
      const initialDevices = routingMgr.getPreferredOutputDeviceForRendererInfoSync(MOVIE_RENDERER_INFO);
      AudioSyncManager.applyDetectedDevices(initialDevices, 'init');
      routingMgr.on('preferOutputDeviceChangeForRendererInfo', MOVIE_RENDERER_INFO,
        AudioSyncManager.onPreferredOutputDeviceChange);
    } catch (err) {
      hilog.warn(0x0, TAG, 'AudioRoutingManager init failed: %{public}s',
        String((err as Error)?.message || err));
      AudioSyncManager.recompute('fallback');
    }
  }

  private static applyDetectedDevices(devices: audio.AudioDeviceDescriptors | undefined, source: string): void {
    let nextType = AUDIO_DEVICE_SPEAKER;
    if (devices && devices.length > 0 && devices[0] !== undefined) {
      const candidate = Number(devices[0].deviceType);
      if (Number.isFinite(candidate) && candidate > 0) {
        nextType = candidate;
      }
    }
    const prevType = AudioSyncManager.currentDeviceType;
    AudioSyncManager.currentDeviceType = nextType;
    AudioSyncManager.currentRouteKind = audioRouteKindFromDeviceType(nextType);
    if (source === 'init' || prevType !== nextType) {
      hilog.info(0x0, TAG, 'Audio route (%{public}s): type=%{public}d kind=%{public}s',
        source, nextType, AudioSyncManager.currentRouteKind);
    }
    AudioSyncManager.recompute(source);
  }

  static refreshSettings(bluetoothAutoSync?: boolean, manualDelayMs?: number): void {
    AudioSyncManager.init();
    if (bluetoothAutoSync !== undefined) {
      AppStorage.setOrCreate<boolean>(BLUETOOTH_AUTO_SYNC_KEY, bluetoothAutoSync);
    }
    if (manualDelayMs !== undefined) {
      AppStorage.setOrCreate<number>(AUDIO_DELAY_MS_KEY, clampManualAudioDelayMs(manualDelayMs));
    }
    AudioSyncManager.recompute('settings');
  }

  private static recompute(reason: string): void {
    const autoEnabled = AppStorage.get<boolean>(BLUETOOTH_AUTO_SYNC_KEY) !== false;
    const manualMs = clampManualAudioDelayMs(AppStorage.get<number>(AUDIO_DELAY_MS_KEY) ?? 0);
    const autoMs = computeAutoAudioDelayMs(AudioSyncManager.currentDeviceType, autoEnabled);
    const nextEffectiveMs = computeEffectiveAudioDelayMs(
      AudioSyncManager.currentDeviceType,
      autoEnabled,
      manualMs
    );
    const prevEffectiveMs = AudioSyncManager.effectiveDelayMs;
    AudioSyncManager.effectiveDelayMs = nextEffectiveMs;

    AppStorage.setOrCreate<string>(AUDIO_OUTPUT_ROUTE_KEY, AudioSyncManager.currentRouteKind);
    AppStorage.setOrCreate<number>(AUDIO_AUTO_DELAY_MS_KEY, autoMs);
    AppStorage.setOrCreate<number>(AUDIO_EFFECTIVE_DELAY_MS_KEY, nextEffectiveMs);

    if (prevEffectiveMs !== nextEffectiveMs || reason === 'settings') {
      hilog.info(0x0, TAG, 'Effective audio-delay=%{public}dms (auto=%{public}dms manual=%{public}dms route=%{public}s)',
        nextEffectiveMs, autoMs, manualMs, AudioSyncManager.currentRouteKind);
      const sec = nextEffectiveMs / 1000;
      const route = AudioSyncManager.currentRouteKind;
      AudioSyncManager.listeners.forEach((listener: AudioDelayListener) => {
        try {
          listener(sec, route);
        } catch (_) {}
      });
    }
  }

  static getEffectiveDelayMs(): number {
    AudioSyncManager.init();
    return AudioSyncManager.effectiveDelayMs;
  }

  static getEffectiveDelaySec(): number {
    return AudioSyncManager.getEffectiveDelayMs() / 1000;
  }

  static getRouteKind(): string {
    AudioSyncManager.init();
    return AudioSyncManager.currentRouteKind;
  }

  static subscribe(listener: AudioDelayListener): void {
    AudioSyncManager.init();
    AudioSyncManager.listeners.add(listener);
  }

  static unsubscribe(listener: AudioDelayListener): void {
    AudioSyncManager.listeners.delete(listener);
  }
}
