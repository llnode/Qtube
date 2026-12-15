import { bundleManager, common } from '@kit.AbilityKit';
import { appInfoManager } from '@kit.AppGalleryKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export type AppIconGroupId = '01' | '02' | '03' | '04';

export interface AppIconGroupMeta {
  id: AppIconGroupId;
  titleKey: string;
}

export interface AppIconOption {
  id: string;
  index: number;
  zhName: string;
  zhHantName: string;
  enName: string;
  badgeKey: string;
  group: AppIconGroupId;
  resource: Resource;
}

export interface AppIconApplyResult {
  desktopUpdated: boolean;
  missionUpdated: boolean;
  agcCode: number;
}

export const DEFAULT_APP_ICON_ID: string = 'qtube_default';
const ERR_NO_ALTERNATE_ICON_ENABLED: number = 17700309;

export const DEFAULT_APP_ICON_OPTION: AppIconOption = {
  id: DEFAULT_APP_ICON_ID,
  index: 0,
  zhName: '深浅自适应默认',
  zhHantName: '深淺自適應預設',
  enName: 'Adaptive Default',
  badgeKey: '默认',
  group: '01',
  resource: $r('app.media.qtube_icon')
};

export const APP_ICON_GROUPS: AppIconGroupMeta[] = [
  { id: '01', titleKey: '方案 01 · 液态晶雕' },
  { id: '02', titleKey: '方案 02 · 琉璃叠层' },
  { id: '03', titleKey: '方案 03 · 晶璃银幕' },
  { id: '04', titleKey: '方案 04 · 光学彩膜' }
];

export const APP_ICON_CATALOG: AppIconOption[] = [
  // Series 01: Liquid Crystal Sculpt (Full-bleed 3D Liquid Glass)
  { id: 'qtube_01_00', index: 1, zhName: '珍珠白', zhHantName: '珍珠白', enName: 'Original Pearl', badgeKey: '原色', group: '01', resource: $r('app.media.app_icon_01_00') },
  { id: 'qtube_01_01', index: 2, zhName: '影院绯红', zhHantName: '影院緋紅', enName: 'Qtube Crimson', badgeKey: '单色', group: '01', resource: $r('app.media.app_icon_01_01') },
  { id: 'qtube_01_02', index: 3, zhName: '落日暖橙', zhHantName: '落日暖橙', enName: 'Sunset Amber', badgeKey: '单色', group: '01', resource: $r('app.media.app_icon_01_02') },
  { id: 'qtube_01_03', index: 4, zhName: '香槟钛金', zhHantName: '香檳鈦金', enName: 'Champagne Titanium', badgeKey: '单色', group: '01', resource: $r('app.media.app_icon_01_03') },
  { id: 'qtube_01_04', index: 5, zhName: '绯红琥珀', zhHantName: '緋紅琥珀', enName: 'Crimson Amber', badgeKey: '双色', group: '01', resource: $r('app.media.app_icon_01_04') },
  { id: 'qtube_01_05', index: 6, zhName: '星辰蓝紫', zhHantName: '星辰藍紫', enName: 'Starlight Indigo', badgeKey: '双色', group: '01', resource: $r('app.media.app_icon_01_05') },
  { id: 'qtube_01_06', index: 7, zhName: '翡翠青碧', zhHantName: '翡翠青碧', enName: 'Jade Mint', badgeKey: '双色', group: '01', resource: $r('app.media.app_icon_01_06') },
  { id: 'qtube_01_07', index: 8, zhName: '晚霞流光', zhHantName: '晚霞流光', enName: 'Sunset Glow', badgeKey: '三色', group: '01', resource: $r('app.media.app_icon_01_07') },
  { id: 'qtube_01_08', index: 9, zhName: '极光幻彩', zhHantName: '極光幻彩', enName: 'Aurora Prism', badgeKey: '三色', group: '01', resource: $r('app.media.app_icon_01_08') },

  // Series 02: Layered Liquid Prism
  { id: 'qtube_02_00', index: 10, zhName: '珍珠白', zhHantName: '珍珠白', enName: 'Original Pearl', badgeKey: '原色', group: '02', resource: $r('app.media.app_icon_02_00') },
  { id: 'qtube_02_01', index: 11, zhName: '徕卡绯红', zhHantName: '徠卡緋紅', enName: 'Cinema Ruby', badgeKey: '单色', group: '02', resource: $r('app.media.app_icon_02_01') },
  { id: 'qtube_02_02', index: 12, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '单色', group: '02', resource: $r('app.media.app_icon_02_02') },
  { id: 'qtube_02_03', index: 13, zhName: '暖砂古铜', zhHantName: '暖砂古銅', enName: 'Warm Bronze', badgeKey: '单色', group: '02', resource: $r('app.media.app_icon_02_03') },
  { id: 'qtube_02_04', index: 14, zhName: '琥珀玫瑰', zhHantName: '琥珀玫瑰', enName: 'Amber Rose', badgeKey: '双色', group: '02', resource: $r('app.media.app_icon_02_04') },
  { id: 'qtube_02_05', index: 15, zhName: '冰川蓝青', zhHantName: '冰川藍青', enName: 'Arctic Cyan', badgeKey: '双色', group: '02', resource: $r('app.media.app_icon_02_05') },
  { id: 'qtube_02_06', index: 16, zhName: '暮光紫罗', zhHantName: '暮光紫羅', enName: 'Twilight Violet', badgeKey: '双色', group: '02', resource: $r('app.media.app_icon_02_06') },
  { id: 'qtube_02_07', index: 17, zhName: '胶片夕阳', zhHantName: '膠片夕陽', enName: 'Film Sunset', badgeKey: '三色', group: '02', resource: $r('app.media.app_icon_02_07') },
  { id: 'qtube_02_08', index: 18, zhName: '棱镜青金', zhHantName: '稜鏡青金', enName: 'Prism Teal Gold', badgeKey: '三色', group: '02', resource: $r('app.media.app_icon_02_08') },

  // Series 03: Liquid Glass Cinema Frame
  { id: 'qtube_03_00', index: 19, zhName: '珍珠白', zhHantName: '珍珠白', enName: 'Original Pearl', badgeKey: '原色', group: '03', resource: $r('app.media.app_icon_03_00') },
  { id: 'qtube_03_01', index: 20, zhName: '霓虹绯红', zhHantName: '霓虹緋紅', enName: 'Neon Crimson', badgeKey: '单色', group: '03', resource: $r('app.media.app_icon_03_01') },
  { id: 'qtube_03_02', index: 21, zhName: '极冰天青', zhHantName: '極冰天青', enName: 'Ice Sky', badgeKey: '单色', group: '03', resource: $r('app.media.app_icon_03_02') },
  { id: 'qtube_03_03', index: 22, zhName: '松石薄荷', zhHantName: '松石薄荷', enName: 'Turquoise Mint', badgeKey: '单色', group: '03', resource: $r('app.media.app_icon_03_03') },
  { id: 'qtube_03_04', index: 23, zhName: '珊瑚蜜桃', zhHantName: '珊瑚蜜桃', enName: 'Coral Peach', badgeKey: '双色', group: '03', resource: $r('app.media.app_icon_03_04') },
  { id: 'qtube_03_05', index: 24, zhName: '赛博蓝粉', zhHantName: '賽博藍粉', enName: 'Cyber Rose Blue', badgeKey: '双色', group: '03', resource: $r('app.media.app_icon_03_05') },
  { id: 'qtube_03_06', index: 25, zhName: '森林极光', zhHantName: '森林極光', enName: 'Emerald Aqua', badgeKey: '双色', group: '03', resource: $r('app.media.app_icon_03_06') },
  { id: 'qtube_03_07', index: 26, zhName: '经典虹彩', zhHantName: '經典虹彩', enName: 'Qtube Signature', badgeKey: '三色', group: '03', resource: $r('app.media.app_icon_03_07') },
  { id: 'qtube_03_08', index: 27, zhName: '鸿蒙幻彩', zhHantName: '鴻蒙幻彩', enName: 'Harmony Spectrum', badgeKey: '三色', group: '03', resource: $r('app.media.app_icon_03_08') },

  // Series 04: Optical Liquid Prism
  { id: 'qtube_04_00', index: 28, zhName: '珍珠彩膜', zhHantName: '珍珠彩膜', enName: 'Original Pearl', badgeKey: '原色', group: '04', resource: $r('app.media.app_icon_04_00') },
  { id: 'qtube_04_01', index: 29, zhName: '玫瑰绯晶', zhHantName: '玫瑰緋晶', enName: 'Rose Ruby Glass', badgeKey: '单色', group: '04', resource: $r('app.media.app_icon_04_01') },
  { id: 'qtube_04_02', index: 30, zhName: '冰霜蓝晶', zhHantName: '冰霜藍晶', enName: 'Frost Sapphire', badgeKey: '单色', group: '04', resource: $r('app.media.app_icon_04_02') },
  { id: 'qtube_04_03', index: 31, zhName: '紫晶琉璃', zhHantName: '紫晶琉璃', enName: 'Amethyst Crystal', badgeKey: '单色', group: '04', resource: $r('app.media.app_icon_04_03') },
  { id: 'qtube_04_04', index: 32, zhName: '珍珠母贝', zhHantName: '珍珠母貝', enName: 'Mother of Pearl', badgeKey: '双色', group: '04', resource: $r('app.media.app_icon_04_04') },
  { id: 'qtube_04_05', index: 33, zhName: '金霞玫红', zhHantName: '金霞玫紅', enName: 'Gilded Rose', badgeKey: '双色', group: '04', resource: $r('app.media.app_icon_04_05') },
  { id: 'qtube_04_06', index: 34, zhName: '深海星辉', zhHantName: '深海星輝', enName: 'Abyssal Teal', badgeKey: '双色', group: '04', resource: $r('app.media.app_icon_04_06') },
  { id: 'qtube_04_07', index: 35, zhName: '虹膜极光', zhHantName: '虹膜極光', enName: 'Iris Aurora', badgeKey: '三色', group: '04', resource: $r('app.media.app_icon_04_07') },
  { id: 'qtube_04_08', index: 36, zhName: '晨曦金霞', zhHantName: '晨曦金霞', enName: 'Dawn Prism', badgeKey: '三色', group: '04', resource: $r('app.media.app_icon_04_08') }
];

let iconApplyQueue: Promise<void> = Promise.resolve();

function enqueueIconOp<T>(op: () => Promise<T>): Promise<T> {
  const result = iconApplyQueue.then(op, op);
  iconApplyQueue = result.then(() => undefined, () => undefined);
  return result;
}

export function normalizeAppIconId(id?: string): string {
  if (id === DEFAULT_APP_ICON_ID) {
    return DEFAULT_APP_ICON_ID;
  }
  if (id) {
    for (let i = 0; i < APP_ICON_CATALOG.length; i++) {
      if (APP_ICON_CATALOG[i].id === id) {
        return id;
      }
    }
  }
  return DEFAULT_APP_ICON_ID;
}

export function findAppIconById(id?: string): AppIconOption {
  const safe = normalizeAppIconId(id);
  if (safe === DEFAULT_APP_ICON_ID) {
    return DEFAULT_APP_ICON_OPTION;
  }
  for (let i = 0; i < APP_ICON_CATALOG.length; i++) {
    if (APP_ICON_CATALOG[i].id === safe) {
      return APP_ICON_CATALOG[i];
    }
  }
  return DEFAULT_APP_ICON_OPTION;
}

export function appIconResource(id?: string): Resource {
  return findAppIconById(id).resource;
}

export function appIconDisplayName(option: AppIconOption, locale: string): string {
  if (locale === 'zh-Hant') {
    return option.zhHantName;
  }
  return locale.startsWith('zh') ? option.zhName : option.enName;
}

export function getAppIconRows(group: AppIconGroupId): AppIconOption[][] {
  const items: AppIconOption[] = [];
  for (let i = 0; i < APP_ICON_CATALOG.length; i++) {
    if (APP_ICON_CATALOG[i].group === group) {
      items.push(APP_ICON_CATALOG[i]);
    }
  }
  const rows: AppIconOption[][] = [];
  for (let i = 0; i < items.length; i += 3) {
    rows.push(items.slice(i, i + 3));
  }
  return rows;
}

async function readEnabledAlternateIconName(): Promise<string | undefined> {
  try {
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

async function applyMissionWindowIconDirect(
  context: common.UIAbilityContext,
  safe: string,
  isStale?: () => boolean
): Promise<boolean> {
  if (isStale?.()) {
    return false;
  }
  try {
    const option = findAppIconById(safe);
    const bytes = await context.resourceManager.getMediaContent(option.resource.id);
    if (isStale?.()) {
      return false;
    }
    const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    const source = image.createImageSource(buffer);
    if (!source) {
      return false;
    }
    let pixelMap: image.PixelMap | undefined;
    try {
      pixelMap = await source.createPixelMap();
      if (isStale?.()) {
        return false;
      }
      await context.setMissionWindowIcon(pixelMap);
      return true;
    } finally {
      if (pixelMap) {
        await pixelMap.release().catch(() => {});
      }
      await source.release().catch(() => {});
    }
  } catch (_) {
    return false;
  }
}

export function syncSavedAppIconOnLaunch(
  context: common.UIAbilityContext,
  iconId: string,
  isStale?: () => boolean
): Promise<void> {
  const safe = normalizeAppIconId(iconId);
  return enqueueIconOp(async (): Promise<void> => {
    if (isStale?.()) {
      return;
    }
    const targetName = safe === DEFAULT_APP_ICON_ID ? '' : safe;
    const activeName = await readEnabledAlternateIconName();
    if (isStale?.()) {
      return;
    }
    if (activeName !== undefined && activeName !== targetName) {
      try {
        await bundleManager.setAlternateIcon(targetName);
      } catch (error) {
        const code = (error as BusinessError | undefined)?.code ?? 0;
        if (!(code === ERR_NO_ALTERNATE_ICON_ENABLED && safe === DEFAULT_APP_ICON_ID)) {
          hilog.warn(0x0, 'VideoLink', 'startup setAlternateIcon(%{public}s) failed: code=%{public}d', safe, code);
        }
      }
    }
    if (isStale?.()) {
      return;
    }
    if (safe !== DEFAULT_APP_ICON_ID) {
      await applyMissionWindowIconDirect(context, safe, isStale);
    }
  });
}

export function applyAppIconSelection(
  context: common.UIAbilityContext,
  iconId: string,
  isStale?: () => boolean
): Promise<AppIconApplyResult> {
  const safe = normalizeAppIconId(iconId);
  return enqueueIconOp(async (): Promise<AppIconApplyResult> => {
    if (isStale?.()) {
      return { desktopUpdated: false, missionUpdated: false, agcCode: 0 };
    }
    let desktopUpdated = false;
    let agcCode = 0;
    const targetName = safe === DEFAULT_APP_ICON_ID ? '' : safe;

    // 1. Primary: HarmonyOS native offline desktop alternate icon switching (`bundleManager.setAlternateIcon`)
    try {
      await bundleManager.setAlternateIcon(targetName);
      desktopUpdated = true;
    } catch (error) {
      const code = (error as BusinessError | undefined)?.code ?? 0;
      if (code === ERR_NO_ALTERNATE_ICON_ENABLED && safe === DEFAULT_APP_ICON_ID) {
        desktopUpdated = true;
      } else {
        agcCode = code;
        const activeName = await readEnabledAlternateIconName();
        if (activeName === targetName) {
          desktopUpdated = true;
          agcCode = 0;
        } else {
          hilog.warn(0x0, 'VideoLink', 'setAlternateIcon(%{public}s) failed: code=%{public}d', safe, code);
        }
      }
    }
    if (isStale?.()) {
      return { desktopUpdated, missionUpdated: false, agcCode };
    }

    // 2. Fallback: AppGallery dynamic icon for older HarmonyOS builds without native alternateIcons
    if (!desktopUpdated && canIUse('SystemCapability.AppGalleryService.AppInfoManager') && deviceInfo.deviceType !== 'tv') {
      try {
        if (safe === DEFAULT_APP_ICON_ID) {
          await appInfoManager.disableDynamicIcon();
          desktopUpdated = true;
        } else {
          const dynamicIcons = await appInfoManager.queryDynamicIcons();
          if (isStale?.()) {
            return { desktopUpdated: false, missionUpdated: false, agcCode };
          }
          const index = APP_ICON_CATALOG.findIndex((option: AppIconOption) => option.id === safe);
          const exact = dynamicIcons.find((item: appInfoManager.DynamicIconInfo) => item.iconId === safe);
          const targetId = exact ? exact.iconId :
            (index >= 0 && index < dynamicIcons.length ? dynamicIcons[index].iconId : safe);
          await appInfoManager.selectDynamicIcon(targetId);
          desktopUpdated = true;
        }
      } catch (error) {
        const fallbackCode = (error as BusinessError | undefined)?.code ?? 0;
        if (fallbackCode !== 0) {
          agcCode = fallbackCode;
        }
      }
    }
    if (isStale?.()) {
      return { desktopUpdated, missionUpdated: false, agcCode };
    }
    const missionUpdated = await applyMissionWindowIconDirect(context, safe, isStale);
    return { desktopUpdated, missionUpdated, agcCode };
  });
}
