export type VerticalGestureSide = 'none' | 'brightness' | 'volume' | 'fullscreen';
export type DoubleTapSeekSide = 'none' | 'back' | 'forward';

export const LEFT_BRIGHTNESS_ZONE_RATIO = 0.25;
export const RIGHT_VOLUME_ZONE_RATIO = 0.75;
export const DOUBLE_TAP_SEEK_SECONDS = 10;
export const DOUBLE_TAP_BACK_ZONE_RATIO = 0.38;
export const DOUBLE_TAP_FORWARD_ZONE_RATIO = 0.62;

export function classifyDoubleTapSeekZone(
  localX: number,
  width: number,
  localY: number = Number.NaN,
  height: number = 0,
  controlsVisible: boolean = false,
  fullscreen: boolean = false
): DoubleTapSeekSide {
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
  if (localX < width * DOUBLE_TAP_BACK_ZONE_RATIO) {
    return 'back';
  }
  if (localX > width * DOUBLE_TAP_FORWARD_ZONE_RATIO) {
    return 'forward';
  }
  return 'none';
}

export const MIN_WINDOW_BRIGHTNESS = 0.01;
export const MAX_WINDOW_BRIGHTNESS = 1.0;
export const DEFAULT_BRIGHTNESS_START = 0.5;
export const DEFAULT_BROWSER_URL = 'https://www.youtube.com/';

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
): VerticalGestureSide {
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
  if (localX < width * LEFT_BRIGHTNESS_ZONE_RATIO) {
    return 'brightness';
  }
  if (localX > width * RIGHT_VOLUME_ZONE_RATIO) {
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
    : DEFAULT_BRIGHTNESS_START;
  const deltaY = Number.isFinite(offsetY) ? offsetY : 0;
  const next = base + (-deltaY / verticalGestureSpan(surfaceHeight));
  const clamped = Math.max(MIN_WINDOW_BRIGHTNESS, Math.min(MAX_WINDOW_BRIGHTNESS, next));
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

export function resolveSafeBrowserUrl(rawUrl: string): string {
  const trimmed = (rawUrl || '').trim();
  if (!trimmed) {
    return DEFAULT_BROWSER_URL;
  }
  const match = trimmed.match(/^(https?):\/\/([^/?#\s]+)/i);
  if (!match || !match[2]) {
    return DEFAULT_BROWSER_URL;
  }
  return trimmed;
}

export function youtubeBrowserUrlForVideo(videoId: string, isShorts: boolean): string {
  const id = (videoId || '').trim();
  if (!/^[A-Za-z0-9_-]{11}$/.test(id)) {
    return DEFAULT_BROWSER_URL;
  }
  return isShorts
    ? 'https://www.youtube.com/shorts/' + id
    : 'https://www.youtube.com/watch?v=' + id;
}

export function displayHostFromUrl(rawUrl: string): string {
  const match = (rawUrl || '').trim().match(/^https?:\/\/([^/?#:\s]+)/i);
  return match && match[1] ? match[1] : 'youtube.com';
}
