(() => {
  'use strict';

  const I18N = {
    home: {
      zh: {
        title: 'DoraZoom — 你只管截，AI 自己顺着看',
        desc: '发给 AI 免贴图，发给人一条链，攒久了还能帮你复盘。',
        nav_aria: '站点导航',
        nav_support: '支持',
        h1: '你只管截，AI 自己顺着看。',
        pain: '发给 AI 免贴图，发给人一条链，攒久了还能帮你复盘。',
        cta_mac: '下载 Mac 版',
        mobile_gh: '在 GitHub 收藏',
        hero_meta_prefix: 'macOS 14+ · 打开即接通',
        hero_meta_suffix: '等 9 款本机 AI · 免费开源',
        showcase_aria: '截完之后的三条去路',
        tablist_aria: '截图流转时间轴',
        tab_1s_time: '1 秒',
        tab_1s_label: '发给人',
        tab_5m_time: '5 分钟',
        tab_5m_label: '给 AI',
        tab_1m_time: '1 个月',
        tab_1m_label: '复盘自己',
        p1s_img_alt: 'DoraZoom 真实红箭头标注截图',
        p1s_cap: '真实圈画截图 · 本机自动脱敏 6 类密钥与手机号',
        p1s_step: '截完顺手一按，短链直接进剪贴板',
        p1s_link_aria: '示例分享短链',
        p1s_open: '点开即看',
        p1s_foot: '不发原图文件 · 默认 7 天后自动销毁 · 随时凭令牌撤回',
        p5m_prompt: '帮我识别最近的 5 张截图，顺着指出哪里要改',
        p5m_hint: '零贴图 · 读 ~/.dorazoom/handoff/',
        p5m_strip_aria: '最近自动串联的真实截图序列',
        p5m_shot1_alt: 'DoraZoom 红框标出顶栏图标',
        p5m_shot1: '01 · 红框标出顶栏入口',
        p5m_shot2_alt: 'DoraZoom 红箭头指向插件运行次数',
        p5m_shot2: '02 · 箭头指向插件计数',
        p5m_shot3_alt: 'DoraZoom 红框标出函数最小值区间',
        p5m_shot3: '03 · 框出函数最小值区',
        p5m_more: '按时间接续 · 最多留 20 幕',
        p5m_ans_head: 'AI 顺着读完最近 5 幕（已自动脱敏）',
        p5m_ans_1: '<strong>01–02</strong> 已定位红框顶栏图标与 <code>$vibe-flow</code> 计数列，可直接统一间距与对齐。',
        p5m_ans_2: '<strong>03</strong> 红框区间 <code>[-1, 1]</code> 内 <code>f(x) = |x-1| + |x+1|</code> 恒取最小值 <code>2</code>，直接选 <code>C</code>。',
        p1m_prompt: '帮我看看近一个月我都干了什么',
        p1m_hint: '读 ~/.personal-context/events.jsonl',
        p1m_r1_topic: '界面方案与落地页交互打磨',
        p1m_r1_meta: '24 次圈画 · Safari / Figma / Xcode',
        p1m_r2_topic: '定位构建报错与接口回归问题',
        p1m_r2_meta: '19 次截屏 · Terminal / Cursor',
        p1m_r3_topic: '整理发版文档与线上复盘记录',
        p1m_r3_meta: '14 次归档 · Notes / Claude Code',
        p1m_foot: '仅主动截屏或圈画才本机落盘（0600 权限）· 屏蔽 8 类密码管理器 · 零云端上传 · 随时清空',
        foot_copy: 'DoraZoom · 未然界域科技工作室',
        foot_privacy: '隐私政策',
        foot_terms: '使用条款',
        foot_support: '技术支持'
      },
      en: {
        title: 'DoraZoom — Just capture. Your AI follows along.',
        desc: 'No pasting to AI. One link to share. Weeks of context on demand.',
        nav_aria: 'Site navigation',
        nav_support: 'Support',
        h1: 'Just capture. Your AI follows along.',
        pain: 'No pasting to AI. One link to share. Weeks of context on demand.',
        cta_mac: 'Download for Mac',
        mobile_gh: 'Star on GitHub',
        hero_meta_prefix: 'macOS 14+ · Auto-connects',
        hero_meta_suffix: '& 9 local AI tools · Free & Open Source',
        showcase_aria: 'Three ways every capture keeps working',
        tablist_aria: 'Capture flow timeline',
        tab_1s_time: '1 sec',
        tab_1s_label: 'Share',
        tab_5m_time: '5 min',
        tab_5m_label: 'Ask AI',
        tab_1m_time: '1 month',
        tab_1m_label: 'Review',
        p1s_img_alt: 'Real DoraZoom screenshot with a red arrow callout',
        p1s_cap: 'Real marked capture · 6 secret classes redacted on-device',
        p1s_step: 'One press copies a short link to your clipboard',
        p1s_link_aria: 'Example share link',
        p1s_open: 'Opens anywhere',
        p1s_foot: 'No raw PNG attachments · Auto-expires in 7 days · Revoke anytime',
        p5m_prompt: 'Read my last 5 screenshots and point out what to fix',
        p5m_hint: 'Zero paste · reads ~/.dorazoom/handoff/',
        p5m_strip_aria: 'Recent sequence of real DoraZoom captures',
        p5m_shot1_alt: 'DoraZoom red box highlighting a top navbar icon',
        p5m_shot1: '01 · Boxed nav icon',
        p5m_shot2_alt: 'DoraZoom red arrow pointing to plugin run count',
        p5m_shot2: '02 · Pointed to run count',
        p5m_shot3_alt: 'DoraZoom red box around function minimum segment',
        p5m_shot3: '03 · Boxed curve minimum',
        p5m_more: 'In sequence · up to 20 kept',
        p5m_ans_head: 'AI read the last 5 captures in order (auto-redacted)',
        p5m_ans_1: '<strong>01–02</strong> Located the boxed navbar icon and <code>$vibe-flow</code> count column to align spacing together.',
        p5m_ans_2: '<strong>03</strong> Inside the boxed interval <code>[-1, 1]</code>, <code>f(x) = |x-1| + |x+1|</code> stays at minimum <code>2</code> — pick <code>C</code>.',
        p1m_prompt: 'Summarize what I worked on over the past month',
        p1m_hint: 'reads ~/.personal-context/events.jsonl',
        p1m_r1_topic: 'Product UI & landing page interaction polish',
        p1m_r1_meta: '24 markups · Safari / Figma / Xcode',
        p1m_r2_topic: 'Build failures & API regression debugging',
        p1m_r2_meta: '19 captures · Terminal / Cursor',
        p1m_r3_topic: 'Release notes & post-launch review',
        p1m_r3_meta: '14 captures · Notes / Claude Code',
        p1m_foot: 'Saved on explicit capture only (0600 local file) · 8 password managers blocked · Zero cloud upload · Clear anytime',
        foot_copy: 'DoraZoom · Weiran Field Studio',
        foot_privacy: 'Privacy',
        foot_terms: 'Terms',
        foot_support: 'Support'
      }
    },
    privacy: {
      zh: {
        title: 'DoraZoom 隐私政策',
        desc: 'DoraZoom 本地屏幕时间线、自动隐私脱敏、可选分享短链与系统权限说明。',
        nav_aria: '页面导航',
        nav_home: '首页', nav_privacy: '隐私', nav_terms: '条款', nav_support: '支持',
        meta: '更新日期：2026-12-26 · v1.0.0',
        h1: '隐私政策',
        lead: 'DoraZoom 是一款本地优先的 macOS 视觉上下文与标注工具。无需账号，无广告、无跨应用跟踪、无云端推理或第三方分析 SDK。',
        s1_t: '默认全本机处理',
        s1_p: '截图、圈画标注、本机文字识别（Vision OCR）、敏感信息涂黑与屏幕录制均在你的 Mac 本机完成。未经你主动触发分享，不会向服务器上传任何画面或文字。',
        s2_t: '本地时间线、AI Skill 与读取留痕（独立直装版）',
        s2_p1: '官网/GitHub 独立直装版默认开启本地交互时间线与 AI Skill 自动注册（零后台静默监控、零 MCP 服务、零常驻 HTTP 监听端口）。仅在你主动触发 <code>Control+6</code> 区域截图、<code>Control+2</code> 圈画或外部本地工具按开放协议以 POSIX <code>O_APPEND</code> 追加事件时，才向 <code>~/.personal-context/events.jsonl</code>（目录 <code>0700</code>、文件 <code>0600</code>）写入记录，并将自动涂黑敏感区域后的 PNG 存入 <code>~/.dorazoom/handoff/</code>（最多保留 20 张）。',
        s2_p2: '写前与读前均执行 6 类常见敏感信息脱敏（API Key、JWT、私钥、凭据赋值、邮箱、手机号）并屏蔽 8 类常见密码管理器（Display P3 Fail-Closed 兜底）。每次本地 CLI 读取（<code>dorazoom skill</code> / <code>latest</code> / <code>timeline</code>）均记入 <code>audit.jsonl</code>。你可随时在「设置 -> 高级」关闭记录、清空本地数据或卸载托管 <code>SKILL.md</code> 与 <code>~/.local/bin/dorazoom</code> 软链。Mac App Store 沙盒版在编译期不含该模块。',
        s3_t: '可选的 7 天自动销毁分享链接',
        s3_p: '仅当你主动按下 <code>Command+Shift+L</code> 生成分享链时，处理后的单张图片才会上传至 <code>s.dorazoom.iwalk.pro</code> 并生成默认 7 天后自动销毁的短链。服务端仅保存删除令牌的 SHA-256 哈希值，你可随时凭令牌撤销删除。',
        s4_t: '系统权限',
        p1: '<strong>屏幕录制</strong>：用于屏幕圈画、截图、缩放与录屏。',
        p2: '<strong>辅助功能 / 输入监控（可选）</strong>：用于全局快捷键监听与按键提示。',
        p3: '<strong>麦克风 / 摄像头（可选）</strong>：仅在主动开启配音或画中画录制时请求。',
        s5_t: '联系我们',
        s5_p: '如有隐私相关问题，请致信 <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a>。',
        foot_copy: 'DoraZoom · 未然界域科技工作室',
        foot_home: '返回首页'
      },
      en: {
        title: 'DoraZoom Privacy Policy',
        desc: 'Local visual timeline, on-device secret redaction, optional share links, and macOS permissions for DoraZoom.',
        nav_aria: 'Page navigation',
        nav_home: 'Home', nav_privacy: 'Privacy', nav_terms: 'Terms', nav_support: 'Support',
        meta: 'Updated: 2026-12-26 · v1.0.0',
        h1: 'Privacy Policy',
        lead: 'DoraZoom is a local-first macOS visual context and annotation tool. No account required, no ads, no cross-app tracking, no cloud inference, and no third-party analytics SDKs.',
        s1_t: 'On-device processing by default',
        s1_p: 'Screenshots, drawings, on-device Vision OCR, secret blackout/blur, and recordings run locally on your Mac. Nothing is uploaded unless you explicitly create a share link.',
        s2_t: 'Local timeline, AI Skill & audit log (Direct Download build)',
        s2_p1: 'The direct download build enables the local interaction timeline and AI Skill auto-registration by default (zero background surveillance, zero MCP server, zero listening HTTP ports). Events are appended to <code>~/.personal-context/events.jsonl</code> (dir <code>0700</code>, file <code>0600</code>) and redacted PNGs are stored in <code>~/.dorazoom/handoff/</code> (capped at 20 files) only when you explicitly trigger <code>Control+6</code> snip, <code>Control+2</code> markup, or append via the open POSIX <code>O_APPEND</code> protocol.',
        s2_p2: 'Six common secret classes (API keys, JWTs, private keys, credential assignments, emails, and phone numbers) are redacted before write and read, and 8 password-manager families are blocked (Fail-Closed in Display P3). Every local CLI read (<code>dorazoom skill</code> / <code>latest</code> / <code>timeline</code>) logs to <code>audit.jsonl</code>. You can disable recording, clear local history, or remove managed <code>SKILL.md</code> files and the <code>~/.local/bin/dorazoom</code> symlink anytime in Settings -> Advanced. The Mac App Store sandboxed build excludes these features at compile time.',
        s3_t: 'Optional 7-day auto-expiring share links',
        s3_p: 'Only when you explicitly press <code>Command+Shift+L</code> is the processed image uploaded to <code>s.dorazoom.iwalk.pro</code> to create a link that expires after 7 days by default. Only a SHA-256 hash of the deletion token is stored server-side.',
        s4_t: 'System permissions',
        p1: '<strong>Screen Recording</strong>: used for markup, screenshots, zoom, and recording.',
        p2: '<strong>Accessibility / Input Monitoring (optional)</strong>: used for global shortcuts and keystroke overlays.',
        p3: '<strong>Microphone / Camera (optional)</strong>: requested only when voiceover or camera PiP recording is enabled.',
        s5_t: 'Contact',
        s5_p: 'For privacy inquiries, email <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a>.',
        foot_copy: 'DoraZoom · Weiran Field Studio',
        foot_home: 'Back to home'
      }
    },
    terms: {
      zh: {
        title: 'DoraZoom 使用条款',
        desc: 'DoraZoom 与未然界域科技工作室的使用条款与开源许可说明。',
        nav_aria: '页面导航',
        nav_home: '首页', nav_privacy: '隐私', nav_terms: '条款', nav_support: '支持',
        meta: '更新日期：2026-12-26 · v1.0.0',
        h1: '使用条款',
        lead: '下载或使用 DoraZoom 即表示你同意本条款。DoraZoom 由未然界域科技工作室维护，支持 macOS 14 及以上版本。',
        s1_t: '许可范围与商标说明',
        s1_p: 'GitHub 开源源码与独立发行包遵循仓库内的 MIT 许可证；上游 MIT 组件保留原始版权声明。若未来通过 Mac App Store 获取副本，购买与下载规则同时适用 Apple 标准条款。页面提及的第三方产品名称及商标归各自所有者所有，DoraZoom 与其无官方关联。',
        s2_t: '内容责任与自动脱敏边界',
        s2_p: '你对捕获、标注、分享以及交给本地或外部 AI 工具的内容负责。本机自动脱敏仅覆盖 6 类常见敏感格式并屏蔽 8 类常见密码管理器，无法保证识别所有任意私密信息；对外发送前请自行复核。',
        s3_t: '可用性与免责声明',
        s3_p: 'DoraZoom 按“现状”提供。在适用法律允许的最大范围内，未然界域科技工作室不对因使用或无法使用本软件产生的间接、附带或后果性损失承担责任。',
        s4_t: '联系我们',
        s4_p: '条款相关问题请联系 <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a>。',
        foot_copy: 'DoraZoom · 未然界域科技工作室',
        foot_home: '返回首页'
      },
      en: {
        title: 'DoraZoom Terms of Use',
        desc: 'Terms of Use and MIT license scope for DoraZoom by Weiran Field Studio.',
        nav_aria: 'Page navigation',
        nav_home: 'Home', nav_privacy: 'Privacy', nav_terms: 'Terms', nav_support: 'Support',
        meta: 'Updated: 2026-12-26 · v1.0.0',
        h1: 'Terms of Use',
        lead: 'By downloading or using DoraZoom, you agree to these terms. DoraZoom is maintained by Weiran Field Studio for macOS 14 and later.',
        s1_t: 'License & trademarks',
        s1_p: 'GitHub source code and direct releases are licensed under the MIT License in the repository, retaining upstream MIT copyright notices. Any future copies obtained via the Mac App Store are also governed by Apple standard terms. Third-party product names and trademarks belong to their respective owners, with no official affiliation implied.',
        s2_t: 'Your content & redaction boundary',
        s2_p: 'You are responsible for content you capture, annotate, share, or pass to AI tools. Automatic on-device redaction covers 6 common sensitive formats and blocks 8 password-manager families, and cannot guarantee detection of every arbitrary secret; please review before sharing externally.',
        s3_t: 'Availability & disclaimer',
        s3_p: 'DoraZoom is provided "as is." To the maximum extent permitted by applicable law, Weiran Field Studio is not liable for indirect, incidental, or consequential damages arising from use or inability to use the software.',
        s4_t: 'Contact',
        s4_p: 'For terms inquiries, contact <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a>.',
        foot_copy: 'DoraZoom · Weiran Field Studio',
        foot_home: 'Back to home'
      }
    },
    support: {
      zh: {
        title: 'DoraZoom 技术支持',
        desc: 'DoraZoom 安装升级、本机 AI Skill 核验与问题反馈渠道。',
        nav_aria: '页面导航',
        nav_home: '首页', nav_privacy: '隐私', nav_terms: '条款', nav_support: '支持',
        meta: '更新日期：2026-12-26 · v1.0.0',
        h1: '技术支持',
        lead: '请发邮件至 <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a> 或在 <a href="https://github.com/AdgaiWalker/Dorazoom/issues">GitHub Issues</a> 提交反馈（附 macOS 版本、DoraZoom 版本与复现步骤，请勿附带密码、密钥明文或未脱敏截图）。安全漏洞请通过 <a href="https://github.com/AdgaiWalker/Dorazoom/security">GitHub Security Advisories</a> 私密上报。',
        s1_t: '安装与版本升级',
        l0: '<strong>首次使用：</strong>安装后点击屏幕右上角菜单栏 DoraZoom 图标，即可直接区域截屏、屏幕圈画或修改顺手的快捷键。',
        l1: 'Homebrew 安装或升级：<code>brew install --cask AdgaiWalker/tap/dorazoom</code>',
        l2: '或从 <a href="https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0">GitHub Releases (v1.0.0)</a> 下载 DMG / ZIP 拖入「应用程序」，并核对 <a href="https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.0.0/SHA256SUMS.txt">SHA-256 校验值</a>。',
        l3: '<strong>版本更新：</strong>直装版内置应用内自动更新（菜单栏「检查更新…」），亦可随时通过 <code>brew upgrade --cask AdgaiWalker/tap/dorazoom</code> 升级。',
        s2_t: '核验本机 AI Skill 与时间线状态',
        s2_p1: '打开 <strong>DoraZoom.app</strong> 一次即可静默向已安装的 9 款 AI 工具注册本地 Skill 与 <code>~/.local/bin/dorazoom</code> 软链。可在终端自检：',
        s2_p2: '开放时间线写入协议详见 <a href="https://github.com/AdgaiWalker/Dorazoom/blob/main/docs/PERSONAL_CONTEXT_PROTOCOL.md">PERSONAL_CONTEXT_PROTOCOL.md</a>。',
        s3_t: '核验与答疑',
        q1: '<strong>如何确认 Claude Code / Cursor 已经接通 DoraZoom？</strong><br>运行 <code>dorazoom doctor</code> 或 <code>dorazoom skills status</code>，看到对应工具状态为 <code>created</code> / <code>up_to_date</code> 即表示已就绪。',
        q2: '<strong>截图、OCR 与时间线会上传云端吗？</strong><br>不会，默认全部在本机处理（零遥测、零监听端口）；仅主动按 <code>Command+Shift+L</code> 时才会生成 7 天自动销毁的分享短链。',
        foot_copy: 'DoraZoom · 未然界域科技工作室',
        foot_home: '返回首页'
      },
      en: {
        title: 'DoraZoom Support',
        desc: 'Installation, upgrade notes, local AI Skill verification, and support channels for DoraZoom.',
        nav_aria: 'Page navigation',
        nav_home: 'Home', nav_privacy: 'Privacy', nav_terms: 'Terms', nav_support: 'Support',
        meta: 'Updated: 2026-12-26 · v1.0.0',
        h1: 'Support',
        lead: 'Email <a href="mailto:praxiswalker@outlook.com">praxiswalker@outlook.com</a> or open an issue on <a href="https://github.com/AdgaiWalker/Dorazoom/issues">GitHub Issues</a> with your macOS version, DoraZoom version, and steps to reproduce (never include raw passwords, API keys, or unredacted screenshots). Report security vulnerabilities privately via <a href="https://github.com/AdgaiWalker/Dorazoom/security">GitHub Security Advisories</a>.',
        s1_t: 'Install & upgrade',
        l0: '<strong>First launch:</strong> Click the DoraZoom icon in the top-right macOS menu bar to snip a region, draw on screen, or customize shortcuts.',
        l1: 'Install or upgrade via Homebrew: <code>brew install --cask AdgaiWalker/tap/dorazoom</code>',
        l2: 'Or download DMG / ZIP from <a href="https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0">GitHub Releases (v1.0.0)</a>, drag into Applications, and verify <a href="https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.0.0/SHA256SUMS.txt">SHA-256 checksums</a>.',
        l3: '<strong>Updates:</strong> Direct builds include in-app automatic updates (Check for Updates in the menu bar), or upgrade anytime via <code>brew upgrade --cask AdgaiWalker/tap/dorazoom</code>.',
        s2_t: 'Verify local AI Skill & timeline status',
        s2_p1: 'Launch <strong>DoraZoom.app</strong> once to silently link local Skills and <code>~/.local/bin/dorazoom</code> across 9 detected AI tools. Run a quick self-check in Terminal:',
        s2_p2: 'Open timeline protocol specification: <a href="https://github.com/AdgaiWalker/Dorazoom/blob/main/docs/PERSONAL_CONTEXT_PROTOCOL.md">PERSONAL_CONTEXT_PROTOCOL.md</a>.',
        s3_t: 'Verification & Q&A',
        q1: '<strong>How do I confirm Claude Code or Cursor is connected?</strong><br>Run <code>dorazoom doctor</code> or <code>dorazoom skills status</code> and verify your tool shows <code>created</code> or <code>up_to_date</code>.',
        q2: '<strong>Are screenshots, OCR, or the timeline uploaded?</strong><br>No. Everything runs on-device by default with zero telemetry or open ports. Only pressing <code>Command+Shift+L</code> creates a 7-day auto-expiring share link.',
        foot_copy: 'DoraZoom · Weiran Field Studio',
        foot_home: 'Back to home'
      }
    }
  };

  const pageKey = document.documentElement.dataset.page || 'home';
  let currentLang = 'zh';

  function detectInitialLang() {
    const param = new URL(window.location.href).searchParams.get('lang');
    if (param === 'zh' || param === 'en') return param;
    try {
      const saved = window.localStorage.getItem('dorazoom-language');
      if (saved === 'zh' || saved === 'en') return saved;
    } catch (_) {}
    const nav = (navigator.languages && navigator.languages[0]) || navigator.language || 'zh';
    return String(nav).toLowerCase().startsWith('zh') ? 'zh' : 'en';
  }

  function applyLang(lang, persist) {
    currentLang = lang === 'en' ? 'en' : 'zh';
    document.documentElement.lang = currentLang === 'en' ? 'en' : 'zh-CN';
    if (persist) {
      try {
        window.localStorage.setItem('dorazoom-language', currentLang);
      } catch (_) {}
    }

    const dict = (I18N[pageKey] && I18N[pageKey][currentLang]) || {};
    if (dict.title) document.title = dict.title;
    const metaDesc = document.querySelector('meta[name="description"]');
    if (metaDesc && dict.desc) metaDesc.setAttribute('content', dict.desc);

    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const k = el.getAttribute('data-i18n');
      if (k && Object.prototype.hasOwnProperty.call(dict, k)) {
        el.textContent = dict[k];
      }
    });

    document.querySelectorAll('[data-i18n-html]').forEach((el) => {
      const k = el.getAttribute('data-i18n-html');
      if (k && Object.prototype.hasOwnProperty.call(dict, k)) {
        el.innerHTML = dict[k];
      }
    });

    document.querySelectorAll('[data-i18n-aria]').forEach((el) => {
      const k = el.getAttribute('data-i18n-aria');
      if (k && Object.prototype.hasOwnProperty.call(dict, k)) {
        el.setAttribute('aria-label', dict[k]);
      }
    });

    document.querySelectorAll('[data-i18n-alt]').forEach((el) => {
      const k = el.getAttribute('data-i18n-alt');
      if (k && Object.prototype.hasOwnProperty.call(dict, k)) {
        el.setAttribute('alt', dict[k]);
      }
    });

    document.querySelectorAll('[data-lang-btn]').forEach((btn) => {
      const isMatch = btn.getAttribute('data-lang-btn') === currentLang;
      btn.setAttribute('aria-pressed', isMatch ? 'true' : 'false');
    });
  }

  function initShowcaseTabs() {
    const track = document.querySelector('.glass-track');
    const tablist = document.querySelector('.glass-tablist[role="tablist"]');
    if (!track || !tablist) return;

    const tabs = Array.from(tablist.querySelectorAll('[role="tab"]'));
    const panels = tabs
      .map((tab) => document.getElementById(tab.getAttribute('data-panel') || ''))
      .filter(Boolean);
    if (!tabs.length || tabs.length !== panels.length) return;

    function syncVideoPlayback(activePanel) {
      panels.forEach((panel) => {
        const video = panel.querySelector('video[data-slot-video]');
        if (!video || !video.getAttribute('src')) return;
        video.hidden = false;
        if (panel === activePanel) {
          video.play().catch(() => {});
        } else {
          video.pause();
        }
      });
    }

    function selectTab(nextTab, moveFocus) {
      const idx = tabs.indexOf(nextTab);
      if (idx < 0) return;

      track.style.setProperty('--tab-index', String(idx));
      track.setAttribute('data-tab-index', String(idx));

      tabs.forEach((tab, i) => {
        const selected = i === idx;
        tab.setAttribute('aria-selected', selected ? 'true' : 'false');
        tab.tabIndex = selected ? 0 : -1;
      });

      panels.forEach((panel, i) => {
        const selected = i === idx;
        if (selected) {
          panel.removeAttribute('hidden');
          panel.tabIndex = 0;
        } else {
          panel.setAttribute('hidden', 'until-found');
          panel.removeAttribute('tabindex');
        }
      });

      syncVideoPlayback(panels[idx]);

      if (moveFocus) {
        nextTab.focus();
      }
    }

    tabs.forEach((tab) => {
      tab.addEventListener('click', () => selectTab(tab, false));
      tab.addEventListener('keydown', (event) => {
        const current = tabs.indexOf(tab);
        let next = current;
        if (event.key === 'ArrowRight') next = (current + 1) % tabs.length;
        else if (event.key === 'ArrowLeft') next = (current - 1 + tabs.length) % tabs.length;
        else if (event.key === 'Home') next = 0;
        else if (event.key === 'End') next = tabs.length - 1;
        else return;

        event.preventDefault();
        selectTab(tabs[next], true);
      });
    });

    panels.forEach((panel, i) => {
      panel.addEventListener('beforematch', () => {
        selectTab(tabs[i], false);
      });
    });

    const initialTab = tabs.find((tab) => tab.getAttribute('aria-selected') === 'true') || tabs[0];
    syncVideoPlayback(panels[tabs.indexOf(initialTab)]);
  }

  document.querySelectorAll('[data-lang-btn]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const next = btn.getAttribute('data-lang-btn');
      if (next === 'zh' || next === 'en') {
        applyLang(next, true);
        try {
          const url = new URL(window.location.href);
          url.searchParams.set('lang', next);
          window.history.replaceState(null, '', url.toString());
        } catch (_) {}
      }
    });
  });

  applyLang(detectInitialLang(), Boolean(new URL(window.location.href).searchParams.get('lang')));
  initShowcaseTabs();
})();
