// @qseries/qmediakit — Focused Media Viewport & Video Surface Geometry.
// Pure TypeScript with zero UI chrome / layout-breakpoint leakage (side rails, filter chips,
// and feed grids live in @qseries/quikit).

import { QMediaFitMode } from '../core/QMediaTypes';

export interface QVideoSurfaceRect {
  width: number;
  height: number;
  offsetX: number;
  offsetY: number;
}

/**
 * Computes exact aspect-ratio-preserving XComponent dimensions inside a stage container
 * for 'contain' (letterbox/pillarbox) or 'cover' (center-crop fill).
 */
export function computeVideoSurfaceRect(
  containerWidth: number,
  containerHeight: number,
  videoAspect: number,
  fitMode: QMediaFitMode = 'contain'
): QVideoSurfaceRect {
  if (!Number.isFinite(containerWidth) || !Number.isFinite(containerHeight) ||
    containerWidth <= 0 || containerHeight <= 0) {
    return { width: 0, height: 0, offsetX: 0, offsetY: 0 };
  }
  const safeAspect = Number.isFinite(videoAspect) && videoAspect > 0.05 ? videoAspect : (16 / 9);
  const containerAspect = containerWidth / containerHeight;
  let width = containerWidth;
  let height = containerHeight;

  if (fitMode === 'cover') {
    if (containerAspect > safeAspect) {
      width = containerWidth;
      height = containerWidth / safeAspect;
    } else {
      height = containerHeight;
      width = containerHeight * safeAspect;
    }
  } else {
    if (containerAspect > safeAspect) {
      height = containerHeight;
      width = containerHeight * safeAspect;
    } else {
      width = containerWidth;
      height = containerWidth / safeAspect;
    }
  }

  return {
    width,
    height,
    offsetX: (containerWidth - width) / 2,
    offsetY: (containerHeight - height) / 2
  };
}
