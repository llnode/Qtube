import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { SettingChoice } from '../player/PlaybackPreferences';

function detectSystemGlass(): boolean {
  if (deviceInfo.sdkApiVersion < 26) {
    return false;
  }
  try {
    return uiMaterial.isImmersiveMaterialSupported();
  } catch (_) {
    return false;
  }
}

export const HAS_SYSTEM_GLASS = detectSystemGlass();

export type GlassIntensity = 'strong' | 'balanced' | 'subtle' | 'off';

export const GLASS_INTENSITY_KEY = 'qtubeGlassIntensity';
export const DEFAULT_GLASS_INTENSITY: GlassIntensity = 'balanced';

export const GLASS_INTENSITY_CHOICES: SettingChoice[] = [
  { value: 'strong', label: '强' },
  { value: 'balanced', label: '均衡' },
  { value: 'subtle', label: '弱' },
  { value: 'off', label: '沉浸光感关闭' }
];

export function normalizeGlassIntensity(raw?: Object | null): GlassIntensity {
  if (raw === 'strong') {
    return 'strong';
  }
  if (raw === 'subtle') {
    return 'subtle';
  }
  if (raw === 'off') {
    return 'off';
  }
  return DEFAULT_GLASS_INTENSITY;
}

export function playerGlassFallbackColor(intensity: GlassIntensity): ResourceColor {
  if (intensity === 'off') {
    return '#CC161618';
  }
  if (intensity === 'subtle') {
    return '#BF141416';
  }
  if (intensity === 'strong') {
    return '#94141416';
  }
  return '#A6141416';
}

export function createPlayerGlassMaterial(intensity: GlassIntensity): SystemUiMaterial | undefined {
  if (!HAS_SYSTEM_GLASS) {
    return undefined;
  }
  if (intensity === 'off') {
    return uiMaterial.Material.empty;
  }
  const style = intensity === 'strong'
    ? uiMaterial.ImmersiveStyle.THIN
    : (intensity === 'subtle' ? uiMaterial.ImmersiveStyle.THICK : uiMaterial.ImmersiveStyle.REGULAR);
  const materialColor = intensity === 'strong'
    ? '#8C141416'
    : (intensity === 'subtle' ? '#BF141416' : '#A6141416');
  return new uiMaterial.ImmersiveMaterial({
    style,
    materialColor,
    colorInvert: false,
    applyShadow: false,
    interactive: false
  });
}

export function createTabGlassMaterial(intensity: GlassIntensity, resolvedDark: boolean): uiMaterial.ImmersiveMaterial | undefined {
  if (!HAS_SYSTEM_GLASS) {
    return undefined;
  }
  const style = intensity === 'strong'
    ? uiMaterial.ImmersiveStyle.THIN
    : (intensity === 'subtle'
      ? uiMaterial.ImmersiveStyle.THICK
      : (intensity === 'off' ? uiMaterial.ImmersiveStyle.ULTRA_THICK : uiMaterial.ImmersiveStyle.REGULAR));
  let materialColor: ResourceColor;
  if (resolvedDark) {
    materialColor = intensity === 'strong'
      ? '#4D18181B'
      : (intensity === 'subtle' ? '#A818181B' : (intensity === 'off' ? '#FA1C1C1E' : '#7A18181B'));
  } else {
    materialColor = intensity === 'strong'
      ? '#66FFFFFF'
      : (intensity === 'subtle' ? '#BDFFFFFF' : (intensity === 'off' ? '#FAFFFFFF' : '#8CFFFFFF'));
  }
  return new uiMaterial.ImmersiveMaterial({
    style,
    materialColor,
    colorInvert: false,
    applyShadow: false,
    interactive: false
  });
}

export class SystemGlassModifier implements AttributeModifier<CommonAttribute> {
  private material?: SystemUiMaterial;
  private fallback?: ResourceColor;
  private borderColor?: ResourceColor;

  constructor(material?: SystemUiMaterial, fallback?: ResourceColor, borderColor?: ResourceColor) {
    this.material = material;
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    if (HAS_SYSTEM_GLASS && this.material && this.material !== uiMaterial.Material.empty) {
      instance.systemMaterial(this.material);
    } else {
      if (HAS_SYSTEM_GLASS && this.material === uiMaterial.Material.empty) {
        instance.systemMaterial(uiMaterial.Material.empty);
      }
      if (this.fallback !== undefined) {
        instance.backgroundColor(this.fallback);
      }
    }
    if (this.borderColor !== undefined) {
      instance.border({ width: 0.6, color: this.borderColor });
    }
  }
}
