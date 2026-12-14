# Changelog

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
