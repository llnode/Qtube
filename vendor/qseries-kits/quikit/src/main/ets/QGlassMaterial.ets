// @qseries/quikit — Layer 0 Unified HarmonyOS 6/7 Liquid Glass Manager & Modifiers.
// Pure TS + AttributeModifier (ZERO @Component / @ComponentV2, ZERO @ObservedV2, ZERO $r('app.*')).
// Safely handles API 26+ ImmersiveMaterial, low-end MaterialLevel.SMOOTH / MaterialState.DISABLE
// degradation, API 24 fallback, user toggle, runtime failure latch, and singleton material caching.

import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';

export type QGlassStyleLevel = 'ultra_thin' | 'thin' | 'regular' | 'thick' | 'ultra_thick';
export type QGlassStateListener = (active: boolean) => void;

export interface QGlassDiagnostics {
  supported: boolean;
  level: number;
  state: number;
  active: boolean;
  userEnabled: boolean;
  runtimeFailed: boolean;
  cachedDeviceSupported: boolean | undefined;
}

export interface QGlassSurfaceOptions {
  style?: QGlassStyleLevel | number;
  materialColor?: ResourceColor;
  interactive?: boolean;
  applyShadow?: boolean;
  colorInvert?: boolean;
  lightColor?: ResourceColor;
  disableLightEffect?: boolean;
  fallbackColor?: ResourceColor;
  rimColor?: ResourceColor;
  rimWidth?: number;
  applyEmptyOnFallback?: boolean;
}

export interface QTabsFloatingBarWidth {
  smallBarWidth?: Dimension;
  mediumBarWidth?: Dimension;
  largeBarWidth?: Dimension;
}

export interface QTabsFloatingOptions {
  barWidth?: QTabsFloatingBarWidth;
  barSideMargin?: Dimension;
  barBottomMargin?: Dimension;
  maskColor?: ResourceColor;
  maskHeight?: Dimension;
  systemMaterial?: uiMaterial.Material;
  adaptToHandedness?: boolean;
  /** When true, applies `barOverlap(true)` when active and `barOverlap(false)` on fallback. */
  barOverlapWhenActive?: boolean;
  /** Optional fallback bar background color applied when Liquid Glass is inactive/unsupported. */
  fallbackBarBackgroundColor?: ResourceColor;
}

export const DEFAULT_LIGHT_GLASS_FALLBACK: string = '#E6F5F7FA';
export const DEFAULT_LIGHT_GLASS_RIM: string = '#24000000';
export const DEFAULT_DARK_GLASS_FALLBACK: string = '#D91C1F26';
export const DEFAULT_DARK_GLASS_RIM: string = '#2EFFFFFF';
export const DEFAULT_OVERLAY_GLASS_FALLBACK: string = '#8014171A';
export const DEFAULT_OVERLAY_GLASS_RIM: string = '#2EFFFFFF';

const STYLE_LEVEL_LIST: QGlassStyleLevel[] = [
  'ultra_thin',
  'thin',
  'regular',
  'thick',
  'ultra_thick'
];

const MAX_CACHED_GLASS_MATERIALS: number = 48;

let cachedDeviceGlassSupported: boolean | undefined = undefined;
let userImmersiveGlassEnabled: boolean = true;
let glassRuntimeFailed: boolean = false;
const GLASS_STATE_LISTENERS: Set<QGlassStateListener> = new Set<QGlassStateListener>();

const CACHED_HEADER_MATERIALS: Map<QGlassStyleLevel, uiMaterial.ImmersiveMaterial> =
  new Map<QGlassStyleLevel, uiMaterial.ImmersiveMaterial>();
const CACHED_CUSTOM_MATERIALS: Map<string, uiMaterial.ImmersiveMaterial> =
  new Map<string, uiMaterial.ImmersiveMaterial>();
let cachedOverlayMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;
let cachedMenuMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;

/**
 * Maps a numeric index (0..4) to a canonical QGlassStyleLevel.
 */
export function resolveGlassStyleLevel(index: number): QGlassStyleLevel {
  if (!Number.isFinite(index)) {
    return 'thin';
  }
  const clamped = Math.max(0, Math.min(STYLE_LEVEL_LIST.length - 1, Math.floor(index)));
  return STYLE_LEVEL_LIST[clamped];
}

function normalizeStyleLevel(level: QGlassStyleLevel | number): QGlassStyleLevel {
  if (typeof level === 'number') {
    return resolveGlassStyleLevel(level);
  }
  if (level === 'ultra_thin' || level === 'thin' || level === 'regular' ||
      level === 'thick' || level === 'ultra_thick') {
    return level;
  }
  return 'thin';
}

/**
 * Resolves a QGlassStyleLevel (or numeric index 0..4) into HarmonyOS uiMaterial.ImmersiveStyle.
 * Returns undefined safely on API 24/25 or unsupported devices without unguarded enum dereference.
 */
export function resolveImmersiveStyle(
  level: QGlassStyleLevel | number
): uiMaterial.ImmersiveStyle | undefined {
  if (!isDeviceImmersiveGlassSupported()) {
    return undefined;
  }
  const canonical = normalizeStyleLevel(level);
  try {
    switch (canonical) {
      case 'ultra_thin':
        return uiMaterial.ImmersiveStyle.ULTRA_THIN;
      case 'thin':
        return uiMaterial.ImmersiveStyle.THIN;
      case 'regular':
        return uiMaterial.ImmersiveStyle.REGULAR;
      case 'thick':
        return uiMaterial.ImmersiveStyle.THICK;
      case 'ultra_thick':
        return uiMaterial.ImmersiveStyle.ULTRA_THICK !== undefined
          ? uiMaterial.ImmersiveStyle.ULTRA_THICK
          : uiMaterial.ImmersiveStyle.THICK;
      default:
        return uiMaterial.ImmersiveStyle.THIN;
    }
  } catch (_) {
    return undefined;
  }
}

/**
 * Lazy runtime probe for HarmonyOS 6/7 Liquid Glass (`uiMaterial.ImmersiveMaterial`):
 * - Fast-paths API < 26 to false without touching `uiMaterial`.
 * - Caches ONLY static hardware/API capability (`sdkApiVersion >= 26`, constructor presence,
 *   and `isImmersiveMaterialSupported()` once `AceContainer` is ready).
 * - Evaluates dynamic `MaterialState.DISABLE` and `MaterialLevel.SMOOTH` on EVERY call without
 *   permanently latching `false`, so thermal / power-saver recovery restores Liquid Glass cleanly
 *   without restarting the app.
 * - Transient early-init exceptions before AceContainer readiness never latch `false`.
 */
export function isDeviceImmersiveGlassSupported(): boolean {
  if (cachedDeviceGlassSupported === false) {
    return false;
  }

  const aceAlreadyReady = cachedDeviceGlassSupported === true;
  if (cachedDeviceGlassSupported === undefined) {
    try {
      if (deviceInfo.sdkApiVersion < 26) {
        cachedDeviceGlassSupported = false;
        return false;
      }
    } catch (_) {}

    try {
      const supported = uiMaterial.isImmersiveMaterialSupported();
      if (supported === false) {
        try {
          const info = uiMaterial.getMaterialInfo();
          const level = uiMaterial.getGlobalMaterialLevel();
          if (info !== undefined || level !== undefined) {
            cachedDeviceGlassSupported = false;
            return false;
          }
        } catch (_) {
          // Transient early-init exception before AceContainer is ready: fail open without caching.
          return true;
        }
        return false;
      }
    } catch (_) {
      try {
        if (typeof uiMaterial.ImmersiveMaterial !== 'function') {
          cachedDeviceGlassSupported = false;
          return false;
        }
      } catch (__) {
        cachedDeviceGlassSupported = false;
        return false;
      }
      // Transient early-init exception before AceContainer is ready: fail open without caching.
      return true;
    }

    try {
      if (typeof uiMaterial.ImmersiveMaterial !== 'function') {
        cachedDeviceGlassSupported = false;
        return false;
      }
    } catch (_) {
      cachedDeviceGlassSupported = false;
      return false;
    }
  }

  let infoDisabled = false;
  let levelSmooth = false;
  let infoReady = false;
  let levelReady = false;

  try {
    const info = uiMaterial.getMaterialInfo();
    infoReady = true;
    if (info !== undefined && info !== null && info.state === uiMaterial.MaterialState.DISABLE) {
      infoDisabled = true;
    }
  } catch (_) {}

  try {
    const level = uiMaterial.getGlobalMaterialLevel();
    levelReady = true;
    if (level === uiMaterial.MaterialLevel.SMOOTH) {
      levelSmooth = true;
    }
  } catch (_) {}

  if (!aceAlreadyReady && infoReady && levelReady) {
    cachedDeviceGlassSupported = true;
  }

  if (infoDisabled || levelSmooth) {
    return false;
  }
  return true;
}

export function isUserImmersiveGlassEnabled(): boolean {
  return userImmersiveGlassEnabled;
}

export function isGlassRuntimeFailed(): boolean {
  return glassRuntimeFailed;
}

export function subscribeGlassStateChange(listener: QGlassStateListener): () => void {
  GLASS_STATE_LISTENERS.add(listener);
  return (): void => {
    GLASS_STATE_LISTENERS.delete(listener);
  };
}

export function unsubscribeGlassStateChange(listener: QGlassStateListener): void {
  GLASS_STATE_LISTENERS.delete(listener);
}

function notifyGlassStateChange(active: boolean): void {
  if (GLASS_STATE_LISTENERS.size === 0) {
    return;
  }
  const snapshot: QGlassStateListener[] = [];
  GLASS_STATE_LISTENERS.forEach((fn: QGlassStateListener) => {
    snapshot.push(fn);
  });
  for (let i = 0; i < snapshot.length; i++) {
    try {
      snapshot[i](active);
    } catch (_) {}
  }
}

export function setUserImmersiveGlassEnabled(
  enabled: boolean,
  clearRuntimeFailure: boolean = false
): void {
  const hasListeners = GLASS_STATE_LISTENERS.size > 0;
  const prevActive = hasListeners ? isSystemGlassActive() : false;
  if (enabled && clearRuntimeFailure) {
    glassRuntimeFailed = false;
  }
  userImmersiveGlassEnabled = enabled;
  if (hasListeners) {
    const nextActive = isSystemGlassActive();
    if (nextActive !== prevActive) {
      notifyGlassStateChange(nextActive);
    }
  }
}

export function reportGlassRuntimeFailure(): void {
  const hasListeners = GLASS_STATE_LISTENERS.size > 0;
  const prevActive = hasListeners ? isSystemGlassActive() : false;
  glassRuntimeFailed = true;
  if (hasListeners) {
    const nextActive = isSystemGlassActive();
    if (nextActive !== prevActive) {
      notifyGlassStateChange(nextActive);
    }
  }
}

export function clearGlassRuntimeFailure(): void {
  const hasListeners = GLASS_STATE_LISTENERS.size > 0;
  const prevActive = hasListeners ? isSystemGlassActive() : false;
  glassRuntimeFailed = false;
  if (hasListeners) {
    const nextActive = isSystemGlassActive();
    if (nextActive !== prevActive) {
      notifyGlassStateChange(nextActive);
    }
  }
}

export function isSystemGlassActive(): boolean {
  return !glassRuntimeFailed && userImmersiveGlassEnabled && isDeviceImmersiveGlassSupported();
}

/**
 * Resets cached probe state, toggle state, failure latch, listeners, and material singletons (for unit tests).
 */
export function resetGlassDetectionForTests(): void {
  cachedDeviceGlassSupported = undefined;
  userImmersiveGlassEnabled = true;
  glassRuntimeFailed = false;
  GLASS_STATE_LISTENERS.clear();
  CACHED_HEADER_MATERIALS.clear();
  CACHED_CUSTOM_MATERIALS.clear();
  cachedOverlayMaterial = undefined;
  cachedMenuMaterial = undefined;
}

export function getGlassDiagnostics(): QGlassDiagnostics {
  let supported = false;
  let level = -1;
  let state = -1;
  let apiSupported = true;
  try {
    if (deviceInfo.sdkApiVersion < 26) {
      apiSupported = false;
    }
  } catch (_) {}
  if (apiSupported) {
    try {
      supported = uiMaterial.isImmersiveMaterialSupported();
    } catch (_) {}
    try {
      level = uiMaterial.getGlobalMaterialLevel();
    } catch (_) {}
    try {
      const info = uiMaterial.getMaterialInfo();
      state = info !== undefined && info !== null ? info.state : -1;
    } catch (_) {}
  }
  return {
    supported: supported,
    level: level,
    state: state,
    active: isSystemGlassActive(),
    userEnabled: userImmersiveGlassEnabled,
    runtimeFailed: glassRuntimeFailed,
    cachedDeviceSupported: cachedDeviceGlassSupported
  };
}

export function safeEmptyMaterial(): uiMaterial.Material | undefined {
  try {
    if (deviceInfo.sdkApiVersion < 26) {
      return undefined;
    }
    return uiMaterial.Material.empty;
  } catch (_) {
    return undefined;
  }
}

function serializeResourceColorKey(color: ResourceColor | undefined): string {
  if (color === undefined) {
    return 'transparent';
  }
  if (typeof color === 'string') {
    return `s:${color}`;
  }
  if (typeof color === 'number') {
    return `n:${color}`;
  }
  if (typeof color === 'object' && color !== null) {
    const res = color as Resource;
    const bundle = res.bundleName !== undefined ? res.bundleName : '';
    const moduleName = res.moduleName !== undefined ? res.moduleName : '';
    const id = res.id !== undefined ? res.id : -1;
    let paramsStr = '[]';
    if (res.params !== undefined) {
      try {
        paramsStr = JSON.stringify(res.params);
      } catch (_) {
        paramsStr = '[]';
      }
    }
    return `r:${bundle}:${moduleName}:${id}:${paramsStr}`;
  }
  return `c:${String(color)}`;
}

/**
 * Cached header Liquid Glass singleton per style level (prevents GPU shader re-allocation & heating).
 */
export function getHeaderGlassMaterial(
  style: QGlassStyleLevel | number = 'thin'
): uiMaterial.ImmersiveMaterial | undefined {
  if (!isSystemGlassActive()) {
    return undefined;
  }
  const key = normalizeStyleLevel(style);
  const hit = CACHED_HEADER_MATERIALS.get(key);
  if (hit !== undefined) {
    return hit;
  }
  const resolvedStyle = resolveImmersiveStyle(key);
  if (resolvedStyle === undefined) {
    return undefined;
  }
  try {
    const mat = new uiMaterial.ImmersiveMaterial({
      style: resolvedStyle,
      materialColor: Color.Transparent,
      colorInvert: false,
      applyShadow: false,
      interactive: false
    });
    CACHED_HEADER_MATERIALS.set(key, mat);
    return mat;
  } catch (_) {
    return undefined;
  }
}

/**
 * Cached dark/media overlay Liquid Glass singleton (ULTRA_THIN).
 */
export function getOverlayGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!isSystemGlassActive()) {
    return undefined;
  }
  if (cachedOverlayMaterial === undefined) {
    try {
      cachedOverlayMaterial = new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
        materialColor: Color.Transparent,
        colorInvert: false,
        applyShadow: false,
        interactive: false
      });
    } catch (_) {
      return undefined;
    }
  }
  return cachedOverlayMaterial;
}

/**
 * Cached context menu / popup Liquid Glass singleton (REGULAR).
 */
export function getMenuGlassMaterial(): uiMaterial.ImmersiveMaterial | undefined {
  if (!isSystemGlassActive()) {
    return undefined;
  }
  if (cachedMenuMaterial === undefined) {
    try {
      cachedMenuMaterial = new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.REGULAR,
        materialColor: Color.Transparent,
        colorInvert: false,
        applyShadow: false,
        interactive: false
      });
    } catch (_) {
      return undefined;
    }
  }
  return cachedMenuMaterial;
}

/**
 * Parameterized cached Liquid Glass singleton factory for tinted / interactive / shadowed controls.
 */
export function getCachedGlassMaterial(
  style: QGlassStyleLevel | number = 'thin',
  interactive: boolean = false,
  applyShadow: boolean = false,
  materialColor?: ResourceColor,
  lightColor?: ResourceColor,
  colorInvert: boolean = false,
  disableLightEffect: boolean = false
): uiMaterial.ImmersiveMaterial | undefined {
  if (!isSystemGlassActive()) {
    return undefined;
  }
  const canonicalStyle = normalizeStyleLevel(style);
  const colorKey = serializeResourceColorKey(materialColor);
  const lightKey = disableLightEffect
    ? 'none'
    : (lightColor !== undefined ? serializeResourceColorKey(lightColor) : '');
  const cacheKey =
    `${canonicalStyle}|${interactive ? 1 : 0}|${applyShadow ? 1 : 0}|${colorInvert ? 1 : 0}|${disableLightEffect ? 1 : 0}|${colorKey}|${lightKey}`;
  const hit = CACHED_CUSTOM_MATERIALS.get(cacheKey);
  if (hit !== undefined) {
    return hit;
  }
  const resolvedStyle = resolveImmersiveStyle(canonicalStyle);
  if (resolvedStyle === undefined) {
    return undefined;
  }
  try {
    const opts: uiMaterial.ImmersiveOptions = {
      style: resolvedStyle,
      materialColor: materialColor !== undefined ? materialColor : Color.Transparent,
      colorInvert: colorInvert,
      applyShadow: applyShadow,
      interactive: interactive
    };
    if (disableLightEffect) {
      opts.lightEffect = null;
    } else if (lightColor !== undefined) {
      opts.lightEffect = { color: lightColor };
    }
    const mat = new uiMaterial.ImmersiveMaterial(opts);
    if (CACHED_CUSTOM_MATERIALS.size >= MAX_CACHED_GLASS_MATERIALS) {
      CACHED_CUSTOM_MATERIALS.clear();
    }
    CACHED_CUSTOM_MATERIALS.set(cacheKey, mat);
    return mat;
  } catch (_) {
    return undefined;
  }
}

export function menuGlassContextOptions(): ContextMenuOptions | undefined {
  const mat = getMenuGlassMaterial();
  return mat !== undefined ? { systemMaterial: mat } : undefined;
}

/**
 * AttributeModifier applying `safeEmptyMaterial()` only when Liquid Glass is inactive
 * (leaving native system control styling intact when active, e.g. `Select` controls).
 */
export class QEmptyMaterialOnInactiveModifier implements AttributeModifier<CommonAttribute> {
  applyNormalAttribute(instance: CommonAttribute): void {
    if (!isSystemGlassActive()) {
      const emptyMat = safeEmptyMaterial();
      if (emptyMat !== undefined) {
        try {
          instance.systemMaterial(emptyMat);
        } catch (_) {}
      }
    }
  }
}

/**
 * Lightweight AttributeModifier applying a system Material when active, with optional empty reset.
 */
export class QSystemMaterialModifier implements AttributeModifier<CommonAttribute> {
  private materialGetter?: () => uiMaterial.Material | undefined;
  private applyEmptyOnInactive: boolean;

  constructor(
    materialGetter?: () => uiMaterial.Material | undefined,
    applyEmptyOnInactive: boolean = false
  ) {
    this.materialGetter = materialGetter;
    this.applyEmptyOnInactive = applyEmptyOnInactive;
  }

  static fromMaterial(
    material: uiMaterial.Material | undefined,
    applyEmptyOnInactive: boolean = false
  ): QSystemMaterialModifier {
    return new QSystemMaterialModifier(
      (): uiMaterial.Material | undefined => material,
      applyEmptyOnInactive
    );
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    let applied = false;
    if (isSystemGlassActive() && this.materialGetter !== undefined) {
      try {
        const mat = this.materialGetter();
        if (mat !== undefined) {
          instance.systemMaterial(mat);
          applied = true;
        }
      } catch (_) {}
    }
    if (!applied && this.applyEmptyOnInactive) {
      const emptyMat = safeEmptyMaterial();
      if (emptyMat !== undefined) {
        try {
          instance.systemMaterial(emptyMat);
        } catch (_) {}
      }
    }
  }
}

/**
 * Reusable Liquid Glass surface AttributeModifier with automatic translucent fallback background
 * and crisp hairline rim border on unsupported / SMOOTH / DISABLE / API 24 devices.
 */
export class QGlassSurfaceModifier implements AttributeModifier<CommonAttribute> {
  private materialGetter?: () => SystemUiMaterial | undefined;
  private fallbackColor?: ResourceColor;
  private rimColor?: ResourceColor;
  private rimWidth: number;
  private applyEmptyOnFallback: boolean;

  constructor(
    materialGetter?: () => SystemUiMaterial | undefined,
    fallbackColor?: ResourceColor,
    rimColor?: ResourceColor,
    rimWidth: number = 0.75,
    applyEmptyOnFallback: boolean = true
  ) {
    this.materialGetter = materialGetter;
    this.fallbackColor = fallbackColor;
    this.rimColor = rimColor;
    this.rimWidth = rimWidth;
    this.applyEmptyOnFallback = applyEmptyOnFallback;
  }

  updateAppearance(
    fallbackColor?: ResourceColor,
    rimColor?: ResourceColor,
    rimWidth: number = 0.75,
    applyEmptyOnFallback: boolean = true
  ): QGlassSurfaceModifier {
    this.fallbackColor = fallbackColor;
    this.rimColor = rimColor;
    this.rimWidth = rimWidth;
    this.applyEmptyOnFallback = applyEmptyOnFallback;
    return this;
  }

  update(
    materialGetter: (() => SystemUiMaterial | undefined) | undefined,
    fallbackColor?: ResourceColor,
    rimColor?: ResourceColor,
    rimWidth: number = 0.75,
    applyEmptyOnFallback: boolean = true
  ): QGlassSurfaceModifier {
    this.materialGetter = materialGetter;
    this.fallbackColor = fallbackColor;
    this.rimColor = rimColor;
    this.rimWidth = rimWidth;
    this.applyEmptyOnFallback = applyEmptyOnFallback;
    return this;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    let applied = false;
    if (isSystemGlassActive() && this.materialGetter !== undefined) {
      try {
        const mat = this.materialGetter();
        if (mat !== undefined && mat !== safeEmptyMaterial()) {
          instance.systemMaterial(mat);
          applied = true;
        }
      } catch (_) {
        // Local fallback only; never globally disable unrelated glass surfaces on single-node error.
      }
    }
    if (!applied) {
      if (this.applyEmptyOnFallback) {
        const emptyMat = safeEmptyMaterial();
        if (emptyMat !== undefined) {
          try {
            instance.systemMaterial(emptyMat);
          } catch (_) {}
        }
      }
      if (this.fallbackColor !== undefined) {
        instance.backgroundColor(this.fallbackColor);
      }
    }
    if (this.rimWidth > 0 && this.rimColor !== undefined) {
      instance.border({ width: this.rimWidth, color: this.rimColor });
    }
  }
}

/**
 * Safe AttributeModifier for Tabs.barFloatingStyle (API 26+), automatically no-oping on
 * unsupported / SMOOTH / DISABLE / API 24 devices.
 */
export class QTabsFloatingModifier implements AttributeModifier<TabsAttribute> {
  private opts: QTabsFloatingOptions;

  constructor(opts: QTabsFloatingOptions) {
    this.opts = opts;
  }

  update(opts: QTabsFloatingOptions): QTabsFloatingModifier {
    this.opts = opts;
    return this;
  }

  applyNormalAttribute(instance: TabsAttribute): void {
    if (isSystemGlassActive() && this.opts.systemMaterial !== undefined) {
      try {
        if (this.opts.barOverlapWhenActive === true) {
          instance.barOverlap(true);
        }
        instance.barFloatingStyle({
          barWidth: this.opts.barWidth,
          barSideMargin: this.opts.barSideMargin,
          barBottomMargin: this.opts.barBottomMargin,
          maskColor: this.opts.maskColor,
          maskHeight: this.opts.maskHeight,
          systemMaterial: this.opts.systemMaterial,
          adaptToHandedness: this.opts.adaptToHandedness
        });
        return;
      } catch (_) {}
    }
    if (this.opts.barOverlapWhenActive === true) {
      instance.barOverlap(false);
    }
    if (this.opts.fallbackBarBackgroundColor !== undefined) {
      instance.barBackgroundColor(this.opts.fallbackBarBackgroundColor);
    }
  }
}

export function createHeaderGlassModifier(
  style: QGlassStyleLevel | number = 'thin',
  darkMode: boolean = false,
  fallbackColor?: ResourceColor,
  rimColor?: ResourceColor
): QGlassSurfaceModifier {
  const resolvedFallback = fallbackColor !== undefined
    ? fallbackColor
    : (darkMode ? DEFAULT_DARK_GLASS_FALLBACK : DEFAULT_LIGHT_GLASS_FALLBACK);
  const resolvedRim = rimColor !== undefined
    ? rimColor
    : (darkMode ? DEFAULT_DARK_GLASS_RIM : DEFAULT_LIGHT_GLASS_RIM);
  return new QGlassSurfaceModifier(
    (): uiMaterial.ImmersiveMaterial | undefined => getHeaderGlassMaterial(style),
    resolvedFallback,
    resolvedRim,
    0.75,
    true
  );
}

export function createOverlayGlassModifier(
  fallbackColor: ResourceColor = DEFAULT_OVERLAY_GLASS_FALLBACK,
  rimColor: ResourceColor = DEFAULT_OVERLAY_GLASS_RIM
): QGlassSurfaceModifier {
  return new QGlassSurfaceModifier(
    (): uiMaterial.ImmersiveMaterial | undefined => getOverlayGlassMaterial(),
    fallbackColor,
    rimColor,
    0.75,
    true
  );
}

export function createGlassSurfaceModifier(options?: QGlassSurfaceOptions): QGlassSurfaceModifier {
  const style = options?.style !== undefined ? options.style : 'thin';
  const interactive = options?.interactive === true;
  const applyShadow = options?.applyShadow === true;
  const colorInvert = options?.colorInvert === true;
  const materialColor = options?.materialColor;
  const lightColor = options?.lightColor;
  const disableLightEffect = options?.disableLightEffect === true;
  const fallback = options?.fallbackColor !== undefined
    ? options.fallbackColor
    : DEFAULT_LIGHT_GLASS_FALLBACK;
  const rim = options?.rimColor !== undefined
    ? options.rimColor
    : DEFAULT_LIGHT_GLASS_RIM;
  const rimWidth = options?.rimWidth !== undefined ? options.rimWidth : 0.75;
  const applyEmpty = options?.applyEmptyOnFallback !== false;

  return new QGlassSurfaceModifier(
    (): uiMaterial.ImmersiveMaterial | undefined => getCachedGlassMaterial(
      style,
      interactive,
      applyShadow,
      materialColor,
      lightColor,
      colorInvert,
      disableLightEffect
    ),
    fallback,
    rim,
    rimWidth,
    applyEmpty
  );
}
