// @qseries/qmediakit — Pluggable Thermal Budget Guard.
// Works standalone via HarmonyOS `@kit.BasicServicesKit` thermal observer OR delegates cleanly
// to an external provider (such as `@qseries/qdiagnosticskit`'s `QThermalMonitor`) via
// `QThermalBudgetSource` without introducing circular kit dependencies.

import { thermal } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0xD010;
const TAG = 'QMediaThermal';

export type QThermalTier = 'normal' | 'warm' | 'hot';
export type QThermalListener = (tier: QThermalTier, level: number) => void;

/**
 * Pluggable thermal budget source interface.
 * Implemented by `QThermalGuard.asBudgetSource()` and adaptable to `QDiagnosticsKit.QThermalMonitor`.
 */
export interface QThermalBudgetSource {
  getTier(): QThermalTier;
  addListener(listener: QThermalListener): void;
  removeListener(listener: QThermalListener): void;
}

export function mapThermalLevelToTier(level: number): QThermalTier {
  if (level >= 3) return 'hot';   // thermal.ThermalLevel.HOT (3+)
  if (level >= 2) return 'warm';  // thermal.ThermalLevel.WARM (2)
  return 'normal';
}

class QThermalGuardBudgetSource implements QThermalBudgetSource {
  getTier(): QThermalTier {
    return QThermalGuard.getTier();
  }

  addListener(listener: QThermalListener): void {
    QThermalGuard.addListener(listener);
  }

  removeListener(listener: QThermalListener): void {
    QThermalGuard.removeListener(listener);
  }
}

export class QThermalGuard {
  private static initialized: boolean = false;
  private static level: number = 0;
  private static tier: QThermalTier = 'normal';
  private static listeners: Set<QThermalListener> = new Set();
  private static externalSource?: QThermalBudgetSource;

  private static readonly onLevelChanged = (newLevel: thermal.ThermalLevel): void => {
    QThermalGuard.applyLevel(Number(newLevel));
  };

  private static readonly onExternalChanged: QThermalListener = (newTier: QThermalTier, newLevel: number): void => {
    const safeLevel = Number.isFinite(newLevel) && newLevel >= 0 ? newLevel : 0;
    const tierChanged = newTier !== QThermalGuard.tier;
    QThermalGuard.level = safeLevel;
    QThermalGuard.tier = newTier;
    if (tierChanged) {
      QThermalGuard.notifyListeners(newTier, safeLevel);
    }
  };

  private static notifyListeners(nextTier: QThermalTier, safeLevel: number): void {
    QThermalGuard.listeners.forEach((fn: QThermalListener) => {
      try {
        fn(nextTier, safeLevel);
      } catch (_) {}
    });
  }

  private static applyLevel(rawLevel: number): void {
    const safeLevel = Number.isFinite(rawLevel) && rawLevel >= 0 ? rawLevel : 0;
    const nextTier = mapThermalLevelToTier(safeLevel);
    const changed = nextTier !== QThermalGuard.tier || safeLevel !== QThermalGuard.level;
    const tierChanged = nextTier !== QThermalGuard.tier;
    QThermalGuard.level = safeLevel;
    QThermalGuard.tier = nextTier;
    if (changed) {
      hilog.info(DOMAIN, TAG, 'Thermal level=%{public}d tier=%{public}s', safeLevel, nextTier);
    }
    if (tierChanged) {
      QThermalGuard.notifyListeners(nextTier, safeLevel);
    }
  }

  /**
   * Optional bridge to delegate thermal observations to an external monitor
   * (e.g. QDiagnosticsKit.QThermalMonitor) without circular package dependencies.
   */
  static setExternalSource(source: QThermalBudgetSource | undefined): void {
    if (QThermalGuard.externalSource) {
      try {
        QThermalGuard.externalSource.removeListener(QThermalGuard.onExternalChanged);
      } catch (_) {}
    }
    QThermalGuard.externalSource = source;
    if (source) {
      if (QThermalGuard.initialized) {
        QThermalGuard.initialized = false;
        try {
          thermal.unregisterThermalLevelCallback();
        } catch (_) {}
      }
      QThermalGuard.tier = source.getTier();
      source.addListener(QThermalGuard.onExternalChanged);
    }
  }

  static asBudgetSource(): QThermalBudgetSource {
    return new QThermalGuardBudgetSource();
  }

  static init(): void {
    if (QThermalGuard.externalSource) {
      QThermalGuard.tier = QThermalGuard.externalSource.getTier();
      return;
    }
    if (QThermalGuard.initialized) return;
    QThermalGuard.initialized = true;
    try {
      const current = thermal.getLevel();
      QThermalGuard.applyLevel(Number(current));
    } catch (_) {}
    try {
      thermal.registerThermalLevelCallback(QThermalGuard.onLevelChanged);
    } catch (_) {}
  }

  static shutdown(): void {
    if (QThermalGuard.externalSource) {
      try {
        QThermalGuard.externalSource.removeListener(QThermalGuard.onExternalChanged);
      } catch (_) {}
      QThermalGuard.externalSource = undefined;
    }
    if (QThermalGuard.initialized) {
      QThermalGuard.initialized = false;
      try {
        thermal.unregisterThermalLevelCallback();
      } catch (_) {}
    }
    QThermalGuard.listeners.clear();
  }

  static getLevel(): number {
    if (!QThermalGuard.externalSource && !QThermalGuard.initialized) {
      QThermalGuard.init();
    }
    return QThermalGuard.level;
  }

  static getTier(): QThermalTier {
    if (QThermalGuard.externalSource) {
      QThermalGuard.tier = QThermalGuard.externalSource.getTier();
      return QThermalGuard.tier;
    }
    if (!QThermalGuard.initialized) {
      QThermalGuard.init();
    }
    return QThermalGuard.tier;
  }

  static isWarmOrHot(): boolean {
    const t = QThermalGuard.getTier();
    return t === 'warm' || t === 'hot';
  }

  static isHot(): boolean {
    return QThermalGuard.getTier() === 'hot';
  }

  static addListener(fn: QThermalListener): void {
    QThermalGuard.init();
    QThermalGuard.listeners.add(fn);
  }

  static removeListener(fn: QThermalListener): void {
    QThermalGuard.listeners.delete(fn);
  }
}
