#!/usr/bin/env node
/**
 * DoraZoom website 12-test usability & design-invariant verification suite.
 * Zero npm dependencies (Node 22+ native fetch/WebSocket + macOS Chrome CDP).
 *
 * Usage:
 *   node Scripts/verify-website-usability.mjs
 *   node Scripts/verify-website-usability.mjs --url https://dorazoom.goodloop.si
 */
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DIST = path.join(ROOT, 'website', 'dist');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

const args = process.argv.slice(2);
const urlIdx = args.indexOf('--url');
const LIVE_URL = urlIdx >= 0 ? args[urlIdx + 1]?.replace(/\/+$/, '') : null;
const shotIdx = args.indexOf('--screenshots');
const SHOT_DIR = shotIdx >= 0 ? args[shotIdx + 1] : null;
if (SHOT_DIR) fs.mkdirSync(SHOT_DIR, { recursive: true });

const delay = (ms) => new Promise((r) => setTimeout(r, ms));
const assert = (cond, msg) => {
  if (!cond) throw new Error(msg);
};

function freePort() {
  return new Promise((resolve, reject) => {
    const s = net.createServer();
    s.listen(0, '127.0.0.1', () => {
      const p = s.address().port;
      s.close(() => resolve(p));
    });
    s.on('error', reject);
  });
}

function hexToRgb(hex) {
  const clean = hex.trim().replace('#', '');
  const full = clean.length === 3 ? clean.split('').map((c) => c + c).join('') : clean;
  const n = parseInt(full, 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}
function relLum([r, g, b]) {
  const f = (v) => {
    const x = v / 255;
    return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}
function contrastRatio(a, b) {
  const l1 = relLum(hexToRgb(a));
  const l2 = relLum(hexToRgb(b));
  const [hi, lo] = l1 >= l2 ? [l1, l2] : [l2, l1];
  return (hi + 0.05) / (lo + 0.05);
}

class CDPClient {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.id = 0;
    this.pending = new Map();
    this.events = [];
    this.listeners = new Map();
  }
  async connect() {
    this.ws = new WebSocket(this.wsUrl);
    await new Promise((resolve, reject) => {
      this.ws.addEventListener('open', resolve, { once: true });
      this.ws.addEventListener('error', reject, { once: true });
    });
    this.ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(String(ev.data));
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (msg.error) reject(new Error(`${msg.error.code}: ${msg.error.message}`));
        else resolve(msg.result);
      } else if (msg.method) {
        const fns = this.listeners.get(msg.method);
        if (fns) for (const fn of fns) fn(msg.params);
      }
    });
  }
  on(method, fn) {
    if (!this.listeners.has(method)) this.listeners.set(method, []);
    this.listeners.get(method).push(fn);
  }
  clearListeners(method) {
    this.listeners.delete(method);
  }
  send(method, params = {}) {
    const id = ++this.id;
    this.ws.send(JSON.stringify({ id, method, params }));
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => {
        if (this.pending.has(id)) {
          this.pending.delete(id);
          reject(new Error(`CDP timeout: ${method}`));
        }
      }, 20000);
      this.pending.set(id, {
        resolve: (v) => { clearTimeout(t); resolve(v); },
        reject: (e) => { clearTimeout(t); reject(e); },
      });
    });
  }
  async eval(expr) {
    const r = await this.send('Runtime.evaluate', {
      expression: expr,
      returnByValue: true,
      awaitPromise: true,
    });
    if (r.exceptionDetails) {
      throw new Error(`JS error: ${r.exceptionDetails.exception?.description || r.exceptionDetails.text}`);
    }
    return r.result?.value;
  }
  async navigate(url) {
    await this.send('Page.navigate', { url });
    for (let i = 0; i < 60; i++) {
      await delay(100);
      const state = await this.eval('document.readyState').catch(() => '');
      if (state === 'complete') break;
    }
    await this.eval('document.fonts?.ready ? document.fonts.ready.then(() => true) : true').catch(() => {});
    await delay(180);
  }
  async setViewport(width, height, mobile = false, scheme = 'light') {
    await this.send('Emulation.setDeviceMetricsOverride', {
      width, height, deviceScaleFactor: 2, mobile,
    });
    await this.send('Emulation.setEmulatedMedia', {
      features: [{ name: 'prefers-color-scheme', value: scheme }],
    });
    await delay(150);
  }
  async screenshot(filename) {
    if (!SHOT_DIR) return;
    const { data } = await this.send('Page.captureScreenshot', { format: 'png' });
    fs.writeFileSync(path.join(SHOT_DIR, filename), Buffer.from(data, 'base64'));
  }
  async close() {
    try { this.ws?.close(); } catch {}
  }
}

async function run() {
  let server = null;
  let chrome = null;
  let tmpDir = null;
  let cdp = null;
  const results = [];
  const consoleErrors = [];
  const badResponses = [];

  const test = async (id, name, fn) => {
    try {
      const detail = await fn();
      results.push({ id, name, pass: true, detail: detail || 'ok' });
      console.log(`PASS ${id} ${name}${detail ? ` — ${detail}` : ''}`);
    } catch (err) {
      results.push({ id, name, pass: false, detail: err.message });
      console.log(`FAIL ${id} ${name} — ${err.message}`);
    }
  };

  try {
    let baseUrl = LIVE_URL;
    if (!baseUrl) {
      const port = await freePort();
      server = spawn('python3', ['-m', 'http.server', String(port), '--bind', '127.0.0.1'], {
        cwd: DIST,
        stdio: 'ignore',
      });
      baseUrl = `http://127.0.0.1:${port}`;
      for (let i = 0; i < 30; i++) {
        try {
          const r = await fetch(`${baseUrl}/`);
          if (r.ok) break;
        } catch {}
        await delay(100);
      }
    }

    const debugPort = await freePort();
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dz-cdp-'));
    chrome = spawn(CHROME, [
      '--headless=new',
      `--remote-debugging-port=${debugPort}`,
      `--user-data-dir=${tmpDir}`,
      '--no-first-run',
      '--no-default-browser-check',
      '--disable-gpu',
      '--disable-extensions',
      '--hide-scrollbars',
      'about:blank',
    ], { stdio: 'ignore' });

    let wsUrl = null;
    for (let i = 0; i < 50; i++) {
      try {
        const list = await (await fetch(`http://127.0.0.1:${debugPort}/json/list`)).json();
        const page = list.find((t) => t.type === 'page') || list[0];
        if (page?.webSocketDebuggerUrl) { wsUrl = page.webSocketDebuggerUrl; break; }
      } catch {}
      await delay(120);
    }
    assert(wsUrl, 'Failed to connect to headless Chrome CDP');

    cdp = new CDPClient(wsUrl);
    await cdp.connect();
    await cdp.send('Page.enable');
    await cdp.send('Runtime.enable');
    await cdp.send('Network.enable');

    cdp.on('Runtime.consoleAPICalled', (p) => {
      if (p.type === 'error') {
        const msg = p.args?.map((a) => a.value ?? a.description ?? '').join(' ');
        consoleErrors.push(msg);
      }
    });
    cdp.on('Runtime.exceptionThrown', (p) => {
      consoleErrors.push(p.exceptionDetails?.exception?.description || p.exceptionDetails?.text || 'exception');
    });
    cdp.on('Network.responseReceived', (p) => {
      if (p.response.status >= 400) {
        badResponses.push(`${p.response.status} ${p.response.url}`);
      }
    });

    await cdp.setViewport(1280, 800, false, 'light');
    await cdp.navigate(`${baseUrl}/?lang=zh`);

    // T01: Shortcut truth
    await test('T01', 'Shortcut truth (Control+6 snip, Control+2 draw)', async () => {
      // Open drawer briefly to include step copy
      await cdp.eval(`document.getElementById('toggle-start').click()`);
      await delay(80);
      const txt = await cdp.eval(`document.body.innerText`);
      await cdp.eval(`document.getElementById('close-start').click()`);
      assert(txt.includes('Control+6'), 'Missing Control+6 shortcut');
      assert(txt.includes('Control+2'), 'Missing Control+2 shortcut');
      assert(!/Control\+4[^.\n]{0,12}(截屏|snip|capture)/i.test(txt), 'Wrong shortcut Control+4 described as snip');
      assert(!/⌃4[^.\n]{0,12}(截屏|snip|capture)/i.test(txt), 'Wrong shortcut ⌃4 described as snip');
      return 'Control+6 & Control+2 verified';
    });

    // T02: Zero-flash inline logo on all 4 pages
    await test('T02', 'Zero-flash inline PNG logo on all 4 pages', async () => {
      const pages = ['/', '/privacy/', '/terms/', '/support/'];
      const widths = [];
      for (const p of pages) {
        await cdp.navigate(`${baseUrl}${p}?lang=zh`);
        const info = await cdp.eval(`(() => {
          const img = document.querySelector('header img');
          if (!img) return null;
          return {
            inline: img.getAttribute('src')?.startsWith('data:image/png;base64,'),
            complete: img.complete,
            natW: img.naturalWidth,
            natH: img.naturalHeight,
          };
        })()`);
        assert(info && info.inline, `${p}: header logo not inline base64 PNG`);
        assert(info.complete && info.natW >= 44 && info.natH >= 44, `${p}: logo invalid ${JSON.stringify(info)}`);
        widths.push(`${p}:${info.natW}px`);
      }
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      return widths.join(', ');
    });

    // T03: Above-the-fold 1280x800
    await test('T03', 'Above-the-fold 1280×800 (h1, CTA, plate <= 800)', async () => {
      await cdp.setViewport(1280, 800, false, 'light');
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      await cdp.screenshot('v6-1280x800-zh.png');
      const m = await cdp.eval(`(() => {
        const h1 = document.getElementById('hero-title').getBoundingClientRect();
        const cta = document.getElementById('primary-cta').getBoundingClientRect();
        const plate = document.querySelector('.archival-plate').getBoundingClientRect();
        return {
          h1Top: Math.round(h1.top), h1Bot: Math.round(h1.bottom),
          ctaBot: Math.round(cta.bottom),
          plateBot: Math.round(plate.bottom),
        };
      })()`);
      assert(m.h1Top >= 48 && m.h1Bot <= 800, `h1 out of fold: ${JSON.stringify(m)}`);
      assert(m.ctaBot <= 800, `CTA below fold: ${JSON.stringify(m)}`);
      assert(m.plateBot <= 800, `Plate below 800px fold: ${m.plateBot}`);
      return `h1=${m.h1Bot}, cta=${m.ctaBot}, plate=${m.plateBot}`;
    });

    // T04: Zero horizontal overflow across 6 widths × 2 locales
    await test('T04', 'Zero horizontal overflow vw ∈ {320,390,768,981,1280,1440} ZH/EN', async () => {
      const widths = [320, 390, 768, 981, 1280, 1440];
      const worst = [];
      for (const lang of ['zh', 'en']) {
        await cdp.navigate(`${baseUrl}/?lang=${lang}`);
        for (const w of widths) {
          await cdp.setViewport(w, w < 700 ? 844 : 900, w < 700, 'light');
          const res = await cdp.eval(`({ sw: document.documentElement.scrollWidth, iw: window.innerWidth })`);
          assert(res.sw <= res.iw + 1, `${lang} @ ${w}px overflow: scrollWidth=${res.sw} > innerWidth=${res.iw}`);
          worst.push(`${lang}@${w}:${res.sw}/${res.iw}`);
        }
      }
      await cdp.setViewport(390, 844, true, 'light');
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      await cdp.screenshot('v6-mobile-390.png');
      await cdp.setViewport(1280, 800, false, 'light');
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      return 'all 12 viewport/locale pairs clean';
    });

    // T05: Column height parity (drawer closed & open)
    await test('T05', 'Column height parity |leadH - plateH| <= 2px', async () => {
      const readParity = () => cdp.eval(`(() => {
        const l = document.querySelector('.lead-col').getBoundingClientRect();
        const p = document.querySelector('.plate-col').getBoundingClientRect();
        return { l: Math.round(l.height * 10) / 10, p: Math.round(p.height * 10) / 10, diff: Math.abs(l.height - p.height) };
      })()`);
      const closed = await readParity();
      assert(closed.diff <= 2, `Closed parity broken: ${JSON.stringify(closed)}`);
      await cdp.eval(`document.getElementById('toggle-start').click()`);
      await delay(80);
      const open = await readParity();
      const drawerVisible = await cdp.eval(`!document.getElementById('start-drawer').hidden`);
      await cdp.eval(`document.getElementById('close-start').click()`);
      assert(drawerVisible, 'start-drawer failed to open');
      assert(open.diff <= 2, `Open parity broken: ${JSON.stringify(open)}`);
      return `closed diff=${closed.diff.toFixed(1)}px (${closed.l}/${closed.p}), open diff=${open.diff.toFixed(1)}px`;
    });

    // T06: Formal red-ink pixel non-collision for §1, §2, §3 in ZH & EN
    await test('T06', 'Red-ink non-collision (§1, §2, §3 in ZH & EN, pixel-level)', async () => {
      const report = [];
      for (const lang of ['zh', 'en']) {
        await cdp.setViewport(1280, 800, false, 'light');
        await cdp.navigate(`${baseUrl}/?lang=${lang}`);
        for (const sec of [1, 2, 3]) {
          const check = await cdp.eval(`(() => {
            document.getElementById('sec-${sec}').click();
            const wrap = document.getElementById('proof-wrap').getBoundingClientRect();
            const c = document.getElementById('ink-canvas');
            const ctx = c.getContext('2d');
            const sx = c.width / wrap.width;
            const sy = c.height / wrap.height;
            const data = ctx.getImageData(0, 0, c.width, c.height).data;
            const isRed = (x, y) => {
              const i = (y * c.width + x) * 4;
              const r = data[i], g = data[i + 1], b = data[i + 2], a = data[i + 3];
              return a > 120 && r > 150 && r > g + 60 && r > b + 60;
            };
            const countRedIn = (rect) => {
              const x0 = Math.max(0, Math.floor((rect.left - wrap.left) * sx));
              const x1 = Math.min(c.width - 1, Math.ceil((rect.right - wrap.left) * sx));
              const y0 = Math.max(0, Math.floor((rect.top - wrap.top) * sy));
              const y1 = Math.min(c.height - 1, Math.ceil((rect.bottom - wrap.top) * sy));
              let hits = 0;
              for (let y = y0; y <= y1; y++) {
                for (let x = x0; x <= x1; x++) {
                  if (isRed(x, y)) hits++;
                }
              }
              return hits;
            };
            const ownHits = countRedIn(document.getElementById('sec-${sec}').getBoundingClientRect());
            const leaks = {};
            for (const other of [1, 2, 3]) {
              if (other === ${sec}) continue;
              leaks['sec' + other] = countRedIn(document.getElementById('sec-' + other).getBoundingClientRect());
            }
            if (${sec} === 2) {
              leaks.redactCap = countRedIn(document.getElementById('redact-cap').getBoundingClientRect());
            }
            return { ownHits, leaks };
          })()`);
          assert(check.ownHits > 80, `${lang} §${sec}: expected visible red loop, got ${check.ownHits}px`);
          for (const [k, v] of Object.entries(check.leaks)) {
            assert(v === 0, `${lang} §${sec}: red ink leaked ${v}px into ${k}`);
          }
          report.push(`${lang}§${sec}:0leak`);
        }
      }
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      return report.join(' ');
    });

    // T07: Fail-Closed Privacy
    await test('T07', 'Fail-Closed privacy (redacted DOM omits secrets; OFF exposes)', async () => {
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      await cdp.eval(`document.getElementById('sec-2').click()`);
      const onState = await cdp.eval(`({
        pressed: document.getElementById('toggle-redact').getAttribute('aria-pressed'),
        body: document.body.innerText,
        reply: document.getElementById('reply-copy').innerText,
      })`);
      assert(onState.pressed === 'true', 'Redact should default to true');
      for (const secret of ['sk_live', '138', '4c2e']) {
        assert(!onState.body.includes(secret), `Secret fragment "${secret}" leaked in redacted DOM`);
      }
      assert(onState.reply.includes('涂黑') && onState.reply.includes('不会猜测'), `Missing refusal copy: ${onState.reply}`);

      await cdp.eval(`document.getElementById('toggle-redact').click()`);
      const offState = await cdp.eval(`({
        pressed: document.getElementById('toggle-redact').getAttribute('aria-pressed'),
        bar: document.getElementById('target-2').innerText,
        status: document.getElementById('reply-status').innerText,
      })`);
      assert(offState.pressed === 'false', 'Redact toggle failed to turn off');
      assert(offState.bar.includes('sk_live'), 'Expected exposed demo string when OFF');
      assert(offState.status.includes('警告') || offState.status.includes('WARNING'), `Missing OFF warning: ${offState.status}`);
      await cdp.eval(`document.getElementById('reset-mark').click()`);
      return '0 leaks ON; warning & demo exposed OFF';
    });

    // T08: Freehand drag across §3 + anti-clobber on section click when redactOn=false
    await test('T08', 'Freehand drag (§3) & anti-clobber preserves redactOn=false', async () => {
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      const sec3 = await cdp.eval(`(() => {
        const r = document.getElementById('sec-3').getBoundingClientRect();
        return { x: r.left + 40, y: (r.top + r.bottom) / 2, x2: r.left + 220 };
      })()`);
      await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: sec3.x, y: sec3.y, button: 'left', clickCount: 1 });
      for (let i = 1; i <= 8; i++) {
        await cdp.send('Input.dispatchMouseEvent', {
          type: 'mouseMoved',
          x: sec3.x + ((sec3.x2 - sec3.x) * i) / 8,
          y: sec3.y + Math.sin(i * 0.8) * 10,
          button: 'left',
        });
      }
      await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: sec3.x2, y: sec3.y, button: 'left', clickCount: 1 });
      await delay(80);
      const afterDrag = await cdp.eval(`document.getElementById('reply-copy').innerText`);
      assert(afterDrag.includes('§3'), `Drag across §3 did not update reply: ${afterDrag}`);

      // Toggle redact OFF, then click §1 — MUST preserve redactOn === false!
      await cdp.eval(`document.getElementById('toggle-redact').click()`);
      const beforeClick = await cdp.eval(`document.getElementById('toggle-redact').getAttribute('aria-pressed')`);
      assert(beforeClick === 'false', 'Failed to toggle redact OFF');
      await cdp.eval(`document.getElementById('sec-1').click()`);
      const afterClick = await cdp.eval(`({
        pressed: document.getElementById('toggle-redact').getAttribute('aria-pressed'),
        reply: document.getElementById('reply-copy').innerText,
      })`);
      assert(afterClick.pressed === 'false', 'INV-4 violated: clicking §1 silently clobbered redactOn back to true');
      assert(afterClick.reply.includes('§1'), `Click §1 did not update reply: ${afterClick.reply}`);
      await cdp.eval(`document.getElementById('reset-mark').click()`);
      return 'drag updates §3; §1 preserves redactOn=false';
    });

    // T09: Target floor >= 36px & WCAG 2.1 AA contrast >= 4.5:1
    await test('T09', 'Target floor >= 36px & WCAG AA contrast >= 4.5:1 (Light/Dark)', async () => {
      const pages = ['/', '/privacy/', '/terms/', '/support/'];
      let minSeen = 999;
      for (const p of pages) {
        await cdp.setViewport(1280, 800, false, 'light');
        await cdp.navigate(`${baseUrl}${p}?lang=zh`);
        const small = await cdp.eval(`(() => {
          const bad = [];
          let min = 999;
          const els = document.querySelectorAll('header a, header button, main button, main .btn-press, main .edition-action, footer a');
          for (const el of els) {
            const st = getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden' || el.closest('[hidden]') || el.closest('details:not([open])')) continue;
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.height === 0) continue;
            if (r.width < min) min = r.width;
            if (r.height < min) min = r.height;
            if (r.width < 35.5 || r.height < 35.5) {
              bad.push({ text: (el.innerText || el.getAttribute('aria-label') || '').trim().slice(0, 24), w: Math.round(r.width), h: Math.round(r.height) });
            }
          }
          return { bad, min: Math.round(min) };
        })()`);
        if (small.min < minSeen) minSeen = small.min;
        assert(small.bad.length === 0, `${p}: targets below 36px: ${JSON.stringify(small.bad)}`);
      }
      // Mathematical WCAG 2.1 AA check for key Light & Darkroom token pairs
      const pairs = [
        ['Light ink/bg', '#161614', '#f4f1ea'],
        ['Light muted/bg', '#5c5850', '#f4f1ea'],
        ['Light vermilion/bg', '#c42f21', '#f4f1ea'],
        ['Light vermilion/plate', '#c42f21', '#faf8f3'],
        ['Light cobalt/bg', '#0a367e', '#f4f1ea'],
        ['Light ok/plate', '#1b6b45', '#faf8f3'],
        ['Dark ink/bg', '#f0ece3', '#111110'],
        ['Dark muted/bg', '#9e988d', '#111110'],
        ['Dark vermilion/bg', '#f25444', '#111110'],
        ['Dark vermilion/plate', '#f25444', '#181816'],
        ['Dark cobalt/bg', '#7aaeff', '#111110'],
        ['Dark ok/plate', '#63d19a', '#181816'],
      ];
      let minCr = 99;
      for (const [label, fg, bg] of pairs) {
        const cr = contrastRatio(fg, bg);
        if (cr < minCr) minCr = cr;
        assert(cr >= 4.5, `${label} contrast ${cr.toFixed(2)}:1 < 4.5:1`);
      }
      return `min target=${minSeen}px, min contrast=${minCr.toFixed(2)}:1`;
    });

    // T10: Bilingual parity (?lang=en) on all 4 pages + darkroom screenshot
    await test('T10', 'Bilingual parity (?lang=en zero stray CJK text/aria-label)', async () => {
      const pages = ['/', '/privacy/', '/terms/', '/support/'];
      for (const p of pages) {
        await cdp.navigate(`${baseUrl}${p}?lang=en`);
        const info = await cdp.eval(`(() => {
          const cjk = /[\u4e00-\u9fff]/;
          const leaks = [];
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode())) {
            const el = node.parentElement;
            if (!el || ['SCRIPT', 'STYLE', 'NOSCRIPT'].includes(el.tagName)) continue;
            if (el.closest('[data-language="zh"]') || el.closest('[hidden]') || el.closest('details:not([open])')) continue;
            const st = getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden') continue;
            const txt = node.nodeValue.trim();
            if (txt && cjk.test(txt)) leaks.push('TEXT:' + txt.slice(0, 30));
          }
          for (const el of document.querySelectorAll('[aria-label]')) {
            if (el.closest('[data-language="zh"]') || el.closest('[hidden]')) continue;
            const val = el.getAttribute('aria-label') || '';
            if (cjk.test(val)) leaks.push('ARIA:' + val.slice(0, 30));
          }
          const cs = document.querySelector('meta[name="color-scheme"]')?.getAttribute('content') || '';
          return { lang: document.documentElement.lang, cs, leaks };
        })()`);
        assert(info.lang === 'en', `${p}: lang=${info.lang}`);
        assert(info.cs.includes('dark'), `${p}: color-scheme missing dark`);
        assert(info.leaks.length === 0, `${p}: stray CJK in EN: ${JSON.stringify(info.leaks)}`);
      }
      // Capture EN light + ZH dark screenshots
      await cdp.setViewport(1280, 800, false, 'light');
      await cdp.navigate(`${baseUrl}/?lang=en`);
      await cdp.screenshot('v6-1280x800-en.png');
      await cdp.setViewport(1440, 900, false, 'dark');
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      await cdp.screenshot('v6-1440x900-dark.png');
      await cdp.setViewport(1280, 800, false, 'light');
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      return '4/4 pages clean EN + dark mode';
    });

    // T11: Half-UI simplicity, zero jargon/emoji, inert video, 0 HTTP>=400, 0 console errors
    await test('T11', 'Half-UI simplicity, zero jargon/emoji, inert video, 0 errors', async () => {
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      const m = await cdp.eval(`(() => {
        const btnCount = document.querySelectorAll('button').length;
        const vid = document.getElementById('hero-video');
        const vidOk = !!vid && vid.hidden && !vid.getAttribute('src');
        const clone = document.querySelector('main').cloneNode(true);
        clone.querySelectorAll('details, [hidden], script, style').forEach((n) => n.remove());
        const visibleText = (clone.textContent || '').replace(/\\s+/g, ' ').trim();
        const visibleNoSpace = (clone.textContent || '').replace(/\\s+/g, '');
        const jargon = [];
        for (const tok of ['MCP', 'JSONL', 'POSIX', 'O_APPEND', 'Display P3', 'OCR', 'Swift 6', 'AppKit', 'SHA-256', 'Node.js', 'Electron']) {
          if (new RegExp('\\\\b' + tok.replace(/[.*+?^\${}()|[\\]\\\\]/g, '\\\\$&') + '\\\\b', 'i').test(visibleText)) jargon.push(tok);
        }
        return { btnCount, vidOk, chars: visibleText.length, noSpace: visibleNoSpace.length, jargon };
      })()`);
      assert(m.btnCount <= 6, `Too many buttons: ${m.btnCount} > 6`);
      assert(m.vidOk, 'hero-video must remain hidden with no src attribute');
      assert(m.noSpace <= 1150, `Visible main chars (no-space) too high: ${m.noSpace} > 1150`);
      assert(m.jargon.length === 0, `Jargon leaked outside <details>: ${JSON.stringify(m.jargon)}`);

      // Zero emojis across all 4 pages
      const emojiRe = /[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]/u;
      for (const rel of ['index.html', 'privacy/index.html', 'terms/index.html', 'support/index.html']) {
        const txt = fs.readFileSync(path.join(DIST, rel), 'utf8');
        // Exclude legal/UI symbols if any (none expected)
        const match = txt.match(emojiRe);
        assert(!match, `Emoji found in ${rel}: ${match?.[0]}`);
      }
      const bannedMetaphors = ['器物', '文具', '校样', '红笔', '附录', 'instrument', 'loupe', 'proof sheet', 'proposal proof', 'red pen', 'appendix'];
      for (const lang of ['zh', 'en']) {
        await cdp.navigate(`${baseUrl}/?lang=${lang}`);
        const checkMeta = await cdp.eval(`(() => {
          const clone = document.body.cloneNode(true);
          clone.querySelectorAll('details, [hidden], script, style').forEach((n) => n.remove());
          const bodyText = (clone.textContent || '').replace(/\\s+/g, ' ').trim();
          const title = document.title || '';
          const desc = document.querySelector('meta[name="description"]')?.getAttribute('content') || '';
          return (bodyText + ' ' + title + ' ' + desc).toLowerCase();
        })()`);
        for (const tok of bannedMetaphors) {
          assert(!checkMeta.includes(tok.toLowerCase()), `Metaphor "${tok}" leaked in ${lang} copy/metadata`);
        }
      }
      await cdp.navigate(`${baseUrl}/?lang=zh`);
      assert(badResponses.length === 0, `HTTP >= 400 responses: ${JSON.stringify(badResponses)}`);
      assert(consoleErrors.length === 0, `Console errors: ${JSON.stringify(consoleErrors)}`);
      return `${m.btnCount} buttons, ${m.noSpace} visible chars (ZH), 0 jargon/metaphor/emoji/404`;
    });

    // T12: Release metadata & legal brand guard
    await test('T12', 'Release metadata v1.5.0 & independent brand disclaimer', async () => {
      const out = execFileSync('python3', ['Scripts/verify-release-metadata.py', '--tag', 'v1.5.0'], {
        cwd: ROOT,
        encoding: 'utf8',
      }).trim();
      const brand = await cdp.eval(`({
        title: document.title,
        h1: document.getElementById('hero-title')?.innerText || '',
        body: document.body.innerText,
      })`);
      assert(!/zoomit/i.test(brand.title), `ZoomIt in title: ${brand.title}`);
      assert(!/zoomit/i.test(brand.h1), `ZoomIt in h1: ${brand.h1}`);
      assert(brand.body.includes('商标') || /trademark/i.test(brand.body), 'Missing trademark disclaimer');
      return out;
    });
  } finally {
    await cdp?.close();
    chrome?.kill('SIGKILL');
    server?.kill('SIGKILL');
    if (tmpDir) fs.rmSync(tmpDir, { recursive: true, force: true });
  }

  const passed = results.filter((r) => r.pass).length;
  console.log(`\nSUMMARY: ${passed}/${results.length} PASSED`);
  if (passed !== results.length) process.exit(1);
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
