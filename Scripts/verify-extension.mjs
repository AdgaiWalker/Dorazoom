#!/usr/bin/env node
/**
 * Pure Node.js verification suite for DoraZoom — Visual AI Inspector (MV3).
 * Zero external packages. Exits 0 on full pass, non-zero on any failure.
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const EXT_DIR = path.join(REPO_ROOT, 'extension');

let assertionsPassed = 0;
function check(label, fn) {
  try {
    fn();
    assertionsPassed += 1;
  } catch (err) {
    console.error(`FAIL: ${label}`);
    console.error(err);
    process.exit(1);
  }
}

function walkFiles(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkFiles(full));
    } else {
      out.push(full);
    }
  }
  return out;
}

function parsePngDimensions(filePath) {
  const buf = fs.readFileSync(filePath);
  assert.ok(buf.length >= 24, `PNG too small: ${filePath}`);
  const sig = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  for (let i = 0; i < sig.length; i += 1) {
    assert.equal(buf[i], sig[i], `Invalid PNG signature byte ${i} in ${filePath}`);
  }
  const ihdr = buf.subarray(12, 16).toString('ascii');
  assert.equal(ihdr, 'IHDR', `Missing IHDR chunk in ${filePath}`);
  const width = buf.readUInt32BE(16);
  const height = buf.readUInt32BE(20);
  return { width, height };
}

console.log('=== 1. Manifest V3 & File Integrity ===');
const manifestPath = path.join(EXT_DIR, 'manifest.json');
assert.ok(fs.existsSync(manifestPath), 'extension/manifest.json must exist');
const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));

check('manifest_version is 3', () => {
  assert.equal(manifest.manifest_version, 3);
});
check('manifest version matches latest CHANGELOG version', () => {
  const changelog = fs.readFileSync(path.join(path.dirname(EXT_DIR), 'CHANGELOG.md'), 'utf8');
  const m = changelog.match(/^## v(\d+\.\d+\.\d+)\b/m);
  assert.ok(m, 'CHANGELOG.md must declare a top semver heading');
  assert.equal(manifest.version, m[1]);
});
check('manifest name matches DoraZoom — Visual AI Inspector', () => {
  assert.equal(manifest.name, 'DoraZoom — Visual AI Inspector');
});
check('minimal permissions without <all_urls> or host_permissions', () => {
  const expected = ['activeTab', 'clipboardWrite', 'scripting', 'storage'];
  assert.deepEqual([...manifest.permissions].sort(), expected);
  assert.equal(manifest.host_permissions, undefined, 'host_permissions must not be declared');
  assert.ok(!manifest.permissions.includes('<all_urls>'));
});
check('action key present without default_popup (so onClicked fires)', () => {
  assert.ok(manifest.action && typeof manifest.action === 'object');
  assert.equal(manifest.action.default_popup, undefined);
});
check('toggle-inspector command configured correctly', () => {
  const cmd = manifest.commands?.['toggle-inspector'];
  assert.ok(cmd, 'commands.toggle-inspector missing');
  assert.equal(cmd.suggested_key?.default, 'Alt+Shift+D');
  assert.equal(cmd.suggested_key?.mac, 'MacCtrl+Shift+2');
});
check('all manifest-referenced files exist', () => {
  const referenced = [
    manifest.background?.service_worker,
    ...Object.values(manifest.icons || {}),
    ...Object.values(manifest.action?.default_icon || {})
  ].filter(Boolean);
  assert.ok(referenced.length >= 5, 'Expected service worker + icons');
  for (const rel of referenced) {
    const abs = path.join(EXT_DIR, rel);
    assert.ok(fs.existsSync(abs), `Missing referenced file: ${rel}`);
  }
});

console.log('=== 2. PNG Icon IHDR Dimension Verification ===');
for (const size of [16, 32, 48, 128]) {
  check(`icons/icon-${size}.png is exactly ${size}x${size}`, () => {
    const iconPath = path.join(EXT_DIR, 'icons', `icon-${size}.png`);
    const { width, height } = parsePngDimensions(iconPath);
    assert.equal(width, size);
    assert.equal(height, size);
  });
}

console.log('=== 3. CSP Audit & Syntax Check (node --check) ===');
const allExtFiles = walkFiles(EXT_DIR);
const codeFiles = allExtFiles.filter((f) => /\.(js|mjs|html|css)$/i.test(f));

for (const filePath of codeFiles) {
  const rel = path.relative(REPO_ROOT, filePath);
  const src = fs.readFileSync(filePath, 'utf8');
  check(`No CSP violations in ${rel}`, () => {
    assert.ok(!/\beval\s*\(/.test(src), `eval() found in ${rel}`);
    assert.ok(!/\bnew\s+Function\s*\(/.test(src), `new Function() found in ${rel}`);
    assert.ok(!/<script\b/i.test(src), `inline <script> found in ${rel}`);
  });
}

check('service-worker.js uses async/await (no .then chains) and return true in onMessage', () => {
  const swSrc = fs.readFileSync(path.join(EXT_DIR, 'service-worker.js'), 'utf8');
  assert.ok(!/\.then\s*\(/.test(swSrc), '.then() chain found in service-worker.js');
  assert.ok(/return\s+true\s*;/.test(swSrc), 'return true missing in onMessage listener');
  assert.ok(/CAPTURE_VISIBLE_TAB/.test(swSrc), 'CAPTURE_VISIBLE_TAB handler missing');
  assert.ok(/DORAZOOM_UPLOAD_SHARE/.test(swSrc), 'DORAZOOM_UPLOAD_SHARE handler missing');
  assert.ok(/https:\/\/s\.dorazoom\.goodloop\.si\/api\/shares/.test(swSrc), 'Share API endpoint missing');
  assert.ok(/DORAZOOM_MCP_HANDOFF/.test(swSrc), 'DORAZOOM_MCP_HANDOFF handler missing');
  assert.ok(/http:\/\/127\.0\.0\.1:47831\/handoff/.test(swSrc), 'Local MCP handoff endpoint missing');
  assert.ok(/AbortController/.test(swSrc), 'AbortController timeout guard missing for local MCP handoff');
  assert.ok(/MCP_HANDOFF_TIMEOUT_MS\s*=\s*150/.test(swSrc), '150ms MCP handoff timeout constant missing');
});

check('overlay.js wires Share Link (S) button/shortcut and best-effort MCP handoff on Copy for AI', () => {
  const overlaySrc = fs.readFileSync(path.join(EXT_DIR, 'content/overlay.js'), 'utf8');
  assert.ok(/makeBtn\('shareLink',\s*'S'/.test(overlaySrc), 'Share Link (S) button missing');
  assert.ok(/k === 's'/.test(overlaySrc), 'S keyboard shortcut missing');
  assert.ok(/DORAZOOM_UPLOAD_SHARE/.test(overlaySrc), 'DORAZOOM_UPLOAD_SHARE dispatch missing');
  assert.ok(/DORAZOOM_MCP_HANDOFF/.test(overlaySrc), 'DORAZOOM_MCP_HANDOFF dispatch missing');
  assert.ok(/toastShared/.test(overlaySrc) && /已复制分享链接/.test(overlaySrc), 'Bilingual share toast missing');
});

const jsFiles = allExtFiles.filter((f) => /\.(js|mjs)$/i.test(f));
for (const jsFile of jsFiles) {
  const rel = path.relative(REPO_ROOT, jsFile);
  check(`node --check passes for ${rel}`, () => {
    execFileSync(process.execPath, ['--check', jsFile], { stdio: 'pipe' });
  });
}

console.log('=== 4. Core ES Module Unit Tests ===');
const secretScanner = await import(pathToFileURL(path.join(EXT_DIR, 'core/secret-scanner.mjs')).href);
const domInspector = await import(pathToFileURL(path.join(EXT_DIR, 'core/dom-inspector.mjs')).href);
const cropPlanner = await import(pathToFileURL(path.join(EXT_DIR, 'core/crop-planner.mjs')).href);
const undoStackMod = await import(pathToFileURL(path.join(EXT_DIR, 'core/undo-stack.mjs')).href);

// --- secret-scanner.mjs tests (12 assertions) ---
check('detects OpenAI sk- API key', () => {
  const res = secretScanner.scanTextForSecrets('key: ' + 'sk' + '-proj-AbCdEfGhIjKlMnOpQrStUvWxYz123456');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'openai_api_key');
});

check('detects Anthropic sk-ant- API key', () => {
  const res = secretScanner.scanTextForSecrets('ANTHROPIC=' + 'sk-ant' + '-api03-1234567890abcdefGHIJ');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'anthropic_api_key');
});

check('detects GitHub ghp_ token', () => {
  const res = secretScanner.scanTextForSecrets('token ' + 'ghp' + '_1234567890abcdefghij1234567890abcd');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'github_token');
});

check('detects GitHub fine-grained github_pat_ token', () => {
  const res = secretScanner.scanTextForSecrets('github_' + 'pat_11ABCDEFG_0123456789abcdefghijklmno');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'github_pat');
});

check('detects AWS AKIA access key', () => {
  const res = secretScanner.scanTextForSecrets('AWS_ACCESS_KEY_ID=' + 'AKIA' + 'IOSFODNN7EXAMPLE');
  assert.ok(res.some((m) => m.kind === 'aws_access_key'));
});

check('detects Google AIza API key', () => {
  const res = secretScanner.scanTextForSecrets('AIza' + 'SyDaGmWKa4JsXZ-HjGw7ISLn_3namBGewQe');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'google_api_key');
});

check('detects Slack xoxb- token', () => {
  const res = secretScanner.scanTextForSecrets('xox' + 'b-123456789012-123456789012-abcdefABCDEF123456');
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'slack_token');
});

check('detects JWT token (eyJ...)', () => {
  const jwt = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkRvcmEifQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c';
  const res = secretScanner.scanTextForSecrets(`Authorization: ${jwt}`);
  assert.equal(res.length, 1);
  assert.equal(res[0].kind, 'jwt');
});

check('detects Bearer token and credential assignments', () => {
  const res1 = secretScanner.scanTextForSecrets('Authorization: Bearer super_secret_token_9876543210');
  assert.equal(res1.length, 1);
  assert.equal(res1[0].kind, 'bearer_token');

  const res2 = secretScanner.scanTextForSecrets('password="MySuperSecretPassword123!"');
  assert.equal(res2.length, 1);
  assert.equal(res2[0].kind, 'credential_assignment');
});

check('detects email and phone numbers', () => {
  const res = secretScanner.scanTextForSecrets('Contact alice.dev@example.com or +1-415-555-0199 or 13812345678');
  assert.equal(res.filter((m) => m.kind === 'email').length, 1);
  assert.equal(res.filter((m) => m.kind === 'phone').length, 2);
});

check('ignores clean normal UI copy without false positives', () => {
  const res = secretScanner.scanTextForSecrets('Submit order #2026-04-12 — Total $49.00 (2 items)');
  assert.equal(res.length, 0);
  assert.equal(secretScanner.hasSecrets('Hello world'), false);
});

check('maskSecretValue redacts sensitive middle characters', () => {
  const masked = secretScanner.maskSecretValue('sk' + '-proj-1234567890abcdef');
  assert.ok(!masked.includes('1234567890'));
  assert.equal(masked, 'sk-…ef');
});

// --- dom-inspector.mjs tests (7 assertions) ---
check('buildCssSelector prioritizes data-testid > #id > tag.classes > aria-label > role > tag', () => {
  assert.equal(
    domInspector.buildCssSelector({ tag: 'BUTTON', id: 'save', dataTestId: 'save-btn', classes: ['primary'] }),
    'button[data-testid="save-btn"]'
  );
  assert.equal(
    domInspector.buildCssSelector({ tag: 'DIV', id: 'hero-title', classes: ['title'] }),
    '#hero-title'
  );
  assert.equal(
    domInspector.buildCssSelector({ tag: 'BUTTON', classes: ['btn', 'btn-lg', 'cta', 'extra'] }),
    'button.btn.btn-lg.cta'
  );
  assert.equal(
    domInspector.buildCssSelector({ tag: 'INPUT', ariaLabel: 'Search docs' }),
    'input[aria-label="Search docs"]'
  );
  assert.equal(
    domInspector.buildCssSelector({ tag: 'NAV', role: 'navigation' }),
    'nav[role="navigation"]'
  );
});

check('formatCalloutBadge renders circled numbers ①②③ and fallback (21)', () => {
  assert.equal(domInspector.formatCalloutBadge(1), '①');
  assert.equal(domInspector.formatCalloutBadge(2), '②');
  assert.equal(domInspector.formatCalloutBadge(3), '③');
  assert.equal(domInspector.formatCalloutBadge(21), '(21)');
});

check('matchElementsToAnnotations pairs annotations with overlapping DOM elements and skips redactions', () => {
  const annotations = [
    { type: 'callout', x: 120, y: 60, radius: 14, stepNumber: 1 },
    { type: 'redact', rect: { x: 400, y: 200, width: 100, height: 24 } }
  ];
  const elements = [
    { tag: 'header', id: 'top-bar', rect: { x: 0, y: 0, width: 1200, height: 80 } },
    { tag: 'button', dataTestId: 'login-btn', text: 'Sign In', rect: { x: 100, y: 40, width: 80, height: 36 } }
  ];
  const matched = domInspector.matchElementsToAnnotations(annotations, elements);
  assert.equal(matched.length, 1);
  assert.equal(matched[0].selector, 'button[data-testid="login-btn"]');
});

check('formatAiContextPrompt formats URL, viewport, note, callouts, and masks redacted text', () => {
  const redactedSecret = 'sk-ant' + '-secret1234567890abcdef';
  const md = domInspector.formatAiContextPrompt({
    url: 'https://app.example.com/settings',
    title: 'Account Settings',
    viewport: { width: 1440, height: 900 },
    note: 'Align primary CTA button',
    annotations: [
      { type: 'callout', x: 120, y: 60, radius: 14, stepNumber: 1 },
      { type: 'ellipse', rect: { x: 200, y: 150, width: 180, height: 40 } },
      { type: 'redact', rect: { x: 200, y: 150, width: 180, height: 40 } }
    ],
    elements: [
      {
        tag: 'button',
        dataTestId: 'save-cta',
        text: 'Save Changes',
        rect: { x: 100, y: 44, width: 110, height: 36 },
        styles: { display: 'inline-flex', fontSize: '14px', color: 'rgb(255, 255, 255)' }
      },
      {
        tag: 'code',
        id: 'api-secret',
        text: redactedSecret,
        rect: { x: 205, y: 155, width: 170, height: 30 }
      }
    ]
  });

  assert.ok(md.includes('## DoraZoom Visual Context'));
  assert.ok(md.includes('https://app.example.com/settings'));
  assert.ok(md.includes('1440×900'));
  assert.ok(md.includes('Align primary CTA button'));
  assert.ok(md.includes('① `button[data-testid="save-cta"]`'));
  assert.ok(md.includes('Save Changes'));
  assert.ok(md.includes('[REDACTED]'));
  assert.ok(!md.includes(redactedSecret), 'Redacted element text must never leak into prompt');
});

// --- crop-planner.mjs tests (5 assertions) ---
check('planSmartCrop returns full viewport when no annotations exist', () => {
  const crop = cropPlanner.planSmartCrop([], { width: 1440, height: 900 });
  assert.deepEqual(crop, { x: 0, y: 0, width: 1440, height: 900, isFullViewport: true });
});

check('planSmartCrop enforces minimum width/height centered around small annotation', () => {
  const crop = cropPlanner.planSmartCrop(
    [{ type: 'callout', x: 700, y: 450, radius: 14 }],
    { width: 1440, height: 900 },
    { padding: 40, minWidth: 480, minHeight: 320 }
  );
  assert.equal(crop.isFullViewport, false);
  assert.equal(crop.width, 480);
  assert.equal(crop.height, 320);
  assert.equal(crop.x, 460);
  assert.equal(crop.y, 290);
});

check('planSmartCrop clamps strictly inside viewport when annotation is near top-left corner', () => {
  const crop = cropPlanner.planSmartCrop(
    [{ type: 'ellipse', rect: { x: 10, y: 15, width: 60, height: 40 } }],
    { width: 1280, height: 800 },
    { padding: 96, minWidth: 480, minHeight: 320 }
  );
  assert.equal(crop.x, 0);
  assert.equal(crop.y, 0);
  assert.ok(crop.x + crop.width <= 1280);
  assert.ok(crop.y + crop.height <= 800);
});

check('planSmartCrop clamps strictly inside viewport when annotation is near bottom-right corner', () => {
  const crop = cropPlanner.planSmartCrop(
    [{ type: 'ellipse', rect: { x: 1200, y: 740, width: 70, height: 50 } }],
    { width: 1280, height: 800 },
    { padding: 96, minWidth: 480, minHeight: 320 }
  );
  assert.equal(crop.x + crop.width, 1280);
  assert.equal(crop.y + crop.height, 800);
  assert.ok(crop.x >= 0 && crop.y >= 0);
});

check('planSmartCrop snaps to full viewport when crop exceeds maxCoverageRatio', () => {
  const crop = cropPlanner.planSmartCrop(
    [{ type: 'ellipse', rect: { x: 40, y: 40, width: 1200, height: 720 } }],
    { width: 1280, height: 800 }
  );
  assert.equal(crop.isFullViewport, true);
  assert.equal(crop.width, 1280);
  assert.equal(crop.height, 800);
});

// --- undo-stack.mjs tests (6 assertions) ---
check('UndoStack push and single-step undo/redo work cleanly', () => {
  const stack = undoStackMod.createUndoStack();
  assert.equal(stack.canUndo(), false);
  stack.push({ type: 'ellipse', rect: { x: 10, y: 10, width: 50, height: 30 } });
  stack.push({ type: 'callout', x: 100, y: 100, stepNumber: 1 });
  assert.equal(stack.getState().length, 2);
  assert.equal(stack.depth(), 2);

  const u1 = stack.undo();
  assert.equal(u1.ok, true);
  assert.equal(u1.state.length, 1);
  assert.equal(stack.canRedo(), true);

  const r1 = stack.redo();
  assert.equal(r1.ok, true);
  assert.equal(r1.state.length, 2);
});

check('UndoStack applyBatchRedactions is 1-step undoable', () => {
  const stack = undoStackMod.createUndoStack([{ type: 'callout', x: 20, y: 20, stepNumber: 1 }]);
  const res = stack.applyBatchRedactions([
    { type: 'redact', rect: { x: 10, y: 10, width: 80, height: 20 } },
    { type: 'redact', rect: { x: 10, y: 40, width: 90, height: 20 } },
    { type: 'redact', rect: { x: 10, y: 70, width: 70, height: 20 } }
  ]);
  assert.equal(res.added, 3);
  assert.equal(stack.getState().length, 4);
  assert.equal(stack.depth(), 1);

  const undone = stack.undo();
  assert.equal(undone.ok, true);
  assert.equal(undone.state.length, 1);
  assert.equal(undone.state[0].type, 'callout');
});

check('UndoStack clear() is 1-step undoable without losing prior annotations', () => {
  const stack = undoStackMod.createUndoStack();
  stack.push({ type: 'pen', points: [{ x: 1, y: 1 }, { x: 5, y: 5 }] });
  stack.push({ type: 'arrow', from: { x: 1, y: 1 }, to: { x: 20, y: 20 } });
  const cleared = stack.clear();
  assert.equal(cleared.cleared, 2);
  assert.equal(stack.getState().length, 0);

  const restored = stack.undo();
  assert.equal(restored.ok, true);
  assert.equal(restored.state.length, 2);
});

check('UndoStack reset() cleanly isolates overlay sessions', () => {
  const stack = undoStackMod.createUndoStack();
  stack.push({ type: 'ellipse', rect: { x: 1, y: 2, width: 30, height: 40 } });
  stack.clear();
  assert.equal(stack.canUndo(), true);

  stack.reset();
  assert.equal(stack.getState().length, 0);
  assert.equal(stack.canUndo(), false);
  assert.equal(stack.canRedo(), false);
  assert.equal(stack.undo().ok, false);
});

check('UndoStack returns deep-cloned state immune to external mutation', () => {
  const stack = undoStackMod.createUndoStack();
  stack.push({ type: 'ellipse', rect: { x: 10, y: 20, width: 30, height: 40 } });
  const snapshot = stack.getState();
  snapshot[0].rect.x = 9999;
  assert.equal(stack.getState()[0].rect.x, 10);
});

check('UndoStack empty batch and empty clear are no-ops (no empty undo frames)', () => {
  const stack = undoStackMod.createUndoStack();
  assert.equal(stack.clear().cleared, 0);
  assert.equal(stack.applyBatchRedactions([]).added, 0);
  assert.equal(stack.depth(), 0);
});

console.log(`\nALL CHECKS PASSED (${assertionsPassed} verification groups / assertions).`);
