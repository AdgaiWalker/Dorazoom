(() => {
  'use strict';
  const $ = (s) => document.querySelector(s);
  const $$ = (s) => [...document.querySelectorAll(s)];
  const { t, en } = window.DoraZoomI18n;

  /* ---------------- Toast helper ---------------- */
  let toastTimer;
  const toast = (message) => {
    const el = $('#toast');
    el.textContent = message;
    el.classList.add('visible');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove('visible'), 3000);
  };

  /* ---------------- Copy buttons (Invoker Commands + fallback) ---------------- */
  const copyTimers = new WeakMap();
  let lastCopyAnnouncement = '';

  function legacyCopy(text) {
    const prev = document.activeElement;
    const field = Object.assign(document.createElement('textarea'), { value: text });
    field.setAttribute('readonly', '');
    field.style.cssText = 'position:fixed;inset-block-start:0;opacity:0';
    document.body.append(field);
    field.select();
    try { return document.execCommand('copy'); }
    finally { field.remove(); prev?.focus?.({ preventScroll: true }); }
  }

  function reportCopy(button, ok) {
    const tip = button.nextElementSibling;
    clearTimeout(copyTimers.get(button));
    button.removeAttribute('data-copied');
    button.removeAttribute('data-failed');
    let msg = t(ok ? '已复制' : '复制失败');
    if (msg === lastCopyAnnouncement) msg += '\u00A0';
    lastCopyAnnouncement = msg;
    if (tip) tip.textContent = '';
    void button.offsetWidth;
    button.setAttribute(ok ? 'data-copied' : 'data-failed', '');
    if (tip) requestAnimationFrame(() => { tip.textContent = msg; });
    copyTimers.set(button, setTimeout(() => {
      button.removeAttribute('data-copied');
      button.removeAttribute('data-failed');
      if (tip) tip.textContent = '';
    }, 1800));
  }

  async function copyTarget(button, target) {
    const raw = target.matches('input, textarea') ? target.value : target.innerText;
    const text = raw.replace(/^\$\s*/, '').trim();
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      reportCopy(button, true);
    } catch {
      reportCopy(button, legacyCopy(text));
    }
  }

  if ('CommandEvent' in window) {
    document.addEventListener('command', (event) => {
      if (event.command === '--copy') copyTarget(event.source, event.target);
    }, true);
  } else {
    document.addEventListener('click', (event) => {
      if (event.defaultPrevented) return;
      const button = event.target.closest('button[command="--copy"]');
      if (!button) return;
      const target = document.getElementById(button.getAttribute('commandfor'));
      if (target) copyTarget(button, target);
    });
  }

  /* ---------------- Accessible tablists ---------------- */
  function wireTablist(listSelector) {
    const list = $(listSelector);
    if (!list) return;
    const tabs = [...list.querySelectorAll('[role="tab"]')];
    const panels = tabs.map((tab) => {
      const id = tab.id.replace(/^tab-/, '');
      return document.getElementById(`panel-${id}`) || document.getElementById(`scene-panel-${id}`);
    }).filter(Boolean);

    function activate(targetTab, focusTab = false) {
      tabs.forEach((tab, idx) => {
        const active = tab === targetTab;
        tab.setAttribute('aria-selected', String(active));
        tab.tabIndex = active ? 0 : -1;
        const panel = panels[idx];
        if (!panel) return;
        if (active) {
          panel.hidden = false;
          panel.tabIndex = 0;
        } else {
          panel.hidden = 'until-found';
          panel.removeAttribute('tabindex');
        }
      });
      if (focusTab) targetTab.focus();
      targetTab.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    }

    tabs.forEach((tab, index) => {
      tab.addEventListener('click', () => activate(tab));
      tab.addEventListener('keydown', (event) => {
        let next;
        if (event.key === 'ArrowRight') next = (index + 1) % tabs.length;
        else if (event.key === 'ArrowLeft') next = (index + tabs.length - 1) % tabs.length;
        else if (event.key === 'Home') next = 0;
        else if (event.key === 'End') next = tabs.length - 1;
        if (next !== undefined) { event.preventDefault(); activate(tabs[next], true); }
      });
    });

    panels.forEach((panel, idx) => {
      panel.addEventListener('beforematch', () => activate(tabs[idx]));
    });

    return { activate, tabs };
  }

  wireTablist('.tablist');
  const sceneController = wireTablist('.scene-tabs');

  /* ---------------- Interactive Canvas + Live personal-context/v1 Preview ---------------- */
  const canvas = $('#drawing-canvas');
  const display = canvas.getContext('2d');
  const sceneCanvas = document.createElement('canvas');
  sceneCanvas.width = 1440; sceneCanvas.height = 900;
  const ctx = sceneCanvas.getContext('2d');
  const W = 720, H = 450;
  let viewport = { x: 0, y: 0, width: W, height: H };
  const font = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Microsoft YaHei", sans-serif';
  let tool = 'ellipse', color = '#e03c31', drawing = null, draggingCallout = null, pointerId = null;
  let marks = [{ type: 'ellipse', color: '#e03c31', points: [{ x: 283, y: 299 }, { x: 458, y: 352 }] }];
  let revision = 0, exportRevision = -1, exportBlob = null, exportUrl = null;
  const promptInput = $('#prompt-text');

  function roundRect(x, y, w, h, radius, fill, stroke) {
    ctx.beginPath(); ctx.roundRect(x, y, w, h, radius);
    if (fill) { ctx.fillStyle = fill; ctx.fill(); }
    if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = 1; ctx.stroke(); }
  }
  function drawText(value, x, y, size, fill, weight = 400, align = 'left') {
    ctx.font = `${weight} ${size}px ${font}`;
    ctx.fillStyle = fill;
    ctx.textAlign = align;
    ctx.fillText(value, x, y);
  }
  function drawBase() {
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, W, H);
    ctx.fillStyle = '#f8f9fb'; ctx.fillRect(0, 0, W, 38);
    ctx.strokeStyle = '#eceef2'; ctx.lineWidth = 1;
    ctx.beginPath(); ctx.moveTo(0, 38); ctx.lineTo(W, 38); ctx.stroke();
    for (let i = 0; i < 3; i++) {
      ctx.beginPath(); ctx.fillStyle = '#d3d7df'; ctx.arc(17 + i * 12, 19, 3, 0, Math.PI * 2); ctx.fill();
    }
    roundRect(226, 8, 268, 22, 5, '#eef0f4');
    drawText('acme.design / pricing', 360, 23, 10, '#8d939e', 400, 'center');
    drawText('acme', 43, 77, 19, '#1c212b', 700);
    drawText(t('产品'), 504, 75, 10, '#8f96a3');
    drawText(t('价格'), 550, 75, 10, '#3e4653', 500);
    drawText(t('关于'), 596, 75, 10, '#8f96a3');
    drawText(t('好点子，值得一个好开始。'), 360, 130, 26, '#1c222d', 600, 'center');
    drawText(t('选一个计划，让你的下一个想法发生。'), 360, 158, 11, '#8c93a0', 400, 'center');
    const cards = [
      { x: 52, name: 'Starter', price: '0', subtitle: t('给刚刚萌芽的想法'), button: t('免费开始'), features: [t('1 个创作空间'), t('基础组件库')] },
      { x: 276, name: 'Pro', price: '29', subtitle: t('给想再向前一步的你'), button: t('开始试用'), features: [t('无限创作空间'), t('完整组件与导出')], pro: true },
      { x: 500, name: 'Team', price: '99', subtitle: t('给一起创造的团队'), button: t('联系团队'), features: [t('团队共享空间'), t('协作与成员管理')] },
    ];
    cards.forEach((c) => {
      roundRect(c.x, 194, 168, 199, 10, c.pro ? '#f6f7fb' : '#fff', c.pro ? '#cfd6e4' : '#e6e9ef');
      if (c.pro) {
        roundRect(c.x + 103, 204, 54, 19, 5, '#e6ecf6');
        drawText(t('人气之选'), c.x + 130, 217, 8, '#5f6f91', 500, 'center');
      }
      drawText(c.name, c.x + 16, 222, 12, '#4a5260', 600);
      drawText(c.subtitle, c.x + 16, 244, 9, '#8b929f');
      drawText('¥', c.x + 16, 282, 15, '#252c38', 500);
      drawText(c.price, c.x + 30, 282, 30, '#252c38', 600);
      drawText(t('/ 月'), c.x + (c.price.length === 1 ? 55 : 71), 281, 9, '#8b929f');
      roundRect(c.x + 16, 309, 136, 33, 6, c.pro ? '#1d2433' : '#f2f4f7', c.pro ? undefined : '#e5e8ee');
      drawText(c.button, c.x + 84, 330, 11, c.pro ? '#fff' : '#656e7c', 500, 'center');
      c.features.forEach((f, i) => {
        drawText('✓', c.x + 17, 363 + i * 16, 10, '#9aa2b0');
        drawText(f, c.x + 34, 363 + i * 16, 9, '#7d8594');
      });
    });
    drawText(t('网页示例 · 在这里标注你的修改想法'), 360, 427, 9, '#a7adb8', 400, 'center');
  }
  function drawMark(mark) {
    const first = mark.points[0], last = mark.points[mark.points.length - 1];
    ctx.strokeStyle = mark.color;
    ctx.fillStyle = mark.color;
    ctx.lineWidth = 2.7;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.beginPath();
    if (mark.type === 'ellipse') {
      ctx.ellipse((first.x + last.x) / 2, (first.y + last.y) / 2, Math.max(Math.abs(last.x - first.x) / 2, 1), Math.max(Math.abs(last.y - first.y) / 2, 1), -0.035, 0, Math.PI * 2);
      ctx.stroke();
    } else if (mark.type === 'arrow') {
      ctx.moveTo(first.x, first.y); ctx.lineTo(last.x, last.y); ctx.stroke();
      const angle = Math.atan2(last.y - first.y, last.x - first.x), head = 13;
      ctx.beginPath();
      ctx.moveTo(last.x - head * Math.cos(angle - 0.45), last.y - head * Math.sin(angle - 0.45));
      ctx.lineTo(last.x, last.y);
      ctx.lineTo(last.x - head * Math.cos(angle + 0.45), last.y - head * Math.sin(angle + 0.45));
      ctx.stroke();
    } else if (mark.type === 'callout') {
      const p = first, r = 13;
      ctx.save();
      ctx.shadowColor = 'rgba(16, 20, 32, 0.24)'; ctx.shadowBlur = 6; ctx.shadowOffsetY = 2;
      ctx.beginPath(); ctx.arc(p.x, p.y, r, 0, Math.PI * 2); ctx.fill();
      ctx.shadowColor = 'transparent';
      ctx.lineWidth = 2.2; ctx.strokeStyle = '#fff'; ctx.stroke();
      ctx.fillStyle = '#fff'; ctx.font = `700 13px ${font}`; ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      ctx.fillText(String(mark.number || 1), p.x, p.y + 0.5);
      ctx.restore();
    } else {
      ctx.moveTo(first.x, first.y);
      mark.points.slice(1).forEach((pt) => ctx.lineTo(pt.x, pt.y));
      ctx.stroke();
    }
  }

  /* Hit-test example webpage regions to synthesize realistic focus text */
  const regions = [
    { label: en ? 'Start trial' : '开始试用', box: [292, 309, 428, 342] },
    { label: en ? 'Get started' : '免费开始', box: [68, 309, 204, 342] },
    { label: en ? 'Contact us' : '联系团队', box: [516, 309, 652, 342] },
    { label: 'Pro · ¥29', box: [276, 194, 444, 309] },
    { label: 'Starter · ¥0', box: [52, 194, 220, 309] },
    { label: 'Team · ¥99', box: [500, 194, 668, 309] },
    { label: en ? 'Great ideas start here.' : '好点子，值得一个好开始。', box: [180, 95, 540, 145] },
  ];
  function rectOverlap(a, b) {
    return a[0] <= b[2] && a[2] >= b[0] && a[1] <= b[3] && a[3] >= b[1];
  }
  function markBox(mark) {
    if (mark.type === 'callout') {
      const p = mark.points[0];
      return [p.x - 18, p.y - 18, p.x + 18, p.y + 18];
    }
    if (mark.type === 'arrow') {
      const p = mark.points[mark.points.length - 1];
      return [p.x - 18, p.y - 18, p.x + 28, p.y + 28];
    }
    const xs = mark.points.map((p) => p.x), ys = mark.points.map((p) => p.y);
    return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
  }
  function updateLiveEvent() {
    const gestureKinds = [];
    const seen = new Set();
    const emphasized = [];
    const seenText = new Set();
    const callouts = [];

    for (const m of marks) {
      const kind = m.type === 'pen' ? 'freehand_loop' : m.type === 'callout' ? 'numbered_callout' : m.type;
      if (!seen.has(kind)) { seen.add(kind); gestureKinds.push(kind); }
      const box = markBox(m);
      const hit = regions.filter((r) => rectOverlap(box, r.box)).map((r) => r.label);
      if (m.type === 'callout') {
        callouts.push({ step: m.number || 1, target_text: hit[0] || '' });
      } else {
        for (const h of hit) if (!seenText.has(h)) { seenText.add(h); emphasized.push(h); }
      }
    }

    const note = promptInput.value.trim();
    const evt = {
      schema: 'personal-context/v1',
      modality: 'visual_focus',
      producer: 'playground.browser',
      scene: {
        app_id: 'com.acme.pricing-demo',
        app_name: 'Browser Playground',
        window_title: 'acme.design / pricing',
      },
      intent: marks.length ? 'annotate.copy' : 'annotate.idle',
      focus: {
        emphasized_text: emphasized,
        typed_notes: note ? [note] : [],
        callouts,
        gesture_kinds: gestureKinds,
      },
      redacted_count: 0,
    };
    $('#live-event-json').textContent = JSON.stringify(evt, null, 2);
  }

  function render() {
    ctx.setTransform(2, 0, 0, 2, 0, 0);
    drawBase();
    marks.forEach(drawMark);
    if (drawing) drawMark(drawing);
    display.clearRect(0, 0, canvas.width, canvas.height);
    display.drawImage(sceneCanvas, viewport.x * 2, viewport.y * 2, viewport.width * 2, viewport.height * 2, 0, 0, canvas.width, canvas.height);
    $('#annotation-count').textContent = en ? `${marks.length} mark${marks.length === 1 ? '' : 's'}` : `${marks.length} 处标注`;
    $('#undo').disabled = !marks.length;
    $('#clear').disabled = !marks.length;
    updateLiveEvent();
  }

  function invalidate() {
    revision++;
    if (exportBlob) $('#generate').textContent = t('更新标注截图');
    render();
  }
  function getPoint(event) {
    const box = canvas.getBoundingClientRect();
    return {
      x: viewport.x + Math.max(0, Math.min(viewport.width, (event.clientX - box.left) * viewport.width / box.width)),
      y: viewport.y + Math.max(0, Math.min(viewport.height, (event.clientY - box.top) * viewport.height / box.height)),
    };
  }

  new ResizeObserver(([entry]) => {
    const compact = entry.contentRect.width < 480;
    const next = compact ? { x: 260, y: 184, width: 200, height: 220 } : { x: 0, y: 0, width: W, height: H };
    if (next.width === viewport.width) return;
    drawing = null; draggingCallout = null;
    if (pointerId !== null && canvas.hasPointerCapture(pointerId)) canvas.releasePointerCapture(pointerId);
    pointerId = null; viewport = next;
    canvas.width = next.width * 2; canvas.height = next.height * 2;
    canvas.style.aspectRatio = `${next.width} / ${next.height}`;
    $('#canvas-view-note').hidden = !compact;
    $('.canvas-container').classList.toggle('compact', compact);
    render();
  }).observe($('.canvas-container'));

  function findCalloutAt(pt) {
    for (let i = marks.length - 1; i >= 0; i--) {
      if (marks[i].type === 'callout' && Math.hypot(marks[i].points[0].x - pt.x, marks[i].points[0].y - pt.y) <= 15) return marks[i];
    }
    return null;
  }
  canvas.addEventListener('pointerdown', (event) => {
    if (pointerId !== null || event.button !== 0 || !event.isPrimary) return;
    event.preventDefault();
    canvas.focus({ preventScroll: true });
    pointerId = event.pointerId;
    canvas.setPointerCapture(pointerId);
    const pt = getPoint(event);
    $('#canvas-hint').classList.add('used');
    if (tool === 'callout') {
      const hit = findCalloutAt(pt);
      if (hit) { draggingCallout = { mark: hit, origin: { ...hit.points[0] } }; render(); return; }
      drawing = { type: 'callout', color, number: marks.filter((m) => m.type === 'callout').length + 1, points: [pt] };
      render(); return;
    }
    drawing = { type: tool, color, points: [pt, pt] };
  });
  canvas.addEventListener('pointermove', (event) => {
    if (event.pointerId !== pointerId) return;
    if (draggingCallout) { draggingCallout.mark.points[0] = getPoint(event); render(); return; }
    if (!drawing) return;
    if (tool === 'callout') drawing.points[0] = getPoint(event);
    else if (tool === 'pen') drawing.points.push(getPoint(event));
    else drawing.points[1] = getPoint(event);
    render();
  });
  function finishDraw(event, cancel = false) {
    if (event.pointerId !== pointerId) return;
    if (draggingCallout) {
      if (cancel) draggingCallout.mark.points[0] = draggingCallout.origin;
      draggingCallout = null; pointerId = null; invalidate(); return;
    }
    if (!drawing) return;
    if (!cancel) {
      if (drawing.type === 'callout') marks.push(drawing);
      else {
        const a = drawing.points[0], b = drawing.points[drawing.points.length - 1];
        if (Math.hypot(b.x - a.x, b.y - a.y) > 3 || drawing.points.length > 3) marks.push(drawing);
      }
      if (marks.length > 150) marks.shift();
    }
    drawing = null; pointerId = null; invalidate();
  }
  canvas.addEventListener('pointerup', (e) => finishDraw(e));
  canvas.addEventListener('pointercancel', (e) => finishDraw(e, true));
  canvas.addEventListener('lostpointercapture', (e) => finishDraw(e, true));

  function setTool(next) {
    if (!['ellipse', 'pen', 'arrow', 'callout'].includes(next)) throw new Error(t('不支持的圈画工具'));
    tool = next;
    $$('[data-tool]').forEach((b) => {
      const sel = b.dataset.tool === next;
      b.classList.toggle('active', sel);
      b.setAttribute('aria-pressed', String(sel));
    });
    $('#canvas-instruction').textContent = {
      ellipse: t('拖动画一个圈'),
      pen: t('自由画出你的想法'),
      arrow: t('拖动指出方向'),
      callout: t('点击或拖动放置步骤编号'),
    }[next];
  }
  $$('[data-tool]').forEach((b) => b.addEventListener('click', () => setTool(b.dataset.tool)));
  $$('[data-color]').forEach((b) => b.addEventListener('click', () => {
    color = b.dataset.color;
    $$('[data-color]').forEach((x) => {
      const sel = x === b;
      x.classList.toggle('active', sel);
      x.setAttribute('aria-pressed', String(sel));
    });
  }));
  function addExample() {
    marks.push({ type: 'ellipse', color, points: [{ x: 283, y: 299 }, { x: 458, y: 352 }] });
    $('#canvas-hint').classList.add('used');
    invalidate();
  }
  $('#undo').addEventListener('click', () => { if (marks.length) { marks.pop(); invalidate(); } });
  $('#clear').addEventListener('click', () => { marks = []; drawing = null; draggingCallout = null; pointerId = null; invalidate(); });
  $('#add-example').addEventListener('click', addExample);
  promptInput.addEventListener('input', updateLiveEvent);

  canvas.addEventListener('keydown', (event) => {
    if (['1', '2', '3', '4'].includes(event.key)) { event.preventDefault(); setTool({ 1: 'ellipse', 2: 'pen', 3: 'arrow', 4: 'callout' }[event.key]); }
    if (event.key === 'Enter') { event.preventDefault(); addExample(); }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'z') { event.preventDefault(); if (marks.length) { marks.pop(); invalidate(); } }
  });

  async function makeExport() {
    if (exportRevision === revision && exportBlob) return exportBlob;
    render();
    const captured = revision;
    ctx.setTransform(2, 0, 0, 2, 0, 0);
    drawBase();
    marks.forEach(drawMark);
    const blob = await new Promise((resolve, reject) => sceneCanvas.toBlob((res) => res ? resolve(res) : reject(new Error(t('图片生成失败，请重试'))), 'image/png'));
    if (exportUrl) URL.revokeObjectURL(exportUrl);
    exportBlob = blob; exportUrl = URL.createObjectURL(blob); exportRevision = captured;
    $('#attachment-image').src = exportUrl;
    $('#attachment').hidden = false;
    $('#export-actions').hidden = false;
    $('#generate').textContent = t('更新标注截图');
    return blob;
  }
  function saveBlob(blob) {
    const url = URL.createObjectURL(blob);
    const a = Object.assign(document.createElement('a'), { href: url, download: t('DoraZoom-我的标注.png') });
    document.body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  }
  $('#generate').addEventListener('click', async () => { try { await makeExport(); toast(t('标注截图已生成，可以复制或保存了。')); } catch (err) { toast(err.message); } });
  $('#save-image').addEventListener('click', async () => { try { saveBlob(await makeExport()); toast(t('已开始保存标注图片。')); } catch (err) { toast(err.message); } });
  $('#copy-image').addEventListener('click', async () => {
    try {
      if (!navigator.clipboard?.write || !window.ClipboardItem) { saveBlob(await makeExport()); toast(t('当前浏览器不支持复制图片，已为你保存。')); return; }
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': makeExport() })]);
      toast(t('标注图片已复制，去 AI 对话中粘贴吧。'));
    } catch { toast(t('暂时无法复制图片，请点击「保存 PNG」。')); }
  });
  $('#copy-prompt').addEventListener('click', async () => {
    if (!promptInput.value.trim()) { toast(t('先写一句你的修改想法吧。')); promptInput.focus(); return; }
    try { await navigator.clipboard.writeText(promptInput.value); toast(t('补充文字已复制。')); }
    catch { promptInput.focus(); promptInput.select(); toast(t('请按 Command / Control + C 复制选中的文字。')); }
  });

  /* ---------------- Native Video Modal (<dialog closedby="any">) ---------------- */
  const dialog = $('#video-dialog'), video = $('#promo-video');
  function openVideo(start = 0) {
    if (!dialog.open) dialog.showModal();
    const playAt = () => { video.currentTime = start; video.play().catch(() => {}); };
    if (video.readyState >= 1) playAt();
    else { video.addEventListener('loadedmetadata', playAt, { once: true }); video.load(); }
  }
  $$('[data-video]').forEach((b) => b.addEventListener('click', () => openVideo(0)));
  $$('[data-video-start]').forEach((b) => b.addEventListener('click', () => openVideo(Number(b.dataset.videoStart || 0))));
  $('#close-video').addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => { video.pause(); dialog.returnValue = ''; });

  if (!('closedBy' in HTMLDialogElement.prototype)) {
    const outside = (e) => {
      const r = dialog.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    let pressedOutside = false;
    dialog.addEventListener('pointerdown', (e) => { pressedOutside = outside(e); });
    dialog.addEventListener('pointerup', (e) => { if (pressedOutside && outside(e)) dialog.close(); });
  }

  /* ---------------- WebMCP tool registration (optional progressive enhancement) ---------------- */
  if (document.modelContext?.registerTool) {
    const lifecycle = new AbortController();
    const tools = [
      {
        name: 'get_annotation_state',
        title: 'Get annotation state',
        description: 'Reads active playground tool, color, mark count, and PNG freshness.',
        inputSchema: { type: 'object', properties: {}, additionalProperties: false },
        annotations: { readOnlyHint: true, untrustedContentHint: false },
        execute() { return { tool, color, annotationCount: marks.length, screenshotReady: !!exportBlob, screenshotCurrent: exportRevision === revision }; },
      },
      {
        name: 'select_product_scene',
        title: 'Select product scene',
        description: 'Switches the use-case panel between ai, teach, and record.',
        inputSchema: { type: 'object', properties: { scene: { type: 'string', enum: ['ai', 'teach', 'record'] } }, required: ['scene'], additionalProperties: false },
        annotations: { readOnlyHint: false, untrustedContentHint: false },
        execute(input) {
          const tab = document.getElementById(`tab-${input.scene}`);
          if (!tab || !sceneController) throw new Error('Invalid scene');
          sceneController.activate(tab);
          return { scene: input.scene };
        },
      },
    ];
    for (const entry of tools) {
      try { Promise.resolve(document.modelContext.registerTool(entry, { signal: lifecycle.signal })).catch(() => {}); } catch {}
    }
    window.addEventListener('pagehide', () => lifecycle.abort(), { once: true });
  }

  render();
  document.fonts?.ready?.then(render);
})();
