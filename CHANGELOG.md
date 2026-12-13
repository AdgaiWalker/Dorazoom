# Changelog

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
