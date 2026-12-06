import { common } from '@kit.AbilityKit';
import { appInfoManager } from '@kit.AppGalleryKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';

export type AppIconGroupId = 'core' | 'pearl' | 'layer';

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
  rawfile: string;
  resource: Resource;
}

export interface AppIconApplyResult {
  desktopUpdated: boolean;
  missionUpdated: boolean;
  agcCode: number;
}

export const DEFAULT_APP_ICON_ID: string = 'core_crimson';

export const APP_ICON_GROUPS: AppIconGroupMeta[] = [
  { id: 'core', titleKey: '熔融液态玻璃' },
  { id: 'pearl', titleKey: '珠光磨砂晶体' },
  { id: 'layer', titleKey: '双层光学折射' }
];

export const APP_ICON_CATALOG: AppIconOption[] = [
  // Series 01: Core Liquid (01-08)
  { id: 'core_crimson', index: 1, zhName: '绯红影院', zhHantName: '緋紅影院', enName: 'Crimson Cinema', badgeKey: '默认', group: 'core', rawfile: 'app-icons/app_icon_01.png', resource: $rawfile('app-icons/app_icon_01.png') },
  { id: 'core_mercury', index: 2, zhName: '液态水银', zhHantName: '液態水銀', enName: 'Liquid Mercury', badgeKey: '单色', group: 'core', rawfile: 'app-icons/app_icon_02.png', resource: $rawfile('app-icons/app_icon_02.png') },
  { id: 'core_gold', index: 3, zhName: '黑金流光', zhHantName: '黑金流光', enName: 'Obsidian Gold', badgeKey: '单色', group: 'core', rawfile: 'app-icons/app_icon_03.png', resource: $rawfile('app-icons/app_icon_03.png') },
  { id: 'core_cobalt', index: 4, zhName: '冰川钴蓝', zhHantName: '冰川鈷藍', enName: 'Glacier Cobalt', badgeKey: '双色', group: 'core', rawfile: 'app-icons/app_icon_04.png', resource: $rawfile('app-icons/app_icon_04.png') },
  { id: 'core_amber_rose', index: 5, zhName: '琥珀玫瑰', zhHantName: '琥珀玫瑰', enName: 'Amber Rose', badgeKey: '双色', group: 'core', rawfile: 'app-icons/app_icon_05.png', resource: $rawfile('app-icons/app_icon_05.png') },
  { id: 'core_mint_teal', index: 6, zhName: '薄荷翠青', zhHantName: '薄荷翠青', enName: 'Mint Teal', badgeKey: '双色', group: 'core', rawfile: 'app-icons/app_icon_06.png', resource: $rawfile('app-icons/app_icon_06.png') },
  { id: 'core_nebula', index: 7, zhName: '星云幻紫', zhHantName: '星雲幻紫', enName: 'Nebula Violet', badgeKey: '三色', group: 'core', rawfile: 'app-icons/app_icon_07.png', resource: $rawfile('app-icons/app_icon_07.png') },
  { id: 'core_prism', index: 8, zhName: '棱镜霓彩', zhHantName: '稜鏡霓彩', enName: 'Prism Neon', badgeKey: '三色', group: 'core', rawfile: 'app-icons/app_icon_08.png', resource: $rawfile('app-icons/app_icon_08.png') },

  // Series 02: Pearl & Smoked (09-16)
  { id: 'pearl_classic', index: 9, zhName: '珍珠白晶', zhHantName: '珍珠白晶', enName: 'Pearl Classic', badgeKey: '原色', group: 'pearl', rawfile: 'app-icons/app_icon_09.png', resource: $rawfile('app-icons/app_icon_09.png') },
  { id: 'pearl_scarlet', index: 10, zhName: '绯红珠光', zhHantName: '緋紅珠光', enName: 'Scarlet Pearl', badgeKey: '单色', group: 'pearl', rawfile: 'app-icons/app_icon_10.png', resource: $rawfile('app-icons/app_icon_10.png') },
  { id: 'pearl_tangerine', index: 11, zhName: '落日暖橙', zhHantName: '落日暖橙', enName: 'Sunset Tangerine', badgeKey: '单色', group: 'pearl', rawfile: 'app-icons/app_icon_11.png', resource: $rawfile('app-icons/app_icon_11.png') },
  { id: 'pearl_cyber_blue', index: 12, zhName: '星辰蓝紫', zhHantName: '星辰藍紫', enName: 'Cyber Blue', badgeKey: '双色', group: 'pearl', rawfile: 'app-icons/app_icon_12.png', resource: $rawfile('app-icons/app_icon_12.png') },
  { id: 'pearl_emerald_cyan', index: 13, zhName: '翡翠青绿', zhHantName: '翡翠青綠', enName: 'Emerald Cyan', badgeKey: '双色', group: 'pearl', rawfile: 'app-icons/app_icon_13.png', resource: $rawfile('app-icons/app_icon_13.png') },
  { id: 'pearl_sakura_gold', index: 14, zhName: '樱粉香槟', zhHantName: '櫻粉香檳', enName: 'Sakura Gold', badgeKey: '双色', group: 'pearl', rawfile: 'app-icons/app_icon_14.png', resource: $rawfile('app-icons/app_icon_14.png') },
  { id: 'pearl_aurora', index: 15, zhName: '极光三色', zhHantName: '極光三色', enName: 'Aurora Mist', badgeKey: '三色', group: 'pearl', rawfile: 'app-icons/app_icon_15.png', resource: $rawfile('app-icons/app_icon_15.png') },
  { id: 'pearl_sunset', index: 16, zhName: '晚霞流光', zhHantName: '晚霞流光', enName: 'Evening Glow', badgeKey: '三色', group: 'pearl', rawfile: 'app-icons/app_icon_16.png', resource: $rawfile('app-icons/app_icon_16.png') },

  // Series 03: Layered Optics (17-24)
  { id: 'layer_crimson', index: 17, zhName: '光学绯红', zhHantName: '光學緋紅', enName: 'Optic Crimson', badgeKey: '原色', group: 'layer', rawfile: 'app-icons/app_icon_17.png', resource: $rawfile('app-icons/app_icon_17.png') },
  { id: 'layer_obsidian', index: 18, zhName: '曜石冰晶', zhHantName: '曜石冰晶', enName: 'Obsidian Frost', badgeKey: '单色', group: 'layer', rawfile: 'app-icons/app_icon_18.png', resource: $rawfile('app-icons/app_icon_18.png') },
  { id: 'layer_amber', index: 19, zhName: '琥珀鎏金', zhHantName: '琥珀鎏金', enName: 'Gilded Amber', badgeKey: '单色', group: 'layer', rawfile: 'app-icons/app_icon_19.png', resource: $rawfile('app-icons/app_icon_19.png') },
  { id: 'layer_sapphire', index: 20, zhName: '冰川深蓝', zhHantName: '冰川深藍', enName: 'Deep Sapphire', badgeKey: '双色', group: 'layer', rawfile: 'app-icons/app_icon_20.png', resource: $rawfile('app-icons/app_icon_20.png') },
  { id: 'layer_emerald_teal', index: 21, zhName: '翠影青澜', zhHantName: '翠影青瀾', enName: 'Emerald Teal', badgeKey: '双色', group: 'layer', rawfile: 'app-icons/app_icon_21.png', resource: $rawfile('app-icons/app_icon_21.png') },
  { id: 'layer_magenta_violet', index: 22, zhName: '紫霞魅影', zhHantName: '紫霞魅影', enName: 'Magenta Violet', badgeKey: '双色', group: 'layer', rawfile: 'app-icons/app_icon_22.png', resource: $rawfile('app-icons/app_icon_22.png') },
  { id: 'layer_aurora_tri', index: 23, zhName: '极光幻彩', zhHantName: '極光幻彩', enName: 'Aurora Prism', badgeKey: '三色', group: 'layer', rawfile: 'app-icons/app_icon_23.png', resource: $rawfile('app-icons/app_icon_23.png') },
  { id: 'layer_harmony_tri', index: 24, zhName: '鸿蒙流光', zhHantName: '鴻蒙流光', enName: 'Harmony Prism', badgeKey: '三色', group: 'layer', rawfile: 'app-icons/app_icon_24.png', resource: $rawfile('app-icons/app_icon_24.png') }
];

let iconApplyQueue: Promise<void> = Promise.resolve();

function enqueueIconOp<T>(op: () => Promise<T>): Promise<T> {
  const result = iconApplyQueue.then(op, op);
  iconApplyQueue = result.then(() => undefined, () => undefined);
  return result;
}

export function normalizeAppIconId(id?: string): string {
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
  for (let i = 0; i < APP_ICON_CATALOG.length; i++) {
    if (APP_ICON_CATALOG[i].id === safe) {
      return APP_ICON_CATALOG[i];
    }
  }
  return APP_ICON_CATALOG[0];
}

export function appIconRawfile(id?: string): string {
  return findAppIconById(id).rawfile;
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
  for (let i = 0; i < items.length; i += 4) {
    rows.push(items.slice(i, i + 4));
  }
  return rows;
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
    const bytes = await context.resourceManager.getRawFileContent(appIconRawfile(safe));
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

export function applyMissionWindowIcon(
  context: common.UIAbilityContext,
  iconId: string,
  isStale?: () => boolean
): Promise<boolean> {
  const safe = normalizeAppIconId(iconId);
  return enqueueIconOp(() => applyMissionWindowIconDirect(context, safe, isStale));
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
    if (canIUse('SystemCapability.AppGalleryService.AppInfoManager') && deviceInfo.deviceType !== 'tv') {
      try {
        if (safe === DEFAULT_APP_ICON_ID) {
          await appInfoManager.disableDynamicIcon();
          desktopUpdated = true;
        } else {
          const dynamicIcons = await appInfoManager.queryDynamicIcons();
          if (isStale?.()) {
            return { desktopUpdated: false, missionUpdated: false, agcCode: 0 };
          }
          const index = APP_ICON_CATALOG.findIndex((option: AppIconOption) => option.id === safe);
          const exact = dynamicIcons.find((item: appInfoManager.DynamicIconInfo) => item.iconId === safe);
          const targetId = exact ? exact.iconId :
            (index > 0 && index - 1 < dynamicIcons.length ? dynamicIcons[index - 1].iconId : safe);
          await appInfoManager.selectDynamicIcon(targetId);
          desktopUpdated = true;
        }
      } catch (error) {
        agcCode = (error as BusinessError | undefined)?.code ?? 0;
      }
    }
    if (isStale?.()) {
      return { desktopUpdated, missionUpdated: false, agcCode };
    }
    const missionUpdated = await applyMissionWindowIconDirect(context, safe, isStale);
    return { desktopUpdated, missionUpdated, agcCode };
  });
}
