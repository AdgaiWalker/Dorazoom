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
const MAX_CONTEXT_BODY_BYTES = 64 * 1024;
const BLACKLISTED_BUNDLE_PREFIXES = [
  "com.agilebits.onepassword",
  "com.apple.keychainaccess",
  "com.apple.passwords",
  "com.bitwarden.desktop",
  "com.lastpass.lastpass",
  "com.dashlane.",
  "com.keepassxc.",
  "org.keepassx.",
];

function isBlacklistedBundleID(bundleID) {
  if (typeof bundleID !== "string") return false;
  const lower = bundleID.trim().toLowerCase();
  if (!lower) return false;
  return BLACKLISTED_BUNDLE_PREFIXES.some((p) => lower === p || lower.startsWith(p));
}

function writeBoundedTimelineEvent(contextDir, event) {
  let line = `${JSON.stringify(event)}\n`;
  if (Buffer.byteLength(line, "utf8") > MAX_TIMELINE_LINE_BYTES) {
    event.focus.surrounding_text = String(event.focus.surrounding_text || "").slice(0, 120);
    line = `${JSON.stringify(event)}\n`;
  }
  if (Buffer.byteLength(line, "utf8") > MAX_TIMELINE_LINE_BYTES) {
    event.focus.surrounding_text = "";
    event.focus.emphasized_text = (event.focus.emphasized_text || []).slice(0, 4).map((s) => String(s).slice(0, 80));
    event.focus.typed_notes = (event.focus.typed_notes || []).slice(0, 2).map((s) => String(s).slice(0, 80));
    event.focus.callouts = (event.focus.callouts || []).slice(0, 6);
    if (event.scene?.window_title) event.scene.window_title = String(event.scene.window_title).slice(0, 60);
    line = `${JSON.stringify(event)}\n`;
  }
  const bytes = Buffer.byteLength(line, "utf8");
  if (bytes > MAX_TIMELINE_LINE_BYTES) {
    return null;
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
  return bytes;
}

function appendOpenContextEvent(contextDir, payload) {
  const modality = typeof payload.modality === "string" ? payload.modality.trim() : "";
  const producer = typeof payload.producer === "string" ? payload.producer.trim() : "";
  if (!modality || !producer) {
    return { error: "Missing required non-empty 'modality' and 'producer' fields" };
  }

  const rawScene = payload.scene && typeof payload.scene === "object" ? payload.scene : {};
  const appID = typeof rawScene.app_id === "string" && rawScene.app_id.trim() ? rawScene.app_id.trim() : "unknown";
  if (isBlacklistedBundleID(appID)) {
    return { ok: true, dropped: "blacklisted_app" };
  }

  const nowIso = new Date().toISOString();
  const startMs = typeof payload.t_start === "string" ? Date.parse(payload.t_start) : NaN;
  const endMs = typeof payload.t_end === "string" ? Date.parse(payload.t_end) : NaN;
  const effectiveStartMs = Number.isFinite(startMs) ? startMs : Date.now();
  const effectiveEndMs = Number.isFinite(endMs) && endMs >= effectiveStartMs ? endMs : effectiveStartMs;
  const tStart = Number.isFinite(startMs) ? new Date(effectiveStartMs).toISOString() : nowIso;
  const tEnd = new Date(effectiveEndMs).toISOString();

  let redactionCount = Number.isFinite(Number(payload.redacted_count))
    ? Math.max(0, Math.trunc(Number(payload.redacted_count)))
    : 0;

  const appNameRedacted = redactWithCount(
    typeof rawScene.app_name === "string" && rawScene.app_name.trim() ? rawScene.app_name.trim().slice(0, 80) : appID
  );
  redactionCount += appNameRedacted.count;

  const rawWinTitle = typeof rawScene.window_title === "string" ? rawScene.window_title.trim().slice(0, 140) : "";
  const winTitleRedacted = redactWithCount(rawWinTitle);
  redactionCount += winTitleRedacted.count;

  const rawFocus = payload.focus && typeof payload.focus === "object" ? payload.focus : {};
  const emphasized = [];
  if (Array.isArray(rawFocus.emphasized_text)) {
    for (const item of rawFocus.emphasized_text.slice(0, 12)) {
      if (typeof item === "string" && item.trim()) {
        const r = redactWithCount(item.trim().slice(0, 200));
        redactionCount += r.count;
        if (r.text) emphasized.push(r.text);
      }
    }
  }
  const typedNotes = [];
  if (Array.isArray(rawFocus.typed_notes)) {
    for (const item of rawFocus.typed_notes.slice(0, 8)) {
      if (typeof item === "string" && item.trim()) {
        const r = redactWithCount(item.trim().slice(0, 240));
        redactionCount += r.count;
        if (r.text) typedNotes.push(r.text);
      }
    }
  }
  const callouts = [];
  if (Array.isArray(rawFocus.callouts)) {
    rawFocus.callouts.slice(0, 12).forEach((c, idx) => {
      if (c && typeof c === "object" && typeof c.target_text === "string" && c.target_text.trim()) {
        const step = Number.isFinite(Number(c.step)) ? Math.trunc(Number(c.step)) : idx + 1;
        const r = redactWithCount(c.target_text.trim().slice(0, 140));
        redactionCount += r.count;
        if (r.text) callouts.push({ step, target_text: r.text });
      }
    });
  }
  const gestureKinds = Array.isArray(rawFocus.gesture_kinds)
    ? rawFocus.gesture_kinds.filter((g) => typeof g === "string" && g.trim()).map((g) => g.trim()).slice(0, 8)
    : [];
  const rawSurrounding = typeof rawFocus.surrounding_text === "string" ? rawFocus.surrounding_text.trim().slice(0, 360) : "";
  const surroundingRedacted = redactWithCount(rawSurrounding);
  redactionCount += surroundingRedacted.count;

  const id =
    typeof payload.id === "string" && /^evt_[A-Za-z0-9_-]{4,40}$/.test(payload.id.trim())
      ? payload.id.trim()
      : `evt_${crypto.randomBytes(6).toString("hex")}`;

  const intent =
    typeof payload.intent === "string" && payload.intent.trim()
      ? payload.intent.trim().slice(0, 80)
      : `${modality}.event`;

  const event = {
    schema: "personal-context/v1",
    id,
    t_start: tStart,
    t_end: tEnd,
    modality,
    producer,
    scene: {
      app_id: appID,
      app_name: appNameRedacted.text || appID,
      ...(winTitleRedacted.text ? { window_title: winTitleRedacted.text } : {}),
    },
    intent,
    focus: {
      emphasized_text: emphasized,
      typed_notes: typedNotes,
      callouts,
      gesture_kinds: gestureKinds,
      surrounding_text: surroundingRedacted.text,
    },
    habit: null,
    redacted_count: redactionCount,
    artifact_ref: typeof payload.artifact_ref === "string" && payload.artifact_ref.trim() ? payload.artifact_ref.trim().slice(0, 200) : null,
  };

  const bytes = writeBoundedTimelineEvent(contextDir, event);
  if (!bytes) {
    return { error: "Event exceeds maximum atomic line size (3800 bytes)" };
  }
  return { ok: true, id: event.id, redacted_count: event.redacted_count, bytes };
}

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

    writeBoundedTimelineEvent(contextDir, event);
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

function eventIntervalMs(evt) {
  const s = Date.parse(evt.t_start || evt.t_end || "");
  const e = Date.parse(evt.t_end || evt.t_start || "");
  const start = Number.isFinite(s) ? s : 0;
  const end = Number.isFinite(e) && e >= start ? e : start;
  return { start, end };
}

function clusterTimelineEpisodes(events, gapMinutes = 5) {
  if (!Array.isArray(events) || events.length === 0) return [];
  const sorted = [...events].sort((a, b) => eventIntervalMs(a).start - eventIntervalMs(b).start);
  const gapMs = Math.max(1, gapMinutes) * 60 * 1000;
  const episodes = [];
  let current = null;

  for (const evt of sorted) {
    const iv = eventIntervalMs(evt);
    if (!current || iv.start - current.endMs > gapMs) {
      current = {
        index: episodes.length + 1,
        startMs: iv.start,
        endMs: iv.end,
        startIso: evt.t_start || evt.t_end || "",
        endIso: evt.t_end || evt.t_start || "",
        events: [evt],
        appFlow: [],
      };
      episodes.push(current);
    } else {
      current.events.push(evt);
      if (iv.end >= current.endMs) {
        current.endMs = iv.end;
        current.endIso = evt.t_end || evt.t_start || current.endIso;
      }
    }
    const appLabel = redactTimelineText(evt.scene?.app_name || evt.scene?.app_id || "Unknown");
    if (current.appFlow[current.appFlow.length - 1] !== appLabel) {
      current.appFlow.push(appLabel);
    }
  }
  return episodes;
}

function summarizeEventSnippet(evt) {
  const emph = Array.isArray(evt.focus?.emphasized_text)
    ? evt.focus.emphasized_text.map(redactTimelineText).filter(Boolean)
    : [];
  if (emph.length > 0) return emph.slice(0, 2).join(" | ").slice(0, 120);
  const notes = Array.isArray(evt.focus?.typed_notes)
    ? evt.focus.typed_notes.map(redactTimelineText).filter(Boolean)
    : [];
  if (notes.length > 0) return notes[0].slice(0, 120);
  return redactTimelineText(evt.focus?.surrounding_text || "").slice(0, 100);
}

function computeCrossModalAlignments(events, alignWindowSeconds = 15) {
  const map = new Map();
  if (!Array.isArray(events) || events.length < 2 || alignWindowSeconds <= 0) return map;
  const winMs = alignWindowSeconds * 1000;
  const intervals = events.map((e) => eventIntervalMs(e));

  for (let i = 0; i < events.length; i++) {
    const a = events[i];
    const modA = String(a.modality || "visual_focus").toLowerCase();
    for (let j = i + 1; j < events.length; j++) {
      const b = events[j];
      const modB = String(b.modality || "visual_focus").toLowerCase();
      if (modA === modB) continue;
      const ivA = intervals[i];
      const ivB = intervals[j];
      if (ivA.start - winMs <= ivB.end && ivB.start - winMs <= ivA.end) {
        const keyA = a.id || `idx_${i}`;
        const keyB = b.id || `idx_${j}`;
        const snipB = summarizeEventSnippet(b);
        const snipA = summarizeEventSnippet(a);
        if (snipB) {
          if (!map.has(keyA)) map.set(keyA, []);
          map.get(keyA).push({ modality: b.modality || "other", id: b.id || "", snippet: snipB });
        }
        if (snipA) {
          if (!map.has(keyB)) map.set(keyB, []);
          map.get(keyB).push({ modality: a.modality || "other", id: a.id || "", snippet: snipA });
        }
      }
    }
  }
  return map;
}

function formatTimelineMarkdown(
  events,
  contextDir,
  { sinceHours, query, appId, modality, groupEpisodes = true, episodeGapMinutes = 5, alignWindowSeconds = 15 }
) {
  const filterParts = [`last ${sinceHours}h`];
  if (appId) filterParts.push(`app_id: "${appId}"`);
  if (modality) filterParts.push(`modality: "${modality}"`);
  if (query) filterParts.push(`query: "${query}"`);
  const filterDesc = filterParts.join(", ");

  if (events.length === 0) {
    return `No personal context timeline events found in ${contextDir} (window: ${filterDesc}).`;
  }

  const alignedMap = computeCrossModalAlignments(events, alignWindowSeconds);
  const episodes = groupEpisodes ? clusterTimelineEpisodes(events, episodeGapMinutes) : null;

  const lines = [
    `# Personal Interaction Timeline (${events.length} event${events.length === 1 ? "" : "s"}, ${filterDesc})`,
  ];

  if (episodes && episodes.length > 0) {
    const flowSummary = episodes.map((ep) => ep.appFlow.join(" -> ")).join(" | ");
    lines.push(`- **Episodes**: ${episodes.length} (gap ≤ ${episodeGapMinutes}m) · **Scene Flow**: ${flowSummary}`);
  }
  lines.push("");

  const renderEvent = (evt, idx) => {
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
    const gestures = Array.isArray(evt.focus?.gesture_kinds) ? evt.focus.gesture_kinds : [];
    const isPlainSnip =
      String(evt.intent || "").startsWith("snip.") ||
      (gestures.length > 0 && gestures.every((g) => g === "snip_region" || g === "snip_ocr"));
    // Legacy snip.* records copied the first 6 lines into emphasized_text; omit the duplicate when Context is present.
    if (emphasized.length > 0 && !(isPlainSnip && surrounding)) {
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
    const aligned = alignedMap.get(evt.id || `idx_${idx}`) || [];
    for (const link of aligned.slice(0, 3)) {
      lines.push(`- **Aligned ${redactTimelineText(link.modality)} (±${alignWindowSeconds}s)**: ${link.snippet}`);
    }
    if (evt.artifact_ref) {
      lines.push(`- **Artifact**: \`${redactTimelineText(String(evt.artifact_ref))}\``);
    }
    lines.push("");
  };

  if (episodes) {
    let globalIdx = 0;
    for (const ep of episodes) {
      lines.push(
        `### Episode ${ep.index} (${redactTimelineText(ep.startIso)} -> ${redactTimelineText(ep.endIso)} · ${ep.events.length} event${ep.events.length === 1 ? "" : "s"} · ${ep.appFlow.join(" -> ")})`
      );
      lines.push("");
      for (const evt of ep.events) {
        renderEvent(evt, globalIdx++);
      }
    }
  } else {
    events.forEach((evt, idx) => renderEvent(evt, idx));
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
        group_episodes: {
          type: "boolean",
          description: "Group contiguous events into working episodes with Scene Flow summary (default true).",
          default: true,
        },
        episode_gap_minutes: {
          type: "number",
          description: "Idle gap in minutes that splits working episodes (1-60, default 5).",
          minimum: 1,
          maximum: 60,
          default: 5,
        },
        align_window_seconds: {
          type: "number",
          description: "Temporal window in seconds for cross-modal alignment e.g. speech <-> visual_focus (0-120, default 15).",
          minimum: 0,
          maximum: 120,
          default: 15,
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
      const groupEpisodes = safeArgs.group_episodes !== false;
      const episodeGapMinutes =
        typeof safeArgs.episode_gap_minutes === "number" && Number.isFinite(safeArgs.episode_gap_minutes)
          ? Math.max(1, Math.min(60, safeArgs.episode_gap_minutes))
          : 5;
      const alignWindowSeconds =
        typeof safeArgs.align_window_seconds === "number" && Number.isFinite(safeArgs.align_window_seconds)
          ? Math.max(0, Math.min(120, safeArgs.align_window_seconds))
          : 15;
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
            text: formatTimelineMarkdown(events, contextDir, {
              sinceHours,
              query,
              appId,
              modality,
              groupEpisodes,
              episodeGapMinutes,
              alignWindowSeconds,
            }),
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

    if (urlPath === "/context/events" && method === "OPTIONS") {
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

    if (urlPath === "/context/events" && method === "POST") {
      if (!isAllowedOrigin(origin)) {
        sendJson(res, 403, { ok: false, error: "Forbidden origin" });
        return;
      }

      let rawBody;
      try {
        rawBody = await readRequestBody(req, MAX_CONTEXT_BODY_BYTES);
      } catch (err) {
        if (err && err.code === "PAYLOAD_TOO_LARGE") {
          sendJson(res, 413, { ok: false, error: "Payload exceeds 64 KB limit" }, corsHeaders);
          return;
        }
        sendJson(res, 400, { ok: false, error: "Failed to read request body" }, corsHeaders);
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
        sendJson(res, 400, { ok: false, error: "JSON body must be an object" }, corsHeaders);
        return;
      }

      const result = appendOpenContextEvent(getContextDir(), payload);
      if (result.error) {
        sendJson(res, 400, { ok: false, error: result.error }, corsHeaders);
        return;
      }
      sendJson(res, result.dropped ? 200 : 201, result, corsHeaders);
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
    `${SERVICE_NAME} v${SERVICE_VERSION} — Local MCP bridge & cross-modal personal context kernel`,
    "",
    "Usage: node mcp/dorazoom-mcp.mjs [--print-config | --stats | --no-http | --help]",
    "",
    "Tools exposed over stdio MCP:",
    "  dorazoom_get_latest_capture  Latest annotated capture PNG + DOM/CSS Markdown",
    "  dorazoom_list_captures       List recent captures in ~/.dorazoom/handoff",
    "  dorazoom_get_capture         Fetch a specific capture by id",
    "  dorazoom_clear_captures      Clear the local handoff spool",
    "  dorazoom_get_timeline        Query ~/.personal-context/events.jsonl with episode clustering & cross-modal alignment",
    "",
    "Localhost HTTP endpoints (127.0.0.1:47831):",
    "  POST /handoff                Receive browser extension PNG + DOM/CSS handoff",
    "  POST /context/events         Open fail-closed personal-context/v1 ingest for speech & external producers",
    "",
  ].join("\n");
  process.stdout.write(output);
  process.exit(0);
}

function printStatsAndExit() {
  const contextDir = getContextDir();
  const eventsPath = path.join(contextDir, "events.jsonl");
  const auditPath = path.join(contextDir, "audit.jsonl");
  const dirMode = fs.existsSync(contextDir) ? (fs.statSync(contextDir).mode & 0o777).toString(8) : "missing";
  const eventsExists = fs.existsSync(eventsPath);
  const eventsMode = eventsExists ? (fs.statSync(eventsPath).mode & 0o777).toString(8) : "missing";
  const eventsBytes = eventsExists ? fs.statSync(eventsPath).size : 0;
  const auditExists = fs.existsSync(auditPath);
  const auditMode = auditExists ? (fs.statSync(auditPath).mode & 0o777).toString(8) : "missing";

  const parsed = [];
  let badLines = 0;
  let redactedTotal = 0;
  const modalities = {};
  const producers = {};
  const intents = {};
  const apps = {};

  if (eventsExists) {
    const raw = fs.readFileSync(eventsPath, "utf8");
    for (const line of raw.split("\n")) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      try {
        const evt = JSON.parse(trimmed);
        parsed.push(evt);
        const mod = evt.modality || "unknown";
        modalities[mod] = (modalities[mod] || 0) + 1;
        const prod = evt.producer || "unknown";
        producers[prod] = (producers[prod] || 0) + 1;
        const intent = evt.intent || "unknown";
        intents[intent] = (intents[intent] || 0) + 1;
        const app = evt.scene?.app_id || "unknown";
        apps[app] = (apps[app] || 0) + 1;
        redactedTotal += Number(evt.redacted_count) || 0;
      } catch {
        badLines += 1;
      }
    }
  }

  let auditReads = 0;
  if (auditExists) {
    auditReads = fs.readFileSync(auditPath, "utf8").split("\n").filter((l) => l.trim()).length;
  }

  const episodes = clusterTimelineEpisodes(parsed, 5);
  const topApps = Object.entries(apps)
    .sort((a, b) => b[1] - a[1])
    .slice(0, 6)
    .map(([k, v]) => `${k} (${v})`)
    .join(", ");

  const lines = [
    `Personal Context Kernel Stats (${contextDir})`,
    `  Directory mode : ${dirMode} (expected 700)`,
    `  events.jsonl   : ${parsed.length} events, ${eventsBytes} bytes, mode=${eventsMode}, bad_lines=${badLines}`,
    `  audit.jsonl    : ${auditReads} agent reads, mode=${auditMode}`,
    `  Episodes (5m)  : ${episodes.length}`,
    `  Redacted total : ${redactedTotal}`,
    `  Modalities     : ${JSON.stringify(modalities)}`,
    `  Producers      : ${JSON.stringify(producers)}`,
    `  Intents        : ${JSON.stringify(intents)}`,
    `  Top Apps       : ${topApps || "(none)"}`,
  ];
  process.stdout.write(lines.join("\n") + "\n");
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
  if (argv.includes("--stats")) {
    printStatsAndExit();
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
