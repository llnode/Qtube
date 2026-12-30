// @qseries/quikit — Layer 0 Pure Responsive Display, Breakpoint, Split, Feed Grid & Floating Rail Policy.
// ZERO @kit.* imports, ZERO $r('app.*'). Works identically in V1/V2 ArkUI apps and Node unit tests.

export type QBrowseOrientationKind =
  | 'unchanged'
  | 'follow_desktop'
  | 'landscape'
  | 'auto_rotation_unspecified'
  | 'auto_rotation_landscape'
  | 'auto_rotation_restricted';

export type QBigScreenOverride = 'auto' | 'landscape' | 'portrait';

export type QFloatingRailMode = 'fixed' | 'auto_hide';
export type QFloatingRailSwipeAction = 'none' | 'hide' | 'show';
export type QFloatingRailTouchEndAction = 'none' | 'arm_timer';

export interface QDisplaySnapshotInfo {
  id: number;
  name?: string;
  width: number;
  height: number;
  state: number;
  sourceMode?: number;
}

export interface QDisplayPolicyInput {
  deviceType: string;
  displayWidthVp: number;
  displayHeightVp: number;
  windowWidthVp: number;
  windowHeightVp: number;
  isExternalDisplay: boolean;
  isFloatingWindow: boolean;
  hasMirrorOrExternalDisplay?: boolean;
  manualOverride?: QBigScreenOverride;
  /** Default browse orientation for standard non-forced phones (default `'auto_rotation_restricted'`). */
  defaultPhoneOrientation?: QBrowseOrientationKind;
}

export interface QDisplayPolicyDecision {
  bigLandscapeDisplay: boolean;
  forcedLandscapeActive: boolean;
  enableLandscapeMultiWindow: boolean;
  browseOrientation: QBrowseOrientationKind;
  shouldAutoMaximize: boolean;
}

export interface QChipPartition {
  inlineChips: string[];
  overflowChips: string[];
  selectedInOverflow: boolean;
}

export interface QSplitBounds {
  minWidth: number;
  maxWidth: number;
}

export interface QFloatingRailMetrics {
  pillWidth: number;
  outerWidth: number;
  fixedStripWidth: number;
  pillRadius: number;
  itemWidth: number;
  upperItemHeight: number;
  lowerItemHeight: number;
  itemRadius: number;
  iconSize: number;
  topRailHeight: number;
  bottomRailHeight: number;
}

export interface QFloatingRailGeometryInput {
  viewportWidthVp: number;
  viewportHeightVp: number;
  isPcDevice?: boolean;
  isTelevision?: boolean;
  showLabels?: boolean;
  railMode?: QFloatingRailMode;
  upperItemCount?: number;
  lowerItemCount?: number;
  bottomInsetVp?: number;
  pcSidebarWidthVp?: number;
}

export interface QFloatingRailGeometry {
  placement: 'bottom' | 'side' | 'none';
  useFloatingTabletRail: boolean;
  compactLandscape: boolean;
  dockedLeftWidth: number;
  pillWidth: number;
  outerWidth: number;
  fixedStripWidth: number;
  pillRadius: number;
  itemWidth: number;
  upperItemHeight: number;
  lowerItemHeight: number;
  itemRadius: number;
  iconSize: number;
  topRailHeight: number;
  bottomRailHeight: number;
  bottomBarWidth: number;
  bottomBarHeight: number;
  bottomBarMargin: number;
}

export const QLAYOUT_BIG_LANDSCAPE_MIN_WIDTH_VP: number = 720;
export const QLAYOUT_SIDE_RAIL_MIN_WIDTH_VP: number = 640;
export const QLAYOUT_FEED_GRID_INSET: number = 14;
export const QLAYOUT_FEED_GRID_GAP: number = 10;
export const QLAYOUT_DEFAULT_FEED_CARD_WIDTH: number = 220;
export const QLAYOUT_MIN_FEED_CARD_WIDTH: number = 128;
export const QLAYOUT_MAX_FEED_CARD_WIDTH: number = 292;

export const QLAYOUT_SPLIT_MIN_WIDTH: number = 256;
export const QLAYOUT_SPLIT_MAX_WIDTH: number = 460;
export const QLAYOUT_SPLIT_DEFAULT_WIDTH: number = 348;

export const QLAYOUT_FLOATING_RAIL_AUTO_HIDE_MS: number = 3000;
export const QLAYOUT_FLOATING_RAIL_SWIPE_THRESHOLD_VP: number = 14;
export const QLAYOUT_FLOATING_RAIL_VERTICAL_DOMINANCE: number = 1.15;
export const QLAYOUT_FLOATING_UPPER_ITEM_COUNT: number = 4;
export const QLAYOUT_FLOATING_LOWER_ITEM_COUNT: number = 3;

const AUTO_MAXIMIZE_COVERAGE_RATIO: number = 0.8;
const AUTO_MAXIMIZE_HEIGHT_COVERAGE_RATIO: number = 0.85;
const DISPLAY_STATE_ON: number = 2;
const DISPLAY_SOURCE_MIRROR: number = 2;
const EXTERNAL_MIRROR_MIN_WIDTH_PX: number = 1280;
const DIRECTION_REVERSAL_EPS_VP: number = 2;

const PROJECTED_DISPLAY_NAME_PATTERN: RegExp =
  /superlauncher|hicar|carlink|smartscreen|cast|projection|harmonyos.?space|harmonyspace|cockpit|\bcar\b|hdmi|displayport|\btv\b/i;
const SCREEN_CAPTURE_DISPLAY_NAME_PATTERN: RegExp =
  /screenrecord|screen_?record|screencap|screen_?capture|avscreencapture|screenshot|scrcpy|record_?screen|hdc|media.?projection|virtual/i;

export function isScreenCaptureDisplayName(name?: string): boolean {
  return typeof name === 'string' && name.length > 0 && SCREEN_CAPTURE_DISPLAY_NAME_PATTERN.test(name);
}

export function isProjectedDisplayName(name?: string): boolean {
  if (typeof name !== 'string' || name.length === 0) {
    return false;
  }
  if (isScreenCaptureDisplayName(name)) {
    return false;
  }
  return PROJECTED_DISPLAY_NAME_PATTERN.test(name);
}

/**
 * Detects genuine external / wireless mirror displays while ignoring HarmonyOS virtual displays
 * created by system screen recording or screenshot capture.
 */
export function hasActiveMirrorOrExternalDisplay(
  displays: QDisplaySnapshotInfo[],
  defaultDisplayId: number,
  screenCapturedByRecorder: boolean = false
): boolean {
  if (screenCapturedByRecorder) {
    return false;
  }
  for (let i = 0; i < displays.length; i++) {
    const item = displays[i];
    if (item.state !== DISPLAY_STATE_ON) {
      continue;
    }
    if (item.id === defaultDisplayId || item.id === 0) {
      continue;
    }
    if (isScreenCaptureDisplayName(item.name)) {
      continue;
    }
    if (item.sourceMode === DISPLAY_SOURCE_MIRROR) {
      const isLandscapeExternal = item.width > item.height && item.width >= EXTERNAL_MIRROR_MIN_WIDTH_PX;
      if (isProjectedDisplayName(item.name) || isLandscapeExternal) {
        return true;
      }
    }
  }
  return false;
}

export function evaluateDisplayPolicy(input: QDisplayPolicyInput): QDisplayPolicyDecision {
  const device = (input.deviceType || '').trim().toLowerCase() || 'phone';
  if (device === 'tv') {
    return {
      bigLandscapeDisplay: true,
      forcedLandscapeActive: false,
      enableLandscapeMultiWindow: false,
      browseOrientation: 'unchanged',
      shouldAutoMaximize: false
    };
  }

  const isCar = device === 'car';
  const isLargeDevice = device === 'tablet' || device === '2in1' || device === 'pc';
  const isWideLandscapeDisplay = input.displayWidthVp >= QLAYOUT_BIG_LANDSCAPE_MIN_WIDTH_VP &&
    input.displayHeightVp > 0 && input.displayWidthVp > input.displayHeightVp;
  const isExternalWide = input.isExternalDisplay &&
    input.displayWidthVp >= 600 && input.displayHeightVp > 0 && input.displayWidthVp >= input.displayHeightVp;

  const manualOverride: QBigScreenOverride = input.manualOverride ?? 'auto';
  const hasMirrorOrExternal = input.hasMirrorOrExternalDisplay === true;
  const forcedLandscapeActive = manualOverride === 'landscape' ||
    (manualOverride === 'auto' && (input.isExternalDisplay || hasMirrorOrExternal) && !isCar && !isLargeDevice);

  const bigLandscapeDisplay = isCar || isWideLandscapeDisplay || isExternalWide ||
    forcedLandscapeActive || input.isExternalDisplay;

  let browseOrientation: QBrowseOrientationKind = 'unchanged';
  if (forcedLandscapeActive) {
    browseOrientation = input.isExternalDisplay ? 'landscape' : 'auto_rotation_landscape';
  } else if (manualOverride === 'portrait' || isCar || isLargeDevice) {
    browseOrientation = 'follow_desktop';
  } else if (isExternalWide) {
    browseOrientation = 'auto_rotation_unspecified';
  } else {
    browseOrientation = input.defaultPhoneOrientation ?? 'auto_rotation_restricted';
  }

  const enableLandscapeMultiWindow = bigLandscapeDisplay || isLargeDevice;
  const widthUnderutilized = input.windowWidthVp > 0 && input.displayWidthVp > 0 &&
    input.windowWidthVp < input.displayWidthVp * AUTO_MAXIMIZE_COVERAGE_RATIO;
  const heightUnderutilized = input.windowHeightVp > 0 && input.displayHeightVp > 0 &&
    input.windowHeightVp < input.displayHeightVp * AUTO_MAXIMIZE_HEIGHT_COVERAGE_RATIO;
  const shouldAutoMaximize = input.isFloatingWindow && (isCar || input.isExternalDisplay) &&
    (widthUnderutilized || heightUnderutilized);

  return {
    bigLandscapeDisplay: bigLandscapeDisplay,
    forcedLandscapeActive: forcedLandscapeActive,
    enableLandscapeMultiWindow: enableLandscapeMultiWindow,
    browseOrientation: browseOrientation,
    shouldAutoMaximize: shouldAutoMaximize
  };
}

/**
 * Q-series tablet/foldable/PC left side rail threshold (>= 640 vp).
 */
export function shouldUseSideRail(
  viewportWidthVp: number,
  viewportHeightVp: number,
  isTelevision: boolean = false
): boolean {
  return !isTelevision &&
    Number.isFinite(viewportWidthVp) &&
    Number.isFinite(viewportHeightVp) &&
    viewportWidthVp >= QLAYOUT_SIDE_RAIL_MIN_WIDTH_VP &&
    viewportHeightVp > 0;
}

/**
 * Q-series compact left rail width (64 vp < 840 vp, 68 vp >= 840 vp).
 */
export function computeCompactSideRailWidth(viewportWidthVp: number): number {
  return Number.isFinite(viewportWidthVp) && viewportWidthVp >= 840 ? 68 : 64;
}

/**
 * Right-hand docked sidebar width for vertical short-form comments panels
 * while reserving at least 300 vp for the primary stage.
 */
export function computeVerticalCommentsSidebarWidth(stageWidthVp: number): number {
  if (!Number.isFinite(stageWidthVp) || stageWidthVp < 560) {
    return 0;
  }
  let preferred = 252;
  if (stageWidthVp >= 1200) {
    preferred = 332;
  } else if (stageWidthVp >= 970) {
    preferred = 304;
  } else if (stageWidthVp >= 810) {
    preferred = 276;
  }
  return Math.max(240, Math.min(preferred, Math.floor(stageWidthVp - 300)));
}

/**
 * Right-hand docked sidebar width for long-form landscape detail/watch pages on tablet/PC.
 */
export function computeWatchCommentsSidebarWidth(
  stageWidthVp: number,
  stageHeightVp: number,
  isPcDevice: boolean,
  isTelevision: boolean = false
): number {
  if (isTelevision || !Number.isFinite(stageWidthVp) || !Number.isFinite(stageHeightVp)) {
    return 0;
  }
  const minHeight = isPcDevice ? 420 : 500;
  if (stageWidthVp < 680 || stageHeightVp < minHeight) {
    return 0;
  }
  return computeVerticalCommentsSidebarWidth(stageWidthVp);
}

/**
 * Clamps a split-view sidebar width into [minWidth, maxWidth] with finite-value protection.
 */
export function clampSplitSidebarWidth(
  value: number,
  minWidth: number = QLAYOUT_SPLIT_MIN_WIDTH,
  maxWidth: number = QLAYOUT_SPLIT_MAX_WIDTH
): number {
  const safeMin = Number.isFinite(minWidth) && minWidth > 0 ? minWidth : QLAYOUT_SPLIT_MIN_WIDTH;
  const safeMax = Number.isFinite(maxWidth) && maxWidth >= safeMin ? maxWidth : safeMin;
  if (!Number.isFinite(value)) {
    return Math.round(safeMin);
  }
  return Math.round(Math.min(safeMax, Math.max(safeMin, value)));
}

/**
 * Computes responsive split-view sidebar min/max bounds for a given container width,
 * preserving `minDetailWidth` (when > 0) or at least 320 vp (< 760 vp container) /
 * 380 vp (>= 760 vp container) for detail content.
 */
export function computeEffectiveSplitBounds(
  availableWidth: number,
  minWidth: number = QLAYOUT_SPLIT_MIN_WIDTH,
  maxWidth: number = QLAYOUT_SPLIT_MAX_WIDTH,
  minDetailWidth?: number
): QSplitBounds {
  const baseMin = Number.isFinite(minWidth) && minWidth > 0 ? minWidth : QLAYOUT_SPLIT_MIN_WIDTH;
  const baseMax = Number.isFinite(maxWidth) && maxWidth >= baseMin ? maxWidth : baseMin;
  const hasWidth = Number.isFinite(availableWidth) && availableWidth > 0;

  const effectiveMin = hasWidth && availableWidth < 740
    ? Math.min(baseMin, Math.floor(availableWidth * 0.40))
    : baseMin;

  if (!hasWidth) {
    return {
      minWidth: effectiveMin,
      maxWidth: Math.max(effectiveMin, baseMax)
    };
  }

  const minDetail = minDetailWidth !== undefined && Number.isFinite(minDetailWidth) && minDetailWidth > 0
    ? minDetailWidth
    : (availableWidth < 760 ? 320 : 380);
  const effectiveMax = Math.max(
    effectiveMin,
    Math.min(baseMax, Math.floor(availableWidth - minDetail))
  );
  return {
    minWidth: effectiveMin,
    maxWidth: effectiveMax
  };
}

function estimateChipWidthVp(label: string): number {
  let width = 18;
  for (let i = 0; i < label.length; i++) {
    const code = label.charCodeAt(i);
    width += (code > 0x2E7F) ? 13 : 7.5;
  }
  return Math.min(104, Math.max(42, Math.ceil(width)));
}

export function partitionFilterChips(
  chips: string[],
  selectedChip: string,
  availableWidthVp: number,
  isPcWindow: boolean = false
): QChipPartition {
  if (!Array.isArray(chips) || chips.length === 0) {
    return { inlineChips: [], overflowChips: [], selectedInOverflow: false };
  }
  const safeWidth = Number.isFinite(availableWidthVp) && availableWidthVp > 0 ? availableWidthVp : 390;
  const maxInlineCount = safeWidth >= 760 ? 5 : (safeWidth >= 520 ? 4 : 3);
  const pcReserve = isPcWindow ? 140 : 0;
  const maxPillWidth = Math.max(196, safeWidth - 76 - pcReserve);

  if (chips.length <= maxInlineCount) {
    let totalW = 6;
    for (let i = 0; i < chips.length; i++) {
      totalW += estimateChipWidthVp(chips[i]) + (i > 0 ? 2 : 0);
    }
    if (totalW <= maxPillWidth) {
      return {
        inlineChips: chips.slice(),
        overflowChips: [],
        selectedInOverflow: false
      };
    }
  }

  const dropdownReserve = 78;
  const inlineBudget = Math.max(88, maxPillWidth - dropdownReserve);
  const inlineChips: string[] = [chips[0]];
  let usedWidth = 6 + estimateChipWidthVp(chips[0]);

  for (let i = 1; i < chips.length && inlineChips.length < maxInlineCount; i++) {
    const nextWidth = estimateChipWidthVp(chips[i]) + 2;
    if (usedWidth + nextWidth > inlineBudget) {
      break;
    }
    inlineChips.push(chips[i]);
    usedWidth += nextWidth;
  }

  const overflowChips = chips.slice(inlineChips.length);
  const selectedInOverflow = Boolean(selectedChip) && overflowChips.includes(selectedChip);
  return {
    inlineChips: inlineChips,
    overflowChips: overflowChips,
    selectedInOverflow: selectedInOverflow
  };
}

export function computeFeedGridColumns(
  gridWidthVp: number,
  preferredCardWidthVp: number = QLAYOUT_DEFAULT_FEED_CARD_WIDTH,
  minColumns: number = 2
): number {
  const safeMin = Math.max(1, Math.floor(minColumns));
  if (!Number.isFinite(gridWidthVp) || gridWidthVp <= 0) {
    return safeMin;
  }
  const preferred = Number.isFinite(preferredCardWidthVp) && preferredCardWidthVp > 0
    ? Math.max(QLAYOUT_MIN_FEED_CARD_WIDTH, Math.min(QLAYOUT_MAX_FEED_CARD_WIDTH, preferredCardWidthVp))
    : QLAYOUT_DEFAULT_FEED_CARD_WIDTH;
  const stride = preferred + QLAYOUT_FEED_GRID_GAP;
  return Math.max(safeMin, Math.ceil((gridWidthVp + QLAYOUT_FEED_GRID_GAP) / stride));
}

export function computeResizedFeedCardWidth(
  gridWidthVp: number,
  currentColumns: number,
  pinchScale: number,
  minColumns: number = 2
): number | undefined {
  if (!Number.isFinite(gridWidthVp) || gridWidthVp <= 0 || !Number.isFinite(pinchScale)) {
    return undefined;
  }
  if (pinchScale > 0.88 && pinchScale < 1.12) {
    return undefined;
  }
  const safeMin = Math.max(1, Math.floor(minColumns));
  const targetColumns = currentColumns + (pinchScale >= 1.12 ? -1 : 1);
  if (targetColumns < safeMin) {
    return undefined;
  }
  const cardWidth = (gridWidthVp - (targetColumns - 1) * QLAYOUT_FEED_GRID_GAP) / targetColumns;
  if (cardWidth >= QLAYOUT_MIN_FEED_CARD_WIDTH && cardWidth <= QLAYOUT_MAX_FEED_CARD_WIDTH) {
    return Math.ceil(cardWidth);
  }
  return undefined;
}

export function computeFloatingRailMetrics(
  showLabels: boolean,
  compactLandscape: boolean,
  upperCount: number = QLAYOUT_FLOATING_UPPER_ITEM_COUNT,
  lowerCount: number = QLAYOUT_FLOATING_LOWER_ITEM_COUNT
): QFloatingRailMetrics {
  const safeUpper = Number.isFinite(upperCount) && upperCount > 0
    ? Math.round(upperCount)
    : QLAYOUT_FLOATING_UPPER_ITEM_COUNT;
  const safeLower = Number.isFinite(lowerCount) && lowerCount > 0
    ? Math.round(lowerCount)
    : QLAYOUT_FLOATING_LOWER_ITEM_COUNT;
  const upperGaps = Math.max(0, safeUpper - 1) * 2;
  const lowerGaps = Math.max(0, safeLower - 1) * 2;

  if (compactLandscape) {
    const pillWidth = 46;
    const upperItemHeight = 36;
    const lowerItemHeight = 34;
    return {
      pillWidth: pillWidth,
      outerWidth: pillWidth + 8,
      fixedStripWidth: pillWidth + 20,
      pillRadius: 23,
      itemWidth: 40,
      upperItemHeight: upperItemHeight,
      lowerItemHeight: lowerItemHeight,
      itemRadius: 16,
      iconSize: 18,
      topRailHeight: safeUpper * upperItemHeight + upperGaps + 12 + 10,
      bottomRailHeight: safeLower * lowerItemHeight + lowerGaps + 12 + 10
    };
  }

  if (showLabels) {
    const pillWidth = 58;
    const upperItemHeight = 46;
    const lowerItemHeight = 42;
    return {
      pillWidth: pillWidth,
      outerWidth: pillWidth + 8,
      fixedStripWidth: pillWidth + 20,
      pillRadius: 24,
      itemWidth: pillWidth - 6,
      upperItemHeight: upperItemHeight,
      lowerItemHeight: lowerItemHeight,
      itemRadius: 17,
      iconSize: 19,
      topRailHeight: safeUpper * upperItemHeight + upperGaps + 12 + 10,
      bottomRailHeight: safeLower * lowerItemHeight + lowerGaps + 12 + 10
    };
  }

  const pillWidth = 52;
  const itemHeight = 42;
  return {
    pillWidth: pillWidth,
    outerWidth: pillWidth + 8,
    fixedStripWidth: pillWidth + 20,
    pillRadius: 26,
    itemWidth: pillWidth - 6,
    upperItemHeight: itemHeight,
    lowerItemHeight: itemHeight,
    itemRadius: 21,
    iconSize: 21,
    topRailHeight: safeUpper * itemHeight + upperGaps + 12 + 10,
    bottomRailHeight: safeLower * itemHeight + lowerGaps + 12 + 10
  };
}

export function shouldUseFloatingTabletRail(splitMode: boolean, isPcDevice: boolean): boolean {
  return splitMode && !isPcDevice;
}

export function effectiveDockedLeftRailWidth(
  splitMode: boolean,
  isPcDevice: boolean,
  pcSidebarWidthVp: number,
  tabletRailMode: QFloatingRailMode,
  tabletFixedStripWidthVp: number
): number {
  if (!splitMode) {
    return 0;
  }
  if (isPcDevice) {
    return Number.isFinite(pcSidebarWidthVp) && pcSidebarWidthVp > 0 ? pcSidebarWidthVp : 204;
  }
  if (tabletRailMode === 'fixed') {
    return Number.isFinite(tabletFixedStripWidthVp) && tabletFixedStripWidthVp > 0
      ? tabletFixedStripWidthVp
      : 72;
  }
  return 0;
}

/**
 * Unified floating bottom-dock / tablet-side-rail geometry calculator across Phone, Foldable, Tablet, PC & TV.
 */
export function computeFloatingRailGeometry(input: QFloatingRailGeometryInput): QFloatingRailGeometry {
  const isTv = input.isTelevision === true;
  const isPc = input.isPcDevice === true;
  const showLabels = input.showLabels !== false;
  const railMode: QFloatingRailMode = input.railMode ?? 'fixed';
  const upperCount = input.upperItemCount ?? QLAYOUT_FLOATING_UPPER_ITEM_COUNT;
  const lowerCount = input.lowerItemCount ?? QLAYOUT_FLOATING_LOWER_ITEM_COUNT;
  const pcSidebarW = input.pcSidebarWidthVp ?? 204;
  const rawBottomInset = input.bottomInsetVp !== undefined ? input.bottomInsetVp : 0;
  const safeBottomInset = Number.isFinite(rawBottomInset) && rawBottomInset >= 0
    ? rawBottomInset
    : 0;

  const splitMode = shouldUseSideRail(input.viewportWidthVp, input.viewportHeightVp, isTv);
  const compactLandscape = splitMode &&
    Number.isFinite(input.viewportHeightVp) &&
    input.viewportHeightVp > 0 &&
    input.viewportHeightVp < 500;
  const metrics = computeFloatingRailMetrics(showLabels, compactLandscape, upperCount, lowerCount);
  const useFloatingTablet = shouldUseFloatingTabletRail(splitMode, isPc);
  const dockedLeftWidth = effectiveDockedLeftRailWidth(
    splitMode,
    isPc,
    pcSidebarW,
    railMode,
    metrics.fixedStripWidth
  );

  const safeViewportW = Number.isFinite(input.viewportWidthVp) && input.viewportWidthVp > 0
    ? input.viewportWidthVp
    : 390;
  const preferredBottomWidth = showLabels ? 324 : 244;
  const bottomBarWidth = Math.max(208, Math.min(preferredBottomWidth, Math.floor(safeViewportW - 24)));
  const bottomBarHeight = 54;
  const bottomBarMargin = 8 + safeBottomInset;

  let placement: 'bottom' | 'side' | 'none' = 'bottom';
  if (isTv) {
    placement = 'none';
  } else if (splitMode) {
    placement = 'side';
  }

  return {
    placement: placement,
    useFloatingTabletRail: useFloatingTablet,
    compactLandscape: compactLandscape,
    dockedLeftWidth: dockedLeftWidth,
    pillWidth: metrics.pillWidth,
    outerWidth: metrics.outerWidth,
    fixedStripWidth: metrics.fixedStripWidth,
    pillRadius: metrics.pillRadius,
    itemWidth: metrics.itemWidth,
    upperItemHeight: metrics.upperItemHeight,
    lowerItemHeight: metrics.lowerItemHeight,
    itemRadius: metrics.itemRadius,
    iconSize: metrics.iconSize,
    topRailHeight: metrics.topRailHeight,
    bottomRailHeight: metrics.bottomRailHeight,
    bottomBarWidth: bottomBarWidth,
    bottomBarHeight: bottomBarHeight,
    bottomBarMargin: bottomBarMargin
  };
}

/**
 * Vertical swipe tracker for auto-hide floating tablet rail (ignores horizontal drags).
 */
export class QFloatingRailSwipeTracker {
  private active: boolean = false;
  private startX: number = 0;
  private startY: number = 0;
  private lastY: number = 0;
  private gestureDir: number = 0;
  private emittedShowDuringGesture: boolean = false;

  reset(): void {
    this.active = false;
    this.startX = 0;
    this.startY = 0;
    this.lastY = 0;
    this.gestureDir = 0;
    this.emittedShowDuringGesture = false;
  }

  onDown(x: number, y: number): void {
    this.active = true;
    this.startX = x;
    this.startY = y;
    this.lastY = y;
    this.gestureDir = 0;
    this.emittedShowDuringGesture = false;
  }

  onMove(x: number, y: number): QFloatingRailSwipeAction {
    if (!this.active) {
      return 'none';
    }
    const stepDy = y - this.lastY;
    this.lastY = y;
    if (this.gestureDir !== 0) {
      if ((this.gestureDir > 0 && stepDy < -DIRECTION_REVERSAL_EPS_VP) ||
          (this.gestureDir < 0 && stepDy > DIRECTION_REVERSAL_EPS_VP)) {
        this.startX = x;
        this.startY = y;
        this.gestureDir = 0;
      }
    }
    const dx = x - this.startX;
    const dy = y - this.startY;
    const absDx = Math.abs(dx);
    const absDy = Math.abs(dy);
    if (absDy < QLAYOUT_FLOATING_RAIL_SWIPE_THRESHOLD_VP) {
      return 'none';
    }
    if (absDy < absDx * QLAYOUT_FLOATING_RAIL_VERTICAL_DOMINANCE) {
      return 'none';
    }
    if (dy < 0) {
      this.gestureDir = -1;
      this.emittedShowDuringGesture = false;
      this.startX = x;
      this.startY = y;
      return 'hide';
    }
    this.gestureDir = 1;
    this.emittedShowDuringGesture = true;
    this.startX = x;
    this.startY = y;
    return 'show';
  }

  onUpOrCancel(): QFloatingRailTouchEndAction {
    const shouldArm = this.active && this.emittedShowDuringGesture;
    this.reset();
    return shouldArm ? 'arm_timer' : 'none';
  }
}
