/**
 * Pure ES module: Secret & PII scanner for DoraZoom Visual AI Inspector.
 * Zero external dependencies; runs identically in browser and Node.js.
 */

export const SECRET_RULES = [
  {
    kind: 'anthropic_api_key',
    priority: 100,
    regex: /\bsk-ant-[A-Za-z0-9_-]{16,}\b/g
  },
  {
    kind: 'openai_api_key',
    priority: 95,
    regex: /\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}\b/g
  },
  {
    kind: 'github_pat',
    priority: 95,
    regex: /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g
  },
  {
    kind: 'github_token',
    priority: 95,
    regex: /\bghp_[A-Za-z0-9]{20,}\b/g
  },
  {
    kind: 'aws_access_key',
    priority: 95,
    regex: /\bAKIA[0-9A-Z]{16}\b/g
  },
  {
    kind: 'google_api_key',
    priority: 95,
    regex: /\bAIza[0-9A-Za-z_-]{30,}\b/g
  },
  {
    kind: 'slack_token',
    priority: 95,
    regex: /\bxox[baprs]-[0-9A-Za-z-]{10,}\b/g
  },
  {
    kind: 'jwt',
    priority: 90,
    regex: /\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g
  },
  {
    kind: 'bearer_token',
    priority: 85,
    regex: /\bBearer\s+[A-Za-z0-9._~+/-]{16,}=*/gi
  },
  {
    kind: 'credential_assignment',
    priority: 80,
    regex: /\b(?:api[_-]?key|access[_-]?token|secret[_-]?key|auth[_-]?token|client[_-]?secret|private[_-]?key|password|passwd)\s*[:=]\s*['"]?[A-Za-z0-9._/+=-]{8,}['"]?/gi
  },
  {
    kind: 'email',
    priority: 60,
    regex: /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g
  },
  {
    kind: 'phone',
    priority: 50,
    regex: /(?<!\w)(?:\+?\d{1,3}[\s.-])?(?:\(\d{2,4}\)[\s.-]?|\d{3,4}[\s.-])\d{3,4}[\s.-]\d{4}(?!\w)|(?<!\d)(?:\+86[\s.-]?)?1[3-9]\d{9}(?!\d)/g
  }
];

/**
 * Masks a detected secret for safe logging/UI previews without exposing the value.
 * @param {string} value
 * @returns {string}
 */
export function maskSecretValue(value) {
  if (typeof value !== 'string' || value.length === 0) return '[REDACTED]';
  if (value.length <= 6) return '***';
  return `${value.slice(0, 3)}…${value.slice(-2)}`;
}

/**
 * Scans a string for API keys, tokens, JWTs, credentials, emails, and phone numbers.
 * Resolves overlapping matches by keeping the higher-priority (or longer) match.
 *
 * @param {string} text
 * @param {{ includePii?: boolean }} [options]
 * @returns {Array<{ kind: string, start: number, end: number, value: string, preview: string }>}
 */
export function scanTextForSecrets(text, options = {}) {
  if (typeof text !== 'string' || text.length === 0) {
    return [];
  }

  const includePii = options.includePii !== false;
  const candidates = [];

  for (const rule of SECRET_RULES) {
    if (!includePii && (rule.kind === 'email' || rule.kind === 'phone')) {
      continue;
    }
    const re = new RegExp(rule.regex.source, rule.regex.flags);
    let match;
    while ((match = re.exec(text)) !== null) {
      const value = match[0];
      if (!value) {
        re.lastIndex += 1;
        continue;
      }
      candidates.push({
        kind: rule.kind,
        priority: rule.priority,
        start: match.index,
        end: match.index + value.length,
        value,
        preview: maskSecretValue(value)
      });
    }
  }

  if (candidates.length === 0) return [];

  // Sort by priority desc, then span length desc, then start asc
  candidates.sort((a, b) => {
    if (b.priority !== a.priority) return b.priority - a.priority;
    const lenDiff = (b.end - b.start) - (a.end - a.start);
    if (lenDiff !== 0) return lenDiff;
    return a.start - b.start;
  });

  const accepted = [];
  for (const cand of candidates) {
    const overlaps = accepted.some(
      (existing) => cand.start < existing.end && cand.end > existing.start
    );
    if (!overlaps) {
      accepted.push({
        kind: cand.kind,
        start: cand.start,
        end: cand.end,
        value: cand.value,
        preview: cand.preview
      });
    }
  }

  accepted.sort((a, b) => a.start - b.start);
  return accepted;
}

/**
 * Quick boolean check for whether text contains any secret or PII.
 * @param {string} text
 * @param {{ includePii?: boolean }} [options]
 * @returns {boolean}
 */
export function hasSecrets(text, options = {}) {
  return scanTextForSecrets(text, options).length > 0;
}
