import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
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

// Static SDK gate for API 26+ floating Tabs and ImmersiveMaterial (never depends on early AceContainer init).
export const SUPPORTS_FLOATING_TABS: boolean = deviceInfo.sdkApiVersion >= 26;

let cachedImmersiveGlass: boolean = false;

export function hasSystemGlass(): boolean {
  if (cachedImmersiveGlass) {
    return true;
  }
  if (deviceInfo.sdkApiVersion < 26) {
    return false;
  }
  try {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      cachedImmersiveGlass = true;
      return true;
    }
  } catch (_) {
    // Ignore early-init errors before AceContainer is active; callers may retry during UI build.
  }
  return false;
}

export function createFloatingTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!SUPPORTS_FLOATING_TABS) {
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

export class HeaderGlassModifier implements AttributeModifier<CommonAttribute> {
  private fallback: ResourceColor;
  private borderColor: ResourceColor;

  constructor(fallback: ResourceColor, borderColor: ResourceColor) {
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    const mat = createHeaderGlassMaterial();
    if (mat) {
      instance.systemMaterial(mat);
    } else {
      instance.backgroundColor(this.fallback);
    }
    instance.border({ width: 0.75, color: this.borderColor });
  }
}

export class VideoGlassModifier implements AttributeModifier<CommonAttribute> {
  private fallback: ResourceColor;
  private borderColor: ResourceColor;

  constructor(fallback: ResourceColor = '#5C14171A', borderColor: ResourceColor = '#2EFFFFFF') {
    this.fallback = fallback;
    this.borderColor = borderColor;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    const mat = createVideoGlassMaterial();
    if (mat) {
      instance.systemMaterial(mat);
    } else {
      instance.backgroundColor(this.fallback);
    }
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
  if (!hasSystemGlass()) {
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
    const supported = hasSystemGlass();
    if (supported && this.material && this.material !== uiMaterial.Material.empty) {
      instance.systemMaterial(this.material);
    } else {
      if (supported && this.material === uiMaterial.Material.empty) {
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
