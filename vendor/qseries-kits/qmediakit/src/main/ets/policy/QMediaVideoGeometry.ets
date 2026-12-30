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

export interface QEvenVideoSurfaceBox {
  width: number;
  height: number;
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

function alignVpToEvenPhysicalPx(vpValue: number, safeDpr: number): number {
  if (!Number.isFinite(vpValue) || vpValue <= 0) {
    return 2 / safeDpr;
  }
  const px = Math.max(2, Math.round(vpValue * safeDpr));
  const evenPx = px - (px % 2);
  return evenPx / safeDpr;
}

/**
 * Computes aspect-fit video surface dimensions in vp whose corresponding physical pixel dimensions
 * (`width * dpr`, `height * dpr`) are guaranteed even (>= 2 px) across fractional DPR screens
 * (preventing YUV420/NV12 chroma edge artifacts on HarmonyOS hardware video surfaces).
 */
export function computeEvenVideoSurfaceBox(
  containerW: number,
  containerH: number,
  videoW: number,
  videoH: number,
  dpr: number = 1
): QEvenVideoSurfaceBox {
  if (!Number.isFinite(containerW) || !Number.isFinite(containerH) ||
    containerW <= 0 || containerH <= 0) {
    return { width: 0, height: 0 };
  }
  const safeDpr = Number.isFinite(dpr) && dpr > 0 ? dpr : 1;
  const vpW = alignVpToEvenPhysicalPx(containerW, safeDpr);
  const vpH = alignVpToEvenPhysicalPx(containerH, safeDpr);
  if (!Number.isFinite(videoW) || !Number.isFinite(videoH) || videoW <= 0 || videoH <= 0) {
    return { width: vpW, height: vpH };
  }
  const videoRatio = videoW / videoH;
  const vpRatio = vpW / vpH;
  if (videoRatio > vpRatio) {
    return { width: vpW, height: alignVpToEvenPhysicalPx(vpW / videoRatio, safeDpr) };
  }
  return { width: alignVpToEvenPhysicalPx(vpH * videoRatio, safeDpr), height: vpH };
}
