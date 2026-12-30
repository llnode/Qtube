// @qseries/quikit — Public API Barrel Export (Layer 0 + Layer 1)

export const QUIKIT_VERSION: string = '1.4.2';

// Layer 0: Theme Tokens (Pure TS)
export {
  SETTINGS_CARD_RADIUS,
  SETTINGS_MAX_WIDTH,
  DEFAULT_ACCENT_HEX,
  QThemePalette,
  normalizeHexColor,
  accentTintHex,
  contrastingForegroundHex,
  createDefaultLightPalette,
  createDefaultDarkPalette,
  resolveThemePalette
} from './src/main/ets/QThemeTokens';

// Layer 0: Unified HarmonyOS Liquid Glass Manager & Modifiers
export {
  QGlassStyleLevel,
  QGlassStateListener,
  QGlassDiagnostics,
  QGlassSurfaceOptions,
  QTabsFloatingBarWidth,
  QTabsFloatingOptions,
  DEFAULT_LIGHT_GLASS_FALLBACK,
  DEFAULT_LIGHT_GLASS_RIM,
  DEFAULT_DARK_GLASS_FALLBACK,
  DEFAULT_DARK_GLASS_RIM,
  DEFAULT_OVERLAY_GLASS_FALLBACK,
  DEFAULT_OVERLAY_GLASS_RIM,
  resolveGlassStyleLevel,
  resolveImmersiveStyle,
  isDeviceImmersiveGlassSupported,
  isUserImmersiveGlassEnabled,
  isGlassRuntimeFailed,
  subscribeGlassStateChange,
  unsubscribeGlassStateChange,
  setUserImmersiveGlassEnabled,
  reportGlassRuntimeFailure,
  clearGlassRuntimeFailure,
  isSystemGlassActive,
  resetGlassDetectionForTests,
  getGlassDiagnostics,
  safeEmptyMaterial,
  getHeaderGlassMaterial,
  getOverlayGlassMaterial,
  getMenuGlassMaterial,
  getCachedGlassMaterial,
  menuGlassContextOptions,
  QEmptyMaterialOnInactiveModifier,
  QSystemMaterialModifier,
  QGlassSurfaceModifier,
  QTabsFloatingModifier,
  createHeaderGlassModifier,
  createOverlayGlassModifier,
  createGlassSurfaceModifier
} from './src/main/ets/QGlassMaterial';

// Layer 0: Responsive Display, Breakpoint, Split, Feed Grid & Floating Rail Policy (Pure TS)
export {
  QBrowseOrientationKind,
  QBigScreenOverride,
  QFloatingRailMode,
  QFloatingRailSwipeAction,
  QFloatingRailTouchEndAction,
  QDisplaySnapshotInfo,
  QDisplayPolicyInput,
  QDisplayPolicyDecision,
  QChipPartition,
  QSplitBounds,
  QFloatingRailMetrics,
  QFloatingRailGeometryInput,
  QFloatingRailGeometry,
  QLAYOUT_BIG_LANDSCAPE_MIN_WIDTH_VP,
  QLAYOUT_SIDE_RAIL_MIN_WIDTH_VP,
  QLAYOUT_FEED_GRID_INSET,
  QLAYOUT_FEED_GRID_GAP,
  QLAYOUT_DEFAULT_FEED_CARD_WIDTH,
  QLAYOUT_MIN_FEED_CARD_WIDTH,
  QLAYOUT_MAX_FEED_CARD_WIDTH,
  QLAYOUT_SPLIT_MIN_WIDTH,
  QLAYOUT_SPLIT_MAX_WIDTH,
  QLAYOUT_SPLIT_DEFAULT_WIDTH,
  QLAYOUT_FLOATING_RAIL_AUTO_HIDE_MS,
  QLAYOUT_FLOATING_RAIL_SWIPE_THRESHOLD_VP,
  QLAYOUT_FLOATING_RAIL_VERTICAL_DOMINANCE,
  QLAYOUT_FLOATING_UPPER_ITEM_COUNT,
  QLAYOUT_FLOATING_LOWER_ITEM_COUNT,
  isScreenCaptureDisplayName,
  isProjectedDisplayName,
  hasActiveMirrorOrExternalDisplay,
  evaluateDisplayPolicy,
  shouldUseSideRail,
  computeCompactSideRailWidth,
  computeVerticalCommentsSidebarWidth,
  computeWatchCommentsSidebarWidth,
  clampSplitSidebarWidth,
  computeEffectiveSplitBounds,
  partitionFilterChips,
  computeFeedGridColumns,
  computeResizedFeedCardWidth,
  computeFloatingRailMetrics,
  shouldUseFloatingTabletRail,
  effectiveDockedLeftRailWidth,
  computeFloatingRailGeometry,
  QFloatingRailSwipeTracker
} from './src/main/ets/QLayoutPolicy';

// Layer 0: Parameterized Dynamic Launcher & Mission-Window Icon Manager
export {
  ERR_NO_ALTERNATE_ICON_ENABLED,
  APP_INFO_MANAGER_SYSCAP,
  QAppIconOption,
  QAppIconCatalogConfig,
  QAppIconApplyResult,
  enqueueIconOp,
  findIconOption,
  normalizeIconSelection,
  resolveEffectiveIconId,
  resolveTargetAlternateIconName,
  readEnabledAlternateIconName,
  setMissionWindowIconFromResource,
  applyLauncherIconDirect,
  QAppIconManager
} from './src/main/ets/QAppIconManager';

// Layer 1: V1 & V2 Atomic ArkUI Components
export { QResizableSplit } from './src/main/ets/QResizableSplit';
export { QResizableSplitV2 } from './src/main/ets/QResizableSplitV2';
export {
  QSettingSectionHeader,
  QSettingRow,
  QSettingChoiceRow,
  QSettingSubpageHeader
} from './src/main/ets/QSettingPrimitives';
export {
  QGlassIconButton,
  QGlassCapsuleButton
} from './src/main/ets/QGlassControls';
