import { hilog } from '@kit.PerformanceAnalysisKit';
import type {
  QAudioDelayListener,
  QAudioRouteKind,
  QAudioSyncConfig
} from '@qseries/qmediakit';
import { QAudioSyncManager } from '@qseries/qmediakit';
import {
  BLUETOOTH_A2DP_AUTO_DELAY_MS,
  BLUETOOTH_SCO_AUTO_DELAY_MS,
  MAX_EFFECTIVE_AUDIO_DELAY_MS,
  MAX_MANUAL_AUDIO_DELAY_MS,
  MIN_EFFECTIVE_AUDIO_DELAY_MS,
  MIN_MANUAL_AUDIO_DELAY_MS,
  NEARLINK_AUTO_DELAY_MS
} from './LocalApiHelpers';

const TAG = 'QtubeAudioSync';

export const BLUETOOTH_AUTO_SYNC_KEY = 'qtubeBluetoothAutoSync';
export const AUDIO_DELAY_MS_KEY = 'qtubeAudioDelayMs';
export const AUDIO_OUTPUT_ROUTE_KEY = 'qtubeAudioOutputRoute';
export const AUDIO_AUTO_DELAY_MS_KEY = 'qtubeAudioAutoDelayMs';
export const AUDIO_EFFECTIVE_DELAY_MS_KEY = 'qtubeAudioEffectiveDelayMs';

type AudioDelayListener = (effectiveDelaySec: number, routeKind: string) => void;

function normalizeQtubeRouteKind(routeKind: QAudioRouteKind | string): string {
  if (routeKind === 'bluetooth_a2dp') {
    return 'bt_a2dp';
  }
  if (routeKind === 'bluetooth_sco') {
    return 'bt_sco';
  }
  return routeKind;
}

/**
 * Tracks the active HarmonyOS movie audio output route (Speaker / Wired / Bluetooth A2DP / SCO / NearLink)
 * via `@qseries/qmediakit`'s `QAudioSyncManager` with Qtube's negative Bluetooth audio-delay offsets
 * (`-160ms` A2DP, `-100ms` SCO, `-35ms` NearLink) and normalized `'bt_a2dp'` / `'bt_sco'` route labels,
 * pushing updates live to all active `MpvControlPlayer` instances whenever headphones connect/disconnect
 * or the user adjusts sync settings.
 */
export class AudioSyncManager {
  private static initialized: boolean = false;
  private static syncedEpoch: number = -1;
  private static listeners: Set<AudioDelayListener> = new Set();

  private static syncNormalizedRouteToStorage(rawRoute?: QAudioRouteKind | string): string {
    const route = normalizeQtubeRouteKind(rawRoute !== undefined ? rawRoute : QAudioSyncManager.getRouteKind());
    if (AppStorage.get<string>(AUDIO_OUTPUT_ROUTE_KEY) !== route) {
      AppStorage.setOrCreate<string>(AUDIO_OUTPUT_ROUTE_KEY, route);
    }
    return route;
  }

  private static readonly onKitDelayChanged: QAudioDelayListener = (
    effectiveDelaySec: number,
    routeKind: QAudioRouteKind
  ): void => {
    const normalizedRoute = AudioSyncManager.syncNormalizedRouteToStorage(routeKind);
    const effectiveMs = Math.round(effectiveDelaySec * 1000);
    const autoMs = AppStorage.get<number>(AUDIO_AUTO_DELAY_MS_KEY) ?? 0;
    const manualMs = AppStorage.get<number>(AUDIO_DELAY_MS_KEY) ?? 0;
    hilog.info(0x0, TAG, 'Effective audio-delay=%{public}dms (auto=%{public}dms manual=%{public}dms route=%{public}s)',
      effectiveMs, autoMs, manualMs, normalizedRoute);
    AudioSyncManager.listeners.forEach((listener: AudioDelayListener) => {
      try {
        listener(effectiveDelaySec, normalizedRoute);
      } catch (_) {}
    });
  };

  static init(): void {
    const currentEpoch = QAudioSyncManager.getManagerEpoch();
    if (AudioSyncManager.initialized && AudioSyncManager.syncedEpoch === currentEpoch) {
      AudioSyncManager.syncNormalizedRouteToStorage();
      return;
    }
    AudioSyncManager.initialized = true;
    AudioSyncManager.syncedEpoch = currentEpoch;
    const config: QAudioSyncConfig = {
      storagePrefix: 'qtube',
      a2dpDelayMs: BLUETOOTH_A2DP_AUTO_DELAY_MS,
      scoDelayMs: BLUETOOTH_SCO_AUTO_DELAY_MS,
      nearlinkDelayMs: NEARLINK_AUTO_DELAY_MS,
      minManualMs: MIN_MANUAL_AUDIO_DELAY_MS,
      maxManualMs: MAX_MANUAL_AUDIO_DELAY_MS,
      manualStepMs: 5,
      minEffectiveMs: MIN_EFFECTIVE_AUDIO_DELAY_MS,
      maxEffectiveMs: MAX_EFFECTIVE_AUDIO_DELAY_MS
    };
    QAudioSyncManager.init(config);
    QAudioSyncManager.subscribe(AudioSyncManager.onKitDelayChanged);
    AudioSyncManager.syncNormalizedRouteToStorage();
  }

  static refreshSettings(bluetoothAutoSync?: boolean, manualDelayMs?: number): void {
    AudioSyncManager.init();
    const nextAuto = bluetoothAutoSync !== undefined
      ? bluetoothAutoSync
      : AppStorage.get<boolean>(BLUETOOTH_AUTO_SYNC_KEY) !== false;
    const nextManual = manualDelayMs !== undefined
      ? manualDelayMs
      : (AppStorage.get<number>(AUDIO_DELAY_MS_KEY) ?? 0);
    QAudioSyncManager.setSettings(nextAuto, nextManual);
    AudioSyncManager.syncNormalizedRouteToStorage();
  }

  static getEffectiveDelayMs(): number {
    AudioSyncManager.init();
    return QAudioSyncManager.getEffectiveDelayMs();
  }

  static getEffectiveDelaySec(): number {
    AudioSyncManager.init();
    return QAudioSyncManager.getEffectiveDelaySec();
  }

  static getRouteKind(): string {
    AudioSyncManager.init();
    return AudioSyncManager.syncNormalizedRouteToStorage(QAudioSyncManager.getRouteKind());
  }

  static subscribe(listener: AudioDelayListener): void {
    AudioSyncManager.init();
    AudioSyncManager.listeners.add(listener);
  }

  static unsubscribe(listener: AudioDelayListener): void {
    AudioSyncManager.listeners.delete(listener);
  }
}
