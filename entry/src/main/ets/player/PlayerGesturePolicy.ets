import type {
  QDoubleTapSeekSide,
  QVerticalGestureSide
} from '@qseries/qmediakit';
import {
  QMEDIA_DEFAULT_BRIGHTNESS_START,
  QMEDIA_DOUBLE_TAP_BACK_ZONE_RATIO,
  QMEDIA_DOUBLE_TAP_FORWARD_ZONE_RATIO,
  QMEDIA_DOUBLE_TAP_SEEK_SECONDS,
  QMEDIA_LEFT_BRIGHTNESS_ZONE_RATIO,
  QMEDIA_MAX_WINDOW_BRIGHTNESS,
  QMEDIA_MIN_WINDOW_BRIGHTNESS,
  QMEDIA_RIGHT_VOLUME_ZONE_RATIO
} from '@qseries/qmediakit';

export {
  classifyDoubleTapSeekZone,
  verticalGestureSpan,
  classifyVerticalGestureZone,
  computeBrightnessFromDrag,
  computeVolumeFromDrag,
  volumePercent
} from '@qseries/qmediakit';

export type VerticalGestureSide = QVerticalGestureSide;
export type DoubleTapSeekSide = QDoubleTapSeekSide;

export const LEFT_BRIGHTNESS_ZONE_RATIO: number = QMEDIA_LEFT_BRIGHTNESS_ZONE_RATIO;
export const RIGHT_VOLUME_ZONE_RATIO: number = QMEDIA_RIGHT_VOLUME_ZONE_RATIO;
export const DOUBLE_TAP_SEEK_SECONDS: number = QMEDIA_DOUBLE_TAP_SEEK_SECONDS;
export const DOUBLE_TAP_BACK_ZONE_RATIO: number = QMEDIA_DOUBLE_TAP_BACK_ZONE_RATIO;
export const DOUBLE_TAP_FORWARD_ZONE_RATIO: number = QMEDIA_DOUBLE_TAP_FORWARD_ZONE_RATIO;
export const MIN_WINDOW_BRIGHTNESS: number = QMEDIA_MIN_WINDOW_BRIGHTNESS;
export const MAX_WINDOW_BRIGHTNESS: number = QMEDIA_MAX_WINDOW_BRIGHTNESS;
export const DEFAULT_BRIGHTNESS_START: number = QMEDIA_DEFAULT_BRIGHTNESS_START;
export const DEFAULT_BROWSER_URL: string = 'https://www.youtube.com/';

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
