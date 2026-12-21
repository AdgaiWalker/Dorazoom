(() => {
  'use strict';
  // Text-only bilingual switcher retaining DOM, interactive canvas, and protocol snippets.
  const translations = {
    'DoraZoom — 面向 AI 工作流的本地视觉上下文层': 'DoraZoom — Local Visual Context Layer for AI Workflows',
    '在 Mac 上圈画标注、本地自动脱敏、智能语境裁切，并通过 MCP 与开放的 personal-context/v1 协议将你的屏幕指代交给 AI Agent。': 'Annotate on macOS, auto-redact secrets locally, smart-crop with context, and feed screen intent to AI agents over MCP and personal-context/v1.',
    '本地优先的 macOS 视觉指代工具、Chrome/Edge 扩展、MCP 桥接与个人上下文协议。零后台监控，MIT 开源。': 'Local-first macOS visual annotation, Chrome/Edge extension, MCP bridge, and open personal context protocol. Zero background monitoring. MIT licensed.',
    '跳到交互体验': 'Skip to live inspector',
    'DoraZoom 首页': 'DoraZoom home',
    '主导航': 'Primary navigation',
    '实时体验': 'Playground',
    '工作流': 'Pipeline',
    'MCP 与协议': 'MCP & Protocol',
    '安装': 'Install',
    '安装 v1.4.1': 'Get v1.4.1',
    '变成 AI 能读懂的上下文。': ' into context AI understands.',
    '把屏幕上的': 'Turn screen ',
    '指代': 'marks',
    '，': '',
    '无需写半屏位置描述，也不必上传整张未脱敏桌面。圈画、本地脱敏、智能语境裁切，再通过 MCP 与开放的 ': 'Skip long location prompts and stop uploading raw desktops. Annotate, redact locally, smart-crop, and share intent over MCP and ',
    ' 时间线交给任意本地 AI Agent。': ' with any local AI agent.',
    '复制 Homebrew 安装命令': 'Copy Homebrew install command',
    '复制': 'Copy',
    '已复制': 'Copied',
    '复制失败': 'Copy failed',
    '下载 DMG 安装包': 'Download DMG',
    '观看 33 秒演示': 'Watch 33s demo',
    '阅读上下文协议': 'Read protocol',
    '在画布上圈一笔，右侧实时生成协议事件。': 'Mark the canvas. Watch the protocol event update live.',
    '浏览器内本地计算，不上传任何图片或文字。切工具、画圈、加步骤编号，体验从屏幕手势到结构化 JSON 的映射。': 'Everything runs in your browser with zero uploads. Switch tools, circle UI, or drop callouts to inspect the JSON mapping.',
    '示例网页：仅用于标注演示': 'Example webpage: for annotation demo only',
    '拖动画一个圈': 'Drag to draw a circle',
    '自由画出你的想法': 'Draw freely',
    '拖动指出方向': 'Drag to draw an arrow',
    '点击或拖动放置步骤编号': 'Click or drag a step badge',
    '已放大中间卡片 · 导出包含完整画面与所有标注': 'Center card enlarged · Exports include the full scene and all marks',
    '你的浏览器不支持画布，可观看产品演示。': 'Your browser does not support canvas. Watch the demo instead.',
    '试着圈出你想改的地方': 'Try circling the Pro button',
    '圈画工具': 'Drawing tools',
    '画圈': 'Circle',
    '自由画笔': 'Pen',
    '画箭头': 'Arrow',
    '步骤标注': 'Step badge',
    '画笔颜色': 'Color',
    '红色': 'Red',
    '蓝色': 'Blue',
    '金色': 'Gold',
    '标注历史': 'History',
    '撤销上一步': 'Undo',
    '清空标注': 'Clear',
    '圈': 'Circle',
    '笔': 'Pen',
    '箭头': 'Arrow',
    '步骤': 'Steps',
    '帮我圈一下': 'Add circle',
    '复制事件 JSON': 'Copy event JSON',
    '补充意图（同步写入 typed_notes）': 'Add note (synced to typed_notes)',
    '把圈出的按钮做大一点，其他保持不变。': 'Make the circled button bigger. Keep everything else the same.',
    '生成标注截图': 'Render PNG',
    '更新标注截图': 'Refresh PNG',
    '复制文字': 'Copy note',
    '生成的标注截图预览': 'Rendered annotated screenshot preview',
    '复制图片': 'Copy PNG',
    '保存 PNG': 'Save PNG',
    '此预览模拟真实输出结构；macOS 版额外执行 3× Vision OCR 与 6 类密钥脱敏。': 'Simulated event preview. The macOS app also runs 3x Vision OCR and 6-class secret redaction.',
    '一次手势，走完 4 步本地闭环。': 'One gesture. Four local steps.',
    '只在你主动按下快捷键或点菜单栏时触发，不做全天候后台录屏，也不依赖常驻大模型。': 'Runs only when you invoke a hotkey or menu-bar action. No background recording, no resident LLM.',
    '原比例随手圈画': 'Mark at native scale',
    '左键点菜单栏图标或按快捷键即画。10 种标注工具、8 色、原生中日韩文字、白板/黑板与可撤销清空。': 'Click the menu-bar icon or hit Control+2. Ten tools, eight colors, native CJK text, whiteboard/blackboard, and undoable clear.',
    '按应用记住惯用工具，连改 2 次自纠偏': 'Remembers per-app tool; self-corrects after 2 overrides',
    'Fail-Closed 本地脱敏': 'Fail-closed local redaction',
    '全本地 Vision OCR 识别 API Key、JWT、私钥、凭据赋值、邮箱与手机号，多层降级绝不输出未打码原图。': 'Local Vision OCR masks API keys, JWTs, private keys, credential assignments, emails, and phones with deterministic fallback.',
    'GPU → CI → CPU → 实色，保留 Display P3': 'GPU -> CI -> CPU -> opaque fill, keeping Display P3',
    '智能裁切与交接': 'Smart crop & handoff',
    '按标注保留横行代码与 UI 语境，写入剪贴板与本地交接目录；也可按 ': 'Keeps horizontal code/UI context, copies to clipboard and local handoff; or press ',
    ' 生成 7 天销毁分享链。': ' for a 7-day expiring link.',
    '~/.dorazoom/handoff/ · 20 项环形缓冲': '~/.dorazoom/handoff/ · 20-item ring buffer',
    '跨模态时间线对齐': 'Cross-modal alignment',
    '原子追加脱敏事件，自动聚合成工作 Episode 与 Scene Flow，并支持与语音工具做 ±15 秒跨模态对齐。': 'Appends redacted events atomically, clusters working episodes and scene flows, and pairs speech within ±15s.',
    '为 Agent 而生，但不绑定任何厂商。': 'Built for agents. Owned by you.',
    '一份开放的本地 NDJSON 文件和 5 个 MCP 工具，让 Cursor、Claude Code、Codex、Antigravity 与 DeepSeek Harness 共享同一条脱敏时间线。': 'One open local NDJSON log and 5 MCP tools shared across Cursor, Claude Code, Codex, Antigravity, and DeepSeek Harness.',
    '开发者协议与接入方式': 'Developer protocol and integration tabs',
    'MCP 工具 (5)': 'MCP Tools (5)',
    '跨模态 HTTP 接入': 'HTTP Ingest',
    '浏览器扩展 (MV3)': 'Browser Ext (MV3)',
    '一行命令接入主流 AI 客户端': 'One command for local AI clients',
    '默认只读访问本地交接目录与时间线，每次调用 ': 'Read-only access to handoff captures and timeline. Every ',
    ' 都会写入 ': ' read is logged to ',
    '（权限 0600）。': ' (mode 0600).',
    '返回最新标注图（PNG）及结构化 DOM / CSS 上下文': 'Returns the latest annotated PNG plus structured DOM/CSS context',
    '按时间窗、应用、模态与关键词检索 Episode 聚类及 ±15s 对齐事件': 'Queries episodes, scene flow, and ±15s cross-modal alignments',
    '管理最近 20 条本地交接截图，按需清理': 'Browse, fetch, or clear the last 20 local handoff captures',
    '复制 MCP 配置命令': 'Copy MCP setup commands',
    '无锁原子 NDJSON 存储契约': 'Lock-free atomic NDJSON storage',
    '无需 SQLite、守护进程或云端同步。任意本地语言都可以用一次 ': 'No SQLite, daemon, or cloud sync. Any local tool can append via a single ',
    ' 系统调用写入同一份时间线。': ' syscall.',
    '目录 0700 · 文件 0600': 'Dir 0700 · File 0600',
    '单行 ≤ 3800 UTF-8 字节（低于 PIPE_BUF 4096B），多进程并发零撕裂': 'Lines <= 3800 UTF-8 bytes (< PIPE_BUF 4096B) for tear-free appends',
    '密码管理器黑名单': 'Password-manager blacklist',
    '写前拦截 1Password、Bitwarden、钥匙串、Apple Passwords 等敏感应用': 'Drops 1Password, Bitwarden, Keychain, Apple Passwords before writing',
    'audit.jsonl 读取留痕': 'audit.jsonl read trail',
    '记录每次 Agent 查询的时间与参数，隐私完全可审计': 'Logs timestamp and query parameters for every agent read',
    '复制事件 Schema 示例': 'Copy event schema example',
    '接入语音、CLI 或自研 Agent': 'Connect voice, CLI, or custom agents',
    '本地 MCP 桥接运行时监听 ': 'When running, the local bridge listens on ',
    '，自动完成 Origin 校验、黑名单过滤与 6 类密钥脱敏。': ' with Origin guards, blacklist filtering, and 6-class secret redaction.',
    '禁止网页 Origin': 'Web origins rejected',
    '拒绝普通网页跨域写入（HTTP 403），仅允许本地与扩展来源': 'Rejects browser web origins with HTTP 403',
    '±15s 跨模态时间对齐': '±15s cross-modal alignment',
    '将你说的语音片段与同一时刻圈画的画面重点自动配对': 'Pairs spoken notes with visual marks captured in the same moment',
    '复制 HTTP 接入示例': 'Copy HTTP ingest curl example',
    'Chrome / Edge 视觉检视扩展': 'Chrome / Edge visual inspector',
    '与桌面端共用同一套隐私脱敏与本地 MCP 交接协议，在浏览器内直接采集元素定位、计算后的 CSS 摘要与标注截图。': 'Shares the same redaction and local MCP pipeline to capture element selectors, computed CSS summaries, and marked screenshots.',
    'Manifest V3 · 零 <all_urls>': 'Manifest V3 · Zero <all_urls>',
    '仅在用户主动点击时通过 activeTab / scripting 注入': 'Injects only on click via activeTab / scripting',
    '自动回流时间线': 'Auto-mirrors to timeline',
    '经 POST /handoff 脱敏镜像写入本地 events.jsonl': 'Mirrors redacted captures via POST /handoff into events.jsonl',
    '下载 ZIP': 'Download ZIP',
    '开放协议规范：': 'Open spec: ',
    '桌面端 · 扩展 · 语音 · 任意本地 Agent 共用': 'Shared by desktop, extension, voice, and any local agent',
    'XCTest 静默门禁全绿': 'Silent XCTest suite passing',
    '暗色 13pt 中英混排与 30 题消融': 'Dark 13pt CJK & 30-item ablation',
    '架构不变量（86 Swift 文件）': 'Architecture invariants (86 Swift files)',
    '扩展 / 分享服务 / MCP 断言': 'Extension / Share Worker / MCP checks',
    '同一套底层能力，接住三种高频表达。': 'One engine for three daily workflows.',
    '写给 AI、讲给团队、录给异步协作的同事，全程不切编辑器窗口。': 'Prompt AI, explain live, or record async walkthroughs without leaving your window.',
    '使用场景': 'Use cases',
    '01 与 AI 协作': '01 AI workflows',
    '02 实时讲解': '02 Live demos',
    '03 异步录屏': '03 Async video',
    '不必把界面位置翻译成长提示词。': 'Stop translating coordinates into paragraphs.',
    '圈出组件、按 ': 'Circle a component, press ',
    ' 自动脱敏、按 ': ' to redact, and ',
    ' 裁切交接给剪贴板或 MCP Agent，连同周围 UI 语境一起传递。': ' to smart-crop and hand off to your clipboard or MCP agent.',
    '支持 3× 局部细节 OCR 指代提取': '3x local detail OCR for small labels',
    '横行代码、表格与开关对应关系完整保留': 'Preserves horizontal code, table, and toggle alignment',
    '兼容 Cursor / Claude Code / Codex / DeepSeek Harness': 'Works with Cursor, Claude Code, Codex, and DeepSeek Harness',
    '观看此段演示': 'Watch this scene',
    '讲到哪里，视线就跟到哪里。': 'Keep every eye on the exact step.',
    '静态与实时缩放、圈画高亮、原生中文输入法文字标注与白板/黑板，适合代码走查与复杂流程讲解。': 'Static and live zoom, marks, native CJK text, and whiteboard/blackboard for walkthroughs and code reviews.',
    '左键菜单栏图标即可进画布': 'Left-click the menu-bar icon to start drawing',
    '步骤编号徽章与 C1 二次贝塞尔平滑笔迹': 'Step badges and smooth C1 quadratic Bezier strokes',
    '清空画布支持单步 ⌘Z 完整撤销': 'Single-step Cmd+Z undo even after clearing the canvas',
    '录一段重点，或发一个 7 天销毁短链。': 'Record the moment, or send a 7-day link.',
    '全屏、区域与单窗口录制（单窗口模式不混入桌面标注层），支持崩溃容错分片、裁剪导出与 MOV/MP4/GIF。': 'Full-screen, region, or isolated window recording with crash-safe segments, trimming, and MOV/MP4/GIF export.',
    '麦克风、摄像头画中画与按键/点击叠加': 'Mic, webcam PiP, and keystroke/click overlays',
    '按 ⌘⇧L 生成 7 天自动销毁的网页分享链接': 'Press Cmd+Shift+L for an expiring 7-day share link',
    '支持随时凭删除令牌撤销分享': 'Revoke shares anytime with your delete token',
    '核心快捷键': 'Core shortcuts',
    '静态缩放': 'Zoom',
    '圈画': 'Draw',
    '脱敏': 'Redact',
    '智能裁切': 'Smart crop',
    '7天分享': '7d share',
    '录屏': 'Record',
    '录窗口': 'Window rec',
    '截图': 'Snip',
    '长截图': 'Scroll cap',
    '装在本地，数据归你。': 'Local install. Your data.',
    '适用于 macOS 14 及以上版本。Apple Silicon 与 Intel 共用同一个经 Apple 公证的 Universal 安装包。': 'For macOS 14 or later. One Apple-notarized Universal download for Apple silicon and Intel.',
    '下载 DMG': 'Download DMG',
    'Chrome / Edge 扩展': 'Chrome / Edge Ext',
    'v1.4.1 版本说明': 'v1.4.1 Release Notes',
    'SHA-256 校验': 'SHA-256 Checksums',
    '安装帮助': 'Install Help (中文)',
    'GitHub 源码 (MIT)': 'GitHub Source (MIT)',
    '从 v1.4.0 及更早版本升级：': 'Upgrading from v1.4.0 or earlier: ',
    '请先通过上方 DMG/ZIP 或 ': 'install once via DMG/ZIP above or ',
    ' 覆盖安装一次，升至 v1.4.1 后应用内自动更新验签即恢复正常。': ' — in-app auto-update verification works again starting in v1.4.1.',
    '能力边界与常见问题': 'Honest boundaries and FAQ',
    'DoraZoom 会一直在后台录屏或监控我的电脑吗？': 'Does DoraZoom record or monitor my screen in the background?',
    '不会。零全天候后台监控、零常驻本地大模型。仅在你主动截图、圈画提交或外部本地程序调用 ': 'No. Zero background surveillance and no resident LLM. Events are written only when you explicitly capture/annotate or a local tool posts to ',
    ' 时，才向 ': ' into ',
    ' 追加一条脱敏事件。': '.',
    '自动脱敏能保证 100% 识别所有隐私吗？': 'Does auto-redaction catch 100% of sensitive data?',
    '不能。本地 Vision OCR 与正则目前覆盖 6 类常见敏感格式（API Key、JWT、私钥、凭据赋值、邮箱、手机号），并强制屏蔽常见密码管理器窗口；对任意自定义私密文本，仍建议配合手动模糊或实色遮挡。': 'No. Local Vision OCR + regex cover 6 common classes (API keys, JWTs, private keys, credential assignments, emails, phones) and block password managers. Always add manual blur/redact for custom sensitive text.',
    '网页分享链接和本地 MCP 有什么区别？': 'How do share links differ from local MCP?',
    '本地 MCP（': 'Local MCP (',
    '）全程走本机文件与 ': ') stays strictly on disk and ',
    '，绝不出网；仅当你主动按 ': '. Images are uploaded to a 7-day expiring share page (currently ',
    ' 时，才将处理后的图片上传至 7 天自动销毁的分享页（当前短链域为 ': ') only when you press ',
    '），可凭删除令牌撤销。': ', and can be revoked anytime with the delete token.',
    'Mac App Store 版和官网独立版有何区别？': 'What differs in the Mac App Store build?',
    '独立版支持完整能力（含个人上下文时间线、DemoType 与内置自动更新）；受 App Sandbox 限制，Mac App Store 版不包含个人上下文卡片与自动更新。当前公开发行下载以 GitHub Releases 与 Homebrew Cask 为准。': 'The direct build includes Personal Context timeline, DemoType, and auto-updater. The sandboxed Mac App Store build excludes those features. Current public downloads live on GitHub Releases and Homebrew Cask.',
    '隐私政策': 'Privacy (中文)',
    '使用条款': 'Terms (中文)',
    '技术支持': 'Support (中文)',
    'MIT 开源': 'MIT Source',
    '回到顶部': 'Back to top',
    'DoraZoom · 33 秒产品流程演示': 'DoraZoom · 33s product walkthrough',
    '关闭视频': 'Close video',
    '你的浏览器不支持播放视频，请': 'Video playback is unavailable. Please ',
    '下载视频': 'download the video',
    '观看。': ' to watch.',
    '流程示意 · AI 结果由你连接的外部 AI 工具生成': 'Illustrative walkthrough (Chinese) · AI results come from your own AI tool',
    '产品': 'Product',
    '价格': 'Pricing',
    '关于': 'About',
    '好点子，值得一个好开始。': 'Great ideas start here.',
    '选一个计划，让你的下一个想法发生。': 'Choose a plan for your next idea.',
    '给刚刚萌芽的想法': 'For a fresh idea',
    '免费开始': 'Get started',
    '1 个创作空间': '1 workspace',
    '基础组件库': 'Basic components',
    '给想再向前一步的你': 'For your next step',
    '开始试用': 'Start trial',
    '无限创作空间': 'Unlimited spaces',
    '完整组件与导出': 'Components & exports',
    '给一起创造的团队': 'For creative teams',
    '联系团队': 'Contact us',
    '团队共享空间': 'Shared workspaces',
    '协作与成员管理': 'Team management',
    '人气之选': 'Popular',
    '/ 月': '/ mo',
    '网页示例 · 在这里标注你的修改想法': 'Example page · Mark your ideas here',
    '标注截图已生成，可以复制或保存了。': 'PNG ready. Copy or save it.',
    '已开始保存标注图片。': 'Downloading PNG.',
    '当前浏览器不支持复制图片，已为你保存。': 'Image clipboard unavailable. Downloaded instead.',
    '标注图片已复制，去 AI 对话中粘贴吧。': 'PNG copied. Paste into your AI chat.',
    '暂时无法复制图片，请点击「保存 PNG」。': 'Could not copy PNG. Click Save PNG.',
    '先写一句你的修改想法吧。': 'Write a short note first.',
    '补充文字已复制。': 'Note copied.',
    '请按 Command / Control + C 复制选中的文字。': 'Press Cmd/Ctrl+C to copy the selected text.',
    '图片生成失败，请重试': 'Could not render image. Try again.',
    'DoraZoom-我的标注.png': 'DoraZoom-annotations.png',
    '不支持的圈画工具': 'Unsupported tool',
  };

  let saved;
  try { saved = localStorage.getItem('dorazoom-language'); } catch {}
  const requested = new URL(location.href).searchParams.get('lang');
  const language = [requested, saved].find((v) => v === 'en' || v === 'zh')
    || ((navigator.languages?.[0] || navigator.language || 'en').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  const en = language === 'en';
  const trimmedMap = new Map(
    Object.entries(translations).map(([k, v]) => [k.trim(), v])
  );
  const t = (value) => {
    if (!en) return value;
    const key = String(value).trim();
    return trimmedMap.has(key) ? trimmedMap.get(key) : value;
  };
  window.DoraZoomI18n = { en, t };
  document.documentElement.lang = en ? 'en' : 'zh-CN';
  if (requested === 'en' || requested === 'zh') {
    try { localStorage.setItem('dorazoom-language', requested); } catch {}
  }

  document.querySelectorAll('[data-language]').forEach((link) => {
    if (link.dataset.language === language) link.setAttribute('aria-current', 'true');
    else link.removeAttribute('aria-current');
    const target = new URL(location.href);
    target.searchParams.set('lang', link.dataset.language);
    link.href = target.href;
    link.addEventListener('click', () => {
      const next = new URL(link.href);
      next.hash = location.hash;
      link.href = next.href;
      try { localStorage.setItem('dorazoom-language', link.dataset.language); } catch {}
    });
  });

  if (!en) return;
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (node.parentElement?.closest('script,style,code,[data-language]')) continue;
    const raw = node.nodeValue;
    const trimmed = raw.trim();
    if (trimmed && trimmedMap.has(trimmed)) {
      const replacement = trimmedMap.get(trimmed);
      node.nodeValue = raw.replace(trimmed, replacement);
    }
  }
  document.title = t(document.title);
  document.querySelectorAll('[aria-label],[title],[alt],meta[content]').forEach((el) => {
    for (const attr of ['aria-label', 'title', 'alt', 'content']) {
      const v = el.getAttribute(attr);
      if (v && trimmedMap.has(v.trim())) el.setAttribute(attr, trimmedMap.get(v.trim()));
    }
  });
})();
