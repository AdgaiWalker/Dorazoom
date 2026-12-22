# DoraZoom

**有些想法，圈一下就懂。** — *A little mark. A clearer idea.*

[![CI](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml/badge.svg)](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/AdgaiWalker/Dorazoom)](https://github.com/AdgaiWalker/Dorazoom/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black)](Package.swift)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

<p align="center">
  <img src="website/dist/assets/ai-result.png" alt="DoraZoom — 圈出重点、本地脱敏、一键智能裁切交给 AI" width="100%">
</p>

DoraZoom 是面向 macOS 14+ 的原生菜单栏屏幕缩放、圈画标注、本地隐私脱敏、截图 OCR、滚动长截图与教学录屏工具（Swift 6 + AppKit，零外部 SwiftPM 依赖）。

- 官网与实时体验：[dorazoom.goodloop.si](https://dorazoom.goodloop.si/)
- 法律与支持：[隐私政策](https://dorazoom.goodloop.si/privacy/) · [使用条款](https://dorazoom.goodloop.si/terms/) · [技术支持](https://dorazoom.goodloop.si/support/)

## 一步完成 AI 视觉协作

不必写半屏位置描述，也不用担心截图泄露密钥或账号：

1. **`⌃2` 随手圈画**：在当前屏幕上直接用圈、箭头、数字步骤标出想改的地方，无需切窗口。
2. **`D` 本地自动脱敏**：全本地 Vision OCR 自动识别并遮盖 API Key、Token、邮箱、手机号等敏感信息（Fail-Closed 多层模糊兜底，绝不上传云端）。
3. **`⏎` 智能裁切并复制给 AI**：自动按标注区域智能扩边裁切并写入剪贴板，同时原子写入本地交接目录（`~/.dorazoom/handoff/`，支持 `⌃2` 标注与 `⌃4` 自动脱敏区域截图），`⌘V` 直接粘贴或由本机 AI Agent 直接读取。
4. **`⌘⇧L` 一键分享链接**：生成 7 天后自动销毁的隐私优先分享链接（`https://s.dorazoom.iwalk.pro/s/<id>`）并自动复制到剪贴板。

## 免费下载与安装

DoraZoom v1.5.0 支持 macOS 14 及以上版本。Apple Silicon 和 Intel Mac 共用同一个经 Apple 公证的 Universal 安装包。

### 方式一：Homebrew Cask（推荐）

```sh
brew install --cask AdgaiWalker/tap/dorazoom
```

### 方式二：直接下载 Universal 安装包与浏览器扩展

1. 下载 [DMG 安装包](https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.5.0/DoraZoom-1.5.0-macOS.dmg)、[ZIP 压缩包](https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.5.0/DoraZoom-1.5.0-macOS.zip) 或 [Chrome / Edge 扩展包（ZIP）](https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.5.0/DoraZoom-Extension-1.5.0.zip)。
2. 打开 DMG 或解压 ZIP，把 `DoraZoom.app` 拖进“应用程序”文件夹。
3. 从菜单栏打开 DoraZoom，按需开启屏幕录制权限（可核对[发布页的 SHA-256 校验值](https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.5.0/SHA256SUMS.txt)）。

[查看 v1.5.0 更新说明](https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.5.0)

### 接入本机 AI Agent（零配置 Skill 自注册 + 原生 CLI）

打开 `DoraZoom.app` 后会自动向本机已安装的 AI Harness（Claude Code、Codex、Cursor、Antigravity、DeepSeek Harness、Gemini CLI、OpenCode、Windsurf、Shared Agents）静默写入薄壳 `skills/dorazoom/SKILL.md` 并建立 `~/.local/bin/dorazoom` 软链，无需配置 MCP、无需安装 Node.js 或常驻本地端口：

```sh
dorazoom skill          # 打印当前版本实时用法与本地存储健康状态
dorazoom latest --json  # 读取最新自动脱敏截图路径与视觉焦点
dorazoom timeline       # 按 5 分钟工作流聚类查看近期截图与操作时间线
dorazoom doctor         # 核验权限（0700/0600）、软链与 Skill 同步状态
```

本地 `~/.personal-context/events.jsonl`（权限 `0600`，单行 `<= 3800B` 无锁 `O_APPEND` 追加，所有读取留痕于 `audit.jsonl`）采用开放协议，语音或其他独立本地工具的接入规范见 [docs/PERSONAL_CONTEXT_PROTOCOL.md](docs/PERSONAL_CONTEXT_PROTOCOL.md)。

## 核心特性

- **极简四卡片快捷面板**：直达静态缩放（`⌃1`）、原比例圈画（`⌃2`）、录屏（`⌃5`）与截图（`⌃6`），录制控制内联完成，权限引导集中于设置页。
- **三层零拷贝画布**：硬件合成底图（`IOSurface` / `contentsRect`）+ 矢量标注层 + O(1) 光标指示，支持步骤序号标注、白板（`W`）、黑板（`K`）与原生中文/日文/韩文输入法文字标注（`T`）。
- **Fail-Closed 隐私模糊与容错**：模糊遮挡内置 GPU → 软件 CI → CPU 盒式模糊 → 亮度自适应实色遮罩多层兜底，全程保留 Display P3 广色域；「清空画布」支持 `⌘Z` 完整撤销。
- **高效截图与录制**：剪贴板/文件截图、OCR 识字、滚动长截图（拼接提速最高 195 倍）、MOV/MP4/GIF 录制与原子化安全导出。
- **Chrome / Edge 网页视觉检视扩展（`extension/`）**：配套轻量浏览器扩展，可在网页端快速定位元素与视觉标注，无缝衔接桌面工作流。
- **多语言支持**：内置简体中文、繁體中文、English、日本語、한국어、Deutsch、Français、Español、Português (BR) 等 10 种语言。

## 常用快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌃1` / `⌃4` | 静态缩放 / 实时缩放（滚轮或 `⌥↑/↓` 调倍率，`Esc` 或右键退出） |
| `⌃2` | 原比例屏幕圈画（画布内按 `D` 本地脱敏、`⏎` 智能裁切复制、`⌘⇧L` 一键分享链接、`T` 文字、`W` 白板、`K` 黑板、`⌘Z` 撤销） |
| `⌃3` | 休息倒计时 |
| `⌃5` / `⌃⇧5` / `⌃⌥5` | 录制全屏 / 录制区域 / 录制鼠标所在窗口 |
| `⌃6` / `⌃⇧6` / `⌃⌥6` | 截图到剪贴板 / 保存到文件 / OCR 识别到剪贴板 |
| `⌃8` / `⌃⇧8` | 滚动长截图到剪贴板 / 保存到文件 |

**单独录制窗口**时，将指针移到目标应用窗口上，按 `⌃⌥5`，在录制检查页确认应用名称。再次按快捷键即可停止。窗口录制只采集选中的窗口画面，不会加入桌面圈画层。需要录下桌面标注时，请选择全屏或区域录制。

可以在“设置 → 快捷键”里单独更改窗口录制按键。升级时如果 `⌃⌥5` 已用于其他功能，原来的设置会保留。

## 从源码构建与验证

环境要求：macOS 14+、Swift 6.0+（Xcode 16+）。

```sh
HOME="$PWD/.spm_home" swift test --disable-sandbox
.build/debug/ZoomItMacSelfTest
python3 Scripts/audit-architecture-invariants.py
python3 Scripts/audit-appkit-localization.py Sources/ZoomItMacCore
Scripts/verify-test-boundary.sh
Scripts/verify-localization.sh
python3 Scripts/verify-release-metadata.py
```

## 版本形态

- **日常直装版**：`com.duola.dorazoom`（`Scripts/build-app.sh release`）
- **隔离开发版**：`com.duola.dorazoom.dev`（`Scripts/build-app.sh debug`，独立 TCC 权限记录）
- **Mac App Store 版**：`AppStore/DoraZoomStore.xcodeproj`（`-DDORAZOOM_APP_STORE`，App Sandbox）

基于 Microsoft Sysinternals ZoomIt for Mac 上游源码改造，遵循 [MIT License](LICENSE)。
