import { uiMaterial } from '@kit.ArkUI';
import {
  DEFAULT_GLASS_INTENSITY,
  GLASS_INTENSITY_CHOICES,
  GLASS_INTENSITY_KEY,
  GlassIntensity,
  normalizeGlassIntensity
} from '../player/PlaybackPreferences';

export {
  DEFAULT_GLASS_INTENSITY,
  GLASS_INTENSITY_CHOICES,
  GLASS_INTENSITY_KEY,
  GlassIntensity,
  normalizeGlassIntensity
};

// Always default-enabled on HarmonyOS; never gate on sdkApiVersion or isImmersiveMaterialSupported(),
// which can falsely return false on supported HarmonyOS 6/7 devices. Only actual runtime exceptions
// during ImmersiveMaterial construction/application trigger local fallback.
export const SUPPORTS_FLOATING_TABS: boolean = true;
export const HAS_SYSTEM_GLASS: boolean = true;

export function hasSystemGlass(): boolean {
  return true;
}

export function emptySystemMaterial(): uiMaterial.Material | undefined {
  try {
    return uiMaterial.Material.empty;
  } catch (_) {
    return undefined;
  }
}

export function createFloatingTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  try {
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      materialColor: Color.Transparent,
      interactive: true,
      applyShadow: true,
      lightEffect: { color: Color.White }
    });
  } catch (_) {
    return undefined;
  }
}

let cachedHeaderGlassMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;
let cachedVideoGlassMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;
let cachedPlayerGlassStrong: uiMaterial.ImmersiveMaterial | undefined = undefined;
let cachedPlayerGlassBalanced: uiMaterial.ImmersiveMaterial | undefined = undefined;
let cachedPlayerGlassSubtle: uiMaterial.ImmersiveMaterial | undefined = undefined;

export function createHeaderGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!cachedHeaderGlassMaterial) {
    try {
      cachedHeaderGlassMaterial = new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        materialColor: Color.Transparent,
        interactive: false,
        applyShadow: false,
        colorInvert: false
      });
    } catch (_) {
      return undefined;
    }
  }
  return cachedHeaderGlassMaterial;
}

export function createVideoGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!cachedVideoGlassMaterial) {
    try {
      cachedVideoGlassMaterial = new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
        materialColor: Color.Transparent,
        interactive: false,
        applyShadow: false,
        colorInvert: false
      });
    } catch (_) {
      return undefined;
    }
  }
  return cachedVideoGlassMaterial;
}

function applyGlassWithLocalFallback(
  instance: CommonAttribute,
  material: SystemUiMaterial | undefined,
  fallback: ResourceColor | undefined
): void {
  let applied = false;
  const emptyMat = emptySystemMaterial();
  if (material && material !== emptyMat) {
    try {
      instance.systemMaterial(material);
      applied = true;
    } catch (_) {
      // Local fallback only; never globally disable Tabs.barFloatingStyle or other glass controls.
    }
  }
  if (!applied) {
    if (emptyMat) {
      try {
        instance.systemMaterial(emptyMat);
      } catch (_) {}
    }
    if (fallback !== undefined) {
      instance.backgroundColor(fallback);
    }
  }
}

export class HeaderGlassModifier implements AttributeModifier<CommonAttribute> {
  private materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined;
  private fallback: ResourceColor;
  private borderColor: ResourceColor;

  constructor(
    fallback: ResourceColor,
    borderColor: ResourceColor,
    materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined
  ) {
    this.materialGetter = materialGetter;
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    const mat = this.materialGetter ? this.materialGetter() : createHeaderGlassMaterial();
    applyGlassWithLocalFallback(instance, mat, this.fallback);
    instance.border({ width: 0.75, color: this.borderColor });
  }
}

export class VideoGlassModifier implements AttributeModifier<CommonAttribute> {
  private materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined;
  private fallback: ResourceColor;
  private borderColor: ResourceColor;

  constructor(
    fallback: ResourceColor = '#5C14171A',
    borderColor: ResourceColor = '#2EFFFFFF',
    materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined
  ) {
    this.materialGetter = materialGetter;
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    const mat = this.materialGetter ? this.materialGetter() : createVideoGlassMaterial();
    applyGlassWithLocalFallback(instance, mat, this.fallback);
    instance.border({ width: 0.75, color: this.borderColor });
  }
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
  if (intensity === 'off') {
    return emptySystemMaterial();
  }
  if (intensity === 'strong' && cachedPlayerGlassStrong) {
    return cachedPlayerGlassStrong;
  }
  if (intensity === 'subtle' && cachedPlayerGlassSubtle) {
    return cachedPlayerGlassSubtle;
  }
  if (intensity === 'balanced' && cachedPlayerGlassBalanced) {
    return cachedPlayerGlassBalanced;
  }
  try {
    const style = intensity === 'strong'
      ? uiMaterial.ImmersiveStyle.THIN
      : (intensity === 'subtle' ? uiMaterial.ImmersiveStyle.THICK : uiMaterial.ImmersiveStyle.REGULAR);
    const materialColor = intensity === 'strong'
      ? '#8C141416'
      : (intensity === 'subtle' ? '#BF141416' : '#A6141416');
    const mat = new uiMaterial.ImmersiveMaterial({
      style,
      materialColor,
      colorInvert: false,
      applyShadow: false,
      interactive: false
    });
    if (intensity === 'strong') {
      cachedPlayerGlassStrong = mat;
    } else if (intensity === 'subtle') {
      cachedPlayerGlassSubtle = mat;
    } else {
      cachedPlayerGlassBalanced = mat;
    }
    return mat;
  } catch (_) {
    return undefined;
  }
}

export class SystemGlassModifier implements AttributeModifier<CommonAttribute> {
  private materialGetter?: () => SystemUiMaterial | undefined;
  private fallback?: ResourceColor;
  private borderColor?: ResourceColor;

  constructor(
    materialGetter?: () => SystemUiMaterial | undefined,
    fallback?: ResourceColor,
    borderColor?: ResourceColor
  ) {
    this.materialGetter = materialGetter;
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    const mat = this.materialGetter ? this.materialGetter() : undefined;
    applyGlassWithLocalFallback(instance, mat, this.fallback);
    if (this.borderColor !== undefined) {
      instance.border({ width: 0.6, color: this.borderColor });
    }
  }
}
