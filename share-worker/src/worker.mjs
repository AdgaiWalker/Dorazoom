const SERVICE_NAME = "dorazoom-share";
const SERVICE_VERSION = "1.1.0";

const MAX_IMAGE_BYTES = 8 * 1024 * 1024; // 8 MiB
const MAX_JSON_BYTES = Math.ceil((MAX_IMAGE_BYTES * 4) / 3) + 65536;
const DEFAULT_TTL_SECONDS = 7 * 24 * 60 * 60; // 604800s (7 days)
const MAX_TTL_SECONDS = 7 * 24 * 60 * 60; // 604800s (7 days)
const MAX_TITLE_LENGTH = 140;
const MAX_SOURCE_LENGTH = 64;

const SHARE_ID_LENGTH = 22;
const DELETE_TOKEN_LENGTH = 32;
const SHARE_ID_PATTERN = /^[0-9A-Za-z]{16,32}$/;
const BASE62_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

const ALLOWED_IMAGE_MIMES = new Set(["image/png", "image/jpeg", "image/webp"]);
const MIME_TO_EXT = Object.freeze({
  "image/png": "png",
  "image/jpeg": "jpg",
  "image/webp": "webp",
});

const CORS_HEADERS = Object.freeze({
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Allow-Headers":
    "Content-Type, Authorization, X-DoraZoom-Title, X-DoraZoom-Lang, X-DoraZoom-Source",
});

const HTML_SECURITY_HEADERS = Object.freeze({
  "Content-Security-Policy":
    "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
});

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function randomBase62(length) {
  const out = new Array(length);
  const maxValid = 248; // 62 * 4, avoids modulo bias
  const buf = new Uint8Array(Math.max(32, length * 2));
  let idx = 0;

  while (idx < length) {
    crypto.getRandomValues(buf);
    for (let i = 0; i < buf.length && idx < length; i++) {
      const value = buf[i];
      if (value < maxValid) {
        out[idx++] = BASE62_ALPHABET[value % 62];
      }
    }
  }
  return out.join("");
}

async function sha256Bytes(input) {
  const encoded = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest("SHA-256", encoded);
  return new Uint8Array(digest);
}

function bytesToHex(bytes) {
  let hex = "";
  for (let i = 0; i < bytes.length; i++) {
    hex += bytes[i].toString(16).padStart(2, "0");
  }
  return hex;
}

function hexToBytes(hex) {
  if (typeof hex !== "string" || hex.length !== 64 || !/^[0-9a-f]{64}$/i.test(hex)) {
    return null;
  }
  const bytes = new Uint8Array(32);
  for (let i = 0; i < 32; i++) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

function constantTimeEqual32(a, b) {
  const validLengths = a instanceof Uint8Array && b instanceof Uint8Array && a.length === 32 && b.length === 32;
  const left = a instanceof Uint8Array && a.length === 32 ? a : new Uint8Array(32);
  const right = b instanceof Uint8Array && b.length === 32 ? b : new Uint8Array(32);
  let diff = validLengths ? 0 : 1;
  for (let i = 0; i < 32; i++) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

function detectImageMimeType(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.byteLength < 12) {
    // JPEG can theoretically be as small as 3+ bytes, check JPEG if >= 3
    if (
      bytes instanceof Uint8Array &&
      bytes.byteLength >= 3 &&
      bytes[0] === 0xff &&
      bytes[1] === 0xd8 &&
      bytes[2] === 0xff
    ) {
      return "image/jpeg";
    }
    if (
      bytes instanceof Uint8Array &&
      bytes.byteLength >= 8 &&
      bytes[0] === 0x89 &&
      bytes[1] === 0x50 &&
      bytes[2] === 0x4e &&
      bytes[3] === 0x47 &&
      bytes[4] === 0x0d &&
      bytes[5] === 0x0a &&
      bytes[6] === 0x1a &&
      bytes[7] === 0x0a
    ) {
      return "image/png";
    }
    return null;
  }

  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return "image/png";
  }

  // JPEG: FF D8 FF
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return "image/jpeg";
  }

  // WebP: RIFF....WEBP
  if (
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    return "image/webp";
  }

  return null;
}

async function readBoundedBytes(request, maxBytes) {
  const contentLengthHeader = request.headers.get("Content-Length");
  if (contentLengthHeader !== null) {
    const declared = Number(contentLengthHeader);
    if (Number.isFinite(declared) && declared > maxBytes) {
      throw new HttpError(413, `Payload exceeds maximum allowed size of ${MAX_IMAGE_BYTES} bytes.`);
    }
  }

  if (!request.body) {
    return new Uint8Array(0);
  }

  const reader = request.body.getReader();
  const chunks = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) {
        break;
      }
      if (!value || value.byteLength === 0) {
        continue;
      }
      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        await reader.cancel();
        throw new HttpError(413, `Payload exceeds maximum allowed size of ${MAX_IMAGE_BYTES} bytes.`);
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const result = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    result.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return result;
}

function decodeBase64ToBytes(rawBase64) {
  if (typeof rawBase64 !== "string" || rawBase64.trim().length === 0) {
    throw new HttpError(400, "Missing imageBase64 field.");
  }

  let cleaned = rawBase64.trim();
  const dataUrlMatch = cleaned.match(/^data:[^;]+;base64,(.+)$/s);
  if (dataUrlMatch) {
    cleaned = dataUrlMatch[1];
  }
  cleaned = cleaned.replace(/\s+/g, "");

  // Fast upper-bound check before allocating decoded buffer
  const padding = cleaned.endsWith("==") ? 2 : cleaned.endsWith("=") ? 1 : 0;
  const estimatedBytes = Math.floor((cleaned.length * 3) / 4) - padding;
  if (estimatedBytes > MAX_IMAGE_BYTES) {
    throw new HttpError(413, `Image exceeds maximum allowed size of ${MAX_IMAGE_BYTES} bytes.`);
  }

  let binary;
  try {
    binary = atob(cleaned);
  } catch {
    throw new HttpError(400, "Invalid base64 image payload.");
  }

  if (binary.length > MAX_IMAGE_BYTES) {
    throw new HttpError(413, `Image exceeds maximum allowed size of ${MAX_IMAGE_BYTES} bytes.`);
  }

  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function decodeHeaderValue(value) {
  if (typeof value !== "string") {
    return "";
  }
  if (value.includes("%")) {
    try {
      return decodeURIComponent(value);
    } catch {
      return value;
    }
  }
  return value;
}

function sanitizeText(value, maxLength) {
  if (typeof value !== "string") {
    return "";
  }
  const cleaned = value.replace(/[\u0000-\u001f\u007f]+/g, " ").trim();
  return cleaned.length > maxLength ? cleaned.slice(0, maxLength).trim() : cleaned;
}

function normalizeLang(explicitLang, acceptLanguage) {
  const candidates = [explicitLang, acceptLanguage];
  for (const candidate of candidates) {
    if (typeof candidate !== "string" || candidate.trim().length === 0) {
      continue;
    }
    const lower = candidate.toLowerCase();
    if (lower.startsWith("zh") || lower.includes("zh-")) {
      return "zh";
    }
    if (lower.startsWith("en") || lower.includes("en-")) {
      return "en";
    }
  }
  return "en";
}

function clampTtlSeconds(rawTtl) {
  if (rawTtl === undefined || rawTtl === null || rawTtl === "") {
    return DEFAULT_TTL_SECONDS;
  }
  const parsed = Number(rawTtl);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    return DEFAULT_TTL_SECONDS;
  }
  return Math.min(MAX_TTL_SECONDS, Math.max(1, Math.floor(parsed)));
}

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "application/json; charset=utf-8",
      "X-Content-Type-Options": "nosniff",
      ...extraHeaders,
    },
  });
}

function htmlResponse(html, status = 200, extraHeaders = {}) {
  return new Response(html, {
    status,
    headers: {
      ...HTML_SECURITY_HEADERS,
      "Content-Type": "text/html; charset=utf-8",
      ...extraHeaders,
    },
  });
}

function shareKey(id) {
  return `shares/${id}`;
}

function renderStatusHtml({ status, lang, title, heading, message }) {
  const isZh = lang === "zh";
  const ctaLabel = isZh ? "了解 DoraZoom" : "Explore DoraZoom";
  const html = `<!doctype html>
<html lang="${isZh ? "zh-CN" : "en"}">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${escapeHtml(title)} — DoraZoom</title>
  <style>
    :root { color-scheme: dark light; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      padding: 24px;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif;
      background: #0b0d12;
      color: #f4f6fb;
    }
    .card {
      max-width: 460px;
      width: 100%;
      padding: 32px;
      border-radius: 20px;
      background: #141821;
      border: 1px solid rgba(255, 255, 255, 0.1);
      text-align: center;
    }
    .code {
      display: inline-block;
      font-size: 12px;
      font-weight: 600;
      letter-spacing: 0.08em;
      padding: 4px 10px;
      border-radius: 999px;
      background: rgba(99, 102, 241, 0.18);
      color: #a5b4fc;
      margin-bottom: 14px;
    }
    h1 { margin: 0 0 10px; font-size: 22px; }
    p { margin: 0 0 24px; color: #9ca3af; line-height: 1.6; font-size: 15px; }
    a.btn {
      display: inline-block;
      padding: 10px 18px;
      border-radius: 10px;
      background: #6366f1;
      color: #fff;
      text-decoration: none;
      font-weight: 600;
      font-size: 14px;
    }
  </style>
</head>
<body>
  <main class="card">
    <span class="code">${status}</span>
    <h1>${escapeHtml(heading)}</h1>
    <p>${escapeHtml(message)}</p>
    <a class="btn" href="https://dorazoom.iwalk.pro/#get-started">${escapeHtml(ctaLabel)}</a>
  </main>
</body>
</html>`;
  return htmlResponse(html, status, { "Cache-Control": "no-store" });
}

function renderViewerHtml({ id, origin, title, mimeType, lang, expiresAt }) {
  const isZh = lang === "zh";
  const defaultTitle = isZh ? "DoraZoom 标注截图" : "DoraZoom Annotated Capture";
  const displayTitle = title || defaultTitle;
  const escapedTitle = escapeHtml(displayTitle);
  const pageUrl = `${origin}/s/${id}`;
  const imageUrl = `${origin}/i/${id}`;
  const ext = MIME_TO_EXT[mimeType] || "png";
  const downloadFilename = `dorazoom-${id}.${ext}`;

  const expiryBadge = isZh
    ? "7 天后自动销毁 · 隐私优先"
    : "Auto-expires in 7 days · Privacy-first";

  const ogDescription = isZh
    ? "使用 DoraZoom 创建的隐私优先标注截图，7 天后自动销毁。"
    : "Privacy-first annotated capture created with DoraZoom. Auto-expires in 7 days.";

  const downloadLabel = isZh ? "下载 PNG" : "Download PNG";
  const ctaTitle = isZh
    ? "用 DoraZoom 3 秒做出高颜值聚焦标注图"
    : "Create crisp spotlight & annotated captures in seconds with DoraZoom";
  const ctaSubtitle = isZh
    ? "原生 macOS 聚焦放大、隐私打码与一键分享。"
    : "Native macOS spotlight zoom, fail-closed privacy blur, and instant sharing.";
  const getStartedLabel = isZh ? "立即获取 DoraZoom" : "Get Started";
  const playgroundLabel = isZh ? "在线体验 Playground" : "Try Playground";
  const expiresIso = Number.isFinite(expiresAt) ? new Date(expiresAt).toISOString() : "";

  const html = `<!doctype html>
<html lang="${isZh ? "zh-CN" : "en"}">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${escapedTitle} — DoraZoom</title>
  <meta name="description" content="${escapeHtml(ogDescription)}" />
  <meta property="og:type" content="website" />
  <meta property="og:title" content="${escapedTitle}" />
  <meta property="og:description" content="${escapeHtml(ogDescription)}" />
  <meta property="og:image" content="${escapeHtml(imageUrl)}" />
  <meta property="og:url" content="${escapeHtml(pageUrl)}" />
  <meta name="twitter:card" content="summary_large_image" />
  <meta name="twitter:title" content="${escapedTitle}" />
  <meta name="twitter:description" content="${escapeHtml(ogDescription)}" />
  <meta name="twitter:image" content="${escapeHtml(imageUrl)}" />
  <style>
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", sans-serif;
      background: radial-gradient(circle at top, #171c2b 0%, #0b0d12 58%);
      color: #f4f6fb;
      display: flex;
      flex-direction: column;
    }
    .shell {
      width: 100%;
      max-width: 1040px;
      margin: 0 auto;
      padding: 24px 20px 40px;
      display: flex;
      flex-direction: column;
      gap: 20px;
      flex: 1;
    }
    .topbar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
    }
    .brand {
      display: inline-flex;
      align-items: center;
      gap: 10px;
      color: #fff;
      text-decoration: none;
      font-weight: 700;
      font-size: 16px;
    }
    .dot {
      width: 10px;
      height: 10px;
      border-radius: 999px;
      background: linear-gradient(135deg, #818cf8, #38bdf8);
      box-shadow: 0 0 12px rgba(129, 140, 248, 0.7);
    }
    .actions {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 10px;
    }
    .badge {
      display: inline-flex;
      align-items: center;
      padding: 6px 12px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 600;
      color: #c7d2fe;
      background: rgba(99, 102, 241, 0.16);
      border: 1px solid rgba(129, 140, 248, 0.35);
    }
    .btn {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      padding: 8px 16px;
      border-radius: 10px;
      font-size: 14px;
      font-weight: 600;
      text-decoration: none;
      transition: opacity 0.15s ease;
    }
    .btn:hover { opacity: 0.9; }
    .btn-primary { background: #6366f1; color: #fff; }
    .btn-secondary {
      background: rgba(255, 255, 255, 0.08);
      color: #f4f6fb;
      border: 1px solid rgba(255, 255, 255, 0.14);
    }
    .title {
      margin: 0;
      font-size: clamp(18px, 2.6vw, 24px);
      font-weight: 650;
      line-height: 1.35;
      word-break: break-word;
    }
    .stage {
      border-radius: 18px;
      background: rgba(15, 19, 29, 0.9);
      border: 1px solid rgba(255, 255, 255, 0.1);
      padding: 16px;
      display: grid;
      place-items: center;
      box-shadow: 0 24px 60px rgba(0, 0, 0, 0.45);
    }
    .stage img {
      display: block;
      max-width: 100%;
      max-height: 75vh;
      width: auto;
      height: auto;
      border-radius: 12px;
    }
    .cta {
      margin-top: auto;
      border-radius: 18px;
      padding: 20px 24px;
      background: linear-gradient(135deg, rgba(99, 102, 241, 0.2), rgba(56, 189, 248, 0.12));
      border: 1px solid rgba(129, 140, 248, 0.32);
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
    }
    .cta h2 { margin: 0 0 4px; font-size: 16px; }
    .cta p { margin: 0; font-size: 13px; color: #cbd5e1; }
    .cta-links { display: flex; flex-wrap: wrap; gap: 10px; }
  </style>
</head>
<body>
  <main class="shell">
    <header class="topbar">
      <a class="brand" href="https://dorazoom.iwalk.pro/#get-started">
        <span class="dot" aria-hidden="true"></span>
        <span>DoraZoom</span>
      </a>
      <div class="actions">
        <span class="badge" title="${escapeHtml(expiresIso)}">${escapeHtml(expiryBadge)}</span>
        <a class="btn btn-primary" href="${escapeHtml(imageUrl)}" download="${escapeHtml(downloadFilename)}">${escapeHtml(downloadLabel)}</a>
      </div>
    </header>
    <h1 class="title">${escapedTitle}</h1>
    <section class="stage">
      <img src="${escapeHtml(imageUrl)}" alt="${escapedTitle}" loading="eager" decoding="async" />
    </section>
    <aside class="cta">
      <div>
        <h2>${escapeHtml(ctaTitle)}</h2>
        <p>${escapeHtml(ctaSubtitle)}</p>
      </div>
      <div class="cta-links">
        <a class="btn btn-primary" href="https://dorazoom.iwalk.pro/#get-started">${escapeHtml(getStartedLabel)}</a>
        <a class="btn btn-secondary" href="https://dorazoom.iwalk.pro/#playground">${escapeHtml(playgroundLabel)}</a>
      </div>
    </aside>
  </main>
</body>
</html>`;

  return htmlResponse(html, 200, { "Cache-Control": "private, max-age=300" });
}

async function handleCreateShare(request, env, url) {
  const rawContentType = (request.headers.get("Content-Type") || "").split(";")[0].trim().toLowerCase();

  let imageBytes;
  let titleRaw = decodeHeaderValue(request.headers.get("X-DoraZoom-Title") || "");
  let langRaw = request.headers.get("X-DoraZoom-Lang") || "";
  let ttlRaw;

  if (rawContentType === "application/json") {
    const jsonBytes = await readBoundedBytes(request, MAX_JSON_BYTES);
    let payload;
    try {
      payload = JSON.parse(new TextDecoder().decode(jsonBytes));
    } catch {
      throw new HttpError(400, "Invalid JSON request body.");
    }
    if (!payload || typeof payload !== "object") {
      throw new HttpError(400, "JSON body must be an object.");
    }
    imageBytes = decodeBase64ToBytes(payload.imageBase64);
    if (typeof payload.title === "string") {
      titleRaw = payload.title;
    }
    if (typeof payload.lang === "string") {
      langRaw = payload.lang;
    }
    ttlRaw = payload.ttlSeconds;
  } else if (ALLOWED_IMAGE_MIMES.has(rawContentType)) {
    imageBytes = await readBoundedBytes(request, MAX_IMAGE_BYTES);
  } else {
    throw new HttpError(
      415,
      "Unsupported Content-Type. Expected image/png, image/jpeg, image/webp, or application/json."
    );
  }

  if (!imageBytes || imageBytes.byteLength === 0) {
    throw new HttpError(400, "Image payload cannot be empty.");
  }
  if (imageBytes.byteLength > MAX_IMAGE_BYTES) {
    throw new HttpError(413, `Image exceeds maximum allowed size of ${MAX_IMAGE_BYTES} bytes.`);
  }

  const verifiedMimeType = detectImageMimeType(imageBytes);
  if (!verifiedMimeType || !ALLOWED_IMAGE_MIMES.has(verifiedMimeType)) {
    throw new HttpError(400, "Invalid image payload: magic bytes must match PNG, JPEG, or WebP.");
  }

  const id = randomBase62(SHARE_ID_LENGTH);
  const deleteToken = randomBase62(DELETE_TOKEN_LENGTH);
  const deleteTokenHash = bytesToHex(await sha256Bytes(deleteToken));

  const createdAt = Date.now();
  const ttlSeconds = clampTtlSeconds(ttlRaw);
  const expiresAt = createdAt + ttlSeconds * 1000;
  const lang = normalizeLang(langRaw, request.headers.get("Accept-Language"));
  const title = sanitizeText(titleRaw, MAX_TITLE_LENGTH);
  const source = sanitizeText(request.headers.get("X-DoraZoom-Source") || "", MAX_SOURCE_LENGTH);

  const customMetadata = {
    deleteTokenHash,
    createdAt: String(createdAt),
    expiresAt: String(expiresAt),
    mimeType: verifiedMimeType,
    lang,
    title,
  };
  if (source) {
    customMetadata.source = source;
  }

  await env.SHARES_BUCKET.put(shareKey(id), imageBytes, {
    httpMetadata: {
      contentType: verifiedMimeType,
    },
    customMetadata,
  });

  return jsonResponse(
    {
      ok: true,
      id,
      url: `${url.origin}/s/${id}`,
      imageUrl: `${url.origin}/i/${id}`,
      expiresAt,
      deleteToken,
    },
    201,
    { "Cache-Control": "no-store" }
  );
}

async function handleGetViewer(request, env, ctx, url, id) {
  const langFallback = normalizeLang(url.searchParams.get("lang"), request.headers.get("Accept-Language"));
  if (!SHARE_ID_PATTERN.test(id)) {
    return renderStatusHtml({
      status: 404,
      lang: langFallback,
      title: langFallback === "zh" ? "未找到分享" : "Share Not Found",
      heading: langFallback === "zh" ? "找不到这个分享链接" : "Share not found",
      message:
        langFallback === "zh"
          ? "链接可能无效，或图片已被作者删除。"
          : "This link may be invalid or the image was deleted by its author.",
    });
  }

  const key = shareKey(id);
  const head = await env.SHARES_BUCKET.head(key);
  if (!head) {
    return renderStatusHtml({
      status: 404,
      lang: langFallback,
      title: langFallback === "zh" ? "未找到分享" : "Share Not Found",
      heading: langFallback === "zh" ? "找不到这个分享链接" : "Share not found",
      message:
        langFallback === "zh"
          ? "链接可能无效，或图片已被作者删除。"
          : "This link may be invalid or the image was deleted by its author.",
    });
  }

  const meta = head.customMetadata || {};
  const lang = normalizeLang(url.searchParams.get("lang") || meta.lang, request.headers.get("Accept-Language"));
  const expiresAt = Number(meta.expiresAt);

  if (Number.isFinite(expiresAt) && Date.now() > expiresAt) {
    ctx.waitUntil(env.SHARES_BUCKET.delete(key));
    return renderStatusHtml({
      status: 410,
      lang,
      title: lang === "zh" ? "分享已过期" : "Share Expired",
      heading: lang === "zh" ? "此分享已自动销毁" : "This share has expired",
      message:
        lang === "zh"
          ? "为保护隐私，DoraZoom 分享链接在到期后会自动清除。"
          : "For privacy protection, DoraZoom shares automatically expire and are removed.",
    });
  }

  const mimeType = ALLOWED_IMAGE_MIMES.has(meta.mimeType)
    ? meta.mimeType
    : ALLOWED_IMAGE_MIMES.has(head.httpMetadata?.contentType)
      ? head.httpMetadata.contentType
      : "image/png";

  return renderViewerHtml({
    id,
    origin: url.origin,
    title: sanitizeText(meta.title || "", MAX_TITLE_LENGTH),
    mimeType,
    lang,
    expiresAt,
  });
}

async function handleGetImage(env, ctx, id) {
  if (!SHARE_ID_PATTERN.test(id)) {
    return jsonResponse({ ok: false, error: "Share not found." }, 404, { "Cache-Control": "no-store" });
  }

  const key = shareKey(id);
  const object = await env.SHARES_BUCKET.get(key);
  if (!object) {
    return jsonResponse({ ok: false, error: "Share not found." }, 404, { "Cache-Control": "no-store" });
  }

  const meta = object.customMetadata || {};
  const expiresAt = Number(meta.expiresAt);
  if (Number.isFinite(expiresAt) && Date.now() > expiresAt) {
    const cleanup = [];
    if (object.body && typeof object.body.cancel === "function") {
      cleanup.push(object.body.cancel());
    }
    cleanup.push(env.SHARES_BUCKET.delete(key));
    ctx.waitUntil(Promise.allSettled(cleanup));
    return jsonResponse({ ok: false, error: "Share expired." }, 410, { "Cache-Control": "no-store" });
  }

  const verifiedMime = ALLOWED_IMAGE_MIMES.has(meta.mimeType)
    ? meta.mimeType
    : ALLOWED_IMAGE_MIMES.has(object.httpMetadata?.contentType)
      ? object.httpMetadata.contentType
      : "application/octet-stream";

  return new Response(object.body, {
    status: 200,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": verifiedMime,
      "X-Content-Type-Options": "nosniff",
      "Referrer-Policy": "no-referrer",
      "Cache-Control": "public, max-age=3600",
    },
  });
}

async function handleDeleteShare(request, env, url, id) {
  if (!SHARE_ID_PATTERN.test(id)) {
    return jsonResponse({ ok: false, error: "Share not found." }, 404, { "Cache-Control": "no-store" });
  }

  const key = shareKey(id);
  const head = await env.SHARES_BUCKET.head(key);
  if (!head) {
    return jsonResponse({ ok: false, error: "Share not found." }, 404, { "Cache-Control": "no-store" });
  }

  let token = "";
  const authHeader = request.headers.get("Authorization") || "";
  const bearerMatch = authHeader.match(/^Bearer\s+(.+)$/i);
  if (bearerMatch) {
    token = bearerMatch[1].trim();
  } else {
    token = (url.searchParams.get("token") || "").trim();
  }

  if (!token) {
    return jsonResponse({ ok: false, error: "Forbidden." }, 403, { "Cache-Control": "no-store" });
  }

  const providedDigest = await sha256Bytes(token);
  const storedDigest = hexToBytes(head.customMetadata?.deleteTokenHash);
  if (!constantTimeEqual32(providedDigest, storedDigest)) {
    return jsonResponse({ ok: false, error: "Forbidden." }, 403, { "Cache-Control": "no-store" });
  }

  await env.SHARES_BUCKET.delete(key);
  return jsonResponse({ ok: true, deleted: id }, 200, { "Cache-Control": "no-store" });
}

export default {
  async fetch(request, env, ctx) {
    const startTime = Date.now();
    const url = new URL(request.url);
    const method = request.method.toUpperCase();
    const path = url.pathname;
    let response;

    try {
      if (method === "OPTIONS") {
        response = new Response(null, {
          status: 204,
          headers: {
            ...CORS_HEADERS,
            "Access-Control-Max-Age": "86400",
          },
        });
      } else if (method === "GET" && path === "/health") {
        response = jsonResponse(
          { ok: true, service: SERVICE_NAME, version: SERVICE_VERSION },
          200,
          { "Cache-Control": "no-store" }
        );
      } else if (method === "POST" && path === "/api/shares") {
        response = await handleCreateShare(request, env, url);
      } else if (method === "DELETE" && path.startsWith("/api/shares/")) {
        const id = path.slice("/api/shares/".length);
        response = await handleDeleteShare(request, env, url, id);
      } else if (method === "GET" && path.startsWith("/i/")) {
        const id = path.slice("/i/".length);
        response = await handleGetImage(env, ctx, id);
      } else if (method === "GET" && path.startsWith("/s/")) {
        const id = path.slice("/s/".length);
        response = await handleGetViewer(request, env, ctx, url, id);
      } else if (method === "GET" && path.length > 1 && !path.slice(1).includes("/") && SHARE_ID_PATTERN.test(path.slice(1))) {
        const id = path.slice(1);
        response = await handleGetViewer(request, env, ctx, url, id);
      } else {
        response = jsonResponse({ ok: false, error: "Not found." }, 404, { "Cache-Control": "no-store" });
      }
    } catch (error) {
      if (error instanceof HttpError) {
        response = jsonResponse({ ok: false, error: error.message }, error.status, {
          "Cache-Control": "no-store",
        });
      } else {
        const message = error instanceof Error ? error.message : String(error);
        console.error(
          JSON.stringify({
            event: "http_error",
            service: SERVICE_NAME,
            method,
            path,
            error: message,
            durationMs: Date.now() - startTime,
          })
        );
        response = jsonResponse({ ok: false, error: "Internal server error." }, 500, {
          "Cache-Control": "no-store",
        });
      }
    }

    console.log(
      JSON.stringify({
        event: "http_request",
        service: SERVICE_NAME,
        method,
        path,
        status: response.status,
        durationMs: Date.now() - startTime,
      })
    );

    return response;
  },
};
