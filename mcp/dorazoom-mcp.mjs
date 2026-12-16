#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SERVICE_NAME = "dorazoom-mcp";
const SERVICE_VERSION = "1.1.0";
const DEFAULT_PROTOCOL_VERSION = "2024-11-05";
const DEFAULT_HTTP_PORT = 47831;
const MAX_CAPTURES = 20;
const MAX_BODY_BYTES = 10 * 1024 * 1024; // 10 MB
const PNG_MAGIC = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

let lastWriteTimestamp = 0;

function getSpoolDir() {
  return (
    process.env.DORAZOOM_HANDOFF_DIR ||
    path.join(os.homedir(), ".dorazoom", "handoff")
  );
}

function getContextDir() {
  return (
    process.env.PERSONAL_CONTEXT_DIR ||
    path.join(os.homedir(), ".personal-context")
  );
}

const NON_SECRET_CODE_TOKENS = new Set([
  "true", "false", "nil", "null", "none", "undefined", "nan",
  "string", "int", "integer", "bool", "boolean", "double", "float",
  "data", "any", "object", "void", "error", "optional", "array", "dict",
  "required", "public", "private", "internal", "static", "return", "import",
]);

const NON_EMAIL_ASSET_EXTENSIONS = new Set([
  "png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "pdf", "swift", "json", "yaml", "yml",
]);

const DEFENSIVE_REDACT_PATTERNS = [
  { re: /-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----/g, tag: "privateKey" },
  { re: /\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g, tag: "jwt" },
  { re: /\bsk-ant-[A-Za-z0-9_-]{16,}\b/g, tag: "apiKey" },
  { re: /\bsk-(?:proj-|live-|test-|svcacct-)?[A-Za-z0-9_-]{20,}\b/g, tag: "apiKey" },
  { re: /\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b/g, tag: "apiKey" },
  { re: /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g, tag: "apiKey" },
  { re: /\bAIza[0-9A-Za-z_-]{30,40}\b/g, tag: "apiKey" },
  { re: /\bxox[baprs]-[0-9A-Za-z-]{10,}\b/g, tag: "apiKey" },
  { re: /\bBearer\s+[A-Za-z0-9._~+/=-]{12,}/g, tag: "credentialAssignment" },
];

const CREDENTIAL_ASSIGNMENT_RE =
  /\b((?:api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|client[_-]?secret|token|secret|password|passwd|pwd)\s*[:=]\s*["']?)([^\s"',;)}\]]{6,})(["']?)/gi;
const EMAIL_RE = /\b[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]+\.([A-Za-z]{2,12})\b/g;
const PHONE_INTL_RE =
  /(?<![\w.])(?:\+\d{1,3}[\s.-]?)?(?:\(\d{2,4}\)[\s.-]?|\d{3}[\s.-])\d{3,4}[\s.-]\d{4}(?![\w.])/g;
const PHONE_CN_RE = /(?<![\d.])(?:\+86[\s-]?)?1[3-9]\d{2}[\s-]?\d{3}[\s-]?\d{4}(?![\d.])/g;

function redactTimelineText(raw) {
  if (typeof raw !== "string" || raw.length === 0) return "";
  let out = raw;
  for (const { re, tag } of DEFENSIVE_REDACT_PATTERNS) {
    out = out.replace(re, `[REDACTED:${tag}]`);
  }
  out = out.replace(CREDENTIAL_ASSIGNMENT_RE, (full, prefix, value, suffix) => {
    const lower = value.toLowerCase();
    if (NON_SECRET_CODE_TOKENS.has(lower) || value.startsWith("[REDACTED:")) {
      return full;
    }
    return `${prefix}[REDACTED:credentialAssignment]${suffix}`;
  });
  out = out.replace(EMAIL_RE, (full, tld) => {
    if (NON_EMAIL_ASSET_EXTENSIONS.has(tld.toLowerCase())) {
      return full;
    }
    return "[REDACTED:email]";
  });
  out = out.replace(PHONE_INTL_RE, "[REDACTED:phoneNumber]");
  out = out.replace(PHONE_CN_RE, "[REDACTED:phoneNumber]");
  return out;
}

function appendTimelineAudit(contextDir, entry) {
  try {
    ensureSpoolDir(contextDir);
    const auditPath = path.join(contextDir, "audit.jsonl");
    const line = `${JSON.stringify(entry)}\n`;
    const fd = fs.openSync(auditPath, "a", 0o600);
    try {
      fs.writeSync(fd, line, undefined, "utf8");
      try { fs.fchmodSync(fd, 0o600); } catch {}
    } finally {
      fs.closeSync(fd);
    }
  } catch {
    // Non-fatal audit write failure should never crash MCP transport.
  }
}

const MAX_TIMELINE_LINE_BYTES = 3800;

function redactWithCount(raw) {
  if (typeof raw !== "string" || raw.length === 0) return { text: "", count: 0 };
  const redacted = redactTimelineText(raw);
  if (redacted === raw) return { text: redacted, count: 0 };
  const matches = redacted.match(/\[REDACTED:[A-Za-z]+\]/g);
  return { text: redacted, count: matches ? matches.length : 1 };
}

function appendTimelineEventFromHandoff(contextDir, saved, payload, effectiveSource) {
  if (effectiveSource === "macos") {
    return;
  }
  try {
    let redactionCount = Number.isFinite(Number(payload.privacyCount))
      ? Math.max(0, Math.trunc(Number(payload.privacyCount)))
      : 0;

    const rawTitle = typeof payload.title === "string" ? payload.title.trim() : "";
    const rawUrl = typeof payload.url === "string" ? payload.url.trim() : "";
    const combinedTitle = [rawTitle, rawUrl].filter(Boolean).join(" — ").slice(0, 140);
    const titleRedacted = redactWithCount(combinedTitle);
    redactionCount += titleRedacted.count;

    const emphasized = [];
    if (Array.isArray(payload.elements)) {
      for (const el of payload.elements) {
        if (emphasized.length >= 6) break;
        let snippet = "";
        if (typeof el === "string") {
          snippet = el.trim();
        } else if (el && typeof el === "object") {
          snippet =
            (typeof el.text === "string" && el.text.trim()) ||
            (typeof el.selector === "string" && el.selector.trim()) ||
            "";
        }
        if (snippet) {
          const r = redactWithCount(snippet.slice(0, 120));
          redactionCount += r.count;
          if (r.text && !emphasized.includes(r.text)) emphasized.push(r.text);
        }
      }
    }

    const typedNotes = [];
    if (typeof payload.note === "string" && payload.note.trim()) {
      const r = redactWithCount(payload.note.trim().slice(0, 240));
      redactionCount += r.count;
      if (r.text) typedNotes.push(r.text);
    }

    const callouts = [];
    if (Array.isArray(payload.callouts)) {
      payload.callouts.slice(0, 12).forEach((c, idx) => {
        let label = "";
        let step = idx + 1;
        if (typeof c === "string") {
          label = c.trim();
        } else if (c && typeof c === "object") {
          step = Number.isFinite(Number(c.number ?? c.index)) ? Number(c.number ?? c.index) : idx + 1;
          label = String(c.text || c.label || c.note || c.selector || "").trim();
        }
        if (label) {
          const r = redactWithCount(label.slice(0, 120));
          redactionCount += r.count;
          if (r.text) callouts.push({ step, target_text: r.text });
        }
      });
    }

    const surroundingParts = [];
    if (rawUrl) surroundingParts.push(rawUrl);
    if (rawTitle) surroundingParts.push(rawTitle);
    if (Array.isArray(payload.elements)) {
      for (const el of payload.elements.slice(0, 4)) {
        if (el && typeof el === "object" && typeof el.selector === "string" && el.selector.trim()) {
          surroundingParts.push(el.selector.trim());
        }
      }
    }
    const surroundingRedacted = redactWithCount(surroundingParts.join(" · ").slice(0, 360));
    redactionCount += surroundingRedacted.count;

    const isExtension = effectiveSource.toLowerCase().includes("extension");
    const event = {
      schema: "personal-context/v1",
      id: `evt_${saved.id}`,
      t_start: saved.createdAt,
      t_end: saved.createdAt,
      modality: "visual_focus",
      producer: isExtension ? "dorazoom.extension" : `dorazoom.${effectiveSource}`,
      scene: {
        app_id: isExtension ? "com.dorazoom.extension" : "com.dorazoom.cli",
        app_name: isExtension ? "Chrome Extension" : "DoraZoom CLI",
        ...(titleRedacted.text ? { window_title: titleRedacted.text } : {}),
      },
      intent: isExtension ? "web.annotate_handoff" : "handoff.capture",
      focus: {
        emphasized_text: emphasized,
        typed_notes: typedNotes,
        callouts,
        gesture_kinds: callouts.length > 0 ? ["numbered_callout"] : ["web_capture"],
        surrounding_text: surroundingRedacted.text,
      },
      habit: null,
      redacted_count: redactionCount,
      artifact_ref: saved.metadata?.imageFile || null,
    };

    let line = `${JSON.stringify(event)}\n`;
    if (Buffer.byteLength(line, "utf8") > MAX_TIMELINE_LINE_BYTES) {
      event.focus.surrounding_text = event.focus.surrounding_text.slice(0, 120);
      line = `${JSON.stringify(event)}\n`;
    }
    if (Buffer.byteLength(line, "utf8") > MAX_TIMELINE_LINE_BYTES) {
      event.focus.surrounding_text = "";
      event.focus.emphasized_text = event.focus.emphasized_text.slice(0, 4).map((s) => s.slice(0, 80));
      event.focus.typed_notes = event.focus.typed_notes.slice(0, 2).map((s) => s.slice(0, 80));
      event.focus.callouts = event.focus.callouts.slice(0, 6);
      if (event.scene.window_title) event.scene.window_title = event.scene.window_title.slice(0, 60);
      line = `${JSON.stringify(event)}\n`;
    }
    if (Buffer.byteLength(line, "utf8") > MAX_TIMELINE_LINE_BYTES) {
      return;
    }

    ensureSpoolDir(contextDir);
    const eventsPath = path.join(contextDir, "events.jsonl");
    const fd = fs.openSync(eventsPath, "a", 0o600);
    try {
      fs.writeSync(fd, line, undefined, "utf8");
      try { fs.fchmodSync(fd, 0o600); } catch {}
    } finally {
      fs.closeSync(fd);
    }
  } catch {
    // Non-fatal timeline mirror error should never fail /handoff.
  }
}

function readPersonalTimeline(contextDir, { sinceHours, query, appId, modality, limit }) {
  const eventsPath = path.join(contextDir, "events.jsonl");
  if (!fs.existsSync(eventsPath)) {
    return [];
  }
  let raw;
  try {
    raw = fs.readFileSync(eventsPath, "utf8");
  } catch {
    return [];
  }
  const cutoffMs = Date.now() - sinceHours * 3600 * 1000;
  const q = typeof query === "string" ? query.trim().toLowerCase() : "";
  const appFilter = typeof appId === "string" ? appId.trim().toLowerCase() : "";
  const modalityFilter = typeof modality === "string" ? modality.trim().toLowerCase() : "";
  const parsed = [];
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let evt;
    try {
      evt = JSON.parse(trimmed);
    } catch {
      continue;
    }
    if (!evt || typeof evt !== "object") continue;
    const tMs = Date.parse(evt.t_end || evt.t_start || "");
    if (Number.isFinite(tMs) && tMs < cutoffMs) continue;
    if (modalityFilter) {
      const evtModality = String(evt.modality || "").toLowerCase();
      if (evtModality !== modalityFilter) continue;
    }
    if (appFilter) {
      const idStr = String(evt.scene?.app_id || "").toLowerCase();
      const nameStr = String(evt.scene?.app_name || "").toLowerCase();
      if (!idStr.includes(appFilter) && !nameStr.includes(appFilter)) continue;
    }
    if (q) {
      const haystack = redactTimelineText(
        JSON.stringify({
          scene: evt.scene,
          intent: evt.intent,
          focus: evt.focus,
          modality: evt.modality,
        })
      ).toLowerCase();
      if (!haystack.includes(q)) continue;
    }
    parsed.push(evt);
  }
  return parsed.slice(-limit);
}

function formatTimelineMarkdown(events, contextDir, { sinceHours, query, appId, modality }) {
  const filterParts = [`last ${sinceHours}h`];
  if (appId) filterParts.push(`app_id: "${appId}"`);
  if (modality) filterParts.push(`modality: "${modality}"`);
  if (query) filterParts.push(`query: "${query}"`);
  const filterDesc = filterParts.join(", ");

  if (events.length === 0) {
    return `No personal context timeline events found in ${contextDir} (window: ${filterDesc}).`;
  }
  const lines = [
    `# Personal Interaction Timeline (${events.length} event${events.length === 1 ? "" : "s"}, ${filterDesc})`,
    "",
  ];
  for (const evt of events) {
    const tStart = redactTimelineText(evt.t_start || "");
    const tEnd = redactTimelineText(evt.t_end || "");
    const appName = redactTimelineText(evt.scene?.app_name || evt.scene?.app_id || "Unknown");
    const windowTitle = redactTimelineText(evt.scene?.window_title || "");
    const appID = redactTimelineText(evt.scene?.app_id || "");
    const modalityStr = redactTimelineText(evt.modality || "visual_focus");
    const intent = redactTimelineText(evt.intent || "");
    lines.push(
      `## [${tStart} -> ${tEnd}] ${appName}${windowTitle ? ` — ${windowTitle}` : ""}${appID ? ` (${appID})` : ""} · ${modalityStr} · ${intent}`
    );
    const emphasized = Array.isArray(evt.focus?.emphasized_text)
      ? evt.focus.emphasized_text.map(redactTimelineText).filter(Boolean)
      : [];
    const notes = Array.isArray(evt.focus?.typed_notes)
      ? evt.focus.typed_notes.map(redactTimelineText).filter(Boolean)
      : [];
    const callouts = Array.isArray(evt.focus?.callouts) ? evt.focus.callouts : [];
    const surrounding = redactTimelineText(evt.focus?.surrounding_text || "");
    if (emphasized.length > 0) {
      lines.push(`- **Emphasized Focus**: ${emphasized.join(" | ")}`);
    }
    if (notes.length > 0) {
      lines.push(`- **Typed Notes**: ${notes.join(" | ")}`);
    }
    if (callouts.length > 0) {
      const steps = callouts.map((c) => `#${c.step} ${redactTimelineText(c.target_text || "")}`).join(" -> ");
      lines.push(`- **Callout Steps**: ${steps}`);
    }
    if (surrounding) {
      lines.push(`- **Context**: ${surrounding}`);
    }
    if (evt.artifact_ref) {
      lines.push(`- **Artifact**: \`${redactTimelineText(String(evt.artifact_ref))}\``);
    }
    lines.push("");
  }
  return lines.join("\n").trim();
}

function ensureSpoolDir(spoolDir) {
  fs.mkdirSync(spoolDir, { recursive: true, mode: 0o700 });
  try {
    fs.chmodSync(spoolDir, 0o700);
  } catch {
    // Ignore chmod failures on filesystems that don't support POSIX modes.
  }
}

function isPngBuffer(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 24) {
    return false;
  }
  return buf.subarray(0, 8).equals(PNG_MAGIC);
}

function readPngDimensions(buf) {
  if (!isPngBuffer(buf)) {
    return null;
  }
  // IHDR chunk starts at byte 8 (4-byte length, 4-byte "IHDR", 4-byte width, 4-byte height).
  const chunkType = buf.subarray(12, 16).toString("ascii");
  if (chunkType !== "IHDR") {
    return null;
  }
  const width = buf.readUInt32BE(16);
  const height = buf.readUInt32BE(20);
  if (width <= 0 || height <= 0) {
    return null;
  }
  return { width, height };
}

function decodePngBase64(input) {
  if (typeof input !== "string" || input.trim().length === 0) {
    return null;
  }
  let raw = input.trim();
  const dataUriPrefix = /^data:image\/png;base64,/i;
  if (dataUriPrefix.test(raw)) {
    raw = raw.replace(dataUriPrefix, "");
  }
  raw = raw.replace(/\s+/g, "");
  if (raw.length === 0 || !/^[A-Za-z0-9+/=]+$/.test(raw)) {
    return null;
  }
  const buf = Buffer.from(raw, "base64");
  if (!isPngBuffer(buf)) {
    return null;
  }
  return buf;
}

function writeFileAtomic(targetPath, data, mode = 0o600) {
  const dir = path.dirname(targetPath);
  const base = path.basename(targetPath);
  const tmpName = `.${base}.${process.pid}.${crypto.randomBytes(4).toString("hex")}.tmp`;
  const tmpPath = path.join(dir, tmpName);
  try {
    fs.writeFileSync(tmpPath, data, { mode });
    fs.renameSync(tmpPath, targetPath);
  } catch (err) {
    try {
      fs.unlinkSync(tmpPath);
    } catch {
      // Ignore cleanup errors.
    }
    throw err;
  }
}

function nextMonotonicTimestamp() {
  const now = Date.now();
  if (now <= lastWriteTimestamp) {
    lastWriteTimestamp += 1;
  } else {
    lastWriteTimestamp = now;
  }
  return lastWriteTimestamp;
}

function parseTimestampMs(meta, jsonPath) {
  if (meta && typeof meta.createdAt === "string") {
    const parsed = Date.parse(meta.createdAt);
    if (Number.isFinite(parsed)) {
      return parsed;
    }
  }
  const base = path.basename(jsonPath, ".json");
  const dashIdx = base.indexOf("-");
  if (dashIdx > 0) {
    const prefix = Number(base.slice(0, dashIdx));
    if (Number.isFinite(prefix) && prefix > 0) {
      return prefix;
    }
  }
  try {
    return fs.statSync(jsonPath).mtimeMs;
  } catch {
    return 0;
  }
}

function readCaptureEntry(spoolDir, jsonFilename) {
  const jsonPath = path.join(spoolDir, jsonFilename);
  let meta;
  try {
    const raw = fs.readFileSync(jsonPath, "utf8");
    meta = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!meta || typeof meta !== "object" || Array.isArray(meta)) {
    return null;
  }

  let pngFilename = jsonFilename.replace(/\.json$/, ".png");
  if (typeof meta.imageFile === "string" && meta.imageFile.length > 0) {
    const candidate = path.basename(meta.imageFile);
    if (fs.existsSync(path.join(spoolDir, candidate))) {
      pngFilename = candidate;
    }
  }
  const pngPath = path.join(spoolDir, pngFilename);
  if (!fs.existsSync(pngPath)) {
    return null;
  }

  const baseName = jsonFilename.replace(/\.json$/, "");
  const dashIdx = baseName.indexOf("-");
  const fallbackId = dashIdx >= 0 ? baseName.slice(dashIdx + 1) : baseName;
  const id =
    typeof meta.id === "string" && meta.id.trim().length > 0
      ? meta.id.trim()
      : fallbackId;
  const sortMs = parseTimestampMs(meta, jsonPath);

  return {
    id,
    meta,
    jsonFilename,
    pngFilename,
    jsonPath,
    pngPath,
    sortMs,
  };
}

function scanCaptures(spoolDir) {
  if (!fs.existsSync(spoolDir)) {
    return [];
  }
  let entries;
  try {
    entries = fs.readdirSync(spoolDir);
  } catch {
    return [];
  }

  const captures = [];
  for (const name of entries) {
    if (
      !name.endsWith(".json") ||
      name === "latest.json" ||
      name.startsWith(".")
    ) {
      continue;
    }
    const entry = readCaptureEntry(spoolDir, name);
    if (entry) {
      captures.push(entry);
    }
  }

  captures.sort((a, b) => {
    if (b.sortMs !== a.sortMs) {
      return b.sortMs - a.sortMs;
    }
    return b.jsonFilename.localeCompare(a.jsonFilename);
  });

  return captures;
}

function pruneSpool(spoolDir, maxCaptures = MAX_CAPTURES) {
  const captures = scanCaptures(spoolDir);
  if (captures.length <= maxCaptures) {
    return;
  }
  const toDelete = captures.slice(maxCaptures);
  for (const item of toDelete) {
    try {
      fs.unlinkSync(item.pngPath);
    } catch {
      // Ignore already-deleted files.
    }
    try {
      fs.unlinkSync(item.jsonPath);
    } catch {
      // Ignore already-deleted files.
    }
  }
}

function resolveLatestCapture(spoolDir) {
  const latestPath = path.join(spoolDir, "latest.json");
  if (fs.existsSync(latestPath)) {
    try {
      const latest = JSON.parse(fs.readFileSync(latestPath, "utf8"));
      if (latest && typeof latest === "object") {
        if (typeof latest.jsonFile === "string") {
          const entry = readCaptureEntry(
            spoolDir,
            path.basename(latest.jsonFile)
          );
          if (entry) {
            return entry;
          }
        }
        if (typeof latest.id === "string" && latest.id.trim().length > 0) {
          const captures = scanCaptures(spoolDir);
          const match = captures.find((c) => c.id === latest.id.trim());
          if (match) {
            return match;
          }
        }
      }
    } catch {
      // Fall back to directory scan.
    }
  }
  const captures = scanCaptures(spoolDir);
  return captures.length > 0 ? captures[0] : null;
}

function saveCaptureToSpool(spoolDir, pngBuffer, payload) {
  ensureSpoolDir(spoolDir);

  const ts = nextMonotonicTimestamp();
  const id = crypto.randomBytes(6).toString("hex");
  const createdAt = new Date(ts).toISOString();
  const baseName = `${String(ts).padStart(13, "0")}-${id}`;
  const pngFilename = `${baseName}.png`;
  const jsonFilename = `${baseName}.json`;
  const dims = readPngDimensions(pngBuffer);

  const callouts = Array.isArray(payload.callouts) ? payload.callouts : undefined;
  const elements = Array.isArray(payload.elements) ? payload.elements : undefined;
  const calloutCount =
    typeof payload.calloutCount === "number"
      ? payload.calloutCount
      : callouts
        ? callouts.length
        : 0;

  const metadata = {
    id,
    createdAt,
    source:
      typeof payload.source === "string" && payload.source.trim().length > 0
        ? payload.source.trim()
        : "unknown",
    note: typeof payload.note === "string" ? payload.note : undefined,
    url: typeof payload.url === "string" ? payload.url : undefined,
    title: typeof payload.title === "string" ? payload.title : undefined,
    viewport: payload.viewport ?? undefined,
    elements,
    callouts,
    calloutCount,
    privacyCount:
      typeof payload.privacyCount === "number" ? payload.privacyCount : undefined,
    width:
      typeof payload.width === "number" ? payload.width : dims?.width ?? undefined,
    height:
      typeof payload.height === "number"
        ? payload.height
        : dims?.height ?? undefined,
    promptMarkdown:
      typeof payload.promptMarkdown === "string"
        ? payload.promptMarkdown
        : undefined,
    imageFile: pngFilename,
    jsonFile: jsonFilename,
  };

  // Strip undefined fields for clean JSON serialization.
  const cleanMeta = JSON.parse(JSON.stringify(metadata));

  writeFileAtomic(path.join(spoolDir, pngFilename), pngBuffer, 0o600);
  writeFileAtomic(
    path.join(spoolDir, jsonFilename),
    JSON.stringify(cleanMeta, null, 2) + "\n",
    0o600
  );
  writeFileAtomic(
    path.join(spoolDir, "latest.json"),
    JSON.stringify(cleanMeta, null, 2) + "\n",
    0o600
  );

  pruneSpool(spoolDir, MAX_CAPTURES);

  return { id, createdAt, metadata: cleanMeta };
}

function clearSpool(spoolDir) {
  if (!fs.existsSync(spoolDir)) {
    return 0;
  }
  const captures = scanCaptures(spoolDir);
  const removedCount = captures.length;
  let entries = [];
  try {
    entries = fs.readdirSync(spoolDir);
  } catch {
    return 0;
  }
  for (const name of entries) {
    if (
      name.endsWith(".png") ||
      name.endsWith(".json") ||
      name.endsWith(".tmp")
    ) {
      try {
        fs.unlinkSync(path.join(spoolDir, name));
      } catch {
        // Ignore deletion race.
      }
    }
  }
  return removedCount;
}

function formatViewport(viewport) {
  if (!viewport) {
    return null;
  }
  if (typeof viewport === "string") {
    return viewport;
  }
  if (typeof viewport === "object") {
    const parts = [];
    if (viewport.width != null && viewport.height != null) {
      parts.push(`${viewport.width}x${viewport.height}`);
    }
    if (viewport.devicePixelRatio != null) {
      parts.push(`@${viewport.devicePixelRatio}x`);
    } else if (viewport.dpr != null) {
      parts.push(`@${viewport.dpr}x`);
    }
    if (parts.length > 0) {
      return parts.join(" ");
    }
    return JSON.stringify(viewport);
  }
  return String(viewport);
}

function formatCaptureMarkdown(entry) {
  const m = entry.meta || {};
  const lines = [];
  lines.push(`# DoraZoom Capture (${entry.id})`);
  lines.push("");

  const createdAt = m.createdAt || new Date(entry.sortMs).toISOString();
  lines.push(`- **Timestamp**: ${createdAt}`);
  if (m.source) {
    lines.push(`- **Source**: ${m.source}`);
  }
  if (m.title) {
    lines.push(`- **Title**: ${m.title}`);
  }
  if (m.url) {
    lines.push(`- **URL**: ${m.url}`);
  }
  const vp = formatViewport(m.viewport);
  if (vp) {
    lines.push(`- **Viewport**: ${vp}`);
  }
  if (m.width && m.height) {
    lines.push(`- **Image Dimensions**: ${m.width}x${m.height}`);
  }
  if (typeof m.privacyCount === "number" && m.privacyCount > 0) {
    lines.push(`- **Privacy Redactions**: ${m.privacyCount}`);
  }

  if (typeof m.note === "string" && m.note.trim().length > 0) {
    lines.push("");
    lines.push("## Note");
    lines.push(m.note.trim());
  }

  if (Array.isArray(m.callouts) && m.callouts.length > 0) {
    lines.push("");
    lines.push("## Callouts");
    m.callouts.forEach((callout, idx) => {
      if (typeof callout === "string") {
        lines.push(`${idx + 1}. ${callout}`);
      } else if (callout && typeof callout === "object") {
        const num = callout.number ?? callout.index ?? idx + 1;
        const label =
          callout.text ||
          callout.label ||
          callout.note ||
          callout.selector ||
          JSON.stringify(callout);
        const extras = [];
        if (callout.selector && callout.selector !== label) {
          extras.push(`\`${callout.selector}\``);
        }
        if (callout.x != null && callout.y != null) {
          extras.push(`(${Math.round(callout.x)}, ${Math.round(callout.y)})`);
        }
        lines.push(
          `${num}. ${label}${extras.length > 0 ? ` — ${extras.join(" ")}` : ""}`
        );
      }
    });
  } else if (typeof m.calloutCount === "number" && m.calloutCount > 0) {
    lines.push("");
    lines.push("## Callouts");
    lines.push(`- ${m.calloutCount} numbered callout(s) annotated on image.`);
  }

  if (Array.isArray(m.elements) && m.elements.length > 0) {
    lines.push("");
    lines.push("## DOM / CSS Context");
    m.elements.forEach((el, idx) => {
      if (typeof el === "string") {
        lines.push(`${idx + 1}. ${el}`);
        return;
      }
      if (!el || typeof el !== "object") {
        return;
      }
      const header =
        el.selector ||
        (el.tag ? `<${String(el.tag).toLowerCase()}>` : `Element #${idx + 1}`);
      const details = [];
      if (el.tag && el.selector && !el.selector.startsWith(el.tag.toLowerCase())) {
        details.push(`tag=\`${el.tag}\``);
      }
      if (typeof el.text === "string" && el.text.trim().length > 0) {
        const snippet = el.text.trim().slice(0, 120);
        details.push(`text="${snippet}"`);
      }
      if (el.rect && typeof el.rect === "object") {
        const r = el.rect;
        if (r.width != null && r.height != null) {
          details.push(
            `box=${Math.round(r.width)}x${Math.round(r.height)}` +
              (r.x != null && r.y != null
                ? `@(${Math.round(r.x)},${Math.round(r.y)})`
                : "")
          );
        }
      }
      if (el.styles && typeof el.styles === "object") {
        const cssPairs = Object.entries(el.styles)
          .slice(0, 12)
          .map(([k, v]) => `${k}: ${v}`);
        if (cssPairs.length > 0) {
          details.push(`css={ ${cssPairs.join("; ")} }`);
        }
      }
      lines.push(
        `${idx + 1}. \`${header}\`${details.length > 0 ? ` — ${details.join(" | ")}` : ""}`
      );
    });
  }

  if (
    typeof m.promptMarkdown === "string" &&
    m.promptMarkdown.trim().length > 0
  ) {
    lines.push("");
    lines.push("## Prompt Context");
    lines.push(m.promptMarkdown.trim());
  }

  return lines.join("\n");
}

function buildCaptureToolResult(entry) {
  const pngBuffer = fs.readFileSync(entry.pngPath);
  const base64 = pngBuffer.toString("base64");
  const markdown = formatCaptureMarkdown(entry);
  return {
    content: [
      {
        type: "image",
        data: base64,
        mimeType: "image/png",
      },
      {
        type: "text",
        text: markdown,
      },
    ],
  };
}

function summarizeCapture(entry) {
  const m = entry.meta || {};
  const calloutCount =
    typeof m.calloutCount === "number"
      ? m.calloutCount
      : Array.isArray(m.callouts)
        ? m.callouts.length
        : 0;
  return {
    id: entry.id,
    createdAt: m.createdAt || new Date(entry.sortMs).toISOString(),
    source: m.source || "unknown",
    note: typeof m.note === "string" ? m.note : "",
    url: typeof m.url === "string" ? m.url : "",
    calloutCount,
  };
}

const MCP_TOOLS = [
  {
    name: "dorazoom_get_latest_capture",
    description:
      "Retrieve the most recent annotated DoraZoom capture (PNG image + structured Markdown context with note, URL, viewport, callouts, and DOM/CSS metadata) from the local handoff spool.",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: "dorazoom_list_captures",
    description:
      "List recent DoraZoom captures stored in the local handoff spool with id, timestamp, source, note, URL, and callout count.",
    inputSchema: {
      type: "object",
      properties: {
        limit: {
          type: "integer",
          description: "Maximum number of recent captures to return (1-20, default 10).",
          minimum: 1,
          maximum: MAX_CAPTURES,
          default: 10,
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "dorazoom_get_capture",
    description:
      "Retrieve a specific DoraZoom capture by its id, returning both the annotated PNG image and structured Markdown metadata.",
    inputSchema: {
      type: "object",
      properties: {
        id: {
          type: "string",
          description: "Capture ID returned by dorazoom_list_captures or POST /handoff.",
        },
      },
      required: ["id"],
      additionalProperties: false,
    },
  },
  {
    name: "dorazoom_clear_captures",
    description:
      "Remove all captures from the local DoraZoom handoff spool and return the number of captures removed.",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: "dorazoom_get_timeline",
    description:
      "Retrieve the user's chronological, redacted local personal interaction timeline (scenes, emphasized focus text inside red circles/arrows/underlines/callouts, typed notes, and surrounding context) from ~/.personal-context/events.jsonl. Logs every read to audit.jsonl.",
    inputSchema: {
      type: "object",
      properties: {
        since_hours: {
          type: "number",
          description: "Lookback window in hours (1-720, default 24).",
          minimum: 1,
          maximum: 720,
          default: 24,
        },
        query: {
          type: "string",
          description: "Optional case-insensitive filter across app name, window title, emphasized focus text, notes, and context.",
        },
        app_id: {
          type: "string",
          description: "Optional case-insensitive filter matching scene.app_id or scene.app_name (e.g. 'cursor', 'com.apple.Safari').",
        },
        modality: {
          type: "string",
          description: "Optional exact modality filter (e.g. 'visual_focus', 'speech').",
        },
        limit: {
          type: "integer",
          description: "Maximum number of recent timeline events to return (1-50, default 20).",
          minimum: 1,
          maximum: 50,
          default: 20,
        },
      },
      additionalProperties: false,
    },
  },
];

function handleToolCall(spoolDir, name, args, clientName = "unknown") {
  const safeArgs = args && typeof args === "object" ? args : {};

  switch (name) {
    case "dorazoom_get_latest_capture": {
      const latest = resolveLatestCapture(spoolDir);
      if (!latest) {
        return {
          content: [
            {
              type: "text",
              text: `No DoraZoom captures found in local handoff spool (${spoolDir}). Capture a screenshot in DoraZoom or the DoraZoom browser extension and press Enter to hand it off.`,
            },
          ],
        };
      }
      return buildCaptureToolResult(latest);
    }

    case "dorazoom_list_captures": {
      let limit = 10;
      if (typeof safeArgs.limit === "number" && Number.isFinite(safeArgs.limit)) {
        limit = Math.max(1, Math.min(MAX_CAPTURES, Math.trunc(safeArgs.limit)));
      }
      const captures = scanCaptures(spoolDir)
        .slice(0, limit)
        .map(summarizeCapture);
      return {
        content: [
          {
            type: "text",
            text: JSON.stringify(
              {
                count: captures.length,
                captures,
              },
              null,
              2
            ),
          },
        ],
      };
    }

    case "dorazoom_get_capture": {
      const id = typeof safeArgs.id === "string" ? safeArgs.id.trim() : "";
      if (!id || id.includes("/") || id.includes("\\") || id.includes("..")) {
        return {
          isError: true,
          content: [
            {
              type: "text",
              text: `Invalid capture id: ${String(safeArgs.id ?? "")}`,
            },
          ],
        };
      }
      const captures = scanCaptures(spoolDir);
      const found = captures.find((c) => c.id === id);
      if (!found) {
        return {
          isError: true,
          content: [
            {
              type: "text",
              text: `Capture not found: ${id}`,
            },
          ],
        };
      }
      return buildCaptureToolResult(found);
    }

    case "dorazoom_clear_captures": {
      const removedCount = clearSpool(spoolDir);
      return {
        content: [
          {
            type: "text",
            text: JSON.stringify(
              {
                ok: true,
                removedCount,
              },
              null,
              2
            ),
          },
        ],
      };
    }

    case "dorazoom_get_timeline": {
      const sinceHours =
        typeof safeArgs.since_hours === "number" && Number.isFinite(safeArgs.since_hours)
          ? Math.max(1, Math.min(720, safeArgs.since_hours))
          : 24;
      const limit =
        typeof safeArgs.limit === "number" && Number.isFinite(safeArgs.limit)
          ? Math.max(1, Math.min(50, Math.trunc(safeArgs.limit)))
          : 20;
      const query = typeof safeArgs.query === "string" ? safeArgs.query.trim() : "";
      const appId = typeof safeArgs.app_id === "string" ? safeArgs.app_id.trim() : "";
      const modality = typeof safeArgs.modality === "string" ? safeArgs.modality.trim() : "";
      const contextDir = getContextDir();
      const events = readPersonalTimeline(contextDir, { sinceHours, query, appId, modality, limit });
      appendTimelineAudit(contextDir, {
        ts: new Date().toISOString(),
        client: clientName,
        tool: "dorazoom_get_timeline",
        since_hours: sinceHours,
        query: query || null,
        app_id: appId || null,
        modality: modality || null,
        returned_count: events.length,
      });
      return {
        content: [
          {
            type: "text",
            text: formatTimelineMarkdown(events, contextDir, { sinceHours, query, appId, modality }),
          },
        ],
      };
    }

    default:
      return {
        isError: true,
        content: [
          {
            type: "text",
            text: `Unknown tool: ${String(name)}`,
          },
        ],
      };
  }
}

function isAllowedOrigin(origin) {
  if (!origin) {
    return true;
  }
  return (
    origin.startsWith("chrome-extension://") ||
    origin.startsWith("moz-extension://")
  );
}

function sendJson(res, statusCode, body, extraHeaders = {}) {
  const payload = JSON.stringify(body);
  res.writeHead(statusCode, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(payload, "utf8"),
    ...extraHeaders,
  });
  res.end(payload);
}

function readRequestBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;

    req.on("data", (chunk) => {
      if (settled) return;
      total += chunk.length;
      if (total > maxBytes) {
        settled = true;
        const err = new Error("Payload too large");
        err.code = "PAYLOAD_TOO_LARGE";
        reject(err);
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });

    req.on("end", () => {
      if (settled) return;
      settled = true;
      resolve(Buffer.concat(chunks));
    });

    req.on("error", (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    });
  });
}

function resolveHttpPort(argv) {
  if (argv.includes("--no-http")) {
    return null;
  }
  const envVal = process.env.DORAZOOM_MCP_PORT;
  if (envVal === undefined || envVal === "") {
    return DEFAULT_HTTP_PORT;
  }
  const normalized = String(envVal).trim().toLowerCase();
  if (normalized === "off" || normalized === "false" || normalized === "none") {
    return null;
  }
  const parsed = Number.parseInt(normalized, 10);
  if (!Number.isInteger(parsed) || parsed < 0 || parsed > 65535) {
    return DEFAULT_HTTP_PORT;
  }
  if (parsed === 0) {
    return null;
  }
  return parsed;
}

function startHttpIngestServer(spoolDir, port) {
  if (port === null) {
    return null;
  }

  const server = http.createServer(async (req, res) => {
    const method = (req.method || "GET").toUpperCase();
    const urlPath = (req.url || "/").split("?")[0];
    const origin =
      typeof req.headers.origin === "string" ? req.headers.origin : "";
    const corsHeaders =
      origin && isAllowedOrigin(origin)
        ? {
            "Access-Control-Allow-Origin": origin,
            Vary: "Origin",
          }
        : {};

    if (urlPath === "/health" && method === "GET") {
      sendJson(
        res,
        200,
        { ok: true, service: SERVICE_NAME, version: SERVICE_VERSION },
        corsHeaders
      );
      return;
    }

    if (urlPath === "/handoff" && method === "OPTIONS") {
      if (origin && !isAllowedOrigin(origin)) {
        sendJson(res, 403, { ok: false, error: "Forbidden origin" });
        return;
      }
      res.writeHead(204, {
        ...corsHeaders,
        "Access-Control-Allow-Methods": "POST, OPTIONS",
        "Access-Control-Allow-Headers": "Content-Type",
        "Access-Control-Max-Age": "600",
      });
      res.end();
      return;
    }

    if (urlPath === "/handoff" && method === "POST") {
      if (!isAllowedOrigin(origin)) {
        sendJson(res, 403, { ok: false, error: "Forbidden origin" });
        return;
      }

      let rawBody;
      try {
        rawBody = await readRequestBody(req, MAX_BODY_BYTES);
      } catch (err) {
        if (err && err.code === "PAYLOAD_TOO_LARGE") {
          sendJson(
            res,
            413,
            { ok: false, error: "Payload exceeds 10 MB limit" },
            corsHeaders
          );
          return;
        }
        sendJson(
          res,
          400,
          { ok: false, error: "Failed to read request body" },
          corsHeaders
        );
        return;
      }

      let payload;
      try {
        payload = JSON.parse(rawBody.toString("utf8"));
      } catch {
        sendJson(res, 400, { ok: false, error: "Invalid JSON body" }, corsHeaders);
        return;
      }

      if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
        sendJson(
          res,
          400,
          { ok: false, error: "JSON body must be an object" },
          corsHeaders
        );
        return;
      }

      const pngBuffer = decodePngBase64(payload.imageBase64);
      if (!pngBuffer) {
        sendJson(
          res,
          400,
          { ok: false, error: "Invalid or missing PNG imageBase64" },
          corsHeaders
        );
        return;
      }

      if (pngBuffer.length > MAX_BODY_BYTES) {
        sendJson(
          res,
          413,
          { ok: false, error: "Decoded PNG exceeds 10 MB limit" },
          corsHeaders
        );
        return;
      }

      const effectiveSource =
        typeof payload.source === "string" && payload.source.trim().length > 0
          ? payload.source.trim()
          : origin
            ? "extension"
            : "http";

      try {
        const saved = saveCaptureToSpool(spoolDir, pngBuffer, {
          ...payload,
          source: effectiveSource,
        });
        appendTimelineEventFromHandoff(getContextDir(), saved, payload, effectiveSource);
        sendJson(
          res,
          201,
          { ok: true, id: saved.id, createdAt: saved.createdAt },
          corsHeaders
        );
      } catch (err) {
        sendJson(
          res,
          500,
          { ok: false, error: err instanceof Error ? err.message : "Spool write failed" },
          corsHeaders
        );
      }
      return;
    }

    sendJson(res, 404, { ok: false, error: "Not found" }, corsHeaders);
  });

  server.on("error", (err) => {
    // Silently skip HTTP server when another IDE instance already owns the port.
    if (err && err.code === "EADDRINUSE") {
      return;
    }
  });

  server.listen(port, "127.0.0.1");
  return server;
}

function printConfigAndExit() {
  const scriptPath = path.resolve(fileURLToPath(import.meta.url));
  const jsonSnippet = JSON.stringify(
    {
      mcpServers: {
        dorazoom: {
          command: "node",
          args: [scriptPath],
        },
      },
    },
    null,
    2
  );

  const output = [
    "# DoraZoom MCP Setup Snippets",
    "",
    "## 1. Cursor (~/.cursor/mcp.json)",
    jsonSnippet,
    "",
    "## 2. Claude Code (CLI)",
    `claude mcp add dorazoom -- node ${JSON.stringify(scriptPath)}`,
    "",
    "## 3. Codex (~/.codex/config.toml)",
    "[mcp_servers.dorazoom]",
    'command = "node"',
    `args = [${JSON.stringify(scriptPath)}]`,
    "",
    "## 4. Antigravity (mcp_config.json)",
    jsonSnippet,
    "",
    "## Available MCP Tools",
    "- dorazoom_get_latest_capture / dorazoom_list_captures / dorazoom_get_capture / dorazoom_clear_captures",
    "- dorazoom_get_timeline (reads ~/.personal-context/events.jsonl with 0600 permissions & audit.jsonl read log)",
    "",
  ].join("\n");

  process.stdout.write(output);
  process.exit(0);
}

function printHelpAndExit() {
  const output = [
    `${SERVICE_NAME} v${SERVICE_VERSION} — Local MCP bridge & personal context timeline reader`,
    "",
    "Usage: node mcp/dorazoom-mcp.mjs [--print-config | --no-http | --help]",
    "",
    "Tools exposed over stdio MCP:",
    "  dorazoom_get_latest_capture  Latest annotated capture PNG + DOM/CSS Markdown",
    "  dorazoom_list_captures       List recent captures in ~/.dorazoom/handoff",
    "  dorazoom_get_capture         Fetch a specific capture by id",
    "  dorazoom_clear_captures      Clear the local handoff spool",
    "  dorazoom_get_timeline        Query ~/.personal-context/events.jsonl (since_hours, query, app_id, modality, limit)",
    "",
  ].join("\n");
  process.stdout.write(output);
  process.exit(0);
}

function startStdioServer(spoolDir, httpServer) {
  let framingMode = "ndjson";
  let rxBuffer = Buffer.alloc(0);

  function sendMessage(msg) {
    const payload = JSON.stringify(msg);
    if (framingMode === "content-length") {
      const byteLen = Buffer.byteLength(payload, "utf8");
      process.stdout.write(`Content-Length: ${byteLen}\r\n\r\n${payload}`);
    } else {
      process.stdout.write(`${payload}\n`);
    }
  }

  let connectedClientName = "unknown";

  function handleJsonRpcObject(req) {
    if (!req || typeof req !== "object" || Array.isArray(req)) {
      sendMessage({
        jsonrpc: "2.0",
        id: null,
        error: { code: -32600, message: "Invalid Request" },
      });
      return;
    }

    const hasId = Object.prototype.hasOwnProperty.call(req, "id");
    const id = req.id;
    const method = req.method;
    const params = req.params;

    if (typeof method !== "string") {
      if (hasId) {
        sendMessage({
          jsonrpc: "2.0",
          id,
          error: { code: -32600, message: "Invalid Request: missing method" },
        });
      }
      return;
    }

    // Notifications (no id) never receive a JSON-RPC response.
    if (!hasId) {
      return;
    }

    switch (method) {
      case "initialize": {
        if (params && params.clientInfo && typeof params.clientInfo.name === "string" && params.clientInfo.name.trim()) {
          connectedClientName = params.clientInfo.name.trim();
        }
        const protocolVersion =
          params && typeof params.protocolVersion === "string"
            ? params.protocolVersion
            : DEFAULT_PROTOCOL_VERSION;
        sendMessage({
          jsonrpc: "2.0",
          id,
          result: {
            protocolVersion,
            capabilities: {
              tools: {},
            },
            serverInfo: {
              name: SERVICE_NAME,
              version: SERVICE_VERSION,
            },
          },
        });
        return;
      }

      case "ping": {
        sendMessage({
          jsonrpc: "2.0",
          id,
          result: {},
        });
        return;
      }

      case "tools/list": {
        sendMessage({
          jsonrpc: "2.0",
          id,
          result: {
            tools: MCP_TOOLS,
          },
        });
        return;
      }

      case "tools/call": {
        const toolName = params && typeof params.name === "string" ? params.name : "";
        const toolArgs = params && typeof params.arguments === "object" ? params.arguments : {};
        try {
          const result = handleToolCall(spoolDir, toolName, toolArgs, connectedClientName);
          sendMessage({
            jsonrpc: "2.0",
            id,
            result,
          });
        } catch (err) {
          sendMessage({
            jsonrpc: "2.0",
            id,
            result: {
              isError: true,
              content: [
                {
                  type: "text",
                  text: err instanceof Error ? err.message : "Tool execution failed",
                },
              ],
            },
          });
        }
        return;
      }

      default: {
        sendMessage({
          jsonrpc: "2.0",
          id,
          error: {
            code: -32601,
            message: `Method not found: ${method}`,
          },
        });
      }
    }
  }

  function processRawMessage(rawText) {
    const trimmed = rawText.trim();
    if (!trimmed) {
      return;
    }
    let parsed;
    try {
      parsed = JSON.parse(trimmed);
    } catch {
      sendMessage({
        jsonrpc: "2.0",
        id: null,
        error: { code: -32700, message: "Parse error" },
      });
      return;
    }
    handleJsonRpcObject(parsed);
  }

  function drainBuffer() {
    while (rxBuffer.length > 0) {
      // Trim leading CR/LF whitespace between messages.
      let start = 0;
      while (
        start < rxBuffer.length &&
        (rxBuffer[start] === 0x0d ||
          rxBuffer[start] === 0x0a ||
          rxBuffer[start] === 0x20 ||
          rxBuffer[start] === 0x09)
      ) {
        start += 1;
      }
      if (start > 0) {
        rxBuffer = rxBuffer.subarray(start);
      }
      if (rxBuffer.length === 0) {
        return;
      }

      // Check for Content-Length header framing.
      const prefixAscii = rxBuffer
        .subarray(0, Math.min(rxBuffer.length, 32))
        .toString("ascii")
        .toLowerCase();

      if (
        prefixAscii.startsWith("content-length:") ||
        prefixAscii.startsWith("content-type:")
      ) {
        let sepIdx = rxBuffer.indexOf("\r\n\r\n");
        let sepLen = 4;
        if (sepIdx === -1) {
          sepIdx = rxBuffer.indexOf("\n\n");
          sepLen = 2;
        }
        if (sepIdx === -1) {
          // Wait for complete headers.
          return;
        }
        const headerText = rxBuffer.subarray(0, sepIdx).toString("ascii");
        const match = headerText.match(/content-length\s*:\s*(\d+)/i);
        if (!match) {
          rxBuffer = rxBuffer.subarray(sepIdx + sepLen);
          continue;
        }
        const contentLength = Number.parseInt(match[1], 10);
        const bodyStart = sepIdx + sepLen;
        if (rxBuffer.length < bodyStart + contentLength) {
          // Wait for complete body.
          return;
        }
        framingMode = "content-length";
        const bodyBuf = rxBuffer.subarray(bodyStart, bodyStart + contentLength);
        rxBuffer = rxBuffer.subarray(bodyStart + contentLength);
        processRawMessage(bodyBuf.toString("utf8"));
        continue;
      }

      // Otherwise treat as newline-delimited JSON-RPC 2.0.
      const nlIdx = rxBuffer.indexOf(0x0a);
      if (nlIdx === -1) {
        return;
      }
      framingMode = "ndjson";
      const lineBuf = rxBuffer.subarray(0, nlIdx);
      rxBuffer = rxBuffer.subarray(nlIdx + 1);
      processRawMessage(lineBuf.toString("utf8"));
    }
  }

  process.stdin.on("data", (chunk) => {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, "utf8");
    rxBuffer = rxBuffer.length === 0 ? buf : Buffer.concat([rxBuffer, buf]);
    drainBuffer();
  });

  const shutdown = () => {
    if (httpServer) {
      try {
        httpServer.close();
      } catch {
        // Ignore close errors.
      }
    }
    process.exit(0);
  };

  process.stdin.on("end", shutdown);
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

function main() {
  const argv = process.argv.slice(2);
  if (argv.includes("--help") || argv.includes("-h")) {
    printHelpAndExit();
  }
  if (argv.includes("--print-config")) {
    printConfigAndExit();
  }

  const spoolDir = getSpoolDir();
  ensureSpoolDir(spoolDir);

  const httpPort = resolveHttpPort(argv);
  const httpServer = startHttpIngestServer(spoolDir, httpPort);
  startStdioServer(spoolDir, httpServer);
}

main();
