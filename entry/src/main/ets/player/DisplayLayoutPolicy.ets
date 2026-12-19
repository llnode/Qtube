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
const SIDE_RAIL_MIN_WIDTH_VP = 720;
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

export function shouldUseSideRail(viewportWidthVp: number, viewportHeightVp: number, isTelevision: boolean): boolean {
  return !isTelevision &&
    viewportWidthVp >= SIDE_RAIL_MIN_WIDTH_VP &&
    viewportHeightVp > 0 &&
    viewportWidthVp > viewportHeightVp;
}

/**
 * Matches Qwitter's icon-only tablet left rail width (64vp < 840vp, 68vp >= 840vp).
 */
export function computeCompactSideRailWidth(viewportWidthVp: number): number {
  return Number.isFinite(viewportWidthVp) && viewportWidthVp >= 840 ? 68 : 64;
}

/**
 * Computes the right-hand Shorts comments sidebar width for tablet/PC wide layouts,
 * always reserving at least 300vp for the Shorts video playback stage.
 */
export function computeShortsCommentsSidebarWidth(stageWidthVp: number): number {
  if (!Number.isFinite(stageWidthVp) || stageWidthVp < 560) {
    return 0;
  }
  let preferred = 290;
  if (stageWidthVp >= 1160) {
    preferred = 380;
  } else if (stageWidthVp >= 960) {
    preferred = 350;
  } else if (stageWidthVp >= 800) {
    preferred = 320;
  }
  return Math.max(260, Math.min(preferred, Math.floor(stageWidthVp - 300)));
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
