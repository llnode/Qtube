// @qseries/qdiagnosticskit — HarmonyOS ThermalLevel observer (`@kit.BasicServicesKit`).

import { thermal } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0xD031;
const TAG: string = 'QThermalMonitor';

export type QThermalTier = 'normal' | 'warm' | 'hot';
export type QThermalListener = (tier: QThermalTier, level: number) => void;

export function mapThermalLevelToTier(level: number): QThermalTier {
  if (!Number.isFinite(level) || level < 2) {
    return 'normal';
  }
  if (level >= 3) {
    return 'hot';
  }
  return 'warm';
}

export class QThermalMonitor {
  private static initialized: boolean = false;
  private static level: number = 0;
  private static tier: QThermalTier = 'normal';
  private static listeners: Set<QThermalListener> = new Set();

  private static readonly onLevelChanged = (newLevel: thermal.ThermalLevel): void => {
    QThermalMonitor.applyLevel(Number(newLevel));
  };

  private static applyLevel(rawLevel: number): void {
    const safeLevel = Number.isFinite(rawLevel) && rawLevel >= 0 ? rawLevel : 0;
    const nextTier = mapThermalLevelToTier(safeLevel);
    const levelChanged = safeLevel !== QThermalMonitor.level || nextTier !== QThermalMonitor.tier;
    QThermalMonitor.level = safeLevel;
    QThermalMonitor.tier = nextTier;
    if (levelChanged) {
      try {
        hilog.info(DOMAIN, TAG, 'Thermal level=%{public}d tier=%{public}s', safeLevel, nextTier);
      } catch (_) {}
      QThermalMonitor.listeners.forEach((fn: QThermalListener) => {
        try {
          fn(nextTier, safeLevel);
        } catch (_) {}
      });
    }
  }

  static isInitialized(): boolean {
    return QThermalMonitor.initialized;
  }

  static init(): void {
    if (QThermalMonitor.initialized) {
      return;
    }
    QThermalMonitor.initialized = true;
    try {
      const current = thermal.getLevel();
      QThermalMonitor.applyLevel(Number(current));
    } catch (_) {}
    try {
      thermal.registerThermalLevelCallback(QThermalMonitor.onLevelChanged);
    } catch (_) {}
  }

  static shutdown(): void {
    if (!QThermalMonitor.initialized) {
      QThermalMonitor.listeners.clear();
      return;
    }
    QThermalMonitor.initialized = false;
    try {
      thermal.unregisterThermalLevelCallback();
    } catch (_) {}
    QThermalMonitor.listeners.clear();
    QThermalMonitor.level = 0;
    QThermalMonitor.tier = 'normal';
  }

  /**
   * Reads the currently cached thermal level WITHOUT implicitly registering the global
   * HarmonyOS thermal callback. Safe to call from passive diagnostic collectors.
   */
  static peekLevel(): number {
    return QThermalMonitor.level;
  }

  /**
   * Reads the currently cached thermal tier WITHOUT implicitly registering the global
   * HarmonyOS thermal callback.
   */
  static peekTier(): QThermalTier {
    return QThermalMonitor.tier;
  }

  static getLevel(): number {
    if (!QThermalMonitor.initialized) {
      QThermalMonitor.init();
    }
    return QThermalMonitor.level;
  }

  static getTier(): QThermalTier {
    if (!QThermalMonitor.initialized) {
      QThermalMonitor.init();
    }
    return QThermalMonitor.tier;
  }

  static isWarmOrHot(): boolean {
    const t = QThermalMonitor.getTier();
    return t === 'warm' || t === 'hot';
  }

  static isHot(): boolean {
    return QThermalMonitor.getTier() === 'hot';
  }

  static addListener(fn: QThermalListener): void {
    QThermalMonitor.init();
    QThermalMonitor.listeners.add(fn);
  }

  static removeListener(fn: QThermalListener): void {
    QThermalMonitor.listeners.delete(fn);
  }
}
