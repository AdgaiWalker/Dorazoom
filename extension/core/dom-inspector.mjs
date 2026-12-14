/**
 * Pure ES module: DOM selector builder & AI Context Markdown formatter.
 * Zero external dependencies; runs identically in browser and Node.js.
 */

export const CIRCLED_NUMBERS = [
  '①', '②', '③', '④', '⑤', '⑥', '⑦', '⑧', '⑨', '⑩',
  '⑪', '⑫', '⑬', '⑭', '⑮', '⑯', '⑰', '⑱', '⑲', '⑳'
];

/**
 * Formats a 1-based callout index into a circled number badge.
 * @param {number} index1Based
 * @returns {string}
 */
export function formatCalloutBadge(index1Based) {
  if (index1Based >= 1 && index1Based <= CIRCLED_NUMBERS.length) {
    return CIRCLED_NUMBERS[index1Based - 1];
  }
  return `(${index1Based})`;
}

/**
 * Escapes attribute values for CSS selector strings.
 * @param {string} str
 * @returns {string}
 */
function escapeAttrValue(str) {
  return String(str).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

/**
 * Validates a simple CSS identifier token (id or class name).
 * @param {string} token
 * @returns {boolean}
 */
function isCleanCssIdent(token) {
  return typeof token === 'string' && /^[A-Za-z_-][A-Za-z0-9_-]*$/.test(token);
}

/**
 * Computes a clean, readable CSS selector from a DOM element descriptor.
 *
 * @param {{
 *   tag?: string,
 *   id?: string,
 *   classes?: string[],
 *   role?: string,
 *   ariaLabel?: string,
 *   dataTestId?: string
 * }} descriptor
 * @returns {string}
 */
export function buildCssSelector(descriptor) {
  if (!descriptor || typeof descriptor !== 'object') return 'unknown';

  const tag = (descriptor.tag || 'div').toLowerCase().trim();

  if (descriptor.dataTestId && String(descriptor.dataTestId).trim()) {
    return `${tag}[data-testid="${escapeAttrValue(String(descriptor.dataTestId).trim())}"]`;
  }

  if (descriptor.id && String(descriptor.id).trim()) {
    const id = String(descriptor.id).trim();
    if (isCleanCssIdent(id)) {
      return `#${id}`;
    }
    return `${tag}[id="${escapeAttrValue(id)}"]`;
  }

  const classes = Array.isArray(descriptor.classes)
    ? descriptor.classes.map((c) => String(c).trim()).filter((c) => isCleanCssIdent(c))
    : [];

  if (classes.length > 0) {
    const picked = classes.slice(0, 3);
    return `${tag}.${picked.join('.')}`;
  }

  if (descriptor.ariaLabel && String(descriptor.ariaLabel).trim()) {
    return `${tag}[aria-label="${escapeAttrValue(String(descriptor.ariaLabel).trim())}"]`;
  }

  if (descriptor.role && String(descriptor.role).trim()) {
    return `${tag}[role="${escapeAttrValue(String(descriptor.role).trim())}"]`;
  }

  return tag;
}

/**
 * Computes intersection area of two rects { x, y, width, height }.
 * @param {{ x: number, y: number, width: number, height: number }} a
 * @param {{ x: number, y: number, width: number, height: number }} b
 * @returns {number}
 */
export function rectIntersectionArea(a, b) {
  if (!a || !b) return 0;
  const x1 = Math.max(a.x, b.x);
  const y1 = Math.max(a.y, b.y);
  const x2 = Math.min(a.x + a.width, b.x + b.width);
  const y2 = Math.min(a.y + a.height, b.y + b.height);
  if (x2 <= x1 || y2 <= y1) return 0;
  return (x2 - x1) * (y2 - y1);
}

/**
 * Extracts a bounding box from any annotation shape.
 * @param {object} ann
 * @returns {{ x: number, y: number, width: number, height: number } | null}
 */
export function getAnnotationRect(ann) {
  if (!ann || typeof ann !== 'object') return null;
  if (ann.rect && typeof ann.rect.width === 'number' && typeof ann.rect.height === 'number') {
    return {
      x: ann.rect.x,
      y: ann.rect.y,
      width: Math.max(1, ann.rect.width),
      height: Math.max(1, ann.rect.height)
    };
  }
  if (Array.isArray(ann.points) && ann.points.length > 0) {
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    for (const pt of ann.points) {
      if (pt.x < minX) minX = pt.x;
      if (pt.y < minY) minY = pt.y;
      if (pt.x > maxX) maxX = pt.x;
      if (pt.y > maxY) maxY = pt.y;
    }
    return {
      x: minX,
      y: minY,
      width: Math.max(1, maxX - minX),
      height: Math.max(1, maxY - minY)
    };
  }
  if (typeof ann.x === 'number' && typeof ann.y === 'number') {
    const r = typeof ann.radius === 'number' ? ann.radius : 14;
    return { x: ann.x - r, y: ann.y - r, width: r * 2, height: r * 2 };
  }
  return null;
}

/**
 * Matches each non-redaction annotation to the best-fitting DOM element descriptor.
 *
 * @param {Array<object>} annotations
 * @param {Array<object>} elements
 * @returns {Array<{ annotation: object, element: object | null, selector: string }>}
 */
export function matchElementsToAnnotations(annotations = [], elements = []) {
  const results = [];
  for (const ann of annotations) {
    if (!ann || ann.type === 'redact') continue;
    const annRect = getAnnotationRect(ann);
    if (!annRect) {
      results.push({ annotation: ann, element: null, selector: 'unknown' });
      continue;
    }

    const centerX = annRect.x + annRect.width / 2;
    const centerY = annRect.y + annRect.height / 2;
    const annArea = annRect.width * annRect.height;

    let best = null;
    let bestScore = -1;

    for (const el of elements) {
      if (!el || !el.rect) continue;
      const er = el.rect;
      if (er.width <= 0 || er.height <= 0) continue;

      const inter = rectIntersectionArea(annRect, er);
      if (inter <= 0) continue;

      const elArea = er.width * er.height;
      const union = annArea + elArea - inter;
      const iou = union > 0 ? inter / union : 0;
      const containsCenter =
        centerX >= er.x &&
        centerX <= er.x + er.width &&
        centerY >= er.y &&
        centerY <= er.y + er.height;

      // Prefer elements that both contain the annotation center and have tight area overlap
      const score = iou + (containsCenter ? 0.5 : 0) + (inter / Math.max(annArea, 1)) * 0.25;
      if (score > bestScore) {
        bestScore = score;
        best = el;
      }
    }

    results.push({
      annotation: ann,
      element: best,
      selector: best ? buildCssSelector(best) : 'unknown'
    });
  }
  return results;
}

/**
 * Truncates text cleanly to a max length for concise prompts.
 * @param {string} text
 * @param {number} [maxLen]
 * @returns {string}
 */
function truncateText(text, maxLen = 80) {
  if (!text) return '';
  const cleaned = String(text).replace(/\s+/g, ' ').trim();
  if (cleaned.length <= maxLen) return cleaned;
  return `${cleaned.slice(0, maxLen - 1)}…`;
}

/**
 * Summarizes relevant computed styles into a compact inline string.
 * @param {Record<string, string> | undefined} styles
 * @returns {string}
 */
function summarizeStyles(styles) {
  if (!styles || typeof styles !== 'object') return '';
  const keys = ['display', 'position', 'fontSize', 'fontWeight', 'color', 'backgroundColor', 'padding', 'margin', 'borderRadius'];
  const parts = [];
  for (const key of keys) {
    const val = styles[key];
    if (val && val !== 'none' && val !== 'normal' && val !== '0px' && val !== 'rgba(0, 0, 0, 0)') {
      parts.push(`${key}: ${val}`);
    }
  }
  return parts.join('; ');
}

/**
 * Formats a concise, structured AI Context Markdown prompt block mapping numbered callouts
 * and drawn annotations to DOM selectors, styles, page URL, viewport, and optional user note.
 *
 * @param {{
 *   url?: string,
 *   title?: string,
 *   viewport?: { width: number, height: number },
 *   annotations?: Array<object>,
 *   elements?: Array<object>,
 *   note?: string,
 *   redactionRects?: Array<{ x: number, y: number, width: number, height: number }>
 * }} params
 * @returns {string}
 */
export function formatAiContextPrompt({
  url = '',
  title = '',
  viewport = { width: 0, height: 0 },
  annotations = [],
  elements = [],
  note = '',
  redactionRects = []
} = {}) {
  const lines = [];
  lines.push('## DoraZoom Visual Context');
  if (url) lines.push(`- **URL**: ${url}`);
  if (title) lines.push(`- **Title**: ${truncateText(title, 100)}`);
  if (viewport && viewport.width > 0 && viewport.height > 0) {
    lines.push(`- **Viewport**: ${Math.round(viewport.width)}×${Math.round(viewport.height)}`);
  }

  const allRedactions = [
    ...redactionRects,
    ...annotations
      .filter((a) => a && a.type === 'redact')
      .map((a) => getAnnotationRect(a))
      .filter(Boolean)
  ];

  if (allRedactions.length > 0) {
    lines.push(`- **Privacy Redactions**: ${allRedactions.length} region(s) masked`);
  }

  if (note && String(note).trim()) {
    lines.push(`- **Note**: ${String(note).trim()}`);
  }

  const matches = matchElementsToAnnotations(annotations, elements);
  if (matches.length > 0) {
    lines.push('');
    lines.push('### Annotated Elements');
    matches.forEach((item, idx) => {
      const ann = item.annotation;
      const badgeNum = typeof ann.stepNumber === 'number' ? ann.stepNumber : idx + 1;
      const badge = formatCalloutBadge(badgeNum);
      const el = item.element;
      const toolLabel = ann.type || 'annotation';

      if (!el) {
        const rect = getAnnotationRect(ann);
        const boxStr = rect
          ? `(${Math.round(rect.x)}, ${Math.round(rect.y)}, ${Math.round(rect.width)}×${Math.round(rect.height)})`
          : '';
        lines.push(`${badge} \`${toolLabel}\` ${boxStr}`.trim());
        return;
      }

      const isOverlappingRedaction =
        el.rect && allRedactions.some((r) => rectIntersectionArea(el.rect, r) > 0);

      const parts = [`${badge} \`${item.selector}\``];
      const meta = [];
      if (el.role) meta.push(`role=${el.role}`);
      if (el.ariaLabel) meta.push(`aria-label="${truncateText(el.ariaLabel, 40)}"`);
      if (el.dataTestId) meta.push(`testid=${el.dataTestId}`);
      if (el.rect) {
        meta.push(
          `${Math.round(el.rect.x)},${Math.round(el.rect.y)} ${Math.round(el.rect.width)}×${Math.round(el.rect.height)}`
        );
      }
      if (meta.length > 0) {
        parts.push(`[${meta.join(' | ')}]`);
      }

      const textSnippet = isOverlappingRedaction
        ? '[REDACTED]'
        : truncateText(el.text || '', 60);
      if (textSnippet) {
        parts.push(`— "${textSnippet}"`);
      }

      const styleSummary = summarizeStyles(el.styles);
      if (styleSummary) {
        parts.push(`{ ${styleSummary} }`);
      }

      lines.push(parts.join(' '));
    });
  }

  return lines.join('\n');
}
