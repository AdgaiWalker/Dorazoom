/**
 * DoraZoom — Visual AI Inspector (Shadow-DOM Isolated Overlay)
 * Pure async/await, zero CSP violations, fail-closed privacy redaction.
 */
(() => {
  if (globalThis.__dorazoomInspectorController) {
    globalThis.__dorazoomInspectorController.toggle();
    return;
  }

  const HOST_ID = 'dorazoom-inspector-host';
  const STORAGE_LOCALE_KEY = 'dorazoom_locale';
  const STORAGE_REDACT_MODE_KEY = 'dorazoom_redact_mode';
  const ACCENT_COLOR = '#FF4D4F';
  const FAIL_CLOSED_FILL = '#0B0F19';

  const I18N = {
    en: {
      ellipse: 'Ellipse',
      pen: 'Pen',
      arrow: 'Arrow',
      callout: 'Step',
      redactSolid: 'Redact · Solid',
      redactPixel: 'Redact · Pixel',
      autoRedact: 'Auto-Redact',
      undo: 'Undo',
      clear: 'Clear',
      shareLink: 'Share Link',
      copyAi: 'Copy for AI',
      close: 'Esc',
      notePlaceholder: 'Optional note for AI (e.g. "Align button with header")…',
      toastNoSecrets: 'No secrets detected on visible page',
      toastRedacted: (n) => `Auto-redacted ${n} secret(s) (⌘Z to undo)`,
      toastCleared: 'Cleared annotations (⌘Z to undo)',
      toastCopiedBoth: 'Copied PNG + AI DOM context to clipboard',
      toastCopiedFallback: 'Copied AI DOM context & downloaded PNG',
      toastCaptureFailed: 'Capture failed — check tab permissions',
      toastSharing: 'Creating share link…',
      toastShared: 'Share link copied · Expires in 7 days',
      toastShareFailed: 'Could not create share link',
      langLabel: '中文'
    },
    zh: {
      ellipse: '手绘圈选',
      pen: '画笔',
      arrow: '箭头',
      callout: '步骤标注',
      redactSolid: '遮罩·纯黑',
      redactPixel: '遮罩·马赛克',
      autoRedact: '自动脱敏',
      undo: '撤销',
      clear: '清空',
      shareLink: '生成链接',
      copyAi: '复制给 AI',
      close: 'Esc',
      notePlaceholder: '可选：补充给 AI 的一句话说明（如“让按钮与标题对齐”）…',
      toastNoSecrets: '当前可见区域未检测到敏感密钥',
      toastRedacted: (n) => `已自动脱敏 ${n} 处敏感信息（⌘Z 一键撤销）`,
      toastCleared: '已清空标注（⌘Z 一键撤销）',
      toastCopiedBoth: '已复制标注截图与 AI DOM 上下文到剪贴板',
      toastCopiedFallback: '已复制 AI 上下文并下载标注 PNG',
      toastCaptureFailed: '截屏失败，请检查当前标签页权限',
      toastSharing: '正在生成分享链接…',
      toastShared: '已复制分享链接 · 7 天后自动销毁',
      toastShareFailed: '无法创建分享链接',
      langLabel: 'EN'
    }
  };

  /** @type {{ secretScanner: any, domInspector: any, cropPlanner: any, undoStackMod: any } | null} */
  let coreModules = null;

  async function loadCoreModules() {
    if (coreModules) return coreModules;
    const [secretScanner, domInspector, cropPlanner, undoStackMod] = await Promise.all([
      import(chrome.runtime.getURL('core/secret-scanner.mjs')),
      import(chrome.runtime.getURL('core/dom-inspector.mjs')),
      import(chrome.runtime.getURL('core/crop-planner.mjs')),
      import(chrome.runtime.getURL('core/undo-stack.mjs'))
    ]);
    coreModules = { secretScanner, domInspector, cropPlanner, undoStackMod };
    return coreModules;
  }

  async function fetchOverlayCss() {
    try {
      const resp = await fetch(chrome.runtime.getURL('content/overlay.css'));
      if (resp.ok) {
        return await resp.text();
      }
    } catch {
      // Fallback handled below
    }
    return '';
  }

  function detectDefaultLocale() {
    const lang = (navigator.language || 'en').toLowerCase();
    return lang.startsWith('zh') ? 'zh' : 'en';
  }

  function createElementDescriptor(el) {
    if (!el || el.nodeType !== Node.ELEMENT_NODE) return null;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return null;
    const cs = window.getComputedStyle(el);
    return {
      tag: el.tagName.toLowerCase(),
      id: el.id || '',
      classes: typeof el.className === 'string'
        ? el.className.split(/\s+/).filter(Boolean)
        : [],
      role: el.getAttribute('role') || '',
      ariaLabel: el.getAttribute('aria-label') || '',
      dataTestId: el.getAttribute('data-testid') || '',
      text: (el.innerText || el.textContent || '').trim().slice(0, 160),
      rect: {
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height
      },
      styles: {
        display: cs.display,
        position: cs.position,
        fontSize: cs.fontSize,
        fontWeight: cs.fontWeight,
        color: cs.color,
        backgroundColor: cs.backgroundColor,
        padding: cs.padding,
        margin: cs.margin,
        borderRadius: cs.borderRadius
      }
    };
  }

  function nextFrame() {
    return new Promise((resolve) => requestAnimationFrame(() => resolve()));
  }

  function drawHandDrawnEllipse(ctx, rect, strokeColor = ACCENT_COLOR, lineWidth = 3) {
    const cx = rect.x + rect.width / 2;
    const cy = rect.y + rect.height / 2;
    const rx = Math.max(4, rect.width / 2);
    const ry = Math.max(4, rect.height / 2);

    ctx.save();
    ctx.strokeStyle = strokeColor;
    ctx.lineWidth = lineWidth;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';

    const steps = 44;
    for (let pass = 0; pass < 2; pass += 1) {
      ctx.beginPath();
      const wobbleAmp = pass === 0 ? 1.8 : 1.2;
      const phase = pass * 1.7;
      for (let i = 0; i <= steps + 3; i += 1) {
        const t = (i / steps) * Math.PI * 2;
        const wobble = Math.sin(t * 3 + phase) * wobbleAmp;
        const px = cx + (rx + wobble) * Math.cos(t);
        const py = cy + (ry - wobble * 0.7) * Math.sin(t);
        if (i === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      }
      ctx.globalAlpha = pass === 0 ? 0.96 : 0.55;
      ctx.stroke();
    }
    ctx.restore();
  }

  function drawFreehand(ctx, points, strokeColor = ACCENT_COLOR, lineWidth = 3) {
    if (!points || points.length < 2) return;
    ctx.save();
    ctx.strokeStyle = strokeColor;
    ctx.lineWidth = lineWidth;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.beginPath();
    ctx.moveTo(points[0].x, points[0].y);
    for (let i = 1; i < points.length; i += 1) {
      ctx.lineTo(points[i].x, points[i].y);
    }
    ctx.stroke();
    ctx.restore();
  }

  function drawArrow(ctx, from, to, strokeColor = ACCENT_COLOR, lineWidth = 3) {
    const dx = to.x - from.x;
    const dy = to.y - from.y;
    const len = Math.hypot(dx, dy);
    if (len < 2) return;
    const angle = Math.atan2(dy, dx);
    const headLen = Math.min(20, Math.max(11, len * 0.25));

    ctx.save();
    ctx.strokeStyle = strokeColor;
    ctx.fillStyle = strokeColor;
    ctx.lineWidth = lineWidth;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';

    ctx.beginPath();
    ctx.moveTo(from.x, from.y);
    ctx.lineTo(to.x, to.y);
    ctx.stroke();

    ctx.beginPath();
    ctx.moveTo(to.x, to.y);
    ctx.lineTo(
      to.x - headLen * Math.cos(angle - Math.PI / 6),
      to.y - headLen * Math.sin(angle - Math.PI / 6)
    );
    ctx.lineTo(
      to.x - headLen * Math.cos(angle + Math.PI / 6),
      to.y - headLen * Math.sin(angle + Math.PI / 6)
    );
    ctx.closePath();
    ctx.fill();
    ctx.restore();
  }

  function drawCallout(ctx, ann, formatBadge) {
    const r = ann.radius || 14;
    ctx.save();
    ctx.shadowColor = 'rgba(0, 0, 0, 0.32)';
    ctx.shadowBlur = 8;
    ctx.shadowOffsetY = 2;

    ctx.fillStyle = ACCENT_COLOR;
    ctx.beginPath();
    ctx.arc(ann.x, ann.y, r, 0, Math.PI * 2);
    ctx.fill();

    ctx.shadowColor = 'transparent';
    ctx.lineWidth = 2;
    ctx.strokeStyle = '#FFFFFF';
    ctx.stroke();

    ctx.fillStyle = '#FFFFFF';
    ctx.font = `700 ${Math.round(r * 1.05)}px -apple-system, BlinkMacSystemFont, sans-serif`;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    const label = typeof ann.stepNumber === 'number' ? String(ann.stepNumber) : formatBadge(1);
    ctx.fillText(label, ann.x, ann.y + 0.5);
    ctx.restore();
  }

  /**
   * Fail-closed redaction renderer on the live overlay canvas.
   */
  function drawLiveRedaction(ctx, ann) {
    const r = ann.rect;
    if (!r || r.width <= 0 || r.height <= 0) return;
    ctx.save();
    ctx.fillStyle = FAIL_CLOSED_FILL;
    ctx.fillRect(r.x, r.y, r.width, r.height);
    if (ann.mode === 'pixelate') {
      const tile = 8;
      for (let y = r.y; y < r.y + r.height; y += tile) {
        for (let x = r.x; x < r.x + r.width; x += tile) {
          const checker = ((Math.floor((x - r.x) / tile) + Math.floor((y - r.y) / tile)) % 2) === 0;
          ctx.fillStyle = checker ? '#1E293B' : '#0F172A';
          ctx.fillRect(
            x,
            y,
            Math.min(tile, r.x + r.width - x),
            Math.min(tile, r.y + r.height - y)
          );
        }
      }
    }
    ctx.strokeStyle = 'rgba(245, 158, 11, 0.85)';
    ctx.lineWidth = 1.5;
    ctx.strokeRect(r.x, r.y, r.width, r.height);
    ctx.restore();
  }

  /**
   * Fail-closed redaction on the exported screenshot canvas.
   * If pixelate fails for ANY reason, deterministically degrades to opaque solid redaction.
   */
  function applyFailClosedRedactionToExport(ctx, sourceImage, rect, crop, dpr, mode) {
    const sx = Math.round((rect.x - crop.x) * dpr);
    const sy = Math.round((rect.y - crop.y) * dpr);
    const sw = Math.max(1, Math.round(rect.width * dpr));
    const sh = Math.max(1, Math.round(rect.height * dpr));

    if (mode === 'pixelate' && sourceImage) {
      try {
        const blockSize = Math.max(8, Math.round(10 * dpr));
        const smallW = Math.max(1, Math.floor(sw / blockSize));
        const smallH = Math.max(1, Math.floor(sh / blockSize));
        const temp = document.createElement('canvas');
        temp.width = smallW;
        temp.height = smallH;
        const tctx = temp.getContext('2d');
        if (!tctx) throw new Error('2D context unavailable');
        tctx.imageSmoothingEnabled = true;
        tctx.drawImage(
          sourceImage,
          Math.round(rect.x * dpr),
          Math.round(rect.y * dpr),
          sw,
          sh,
          0,
          0,
          smallW,
          smallH
        );
        ctx.save();
        ctx.imageSmoothingEnabled = false;
        ctx.drawImage(temp, 0, 0, smallW, smallH, sx, sy, sw, sh);
        ctx.restore();
        return;
      } catch {
        // Fail closed: fall through to solid opaque redaction below
      }
    }

    ctx.save();
    ctx.fillStyle = FAIL_CLOSED_FILL;
    ctx.fillRect(sx, sy, sw, sh);
    ctx.restore();
  }

  function loadImageFromDataUrl(dataUrl) {
    return new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error('Failed to decode screenshot image'));
      img.src = dataUrl;
    });
  }

  function canvasToPngBlob(canvas) {
    return new Promise((resolve, reject) => {
      canvas.toBlob((blob) => {
        if (blob) resolve(blob);
        else reject(new Error('Failed to encode PNG blob'));
      }, 'image/png');
    });
  }

  function triggerDownload(blob, filename) {
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  }

  class DoraZoomOverlay {
    constructor() {
      this.active = false;
      this.host = null;
      this.shadow = null;
      this.canvas = null;
      this.ctx = null;
      this.hoverBox = null;
      this.hoverTag = null;
      this.noteInput = null;
      this.toastEl = null;
      this.toastTimer = null;

      this.tool = 'ellipse'; // ellipse | pen | arrow | callout | redact
      this.redactMode = 'solid'; // solid | pixelate
      this.locale = detectDefaultLocale();
      this.undoStack = null;
      this.drawing = null;
      this.isExporting = false;

      this._onPointerDown = this._onPointerDown.bind(this);
      this._onPointerMove = this._onPointerMove.bind(this);
      this._onPointerUp = this._onPointerUp.bind(this);
      this._onKeyDown = this._onKeyDown.bind(this);
      this._onResize = this._onResize.bind(this);
    }

    async toggle() {
      if (this.active) {
        await this.close();
      } else {
        await this.open();
      }
    }

    async open() {
      if (this.active) return;
      const mods = await loadCoreModules();
      this.undoStack = mods.undoStackMod.createUndoStack([]);

      try {
        const stored = await chrome.storage.local.get([
          STORAGE_LOCALE_KEY,
          STORAGE_REDACT_MODE_KEY
        ]);
        if (stored[STORAGE_LOCALE_KEY] === 'en' || stored[STORAGE_LOCALE_KEY] === 'zh') {
          this.locale = stored[STORAGE_LOCALE_KEY];
        }
        if (stored[STORAGE_REDACT_MODE_KEY] === 'solid' || stored[STORAGE_REDACT_MODE_KEY] === 'pixelate') {
          this.redactMode = stored[STORAGE_REDACT_MODE_KEY];
        }
      } catch {
        // Storage unavailable; use defaults
      }

      const cssText = await fetchOverlayCss();
      this.host = document.createElement('div');
      this.host.id = HOST_ID;
      this.shadow = this.host.attachShadow({ mode: 'open' });

      const styleEl = document.createElement('style');
      styleEl.textContent = cssText;
      this.shadow.appendChild(styleEl);

      const root = document.createElement('div');
      root.className = 'dz-root';

      this.canvas = document.createElement('canvas');
      this.canvas.className = 'dz-canvas';
      root.appendChild(this.canvas);

      this.hoverBox = document.createElement('div');
      this.hoverBox.className = 'dz-hover-box';
      root.appendChild(this.hoverBox);

      this.hoverTag = document.createElement('div');
      this.hoverTag.className = 'dz-hover-tag';
      root.appendChild(this.hoverTag);

      this.toastEl = document.createElement('div');
      this.toastEl.className = 'dz-toast';
      root.appendChild(this.toastEl);

      this.hudEl = this._buildHud();
      root.appendChild(this.hudEl);

      this.shadow.appendChild(root);
      document.documentElement.appendChild(this.host);

      this.ctx = this.canvas.getContext('2d');
      this.active = true;
      this._resizeCanvas();
      this._render();

      this.canvas.addEventListener('pointerdown', this._onPointerDown);
      window.addEventListener('pointermove', this._onPointerMove, { passive: true });
      window.addEventListener('pointerup', this._onPointerUp);
      window.addEventListener('keydown', this._onKeyDown, true);
      window.addEventListener('resize', this._onResize);

      try {
        await chrome.runtime.sendMessage({ type: 'DORAZOOM_SET_BADGE', active: true });
      } catch {
        // Ignore badge update failure
      }
    }

    async close() {
      if (!this.active) return;
      this.active = false;
      this.drawing = null;

      if (this.undoStack) {
        this.undoStack.reset();
      }

      if (this.canvas) {
        this.canvas.removeEventListener('pointerdown', this._onPointerDown);
      }
      window.removeEventListener('pointermove', this._onPointerMove);
      window.removeEventListener('pointerup', this._onPointerUp);
      window.removeEventListener('keydown', this._onKeyDown, true);
      window.removeEventListener('resize', this._onResize);

      if (this.host) {
        this.host.remove();
        this.host = null;
      }

      try {
        await chrome.runtime.sendMessage({ type: 'DORAZOOM_SET_BADGE', active: false });
      } catch {
        // Ignore badge update failure
      }
    }

    _t() {
      return I18N[this.locale] || I18N.en;
    }

    _buildHud() {
      const hud = document.createElement('div');
      hud.className = 'dz-hud';
      hud.addEventListener('pointerdown', (e) => e.stopPropagation());

      const row1 = document.createElement('div');
      row1.className = 'dz-row';

      const brand = document.createElement('div');
      brand.className = 'dz-brand';
      const dot = document.createElement('span');
      dot.className = 'dz-brand-dot';
      const brandLabel = document.createElement('span');
      brandLabel.textContent = 'DoraZoom';
      brand.appendChild(dot);
      brand.appendChild(brandLabel);
      row1.appendChild(brand);

      const addDivider = (parent) => {
        const div = document.createElement('span');
        div.className = 'dz-divider';
        parent.appendChild(div);
      };

      const makeBtn = (id, keyHint, label, onClick, extraClass = '') => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = `dz-btn ${extraClass}`.trim();
        btn.dataset.dzBtn = id;
        if (keyHint) {
          const kbd = document.createElement('span');
          kbd.className = 'dz-kbd';
          kbd.textContent = keyHint;
          btn.appendChild(kbd);
        }
        const text = document.createElement('span');
        text.dataset.dzLabel = id;
        text.textContent = label;
        btn.appendChild(text);
        btn.addEventListener('click', onClick);
        return btn;
      };

      const t = this._t();
      row1.appendChild(makeBtn('ellipse', '1', t.ellipse, () => this._setTool('ellipse')));
      row1.appendChild(makeBtn('pen', '2', t.pen, () => this._setTool('pen')));
      row1.appendChild(makeBtn('arrow', '3', t.arrow, () => this._setTool('arrow')));
      row1.appendChild(makeBtn('callout', '4', t.callout, () => this._setTool('callout')));
      row1.appendChild(
        makeBtn(
          'redact',
          '5',
          this.redactMode === 'pixelate' ? t.redactPixel : t.redactSolid,
          () => this._selectOrToggleRedact(),
          'dz-redact-btn'
        )
      );

      addDivider(row1);

      row1.appendChild(makeBtn('autoRedact', 'D', t.autoRedact, () => {
        this._autoRedactSecrets();
      }));
      row1.appendChild(makeBtn('undo', '⌘Z', t.undo, () => this._undo()));
      row1.appendChild(makeBtn('clear', 'E', t.clear, () => this._clear()));

      addDivider(row1);

      row1.appendChild(makeBtn('lang', '', t.langLabel, () => {
        this._toggleLocale();
      }));
      row1.appendChild(makeBtn('close', 'Esc', '', () => {
        this.close();
      }));

      const row2 = document.createElement('div');
      row2.className = 'dz-note-row';

      this.noteInput = document.createElement('input');
      this.noteInput.type = 'text';
      this.noteInput.className = 'dz-note-input';
      this.noteInput.placeholder = t.notePlaceholder;
      this.noteInput.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' && !e.shiftKey) {
          e.preventDefault();
          this._exportForAi();
        } else if (e.key === 'Escape') {
          e.preventDefault();
          this.close();
        }
        e.stopPropagation();
      });
      row2.appendChild(this.noteInput);

      row2.appendChild(
        makeBtn('shareLink', 'S', t.shareLink, () => {
          this._shareLink();
        }, 'dz-share-btn')
      );

      row2.appendChild(
        makeBtn('copyAi', '↵', t.copyAi, () => {
          this._exportForAi();
        }, 'dz-primary')
      );

      hud.appendChild(row1);
      hud.appendChild(row2);
      this.hudEl = hud;
      this._syncHudState();
      return hud;
    }

    _syncHudState() {
      if (!this.hudEl) return;
      const t = this._t();
      const tools = ['ellipse', 'pen', 'arrow', 'callout', 'redact'];
      for (const toolId of tools) {
        const btn = this.hudEl.querySelector(`[data-dz-btn="${toolId}"]`);
        if (btn) {
          btn.classList.toggle('active', this.tool === toolId);
        }
      }

      const labels = {
        ellipse: t.ellipse,
        pen: t.pen,
        arrow: t.arrow,
        callout: t.callout,
        redact: this.redactMode === 'pixelate' ? t.redactPixel : t.redactSolid,
        autoRedact: t.autoRedact,
        undo: t.undo,
        clear: t.clear,
        shareLink: t.shareLink,
        copyAi: t.copyAi,
        lang: t.langLabel
      };

      for (const [id, text] of Object.entries(labels)) {
        const el = this.hudEl.querySelector(`[data-dz-label="${id}"]`);
        if (el) el.textContent = text;
      }

      if (this.noteInput) {
        this.noteInput.placeholder = t.notePlaceholder;
      }

      const undoBtn = this.hudEl.querySelector('[data-dz-btn="undo"]');
      if (undoBtn && this.undoStack) {
        undoBtn.disabled = !this.undoStack.canUndo();
      }
    }

    _setTool(tool) {
      this.tool = tool;
      this._syncHudState();
    }

    async _selectOrToggleRedact() {
      if (this.tool === 'redact') {
        this.redactMode = this.redactMode === 'solid' ? 'pixelate' : 'solid';
        try {
          await chrome.storage.local.set({ [STORAGE_REDACT_MODE_KEY]: this.redactMode });
        } catch {
          // Ignore storage error
        }
      } else {
        this.tool = 'redact';
      }
      this._syncHudState();
    }

    async _toggleLocale() {
      this.locale = this.locale === 'en' ? 'zh' : 'en';
      try {
        await chrome.storage.local.set({ [STORAGE_LOCALE_KEY]: this.locale });
      } catch {
        // Ignore storage error
      }
      this._syncHudState();
    }

    _showToast(message) {
      if (!this.toastEl) return;
      this.toastEl.textContent = message;
      this.toastEl.classList.add('visible');
      if (this.toastTimer) clearTimeout(this.toastTimer);
      this.toastTimer = setTimeout(() => {
        if (this.toastEl) this.toastEl.classList.remove('visible');
      }, 2400);
    }

    _resizeCanvas() {
      if (!this.canvas || !this.ctx) return;
      const dpr = window.devicePixelRatio || 1;
      this.canvas.width = Math.round(window.innerWidth * dpr);
      this.canvas.height = Math.round(window.innerHeight * dpr);
      this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }

    _onResize() {
      this._resizeCanvas();
      this._render();
    }

    _nextCalloutNumber() {
      const items = this.undoStack ? this.undoStack.getState() : [];
      let maxNum = 0;
      for (const item of items) {
        if (item.type === 'callout' && typeof item.stepNumber === 'number') {
          if (item.stepNumber > maxNum) maxNum = item.stepNumber;
        }
      }
      return maxNum + 1;
    }

    _sampleElementAtPoint(x, y) {
      if (!this.host) return null;
      this.host.style.display = 'none';
      const el = document.elementFromPoint(x, y);
      this.host.style.display = 'block';
      if (!el || el === document.documentElement || el === document.body) return null;
      return createElementDescriptor(el);
    }

    _onPointerDown(e) {
      if (e.button !== 0 || !this.active) return;
      const x = e.clientX;
      const y = e.clientY;

      if (this.tool === 'callout') {
        const stepNumber = this._nextCalloutNumber();
        const descriptor = this._sampleElementAtPoint(x, y);
        this.undoStack.push({
          type: 'callout',
          x,
          y,
          radius: 14,
          stepNumber,
          element: descriptor
        });
        this._syncHudState();
        this._render();
        return;
      }

      if (this.tool === 'pen') {
        this.drawing = {
          type: 'pen',
          points: [{ x, y }]
        };
      } else if (this.tool === 'arrow') {
        this.drawing = {
          type: 'arrow',
          from: { x, y },
          to: { x, y },
          points: [{ x, y }, { x, y }]
        };
      } else if (this.tool === 'ellipse') {
        this.drawing = {
          type: 'ellipse',
          startX: x,
          startY: y,
          rect: { x, y, width: 1, height: 1 }
        };
      } else if (this.tool === 'redact') {
        this.drawing = {
          type: 'redact',
          mode: this.redactMode,
          startX: x,
          startY: y,
          rect: { x, y, width: 1, height: 1 }
        };
      }

      this._render();
    }

    _onPointerMove(e) {
      if (!this.active) return;
      const x = e.clientX;
      const y = e.clientY;

      if (!this.drawing) {
        this._updateHoverInspector(x, y);
        return;
      }

      if (this.drawing.type === 'pen') {
        this.drawing.points.push({ x, y });
      } else if (this.drawing.type === 'arrow') {
        this.drawing.to = { x, y };
        this.drawing.points = [this.drawing.from, this.drawing.to];
      } else if (this.drawing.type === 'ellipse' || this.drawing.type === 'redact') {
        const left = Math.min(this.drawing.startX, x);
        const top = Math.min(this.drawing.startY, y);
        this.drawing.rect = {
          x: left,
          y: top,
          width: Math.abs(x - this.drawing.startX),
          height: Math.abs(y - this.drawing.startY)
        };
      }

      this._render();
    }

    _onPointerUp() {
      if (!this.drawing || !this.active) return;
      const item = this.drawing;
      this.drawing = null;

      let shouldCommit = true;
      if ((item.type === 'ellipse' || item.type === 'redact') && item.rect) {
        if (item.rect.width < 6 && item.rect.height < 6) {
          shouldCommit = false;
        }
      } else if (item.type === 'pen' && item.points.length < 2) {
        shouldCommit = false;
      } else if (item.type === 'arrow') {
        const dist = Math.hypot(item.to.x - item.from.x, item.to.y - item.from.y);
        if (dist < 6) shouldCommit = false;
      }

      if (shouldCommit) {
        if (item.type !== 'redact') {
          const rect = coreModules.domInspector.getAnnotationRect(item);
          if (rect) {
            item.element = this._sampleElementAtPoint(
              rect.x + rect.width / 2,
              rect.y + rect.height / 2
            );
          }
        }
        this.undoStack.push(item);
      }

      this._syncHudState();
      this._render();
    }

    _updateHoverInspector(x, y) {
      if (!this.hoverBox || !this.hoverTag || !coreModules) return;
      const descriptor = this._sampleElementAtPoint(x, y);
      if (!descriptor) {
        this.hoverBox.style.display = 'none';
        this.hoverTag.style.display = 'none';
        return;
      }

      const r = descriptor.rect;
      this.hoverBox.style.display = 'block';
      this.hoverBox.style.transform = `translate(${Math.round(r.x)}px, ${Math.round(r.y)}px)`;
      this.hoverBox.style.width = `${Math.round(r.width)}px`;
      this.hoverBox.style.height = `${Math.round(r.height)}px`;

      const selector = coreModules.domInspector.buildCssSelector(descriptor);
      this.hoverTag.textContent = `${selector} · ${Math.round(r.width)}×${Math.round(r.height)}`;
      this.hoverTag.style.display = 'block';
      const tagTop = Math.max(8, r.y - 24);
      const tagLeft = Math.max(8, Math.min(window.innerWidth - 220, r.x));
      this.hoverTag.style.left = `${Math.round(tagLeft)}px`;
      this.hoverTag.style.top = `${Math.round(tagTop)}px`;
    }

    _onKeyDown(e) {
      if (!this.active) return;

      // Let typing in the note input work naturally
      const activeEl = this.shadow?.activeElement;
      if (activeEl === this.noteInput) return;

      if (e.key === 'Escape') {
        e.preventDefault();
        this.close();
        return;
      }

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        if (e.shiftKey) {
          this._redo();
        } else {
          this._undo();
        }
        return;
      }

      if (e.metaKey || e.ctrlKey || e.altKey) return;

      const k = e.key.toLowerCase();
      if (k === '1') {
        e.preventDefault();
        this._setTool('ellipse');
      } else if (k === '2') {
        e.preventDefault();
        this._setTool('pen');
      } else if (k === '3') {
        e.preventDefault();
        this._setTool('arrow');
      } else if (k === '4') {
        e.preventDefault();
        this._setTool('callout');
      } else if (k === '5') {
        e.preventDefault();
        this._selectOrToggleRedact();
      } else if (k === 'd') {
        e.preventDefault();
        this._autoRedactSecrets();
      } else if (k === 'e') {
        e.preventDefault();
        this._clear();
      } else if (k === 's') {
        e.preventDefault();
        this._shareLink();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        this._exportForAi();
      }
    }

    _undo() {
      if (!this.undoStack) return;
      this.undoStack.undo();
      this._syncHudState();
      this._render();
    }

    _redo() {
      if (!this.undoStack) return;
      this.undoStack.redo();
      this._syncHudState();
      this._render();
    }

    _clear() {
      if (!this.undoStack) return;
      const { cleared } = this.undoStack.clear();
      if (cleared > 0) {
        this._showToast(this._t().toastCleared);
      }
      this._syncHudState();
      this._render();
    }

    /**
     * Scans visible DOM text nodes in non-blocking requestAnimationFrame batches
     * and applies all detected secret redactions in a SINGLE 1-step undoable batch.
     */
    async _autoRedactSecrets() {
      if (!coreModules || !this.undoStack) return;
      const { scanTextForSecrets } = coreModules.secretScanner;

      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
        acceptNode: (node) => {
          const parent = node.parentElement;
          if (!parent) return NodeFilter.FILTER_REJECT;
          if (parent.closest(`#${HOST_ID}`)) return NodeFilter.FILTER_REJECT;
          const tag = parent.tagName;
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') {
            return NodeFilter.FILTER_REJECT;
          }
          if (!node.nodeValue || node.nodeValue.trim().length < 6) {
            return NodeFilter.FILTER_REJECT;
          }
          return NodeFilter.FILTER_ACCEPT;
        }
      });

      const textNodes = [];
      let current;
      while ((current = walker.nextNode()) !== null) {
        textNodes.push(current);
      }

      const redactions = [];
      const BATCH_SIZE = 40;
      const vw = window.innerWidth;
      const vh = window.innerHeight;

      for (let i = 0; i < textNodes.length; i += BATCH_SIZE) {
        await nextFrame();
        const slice = textNodes.slice(i, i + BATCH_SIZE);
        for (const node of slice) {
          const text = node.nodeValue || '';
          const matches = scanTextForSecrets(text);
          if (matches.length === 0) continue;

          for (const m of matches) {
            try {
              const range = document.createRange();
              range.setStart(node, m.start);
              range.setEnd(node, m.end);
              const rects = range.getClientRects();
              for (const r of rects) {
                if (r.width <= 1 || r.height <= 1) continue;
                if (r.right < 0 || r.bottom < 0 || r.left > vw || r.top > vh) continue;
                redactions.push({
                  type: 'redact',
                  mode: this.redactMode,
                  secretKind: m.kind,
                  rect: {
                    x: Math.max(0, r.left - 3),
                    y: Math.max(0, r.top - 2),
                    width: r.width + 6,
                    height: r.height + 4
                  }
                });
              }
            } catch {
              // Skip detached or mutated text nodes
            }
          }
        }
      }

      if (redactions.length === 0) {
        this._showToast(this._t().toastNoSecrets);
        return;
      }

      const { added } = this.undoStack.applyBatchRedactions(redactions);
      this._syncHudState();
      this._render();
      this._showToast(this._t().toastRedacted(added));
    }

    _render() {
      if (!this.ctx || !this.canvas || !coreModules) return;
      const ctx = this.ctx;
      ctx.clearRect(0, 0, window.innerWidth, window.innerHeight);

      const items = this.undoStack ? this.undoStack.getState() : [];
      if (this.drawing) {
        items.push(this.drawing);
      }

      const formatBadge = coreModules.domInspector.formatCalloutBadge;

      // Render redactions first, then vector annotations on top
      for (const ann of items) {
        if (ann.type === 'redact') {
          drawLiveRedaction(ctx, ann);
        }
      }

      for (const ann of items) {
        if (ann.type === 'ellipse' && ann.rect) {
          drawHandDrawnEllipse(ctx, ann.rect);
        } else if (ann.type === 'pen') {
          drawFreehand(ctx, ann.points);
        } else if (ann.type === 'arrow' && ann.from && ann.to) {
          drawArrow(ctx, ann.from, ann.to);
        } else if (ann.type === 'callout') {
          drawCallout(ctx, ann, formatBadge);
        }
      }
    }

    async _captureCompositedExport() {
      const annotations = this.undoStack.getState();
      const viewport = { width: window.innerWidth, height: window.innerHeight };
      const dpr = window.devicePixelRatio || 1;
      const note = this.noteInput ? this.noteInput.value.trim() : '';

      // 1. Hide overlay to capture clean underlying pixels
      if (this.host) this.host.style.display = 'none';
      await nextFrame();
      await nextFrame();

      const captureResp = await chrome.runtime.sendMessage({
        type: 'CAPTURE_VISIBLE_TAB'
      });

      if (this.host) this.host.style.display = 'block';

      if (!captureResp || !captureResp.ok || !captureResp.dataUrl) {
        return null;
      }

      const img = await loadImageFromDataUrl(captureResp.dataUrl);
      const crop = coreModules.cropPlanner.planSmartCrop(annotations, viewport);

      // Scale factor from CSS viewport to captured bitmap pixels
      const scaleX = img.naturalWidth / Math.max(1, viewport.width);
      const scaleY = img.naturalHeight / Math.max(1, viewport.height);
      const effDpr = (scaleX + scaleY) / 2 || dpr;

      const outCanvas = document.createElement('canvas');
      outCanvas.width = Math.max(1, Math.round(crop.width * effDpr));
      outCanvas.height = Math.max(1, Math.round(crop.height * effDpr));
      const octx = outCanvas.getContext('2d');
      if (!octx) {
        return null;
      }

      // Draw cropped page pixels
      octx.drawImage(
        img,
        Math.round(crop.x * scaleX),
        Math.round(crop.y * scaleY),
        Math.round(crop.width * scaleX),
        Math.round(crop.height * scaleY),
        0,
        0,
        outCanvas.width,
        outCanvas.height
      );

      // Apply fail-closed privacy redactions BEFORE any vector overlay or export
      for (const ann of annotations) {
        if (ann.type === 'redact' && ann.rect) {
          applyFailClosedRedactionToExport(octx, img, ann.rect, crop, effDpr, ann.mode);
        }
      }

      // Render vector annotations in crop-relative coordinates
      octx.save();
      octx.scale(effDpr, effDpr);
      octx.translate(-crop.x, -crop.y);
      const formatBadge = coreModules.domInspector.formatCalloutBadge;
      for (const ann of annotations) {
        if (ann.type === 'ellipse' && ann.rect) {
          drawHandDrawnEllipse(octx, ann.rect);
        } else if (ann.type === 'pen') {
          drawFreehand(octx, ann.points);
        } else if (ann.type === 'arrow' && ann.from && ann.to) {
          drawArrow(octx, ann.from, ann.to);
        } else if (ann.type === 'callout') {
          drawCallout(octx, ann, formatBadge);
        }
      }
      octx.restore();

      const pngBlob = await canvasToPngBlob(outCanvas);
      const dataUrl = outCanvas.toDataURL('image/png');
      const imageBase64 = dataUrl.replace(/^data:image\/png;base64,/, '');
      const elements = annotations.map((a) => a.element).filter(Boolean);

      return { pngBlob, imageBase64, annotations, viewport, elements, note };
    }

    async _shareLink() {
      if (this.isExporting || !coreModules || !this.undoStack) return;
      this.isExporting = true;

      try {
        this._showToast(this._t().toastSharing);
        const captured = await this._captureCompositedExport();
        if (!captured) {
          this._showToast(this._t().toastCaptureFailed);
          return;
        }

        const resp = await chrome.runtime.sendMessage({
          type: 'DORAZOOM_UPLOAD_SHARE',
          imageBase64: captured.imageBase64,
          title: captured.note || document.title || '',
          lang: this.locale
        });

        if (!resp || !resp.ok || typeof resp.url !== 'string') {
          this._showToast(this._t().toastShareFailed);
          return;
        }

        try {
          await navigator.clipboard.writeText(resp.url);
        } catch {
          // Clipboard writeText unavailable in restricted contexts
        }
        this._showToast(this._t().toastShared);
      } catch (err) {
        console.error('[DoraZoom] Share link failed:', err);
        this._showToast(this._t().toastShareFailed);
      } finally {
        this.isExporting = false;
      }
    }

    async _exportForAi() {
      if (this.isExporting || !coreModules || !this.undoStack) return;
      this.isExporting = true;

      try {
        const captured = await this._captureCompositedExport();
        if (!captured) {
          this._showToast(this._t().toastCaptureFailed);
          return;
        }

        const { pngBlob, imageBase64, annotations, viewport, elements, note } = captured;
        const markdown = coreModules.domInspector.formatAiContextPrompt({
          url: window.location.href,
          title: document.title,
          viewport,
          annotations,
          elements,
          note
        });

        // Best-effort push to local dorazoom-mcp server (150ms timeout, silent no-op if absent).
        const callouts = annotations
          .filter((a) => a.type === 'callout')
          .map((a) => ({
            stepNumber: a.stepNumber,
            x: Math.round(a.x),
            y: Math.round(a.y),
            selector: a.element ? coreModules.domInspector.buildCssSelector(a.element) : ''
          }));
        try {
          chrome.runtime.sendMessage({
            type: 'DORAZOOM_MCP_HANDOFF',
            payload: {
              imageBase64,
              source: 'extension',
              note,
              url: window.location.href,
              title: document.title,
              viewport,
              elements,
              callouts,
              promptMarkdown: markdown
            }
          }).catch(() => {});
        } catch {
          // Ignore when background messaging is unavailable
        }

        let copiedImage = false;
        try {
          if (navigator.clipboard && typeof ClipboardItem !== 'undefined') {
            await navigator.clipboard.write([
              new ClipboardItem({
                'image/png': pngBlob,
                'text/plain': new Blob([markdown], { type: 'text/plain' })
              })
            ]);
            copiedImage = true;
          }
        } catch {
          // Fallback: try writing PNG only or text + download PNG
          try {
            if (navigator.clipboard && typeof ClipboardItem !== 'undefined') {
              await navigator.clipboard.write([
                new ClipboardItem({ 'image/png': pngBlob })
              ]);
              copiedImage = true;
            }
          } catch {
            copiedImage = false;
          }
        }

        if (copiedImage) {
          this._showToast(this._t().toastCopiedBoth);
        } else {
          try {
            await navigator.clipboard.writeText(markdown);
          } catch {
            // Clipboard writeText unavailable
          }
          const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
          triggerDownload(pngBlob, `dorazoom-inspector-${stamp}.png`);
          this._showToast(this._t().toastCopiedFallback);
        }
      } catch (err) {
        console.error('[DoraZoom] Export failed:', err);
        this._showToast(this._t().toastCaptureFailed);
      } finally {
        this.isExporting = false;
      }
    }
  }

  const controller = new DoraZoomOverlay();
  globalThis.__dorazoomInspectorController = controller;

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (message && message.type === 'DORAZOOM_TOGGLE') {
      (async () => {
        await controller.toggle();
        sendResponse({ ok: true, active: controller.active });
      })();
      return true;
    }
    return false;
  });

  controller.open();
})();
