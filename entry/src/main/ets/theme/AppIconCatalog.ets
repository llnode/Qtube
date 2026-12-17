import { bundleManager, common } from '@kit.AbilityKit';
import { appInfoManager } from '@kit.AppGalleryKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export type AppIconGroupId = '01' | '02' | '03' | '04' | '05' | '06';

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
  zhName: '柔弧枕屏 · 经典黑红',
  zhHantName: '柔弧枕屏 · 經典黑紅',
  enName: 'Pillow Stack Crimson',
  badgeKey: '默认',
  group: '01',
  resource: $r('app.media.qtube_icon')
};

export const APP_ICON_GROUPS: AppIconGroupMeta[] = [
  { id: '01', titleKey: '系列 01 · 柔弧枕屏叠卡' },
  { id: '02', titleKey: '系列 02 · 经典左上叠卡' },
  { id: '03', titleKey: '系列 03 · 轻倾扇形叠卡' },
  { id: '04', titleKey: '系列 04 · 顶部三层播放栈' },
  { id: '05', titleKey: '系列 05 · 柔光微质感叠卡' },
  { id: '06', titleKey: '系列 06 · 极简浅底叠卡' }
];

export const APP_ICON_CATALOG: AppIconOption[] = [
  // Series 01: Pillow Stack (Variant D — Default Signature Shape)
  { id: 'qtube_01_01', index: 1, zhName: '经典黑红', zhHantName: '經典黑紅', enName: 'Classic Crimson', badgeKey: '招牌', group: '01', resource: $r('app.media.app_icon_01_01') },
  { id: 'qtube_01_02', index: 2, zhName: '满版绯红', zhHantName: '滿版緋紅', enName: 'Full Crimson', badgeKey: '满版', group: '01', resource: $r('app.media.app_icon_01_02') },
  { id: 'qtube_01_03', index: 3, zhName: '曜石银白', zhHantName: '曜石銀白', enName: 'Obsidian Silver', badgeKey: '极简', group: '01', resource: $r('app.media.app_icon_01_03') },
  { id: 'qtube_01_04', index: 4, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '单色', group: '01', resource: $r('app.media.app_icon_01_04') },
  { id: 'qtube_01_05', index: 5, zhName: '落日珊瑚', zhHantName: '落日珊瑚', enName: 'Sunset Coral', badgeKey: '双色', group: '01', resource: $r('app.media.app_icon_01_05') },
  { id: 'qtube_01_06', index: 6, zhName: '翡翠青碧', zhHantName: '翡翠青碧', enName: 'Emerald Mint', badgeKey: '双色', group: '01', resource: $r('app.media.app_icon_01_06') },

  // Series 02: Classic Top-Left Stack (Variant A)
  { id: 'qtube_02_01', index: 7, zhName: '经典黑红', zhHantName: '經典黑紅', enName: 'Classic Crimson', badgeKey: '招牌', group: '02', resource: $r('app.media.app_icon_02_01') },
  { id: 'qtube_02_02', index: 8, zhName: '满版绯红', zhHantName: '滿版緋紅', enName: 'Full Crimson', badgeKey: '满版', group: '02', resource: $r('app.media.app_icon_02_02') },
  { id: 'qtube_02_03', index: 9, zhName: '曜石银白', zhHantName: '曜石銀白', enName: 'Obsidian Silver', badgeKey: '极简', group: '02', resource: $r('app.media.app_icon_02_03') },
  { id: 'qtube_02_04', index: 10, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '单色', group: '02', resource: $r('app.media.app_icon_02_04') },
  { id: 'qtube_02_05', index: 11, zhName: '落日珊瑚', zhHantName: '落日珊瑚', enName: 'Sunset Coral', badgeKey: '双色', group: '02', resource: $r('app.media.app_icon_02_05') },
  { id: 'qtube_02_06', index: 12, zhName: '翡翠青碧', zhHantName: '翡翠青碧', enName: 'Emerald Mint', badgeKey: '双色', group: '02', resource: $r('app.media.app_icon_02_06') },

  // Series 03: Tilted Fan Deck (Variant B)
  { id: 'qtube_03_01', index: 13, zhName: '经典黑红', zhHantName: '經典黑紅', enName: 'Classic Crimson', badgeKey: '招牌', group: '03', resource: $r('app.media.app_icon_03_01') },
  { id: 'qtube_03_02', index: 14, zhName: '满版绯红', zhHantName: '滿版緋紅', enName: 'Full Crimson', badgeKey: '满版', group: '03', resource: $r('app.media.app_icon_03_02') },
  { id: 'qtube_03_03', index: 15, zhName: '曜石银白', zhHantName: '曜石銀白', enName: 'Obsidian Silver', badgeKey: '极简', group: '03', resource: $r('app.media.app_icon_03_03') },
  { id: 'qtube_03_04', index: 16, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '单色', group: '03', resource: $r('app.media.app_icon_03_04') },
  { id: 'qtube_03_05', index: 17, zhName: '落日珊瑚', zhHantName: '落日珊瑚', enName: 'Sunset Coral', badgeKey: '双色', group: '03', resource: $r('app.media.app_icon_03_05') },
  { id: 'qtube_03_06', index: 18, zhName: '翡翠青碧', zhHantName: '翡翠青碧', enName: 'Emerald Mint', badgeKey: '双色', group: '03', resource: $r('app.media.app_icon_03_06') },

  // Series 04: Triple Queue Stack (Variant C)
  { id: 'qtube_04_01', index: 19, zhName: '经典黑红', zhHantName: '經典黑紅', enName: 'Classic Crimson', badgeKey: '招牌', group: '04', resource: $r('app.media.app_icon_04_01') },
  { id: 'qtube_04_02', index: 20, zhName: '满版绯红', zhHantName: '滿版緋紅', enName: 'Full Crimson', badgeKey: '满版', group: '04', resource: $r('app.media.app_icon_04_02') },
  { id: 'qtube_04_03', index: 21, zhName: '曜石银白', zhHantName: '曜石銀白', enName: 'Obsidian Silver', badgeKey: '极简', group: '04', resource: $r('app.media.app_icon_04_03') },
  { id: 'qtube_04_04', index: 22, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '单色', group: '04', resource: $r('app.media.app_icon_04_04') },
  { id: 'qtube_04_05', index: 23, zhName: '落日珊瑚', zhHantName: '落日珊瑚', enName: 'Sunset Coral', badgeKey: '双色', group: '04', resource: $r('app.media.app_icon_04_05') },
  { id: 'qtube_04_06', index: 24, zhName: '翡翠青碧', zhHantName: '翡翠青碧', enName: 'Emerald Mint', badgeKey: '双色', group: '04', resource: $r('app.media.app_icon_04_06') },

  // Series 05: Satin Soft-Glow Stack (Variant E)
  { id: 'qtube_05_01', index: 25, zhName: '绯红微光', zhHantName: '緋紅微光', enName: 'Crimson Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_01') },
  { id: 'qtube_05_02', index: 26, zhName: '钴蓝微光', zhHantName: '鈷藍微光', enName: 'Cobalt Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_02') },
  { id: 'qtube_05_03', index: 27, zhName: '琥珀流光', zhHantName: '琥珀流光', enName: 'Amber Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_03') },
  { id: 'qtube_05_04', index: 28, zhName: '紫罗极光', zhHantName: '紫羅極光', enName: 'Violet Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_04') },
  { id: 'qtube_05_05', index: 29, zhName: '翡翠星辉', zhHantName: '翡翠星輝', enName: 'Emerald Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_05') },
  { id: 'qtube_05_06', index: 30, zhName: '珍珠曜石', zhHantName: '珍珠曜石', enName: 'Pearl Glow', badgeKey: '微光', group: '05', resource: $r('app.media.app_icon_05_06') },

  // Series 06: Minimalist Light Series (Variant F)
  { id: 'qtube_06_01', index: 31, zhName: '纯白炭红', zhHantName: '純白炭紅', enName: 'Snow Crimson', badgeKey: '浅色', group: '06', resource: $r('app.media.app_icon_06_01') },
  { id: 'qtube_06_02', index: 32, zhName: '纯白柔弧', zhHantName: '純白柔弧', enName: 'Snow Pillow', badgeKey: '浅色', group: '06', resource: $r('app.media.app_icon_06_02') },
  { id: 'qtube_06_03', index: 33, zhName: '纯白轻倾', zhHantName: '純白輕傾', enName: 'Snow Tilted', badgeKey: '浅色', group: '06', resource: $r('app.media.app_icon_06_03') },
  { id: 'qtube_06_04', index: 34, zhName: '纯白三栈', zhHantName: '純白三棧', enName: 'Snow Queue', badgeKey: '浅色', group: '06', resource: $r('app.media.app_icon_06_04') },
  { id: 'qtube_06_05', index: 35, zhName: '纯白钴蓝', zhHantName: '純白鈷藍', enName: 'Snow Cobalt', badgeKey: '浅色', group: '06', resource: $r('app.media.app_icon_06_05') },
  { id: 'qtube_06_06', index: 36, zhName: '纯白极简黑', zhHantName: '純白極簡黑', enName: 'Snow Ink', badgeKey: '极简', group: '06', resource: $r('app.media.app_icon_06_06') }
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
