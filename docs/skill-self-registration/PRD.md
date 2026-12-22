# DoraZoom 最小 MVP 产品需求文档（零 MCP · 三支柱极简版）

> **文档状态**：`CONFIRMED MINIMAL MVP (2026-12-22)`  
> **架构裁决**：彻底砍除整套 MCP 协议栈与 `127.0.0.1:47831` 本地 HTTP 服务（净减 ~4,700 行），收敛为 **原生交互 + 高信号意图采集 + 多 Harness 静默自发现（薄壳 `SKILL.md` + `~/.local/bin/dorazoom` 软链 + 极简 4 命令原生 CLI）**。  
> **关联文档**：[PERSONAL_CONTEXT_PROTOCOL.md](../PERSONAL_CONTEXT_PROTOCOL.md) · [TECHNICAL_DESIGN.md](TECHNICAL_DESIGN.md) · [ACCEPTANCE_REPORT.md](ACCEPTANCE_REPORT.md)

---

## 1. 三支柱产品形态（只留必要）

1. **支柱一：无感原生交互（已有核心）**
   - `⌃1` 屏幕缩放、`⌃2` 屏幕直画圈选/箭头/编号/打码、`⌃4` 极速区域截图，全部保持原有原生低摩擦手感与零弹窗原则。
2. **支柱二：最小高信号意图采集（修补 83.8% 真实截图盲区）**
   - 仅在用户主动触发的视觉动作上落盘：`⌃2` 标注提交（`annotate.copy_to_ai` / `annotate.share_link` / `annotate.exit_with_drawings`）与 **`⌃4` 区域截图（`snip.copy` / `snip.save`）**。
   - **剪贴板零延迟 + AI 副本 Fail-Closed 自动脱敏**：`⌃4` 截图时，用户剪贴板瞬间拿到原图不等待；后台异步检查密码管理器黑名单，对视觉识别出的 API Key / 邮箱 / 手机等敏感区域在 Display P3 色彩空间物理涂黑（任一步失败则 Fail-Closed 不落盘），再原子写入 `~/.dorazoom/handoff/`（`0700`/`0600`，20 张环形池）并把 `artifact_ref` 关联到 `~/.personal-context/events.jsonl`（`0600`，单行 `<= 3800B` 无锁 `O_APPEND` 纯追加）。
   - **为未来独立语音产品留好开放接口**：详见 [docs/PERSONAL_CONTEXT_PROTOCOL.md](../PERSONAL_CONTEXT_PROTOCOL.md)（`< 80` 行纯 POSIX `O_APPEND` 协议，零代码/零 UI/零端口耦合）。
3. **支柱三：多 AI Harness 静默自发现 + 极简 4 命令原生 CLI**
   - 打开 `DoraZoom.app` 时后台静默探测本机已安装的 **9 家 AI Harness 锚点**（含 **DeepSeek Harness `~/.dsh/skills`**、Claude Code、Codex、Cursor、Antigravity、Gemini CLI、OpenCode、Windsurf、Shared Agents，外加 `DORAZOOM_SKILL_DIRS`），仅对已存在锚点原子写入薄壳 `skills/dorazoom/SKILL.md` 并维护 `~/.local/bin/dorazoom` 软链。
   - CLI 仅保留 4 个日常高频命令（外加维护/自检）：
     - `dorazoom skill`：单屏实时手册（`< 1,000 tokens`，含状态计数与结束哨兵 `[dorazoom:skill] end of guide`，零子主题分支）。
     - `dorazoom latest [--json]`：最新自动脱敏截图（覆盖 `⌃2` 与 `⌃4`）绝对 PNG 路径与脱敏视觉焦点。
     - `dorazoom timeline [--minutes N] [--limit N] [--app <id>] [--modality M] [--query Q] [--raw-events] [--json]`：5 分钟 Episode 聚类 + 跨模态 `±15s` 对齐 + **活文件绝对 PNG 路径 / 过期死链显式 `(expired ...)` 降级**。
     - `dorazoom doctor [--json]` & `dorazoom skills sync|status|uninstall [--json]`：权限/软链/注册态自检与一键零残留反注册。

---

## 2. 本机原始素材实证依据（2026-12-22 真实采样）

> 以下全部来自本机真实文件系统元数据（不采集、不输出任何个人原文内容）。

### 2.1 本机多 AI Harness 拥挤度实测（8 家已装，含 DeepSeek Harness）

| AI Harness | 探测锚点 | 本机已装 Skill 数 | 易混淆竞品 Skill |
| :--- | :--- | :---: | :--- |
| Claude Code | `~/.claude` | **69** | `ego-browser`、`agent-browser`、`orca-computer-use` |
| DeepSeek Harness | `~/.dsh` | **58** | 系统/通用工作流技能（**新增原生支持**） |
| Shared Agents | `~/.agents` | **46** | `rex`、`use-x-chat` |
| Antigravity | `~/.gemini/config` | **45** | `ego-browser`、`chatcut-visual-analysis` |
| Codex | `~/.codex` | **22** | `orca-cli`、`public-presence-check` |
| Gemini CLI | `~/.gemini/skills` | **9** | 跨工具软链技能（仅该目录本身已存在时写入） |
| Cursor | `~/.cursor` | **6** | 局部开发技能 |
| OpenCode | `~/.config/opencode` | **6** | 局部开发技能 |
| Windsurf | `~/.windsurf` | 未安装（绝不创建） | — |

### 2.2 本机 7 天真实使用分布（`2026-12-15` ~ `2026-12-22`）

- **`~/.personal-context/events.jsonl`**：`197` 条事件，`213,941 B`（约 `30.6 KB/天` → 纯追加一整年仅 `~11 MB`），权限 `0600`；累计脱敏 `26` 处；`audit.jsonl` 读取留痕 `6` 次。
- **真实动作占比**：`snip.copy` **`165` 次（`83.8%`）**、`annotate.exit_with_drawings` `22` 次（`11.2%`）、`annotate.copy_to_ai` `9` 次（`4.6%`）、`annotate.share_link` `1` 次（`0.5%`）。
- **`~/.dorazoom/handoff/`**：`20` 张 PNG 满载（`7.12 MB`，**`100%` 来自 `macos`，`0` 条来自浏览器扩展**）；历史 `10` 条带 `artifact_ref` 的事件中已出现 **`1` 条过期死链**。

---

## 3. 薄壳 `SKILL.md` 路由契约（抗 45–69 技能拥挤）

- **正触发边界**：用户提及刚刚在 macOS 用 DoraZoom 截的图、框选截图、红圈/箭头/编号/OCR 或多张截图排查顺序（中英文双语触发词：`"看我刚才截的图"`、`"看我圈的地方"`、`"刚才那张截图"`、`"还原一下我刚才截的几张图/操作顺序"`、`"check what I just circled/snipped"`、`"DoraZoom"`）。
- **硬负边界（绝不误触）**：要求 Agent 打开浏览器去截网页、分析任意本地视频文件、或编辑代码里的截图模块源码；零提及 MCP 或尚未落地的语音功能。
- **极简 Shell 穿透**：执行 `command -v dorazoom >/dev/null 2>&1 && dorazoom skill || <abs-helper-path> skill`，在非登录 `env -i PATH=/usr/bin:/bin` 环境中 100% 命中。

---

## 4. 明确砍掉清单（Anti-Scope Kill List）

以下能力经第一性原理评审后**全部坚决砍除或延后**，不做过度工程：

| 砍除项 | 砍除理由 |
| :--- | :--- |
| **整套 MCP 栈 + 本地 `47831` HTTP 服务**（`NativeMCPServer`、`LocalHTTPIngestServer`、`mcp/dorazoom-mcp.mjs`、`Scripts/verify-mcp.mjs`、`dorazoom mcp`） | 已有薄壳 `SKILL.md` + `~/.local/bin/dorazoom` 原生 CLI 贯通全部 9 家 Harness，7 天实测扩展写入为 `0`；砍掉后直接减负 ~4,700 行、零常驻监听端口、零 Node.js 依赖 |
| **`dorazoom captures list/get/clear` 与 `dorazoom skill protocol\|mcp\|doctor` 多主题分支** | `latest` + `timeline` + 单屏 `skill` 已覆盖 100% Agent 工作流，减少模型工具选择熵 |
| **`events.jsonl` 30 天 `rename()` 重写清理** | 重写换 inode 会与未来独立语音进程的锁无关 `O_APPEND` 并发竞态丢数据；实测 `~30.6 KB/天` 仅 `~11 MB/年`，保持严格纯追加最稳健 |
| **`recording.completed` 录屏时间线写入、Token 自动折叠摘要器** | 真实需求尚未验证，先用真机日常使用与实测数据驱动后续迭代 |
| **端侧本地大模型、后台常驻截屏监控、静默改写 IDE 共享配置、启动弹窗** | 永久架构红线 |
| **`v1.5.0` 正式对外发版与官网改版** | 已完成本机直装实测，按需随时推进对外发版 |

---

## 5. 真机即装即用与实证验收标准

不设人为漫长等待期，Developer ID 签名版直接安装至 `/Applications/DoraZoom.app` 投入日常使用，并以四组可复现真实实测数据作为交付门槛（全部实测结果见 [ACCEPTANCE_REPORT.md](ACCEPTANCE_REPORT.md)）：
1. **本机实装与零打扰同步**：`/Applications/DoraZoom.app` 后台静默启动零抢焦点，8 家已装 AI Harness（含 DeepSeek Harness）全自动 `up_to_date`，`~/.local/bin/dorazoom` 就绪；
2. **真实存储性能与死链降级**：199 条真实事件下 `latest` / `timeline` 延迟 `< 30ms`，活 PNG 解析绝对路径、过期 PNG 明确标注 `(expired ...)`；
3. **真 Apple Vision `⌃4` 自动脱敏反测**：8 组深浅色 1x/2x Display P3 截图（10 个密钥、含 SF Mono 斜杠零 `0→Ø` 场景）落盘后二次 Vision OCR 像素泄露 `0/10`，正常业务词召回 `100%`；
4. **拥挤宿主盲测路由 + 冷启动 Agent 端到端闭环**：在真实 70 技能 `~/.claude/skills` 目录盲测达成 `18/18`（显式/隐式 `100%`、硬负例误触 `0%`），冷启动 Agent 经 `env -i` 极简 Shell 一次走通读图、死链降级与脱敏边界。
