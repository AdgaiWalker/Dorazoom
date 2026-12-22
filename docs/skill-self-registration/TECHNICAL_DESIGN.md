# DoraZoom 零 MCP · Skill 自注册与原生 CLI 技术方案

> **架构定位**：Swift 6 + 零外部 SwiftPM 依赖（L10）。将纯数据与协议层收敛在零 AppKit 核心库 `DoraZoomContextCore`，产出无头极速 CLI `Contents/Helpers/dorazoom`（`< 15ms` 冷启、0 GUI 框架链接、0 敏感权限），通过薄壳 `SKILL.md` + `~/.local/bin/dorazoom` 软链服务全部 9 家本机 AI Harness。彻底移除 MCP 服务器与 `127.0.0.1:47831` 本地 HTTP 监听。

---

## 1. 模块拓扑与二进制布局

```mermaid
flowchart TD
    Core["DoraZoomContextCore (纯 Foundation + Darwin + CryptoKit)"]
    Bridge["PasteTapBridge (C Event Tap)"]
    AppCore["ZoomItMacCore (AppKit + ScreenCaptureKit + Vision + SwiftUI)"]
    CLI["dorazoom (独立 CLI -> Contents/Helpers/dorazoom)"]
    App["ZoomIt (GUI 主程序 -> Contents/MacOS/DoraZoom)"]
    Tests["DoraZoomContextCoreTests + ZoomItMacCoreTests"]

    Core --> CLI
    Core --> AppCore
    Bridge --> AppCore
    AppCore --> App
    Core --> Tests
    AppCore --> Tests
```

- **`.app` Bundle Inside-Out 最小权限签名（`Scripts/build-app.sh`）**：
  1. 先签 `Contents/Helpers/dorazoom`（Developer ID + Hardened Runtime `--options runtime --timestamp`，**0 entitlements**；ad-hoc 开发版指定 `--identifier "$BUNDLE_ID.cli"`）；
  2. 再签外层 `DoraZoom.app`（禁止 `--deep`，保公证合规）。
- **Mac App Store 沙箱隔离**：`AppStore/DoraZoomStore.xcodeproj` 不打包 `Contents/Helpers/dorazoom`，`SkillSelfRegistrar` 全部包在 `#if !DORAZOOM_APP_STORE` 下，并由 `Scripts/verify-store-build.sh` 校验 `SkillSelfRegistrar` 符号及 Helper 文件均不存在。

---

## 2. 核心组件设计

### 2.1 零 AppKit 核心库（`Sources/DoraZoomContextCore/`）

| 文件 | 职责 |
| :--- | :--- |
| `ContextVersion.swift` | 通过 Darwin `_NSGetExecutablePath` 解析自身真实路径、`effectiveHomeDirectoryURL`（兼容 `$HOME` 沙箱）与随包 `Info.plist` 版本号 |
| `SecretTextRedactor.swift` | 13 条规则 / 6 分类 Fail-Closed 文本脱敏（PEM/JWT/API Key/Bearer/凭据赋值/邮箱/国际与国内手机号），防代码误报 |
| `PersonalContextModels.swift` | `personal-context/v1` 事件、场景、焦点、习惯与审计模型 |
| `PersonalContextStore.swift` | `0700`/`0600` 权限保障、8 类密码管理器黑名单、单行 `<= 3800B` 无锁 POSIX `O_APPEND` 纯追加写入（绝不做 `rename()` 重写）、`O_CREAT \| O_EXCL` 无 umask 竞态原子写入、宽松解析外部 Path A 写入、读时防御性脱敏、`audit.jsonl` 留痕 |
| `MCPHandoffStore.swift` | `~/.dorazoom/handoff/`（`0700`/`0600`）20 张环形 PNG 缓冲池、PNG 魔数/尺寸校验、最新与按 ID 读取 |
| `TimelineAnalyzer.swift` | 5 分钟 Episode 聚类、`Scene Flow`、`±15s` 跨模态对齐、读前 Zero-Oracle 脱敏过滤、`TimelineArtifactState` 沙箱化路径解析（活文件返绝对 PNG 路径、过期文件标 `(expired ...)`、拒绝路径穿越） |
| `SkillSelfRegistrar.swift` | 9 家 AI Harness 锚点探测（含 DeepSeek Harness `~/.dsh/skills`）+ `DORAZOOM_SKILL_DIRS`、5 道运行路径护栏、SHA-256 指纹幂等原子写入、用户手改文件/目录软链 0 覆盖保护、`~/.local/bin/dorazoom` 原子软链与冲突保护、一键零残留反注册 |
| `SkillGuideRenderer.swift` | `dorazoom skill` 单屏实时手册（`<= 4000` 字符 / `< 1,000 tokens`，仅报计数不泄原文，末尾带 `[dorazoom:skill] end of guide` 哨兵） |

### 2.2 `⌃4` 区域截图自动脱敏交接管线（`SecretRedactionScanner.swift` & `ModeCoordinator.swift`）

解决 7 天实测中占 **`83.8%`** 的 `snip.copy` 未写交接池盲区，同时严格遵守 Fail-Closed 与 Display P3 原则：

1. **剪贴板零延迟**：`SnipController` 仍同步将原图写入剪贴板（`⌘V` 零等待）。
2. **后台单 Handler 双通道 Vision 扫描**：`ModeCoordinator.recordSnipPersonalContext` 先过滤 `rememberAppHabits` 与密码管理器黑名单，再在 `Task.detached` 中调用 `SecretRedactionScanner.recognizeWordBoxesAndSecrets(in:contentSize:includeSecretScan:)`：
   - 同一 `VNImageRequestHandler` 内并行执行 `tokenRequest`（`usesLanguageCorrection = true` 保 CJK 小字召回）与 `secretRequest`（`usesLanguageCorrection = false` 保 API Key 逐字符精度），取两路敏感框并集；
   - 若 Vision 执行抛错，返回 `scanSucceeded = false`，**Fail-Closed 跳过 PNG 落盘**（绝不写未经扫描的原始像素）。
3. **Fail-Closed Display P3 物理涂黑**：`SecretRedactionScanner.redactImageForHandoff(_:secretRects:contentSize:)`:
   - `secretRects.isEmpty` 时零拷贝直接返回原图；
   - 否则以 `SharedGPUContext.preferredColorSpace(for: image)`（保留 Display P3）建 `CGContext`，翻转至 top-left 坐标系并在每个敏感框内填充不透明纯黑；若 `CGContext` 或 `makeImage()` 失败返回 `nil`（**Fail-Closed，绝不吐出未打码原图**）。
4. **原子交接与关联**：将安全 `CGImage` 写入 `MCPHandoffSpool`（`0700`/`0600`），并把 `written?.metadata.imageFile` 与 `visualPrivacyCount` 写入 `PersonalContextStore.append(...)`。

### 2.3 宿主探测矩阵（9 家锚点 + 自定义环境变量）

| 宿主生态 | 探测锚点（必须已存在） | 目标写入路径 |
| :--- | :--- | :--- |
| Shared Agents | `~/.agents` | `~/.agents/skills/dorazoom/SKILL.md` |
| Claude Code | `~/.claude` | `~/.claude/skills/dorazoom/SKILL.md` |
| Codex | `~/.codex` | `~/.codex/skills/dorazoom/SKILL.md` |
| Cursor | `~/.cursor` | `~/.cursor/skills/dorazoom/SKILL.md` |
| Antigravity | `~/.gemini/config` | `~/.gemini/config/skills/dorazoom/SKILL.md` |
| Gemini CLI | `~/.gemini/skills` | `~/.gemini/skills/dorazoom/SKILL.md` |
| OpenCode | `~/.config/opencode` | `~/.config/opencode/skills/dorazoom/SKILL.md` |
| Windsurf | `~/.windsurf` | `~/.windsurf/skills/dorazoom/SKILL.md` |
| **DeepSeek Harness** | **`~/.dsh`** | **`~/.dsh/skills/dorazoom/SKILL.md`** |
| 自定义扩展 | `DORAZOOM_SKILL_DIRS` | `<dir>/dorazoom/SKILL.md` |

### 2.4 极简 CLI 命令契约（`Sources/DoraZoomCLI/main.swift`）

| 命令 | 职责 | 审计留痕 |
| :--- | :--- | :--- |
| `dorazoom skill` | 打印单屏实时手册 + 本地状态计数 + 结束哨兵（传多余参数退出 `2`） | 否（零原文） |
| `dorazoom latest [--json]` | 最新自动脱敏截图（`⌃2` / `⌃4`）元数据、绝对 PNG 路径、脱敏 `Emphasized Focus` 与 `Context` | 是（`cli.latest`） |
| `dorazoom timeline [--minutes N] [--limit N] [--app <id>] [--modality M] [--query Q] [--raw-events] [--json]` | 5 分钟 Episode 聚类、跨模态 `±15s` 对齐、活文件绝对 PNG 路径 / 过期死链 `(expired ...)` 标注、读时脱敏与 Zero-Oracle | 是（`cli.timeline`） |
| `dorazoom doctor [--json]` | 检查版本、CLI 路径、`0700`/`0600` 权限、事件/脱敏/读取统计、软链冲突与 9 家宿主 Skill 状态 | 否 |
| `dorazoom skills sync\|status\|uninstall [--json]` | 手动同步、查看或一键零残留反注册托管 Skill 与软链 | 否 |
| `dorazoom --version` / `--help` | 打印版本或精简帮助（非法子命令/参数退出 `2`） | 否 |

---

## 3. 开放协议与外部扩展（零耦合）

外部本地产品（如未来独立语音工具）无需任何 HTTP 服务、SDK 或代码耦合，按 [docs/PERSONAL_CONTEXT_PROTOCOL.md](../PERSONAL_CONTEXT_PROTOCOL.md) 通过单次 POSIX `O_APPEND`（`<= 3800B`，`0600`）向 `~/.personal-context/events.jsonl` 追加 `personal-context/v1` 事件，即可在 `dorazoom timeline` 中自动与屏幕截图按 `±15s` 跨模态对齐。
