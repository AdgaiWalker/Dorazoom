# DoraZoom

[![CI](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml/badge.svg)](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/AdgaiWalker/Dorazoom)](https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black)](Package.swift)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

DoraZoom 是面向 macOS 14+ 的原生菜单栏屏幕缩放、圈画标注、截图 OCR、滚动长截图与教学录屏工具（Swift 6 + AppKit，零外部 SwiftPM 依赖）。

- 官网与在线体验：[dorazoom.iwalk.pro](https://dorazoom.iwalk.pro/)
- 法律与支持：[隐私政策](https://dorazoom.iwalk.pro/privacy/) · [使用条款](https://dorazoom.iwalk.pro/terms/) · [技术支持](https://dorazoom.iwalk.pro/support/)

## 下载与安装（v1.0.0 首版免费）

**DoraZoom v1.0.0 免费提供已编译好的 macOS Universal 应用包（同时支持 Apple Silicon 与 Intel），无需自行编译：**

1. 前往 [Releases v1.0.0](https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0) 下载 **`DoraZoom-1.0.0-macOS.dmg`**（或便携压缩包 `DoraZoom-1.0.0-macOS.zip`）。
2. 双击打开 `.dmg`，将 **`DoraZoom.app`** 拖入 **`Applications`** 文件夹即可使用。
3. 如首次打开遇到 macOS Gatekeeper 未识别开发者提示，可在终端执行一次：
   ```zsh
   xattr -dr com.apple.quarantine /Applications/DoraZoom.app
   ```

## 核心特性

- **极简四卡片快捷面板**：直达静态缩放（`⌃1`）、原比例圈画（`⌃2`）、录屏（`⌃5`）与截图（`⌃6`），录制控制内联完成，权限引导集中于设置页。
- **三层零拷贝画布**：硬件合成底图（`IOSurface` / `contentsRect`）+ 矢量标注层 + O(1) 光标指示，支持白板（`W`）、黑板（`K`）与原生中文/日文/韩文输入法文字标注（`T`）。
- **Fail-Closed 隐私模糊与容错**：模糊遮挡内置 GPU → 软件 CI → CPU 盒式模糊 → 亮度自适应实色遮罩多层兜底，全程保留 Display P3 广色域；「清空画布」支持 `⌘Z` 完整撤销。
- **高效截图与录制**：剪贴板/文件截图、OCR 识字、滚动长截图（拼接提速最高 195 倍）、MOV/MP4/GIF 录制与原子化安全导出。
- **多语言支持**：内置简体中文、繁體中文、English、日本語、한국어、Deutsch、Français、Español、Português (BR) 等 10 种语言。

## 常用快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌃1` / `⌃4` | 静态缩放 / 实时缩放（滚轮或 `⌥↑/↓` 调倍率，`Esc` 或右键退出） |
| `⌃2` | 原比例屏幕圈画（画布内按 `T` 文字、`W` 白板、`K` 黑板、`⌘Z` 撤销） |
| `⌃3` | 休息倒计时 |
| `⌃5` / `⌃⇧5` / `⌃⌥5` | 录制全屏 / 录制区域 / 录制鼠标所在窗口 |
| `⌃6` / `⌃⇧6` / `⌃⌥6` | 截图到剪贴板 / 保存到文件 / OCR 识别到剪贴板 |
| `⌃8` / `⌃⇧8` | 滚动长截图到剪贴板 / 保存到文件 |

## 从源码构建与验证

环境要求：macOS 14+、Swift 6.0+（Xcode 16+）。

```sh
HOME="$PWD/.spm_home" swift test --disable-sandbox
.build/debug/ZoomItMacSelfTest
python3 Scripts/audit-architecture-invariants.py
python3 Scripts/audit-appkit-localization.py Sources/ZoomItMacCore
Scripts/verify-test-boundary.sh
Scripts/verify-localization.sh
```

## 版本形态

- **日常直装版**：`com.duola.dorazoom`（`Scripts/build-app.sh release`）
- **隔离开发版**：`com.duola.dorazoom.dev`（`Scripts/build-app.sh debug`，独立 TCC 权限记录）
- **Mac App Store 版**：`AppStore/DoraZoomStore.xcodeproj`（`-DDORAZOOM_APP_STORE`，App Sandbox）

基于 Microsoft Sysinternals ZoomIt for Mac 上游源码改造，遵循 [MIT License](LICENSE)。
