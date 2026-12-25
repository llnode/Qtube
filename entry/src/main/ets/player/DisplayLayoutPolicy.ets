export type BrowseOrientationKind =
  'unchanged' |
  'follow_desktop' |
  'landscape' |
  'auto_rotation_unspecified' |
  'auto_rotation_landscape' |
  'auto_rotation_restricted';

export type BigScreenOverride = 'auto' | 'landscape' | 'portrait';

export interface DisplaySnapshotInfo {
  id: number;
  name?: string;
  width: number;
  height: number;
  state: number;
  sourceMode?: number;
}

export interface DisplayPolicyInput {
  deviceType: string;
  displayWidthVp: number;
  displayHeightVp: number;
  windowWidthVp: number;
  windowHeightVp: number;
  isExternalDisplay: boolean;
  isFloatingWindow: boolean;
  hasMirrorOrExternalDisplay?: boolean;
  manualOverride?: BigScreenOverride;
}

export interface DisplayPolicyDecision {
  bigLandscapeDisplay: boolean;
  forcedLandscapeActive: boolean;
  enableLandscapeMultiWindow: boolean;
  browseOrientation: BrowseOrientationKind;
  shouldAutoMaximize: boolean;
}

export interface ContinueWatchPayload {
  id: string;
  title: string;
  kids: boolean;
  shorts: boolean;
  startPosition: number;
}

const BIG_LANDSCAPE_MIN_WIDTH_VP = 720;
const SIDE_RAIL_MIN_WIDTH_VP = 640;
const AUTO_MAXIMIZE_COVERAGE_RATIO = 0.8;
const AUTO_MAXIMIZE_HEIGHT_COVERAGE_RATIO = 0.85;
const DISPLAY_STATE_ON = 2;
const DISPLAY_SOURCE_MIRROR = 2;
const EXTERNAL_MIRROR_MIN_WIDTH_PX = 1280;
const PROJECTED_DISPLAY_NAME_PATTERN = /superlauncher|hicar|carlink|smartscreen|cast|projection/i;
const SCREEN_CAPTURE_DISPLAY_NAME_PATTERN = /screenrecord|screen_?record|screencap|screen_?capture|avscreencapture|screenshot|scrcpy|record_?screen/i;
const VIDEO_ID_PATTERN = /^[A-Za-z0-9_-]{11}$/;

export const CONTINUE_KEY_VIDEO_ID = 'qflickContinueVideoId';
export const CONTINUE_KEY_TITLE = 'qflickContinueTitle';
export const CONTINUE_KEY_KIDS = 'qflickContinueKids';
export const CONTINUE_KEY_SHORTS = 'qflickContinueShorts';
export const CONTINUE_KEY_POSITION = 'qflickContinuePosition';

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

export function hasActiveMirrorOrExternalDisplay(
  displays: DisplaySnapshotInfo[],
  defaultDisplayId: number,
  screenCapturedByRecorder: boolean = false
): boolean {
  // Never force-rotate the built-in phone screen while system screen recording / screen capture is active.
  if (screenCapturedByRecorder) {
    return false;
  }
  // On HarmonyOS, starting system screen recording or screenshot capture flips the built-in primary display
  // (id === 0 / defaultDisplayId) to sourceMode === MIRROR (2), or creates a virtual capture display.
  // Only return true when a real secondary external mirror display (non-capture, projected or landscape >= 1280px)
  // is ON; SuperLauncher / HiCar / Carlink move the window to an external displayId handled by isExternalDisplay.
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

export function evaluateDisplayPolicy(input: DisplayPolicyInput): DisplayPolicyDecision {
  const device = input.deviceType || 'phone';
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
  const isLargeDevice = device === 'tablet' || device === '2in1';
  const isWideLandscapeDisplay = input.displayWidthVp >= BIG_LANDSCAPE_MIN_WIDTH_VP &&
    input.displayHeightVp > 0 && input.displayWidthVp > input.displayHeightVp;
  const isExternalWide = input.isExternalDisplay &&
    input.displayWidthVp >= 600 && input.displayHeightVp > 0 && input.displayWidthVp >= input.displayHeightVp;

  const manualOverride: BigScreenOverride = input.manualOverride ?? 'auto';
  const hasMirrorOrExternal = input.hasMirrorOrExternalDisplay === true;
  // On phones, both wireless mirror displays (e.g. TV) and virtual external displays (e.g. SuperLauncher)
  // default to portrait phone bounds unless the app requests landscape.
  const forcedLandscapeActive = manualOverride === 'landscape' ||
    (manualOverride === 'auto' && (input.isExternalDisplay || hasMirrorOrExternal) && !isCar && !isLargeDevice);

  const bigLandscapeDisplay = isCar || isWideLandscapeDisplay || isExternalWide || forcedLandscapeActive || input.isExternalDisplay;

  let browseOrientation: BrowseOrientationKind = 'unchanged';
  if (forcedLandscapeActive) {
    // External/virtual projected displays (SuperLauncher / HiCar / Carlink) often run with the phone screen off
    // and motion sensors disabled, and SuperLauncher only triggers ResizeVirtualScreen to landscape for explicit
    // window.Orientation.LANDSCAPE (not sensor-driven AUTO_ROTATION_LANDSCAPE).
    browseOrientation = input.isExternalDisplay ? 'landscape' : 'auto_rotation_landscape';
  } else if (manualOverride === 'portrait') {
    browseOrientation = 'follow_desktop';
  } else if (isCar) {
    browseOrientation = 'follow_desktop';
  } else if (isExternalWide) {
    browseOrientation = 'auto_rotation_unspecified';
  } else if (isLargeDevice) {
    browseOrientation = 'follow_desktop';
  } else {
    // On phones/foldables, follow_desktop stays locked to portrait; auto_rotation_restricted
    // enables sensor auto-rotation while still respecting the system Control Center rotation lock.
    browseOrientation = 'auto_rotation_restricted';
  }

  const enableLandscapeMultiWindow = bigLandscapeDisplay || isLargeDevice;
  const widthUnderutilized = input.windowWidthVp > 0 && input.displayWidthVp > 0 &&
    input.windowWidthVp < input.displayWidthVp * AUTO_MAXIMIZE_COVERAGE_RATIO;
  const heightUnderutilized = input.windowHeightVp > 0 && input.displayHeightVp > 0 &&
    input.windowHeightVp < input.displayHeightVp * AUTO_MAXIMIZE_HEIGHT_COVERAGE_RATIO;
  const windowSmallerThanDisplay = widthUnderutilized || heightUnderutilized;
  const shouldAutoMaximize = input.isFloatingWindow && (isCar || input.isExternalDisplay) && windowSmallerThanDisplay;

  return {
    bigLandscapeDisplay,
    forcedLandscapeActive,
    enableLandscapeMultiWindow,
    browseOrientation,
    shouldAutoMaximize
  };
}

/**
 * Matches Qwitter's tablet/foldable/PC left side rail threshold (>= 640vp, independent of
 * portrait vs landscape aspect so near-square foldables never oscillate when safe areas toggle).
 */
export function shouldUseSideRail(viewportWidthVp: number, viewportHeightVp: number, isTelevision: boolean): boolean {
  return !isTelevision &&
    Number.isFinite(viewportWidthVp) &&
    Number.isFinite(viewportHeightVp) &&
    viewportWidthVp >= SIDE_RAIL_MIN_WIDTH_VP &&
    viewportHeightVp > 0;
}

/**
 * Matches Qwitter's icon-only tablet left rail width (64vp < 840vp, 68vp >= 840vp).
 */
export function computeCompactSideRailWidth(viewportWidthVp: number): number {
  return Number.isFinite(viewportWidthVp) && viewportWidthVp >= 840 ? 68 : 64;
}

/**
 * Computes the right-hand Shorts comments sidebar width for tablet/PC wide layouts,
 * aligned with Qgram's compact wide comments panel widths (252 / 276 / 304 / 332vp)
 * while always reserving at least 300vp for the Shorts video playback stage.
 */
export function computeShortsCommentsSidebarWidth(stageWidthVp: number): number {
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
 * Computes the right-hand docked comments sidebar width for regular (non-Shorts) videos
 * on unfolded tablets/foldables and PC windows, matching Shorts comments sidebar proportions.
 * Requires >= 680vp width and tall enough viewport (>= 500vp on tablet/foldable, >= 420vp on PC)
 * so landscape phones remain unaffected.
 */
export function computeWatchCommentsSidebarWidth(
  stageWidthVp: number,
  stageHeightVp: number,
  isPcDevice: boolean,
  isTelevision: boolean
): number {
  if (isTelevision || !Number.isFinite(stageWidthVp) || !Number.isFinite(stageHeightVp)) {
    return 0;
  }
  const minHeight = isPcDevice ? 420 : 500;
  if (stageWidthVp < 680 || stageHeightVp < minHeight) {
    return 0;
  }
  return computeShortsCommentsSidebarWidth(stageWidthVp);
}

export interface HomeChipPartition {
  inlineChips: string[];
  overflowChips: string[];
  selectedInOverflow: boolean;
}

function estimateHomeChipWidthVp(label: string): number {
  let width = 18;
  for (let i = 0; i < label.length; i++) {
    const code = label.charCodeAt(i);
    width += (code > 0x2E7F) ? 13 : 7.5;
  }
  return Math.min(104, Math.max(42, Math.ceil(width)));
}

/**
 * Partitions YouTube Home filter chips (e.g. All / News / Music / ...) into a compact
 * TiktoQ-style segmented pill group (primary inline chips + overflow category popover).
 */
export function partitionHomeFilterChips(
  chips: string[],
  selectedChip: string,
  availableWidthVp: number,
  isPcWindow: boolean = false
): HomeChipPartition {
  if (!Array.isArray(chips) || chips.length === 0) {
    return { inlineChips: [], overflowChips: [], selectedInOverflow: false };
  }
  const safeWidth = Number.isFinite(availableWidthVp) && availableWidthVp > 0 ? availableWidthVp : 390;
  const maxInlineCount = safeWidth >= 760 ? 5 : (safeWidth >= 520 ? 4 : 3);
  const pcReserve = isPcWindow ? 140 : 0;
  // Reserve left/right header padding (28), right search capsule (36), and center gap (12).
  const maxPillWidth = Math.max(196, safeWidth - 76 - pcReserve);

  // If every chip fits cleanly inside the inline cap and pill width budget, skip the overflow menu.
  if (chips.length <= maxInlineCount) {
    let totalW = 6;
    for (let i = 0; i < chips.length; i++) {
      totalW += estimateHomeChipWidthVp(chips[i]) + (i > 0 ? 2 : 0);
    }
    if (totalW <= maxPillWidth) {
      return {
        inlineChips: chips.slice(),
        overflowChips: [],
        selectedInOverflow: false
      };
    }
  }

  // Reserve room for the trailing dropdown button ("分类 ▾" or selected overflow chip label + chevron).
  const dropdownReserve = 78;
  const inlineBudget = Math.max(88, maxPillWidth - dropdownReserve);
  const inlineChips: string[] = [chips[0]];
  let usedWidth = 6 + estimateHomeChipWidthVp(chips[0]);

  for (let i = 1; i < chips.length && inlineChips.length < maxInlineCount; i++) {
    const nextWidth = estimateHomeChipWidthVp(chips[i]) + 2;
    if (usedWidth + nextWidth > inlineBudget) {
      break;
    }
    inlineChips.push(chips[i]);
    usedWidth += nextWidth;
  }

  const overflowChips = chips.slice(inlineChips.length);
  const selectedInOverflow = Boolean(selectedChip) && overflowChips.includes(selectedChip);
  return {
    inlineChips,
    overflowChips,
    selectedInOverflow
  };
}

export const FEED_GRID_INSET = 14;
export const FEED_GRID_GAP = 10;
export const DEFAULT_FEED_CARD_WIDTH = 220;
export const MIN_FEED_CARD_WIDTH = 128;
export const MAX_FEED_CARD_WIDTH = 292;

/**
 * Computes responsive 16:9 video feed grid column count shared by Home and Subscriptions,
 * guaranteeing identical card sizes across phone, unfolded foldable, tablet, and PC.
 */
export function computeFeedGridColumns(
  gridWidthVp: number,
  preferredCardWidthVp: number = DEFAULT_FEED_CARD_WIDTH,
  minColumns: number = 2
): number {
  const safeMin = Math.max(1, Math.floor(minColumns));
  if (!Number.isFinite(gridWidthVp) || gridWidthVp <= 0) {
    return safeMin;
  }
  const preferred = Number.isFinite(preferredCardWidthVp) && preferredCardWidthVp > 0
    ? Math.max(MIN_FEED_CARD_WIDTH, Math.min(MAX_FEED_CARD_WIDTH, preferredCardWidthVp))
    : DEFAULT_FEED_CARD_WIDTH;
  const stride = preferred + FEED_GRID_GAP;
  return Math.max(safeMin, Math.ceil((gridWidthVp + FEED_GRID_GAP) / stride));
}

/**
 * Computes the updated preferred card width after a 2-finger pinch gesture on Home/Subscriptions.
 * Returns undefined when the pinch scale is within deadzone or hits min/max card width bounds.
 */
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
  const cardWidth = (gridWidthVp - (targetColumns - 1) * FEED_GRID_GAP) / targetColumns;
  if (cardWidth >= MIN_FEED_CARD_WIDTH && cardWidth <= MAX_FEED_CARD_WIDTH) {
    return Math.ceil(cardWidth);
  }
  return undefined;
}

export type FullscreenOrientationKind =
  'unchanged' |
  'landscape' |
  'auto_rotation_landscape' |
  'portrait';

export interface FullscreenOrientationInput {
  deviceType: string;
  isExternalDisplay: boolean;
  isFoldableExpanded: boolean;
  windowWidthVp: number;
  windowHeightVp: number;
  isShortsPortrait: boolean;
  manualOverride?: BigScreenOverride;
}

const FOLDABLE_OR_LARGE_MIN_SHORT_SIDE_VP = 600;
const FOLDABLE_OR_LARGE_MIN_WIDTH_VP = 640;
const FOLDABLE_OR_LARGE_MIN_HEIGHT_VP = 500;

/**
 * Resolves whether entering Watch fullscreen should lock/rotate window orientation.
 * - External projected displays (SuperLauncher / HiCar) keep explicit LANDSCAPE.
 * - TV and car remain unchanged.
 * - Tablets, 2in1 PCs, unfolded foldables (e.g. Mate X8), and large near-square windows
 *   stay unchanged so fullscreen goes immersive without jarring forced rotation.
 * - Regular/folded portrait phones keep portrait for vertical Shorts and auto-rotation
 *   landscape for regular/horizontal videos.
 */
export function resolveFullscreenOrientation(input: FullscreenOrientationInput): FullscreenOrientationKind {
  const device = input.deviceType || 'phone';
  if (device === 'tv' || device === 'car') {
    return 'unchanged';
  }
  if (input.isExternalDisplay) {
    return 'landscape';
  }
  if (input.manualOverride === 'landscape') {
    return 'auto_rotation_landscape';
  }
  const w = Number.isFinite(input.windowWidthVp) && input.windowWidthVp > 0 ? input.windowWidthVp : 0;
  const h = Number.isFinite(input.windowHeightVp) && input.windowHeightVp > 0 ? input.windowHeightVp : 0;
  const minSide = w > 0 && h > 0 ? Math.min(w, h) : 0;
  const isLargeWindow = minSide >= FOLDABLE_OR_LARGE_MIN_SHORT_SIDE_VP ||
    (w >= FOLDABLE_OR_LARGE_MIN_WIDTH_VP && h >= FOLDABLE_OR_LARGE_MIN_HEIGHT_VP);
  if (device === 'tablet' || device === '2in1' || input.isFoldableExpanded || isLargeWindow) {
    return 'unchanged';
  }
  if (input.isShortsPortrait) {
    return 'portrait';
  }
  return 'auto_rotation_landscape';
}

export function parseContinuePayload(params?: Record<string, Object>): ContinueWatchPayload | undefined {
  if (!params) {
    return undefined;
  }
  const rawId = params[CONTINUE_KEY_VIDEO_ID];
  if (typeof rawId !== 'string' || !VIDEO_ID_PATTERN.test(rawId)) {
    return undefined;
  }
  const rawTitle = params[CONTINUE_KEY_TITLE];
  const rawKids = params[CONTINUE_KEY_KIDS];
  const rawShorts = params[CONTINUE_KEY_SHORTS];
  const rawPosition = params[CONTINUE_KEY_POSITION];
  const parsedPos = typeof rawPosition === 'number' && Number.isFinite(rawPosition) && rawPosition > 0 ?
    Math.floor(rawPosition) : 0;
  return {
    id: rawId,
    title: typeof rawTitle === 'string' && rawTitle.length > 0 ? rawTitle : 'YouTube',
    kids: rawKids === true,
    shorts: rawShorts === true,
    startPosition: parsedPos
  };
}
