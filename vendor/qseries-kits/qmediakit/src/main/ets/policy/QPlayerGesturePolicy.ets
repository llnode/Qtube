// @qseries/qmediakit — Player Gesture Policy & Swipe/Tap Conflict Guard.
// Unifies double-tap seek zones, left brightness / right volume vertical drags,
// and vertical-feed swipe-vs-tap ghost-tap suppression (500 ms post-switch cooldown + touch drift guard).
// URL validation utilities live in @qseries/qnetworkkit (QUrlUtils).

export type QVerticalGestureSide = 'none' | 'brightness' | 'volume' | 'fullscreen';
export type QDoubleTapSeekSide = 'none' | 'back' | 'forward';
export type QSpeedHoldZone = 'none' | 'left' | 'right';

export interface QSpeedHoldReserves {
  topReserve: number;
  bottomReserve: number;
}

export const SIDE_SPEED_HOLD_EDGE_RATIO: number = 0.28;
export const SIDE_SPEED_HOLD_DURATION_MS: number = 300;
export const SIDE_SPEED_HOLD_RATE: number = 2.0;

export const QMEDIA_LEFT_BRIGHTNESS_ZONE_RATIO = 0.25;
export const QMEDIA_RIGHT_VOLUME_ZONE_RATIO = 0.75;
export const QMEDIA_DOUBLE_TAP_SEEK_SECONDS = 10;
export const QMEDIA_DOUBLE_TAP_BACK_ZONE_RATIO = 0.38;
export const QMEDIA_DOUBLE_TAP_FORWARD_ZONE_RATIO = 0.62;
export const QMEDIA_MIN_WINDOW_BRIGHTNESS = 0.01;
export const QMEDIA_MAX_WINDOW_BRIGHTNESS = 1.0;
export const QMEDIA_DEFAULT_BRIGHTNESS_START = 0.5;
export const QMEDIA_DEFAULT_SWIPE_COOLDOWN_MS = 500;
export const QMEDIA_DEFAULT_TAP_SLOP_VP = 10;

export function classifyDoubleTapSeekZone(
  localX: number,
  width: number,
  localY: number = Number.NaN,
  height: number = 0,
  controlsVisible: boolean = false,
  fullscreen: boolean = false
): QDoubleTapSeekSide {
  if (!Number.isFinite(localX) || !Number.isFinite(width) || width <= 0) {
    return 'none';
  }
  const edgeExclusion = width > 160 ? 20 : 0;
  if (edgeExclusion > 0 && (localX < edgeExclusion || localX > width - edgeExclusion)) {
    return 'none';
  }
  if (Number.isFinite(localY) && Number.isFinite(height) && height > 110) {
    const topExclusion = controlsVisible ? 52 : 24;
    const bottomExclusion = controlsVisible ? (fullscreen ? 72 : 52) : 24;
    if (localY < topExclusion || localY > height - bottomExclusion) {
      return 'none';
    }
  }
  if (localX < width * QMEDIA_DOUBLE_TAP_BACK_ZONE_RATIO) {
    return 'back';
  }
  if (localX > width * QMEDIA_DOUBLE_TAP_FORWARD_ZONE_RATIO) {
    return 'forward';
  }
  return 'none';
}

export function verticalGestureSpan(surfaceHeight: number): number {
  const height = Number.isFinite(surfaceHeight) && surfaceHeight > 0 ? surfaceHeight : 240;
  return Math.max(120, Math.min(360, height * 0.8));
}

export function classifyVerticalGestureZone(
  localX: number,
  localY: number,
  width: number,
  height: number,
  controlsVisible: boolean,
  fullscreen: boolean
): QVerticalGestureSide {
  if (!Number.isFinite(localX) || !Number.isFinite(localY) ||
    !Number.isFinite(width) || !Number.isFinite(height) ||
    width <= 0 || height <= 0) {
    return 'none';
  }
  const edgeExclusion = width > 160 ? 28 : (width > 64 ? 12 : 0);
  if (edgeExclusion > 0 && (localX < edgeExclusion || localX > width - edgeExclusion)) {
    return 'none';
  }
  if (height > 110) {
    const topExclusion = controlsVisible ? 52 : 36;
    const bottomExclusion = controlsVisible ? (fullscreen ? 72 : 52) : 32;
    if (localY < topExclusion || localY > height - bottomExclusion) {
      return 'none';
    }
  }
  if (localX < width * QMEDIA_LEFT_BRIGHTNESS_ZONE_RATIO) {
    return 'brightness';
  }
  if (localX > width * QMEDIA_RIGHT_VOLUME_ZONE_RATIO) {
    return 'volume';
  }
  return 'fullscreen';
}

export function computeBrightnessFromDrag(
  startBrightness: number,
  offsetY: number,
  surfaceHeight: number
): number {
  const base = Number.isFinite(startBrightness) && startBrightness >= 0 && startBrightness <= 1
    ? startBrightness
    : QMEDIA_DEFAULT_BRIGHTNESS_START;
  const deltaY = Number.isFinite(offsetY) ? offsetY : 0;
  const next = base + (-deltaY / verticalGestureSpan(surfaceHeight));
  const clamped = Math.max(QMEDIA_MIN_WINDOW_BRIGHTNESS, Math.min(QMEDIA_MAX_WINDOW_BRIGHTNESS, next));
  return Math.round(clamped * 100) / 100;
}

export function computeVolumeFromDrag(
  startVolume: number,
  minVolume: number,
  maxVolume: number,
  offsetY: number,
  surfaceHeight: number
): number {
  if (!Number.isFinite(minVolume) || !Number.isFinite(maxVolume) || maxVolume <= minVolume) {
    return Number.isFinite(startVolume) ? Math.max(0, Math.round(startVolume)) : 0;
  }
  const base = Math.max(minVolume, Math.min(maxVolume, Number.isFinite(startVolume) ? startVolume : minVolume));
  const deltaY = Number.isFinite(offsetY) ? offsetY : 0;
  const next = base + (-deltaY / verticalGestureSpan(surfaceHeight)) * (maxVolume - minVolume);
  return Math.round(Math.max(minVolume, Math.min(maxVolume, next)));
}

export function volumePercent(volume: number, minVolume: number, maxVolume: number): number {
  if (!Number.isFinite(minVolume) || !Number.isFinite(maxVolume) || maxVolume <= minVolume) {
    return 0;
  }
  const clamped = Math.max(minVolume, Math.min(maxVolume, Number.isFinite(volume) ? volume : minVolume));
  return Math.round(((clamped - minVolume) / (maxVolume - minVolume)) * 100);
}

/**
 * Computes vertical safe exclusion bands so side edge 2x fast-forward holds stay responsive
 * across the upper-to-lower edge while never hijacking the top toolbar or bottom scrubber.
 */
export function computeSpeedHoldReserves(
  controlsVisible: boolean,
  pcBorderless: boolean,
  topInset: number,
  bottomInset: number
): QSpeedHoldReserves {
  const safeTopInset = Number.isFinite(topInset) && topInset > 0 ? topInset : 0;
  const safeBottomInset = Number.isFinite(bottomInset) && bottomInset > 0 ? bottomInset : 0;
  if (controlsVisible) {
    return {
      topReserve: (pcBorderless ? 8 : safeTopInset + 10) + 48,
      bottomReserve: safeBottomInset + 104
    };
  }
  return {
    topReserve: pcBorderless ? 8 : safeTopInset + 16,
    bottomReserve: safeBottomInset + 24
  };
}

/**
 * Classifies whether a long-press coordinate falls inside the left or right edge
 * fast-forward zones (28% edge bands), keeping center tap/double-tap, top controls,
 * and bottom caption/scrubber controls free of accidental 2x speed holds.
 */
export function resolveSideSpeedHoldZone(
  localX: number,
  localY: number,
  viewportW: number,
  viewportH: number,
  topReserve: number = 96,
  bottomReserve: number = 140
): QSpeedHoldZone {
  if (
    !Number.isFinite(localX) ||
    !Number.isFinite(localY) ||
    !Number.isFinite(viewportW) ||
    !Number.isFinite(viewportH) ||
    viewportW <= 80 ||
    viewportH <= 120
  ) {
    return 'none';
  }
  const safeTop = Math.max(0, Number.isFinite(topReserve) ? topReserve : 0);
  const safeBottom = Math.max(0, Number.isFinite(bottomReserve) ? bottomReserve : 0);
  if (localY < safeTop || localY > viewportH - safeBottom) {
    return 'none';
  }
  if (localX >= 0 && localX <= viewportW * SIDE_SPEED_HOLD_EDGE_RATIO) {
    return 'left';
  }
  if (localX >= viewportW * (1 - SIDE_SPEED_HOLD_EDGE_RATIO) && localX <= viewportW) {
    return 'right';
  }
  return 'none';
}

/**
 * Guards vertical swipe feeds (Reels / Tiktoq / Shorts) against HarmonyOS gesture-winner
 * races where releasing a vertical drag accidentally fires a single-tap pause/play event.
 */
export class QSwipeTapGuard {
  private readonly tapSlopVp: number;
  private readonly cooldownMs: number;
  private startX: number = 0;
  private startY: number = 0;
  private movedDuringTouch: boolean = false;
  private lastSwipeAtMs: number = 0;

  constructor(tapSlopVp: number = QMEDIA_DEFAULT_TAP_SLOP_VP, cooldownMs: number = QMEDIA_DEFAULT_SWIPE_COOLDOWN_MS) {
    this.tapSlopVp = tapSlopVp > 0 ? tapSlopVp : QMEDIA_DEFAULT_TAP_SLOP_VP;
    this.cooldownMs = cooldownMs >= 0 ? cooldownMs : QMEDIA_DEFAULT_SWIPE_COOLDOWN_MS;
  }

  onTouchDown(x: number, y: number): void {
    this.startX = x;
    this.startY = y;
    this.movedDuringTouch = false;
  }

  onTouchMove(x: number, y: number): void {
    const dx = Math.abs(x - this.startX);
    const dy = Math.abs(y - this.startY);
    if (dx > this.tapSlopVp || dy > this.tapSlopVp) {
      this.movedDuringTouch = true;
    }
  }

  markPageSwitched(nowMs: number = Date.now()): void {
    this.lastSwipeAtMs = nowMs;
    this.movedDuringTouch = true;
  }

  shouldAllowTap(nowMs: number = Date.now()): boolean {
    if (this.movedDuringTouch) return false;
    if (this.lastSwipeAtMs > 0 && (nowMs - this.lastSwipeAtMs) < this.cooldownMs) {
      return false;
    }
    return true;
  }
}
