# DoraZoom

[![CI](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml/badge.svg)](https://github.com/AdgaiWalker/Dorazoom/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/AdgaiWalker/Dorazoom)](https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black)](Package.swift)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

DoraZoom 是面向 macOS 14+ 的屏幕讲解与标注工具，目标是尽量还原 Windows ZoomIt 的高频体验：快速缩放、圈画、白板/黑板、截图到剪贴板、OCR、录屏、摄像头画中画和滚动长截图。

- 官网与在线圈画体验：[https://dorazoom.iwalk.pro/](https://dorazoom.iwalk.pro/)（源码与静态站点说明见 [website/README.md](website/README.md)）
- 法律与支持页面：[隐私政策](https://dorazoom.iwalk.pro/privacy/) · [使用条款](https://dorazoom.iwalk.pro/terms/) · [技术支持](https://dorazoom.iwalk.pro/support/)

本项目基于 Microsoft Sysinternals ZoomIt for Mac 官方源码改造，锁定上游提交为 `b03e43da91cd84eeb8f691fa65095e0304c3e660`。上游 MIT 许可证与归属保留在仓库中（见 [LICENSE](LICENSE)）；DoraZoom 的产品裁决以 [PRD.md](PRD.md) 为准。

## 当前交付状态

DoraZoom `1.0.0`（build 6）已上传并提交 Mac App Store 审核。当前设置为审核通过后手动发布；正式上架时间以 Apple 审核结果为准。对应的 GitHub 正式版本为 [v1.0.0](https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.0.0)。

- Phase 1–6 的自动化证明已完成。
- 最新全量本地模拟 XCTest 为 279 项（零外部 SwiftPM 依赖）；功能覆盖表 `gaps == []`。
- 自动化测试全部走模拟层/测试替身：不碰真实 TCC、全局键盘、真实屏幕、麦克风、摄像头、真实剪贴板、真实目标 App 或真实用户输出文件；这里的“模拟器”指 DoraZoom 进程内模拟边界，不是 iOS Simulator。
- 非侵入交付门禁已收敛到 `Scripts/verify-delivery.sh`；CI 安全检查已接入 [.github/workflows/ci.yml](.github/workflows/ci.yml)。
- 本地可生成 `.build/DoraZoom Dev.app`、`.build/DoraZoom.app` 和 `.build/DoraZoom.zip`；这不代表真实系统体验已经验收。
- Phase 7 本地模拟验收已通过：模拟测试、测试替身、确定性事件回放、产物元数据和验收记录校验全部 PASS；记录见 [ACCEPTANCE.md](ACCEPTANCE.md)。真实输入法、缩放手感、双粘贴、声音和播放器仍需用户可见的真机验收。

## 产品身份

| 用途 | App | Bundle ID | Display Name | 说明 |
| --- | --- | --- | --- | --- |
| 日常版 | `.build/DoraZoom.app` | `com.duola.dorazoom` | `DoraZoom` | 用于本地模拟验收和日常使用 |
| 开发版 | `.build/DoraZoom Dev.app` | `com.duola.dorazoom.dev` | `DoraZoom (Dev)` | 用于隔离调试，不占用日常版权限条目 |

不要把 ad-hoc 或调试构建伪装成日常版 Bundle ID。macOS 权限记录与 Bundle ID、签名要求相关，混用会让系统设置里看似已授权、实际不可用。

## 功能范围

- `Control+1`：静态缩放。
- `Control+2`：原比例绘画。
- `Control+3`：休息计时器。
- `Control+4`：实时缩放。
- `Control+5`：录制全屏。
- `Control+Shift+5`：录制区域。
- `Control+Option+5`：录制鼠标所在窗口。
- `Control+6`：截图到剪贴板。
- `Control+Shift+6`：截图保存到文件。
- `Control+Option+6`：OCR 到剪贴板。
- `Control+7`：DemoType。
- `Control+8`：滚动长截图到剪贴板。
- `Control+Shift+8`：滚动长截图保存到文件。
- 绘画工具：自由画笔、直线、矩形、椭圆、箭头、高亮、模糊、实色遮挡、编号标记、撤销、擦除、文字。
- 文字：先进入绘画状态，再按 `T` 或 `Shift+T` 开始文字标注；编辑由 AppKit 原生文本系统处理，支持中日韩组合输入、候选窗口、大小写/输入源切换、选择、删除与 `Command+A/C/X/V/Z`。`Esc` 先交给未提交的输入法组合，再退出文字编辑。
- 白板/黑板：`W` 进入白板，`K` 进入黑板；白色/黑色画笔保留但无默认快捷键。
- 粘贴：`Command+V` 永远原生；获得“辅助功能/发送按键”权限后，`Control+V` 只在 DoraZoom 截图仍在剪贴板时临时转换为粘贴。文字编辑期间临时释放 `Control+V`，结束编辑后若同一截图仍有效再恢复转换。
- 录制：默认 MOV/H.264/AAC；MP4 保留；GIF 保留独立 ImageIO 管线。
- 实时缩放：移动鼠标平移视口；鼠标滚轮采用约 6% 的比例步进，触控板采用低增益连续调整，`Option+↑/↓` 也可调整倍率；到 `100%` 保持当前模式，仅由 `Esc`、右键或再次按 `Control+4` 退出。
- 录制安全：开始前预检可直接选择系统声音和麦克风，并支持暂停/继续、2 秒分片策略、未完成结果恢复，以及默认关闭的点击/快捷键显示。
- 录后结果：日常路径只显示预览、裁剪、音量、导出和访达入口；拼接、删除与转场位于高级编辑器。
- 菜单：状态和核心动作位于一级；全景、DemoType、休息倒计时和高级编辑统一位于“更多功能”。

### 快捷操作提示

- 白板和黑板不是全局快捷键：先按 `Control+1`、`Control+2` 或 `Control+4` 进入可绘画画布，再按 `W` / `K` 切换。
- 文字同样不是全局 `Control+T`：进入画布后单按 `T`，点击位置并输入；再次点击可提交上一段并开始下一段。
- 实时缩放用 `Control+4` 进入，移动鼠标平移，滚轮/触控板或 `Option+↑/↓` 调倍率；`Esc`、右键或再次按 `Control+4` 退出。
- 截图后可直接 `Command+V`；满足权限与剪贴板武装条件时也可反复使用 `Control+V`。

## 构建与验证

环境要求：macOS 14+、Swift 6.0+（Xcode 16+），项目零第三方 SwiftPM 运行时依赖。

常规开发验证（GitHub Actions [.github/workflows/ci.yml](.github/workflows/ci.yml) 也会在 `macos-15` 上自动执行其中的非签名检查、测试与 ad-hoc 开发包校验）：

```sh
swift build
swift test
.build/debug/ZoomItMacSelfTest
Scripts/verify-test-boundary.sh
```

交付前非侵入门禁（构建日常签名版需要本机配置有效的 macOS 代码签名证书）：

```sh
Scripts/verify-delivery.sh
```

该脚本会构建、测试、运行官方 self-test、审计 SwiftPM 依赖、校验 `.build` 根目录 App 白名单、构建开发版与日常版、验签、打 zip、拒绝旧 `ZoomIt.zip` 残留、解包后再次验签、输出源码量和包体快照，并运行 `git diff --check`。

脚本不会安装 App 到 `/Applications`，不会请求系统权限，不会启动全局快捷键监听，不会重置 TCC。

本地模拟验收推荐只记这个入口：

```sh
Scripts/phase7-preflight.sh
```

它会先跑完整交付门禁，再验证本地模拟验收记录；它不会安装、启动或申请权限。

如需查看本地模拟验收记录草稿，可以运行：

```sh
Scripts/phase7-acceptance-draft.sh
```

它只把本地模拟验收记录打印到终端，不会修改 `ACCEPTANCE.md`，也不会声称真实系统权限、真实剪贴板或真实播放器已经通过。

验收记录可运行：

```sh
Scripts/verify-acceptance-record.sh ACCEPTANCE.md
```

该脚本只检查验收记录是否还有空白结果，不会启动 App 或触碰真实系统权限。

如需排查旧安装包，可单独运行：

```sh
Scripts/audit-install-surface.sh
```

该脚本只读 `/Applications` 下的明确候选 App 身份，用来发现旧 `ZoomIt.app`、旧 `DoraZoom (Dev).app` 或错误 Bundle ID；它不会删除、覆盖、启动或申请权限。

### 面向测试者的内测包

真正发给其他 Mac 用户时，使用 Developer ID + notarization，不要把 ad-hoc 或 Apple Development 构建当作正式内测包。先在本机安装 `Developer ID Application` 证书，并为 `notarytool` 建立钥匙串 profile，然后运行：

```sh
ZOOMIT_VERSION=0.1.0 \
ZOOMIT_NOTARY_PROFILE=dorazoom-notary \
Scripts/release-internal.sh
```

也可以显式指定签名身份：

```sh
ZOOMIT_VERSION=0.1.0 \
ZOOMIT_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
ZOOMIT_NOTARY_PROFILE=dorazoom-notary \
Scripts/release-internal.sh
```

脚本会运行 release 构建、创建 DMG/ZIP、提交 Apple notarization、staple ticket，并用 `spctl` 做 Gatekeeper 校验。产物位于 `.build/internal-release/`；脚本不会安装、启动 App 或申请 TCC 权限。

## 运行与本地模拟验收

当前完成条件全部走本地模拟：

1. 运行 `Scripts/phase7-preflight.sh`，确认交付门禁和本地模拟验收记录通过。
2. 运行 `Scripts/verify-acceptance-record.sh ACCEPTANCE.md`，确认记录没有空白验收单元格。
3. 不把模拟验收写成真实系统权限、真实全局输入或真实外部播放器验收。

如果以后要面向他人分发或真实日常试用，再单独建立真实设备验收目标。

## 重要文档

- [PRD.md](PRD.md)：产品需求与验收标准。
- [ARCHITECTURE.md](ARCHITECTURE.md)：技术架构与边界。
- [GOAL.md](GOAL.md)：阶段目标、边界和剩余工作。
- [VALIDATION.md](VALIDATION.md)：自动化与交付门禁证据。
- [ACCEPTANCE.md](ACCEPTANCE.md)：Phase 7 本地模拟验收记录。
- [CHANGELOG.md](CHANGELOG.md)：版本变更记录。
- [SECURITY.md](SECURITY.md)：安全披露说明。
- [docs/operations/README.md](docs/operations/README.md)：发布、运营、设计审查和阶段执行计划。
- [website/README.md](website/README.md)：官网源码、交互说明与部署方式。
