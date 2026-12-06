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
const PROJECTED_DISPLAY_NAME_PATTERN = /superlauncher|hicar|carlink|smartscreen|cast|mirror|projection/i;
const VIDEO_ID_PATTERN = /^[A-Za-z0-9_-]{11}$/;

export const CONTINUE_KEY_VIDEO_ID = 'qflickContinueVideoId';
export const CONTINUE_KEY_TITLE = 'qflickContinueTitle';
export const CONTINUE_KEY_KIDS = 'qflickContinueKids';
export const CONTINUE_KEY_SHORTS = 'qflickContinueShorts';
export const CONTINUE_KEY_POSITION = 'qflickContinuePosition';

export function isProjectedDisplayName(name?: string): boolean {
  return typeof name === 'string' && name.length > 0 && PROJECTED_DISPLAY_NAME_PATTERN.test(name);
}

export function hasActiveMirrorOrExternalDisplay(
  displays: DisplaySnapshotInfo[],
  _defaultDisplayId: number
): boolean {
  // Only return true when another ON display is MIRRORING the current phone screen (e.g. TV wireless mirror,
  // sourceMode === 2). Ignore OFF/DOZE/UNKNOWN/SUSPENDED displays and independent virtual/extended displays
  // (e.g. SuperLauncher with sourceMode === 4) so the built-in phone screen is not forced to rotate before
  // the window actually moves onto that display.
  for (let i = 0; i < displays.length; i++) {
    const item = displays[i];
    if (item.state !== DISPLAY_STATE_ON) {
      continue;
    }
    if (item.sourceMode === DISPLAY_SOURCE_MIRROR) {
      return true;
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
