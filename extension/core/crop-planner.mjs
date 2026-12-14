/**
 * Pure ES module: Smart context crop planner for DoraZoom Visual AI Inspector.
 * Computes a padded, minimum-sized crop rectangle around drawn annotations,
 * strictly clamped to the viewport.
 */

import { getAnnotationRect } from './dom-inspector.mjs';

/**
 * Computes the union bounding box of all annotations.
 * @param {Array<object>} annotations
 * @returns {{ x: number, y: number, width: number, height: number } | null}
 */
export function computeAnnotationsBounds(annotations) {
  if (!Array.isArray(annotations) || annotations.length === 0) {
    return null;
  }

  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  let found = false;

  for (const ann of annotations) {
    const r = getAnnotationRect(ann);
    if (!r) continue;
    found = true;
    if (r.x < minX) minX = r.x;
    if (r.y < minY) minY = r.y;
    if (r.x + r.width > maxX) maxX = r.x + r.width;
    if (r.y + r.height > maxY) maxY = r.y + r.height;
  }

  if (!found) return null;
  return {
    x: minX,
    y: minY,
    width: Math.max(1, maxX - minX),
    height: Math.max(1, maxY - minY)
  };
}

/**
 * Plans a smart context crop around annotations with padding & minimum size,
 * clamped to the viewport dimensions.
 *
 * @param {Array<object>} annotations
 * @param {{ width: number, height: number }} viewport
 * @param {{
 *   padding?: number,
 *   minWidth?: number,
 *   minHeight?: number,
 *   maxCoverageRatio?: number
 * }} [options]
 * @returns {{ x: number, y: number, width: number, height: number, isFullViewport: boolean }}
 */
export function planSmartCrop(annotations, viewport, options = {}) {
  const vw = Math.max(1, Math.round(viewport?.width || 1));
  const vh = Math.max(1, Math.round(viewport?.height || 1));

  const padding = typeof options.padding === 'number' ? options.padding : 96;
  const minWidth = Math.min(vw, typeof options.minWidth === 'number' ? options.minWidth : 480);
  const minHeight = Math.min(vh, typeof options.minHeight === 'number' ? options.minHeight : 320);
  const maxCoverageRatio =
    typeof options.maxCoverageRatio === 'number' ? options.maxCoverageRatio : 0.85;

  const bounds = computeAnnotationsBounds(annotations);
  if (!bounds) {
    return { x: 0, y: 0, width: vw, height: vh, isFullViewport: true };
  }

  // Expand by padding
  let x1 = bounds.x - padding;
  let y1 = bounds.y - padding;
  let x2 = bounds.x + bounds.width + padding;
  let y2 = bounds.y + bounds.height + padding;

  // Enforce minimum width centered on bounds
  let width = x2 - x1;
  if (width < minWidth) {
    const cx = (x1 + x2) / 2;
    x1 = cx - minWidth / 2;
    x2 = cx + minWidth / 2;
    width = minWidth;
  }

  // Enforce minimum height centered on bounds
  let height = y2 - y1;
  if (height < minHeight) {
    const cy = (y1 + y2) / 2;
    y1 = cy - minHeight / 2;
    y2 = cy + minHeight / 2;
    height = minHeight;
  }

  // Shift inside viewport bounds while preserving width/height when possible
  if (x1 < 0) {
    x2 -= x1;
    x1 = 0;
  }
  if (x2 > vw) {
    x1 -= x2 - vw;
    x2 = vw;
  }
  if (y1 < 0) {
    y2 -= y1;
    y1 = 0;
  }
  if (y2 > vh) {
    y1 -= y2 - vh;
    y2 = vh;
  }

  // Final strict clamp
  const clampedX = Math.max(0, Math.min(vw - 1, Math.floor(x1)));
  const clampedY = Math.max(0, Math.min(vh - 1, Math.floor(y1)));
  const clampedRight = Math.max(clampedX + 1, Math.min(vw, Math.ceil(x2)));
  const clampedBottom = Math.max(clampedY + 1, Math.min(vh, Math.ceil(y2)));

  const finalWidth = clampedRight - clampedX;
  const finalHeight = clampedBottom - clampedY;

  const coverage = (finalWidth * finalHeight) / (vw * vh);
  if (coverage >= maxCoverageRatio) {
    return { x: 0, y: 0, width: vw, height: vh, isFullViewport: true };
  }

  return {
    x: clampedX,
    y: clampedY,
    width: finalWidth,
    height: finalHeight,
    isFullViewport: false
  };
}
