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

// Lazily probe runtime liquid glass support (never at module import time) so supported
// HarmonyOS 6/7 devices stay 100% enabled while unsupported or SMOOTH-tier low-end phones
// fall back to high-contrast opaque capsules instead of hollow transparent shells.
export const SUPPORTS_FLOATING_TABS: boolean = true;
export const HAS_SYSTEM_GLASS: boolean = true;

let cachedSystemGlassSupported: boolean | undefined = undefined;

export function hasSystemGlass(): boolean {
  if (cachedSystemGlassSupported !== undefined) {
    return cachedSystemGlassSupported;
  }
  try {
    const supported = uiMaterial.isImmersiveMaterialSupported();
    if (!supported) {
      try {
        uiMaterial.getGlobalMaterialLevel();
        cachedSystemGlassSupported = false;
        return false;
      } catch (_) {
        // Early init before AceContainer is ready; fail open and retry on next render.
        return true;
      }
    }
    try {
      const info = uiMaterial.getMaterialInfo();
      if (info && info.state === uiMaterial.MaterialState.DISABLE) {
        return false;
      }
    } catch (_) {}
    try {
      if (uiMaterial.getGlobalMaterialLevel() === uiMaterial.MaterialLevel.SMOOTH) {
        return false;
      }
    } catch (_) {}
    cachedSystemGlassSupported = true;
    return true;
  } catch (_) {
    return true;
  }
}

export function emptySystemMaterial(): uiMaterial.Material | undefined {
  try {
    return uiMaterial.Material.empty;
  } catch (_) {
    return undefined;
  }
}

export function createFloatingTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!hasSystemGlass()) {
    return undefined;
  }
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
  if (!hasSystemGlass()) {
    return undefined;
  }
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
  if (!hasSystemGlass()) {
    return undefined;
  }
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
  if (intensity === 'off' || !hasSystemGlass()) {
    return '#CC161618';
  }
  return '#5C14171A';
}

export function createPlayerGlassMaterial(intensity: GlassIntensity): SystemUiMaterial | undefined {
  if (intensity === 'off' || !hasSystemGlass()) {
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
    const style = intensity === 'subtle'
      ? uiMaterial.ImmersiveStyle.THIN
      : uiMaterial.ImmersiveStyle.ULTRA_THIN;
    const mat = new uiMaterial.ImmersiveMaterial({
      style,
      materialColor: Color.Transparent,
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
      instance.border({ width: 0.75, color: this.borderColor });
    }
  }
}
