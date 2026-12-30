// @qseries/quikit — Layer 0 Parameterized Dynamic Launcher & Mission-Window App Icon Manager.
// Distilled from battle-tested Q-series AppIconService implementations (ZERO $r('app.*'), V1/V2 safe).

import { bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit';
import { appInfoManager } from '@kit.AppGalleryKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export const ERR_NO_ALTERNATE_ICON_ENABLED: number = 17700309;
export const APP_INFO_MANAGER_SYSCAP: string = 'SystemCapability.AppGalleryService.AppInfoManager';

export interface QAppIconOption {
  id: string;
  alternateIconName: string; // '' means packaged AppScope default app_icon
  mediaResource?: Resource;
  fallbackIconIds?: string[];
}

export interface QAppIconCatalogConfig {
  logTag?: string;
  defaultSelection?: string;
  defaultLightId: string;
  defaultDarkId: string;
  options: QAppIconOption[];
  resolveMediaResource?: (effectiveId: string) => Resource | undefined;
  missionIconSizePx?: number;
}

export interface QAppIconApplyResult {
  desktopUpdated: boolean;
  missionUpdated: boolean;
  errorCode: number;
  targetName: string;
  effectiveId: string;
}

let iconApplyQueue: Promise<void> = Promise.resolve();

/**
 * Serializes icon mutation operations to prevent concurrent launcher/mission icon races.
 */
export function enqueueIconOp<T>(op: () => Promise<T>): Promise<T> {
  const result: Promise<T> = iconApplyQueue.then(op, op);
  iconApplyQueue = result.then(
    (): void => undefined,
    (): void => undefined
  );
  return result;
}

export function findIconOption(
  id: string,
  config: QAppIconCatalogConfig
): QAppIconOption | undefined {
  for (let i = 0; i < config.options.length; i++) {
    if (config.options[i].id === id) {
      return config.options[i];
    }
  }
  return undefined;
}

export function normalizeIconSelection(
  raw: string | undefined,
  config: QAppIconCatalogConfig
): string {
  if (raw === 'auto') {
    return 'auto';
  }
  if (typeof raw === 'string' && findIconOption(raw, config) !== undefined) {
    return raw;
  }
  if (config.defaultSelection !== undefined) {
    if (config.defaultSelection.length > 0 || findIconOption('', config) !== undefined) {
      return config.defaultSelection;
    }
  }
  return 'auto';
}

export function resolveEffectiveIconId(
  selection: string | undefined,
  isDarkMode: boolean,
  config: QAppIconCatalogConfig
): string {
  const safe = normalizeIconSelection(selection, config);
  if (safe === 'auto') {
    return isDarkMode ? config.defaultDarkId : config.defaultLightId;
  }
  return safe;
}

export function resolveTargetAlternateIconName(
  selection: string | undefined,
  isDarkMode: boolean,
  config: QAppIconCatalogConfig
): string {
  const effectiveId = resolveEffectiveIconId(selection, isDarkMode, config);
  const opt = findIconOption(effectiveId, config);
  if (opt !== undefined) {
    return opt.alternateIconName;
  }
  return config.options.length > 0 ? config.options[0].alternateIconName : '';
}

export async function readEnabledAlternateIconName(): Promise<string | undefined> {
  try {
    if (typeof bundleManager.getAlternateIcons !== 'function') {
      return undefined;
    }
    const list: bundleManager.AlternateIconInfo[] = await bundleManager.getAlternateIcons();
    for (let i = 0; i < list.length; i++) {
      if (list[i].enabled) {
        return list[i].iconName;
      }
    }
    return '';
  } catch (_) {
    return undefined;
  }
}

/**
 * Updates the mission/taskbar window icon on tablet / 2in1 devices (skips phones where error 801
 * is returned) and unconditionally releases PixelMap & ImageSource in finally.
 */
export async function setMissionWindowIconFromResource(
  context: common.UIAbilityContext,
  resource: Resource | undefined,
  sizePx: number = 192,
  isStale?: () => boolean
): Promise<boolean> {
  if (isStale !== undefined && isStale()) {
    return false;
  }
  if (deviceInfo.deviceType === 'phone' || deviceInfo.deviceType === 'default') {
    return false;
  }
  if (resource === undefined) {
    return false;
  }
  const safeSize = Number.isFinite(sizePx) && sizePx > 0 ? Math.round(sizePx) : 192;
  try {
    const bytes = await context.resourceManager.getMediaContent(resource);
    if (isStale !== undefined && isStale()) {
      return false;
    }
    const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    const source = image.createImageSource(buffer);
    if (!source) {
      return false;
    }
    let pixelMap: image.PixelMap | undefined = undefined;
    try {
      pixelMap = await source.createPixelMap({
        desiredSize: { width: safeSize, height: safeSize },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      if (isStale !== undefined && isStale()) {
        return false;
      }
      await context.setMissionWindowIcon(pixelMap);
      return true;
    } finally {
      if (pixelMap !== undefined) {
        await pixelMap.release().catch((): void => {});
      }
      await source.release().catch((): void => {});
    }
  } catch (_) {
    return false;
  }
}

function resolveOptionMediaResource(
  effectiveId: string,
  config: QAppIconCatalogConfig
): Resource | undefined {
  if (config.resolveMediaResource !== undefined) {
    return config.resolveMediaResource(effectiveId);
  }
  const opt = findIconOption(effectiveId, config);
  return opt !== undefined ? opt.mediaResource : undefined;
}

export async function applyLauncherIconDirect(
  context: common.UIAbilityContext,
  config: QAppIconCatalogConfig,
  selection: string,
  isDarkMode: boolean | undefined,
  allowFallback: boolean,
  isStale?: () => boolean,
  skipDefaultMissionIcon: boolean = false,
  catalogIndex?: number
): Promise<QAppIconApplyResult> {
  const tag = config.logTag !== undefined && config.logTag.length > 0 ? config.logTag : 'QAppIcon';
  let desktopUpdated = false;
  let errorCode = 0;

  const resolvedDark = isDarkMode !== undefined
    ? isDarkMode
    : (context.config?.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  const safeSelection = normalizeIconSelection(selection, config);
  const effectiveId = resolveEffectiveIconId(safeSelection, resolvedDark, config);
  const targetName = resolveTargetAlternateIconName(safeSelection, resolvedDark, config);

  if (isStale !== undefined && isStale()) {
    return {
      desktopUpdated: false,
      missionUpdated: false,
      errorCode: 0,
      targetName: targetName,
      effectiveId: effectiveId
    };
  }

  let hasNativeSetAlternate = false;
  try {
    hasNativeSetAlternate = typeof bundleManager.setAlternateIcon === 'function';
  } catch (_) {
    hasNativeSetAlternate = false;
  }

  if (hasNativeSetAlternate) {
    try {
      const activeName = await readEnabledAlternateIconName();
      if (isStale !== undefined && isStale()) {
        return {
          desktopUpdated: false,
          missionUpdated: false,
          errorCode: 0,
          targetName: targetName,
          effectiveId: effectiveId
        };
      }
      if (activeName === targetName) {
        desktopUpdated = true;
      } else if (activeName !== undefined || allowFallback) {
        await bundleManager.setAlternateIcon(targetName);
        desktopUpdated = true;
        hilog.info(
          0x0000,
          tag,
          'Alternate icon applied: selection=%{public}s dark=%{public}s target=%{public}s',
          safeSelection,
          String(resolvedDark),
          targetName.length > 0 ? targetName : 'default'
        );
      }
    } catch (error) {
      const code = (error as BusinessError | undefined)?.code ?? 0;
      if (code === ERR_NO_ALTERNATE_ICON_ENABLED && targetName === '') {
        desktopUpdated = true;
      } else {
        errorCode = code;
        const activeName = await readEnabledAlternateIconName();
        if (activeName === targetName) {
          desktopUpdated = true;
          errorCode = 0;
        } else {
          hilog.warn(
            0x0000,
            tag,
            'setAlternateIcon(%{public}s) failed: code=%{public}d',
            targetName.length > 0 ? targetName : 'default',
            code
          );
        }
      }
    }
  }

  if (isStale !== undefined && isStale()) {
    return {
      desktopUpdated: desktopUpdated,
      missionUpdated: false,
      errorCode: errorCode,
      targetName: targetName,
      effectiveId: effectiveId
    };
  }

  if (allowFallback && !desktopUpdated && canIUse(APP_INFO_MANAGER_SYSCAP) && deviceInfo.deviceType !== 'tv') {
    try {
      if (targetName === '') {
        await appInfoManager.disableDynamicIcon();
        desktopUpdated = true;
      } else {
        const dynamicIcons = await appInfoManager.queryDynamicIcons();
        if (isStale !== undefined && isStale()) {
          return {
            desktopUpdated: false,
            missionUpdated: false,
            errorCode: errorCode,
            targetName: targetName,
            effectiveId: effectiveId
          };
        }
        let targetId = '';
        for (let i = 0; i < dynamicIcons.length; i++) {
          if (dynamicIcons[i].iconId === targetName) {
            targetId = dynamicIcons[i].iconId;
            break;
          }
        }
        if (targetId.length === 0) {
          const opt = findIconOption(effectiveId, config);
          const fallbackIds = opt !== undefined ? opt.fallbackIconIds : undefined;
          if (fallbackIds !== undefined && fallbackIds.length > 0) {
            for (let f = 0; f < fallbackIds.length && targetId.length === 0; f++) {
              const candidateId = fallbackIds[f];
              if (candidateId.length === 0) {
                continue;
              }
              for (let i = 0; i < dynamicIcons.length; i++) {
                if (dynamicIcons[i].iconId === candidateId) {
                  targetId = dynamicIcons[i].iconId;
                  break;
                }
              }
            }
          }
        }
        if (targetId.length === 0) {
          if (catalogIndex !== undefined &&
              Number.isInteger(catalogIndex) &&
              catalogIndex >= 0 &&
              catalogIndex < dynamicIcons.length) {
            targetId = dynamicIcons[catalogIndex].iconId;
          } else {
            targetId = targetName;
          }
        }
        if (targetId.length > 0) {
          await appInfoManager.selectDynamicIcon(targetId);
          desktopUpdated = true;
        }
      }
      if (desktopUpdated) {
        errorCode = 0;
      }
    } catch (fallbackErr) {
      const fbCode = (fallbackErr as BusinessError | undefined)?.code ?? 0;
      hilog.warn(
        0x0000,
        tag,
        'appInfoManager fallback(%{public}s) failed: code=%{public}d',
        targetName.length > 0 ? targetName : 'default',
        fbCode
      );
      if (errorCode === 0) {
        errorCode = fbCode;
      }
    }
  }

  if (isStale !== undefined && isStale()) {
    return {
      desktopUpdated: desktopUpdated,
      missionUpdated: false,
      errorCode: errorCode,
      targetName: targetName,
      effectiveId: effectiveId
    };
  }

  let missionUpdated = false;
  if (!(skipDefaultMissionIcon && targetName === '')) {
    const iconResource = resolveOptionMediaResource(effectiveId, config);
    missionUpdated = await setMissionWindowIconFromResource(
      context,
      iconResource,
      config.missionIconSizePx !== undefined ? config.missionIconSizePx : 192,
      isStale
    );
  }

  return {
    desktopUpdated: desktopUpdated,
    missionUpdated: missionUpdated,
    errorCode: errorCode,
    targetName: targetName,
    effectiveId: effectiveId
  };
}

/**
 * Reusable parameterized dynamic icon manager for Q-series apps.
 */
export class QAppIconManager {
  private readonly config: QAppIconCatalogConfig;

  constructor(config: QAppIconCatalogConfig) {
    this.config = config;
  }

  normalizeSelection(raw?: string): string {
    return normalizeIconSelection(raw, this.config);
  }

  resolveEffectiveId(selection: string | undefined, isDarkMode: boolean): string {
    return resolveEffectiveIconId(selection, isDarkMode, this.config);
  }

  resolveAlternateIconName(selection: string | undefined, isDarkMode: boolean): string {
    return resolveTargetAlternateIconName(selection, isDarkMode, this.config);
  }

  resolveIconResource(selection: string | undefined, isDarkMode: boolean): Resource | undefined {
    const effectiveId = this.resolveEffectiveId(selection, isDarkMode);
    return resolveOptionMediaResource(effectiveId, this.config);
  }

  syncForColorMode(
    context: common.UIAbilityContext,
    selection: string,
    isDarkMode?: boolean,
    isStale?: () => boolean
  ): Promise<QAppIconApplyResult> {
    const safe = this.normalizeSelection(selection);
    return enqueueIconOp(async (): Promise<QAppIconApplyResult> => {
      return applyLauncherIconDirect(context, this.config, safe, isDarkMode, false, isStale, false);
    });
  }

  syncOnLaunch(
    context: common.UIAbilityContext,
    selection: string,
    isDarkMode?: boolean,
    isStale?: () => boolean,
    skipDefaultMissionIcon: boolean = true
  ): Promise<void> {
    const safe = this.normalizeSelection(selection);
    return enqueueIconOp(async (): Promise<void> => {
      await applyLauncherIconDirect(context, this.config, safe, isDarkMode, false, isStale, skipDefaultMissionIcon);
    });
  }

  applySelection(
    context: common.UIAbilityContext,
    selection: string,
    isDarkMode?: boolean,
    isStale?: () => boolean,
    catalogIndex?: number
  ): Promise<QAppIconApplyResult> {
    const safe = this.normalizeSelection(selection);
    return enqueueIconOp(async (): Promise<QAppIconApplyResult> => {
      return applyLauncherIconDirect(context, this.config, safe, isDarkMode, true, isStale, false, catalogIndex);
    });
  }
}
