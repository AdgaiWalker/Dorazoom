# Changelog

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
