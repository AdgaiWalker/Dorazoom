#!/usr/bin/env node

import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const MCP_SCRIPT = path.join(REPO_ROOT, "mcp", "dorazoom-mcp.mjs");

function resolveMcpCommand() {
  const binOverride = process.env.DORAZOOM_MCP_BIN?.trim() ?? "";
  if (!binOverride) {
    return {
      bin: process.execPath,
      args: [MCP_SCRIPT],
      hasOverride: false,
      isNative: false,
    };
  }
  const rawArgs = process.env.DORAZOOM_MCP_ARGS?.trim() ?? "";
  let args = [];
  if (rawArgs.length > 0) {
    if (rawArgs.startsWith("[")) {
      const parsed = JSON.parse(rawArgs);
      assert.ok(
        Array.isArray(parsed) && parsed.every((a) => typeof a === "string"),
        "DORAZOOM_MCP_ARGS JSON value must be an array of strings"
      );
      args = parsed;
    } else {
      args = rawArgs.split(/\s+/).filter(Boolean);
    }
  }
  const isNodeOverride = /^node(\.exe)?$/i.test(path.basename(binOverride));
  return {
    bin: binOverride,
    args,
    hasOverride: true,
    isNative: !isNodeOverride,
  };
}

const MCP_CMD = resolveMcpCommand();

// Minimal valid 1x1 transparent PNG (67 bytes).
const TINY_PNG_BASE64 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=";
const TINY_PNG_BUFFER = Buffer.from(TINY_PNG_BASE64, "base64");

function getFreePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.unref();
    server.on("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const addr = server.address();
      const port = typeof addr === "object" && addr ? addr.port : 0;
      server.close(() => resolve(port));
    });
  });
}

async function waitForHealth(port, timeoutMs = 5000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/health`);
      if (res.ok) {
        return res;
      }
    } catch {
      // Retry until server binds.
    }
    await new Promise((r) => setTimeout(r, 40));
  }
  throw new Error(`Timed out waiting for HTTP health on 127.0.0.1:${port}`);
}

class McpStdioClient {
  constructor(child, mode = "ndjson") {
    this.child = child;
    this.mode = mode;
    this.nextId = 1;
    this.pending = new Map();
    this.rxBuffer = Buffer.alloc(0);
    this.stderrChunks = [];

    child.stderr.on("data", (chunk) => {
      this.stderrChunks.push(chunk.toString("utf8"));
    });

    child.stdout.on("data", (chunk) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, "utf8");
      this.rxBuffer =
        this.rxBuffer.length === 0 ? buf : Buffer.concat([this.rxBuffer, buf]);
      this._drain();
    });

    child.on("exit", (code, signal) => {
      for (const [, waiter] of this.pending) {
        waiter.reject(
          new Error(
            `MCP process exited early (code=${code}, signal=${signal}): ${this.stderrChunks.join("")}`
          )
        );
      }
      this.pending.clear();
    });
  }

  _drain() {
    while (this.rxBuffer.length > 0) {
      if (this.mode === "content-length") {
        let sepIdx = this.rxBuffer.indexOf("\r\n\r\n");
        if (sepIdx === -1) {
          return;
        }
        const header = this.rxBuffer.subarray(0, sepIdx).toString("ascii");
        const match = header.match(/content-length\s*:\s*(\d+)/i);
        assert.ok(match, `Expected Content-Length header, got: ${header}`);
        const byteLen = Number.parseInt(match[1], 10);
        const bodyStart = sepIdx + 4;
        if (this.rxBuffer.length < bodyStart + byteLen) {
          return;
        }
        const payload = this.rxBuffer
          .subarray(bodyStart, bodyStart + byteLen)
          .toString("utf8");
        this.rxBuffer = this.rxBuffer.subarray(bodyStart + byteLen);
        this._dispatch(JSON.parse(payload));
      } else {
        const nlIdx = this.rxBuffer.indexOf(0x0a);
        if (nlIdx === -1) {
          return;
        }
        const line = this.rxBuffer.subarray(0, nlIdx).toString("utf8").trim();
        this.rxBuffer = this.rxBuffer.subarray(nlIdx + 1);
        if (!line) {
          continue;
        }
        this._dispatch(JSON.parse(line));
      }
    }
  }

  _dispatch(msg) {
    if (msg && Object.prototype.hasOwnProperty.call(msg, "id")) {
      const waiter = this.pending.get(msg.id);
      if (waiter) {
        this.pending.delete(msg.id);
        waiter.resolve(msg);
      }
    }
  }

  _writeRaw(obj) {
    const payload = JSON.stringify(obj);
    if (this.mode === "content-length") {
      const len = Buffer.byteLength(payload, "utf8");
      this.child.stdin.write(`Content-Length: ${len}\r\n\r\n${payload}`);
    } else {
      this.child.stdin.write(`${payload}\n`);
    }
  }

  notify(method, params) {
    const msg = { jsonrpc: "2.0", method };
    if (params !== undefined) {
      msg.params = params;
    }
    this._writeRaw(msg);
  }

  request(method, params, timeoutMs = 5000) {
    const id = this.nextId++;
    const msg = { jsonrpc: "2.0", id, method };
    if (params !== undefined) {
      msg.params = params;
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Timed out waiting for JSON-RPC response to ${method}`));
      }, timeoutMs);
      this.pending.set(id, {
        resolve: (res) => {
          clearTimeout(timer);
          resolve(res);
        },
        reject: (err) => {
          clearTimeout(timer);
          reject(err);
        },
      });
      this._writeRaw(msg);
    });
  }

  async close() {
    if (this.child.exitCode !== null) {
      return;
    }
    this.child.stdin.end();
    await new Promise((resolve) => {
      const timer = setTimeout(() => {
        try {
          this.child.kill("SIGKILL");
        } catch {
          // Ignore.
        }
        resolve();
      }, 2000);
      this.child.once("exit", () => {
        clearTimeout(timer);
        resolve();
      });
    });
  }
}

function spawnMcpServer(spoolDir, port, extraArgs = [], contextDir = null) {
  const child = spawn(MCP_CMD.bin, [...MCP_CMD.args, ...extraArgs], {
    env: {
      ...process.env,
      DORAZOOM_HANDOFF_DIR: spoolDir,
      DORAZOOM_MCP_PORT: String(port),
      ...(contextDir ? { PERSONAL_CONTEXT_DIR: contextDir } : {}),
    },
    stdio: ["pipe", "pipe", "pipe"],
  });
  return child;
}

async function main() {
  const checks = [];
  const pass = (label) => {
    checks.push(label);
    console.log(`PASS: ${label}`);
  };

  // 1. Verify executable bit and --print-config.
  const targetBinary = MCP_CMD.hasOverride ? MCP_CMD.bin : MCP_SCRIPT;
  const stat = fs.statSync(targetBinary);
  assert.ok((stat.mode & 0o111) !== 0, `${targetBinary} must be executable (+x)`);

  const cfgRun = spawnSync(MCP_CMD.bin, [...MCP_CMD.args, "--print-config"], {
    encoding: "utf8",
  });
  assert.equal(cfgRun.status, 0, `--print-config exited ${cfgRun.status}: ${cfgRun.stderr}`);
  assert.ok(cfgRun.stdout.includes("~/.cursor/mcp.json"), "Missing Cursor config snippet");
  assert.ok(cfgRun.stdout.includes("claude mcp add"), "Missing Claude Code CLI snippet");
  assert.ok(cfgRun.stdout.includes("~/.codex/config.toml"), "Missing Codex TOML snippet");
  assert.ok(cfgRun.stdout.includes("Antigravity"), "Missing Antigravity snippet");
  if (MCP_CMD.isNative) {
    assert.ok(
      cfgRun.stdout.includes(MCP_CMD.bin) ||
        cfgRun.stdout.includes(path.resolve(MCP_CMD.bin)) ||
        cfgRun.stdout.includes("Contents/Helpers/dorazoom"),
      "Native helper path missing in --print-config"
    );
    assert.ok(
      !cfgRun.stdout.includes("dorazoom-mcp.mjs"),
      "Native --print-config must not reference dorazoom-mcp.mjs"
    );
    assert.ok(
      !cfgRun.stdout.toLowerCase().includes("git clone"),
      "Native --print-config must not contain 'git clone'"
    );
    assert.ok(
      !/\bnode\b/i.test(cfgRun.stdout),
      "Native --print-config must not reference node"
    );
  } else {
    assert.ok(cfgRun.stdout.includes(MCP_SCRIPT), "Resolved script path missing in --print-config");
  }
  pass("--print-config prints Cursor, Claude Code, Codex, and Antigravity snippets");

  const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), "dorazoom-mcp-verify-"));
  const spoolDir = path.join(tempRoot, "handoff");
  const contextDir = path.join(tempRoot, "personal-context");
  const port = await getFreePort();

  let primaryClient = null;
  let secondaryClient = null;

  try {
    // 2. Spawn primary MCP server (NDJSON framing) with isolated spool & ephemeral port.
    const primaryChild = spawnMcpServer(spoolDir, port, [], contextDir);
    primaryClient = new McpStdioClient(primaryChild, "ndjson");

    // 3. Test initialize, notifications/initialized, ping, and tools/list.
    const initRes = await primaryClient.request("initialize", {
      protocolVersion: "2024-11-05",
      capabilities: {},
      clientInfo: { name: "verify-mcp", version: "1.0.0" },
    });
    assert.equal(initRes.result?.serverInfo?.name, "dorazoom-mcp");
    assert.equal(initRes.result?.serverInfo?.version, "1.1.0");
    assert.ok(initRes.result?.capabilities?.tools, "Missing tools capability");

    primaryClient.notify("notifications/initialized");
    const pingRes = await primaryClient.request("ping");
    assert.deepEqual(pingRes.result, {});

    const listToolsRes = await primaryClient.request("tools/list");
    const toolNames = (listToolsRes.result?.tools || []).map((t) => t.name);
    assert.deepEqual(toolNames, [
      "dorazoom_get_latest_capture",
      "dorazoom_list_captures",
      "dorazoom_get_capture",
      "dorazoom_clear_captures",
      "dorazoom_get_timeline",
    ]);
    pass("MCP initialize, notifications/initialized, ping, and tools/list");

    // Verify spool dir permissions (0o700).
    const spoolStat = fs.statSync(spoolDir);
    assert.equal(spoolStat.mode & 0o777, 0o700, "Spool directory must be 0o700");
    pass("Spool directory created with 0o700 permissions");

    // Empty spool check.
    const emptyLatest = await primaryClient.request("tools/call", {
      name: "dorazoom_get_latest_capture",
      arguments: {},
    });
    assert.ok(!emptyLatest.result?.isError, "Empty spool should not return isError");
    assert.equal(emptyLatest.result?.content?.length, 1);
    assert.equal(emptyLatest.result?.content?.[0]?.type, "text");
    pass("dorazoom_get_latest_capture returns clean text when spool is empty");

    // 4. Loopback GET /health.
    const healthRes = await waitForHealth(port);
    assert.equal(healthRes.status, 200);
    const healthJson = await healthRes.json();
    assert.deepEqual(healthJson, {
      ok: true,
      service: "dorazoom-mcp",
      version: "1.1.0",
    });
    pass("GET /health returns 200 with service metadata");

    // 5. OPTIONS /handoff CORS preflight.
    const preflightOk = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "OPTIONS",
      headers: { Origin: "chrome-extension://test" },
    });
    assert.equal(preflightOk.status, 204);
    assert.equal(
      preflightOk.headers.get("access-control-allow-origin"),
      "chrome-extension://test"
    );

    const preflightEvil = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "OPTIONS",
      headers: { Origin: "https://evil.example" },
    });
    assert.equal(preflightEvil.status, 403);
    pass("OPTIONS /handoff CORS preflight allows chrome-extension:// and rejects web origins");

    // 6. POST /handoff security & validation.
    const evilRes = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Origin: "https://evil.example",
      },
      body: JSON.stringify({ imageBase64: TINY_PNG_BASE64 }),
    });
    assert.equal(evilRes.status, 403);

    const invalidPngRes = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Origin: "chrome-extension://test",
      },
      body: JSON.stringify({
        imageBase64: Buffer.from("not-a-png-payload").toString("base64"),
      }),
    });
    assert.equal(invalidPngRes.status, 400);

    const handoffPayload = {
      imageBase64: TINY_PNG_BASE64,
      source: "chrome-extension",
      note: "Fix hero button contrast and alignment",
      url: "https://app.example.com/pricing",
      title: "Pricing — Example App",
      viewport: { width: 1440, height: 900, devicePixelRatio: 2 },
      callouts: [
        { number: 1, text: "CTA text contrast too low", selector: "button.cta-primary", x: 640, y: 420 },
        { number: 2, text: "Card badge overlaps border", selector: ".plan-badge", x: 820, y: 310 },
      ],
      elements: [
        {
          selector: "button.cta-primary",
          tag: "BUTTON",
          text: "Start Free Trial",
          rect: { x: 600, y: 400, width: 180, height: 44 },
          styles: { color: "#999999", backgroundColor: "#f5f5f5", borderRadius: "8px" },
        },
      ],
      promptMarkdown: "Please raise WCAG contrast to >= 4.5:1.",
    };

    const validRes = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Origin: "chrome-extension://test",
      },
      body: JSON.stringify(handoffPayload),
    });
    assert.equal(validRes.status, 201);
    const validJson = await validRes.json();
    assert.equal(validJson.ok, true);
    assert.ok(typeof validJson.id === "string" && validJson.id.length > 0);
    assert.ok(typeof validJson.createdAt === "string" && validJson.createdAt.length > 0);
    pass("POST /handoff enforces Origin guard (201/403) and PNG magic-byte validation (400)");

    // 7. Verify dorazoom_get_latest_capture round-trip (PNG base64 + DOM Markdown).
    const latestRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_latest_capture",
      arguments: {},
    });
    const blocks = latestRes.result?.content || [];
    assert.equal(blocks.length, 2);
    assert.equal(blocks[0].type, "image");
    assert.equal(blocks[0].mimeType, "image/png");
    assert.equal(blocks[0].data, TINY_PNG_BASE64);
    assert.equal(blocks[1].type, "text");
    const md = blocks[1].text;
    assert.ok(md.includes(validJson.id), "Markdown missing capture id");
    assert.ok(md.includes("Fix hero button contrast and alignment"), "Markdown missing note");
    assert.ok(md.includes("https://app.example.com/pricing"), "Markdown missing URL");
    assert.ok(md.includes("1440x900 @2x"), "Markdown missing viewport");
    assert.ok(md.includes("CTA text contrast too low"), "Markdown missing callout");
    assert.ok(md.includes("button.cta-primary"), "Markdown missing DOM selector");
    assert.ok(md.includes("#999999"), "Markdown missing CSS context");
    assert.ok(md.includes(validJson.createdAt), "Markdown missing timestamp");
    pass("dorazoom_get_latest_capture round-trips base64 PNG and structured DOM/CSS Markdown");

    // 8. Native file-spool drop (simulating MCPHandoffSpool.swift).
    await new Promise((r) => setTimeout(r, 10));
    const nativeTs = Date.now();
    const nativeId = "native-macos-01";
    const nativeBase = `${nativeTs}-${nativeId}`;
    const nativeMeta = {
      id: nativeId,
      createdAt: new Date(nativeTs).toISOString(),
      source: "macos",
      width: 1,
      height: 1,
      calloutCount: 3,
      privacyCount: 1,
    };
    fs.writeFileSync(path.join(spoolDir, `${nativeBase}.png`), TINY_PNG_BUFFER);
    fs.writeFileSync(
      path.join(spoolDir, `${nativeBase}.json`),
      JSON.stringify(nativeMeta, null, 2)
    );
    const tmpLatest = path.join(spoolDir, ".latest.tmp");
    fs.writeFileSync(tmpLatest, JSON.stringify(nativeMeta, null, 2));
    fs.renameSync(tmpLatest, path.join(spoolDir, "latest.json"));

    const nativeLatestRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_latest_capture",
      arguments: {},
    });
    assert.equal(nativeLatestRes.result?.content?.[0]?.data, TINY_PNG_BASE64);
    const nativeMd = nativeLatestRes.result?.content?.[1]?.text || "";
    assert.ok(nativeMd.includes(nativeId), "Native drop id missing");
    assert.ok(nativeMd.includes("macos"), "Native drop source missing");
    assert.ok(nativeMd.includes("Privacy Redactions"), "Native drop privacyCount missing");
    pass("Native file-spool drop is discovered by dorazoom_get_latest_capture");

    // 9. dorazoom_list_captures & dorazoom_get_capture (hit + miss).
    const listRes = await primaryClient.request("tools/call", {
      name: "dorazoom_list_captures",
      arguments: { limit: 10 },
    });
    const listData = JSON.parse(listRes.result?.content?.[0]?.text || "{}");
    assert.equal(listData.count, 2);
    assert.equal(listData.captures[0].id, nativeId);
    assert.equal(listData.captures[1].id, validJson.id);
    assert.equal(listData.captures[1].calloutCount, 2);

    const getHitRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_capture",
      arguments: { id: validJson.id },
    });
    assert.ok(!getHitRes.result?.isError);
    assert.equal(getHitRes.result?.content?.[0]?.data, TINY_PNG_BASE64);
    assert.ok(getHitRes.result?.content?.[1]?.text?.includes("https://app.example.com/pricing"));

    const getMissRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_capture",
      arguments: { id: "nonexistent-capture-id" },
    });
    assert.equal(getMissRes.result?.isError, true);
    pass("dorazoom_list_captures and dorazoom_get_capture (hit + isError miss)");

    // 10. 20-item ring-buffer eviction.
    await new Promise((r) => setTimeout(r, 10));
    const postedIds = [];
    for (let i = 1; i <= 25; i++) {
      const r = await fetch(`http://127.0.0.1:${port}/handoff`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          imageBase64: TINY_PNG_BASE64,
          source: "cli",
          note: `Ring item #${i}`,
        }),
      });
      assert.equal(r.status, 201);
      const j = await r.json();
      postedIds.push(j.id);
    }

    const ringListRes = await primaryClient.request("tools/call", {
      name: "dorazoom_list_captures",
      arguments: { limit: 20 },
    });
    const ringData = JSON.parse(ringListRes.result?.content?.[0]?.text || "{}");
    assert.equal(ringData.count, 20, `Expected 20 captures after ring eviction, got ${ringData.count}`);
    const retainedIds = new Set(ringData.captures.map((c) => c.id));
    // Latest 20 posted items (indices 5..24) must be retained; earliest items evicted.
    assert.ok(retainedIds.has(postedIds[24]), "Newest capture missing after ring eviction");
    assert.ok(!retainedIds.has(postedIds[0]), "Oldest capture was not evicted");
    assert.ok(!retainedIds.has(validJson.id), "Initial capture was not evicted");

    const diskPngs = fs.readdirSync(spoolDir).filter((f) => f.endsWith(".png"));
    assert.equal(diskPngs.length, 20, `Expected 20 PNG files on disk, found ${diskPngs.length}`);
    pass("20-item ring-buffer eviction keeps latest 20 captures on disk and in MCP list");

    // 11. Second-instance EADDRINUSE resilience + Content-Length framing auto-detection.
    const secondaryChild = spawnMcpServer(spoolDir, port);
    secondaryClient = new McpStdioClient(secondaryChild, "content-length");

    const init2 = await secondaryClient.request("initialize", {
      protocolVersion: "2024-11-05",
      capabilities: {},
      clientInfo: { name: "verify-mcp-cl", version: "1.0.0" },
    });
    assert.equal(init2.result?.serverInfo?.name, "dorazoom-mcp");

    const list2 = await secondaryClient.request("tools/call", {
      name: "dorazoom_list_captures",
      arguments: { limit: 5 },
    });
    const list2Data = JSON.parse(list2.result?.content?.[0]?.text || "{}");
    assert.equal(list2Data.count, 5);
    assert.equal(list2Data.captures[0].id, postedIds[24]);
    pass("Second instance survives EADDRINUSE and auto-matches Content-Length framing");

    // 12. dorazoom_clear_captures.
    const clearRes = await primaryClient.request("tools/call", {
      name: "dorazoom_clear_captures",
      arguments: {},
    });
    const clearData = JSON.parse(clearRes.result?.content?.[0]?.text || "{}");
    assert.equal(clearData.ok, true);
    assert.equal(clearData.removedCount, 20);

    const postClearList = await primaryClient.request("tools/call", {
      name: "dorazoom_list_captures",
      arguments: {},
    });
    const postClearData = JSON.parse(postClearList.result?.content?.[0]?.text || "{}");
    assert.equal(postClearData.count, 0);
    pass("dorazoom_clear_captures empties spool and reports removed count");

    // 13. Verify --help CLI & Chrome extension POST /handoff -> ~/.personal-context/events.jsonl mirroring.
    const helpRes = spawnSync(MCP_CMD.bin, [...MCP_CMD.args, "--help"], { encoding: "utf8" });
    assert.equal(helpRes.status, 0, "--help must exit 0");
    assert.ok((helpRes.stdout || "").includes("dorazoom_get_timeline"), "--help output missing dorazoom_get_timeline");

    const mirroredEventsPath = path.join(contextDir, "events.jsonl");
    assert.ok(fs.existsSync(mirroredEventsPath), "POST /handoff did not mirror extension capture to events.jsonl");
    assert.equal(fs.statSync(mirroredEventsPath).mode & 0o777, 0o600, "Mirrored events.jsonl must have 0o600 permissions");
    const extTimelineRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, app_id: "extension", limit: 10 },
    });
    const extTimelineText = extTimelineRes.result?.content?.[0]?.text || "";
    assert.ok(extTimelineText.includes("Fix hero button contrast and alignment"), "Mirrored extension note missing in timeline");
    assert.ok(extTimelineText.includes("https://app.example.com/pricing"), "Mirrored extension URL missing in timeline");
    assert.ok(extTimelineText.includes("CTA text contrast too low"), "Mirrored extension callout missing in timeline");

    // Verify macOS source does NOT double-write to events.jsonl, while extension secrets ARE redacted before disk write.
    const countBeforeMacos = fs.readFileSync(mirroredEventsPath, "utf8").trim().split("\n").length;
    const macosPost = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ imageBase64: TINY_PNG_BASE64, source: "macos", note: "Native drop" }),
    });
    assert.equal(macosPost.status, 201);
    assert.equal(
      fs.readFileSync(mirroredEventsPath, "utf8").trim().split("\n").length,
      countBeforeMacos,
      "source='macos' must not double-write into events.jsonl"
    );
    const extSecretPost = await fetch(`http://127.0.0.1:${port}/handoff`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: "chrome-extension://test-ext" },
      body: JSON.stringify({
        imageBase64: TINY_PNG_BASE64,
        source: "extension",
        title: "Secrets Page",
        note: "Leak check sk-live-secret1234567890abcdef1234",
      }),
    });
    assert.equal(extSecretPost.status, 201);
    const rawMirrored = fs.readFileSync(mirroredEventsPath, "utf8");
    assert.ok(!rawMirrored.includes("sk-live-secret1234567890abcdef1234"), "Extension handoff leaked raw API key to events.jsonl!");
    pass("POST /handoff mirrors redacted extension events to 0600 events.jsonl without duplicating macOS source");

    // 14. dorazoom_get_timeline: empty state, populated query + defensive redaction, zero-oracle guard, and audit.jsonl 0600 logging.
    fs.rmSync(mirroredEventsPath, { force: true });
    fs.rmSync(path.join(contextDir, "audit.jsonl"), { force: true });
    const emptyTimeline = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24 },
    });
    assert.ok(!emptyTimeline.result?.isError);
    assert.ok((emptyTimeline.result?.content?.[0]?.text || "").includes("No personal context timeline events"));

    const nowIso = new Date().toISOString();
    fs.mkdirSync(contextDir, { recursive: true, mode: 0o700 });
    fs.writeFileSync(
      path.join(contextDir, "events.jsonl"),
      [
        JSON.stringify({
          schema: "personal-context/v1",
          id: "evt_001",
          t_start: nowIso,
          t_end: nowIso,
          modality: "visual_focus",
          producer: "dorazoom.macos",
          scene: {
            app_id: "com.todesktop.cursor",
            app_name: "Cursor",
            window_title: "ModeCoordinator.swift — Dorazoom",
          },
          intent: "annotate.copy_to_ai",
          focus: {
            emphasized_text: ["ORD-4807: Failed(502)"],
            typed_notes: ["Retry webhook timeout"],
            callouts: [{ step: 1, target_text: "Retry Webhook" }],
            gesture_kinds: ["arrow"],
            surrounding_text: "Webhook status 502 token sk-live-1234567890abcdefghij1234",
          },
          redacted_count: 1,
          artifact_ref: "test.png",
        }),
        JSON.stringify({
          schema: "personal-context/v1",
          id: "evt_002",
          t_start: nowIso,
          t_end: nowIso,
          modality: "speech",
          producer: "voice.local",
          scene: {
            app_id: "com.apple.Safari",
            app_name: "Safari",
            window_title: "Cloudflare DNS — alice@example.com",
          },
          intent: "speech.utterance",
          focus: {
            emphasized_text: ["Check DNS propagation"],
            typed_notes: [],
            callouts: [],
            gesture_kinds: [],
            surrounding_text: "Cloudflare DNS tab password=SuperSecret99 phone 13800138000 icon@2x.png",
          },
          redacted_count: 0,
          artifact_ref: null,
        }),
      ].join("\n") + "\n",
      { mode: 0o600 }
    );

    const timelineRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, query: "502", app_id: "cursor", limit: 10 },
    });
    const timelineText = timelineRes.result?.content?.[0]?.text || "";
    assert.ok(timelineText.includes("ModeCoordinator.swift — Dorazoom"), "Timeline missing window_title");
    assert.ok(timelineText.includes("ORD-4807: Failed(502)"), "Timeline missing emphasized focus text");
    assert.ok(timelineText.includes("Retry webhook timeout"), "Timeline missing typed note");
    assert.ok(!timelineText.includes("sk-live-1234567890abcdefghij1234"), "Timeline leaked raw API key!");
    assert.ok(timelineText.includes("[REDACTED:apiKey]"), "Timeline missing defensive redaction tag");
    assert.ok(!timelineText.includes("Cloudflare DNS"), "Timeline query/app_id filter failed");

    const speechRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, modality: "speech", limit: 10 },
    });
    const speechText = speechRes.result?.content?.[0]?.text || "";
    assert.ok(speechText.includes("Check DNS propagation"), "Modality filter missed speech event");
    assert.ok(!speechText.includes("ORD-4807"), "Modality filter failed to exclude visual_focus event");
    assert.ok(!speechText.includes("alice@example.com"), "Timeline leaked raw email in window_title!");
    assert.ok(!speechText.includes("SuperSecret99"), "Timeline leaked raw password assignment!");
    assert.ok(!speechText.includes("13800138000"), "Timeline leaked raw phone number!");
    assert.ok(speechText.includes("[REDACTED:email]"), "Timeline missing email redaction tag");
    assert.ok(speechText.includes("[REDACTED:credentialAssignment]"), "Timeline missing credentialAssignment redaction tag");
    assert.ok(speechText.includes("[REDACTED:phoneNumber]"), "Timeline missing phoneNumber redaction tag");
    assert.ok(speechText.includes("icon@2x.png"), "Timeline falsely redacted image asset filename!");

    // Oracle side-channel guard: querying redacted secret substrings must return 0 matches.
    const oracleSecretRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, query: "SuperSecret99", limit: 10 },
    });
    assert.ok(
      (oracleSecretRes.result?.content?.[0]?.text || "").includes("No personal context timeline events"),
      "Oracle leak: query matched redacted password!"
    );
    const oracleEmailRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, query: "alice@example.com", limit: 10 },
    });
    assert.ok(
      (oracleEmailRes.result?.content?.[0]?.text || "").includes("No personal context timeline events"),
      "Oracle leak: query matched redacted email!"
    );

    const auditPath = path.join(contextDir, "audit.jsonl");
    assert.ok(fs.existsSync(auditPath), "audit.jsonl was not created");
    assert.equal(fs.statSync(auditPath).mode & 0o777, 0o600, "audit.jsonl must have 0o600 permissions");
    const auditLines = fs.readFileSync(auditPath, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    assert.equal(auditLines.length, 5, "Expected 5 audit log entries");
    assert.equal(auditLines[1].client, "verify-mcp");
    assert.equal(auditLines[1].app_id, "cursor");
    assert.equal(auditLines[1].returned_count, 1);
    assert.equal(auditLines[2].modality, "speech");
    assert.equal(auditLines[2].returned_count, 1);
    assert.equal(auditLines[3].returned_count, 0);
    assert.equal(auditLines[4].returned_count, 0);
    pass("dorazoom_get_timeline supports window_title, app_id/modality filters, zero-oracle 6-category redaction, and 0600 audit.jsonl");

    // 15. Phase 2: POST /context/events (Origin guard, blacklist drop, speech ingest + 6-category redaction) & Cross-Modal Alignment + Episode Clustering.
    fs.rmSync(mirroredEventsPath, { force: true });
    const badOriginCtx = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Origin: "https://evil.example" },
      body: JSON.stringify({ modality: "speech", producer: "voice.local" }),
    });
    assert.equal(badOriginCtx.status, 403, "POST /context/events must reject web origins");

    const blacklistedCtx = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        modality: "speech",
        producer: "voice.local",
        scene: { app_id: "com.agilebits.onepassword7", app_name: "1Password" },
        focus: { emphasized_text: ["master password"] },
      }),
    });
    assert.equal(blacklistedCtx.status, 200);
    const blJson = await blacklistedCtx.json();
    assert.equal(blJson.dropped, "blacklisted_app");
    assert.ok(!fs.existsSync(mirroredEventsPath), "Blacklisted app must not create events.jsonl");

    const baseMs = Date.now() - 25 * 60 * 1000;
    const t0 = new Date(baseMs).toISOString();
    const t1 = new Date(baseMs + 4000).toISOString(); // +4s -> overlaps within ±15s with t0!
    const t2 = new Date(baseMs + 20 * 60 * 1000).toISOString(); // +20m -> Episode 2!

    const visPost = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        t_start: t0,
        t_end: t0,
        modality: "visual_focus",
        producer: "dorazoom.macos",
        scene: { app_id: "com.todesktop.cursor", app_name: "Cursor", window_title: "RetryPolicy.swift" },
        intent: "annotate.exit_with_drawings",
        focus: { emphasized_text: ["retry_limit = 1"], gesture_kinds: ["freehand_loop"] },
      }),
    });
    assert.equal(visPost.status, 201);

    const speechPost = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        t_start: t1,
        t_end: t1,
        modality: "speech",
        producer: "voice.local",
        scene: { app_id: "com.todesktop.cursor", app_name: "Cursor", window_title: "RetryPolicy.swift" },
        intent: "speech.utterance",
        focus: {
          emphasized_text: ["把这里的重试次数改成三次"],
          surrounding_text: "key sk-live-secret1234567890abcdef1234 mail bob@example.com password=TopSecret88",
        },
      }),
    });
    assert.equal(speechPost.status, 201);
    const speechPostJson = await speechPost.json();
    assert.equal(speechPostJson.ok, true);
    assert.ok(speechPostJson.redacted_count >= 3, "POST /context/events must count 6-category redactions");
    assert.ok(speechPostJson.bytes <= 3800, "POST /context/events must stay <= 3800 bytes");

    const ep2Post = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        t_start: t2,
        t_end: t2,
        modality: "visual_focus",
        producer: "dorazoom.macos",
        scene: { app_id: "com.apple.Terminal", app_name: "Terminal", window_title: "zsh — Dorazoom" },
        intent: "snip.copy",
        focus: { emphasized_text: ["All 377 tests passed"] },
      }),
    });
    assert.equal(ep2Post.status, 201);

    const rawCtxDisk = fs.readFileSync(mirroredEventsPath, "utf8");
    assert.ok(!rawCtxDisk.includes("sk-live-secret1234567890abcdef1234"), "POST /context/events leaked API key!");
    assert.ok(!rawCtxDisk.includes("bob@example.com"), "POST /context/events leaked email!");
    assert.ok(!rawCtxDisk.includes("TopSecret88"), "POST /context/events leaked password!");
    assert.equal(fs.statSync(mirroredEventsPath).mode & 0o777, 0o600);

    const alignedRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, group_episodes: true, episode_gap_minutes: 5, align_window_seconds: 15, limit: 10 },
    });
    const alignedMd = alignedRes.result?.content?.[0]?.text || "";
    assert.ok(alignedMd.includes("**Episodes**: 2"), "Expected 2 clustered episodes (20m gap)");
    assert.ok(alignedMd.includes("### Episode 1"), "Missing Episode 1 header");
    assert.ok(alignedMd.includes("### Episode 2"), "Missing Episode 2 header");
    assert.ok(alignedMd.includes("**Scene Flow**: Cursor | Terminal"), "Missing Scene Flow summary");
    assert.ok(
      alignedMd.includes("**Aligned speech (±15s)**: 把这里的重试次数改成三次"),
      "Missing cross-modal speech alignment on visual_focus event"
    );
    assert.ok(
      alignedMd.includes("**Aligned visual_focus (±15s)**: retry_limit = 1"),
      "Missing cross-modal visual alignment on speech event"
    );
    pass("POST /context/events enforces Origin/blacklist/redaction and dorazoom_get_timeline clusters episodes with ±15s cross-modal alignment");

    // 16. Verify --stats CLI reports privacy-safe aggregate metrics.
    const statsRes = spawnSync(MCP_CMD.bin, [...MCP_CMD.args, "--stats"], {
      encoding: "utf8",
      env: { ...process.env, PERSONAL_CONTEXT_DIR: contextDir },
    });
    assert.equal(statsRes.status, 0, "--stats must exit 0");
    assert.ok((statsRes.stdout || "").includes("3 events"), "--stats missing event count");
    assert.ok((statsRes.stdout || "").includes("Episodes (5m)  : 2"), "--stats missing episode count");
    assert.ok(!(statsRes.stdout || "").includes("把这里的重试次数改成三次"), "--stats must never print raw user content");
    pass("--stats CLI reports permissions, events, episodes, and redactions without leaking raw content");

    // 17. Legacy snip.copy deduplication: omit redundant Emphasized Focus when Context is present.
    const dupSnipPost = await fetch(`http://127.0.0.1:${port}/context/events`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        t_start: new Date(baseMs + 21 * 60 * 1000).toISOString(),
        t_end: new Date(baseMs + 21 * 60 * 1000).toISOString(),
        modality: "visual_focus",
        producer: "dorazoom.macos",
        scene: { app_id: "com.google.Chrome", app_name: "Chrome", window_title: "Pricing" },
        intent: "snip.copy",
        focus: {
          emphasized_text: ["Menu A", "Menu B"],
          gesture_kinds: ["snip_region"],
          surrounding_text: "Menu A · Menu B · Body C",
        },
      }),
    });
    assert.equal(dupSnipPost.status, 201);
    const dedupRes = await primaryClient.request("tools/call", {
      name: "dorazoom_get_timeline",
      arguments: { since_hours: 24, app_id: "chrome", limit: 5 },
    });
    const dedupMd = dedupRes.result?.content?.[0]?.text || "";
    assert.ok(dedupMd.includes("- **Context**: Menu A · Menu B · Body C"), "snip.copy must keep Context");
    assert.ok(!dedupMd.includes("**Emphasized Focus**"), "snip.copy with Context must omit duplicate Emphasized Focus line");
    pass("dorazoom_get_timeline deduplicates redundant Emphasized Focus on legacy snip.copy events");

    console.log(`\nAll ${checks.length} MCP verification checks passed!`);
  } finally {
    if (secondaryClient) {
      await secondaryClient.close();
    }
    if (primaryClient) {
      await primaryClient.close();
    }
    fs.rmSync(tempRoot, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error("MCP verification failed:", err);
  process.exit(1);
});
