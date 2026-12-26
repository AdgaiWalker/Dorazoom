# Changelog

## v1.0.0 — 2026-12-26

DoraZoom 首个统一正式版（macOS 14+ Universal：Apple Silicon & Intel），经 Apple Developer ID 签名与公证，开箱即用。

### 截完之后的三条去路
- **1 秒 · 发给人（`⌘⇧L`）**：在 macOS 应用或浏览器扩展中一键生成隐私优先短链（`https://s.dorazoom.goodloop.si/s/<id>`）并自动复制到剪贴板，默认 7 天后自动销毁，支持随时凭删除令牌撤销。
- **5 分钟 · 给 AI（零 MCP 静默 Skill 自注册 + 原生 CLI）**：打开 `DoraZoom.app` 后自动探测并幂等同步薄壳 `skills/dorazoom/SKILL.md` 与 `~/.local/bin/dorazoom` 软链（覆盖 Claude Code、Codex、Cursor、Antigravity、DeepSeek Harness、Gemini CLI、OpenCode、Windsurf、Shared Agents），零本地常驻端口、零 Node.js 依赖；`⌃2` 圈画（`⏎` 智能语境裁切）与 `⌃6` 区域截图后台自动脱敏写入 `~/.dorazoom/handoff/`（最多保留最近 20 幕），免贴图供本机 AI 直接顺着读。
- **1 个月 · 复盘自己（本地主权时间线）**：仅在主动截屏或圈画时以无锁 POSIX `O_APPEND` 追加至 `~/.personal-context/events.jsonl`（目录 `0700`、文件 `0600`、读取记入 `audit.jsonl`），零后台静默监控、零云端上传；开放写入协议详见 `docs/PERSONAL_CONTEXT_PROTOCOL.md`。

### 核心标注、录制与隐私安全
- **三层零拷贝 120Hz 画布**：静态/实时缩放（`⌃1` / `⌃4`）、原比例圈画（`⌃2`，C¹ 二次贝塞尔笔迹平滑与光学描边光晕）、步骤编号、原生 CJK 文字（`T`）、白板/黑板（`W` / `K`）、休息计时器（`⌃3`）与按需浮现底部微工具条。
- **Fail-Closed 本地隐私脱敏（Display P3 广色域）**：全本地双通道 Vision OCR 识别 6 类常见敏感信息（API Key、JWT、私钥、凭据赋值、邮箱、手机号）并屏蔽 8 类密码管理器，内置 GPU → 软件 CI → Accelerate CPU 模糊 → 实色遮挡多层兜底，绝不向云端上传原始像素。
- **截图、OCR、滚动长截图与录屏**：支持全屏/区域/单窗口录制（`⌃5` / `⌃⇧5` / `⌃⌥5`，可选麦克风、系统音频与摄像头画中画）、剪贴板/文件截图与 OCR（`⌃6` / `⌃⇧6` / `⌃⌥6`）、高速流式滚动长截图（`⌃8` / `⌃⇧8`）。
- **内置原位自动更新、10 语言与浏览器扩展**：官网独立版支持 SHA-256 + `codesign` 严格验签的菜单栏自动更新；内置 10 种语言本地化资源；随版本提供零 `<all_urls>` 权限的 Chrome / Edge MV3 视觉检视扩展（`DoraZoom-Extension-1.0.0.zip`）；Mac App Store 沙盒版通过编译期 `-DDORAZOOM_APP_STORE` 严格隔离沙盒边界。
