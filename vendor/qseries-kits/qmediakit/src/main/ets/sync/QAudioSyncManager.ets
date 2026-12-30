// @qseries/qmediakit — Audio Output Route Monitor & Bluetooth/NearLink A/V Sync Delay Manager.
// Deduplicates AudioSyncManager across Qtube, Qflix, and future Q-series video/audio apps.

import { audio } from '@kit.AudioKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { QMediaAudioDelaySource } from '../core/QMediaPlayerController';

const DOMAIN = 0xD010;
const TAG = 'QMediaAudioSync';

export type QAudioRouteKind = 'speaker' | 'wired' | 'bluetooth_a2dp' | 'bluetooth_sco' | 'nearlink';
export type QAudioDelayListener = (effectiveDelaySec: number, routeKind: QAudioRouteKind) => void;
export type QMediaDelayCallback = (delaySec: number, routeKind: string) => void;

export interface QAudioSyncConfig {
  /** Namespace prefix for AppStorage keys (e.g. 'qflix', 'qtube', 'qmedia'). */
  storagePrefix?: string;
  a2dpDelayMs?: number;
  scoDelayMs?: number;
  nearlinkDelayMs?: number;
  minManualMs?: number;
  maxManualMs?: number;
  /** Manual delay snapping step in ms (default 5; 0 disables snapping). */
  manualStepMs?: number;
  /** Minimum clamped effective delay in ms (default -1000). */
  minEffectiveMs?: number;
  /** Maximum clamped effective delay in ms (default 1000). */
  maxEffectiveMs?: number;
}

const MOVIE_RENDERER_INFO: audio.AudioRendererInfo = {
  usage: audio.StreamUsage.STREAM_USAGE_MOVIE,
  rendererFlags: 0
};

export function classifyAudioRouteKind(deviceType: number): QAudioRouteKind {
  if (deviceType === 8) return 'bluetooth_a2dp';
  if (deviceType === 7) return 'bluetooth_sco';
  if (deviceType === 31) return 'nearlink';
  if (deviceType === 3 || deviceType === 4 || deviceType === 22) return 'wired';
  return 'speaker';
}

export function computeAutoAudioDelayMs(
  deviceType: number,
  autoEnabled: boolean,
  a2dpDelayMs: number = 140,
  scoDelayMs: number = 110,
  nearlinkDelayMs: number = 40
): number {
  if (!autoEnabled) return 0;
  if (deviceType === 8) return a2dpDelayMs;
  if (deviceType === 7) return scoDelayMs;
  if (deviceType === 31) return nearlinkDelayMs;
  return 0;
}

/**
 * Leak-free adapter bridging `QAudioSyncManager` into `QMediaPlayerController.bindAudioDelaySource()`.
 * Tracks every subscribed callback -> registered wrapper in an internal Map so `unsubscribe()` and
 * `release()` remove the exact closure registered with `QAudioSyncManager`.
 */
export class QAudioSyncDelayAdapter implements QMediaAudioDelaySource {
  private readonly wrappedListeners: Map<QMediaDelayCallback, QAudioDelayListener> = new Map();
  private syncedEpoch: number = QAudioSyncManager.getManagerEpoch();

  private syncEpochIfNeeded(): void {
    const current = QAudioSyncManager.getManagerEpoch();
    if (this.syncedEpoch !== current) {
      this.wrappedListeners.clear();
      this.syncedEpoch = current;
    }
  }

  getEffectiveDelaySec(): number {
    return QAudioSyncManager.getEffectiveDelaySec();
  }

  subscribe(listener: QMediaDelayCallback): void {
    this.syncEpochIfNeeded();
    if (this.wrappedListeners.has(listener)) {
      return;
    }
    const wrapper: QAudioDelayListener = (sec: number, route: QAudioRouteKind): void => {
      listener(sec, route);
    };
    this.wrappedListeners.set(listener, wrapper);
    QAudioSyncManager.subscribe(wrapper);
  }

  unsubscribe(listener: QMediaDelayCallback): void {
    this.syncEpochIfNeeded();
    const wrapper = this.wrappedListeners.get(listener);
    if (!wrapper) {
      return;
    }
    this.wrappedListeners.delete(listener);
    QAudioSyncManager.unsubscribe(wrapper);
  }

  getActiveSubscriptionCount(): number {
    this.syncEpochIfNeeded();
    return this.wrappedListeners.size;
  }

  release(): void {
    this.syncEpochIfNeeded();
    this.wrappedListeners.forEach((wrapper: QAudioDelayListener) => {
      QAudioSyncManager.unsubscribe(wrapper);
    });
    this.wrappedListeners.clear();
  }
}

export class QAudioSyncManager {
  private static initialized: boolean = false;
  private static managerEpoch: number = 0;
  private static storagePrefix: string = 'qmedia';
  private static a2dpDelayMs: number = 140;
  private static scoDelayMs: number = 110;
  private static nearlinkDelayMs: number = 40;
  private static minManualMs: number = -500;
  private static maxManualMs: number = 500;
  private static manualStepMs: number = 5;
  private static minEffectiveMs: number = -1000;
  private static maxEffectiveMs: number = 1000;

  private static currentDeviceType: number = 2;
  private static currentRouteKind: QAudioRouteKind = 'speaker';
  private static effectiveDelayMs: number = 0;
  private static listeners: Set<QAudioDelayListener> = new Set();

  private static readonly onDeviceChange = (devices: audio.AudioDeviceDescriptors): void => {
    QAudioSyncManager.applyDevices(devices, 'route-change');
  };

  private static clampManualDelayMs(rawMs: number): number {
    if (!Number.isFinite(rawMs)) {
      return 0;
    }
    const step = QAudioSyncManager.manualStepMs;
    const snapped = step > 0 ? Math.round(rawMs / step) * step : Math.round(rawMs);
    const lo = Math.min(QAudioSyncManager.minManualMs, QAudioSyncManager.maxManualMs);
    const hi = Math.max(QAudioSyncManager.minManualMs, QAudioSyncManager.maxManualMs);
    const clamped = Math.max(lo, Math.min(hi, snapped));
    return clamped === 0 ? 0 : clamped;
  }

  static configure(config: QAudioSyncConfig): void {
    if (config.storagePrefix && config.storagePrefix.trim().length > 0) {
      QAudioSyncManager.storagePrefix = config.storagePrefix.trim();
    }
    if (config.a2dpDelayMs !== undefined && Number.isFinite(config.a2dpDelayMs)) {
      QAudioSyncManager.a2dpDelayMs = Math.round(config.a2dpDelayMs);
    }
    if (config.scoDelayMs !== undefined && Number.isFinite(config.scoDelayMs)) {
      QAudioSyncManager.scoDelayMs = Math.round(config.scoDelayMs);
    }
    if (config.nearlinkDelayMs !== undefined && Number.isFinite(config.nearlinkDelayMs)) {
      QAudioSyncManager.nearlinkDelayMs = Math.round(config.nearlinkDelayMs);
    }
    if (config.minManualMs !== undefined && Number.isFinite(config.minManualMs)) {
      QAudioSyncManager.minManualMs = Math.round(config.minManualMs);
    }
    if (config.maxManualMs !== undefined && Number.isFinite(config.maxManualMs)) {
      QAudioSyncManager.maxManualMs = Math.round(config.maxManualMs);
    }
    if (config.manualStepMs !== undefined && Number.isFinite(config.manualStepMs)) {
      const step = Math.round(config.manualStepMs);
      QAudioSyncManager.manualStepMs = step > 0 ? step : 0;
    }
    if (config.minEffectiveMs !== undefined && Number.isFinite(config.minEffectiveMs)) {
      QAudioSyncManager.minEffectiveMs = Math.round(config.minEffectiveMs);
    }
    if (config.maxEffectiveMs !== undefined && Number.isFinite(config.maxEffectiveMs)) {
      QAudioSyncManager.maxEffectiveMs = Math.round(config.maxEffectiveMs);
    }
    if (QAudioSyncManager.initialized) {
      QAudioSyncManager.recompute('configure');
    }
  }

  static getAutoSyncKey(): string {
    return `${QAudioSyncManager.storagePrefix}BluetoothAutoSync`;
  }

  static getManualDelayKey(): string {
    return `${QAudioSyncManager.storagePrefix}AudioDelayMs`;
  }

  static getOutputRouteKey(): string {
    return `${QAudioSyncManager.storagePrefix}AudioOutputRoute`;
  }

  static getAutoDelayKey(): string {
    return `${QAudioSyncManager.storagePrefix}AudioAutoDelayMs`;
  }

  static getEffectiveDelayKey(): string {
    return `${QAudioSyncManager.storagePrefix}AudioEffectiveDelayMs`;
  }

  static init(config?: QAudioSyncConfig): void {
    if (config) {
      QAudioSyncManager.configure(config);
    }
    if (QAudioSyncManager.initialized) return;
    QAudioSyncManager.initialized = true;

    const autoKey = QAudioSyncManager.getAutoSyncKey();
    const manualKey = QAudioSyncManager.getManualDelayKey();
    AppStorage.setOrCreate<boolean>(autoKey, AppStorage.get<boolean>(autoKey) !== false);
    AppStorage.setOrCreate<number>(
      manualKey,
      QAudioSyncManager.clampManualDelayMs(AppStorage.get<number>(manualKey) ?? 0)
    );
    AppStorage.setOrCreate<string>(QAudioSyncManager.getOutputRouteKey(), QAudioSyncManager.currentRouteKind);
    AppStorage.setOrCreate<number>(QAudioSyncManager.getAutoDelayKey(), 0);
    AppStorage.setOrCreate<number>(QAudioSyncManager.getEffectiveDelayKey(), 0);

    try {
      const routingMgr = audio.getAudioManager().getRoutingManager();
      const devs = routingMgr.getPreferredOutputDeviceForRendererInfoSync(MOVIE_RENDERER_INFO);
      QAudioSyncManager.applyDevices(devs, 'init');
      routingMgr.on('preferOutputDeviceChangeForRendererInfo', MOVIE_RENDERER_INFO, QAudioSyncManager.onDeviceChange);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'AudioRoutingManager fallback: %{public}s', String(err));
      QAudioSyncManager.recompute('fallback');
    }
  }

  static shutdown(): void {
    QAudioSyncManager.managerEpoch++;
    if (!QAudioSyncManager.initialized) {
      QAudioSyncManager.listeners.clear();
      return;
    }
    QAudioSyncManager.initialized = false;
    try {
      const routingMgr = audio.getAudioManager().getRoutingManager();
      routingMgr.off('preferOutputDeviceChangeForRendererInfo', QAudioSyncManager.onDeviceChange);
    } catch (_) {}
    QAudioSyncManager.listeners.clear();
  }

  static getManagerEpoch(): number {
    return QAudioSyncManager.managerEpoch;
  }

  static getRouteKind(): QAudioRouteKind {
    QAudioSyncManager.init();
    return QAudioSyncManager.currentRouteKind;
  }

  static getEffectiveDelayMs(): number {
    QAudioSyncManager.init();
    return QAudioSyncManager.effectiveDelayMs;
  }

  static getEffectiveDelaySec(): number {
    return QAudioSyncManager.getEffectiveDelayMs() / 1000;
  }

  static getListenerCount(): number {
    return QAudioSyncManager.listeners.size;
  }

  static subscribe(fn: QAudioDelayListener): void {
    QAudioSyncManager.init();
    QAudioSyncManager.listeners.add(fn);
  }

  static unsubscribe(fn: QAudioDelayListener): void {
    QAudioSyncManager.listeners.delete(fn);
  }

  static asDelaySource(): QAudioSyncDelayAdapter {
    return new QAudioSyncDelayAdapter();
  }

  static setSettings(bluetoothAuto: boolean, manualMs: number): void {
    QAudioSyncManager.init();
    const clamped = QAudioSyncManager.clampManualDelayMs(manualMs);
    AppStorage.setOrCreate<boolean>(QAudioSyncManager.getAutoSyncKey(), bluetoothAuto);
    AppStorage.setOrCreate<number>(QAudioSyncManager.getManualDelayKey(), clamped);
    QAudioSyncManager.recompute('settings');
  }

  private static applyDevices(devices: audio.AudioDeviceDescriptors | undefined, source: string): void {
    let dt = 2;
    if (devices && devices.length > 0 && devices[0]) {
      const cand = Number(devices[0].deviceType);
      if (Number.isFinite(cand) && cand > 0) {
        dt = cand;
      }
    }
    QAudioSyncManager.currentDeviceType = dt;
    QAudioSyncManager.currentRouteKind = classifyAudioRouteKind(dt);
    QAudioSyncManager.recompute(source);
  }

  private static recompute(reason: string): void {
    const autoEn = AppStorage.get<boolean>(QAudioSyncManager.getAutoSyncKey()) !== false;
    const manualMs = QAudioSyncManager.clampManualDelayMs(
      AppStorage.get<number>(QAudioSyncManager.getManualDelayKey()) ?? 0
    );
    const rawAutoMs = computeAutoAudioDelayMs(
      QAudioSyncManager.currentDeviceType,
      autoEn,
      QAudioSyncManager.a2dpDelayMs,
      QAudioSyncManager.scoDelayMs,
      QAudioSyncManager.nearlinkDelayMs
    );
    const autoMs = rawAutoMs === 0 ? 0 : rawAutoMs;
    const loEff = Math.min(QAudioSyncManager.minEffectiveMs, QAudioSyncManager.maxEffectiveMs);
    const hiEff = Math.max(QAudioSyncManager.minEffectiveMs, QAudioSyncManager.maxEffectiveMs);
    const clampedEff = Math.max(loEff, Math.min(hiEff, autoMs + manualMs));
    const nextEffectiveMs = clampedEff === 0 ? 0 : clampedEff;
    const prevEffectiveMs = QAudioSyncManager.effectiveDelayMs;
    QAudioSyncManager.effectiveDelayMs = nextEffectiveMs;

    AppStorage.setOrCreate<string>(QAudioSyncManager.getOutputRouteKey(), QAudioSyncManager.currentRouteKind);
    AppStorage.setOrCreate<number>(QAudioSyncManager.getAutoDelayKey(), autoMs);
    AppStorage.setOrCreate<number>(QAudioSyncManager.getEffectiveDelayKey(), nextEffectiveMs);

    if (prevEffectiveMs !== nextEffectiveMs || reason === 'settings') {
      const sec = nextEffectiveMs / 1000;
      const route = QAudioSyncManager.currentRouteKind;
      QAudioSyncManager.listeners.forEach((fn: QAudioDelayListener) => {
        try {
          fn(sec, route);
        } catch (_) {}
      });
    }
  }
}
