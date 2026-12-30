import { uiMaterial } from '@kit.ArkUI';
import {
  getCachedGlassMaterial,
  getHeaderGlassMaterial,
  getOverlayGlassMaterial,
  isSystemGlassActive,
  QGlassStyleLevel,
  QGlassSurfaceModifier,
  safeEmptyMaterial
} from '@qseries/quikit';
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

// Runtime liquid glass probing & singleton material caching are delegated to @qseries/quikit
// so supported HarmonyOS 6/7 devices stay enabled while unsupported or SMOOTH-tier low-end
// phones fall back cleanly to high-contrast opaque capsules instead of hollow transparent shells.
export const SUPPORTS_FLOATING_TABS: boolean = true;
export const HAS_SYSTEM_GLASS: boolean = true;

export function hasSystemGlass(): boolean {
  return isSystemGlassActive();
}

export function emptySystemMaterial(): uiMaterial.Material | undefined {
  return safeEmptyMaterial();
}

export function createFloatingTabMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!SUPPORTS_FLOATING_TABS || !hasSystemGlass()) {
    return undefined;
  }
  return getCachedGlassMaterial('thin', true, true, Color.Transparent, Color.White, false);
}

export function createHeaderGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  return getHeaderGlassMaterial('thin');
}

export function createVideoGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  return getOverlayGlassMaterial();
}

export class HeaderGlassModifier extends QGlassSurfaceModifier {
  constructor(
    fallback: ResourceColor,
    borderColor: ResourceColor,
    materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined
  ) {
    super(
      materialGetter ?? ((): uiMaterial.ImmersiveMaterial | undefined => createHeaderGlassMaterial()),
      fallback,
      borderColor,
      0.75,
      true
    );
  }
}

export class VideoGlassModifier extends QGlassSurfaceModifier {
  constructor(
    fallback: ResourceColor = '#5C14171A',
    borderColor: ResourceColor = '#2EFFFFFF',
    materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined
  ) {
    super(
      materialGetter ?? ((): uiMaterial.ImmersiveMaterial | undefined => createVideoGlassMaterial()),
      fallback,
      borderColor,
      0.75,
      true
    );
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
  const style: QGlassStyleLevel = intensity === 'subtle' ? 'thin' : 'ultra_thin';
  return getCachedGlassMaterial(style, false, false, Color.Transparent, undefined, false);
}

export class SystemGlassModifier extends QGlassSurfaceModifier {
  constructor(
    materialGetter?: () => SystemUiMaterial | undefined,
    fallback?: ResourceColor,
    borderColor?: ResourceColor
  ) {
    super(materialGetter, fallback, borderColor, 0.75, true);
  }
}
