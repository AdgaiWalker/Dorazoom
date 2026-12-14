#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import worker from "../share-worker/src/worker.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, "..");

const ORIGIN = "https://s.dorazoom.iwalk.pro";

// Minimal valid magic-byte payloads
const SAMPLE_PNG = new Uint8Array([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
  0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89,
]);

const SAMPLE_JPEG = new Uint8Array([
  0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46,
  0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01,
  0xff, 0xd9,
]);

const SAMPLE_WEBP = new Uint8Array([
  0x52, 0x49, 0x46, 0x46, 0x1a, 0x00, 0x00, 0x00,
  0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20,
]);

class MockR2Bucket {
  constructor() {
    this.store = new Map();
    this.deleteCalls = [];
  }

  async put(key, value, options = {}) {
    let bytes;
    if (value instanceof Uint8Array) {
      bytes = new Uint8Array(value);
    } else if (value instanceof ArrayBuffer) {
      bytes = new Uint8Array(value);
    } else if (typeof value === "string") {
      bytes = new TextEncoder().encode(value);
    } else {
      throw new TypeError("Unsupported MockR2Bucket.put value type");
    }
    const record = {
      key,
      bytes,
      size: bytes.byteLength,
      httpMetadata: { ...(options.httpMetadata || {}) },
      customMetadata: { ...(options.customMetadata || {}) },
    };
    this.store.set(key, record);
    return {
      key: record.key,
      size: record.size,
      httpMetadata: record.httpMetadata,
      customMetadata: record.customMetadata,
    };
  }

  async head(key) {
    const record = this.store.get(key);
    if (!record) return null;
    return {
      key: record.key,
      size: record.size,
      httpMetadata: { ...record.httpMetadata },
      customMetadata: { ...record.customMetadata },
    };
  }

  async get(key) {
    const record = this.store.get(key);
    if (!record) return null;
    const copy = new Uint8Array(record.bytes);
    const body = new ReadableStream({
      start(controller) {
        controller.enqueue(copy);
        controller.close();
      },
    });
    return {
      key: record.key,
      size: record.size,
      httpMetadata: { ...record.httpMetadata },
      customMetadata: { ...record.customMetadata },
      body,
    };
  }

  async delete(key) {
    this.deleteCalls.push(key);
    this.store.delete(key);
  }
}

function createMockCtx() {
  const pending = [];
  return {
    pending,
    waitUntil(promise) {
      pending.push(Promise.resolve(promise));
    },
    async flush() {
      await Promise.all(pending.splice(0, pending.length));
    },
  };
}

function stripJsoncComments(raw) {
  let out = "";
  let inString = false;
  let escaped = false;
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    const next = raw[i + 1];
    if (inString) {
      out += ch;
      if (escaped) {
        escaped = false;
      } else if (ch === "\\") {
        escaped = true;
      } else if (ch === '"') {
        inString = false;
      }
      continue;
    }
    if (ch === '"') {
      inString = true;
      out += ch;
      continue;
    }
    if (ch === "/" && next === "/") {
      while (i < raw.length && raw[i] !== "\n") i++;
      out += "\n";
      continue;
    }
    if (ch === "/" && next === "*") {
      i += 2;
      while (i < raw.length && !(raw[i] === "*" && raw[i + 1] === "/")) i++;
      i++;
      continue;
    }
    out += ch;
  }
  return out;
}

let passed = 0;
async function check(name, fn) {
  await fn();
  passed++;
  console.log(`  [PASS] ${name}`);
}

async function main() {
  const capturedLogs = [];
  const originalConsoleLog = console.log;
  const bucket = new MockR2Bucket();
  const env = { SHARES_BUCKET: bucket };
  const ctx = createMockCtx();

  async function callWorker(request) {
    console.log = (...args) => {
      capturedLogs.push(args.join(" "));
    };
    try {
      return await worker.fetch(request, env, ctx);
    } finally {
      console.log = originalConsoleLog;
    }
  }

  console.log("Running DoraZoom Share Worker verification suite...\n");

  // 1. Health endpoint
  await check("01. GET /health returns 200 with service metadata", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/health`, { method: "GET" }));
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.deepEqual(data, { ok: true, service: "dorazoom-share", version: "1.1.0" });
    assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  });

  // 2. CORS preflight
  await check("02. OPTIONS /* returns 204 with required CORS headers", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/api/shares`, { method: "OPTIONS" }));
    assert.equal(res.status, 204);
    assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
    assert.equal(res.headers.get("Access-Control-Allow-Methods"), "GET, POST, DELETE, OPTIONS");
    const allowHeaders = res.headers.get("Access-Control-Allow-Headers") || "";
    for (const h of ["Content-Type", "Authorization", "X-DoraZoom-Title", "X-DoraZoom-Lang", "X-DoraZoom-Source"]) {
      assert.ok(allowHeaders.includes(h), `Missing CORS header ${h}`);
    }
  });

  // 3. Raw PNG upload
  let pngShare;
  await check("03. POST /api/shares raw PNG upload returns 201 and valid Base62 IDs", async () => {
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: {
          "Content-Type": "image/png",
          "X-DoraZoom-Title": encodeURIComponent("聚焦标注演示图"),
          "X-DoraZoom-Lang": "zh",
          "X-DoraZoom-Source": "macos-app",
        },
        body: SAMPLE_PNG,
      })
    );
    assert.equal(res.status, 201);
    assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
    pngShare = await res.json();
    assert.equal(pngShare.ok, true);
    assert.match(pngShare.id, /^[0-9A-Za-z]{22}$/);
    assert.match(pngShare.deleteToken, /^[0-9A-Za-z]{32}$/);
    assert.equal(pngShare.url, `${ORIGIN}/s/${pngShare.id}`);
    assert.equal(pngShare.imageUrl, `${ORIGIN}/i/${pngShare.id}`);
    assert.ok(pngShare.expiresAt > Date.now() + 6 * 24 * 3600 * 1000);
  });

  await check("04. Stored R2 metadata hashes deleteToken (never stores plaintext)", async () => {
    const head = await bucket.head(`shares/${pngShare.id}`);
    assert.ok(head);
    assert.match(head.customMetadata.deleteTokenHash, /^[0-9a-f]{64}$/);
    assert.notEqual(head.customMetadata.deleteTokenHash, pngShare.deleteToken);
    assert.equal(head.customMetadata.mimeType, "image/png");
    assert.equal(head.customMetadata.lang, "zh");
    assert.equal(head.customMetadata.title, "聚焦标注演示图");
    assert.equal(head.customMetadata.source, "macos-app");
  });

  // 4. JSON base64 upload (JPEG + WebP + TTL clamping)
  let jsonJpegShare;
  await check("05. POST /api/shares JSON base64 JPEG upload succeeds and clamps TTL <= 7d", async () => {
    const base64 = Buffer.from(SAMPLE_JPEG).toString("base64");
    const before = Date.now();
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          imageBase64: `data:image/jpeg;base64,${base64}`,
          title: "Quarterly Architecture Review",
          lang: "en",
          ttlSeconds: 99999999, // exceeds 7 days
        }),
      })
    );
    assert.equal(res.status, 201);
    jsonJpegShare = await res.json();
    assert.equal(jsonJpegShare.ok, true);
    assert.match(jsonJpegShare.id, /^[0-9A-Za-z]{22}$/);
    const maxExpectedExpiry = before + 7 * 24 * 3600 * 1000 + 5000;
    assert.ok(jsonJpegShare.expiresAt <= maxExpectedExpiry, "TTL must be clamped to 7 days");
    const head = await bucket.head(`shares/${jsonJpegShare.id}`);
    assert.equal(head.customMetadata.mimeType, "image/jpeg");
  });

  await check("06. POST /api/shares JSON base64 WebP upload detects image/webp magic bytes", async () => {
    const base64 = Buffer.from(SAMPLE_WEBP).toString("base64");
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ imageBase64: base64, lang: "en" }),
      })
    );
    assert.equal(res.status, 201);
    const data = await res.json();
    const head = await bucket.head(`shares/${data.id}`);
    assert.equal(head.customMetadata.mimeType, "image/webp");
  });

  // 5. Magic-byte rejection & unsupported Content-Type
  await check("07. Rejects spoofed image/png with non-image bytes (magic-byte check)", async () => {
    const fakeBytes = new TextEncoder().encode("<html><script>alert(1)</script></html>");
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "image/png" },
        body: fakeBytes,
      })
    );
    assert.equal(res.status, 400);
    const body = await res.json();
    assert.equal(body.ok, false);
  });

  await check("08. Rejects JSON base64 containing SVG/text bytes (magic-byte check)", async () => {
    const svgBase64 = Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>').toString(
      "base64"
    );
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ imageBase64: svgBase64 }),
      })
    );
    assert.equal(res.status, 400);
    const body = await res.json();
    assert.equal(body.ok, false);
  });

  await check("09. Rejects unsupported Content-Type (text/plain) with 415", async () => {
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "text/plain" },
        body: "hello",
      })
    );
    assert.equal(res.status, 415);
  });

  // 6. >8MB payload rejection
  await check("10. Rejects raw payload larger than 8 MB with 413", async () => {
    const oversized = new Uint8Array(8 * 1024 * 1024 + 16);
    oversized.set(SAMPLE_PNG, 0);
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "image/png" },
        body: oversized,
      })
    );
    assert.equal(res.status, 413);
  });

  await check("11. Rejects JSON base64 payload larger than 8 MB with 413", async () => {
    const oversized = new Uint8Array(8 * 1024 * 1024 + 64);
    oversized.set(SAMPLE_PNG, 0);
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ imageBase64: Buffer.from(oversized).toString("base64") }),
      })
    );
    assert.equal(res.status, 413);
  });

  // 7. XSS escaping & title truncation
  let xssShare;
  await check("12. XSS payload in title is escaped in GET /s/:id HTML", async () => {
    const xssTitle = `"><script>alert('xss')</script><img src=x onerror=alert(1)>`;
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          imageBase64: Buffer.from(SAMPLE_PNG).toString("base64"),
          title: xssTitle,
          lang: "en",
        }),
      })
    );
    assert.equal(res.status, 201);
    xssShare = await res.json();

    const viewerRes = await callWorker(new Request(`${ORIGIN}/s/${xssShare.id}`, { method: "GET" }));
    assert.equal(viewerRes.status, 200);
    const html = await viewerRes.text();
    assert.ok(!html.includes("<script>alert('xss')</script>"), "Raw <script> tag must never appear in HTML");
    assert.ok(html.includes("&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;"), "Escaped title must appear");
  });

  await check("13. Long title (>140 chars) is truncated to <=140 chars in metadata", async () => {
    const longTitle = "A".repeat(220);
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          imageBase64: Buffer.from(SAMPLE_PNG).toString("base64"),
          title: longTitle,
        }),
      })
    );
    assert.equal(res.status, 201);
    const data = await res.json();
    const head = await bucket.head(`shares/${data.id}`);
    assert.equal(head.customMetadata.title.length, 140);
  });

  // 8. Viewer HTML (zh + en), OG tags, viral CTA, security headers, short /:id alias
  await check("14. GET /s/:id renders Chinese viewer with OG tags, expiry badge, Download PNG, and CTA", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/s/${pngShare.id}`, { method: "GET" }));
    assert.equal(res.status, 200);
    assert.ok((res.headers.get("Content-Type") || "").includes("text/html"));
    assert.ok((res.headers.get("Content-Security-Policy") || "").includes("default-src 'none'"));
    assert.equal(res.headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal(res.headers.get("Referrer-Policy"), "no-referrer");

    const html = await res.text();
    assert.ok(html.includes('property="og:title"'));
    assert.ok(html.includes(`property="og:image" content="${ORIGIN}/i/${pngShare.id}"`));
    assert.ok(html.includes('property="og:description"'));
    assert.ok(html.includes('name="twitter:card" content="summary_large_image"'));
    assert.ok(html.includes("7 天后自动销毁 · 隐私优先"));
    assert.ok(html.includes("下载 PNG"));
    assert.ok(html.includes("https://dorazoom.iwalk.pro/#get-started"));
    assert.ok(html.includes("https://dorazoom.iwalk.pro/#playground"));
  });

  await check("15. GET /s/:id renders English viewer with English expiry badge and Download PNG", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/s/${jsonJpegShare.id}`, { method: "GET" }));
    assert.equal(res.status, 200);
    const html = await res.text();
    assert.ok(html.includes("Auto-expires in 7 days · Privacy-first"));
    assert.ok(html.includes("Download PNG"));
    assert.ok(html.includes("Quarterly Architecture Review"));
  });

  await check("16. GET /:id short alias resolves to viewer HTML for 16-32 char Base62 IDs", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/${pngShare.id}`, { method: "GET" }));
    assert.equal(res.status, 200);
    const html = await res.text();
    assert.ok(html.includes(`property="og:image" content="${ORIGIN}/i/${pngShare.id}"`));
  });

  // 9. Raw image streaming
  await check("17. GET /i/:id streams exact PNG bytes with verified Content-Type and security/cache headers", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/i/${pngShare.id}`, { method: "GET" }));
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("Content-Type"), "image/png");
    assert.equal(res.headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal(res.headers.get("Cache-Control"), "public, max-age=3600");
    assert.ok(res.body instanceof ReadableStream);
    const bytes = new Uint8Array(await res.arrayBuffer());
    assert.deepEqual(bytes, SAMPLE_PNG);
  });

  // 10. Missing share returns 404
  await check("18. GET /s/:missing and GET /i/:missing return 404", async () => {
    const missingId = "A1B2C3D4E5F6G7H8I9J0KL";
    const viewerRes = await callWorker(new Request(`${ORIGIN}/s/${missingId}`, { method: "GET" }));
    assert.equal(viewerRes.status, 404);
    assert.ok((viewerRes.headers.get("Content-Type") || "").includes("text/html"));
    const imgRes = await callWorker(new Request(`${ORIGIN}/i/${missingId}`, { method: "GET" }));
    assert.equal(imgRes.status, 404);
  });

  // 11. Expired share returns 410 + triggers ctx.waitUntil deletion
  await check("19. Expired share returns 410 on GET /s/:id and deletes R2 object via ctx.waitUntil", async () => {
    const expiredId = "ExpiredShareId00000001";
    await bucket.put(`shares/${expiredId}`, SAMPLE_PNG, {
      httpMetadata: { contentType: "image/png" },
      customMetadata: {
        deleteTokenHash: "0".repeat(64),
        createdAt: String(Date.now() - 20000),
        expiresAt: String(Date.now() - 1000),
        mimeType: "image/png",
        lang: "en",
        title: "Expired",
      },
    });
    const res = await callWorker(new Request(`${ORIGIN}/s/${expiredId}`, { method: "GET" }));
    assert.equal(res.status, 410);
    assert.ok(ctx.pending.length >= 1, "ctx.waitUntil should receive delete promise");
    await ctx.flush();
    assert.equal(await bucket.head(`shares/${expiredId}`), null, "Expired share must be deleted from R2");
  });

  await check("20. Expired share returns 410 on GET /i/:id and deletes R2 object via ctx.waitUntil", async () => {
    const expiredId = "ExpiredShareId00000002";
    await bucket.put(`shares/${expiredId}`, SAMPLE_PNG, {
      httpMetadata: { contentType: "image/png" },
      customMetadata: {
        deleteTokenHash: "0".repeat(64),
        createdAt: String(Date.now() - 20000),
        expiresAt: String(Date.now() - 1000),
        mimeType: "image/png",
        lang: "en",
        title: "Expired Image",
      },
    });
    const res = await callWorker(new Request(`${ORIGIN}/i/${expiredId}`, { method: "GET" }));
    assert.equal(res.status, 410);
    await ctx.flush();
    assert.equal(await bucket.head(`shares/${expiredId}`), null, "Expired image must be deleted from R2");
  });

  // 12. Constant-time delete authentication
  await check("21. DELETE /api/shares/:id rejects missing token with 403", async () => {
    const res = await callWorker(new Request(`${ORIGIN}/api/shares/${pngShare.id}`, { method: "DELETE" }));
    assert.equal(res.status, 403);
  });

  await check("22. DELETE /api/shares/:id rejects wrong Bearer token with 403", async () => {
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares/${pngShare.id}`, {
        method: "DELETE",
        headers: { Authorization: "Bearer WrongToken1234567890123456789012" },
      })
    );
    assert.equal(res.status, 403);
    assert.ok(await bucket.head(`shares/${pngShare.id}`), "Share must still exist after failed delete");
  });

  await check("23. DELETE /api/shares/:id succeeds with valid Bearer token and subsequent GET returns 404", async () => {
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares/${pngShare.id}`, {
        method: "DELETE",
        headers: { Authorization: `Bearer ${pngShare.deleteToken}` },
      })
    );
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.deepEqual(data, { ok: true, deleted: pngShare.id });

    const afterViewer = await callWorker(new Request(`${ORIGIN}/s/${pngShare.id}`, { method: "GET" }));
    assert.equal(afterViewer.status, 404);
    const afterImage = await callWorker(new Request(`${ORIGIN}/i/${pngShare.id}`, { method: "GET" }));
    assert.equal(afterImage.status, 404);
  });

  await check("24. DELETE /api/shares/:id supports ?token= query parameter and returns 404 if already gone", async () => {
    const res = await callWorker(
      new Request(`${ORIGIN}/api/shares/${jsonJpegShare.id}?token=${encodeURIComponent(jsonJpegShare.deleteToken)}`, {
        method: "DELETE",
      })
    );
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.deepEqual(data, { ok: true, deleted: jsonJpegShare.id });

    const second = await callWorker(
      new Request(`${ORIGIN}/api/shares/${jsonJpegShare.id}?token=${encodeURIComponent(jsonJpegShare.deleteToken)}`, {
        method: "DELETE",
      })
    );
    assert.equal(second.status, 404);
  });

  // 13. Structured JSON logging check
  await check("25. Worker emits structured JSON console.log per request", async () => {
    assert.ok(capturedLogs.length >= 20, `Expected >= 20 request logs, got ${capturedLogs.length}`);
    for (const line of capturedLogs) {
      const parsed = JSON.parse(line);
      assert.equal(parsed.service, "dorazoom-share");
      assert.equal(parsed.event, "http_request");
      assert.equal(typeof parsed.method, "string");
      assert.equal(typeof parsed.path, "string");
      assert.equal(typeof parsed.status, "number");
      assert.equal(typeof parsed.durationMs, "number");
    }
  });

  // 14. Static & wrangler.jsonc best-practices checks
  await check("26. share-worker/src/worker.mjs never uses Math.random or passThroughOnException", async () => {
    const src = fs.readFileSync(path.join(REPO_ROOT, "share-worker/src/worker.mjs"), "utf8");
    assert.ok(!src.includes("Math.random"), "Must never use Math.random");
    assert.ok(!src.includes("passThroughOnException"), "Must never use passThroughOnException");
    assert.ok(src.includes("crypto.getRandomValues"), "Must use crypto.getRandomValues");
    assert.ok(src.includes("ctx.waitUntil("), "Must call ctx.waitUntil with receiver intact");
  });

  await check("27. share-worker/wrangler.jsonc has valid observability, compatibility_date, R2 binding, and custom domain", async () => {
    const raw = fs.readFileSync(path.join(REPO_ROOT, "share-worker/wrangler.jsonc"), "utf8");
    const config = JSON.parse(stripJsoncComments(raw));
    assert.equal(config.name, "dorazoom-share");
    assert.equal(config.main, "src/worker.mjs");
    assert.equal(config.compatibility_date, "2026-12-14");
    assert.equal(config.observability?.enabled, true);
    assert.equal(config.observability?.logs?.enabled, true);
    assert.equal(config.observability?.logs?.invocation_logs, true);
    assert.equal(config.observability?.traces?.enabled, true);
    assert.ok(
      Array.isArray(config.r2_buckets) &&
        config.r2_buckets.some((b) => b.binding === "SHARES_BUCKET" && b.bucket_name === "dorazoom-shares"),
      "Missing SHARES_BUCKET -> dorazoom-shares binding"
    );
    assert.ok(
      Array.isArray(config.routes) &&
        config.routes.some((r) => r.pattern === "s.dorazoom.iwalk.pro" && r.custom_domain === true),
      "Missing s.dorazoom.iwalk.pro custom domain route"
    );
  });

  console.log(`\nAll ${passed} assertions passed!`);
}

main().catch((err) => {
  console.error("\nVerification failed:", err);
  process.exit(1);
});
