(() => {
  'use strict';

  const I18N = {
    home: {
      zh: {
        title: 'DoraZoom — 别再一张张发截图了',
        desc: '免费 Mac 截图工具：圈完 1 秒变链接发朋友，连截不用传图直接问 AI，攒久了还能帮你复盘。',
        nav_aria: '站点导航',
        nav_support: '支持',
        sound_aria: '切换互动音效',
        sound_on: '音效',
        sound_off: '静音',
        prop_loupe_aria: '打开 30 秒有声演示大片',
        prop_loupe_tip: '点我看 30 秒有声片',
        prop_marker_aria: '拿起红笔在下方试圈一下',
        prop_marker_tip: '拿红笔在下面画个圈',
        h1: '别再一张张发截图了。',
        pain: '免费 Mac 截图工具：圈完 1 秒变链接发朋友，连截不用传图直接问 AI，攒久了还能帮你复盘。',
        cta_mac: '下载 Mac 版',
        cta_watch: '看 30 秒有声片',
        hero_meta_prefix: '免费开源 · Apple 官方公证 · 只存本机不上传 · 兼容',
        hero_meta_suffix: '等 9 款 AI',
        showcase_aria: '截完之后的三条去路',
        tablist_aria: '截图流转方式',
        tab_1s_time: '现场试圈',
        tab_1s_label: '1 秒变链接',
        tab_5m_time: '不用传图',
        tab_5m_label: '直接问 AI',
        tab_1m_time: '自动记下来',
        tab_1m_label: '复盘自己',
        toy_scenes_aria: '切换体验场景',
        scene_hotel: '民宿确认单',
        scene_code: '报错控制台',
        scene_flight: '东京比价',
        combo_prefix: '已连截',
        toy_reset: '重画',
        toy_watch_clip: '看录屏',
        toy_back_play: '回到红笔互动试圈',
        s_hotel_kicker: '周末东京行程 · 民宿入住确认单',
        s_hotel_title: '新宿西口轻奢公寓（步行 5 分钟到地铁）',
        s_hotel_r1_k: '入住时间',
        s_hotel_r1_v: '15:00 后自助进门，可提前寄存行李',
        s_hotel_r2_k: '预留手机号',
        s_hotel_r3_k: '入户门锁密码',
        s_hotel_r4_k: '房间 Wi-Fi',
        s_flight_kicker: '10/02 东京 3 日行 · 机酒备选',
        s_flight_title: '羽田直飞 09:20 -> 13:30 · 对比新宿 vs 银座酒店',
        s_flight_r1_k: '候选对比',
        s_flight_r1_v: '新宿西口 ¥1,180/晚（直达镰仓）vs 银座 ¥1,600/晚',
        s_flight_r2_k: '出票邮箱',
        s_flight_r3_k: '常旅客卡号',
        s_flight_r4_k: '紧急联系人',
        secret_masked: '本机已涂黑',
        draw_hint: '按住画个红圈，或点一下试试',
        draw_canvas_aria: '红笔互动试圈画布',
        toy_idle_prompt: '在上面的窗口里随便画个红圈（或直接点一下），看敏感信息瞬间自动涂黑、1 秒吐短链并直连 AI',
        toy_redacted_badge: '已本机打码 3 处',
        toy_copy: '复制短链',
        toy_copied: '已复制',
        toy_ttl: '7 天自动销毁 · 随时可撤回',
        ai_reply_hotel: '已免传图读入你刚圈的入住单，手机号、门锁与 Wi-Fi 已本机涂黑。15:00 落地羽田坐电车到新宿刚好办入住，要我接着排 3 天路线吗？',
        ai_reply_code: '已直接读入报错堆栈，API Key、数据库密码与 JWT 已本机涂黑！refresh.ts 第 48 行在空 session 上读了 token，加一行空值兜底即可修复。',
        ai_reply_flight: '已免传图读入机酒比价，邮箱与会员卡号已自动打码。推荐选新宿西口：每晚省 ¥420，且第二天去镰仓直达免换乘！',
        ai_reply_combo: '三连截已自动串成时间线！AI 已经把你的民宿、报错和比价前因后果全部看懂——下载 Mac 版，在真实屏幕随便圈。',
        vid_pause: '暂停',
        vid_play: '播放',
        p1s_cap: '圈出重点后本机自动给手机号与密码打码 · 按 ⌘⇧L 生成短链发微信或邮件 · 7 天后自动销毁',
        p5m_cap: '比机票、选酒店、挑方案随便连截 · 打开 AI 直接开口问，它自己按顺序看懂你的全部截图',
        p1m_cap: '平时随手截的灵感与账单都在电脑本地留底 · 月底问一句 AI 就能生成复盘 · 随时一键清空',
        promo_title: 'DoraZoom · 30 秒有声演示大片',
        promo_audio_badge: '含中文配音与音效',
        promo_close_aria: '关闭视频',
        promo_note: 'macOS 14+ · 免费开源 · 只存本机不上传',
        foot_copy: 'DoraZoom · 未然界域科技工作室',
        foot_privacy: '隐私政策',
        foot_terms: '使用条款',
        foot_support: '技术支持'
      },
      en: {
        title: 'DoraZoom — Stop pasting screenshots one by one',
        desc: 'Free Mac screenshot tool: share a link in 1 sec, ask AI with zero pasting, or review your month on-device.',
        nav_aria: 'Site navigation',
        nav_support: 'Support',
        sound_aria: 'Toggle interactive sound effects',
        sound_on: 'Sound',
        sound_off: 'Muted',
        prop_loupe_aria: 'Play the 30-second narrated demo',
        prop_loupe_tip: 'Watch 30s film with sound',
        prop_marker_aria: 'Grab the red marker and circle below',
        prop_marker_tip: 'Circle something below',
        h1: 'Stop pasting screenshots one by one.',
        pain: 'Free Mac screenshot tool: share a link in 1 sec, ask AI with zero pasting, or review your month on-device.',
        cta_mac: 'Download for Mac',
        cta_watch: 'Watch 30s film',
        hero_meta_prefix: 'Free & open source · Apple notarized · On-device only · Works with',
        hero_meta_suffix: '& 9 AI tools',
        showcase_aria: 'Three ways every capture keeps working',
        tablist_aria: 'Capture workflow views',
        tab_1s_time: 'Try circling',
        tab_1s_label: '1 sec link',
        tab_5m_time: 'Zero paste',
        tab_5m_label: 'Ask AI',
        tab_1m_time: 'Auto saved',
        tab_1m_label: 'Review',
        toy_scenes_aria: 'Switch interactive demo scene',
        scene_hotel: 'Hotel booking',
        scene_code: 'Terminal error',
        scene_flight: 'Flight compare',
        combo_prefix: 'Captured',
        toy_reset: 'Clear',
        toy_watch_clip: 'Watch clip',
        toy_back_play: 'Back to interactive draw',
        s_hotel_kicker: 'Tokyo Weekend · Check-in Confirmation',
        s_hotel_title: 'Shinjuku West Boutique Loft (5 min to station)',
        s_hotel_r1_k: 'Check-in',
        s_hotel_r1_v: 'Self check-in after 15:00, early bag drop OK',
        s_hotel_r2_k: 'Phone',
        s_hotel_r3_k: 'Door PIN',
        s_hotel_r4_k: 'Room Wi-Fi',
        s_flight_kicker: 'Tokyo 3-Day Trip · Flight & Stay Compare',
        s_flight_title: 'Haneda Direct 09:20 -> 13:30 · Shinjuku vs Ginza',
        s_flight_r1_k: 'Options',
        s_flight_r1_v: 'Shinjuku ¥1,180/nt (direct to Kamakura) vs Ginza ¥1,600/nt',
        s_flight_r2_k: 'Booking Email',
        s_flight_r3_k: 'Loyalty ID',
        s_flight_r4_k: 'Emergency Phone',
        secret_masked: 'Redacted locally',
        draw_hint: 'Draw a red circle here, or just click',
        draw_canvas_aria: 'Interactive red marker canvas',
        toy_idle_prompt: 'Drag a red circle anywhere above (or click once) to watch secrets black out, a 1-sec link appear, and AI reply with zero pasting.',
        toy_redacted_badge: '3 secrets redacted',
        toy_copy: 'Copy link',
        toy_copied: 'Copied',
        toy_ttl: 'Expires in 7 days · Revoke anytime',
        ai_reply_hotel: 'Read your circled confirmation with zero uploads; phone, PIN, and Wi-Fi stayed redacted on-device. Landing at 13:30 lines up cleanly with 15:00 check-in — want a 3-day plan?',
        ai_reply_code: 'Read the error stack directly while your API key, DB password, and JWT stayed blacked out! refresh.ts:48 reads token on an undefined session — add a null guard.',
        ai_reply_flight: 'Compared your circled options with email and loyalty ID redacted. Pick Shinjuku West: saves ¥420/night with direct access to Kamakura.',
        ai_reply_combo: '3-capture timeline linked! AI now understands the full sequence across scenes — download for Mac to circle anything on your real screen.',
        vid_pause: 'Pause',
        vid_play: 'Play',
        p1s_cap: 'Auto-blacks out phone numbers & secrets on-device · Press ⌘⇧L for a clean link · Auto-expires in 7 days',
        p5m_cap: 'Capture pages as you compare flights or options · Open AI and ask directly with zero pasting',
        p1m_cap: 'Every capture stays saved privately on your Mac · Ask AI anytime for a monthly recap · Clear with one click',
        promo_title: 'DoraZoom · 30s Film with Sound',
        promo_audio_badge: 'Voiceover + Foley',
        promo_close_aria: 'Close video',
        promo_note: 'macOS 14+ · Free & open source · On-device only',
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
        s3_p: '仅当你主动按下 <code>Command+Shift+L</code> 生成分享链时，处理后的单张图片才会上传至 <code>s.dorazoom.goodloop.si</code> 并生成默认 7 天后自动销毁的短链。服务端仅保存删除令牌的 SHA-256 哈希值，你可随时凭令牌撤销删除。',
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
        s3_p: 'Only when you explicitly press <code>Command+Shift+L</code> is the processed image uploaded to <code>s.dorazoom.goodloop.si</code> to create a link that expires after 7 days by default. Only a SHA-256 hash of the deletion token is stored server-side.',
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
  const reducedMotionQuery = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)');
  let prefersReducedMotion = Boolean(reducedMotionQuery && reducedMotionQuery.matches);
  let currentLang = 'zh';
  let soundEnabled = true;
  let audioCtx = null;
  let isStageSkipped = false;

  const t = (key) => (I18N[pageKey] && I18N[pageKey][currentLang] && I18N[pageKey][currentLang][key]) || '';

  /* =========================================================================
     Zero-Latency Tactile Web Audio Foley Synthesizer (Initialized on Gesture)
     ========================================================================= */
  function getAudioCtx() {
    if (!soundEnabled) return null;
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (!Ctx) return null;
    if (!audioCtx) {
      audioCtx = new Ctx();
    }
    if (audioCtx.state === 'suspended') {
      audioCtx.resume().catch(() => {});
    }
    return audioCtx;
  }

  function playTone(freq, endFreq, dur, gainPeak, type) {
    const ctx = getAudioCtx();
    if (!ctx) return;
    const now = ctx.currentTime;
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.type = type || 'sine';
    osc.frequency.setValueAtTime(freq, now);
    if (endFreq && endFreq !== freq) {
      osc.frequency.exponentialRampToValueAtTime(endFreq, now + dur);
    }
    gain.gain.setValueAtTime(0.0001, now);
    gain.gain.exponentialRampToValueAtTime(gainPeak, now + 0.012);
    gain.gain.exponentialRampToValueAtTime(0.0001, now + dur);
    osc.connect(gain);
    gain.connect(ctx.destination);
    osc.start(now);
    osc.stop(now + dur + 0.02);
  }

  function playNoiseBurst(dur, filterFreq, gainPeak) {
    const ctx = getAudioCtx();
    if (!ctx) return;
    const sampleCount = Math.max(1, Math.floor(ctx.sampleRate * dur));
    const buffer = ctx.createBuffer(1, sampleCount, ctx.sampleRate);
    const data = buffer.getChannelData(0);
    for (let i = 0; i < sampleCount; i++) {
      data[i] = (Math.random() * 2 - 1) * (1 - i / sampleCount);
    }
    const src = ctx.createBufferSource();
    src.buffer = buffer;
    const filter = ctx.createBiquadFilter();
    filter.type = 'bandpass';
    filter.frequency.value = filterFreq;
    filter.Q.value = 1.4;
    const gain = ctx.createGain();
    const now = ctx.currentTime;
    gain.gain.setValueAtTime(gainPeak, now);
    gain.gain.exponentialRampToValueAtTime(0.0001, now + dur);
    src.connect(filter);
    filter.connect(gain);
    gain.connect(ctx.destination);
    src.start(now);
  }

  const SFX = {
    tab() {
      playTone(520, 740, 0.08, 0.045, 'triangle');
    },
    boop() {
      playTone(392, 660, 0.14, 0.06, 'sine');
    },
    stroke() {
      playNoiseBurst(0.045, 2200, 0.018);
    },
    shutter() {
      playNoiseBurst(0.06, 3100, 0.08);
      playTone(170, 68, 0.09, 0.09, 'triangle');
      setTimeout(() => playTone(660, 880, 0.14, 0.05, 'sine'), 80);
    },
    copy() {
      playTone(587.33, 880, 0.12, 0.055, 'sine');
      setTimeout(() => playTone(880, 1174.66, 0.14, 0.045, 'sine'), 65);
    },
    combo() {
      [523.25, 659.25, 783.99, 1046.5].forEach((f, idx) => {
        setTimeout(() => playTone(f, f * 1.01, 0.24, 0.06, 'sine'), idx * 75);
      });
    }
  };

  /* =========================================================================
     Language & Topbar Sound Toggle
     ========================================================================= */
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

    document.querySelectorAll('[data-lang-btn]').forEach((btn) => {
      const isMatch = btn.getAttribute('data-lang-btn') === currentLang;
      btn.setAttribute('aria-pressed', isMatch ? 'true' : 'false');
    });

    syncSoundToggleLabel();
    document.dispatchEvent(new CustomEvent('dorazoom:langchange'));
  }

  function syncSoundToggleLabel() {
    const btn = document.getElementById('sound-toggle');
    if (!btn) return;
    btn.setAttribute('aria-pressed', soundEnabled ? 'true' : 'false');
    const lbl = btn.querySelector('.sound-label');
    if (lbl) lbl.textContent = t(soundEnabled ? 'sound_on' : 'sound_off');
  }

  function initSoundToggle() {
    const btn = document.getElementById('sound-toggle');
    if (!btn) return;
    btn.addEventListener('click', () => {
      soundEnabled = !soundEnabled;
      syncSoundToggleLabel();
      if (soundEnabled) SFX.tab();
    });
  }

  /* =========================================================================
     Hero 3D Floating Tactile Props (Pointer Parallax + Click-to-Bounce)
     ========================================================================= */
  function initHero3DProps() {
    const props = Array.from(document.querySelectorAll('.hero-prop'));
    if (!props.length) return;

    let rafId = 0;
    let pointerX = 0;
    let pointerY = 0;

    function applyParallax() {
      rafId = 0;
      if (prefersReducedMotion) return;
      props.forEach((el) => {
        const depth = Number(el.getAttribute('data-parallax-depth') || 16);
        el.style.setProperty('--px', `${(pointerX * depth).toFixed(1)}px`);
        el.style.setProperty('--py', `${(pointerY * depth * 0.7).toFixed(1)}px`);
        el.style.setProperty('--rx', `${(-pointerY * 10).toFixed(1)}deg`);
        el.style.setProperty('--ry', `${(pointerX * 12).toFixed(1)}deg`);
      });
    }

    if (window.matchMedia && window.matchMedia('(pointer: fine)').matches) {
      window.addEventListener('pointermove', (event) => {
        if (prefersReducedMotion || window.scrollY > 520) return;
        pointerX = (event.clientX / window.innerWidth - 0.5) * 2;
        pointerY = (event.clientY / window.innerHeight - 0.5) * 2;
        if (!rafId) rafId = window.requestAnimationFrame(applyParallax);
      }, { passive: true });
    }

    const loupeBtn = document.getElementById('prop-loupe-btn');
    const markerBtn = document.getElementById('prop-marker-btn');

    if (loupeBtn) {
      loupeBtn.addEventListener('click', () => {
        loupeBtn.classList.add('is-bouncing');
        setTimeout(() => loupeBtn.classList.remove('is-bouncing'), 220);
        SFX.boop();
        const watchBtn = document.getElementById('watch-promo-btn');
        if (watchBtn) watchBtn.click();
      });
    }

    if (markerBtn) {
      markerBtn.addEventListener('click', () => {
        markerBtn.classList.add('is-bouncing');
        setTimeout(() => markerBtn.classList.remove('is-bouncing'), 220);
        SFX.boop();
        const tab1s = document.getElementById('tab-1s');
        if (tab1s) tab1s.click();
        const arena = document.getElementById('toy-arena');
        if (arena) {
          arena.scrollIntoView({ behavior: prefersReducedMotion ? 'auto' : 'smooth', block: 'center' });
        }
      });
    }
  }

  /* =========================================================================
     Playable Red-Marker "Circle-to-Magic" Toy Canvas
     ========================================================================= */
  function initPlayableCanvas() {
    const stage = document.getElementById('toy-stage');
    const arena = document.getElementById('toy-arena');
    const card = document.getElementById('toy-screen-card');
    const canvas = document.getElementById('draw-canvas');
    const guide = document.getElementById('draw-guide');
    const flash = document.getElementById('shutter-flash');
    const idleStrip = document.getElementById('toy-result-idle');
    const liveStrip = document.getElementById('toy-result-live');
    const shortUrlEl = document.getElementById('toy-short-url');
    const copyBtn = document.getElementById('toy-copy-btn');
    const aiChip = document.getElementById('toy-ai-chip');
    const aiText = document.getElementById('toy-ai-text');
    const comboPill = document.getElementById('toy-combo-pill');
    const comboCountEl = document.getElementById('toy-combo-count');
    const resetBtn = document.getElementById('toy-reset-btn');
    const modeBtn = document.getElementById('toy-mode-btn');
    const backPlayBtn = document.getElementById('toy-back-play-btn');
    const playView = document.getElementById('toy-play-view');
    const videoView = document.getElementById('toy-video-view');

    if (!stage || !arena || !canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const sceneBtns = Array.from(stage.querySelectorAll('.toy-scene-btn'));
    const mockDocs = Array.from(stage.querySelectorAll('[data-mock-scene]'));
    const SHORT_IDS = { hotel: '9k2a', code: '4x8m', flight: '7p3q' };

    let activeScene = 'hotel';
    let isDrawing = false;
    let points = [];
    let allStrokes = [];
    let capturedScenes = new Set();
    let totalCaptures = 0;
    let lastStrokeSound = 0;
    let particles = [];
    let particleRaf = 0;
    let hasTriggeredCurrent = false;

    function resizeCanvas() {
      const rect = arena.getBoundingClientRect();
      if (rect.width < 10 || rect.height < 10) return;
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(rect.width * dpr);
      canvas.height = Math.round(rect.height * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      redraw();
    }

    function drawStrokePath(pts) {
      if (pts.length < 2) return;
      ctx.save();
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      ctx.strokeStyle = '#E11D48';
      ctx.lineWidth = 4;
      ctx.shadowColor = 'rgba(225, 29, 72, 0.28)';
      ctx.shadowBlur = 8;
      ctx.beginPath();
      ctx.moveTo(pts[0].x, pts[0].y);
      for (let i = 1; i < pts.length - 1; i++) {
        const mx = (pts[i].x + pts[i + 1].x) * 0.5;
        const my = (pts[i].y + pts[i + 1].y) * 0.5;
        ctx.quadraticCurveTo(pts[i].x, pts[i].y, mx, my);
      }
      const last = pts[pts.length - 1];
      ctx.lineTo(last.x, last.y);
      ctx.stroke();
      ctx.restore();
    }

    function redraw() {
      const rect = arena.getBoundingClientRect();
      ctx.clearRect(0, 0, rect.width, rect.height);
      allStrokes.forEach(drawStrokePath);
      if (points.length > 1) drawStrokePath(points);

      if (particles.length) {
        particles.forEach((p) => {
          ctx.save();
          ctx.globalAlpha = Math.max(0, p.life);
          ctx.fillStyle = p.color;
          ctx.beginPath();
          ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
        });
      }
    }

    function spawnSparks(cx, cy, count) {
      if (prefersReducedMotion || isStageSkipped) return;
      const palette = ['#E11D48', '#2563EB', '#111827', '#F43F5E'];
      for (let i = 0; i < count; i++) {
        const angle = (Math.PI * 2 * i) / count + (Math.random() - 0.5) * 0.5;
        const speed = 2.2 + Math.random() * 4.4;
        particles.push({
          x: cx,
          y: cy,
          vx: Math.cos(angle) * speed,
          vy: Math.sin(angle) * speed - 1.4,
          r: 2 + Math.random() * 2.4,
          life: 1,
          color: palette[i % palette.length]
        });
      }
      if (!particleRaf) stepParticles();
    }

    function stepParticles() {
      if (isStageSkipped) {
        particles = [];
        particleRaf = 0;
        return;
      }
      particles = particles.filter((p) => {
        p.x += p.vx;
        p.y += p.vy;
        p.vy += 0.14;
        p.life -= 0.032;
        return p.life > 0;
      });
      redraw();
      if (particles.length) {
        particleRaf = window.requestAnimationFrame(stepParticles);
      } else {
        particleRaf = 0;
      }
    }

    function updateReplyText() {
      if (!hasTriggeredCurrent) return;
      const count = Math.min(3, Math.max(capturedScenes.size, totalCaptures));
      if (count >= 3) {
        aiChip.textContent = currentLang === 'en' ? 'AI · 3-Capture Timeline' : 'AI · 三连截已串连';
        aiText.textContent = t('ai_reply_combo');
      } else {
        aiChip.textContent = currentLang === 'en' ? `AI · Capture 0${count} · 0 pastes` : `AI · 第 0${count} 幕 · 0 张贴图`;
        aiText.textContent = t(`ai_reply_${activeScene}`);
      }
      shortUrlEl.textContent = `https://s.dorazoom.goodloop.si/s/${SHORT_IDS[activeScene] || '9k2a'}`;
    }

    function triggerCaptureMagic(cx, cy) {
      hasTriggeredCurrent = true;
      capturedScenes.add(activeScene);
      totalCaptures += 1;

      const shownCount = Math.min(3, Math.max(capturedScenes.size, totalCaptures));
      comboCountEl.textContent = `${shownCount}/3`;
      comboPill.classList.toggle('is-complete', shownCount >= 3);

      stage.setAttribute('data-redacted', 'true');
      guide.classList.add('is-hidden');
      resetBtn.hidden = false;
      idleStrip.hidden = true;
      liveStrip.hidden = false;
      updateReplyText();

      if (!prefersReducedMotion && flash) {
        flash.classList.remove('is-flashing');
        void flash.offsetWidth;
        flash.classList.add('is-flashing');
      }

      if (shownCount === 3 && totalCaptures === 3) {
        SFX.combo();
        spawnSparks(cx, cy, 26);
      } else {
        SFX.shutter();
        spawnSparks(cx, cy, 10);
      }
    }

    function autoCircleAt(cx, cy) {
      const rx = 86;
      const ry = 28;
      const steps = 28;
      const loop = [];
      for (let i = 0; i <= steps; i++) {
        const theta = (i / steps) * Math.PI * 2.08 - 0.4;
        loop.push({
          x: cx + Math.cos(theta) * rx + Math.sin(theta * 3) * 2.5,
          y: cy + Math.sin(theta) * ry + Math.cos(theta * 2) * 1.8
        });
      }
      allStrokes.push(loop);
      redraw();
    }

    function getLocalPoint(event) {
      const rect = arena.getBoundingClientRect();
      return {
        x: event.clientX - rect.left,
        y: event.clientY - rect.top
      };
    }

    canvas.addEventListener('pointerdown', (event) => {
      if (event.button !== 0 && event.pointerType === 'mouse') return;
      canvas.setPointerCapture(event.pointerId);
      isDrawing = true;
      points = [getLocalPoint(event)];
      guide.classList.add('is-hidden');
      if (card) card.style.transform = 'none';
    });

    canvas.addEventListener('pointermove', (event) => {
      if (!isDrawing) return;
      const pt = getLocalPoint(event);
      const prev = points[points.length - 1];
      if (prev && Math.hypot(pt.x - prev.x, pt.y - prev.y) < 3) return;
      points.push(pt);
      redraw();
      const now = performance.now();
      if (now - lastStrokeSound > 75) {
        lastStrokeSound = now;
        SFX.stroke();
      }
    });

    function finishStroke(event) {
      if (!isDrawing) return;
      isDrawing = false;
      const endPt = getLocalPoint(event);

      let totalLen = 0;
      for (let i = 1; i < points.length; i++) {
        totalLen += Math.hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y);
      }

      if (totalLen < 22) {
        // Friendly click-to-circle so casual clickers get the exact magic too!
        const rect = arena.getBoundingClientRect();
        const cx = Math.min(Math.max(endPt.x, 110), rect.width - 110);
        const cy = Math.min(Math.max(endPt.y, 60), rect.height - 50);
        points = [];
        autoCircleAt(cx, cy);
        triggerCaptureMagic(cx, cy);
      } else {
        allStrokes.push(points.slice());
        const cx = points.reduce((s, p) => s + p.x, 0) / points.length;
        const cy = points.reduce((s, p) => s + p.y, 0) / points.length;
        points = [];
        redraw();
        triggerCaptureMagic(cx, cy);
      }
    }

    canvas.addEventListener('pointerup', finishStroke);
    canvas.addEventListener('pointercancel', () => {
      isDrawing = false;
      points = [];
      redraw();
    });

    // Subtle 3D tilt on card while hovering (paused during drawing!)
    if (window.matchMedia && window.matchMedia('(pointer: fine)').matches && card) {
      arena.addEventListener('pointermove', (event) => {
        if (isDrawing || prefersReducedMotion || isStageSkipped) return;
        const rect = arena.getBoundingClientRect();
        const nx = ((event.clientX - rect.left) / rect.width - 0.5) * 2;
        const ny = ((event.clientY - rect.top) / rect.height - 0.5) * 2;
        card.style.transform = `perspective(1000px) rotateX(${(-ny * 2.4).toFixed(2)}deg) rotateY(${(nx * 3.0).toFixed(2)}deg)`;
      });
      arena.addEventListener('pointerleave', () => {
        card.style.transform = '';
      });
    }

    function switchScene(sceneKey) {
      activeScene = sceneKey;
      sceneBtns.forEach((btn) => {
        btn.setAttribute('aria-pressed', btn.getAttribute('data-scene') === sceneKey ? 'true' : 'false');
      });
      mockDocs.forEach((doc) => {
        doc.hidden = doc.getAttribute('data-mock-scene') !== sceneKey;
      });
      allStrokes = [];
      points = [];
      hasTriggeredCurrent = false;
      stage.setAttribute('data-redacted', 'false');
      guide.classList.remove('is-hidden');
      idleStrip.hidden = false;
      liveStrip.hidden = true;
      resetBtn.hidden = true;
      redraw();
      SFX.tab();
    }

    sceneBtns.forEach((btn) => {
      btn.addEventListener('click', () => {
        const next = btn.getAttribute('data-scene');
        if (next && next !== activeScene) switchScene(next);
      });
    });

    if (resetBtn) {
      resetBtn.addEventListener('click', () => {
        allStrokes = [];
        points = [];
        hasTriggeredCurrent = false;
        stage.setAttribute('data-redacted', 'false');
        guide.classList.remove('is-hidden');
        idleStrip.hidden = false;
        liveStrip.hidden = true;
        resetBtn.hidden = true;
        redraw();
        SFX.tab();
      });
    }

    if (copyBtn) {
      copyBtn.addEventListener('click', () => {
        const url = shortUrlEl.textContent || 'https://s.dorazoom.goodloop.si/s/9k2a';
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(url).catch(() => {});
        }
        SFX.copy();
        copyBtn.textContent = t('toy_copied');
        setTimeout(() => {
          copyBtn.textContent = t('toy_copy');
        }, 1600);
      });
    }

    function setToyViewMode(mode) {
      const showVideo = mode === 'video';
      playView.hidden = showVideo;
      videoView.hidden = !showVideo;
      const vid = videoView.querySelector('video');
      if (vid) {
        if (showVideo && !prefersReducedMotion) {
          vid.currentTime = 0;
          vid.play().catch(() => {});
        } else {
          vid.pause();
        }
      }
      if (!showVideo) window.requestAnimationFrame(resizeCanvas);
      SFX.tab();
    }

    if (modeBtn) modeBtn.addEventListener('click', () => setToyViewMode('video'));
    if (backPlayBtn) backPlayBtn.addEventListener('click', () => setToyViewMode('play'));

    document.addEventListener('dorazoom:langchange', updateReplyText);

    const frame = document.querySelector('.showcase-frame');
    if (frame) {
      frame.addEventListener('contentvisibilityautostatechange', (event) => {
        isStageSkipped = Boolean(event.skipped);
      });
    }

    if (typeof ResizeObserver === 'function') {
      new ResizeObserver(() => resizeCanvas()).observe(arena);
    }
    window.addEventListener('resize', resizeCanvas, { passive: true });
    resizeCanvas();
  }

  /* =========================================================================
     Liquid-Glass 3-Stop Tabs + WCAG 2.2.2 Video Pause Controls + Lazy Fallback
     ========================================================================= */
  function initShowcaseTabs() {
    const track = document.querySelector('.glass-track');
    const tablist = document.querySelector('.glass-tablist[role="tablist"]');
    if (!track || !tablist) return;

    const tabs = Array.from(tablist.querySelectorAll('[role="tab"]'));
    const panels = tabs
      .map((tab) => document.getElementById(tab.getAttribute('data-panel') || ''))
      .filter(Boolean);
    if (!tabs.length || tabs.length !== panels.length) return;

    function updateToggleLabel(video) {
      const slot = video.getAttribute('data-slot-video');
      const btn = document.querySelector(`[data-video-toggle="${slot}"]`);
      if (!btn) return;
      btn.textContent = video.paused ? t('vid_play') : t('vid_pause');
    }

    function syncVideoPlayback(activePanel) {
      panels.forEach((panel) => {
        const video = panel.querySelector('video[data-slot-video]');
        if (!video) return;
        const hiddenView = video.closest('[hidden]');
        if (prefersReducedMotion || hiddenView || panel !== activePanel) {
          video.pause();
          updateToggleLabel(video);
          return;
        }
        if (video.dataset.userPaused === 'true') {
          video.pause();
          updateToggleLabel(video);
          return;
        }
        video.currentTime = 0;
        video.play().then(() => updateToggleLabel(video)).catch(() => updateToggleLabel(video));
      });
    }

    function selectTab(nextTab, moveFocus, silent) {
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
      if (!silent) SFX.tab();
      if (moveFocus) nextTab.focus();
    }

    tabs.forEach((tab) => {
      tab.addEventListener('click', () => selectTab(tab, false, false));
      tab.addEventListener('keydown', (event) => {
        const current = tabs.indexOf(tab);
        let next = current;
        if (event.key === 'ArrowRight') next = (current + 1) % tabs.length;
        else if (event.key === 'ArrowLeft') next = (current - 1 + tabs.length) % tabs.length;
        else if (event.key === 'Home') next = 0;
        else if (event.key === 'End') next = tabs.length - 1;
        else return;

        event.preventDefault();
        selectTab(tabs[next], true, false);
      });
    });

    panels.forEach((panel, i) => {
      panel.addEventListener('beforematch', () => selectTab(tabs[i], false, true));
    });

    document.querySelectorAll('[data-video-toggle]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const slot = btn.getAttribute('data-video-toggle');
        const video = document.querySelector(`video[data-slot-video="${slot}"]`);
        if (!video) return;
        if (video.paused) {
          video.dataset.userPaused = 'false';
          video.play().then(() => updateToggleLabel(video)).catch(() => {});
        } else {
          video.dataset.userPaused = 'true';
          video.pause();
          updateToggleLabel(video);
        }
        SFX.tab();
      });
    });

    document.addEventListener('dorazoom:langchange', () => {
      document.querySelectorAll('video[data-slot-video]').forEach(updateToggleLabel);
    });

    if (reducedMotionQuery && typeof reducedMotionQuery.addEventListener === 'function') {
      reducedMotionQuery.addEventListener('change', (event) => {
        prefersReducedMotion = event.matches;
        if (prefersReducedMotion) {
          document.querySelectorAll('video[data-slot-video]').forEach((v) => {
            v.pause();
            updateToggleLabel(v);
          });
        }
      });
    }

    const initialTab = tabs.find((tab) => tab.getAttribute('aria-selected') === 'true') || tabs[0];
    syncVideoPlayback(panels[tabs.indexOf(initialTab)]);
  }

  /* =========================================================================
     Native <dialog closedby="any"> for 30s Sound-On Cinema Film
     ========================================================================= */
  function initPromoDialog() {
    const trigger = document.getElementById('watch-promo-btn');
    const dialog = document.getElementById('promo-dialog');
    const video = document.getElementById('promo-video');
    if (!trigger || !dialog || !video || typeof dialog.showModal !== 'function') return;

    if (!('closedBy' in HTMLDialogElement.prototype)) {
      const outside = (e) => {
        const r = dialog.getBoundingClientRect();
        return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
      };
      let pressedOutside = false;
      dialog.addEventListener('pointerdown', (e) => {
        pressedOutside = outside(e);
      });
      dialog.addEventListener('pointerup', (e) => {
        if (pressedOutside && outside(e)) dialog.close();
      });
    }

    trigger.addEventListener('click', () => {
      if (!dialog.open) {
        dialog.showModal();
        video.muted = false;
        video.volume = 1;
        video.currentTime = 0;
        video.play().catch(() => {});
      }
    });

    dialog.addEventListener('close', () => {
      video.pause();
      dialog.returnValue = '';
    });
  }

  document.querySelectorAll('[data-lang-btn]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const next = btn.getAttribute('data-lang-btn');
      if (next === 'zh' || next === 'en') {
        applyLang(next, true);
        SFX.tab();
        try {
          const url = new URL(window.location.href);
          url.searchParams.set('lang', next);
          window.history.replaceState(null, '', url.toString());
        } catch (_) {}
      }
    });
  });

  applyLang(detectInitialLang(), Boolean(new URL(window.location.href).searchParams.get('lang')));
  initSoundToggle();
  initHero3DProps();
  initPlayableCanvas();
  initShowcaseTabs();
  initPromoDialog();
})();
