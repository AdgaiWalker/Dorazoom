# Changelog

## Unreleased (v1.5.0 预备)

- **零 MCP 三支柱极简架构**：彻底移除原生/Node.js MCP 服务与 `127.0.0.1:47831` 本地 HTTP 监听（`NativeMCPServer`、`LocalHTTPIngestServer`、`mcp/dorazoom-mcp.mjs`、`Scripts/verify-mcp.mjs`、`Phase3MCPTests` 与冗余 `captures` / 多主题 `skill` 分支，净减 ~5,000 行），零本地常驻端口、零 Node.js 依赖。
- **9 家 AI Harness 静默 Skill 自注册与原生零 AppKit CLI**：启动后台自动探测并幂等同步薄壳 `skills/dorazoom/SKILL.md` 与 `~/.local/bin/dorazoom` 软链（覆盖 Claude Code、Codex、Cursor、Antigravity、DeepSeek Harness `~/.dsh/skills`、Gemini CLI、OpenCode、Windsurf、Shared Agents）；独立 CLI `Contents/Helpers/dorazoom` 仅链接纯 Foundation/Darwin，体积缩小 21.6%，`dorazoom skill` 直接内联最新交接 PNG 绝对路径并写入 `audit.jsonl` 留痕，将新会话首次看图从 4 轮压至 3 轮。
- **`⌃4` 区域截图后台自动脱敏交接与 Vision 斜杠零修复**：保持剪贴板零延迟，后台异步执行双通道 Vision OCR + Display P3 物理涂黑（Fail-Closed）写入 `~/.dorazoom/handoff/` 并回填 `artifact_ref`；修复 SF Mono 带斜杠数字 `0` 被 Vision OCR 误识为 `Ø`/`ø` 绕过 JWT/密钥检测的漏洞（8 组深浅色 1×/2× 二次 OCR 反测泄露 `0/10`、正常词保留 `23/23`）。
- **时间线 23.7× 提速与死链降级**：改用零分配 RFC-3339 解析与按需截断后脱敏（199 条真实事件下 `timeline` `544.8ms → 23.0ms`、`latest` `198.0ms → 26.1ms`）；活 PNG 解析完整绝对路径、过期淘汰文件显式标注 `(expired ...)` 并拦截目录穿越；新增 `docs/PERSONAL_CONTEXT_PROTOCOL.md` 无锁 `O_APPEND` 开放协议并补齐 10 语言全部翻译条目。

## v1.4.1 — 2026-12-21

- **修复应用内自动更新签名校验（P0）**：`AppUpdatePolicy.designatedRequirement` 的 `codesign -R` 表达式补齐内联前缀 `=`（原无前缀写法会被 macOS 误当文件路径，导致 `v1.4.0` 及更早版本的应用内更新 100% 校验失败）。同步加固解压后真实目录 / 非软链校验与 `codesign` `--` 参数分隔符，抽出共享 `verifyUpdateSignature(at:)` 与 `Scripts/verify-update-archive.sh`，并接入 `Scripts/release-internal.sh` 与 Release 工作流（校验原签名包通过、篡改副本返回 `REJECTED`）。**升级提示：已安装 `v1.4.0` 及更早版本的用户需通过 DMG / ZIP 或 Homebrew（`brew upgrade --cask AdgaiWalker/tap/dorazoom`）覆盖升级一次，升级至 `v1.4.1` 后应用内自动更新即恢复正常。**
- **3× 局部细节 OCR 精修（保持 Fail-Closed 与 Display P3）**：针对单个小标注（箭头尖或 `≤160×64` 圈/框）且全图未命中或含 `≤18pt` 小字时，在已涂黑的 `safeImage` 上按显式取整裁剪框做 3× 放大局部重识并按真实 `actualRegion` 回算映射；新增 `shouldPreferDetailText` 防止局部裁切框截断长短语导致子串降级，保留空全图补齐、错字修正与缺词补全。12 题暗色 13pt 中英混排 + 抖动笔迹测试在 1× 与 2× 下均达到 `Precision=1.000 / Recall=1.000 / F1=1.000 / Leaks=0/4`，30 题几何消融保持 `F1=1.000 / Leaks=0/6`（P50 `139.9ms`、P95 `188.5ms`）。
- **CI 兼容性与仓库规范**：CI 新增 `ocr-compatibility`（`macos-26`）验证任务，补齐纯几何/边界/全遮挡防还原/偏好策略单测，并新增仓库 `AGENTS.md` 收尾核对规范。

## v1.4.0 — 2026-12-21

- **Personal Context Kernel v1/v2（本地主权时间线与跨模态对齐）**：新增零后台监控、零常驻大模型的 `~/.personal-context/events.jsonl`（目录 `0700`、文件 `0600`、`O_APPEND` 原子追加）与单口 `dorazoom_get_timeline` MCP 工具（附 `audit.jsonl` 读取留痕），支持工作流 Episode 聚类（默认 5 分钟间隔）、`Scene Flow`、双向 `±15s` 跨模态时间对齐、6 类密钥写前脱敏与密码管理器黑名单 Fail-Closed 屏蔽。桌面与浏览器扩展标注经本地 `dorazoom-mcp` `POST /handoff` 与 `POST /context/events` 自动脱敏合流；Mac App Store 沙盒版编译期自动隐藏该卡片。
- **真实数据语义降噪与精准窗口归属**：修复普通区域截图 `snip.copy` 重复输出 `emphasized_text` 的冗余（真实 8 事件样本 Markdown 长度 `4354 → 4026` 字符，`-7.5%`）；区域截图、重复上次区域截图与画布内区域截图改为按选区中心点（Quartz 全局左上坐标）归属底层真实窗口并执行黑名单拦截；补齐 `⌘C` / `⌘S` / 画布退出与 `T` 文字草稿提交事件、真实前台 `app_id` 与脱敏 `window_title`，消除冷启动 `unknown` 归属与 `⌘S` 取消伪事件；新增 `node mcp/dorazoom-mcp.mjs --stats` 隐私安全统计与 `mcp/PERSONAL_CONTEXT_PROTOCOL.md` 接入协议。
- **静默非侵入测试与发布门禁（L21）**：新增 `AppPresentation` 统一呈现适配器与 CI 架构不变量 L21（21/21 全绿）；`Scripts/e2e-live-mac.sh` 默认 `--silent` 零干扰模式（零抢焦点、零弹窗、零提示音），`--demo` 与 `--live-desktop` 改为显式按需启用。

## v1.3.0 — 2026-12-15

- **热路径深度提速（3×–34× 实测）**：隐私模糊全面升级为 `Accelerate` 3-pass `vImageBoxConvolve_ARGB8888` + ROI 直接切片（单块 12.8×、5K 8 笔 10.9×）；120Hz 画板改用紧凑透明层 + 提交态 Bézier 路径缓存（3.4×，稳定 3.87 ms/帧）；敏感信息扫描加入 UTF-8 位掩码与关键词预过滤（14.4×）；长截图流式拼接加入稳速预测与分块缓冲（3.0×）；剪贴板改用惰性 `.tiff` 提供器消除 30–60MB 同步卡顿，摄像头改用按需惰性回读消除 30fps 空转。
- **25 项 P0–P2 安全、隐私与竞态漏洞全量修复**：自动更新签名严格校验 `-R` Designated Requirement + `Identifier`/`TeamIdentifier`/`Developer ID` 并防自杀重启；HDR/XDR 广色域屏幕自动安全降级至 8-bit Display P3；录屏增加单调 PTS 保护、2 秒 moov 崩溃容错分片、麦克风主机时钟同步与防黑屏覆盖；修复 LiveZoom 极快退出流泄漏、多屏副屏 Y 坐标偏移、重叠密钥并集合并与剪辑器导出安全。
- **声明式架构瘦身与原生 UI 升级**：`SettingsWindowController`、录制检查窗与崩溃恢复窗全面迁移至声明式 SwiftUI（恢复设置侧边栏 6 个 SF Symbol 图标，消除手动状态同步漂移）；全仓快捷键收口到单一 `AppSettings.HotKeySlot` 声明式注册表，共享事件修饰键解码与窗口暂存器。

## v1.2.4 — 2026-12-14

- **桌面横行语境感知智能裁切（30 题全盲 AI 评测 30/30 满分）**：基于 30 题（120 次独立盲评）真实 A/B 实验结果，将横屏紧凑标注的智能裁切升级为**横行语境保底视窗**（横向最高保留 `90%` / `1560pt`，纵向保持紧凑 `360pt`），完整保留代码行号、表格订单 ID、系统设置应用名与右侧开关的水平对应关系；全盲 AI 识图准确率从 `23/30 (76.7%)` 跃升至 `30/30 (100.0%)`，同时平均裁掉 `68.3%` 无关像素并保持 `0/5` 密钥泄露。
- **截图与画布不再拽起后台设置窗**：按下 `Ctrl+6` 截图或进入全屏圈画前自动暂存后台普通窗并记住当前前台应用，完成后无缝把焦点交回刚才所在的软件，告别「截完图设置页糊脸」。

## v1.2.3 — 2026-12-14

- **权限引导两步拖拽反馈（10 语言）**：在 macOS 27 等系统将拖入应用默认设为“关闭”且排在列表下方时，拖入松手后浮窗立即亮起高亮提示条「已拖入！请在列表中向下滚动找到“DoraZoom”，并打开右侧开关」，待开关拨蓝后秒级自动变绿关闭。

## v1.2.2 — 2026-12-14

- **截图不再弹出可选的辅助功能权限窗**：移除首次截图复制后强制弹出「权限」设置页的逻辑——macOS 原生 `⌘V` 粘贴本就开箱即用，可选的 `⌃V → ⌘V` 辅助功能不再打断正常截图流程。
- **权限拖拽引导全面重写为原生 AppKit 零拷贝拖拽**：彻底移除 SwiftUI `.onDrag`（该接口会在 `~/Library/Caches/com.apple.SwiftUI.Drag-*` 悄悄复制 15 MB 临时副本，导致系统设置输完密码无反应且污染 LaunchServices），改用原生 `NSDraggingSource` + `NSURL` 写入真实 `/Applications/DoraZoom.app` 路径，拖放手感顺滑不与浮窗移动冲突，并新增一键「在访达中显示」。
- **实时感知系统设置授权且不遮挡列表**：接入 `AXIsProcessTrusted()` 实时检测（告别 `CGPreflightPostEventAccess()` 进程缓存延迟），浮窗自动吸附在系统设置窗口外侧不遮挡应用列表，且在弹出密码 / 触控 ID 认证框时保持在线轮询，授权完成秒级自动变绿。

## v1.2.1 — 2026-12-14

- **C¹ 二次贝塞尔曲线笔迹平滑与抖动降采样**：画笔手绘路径全面升级为中点二次贝塞尔曲线（`StrokePathBuilder`），自动过滤亚像素级鼠标/触控板抖动并保留起终点精度，快速圈画告别锯齿折线。
- **光学对比度描边光晕与微阴影**：为画笔、箭头、圆角矩形、椭圆与文字标注加入自适应光学护边（亮色配暗光晕、暗色配亮光晕）与柔和浮起微阴影，在纯白文档与深色 IDE 背景下均保持清晰锐利；步骤编号徽章新增高对比白边外环，黄/白徽章自动切换深色数字。
- **AI 与人类可读的智能上下文裁切**：大幅提升 `⏎` / `⌘⇧C` 智能扩边裁切的上下文保底视窗（自适应 14% 边距 + 最小 560×360pt 语境窗口），即使只画一笔小标记也能完整保留周围 UI 语义，同时裁掉 75% 以上无关屏幕噪点并保持 Display P3 广色域。

## v1.2.0 — 2026-12-14

- **纯鼠标画布微工具条**：在画布底部按需操作条左侧加入极简工具切换（画笔 / 箭头 / 矩形 / 步骤编号 / 文字）与 4 色快捷点，与键盘快捷键双向实时同步，零快捷键记忆即可完整标注。
- **零外部依赖内置自动更新（仅官网独立版）**：菜单栏新增「检查更新…」（24 小时静默探测，有新版时显示「更新到 vX.Y.Z…」）；一键原位更新前严格执行 SHA-256 校验 + `codesign --verify --deep --strict` + Team ID `26GG8J688T` 验签，未通过绝不覆盖现有应用（Mac App Store 版编译期自动排除）。
- **Chrome Web Store 上架准备就绪**：随版本提供 `DoraZoom-Extension-1.2.0.zip` 与完整商店审核材料包（`Docs/chrome-web-store/listing.md`），零 `<all_urls>` 权限。

## v1.1.3 — 2026-12-14

- **启动自动检测「移动到应用程序」**：非商店版检测到从 DMG 磁盘映像、下载目录、桌面或 App Translocation 临时路径运行时，一键引导移至 `/Applications/DoraZoom.app` 并重新打开，防止后续更新掉权限或产生冲突副本。
- **多副本冲突自动检测与定位**：权限引导卡在检测到本机存在其他重复 `DoraZoom.app` 副本时自动提示，并提供一键「在访达中显示旧副本」按钮（正常单副本零额外干扰）。
- **权限拖拽卡零拷贝与单调递增构建号**：拖拽引导卡改用纯 `public.file-url` 引用传递，杜绝 SwiftUI 拖拽缓存生成幽灵副本；统一使用 `MAJOR×10000 + MINOR×100 + PATCH` 单调递增整数构建号（`10103`），确保 LaunchServices 始终优先指向最新版本。

## v1.1.2 — 2026-12-14

- **画布提示条层级修复与一键分享闭环**：将瞬态 HUD 提示层级提升至全屏画布之上（`.screenSaver + 1`），`⌘⇧L` 生成链接时实时可见「正在生成分享链接…」，复制成功后自动退出画布并清晰提示「分享链接已复制（7 天有效）」。
- **顶部菜单栏左键一键进画布**：左键点击菜单栏 DoraZoom 图标直接进入圈画（告别拗手 `Control+2`），右键（或录制中左键）打开完整功能菜单。
- **画布底部按需浮现极简操作条**：画线拖动或打字时自动淡出隐身不挡视野，松手后底部居中轻柔浮现「复制给 AI / 分享链接 / 自动打码 / 撤销 / 退出」五个一键按钮，且标记 `sharingType = .none` 绝不会被截进图片或录进视频。

## v1.1.1 — 2026-12-14

- **正式 Apple Developer ID 签名与公证**：官方 Universal macOS `.dmg` 与 `.zip` 安装包现已启用 `Developer ID Application` 正式签名并经 Apple Notarization 公证盖章，彻底消除 Gatekeeper 拦截，后续更新保持屏幕录制权限稳定。
- **权限悬浮引导卡全链路打通**：通过全局快捷键触发屏幕录制权限时，系统设置切换前台后自动吸附显示悬浮拖拽引导卡；权限等待期间重复按键不再静默无响应，而是直接重新拉起系统设置与引导卡。
- **「开关已开但失效」一键修复指引（10 语言）**：弹窗与悬浮卡新增明确操作说明（选中旧项点左下角「−」移除再拖入），并提供一键「重启 DoraZoom」按钮。
- **权限后自动重启闭环修复**：将 `PermissionRelaunchCoordinator` 正式接入 `AppDelegate` / `AppController` 退出生命周期，授权后系统要求退出时精准自动重启当前 `.app`（主动点击退出不重启）。
- **Mac App Store 沙盒权限与符号完善**：补充 `com.apple.security.network.client` 权限（支持 `⌘⇧L` 分享链接）并开启 Release `dSYM` 生成。

## v1.1.0 — 2026-12-14

- **一步完成 AI 视觉协作（`⏎` / `⌘⇧C`）**：在画布中按 `⏎` 自动按标注区域智能扩边裁切并写入剪贴板，同时原子写入本地 MCP 交接目录（`~/.dorazoom/handoff/`），让 Cursor、Claude Code、Codex 与 Antigravity 直接读取最新标注图。
- **本地自动隐私脱敏（`D`）**：画布内按 `D` 触发全本地 Vision OCR，自动识别并遮盖 API Key、Token、邮箱与手机号等敏感字段（Fail-Closed 多层降级模糊，全程保留 Display P3 广色域，绝不上传云端）。
- **一键 7 天自动销毁分享链接（`⌘⇧L`）**：在 macOS 应用或浏览器扩展中一键生成 `https://s.dorazoom.iwalk.pro/s/<id>` 分享页并自动复制链接，默认 7 天后自动销毁，支持随时凭删除令牌撤销。
- **Chrome / Edge 视觉 AI 检视扩展（`DoraZoom-Extension-1.1.0.zip`）**：零 `<all_urls>` 权限，支持网页端圈画/步骤标注/Fail-Closed 打码、一键分享链接（`S`）以及一键复制 AI 上下文并静默推送至本地 `dorazoom-mcp` 桥接服务。
- **本地 MCP 桥接服务（`mcp/dorazoom-mcp.mjs`）**：零外部依赖 Node.js MCP 服务器，提供 `dorazoom_get_latest_capture`、`dorazoom_list_captures`、`dorazoom_get_capture`、`dorazoom_clear_captures` 工具，运行 `node mcp/dorazoom-mcp.mjs --print-config` 即可获取 Cursor / Claude Code / Codex / Antigravity 一键配置片段。

## v1.0.1 — 2026-12-14

- 将指针移到要录制的窗口，按 `⌃⌥5`，在录制检查页确认应用名称后开始。再次按快捷键即可停止。
- 窗口录制仅采集目标窗口画面。目标失效时不会改录整个桌面，结束时也不会追加桌面截图。
- 窗口录制可独立改键。升级时保留已有的快捷键分配，并检查与区域录制等 Shift 组合键的冲突。
- 中英文官网提供免费的 DMG、ZIP 和 SHA-256 校验文件，下载链接与 GitHub 版本同步。

## v1.0.0 — 2026-12-13

DoraZoom 首个产品级免费正式版（macOS 14+ Universal：Apple Silicon & Intel），提供已编译好的 `.dmg` 安装包与 `.zip` 便携应用包，开箱即用。

### 核心功能与体验
- **极简四卡片快捷面板**：聚焦高频入口——静态缩放（`⌃1`）、原比例圈画（`⌃2`）、屏幕录制（`⌃5`）与截图（`⌃6`），内联录制控制与统一设置/权限管理。
- **三层零拷贝画布**：硬件合成底图（`IOSurface` / `contentsRect`）、矢量标注层与 O(1) 光标指示器，支持白板/黑板（`W` / `K`）、AppKit 原生文字输入（含 CJK 组合输入）与像素级对齐。
- **隐私安全与容错**：隐私模糊实现 Fail-Closed 逐级降级（GPU → 软件 CI → CPU 3-pass 盒式模糊 → Display P3 亮度自适应遮挡），全程保留 Display P3 广色域；画布「清空全部」支持 `⌘Z` 完整撤销。
- **截图、OCR、长截图与录屏**：支持剪贴板/文件截图、OCR、滚动长截图（拼接提速最高 195 倍）、MOV/MP4/GIF 录制、暂停/继续与原子化安全导出。
- **多语言与版本形态**：内置 10 种语言本地化资源；Mac App Store 版在编译期通过 `-DDORAZOOM_APP_STORE` 严格隔离 App Sandbox 边界。

### 工程质量门禁
- 313 项自动化单元测试 / 属性测试 / 不变式测试全量通过，零外部 SwiftPM 依赖。
- 17 条可执行架构与隐私不变式规则（`Scripts/audit-architecture-invariants.py`）接入 CI 与 Release 流程。
