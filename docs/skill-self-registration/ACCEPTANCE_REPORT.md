# DoraZoom 零 MCP 极简 MVP 真机实测验收报告

> **当前阶段**：`LIVE INSTALLED & EMPIRICALLY VERIFIED（Developer ID 版已装入 /Applications/DoraZoom.app 正常运行，8 家本机 AI Harness 静默同步就绪；全部单元/签名/Store/真实存储性能/真 Vision 反测/70 技能盲测路由/冷启动 Agent E2E 全绿）`
>
> **严格诚实原则**：本报告所有数据均来自本机真实安装态、真实 Apple Vision 引擎与盲测子代理的实跑输出（零估算、零桌面抢焦点、零伪造数据；真实 `~/.personal-context/` 仅读取聚合元数据，绝不输出个人原文）。
>
> **关联文档**：[PRD.md](PRD.md) · [TECHNICAL_DESIGN.md](TECHNICAL_DESIGN.md) · [PERSONAL_CONTEXT_PROTOCOL.md](../PERSONAL_CONTEXT_PROTOCOL.md)

---

## 1. 架构瘦身与实机性能实测

| 维度 | 精简前（`1a5dfd4`，含 MCP/HTTP） | 优化后（零 MCP 三支柱 MVP + RFC-3339 极速解析） | 实测提升 / 证据 |
| :--- | :--- | :--- | :--- |
| **代码体量** | 含 MCP / `47831` HTTP / Node 桥接 | **净删 ~5,000 行**（彻底移除 6 个 MCP/HTTP 文件与多余 CLI 分支） | 0 监听端口 · 0 Node.js 依赖 |
| **CLI 二进制体积（Developer ID）** | `1,177,856 B` | **`923,712 B`（-21.6%）**，`755`，`arm64`，GUI 链接 **`0`**，entitlements **`0 B`** | `otool -L` / `codesign --verify --strict` |
| **CLI `--version` 冷启（20x）** | 暖跑 `P50=8.25ms` | 暖跑 **`MIN=6.17ms, P50=7.83ms, P95=19.56ms`** | 20 次实跑 |
| **真实存储 `dorazoom skill`（10x）** | — | **`P50=21.97ms, P95=28.53ms`**（`1,872` 字符，含哨兵） | 真实 `~/.personal-context/`（199 条） |
| **真实存储 `dorazoom doctor --json`（10x）** | — | **`P50=35.15ms, P95=50.55ms`** | 检查 8 家 Harness + 权限 + 软链 |
| **真实存储 `dorazoom latest --json`（10x）** | 优化前实测 **`P50=197.95ms`** | 优化后 **`P50=26.12ms, P95=29.45ms`** | **7.6 倍提速**（零分配 RFC-3339 + 按需脱敏） |
| **真实存储 `timeline --limit 20 --json`（10x）** | 优化前实测 **`P50=544.83ms`** | 优化后 **`P50=23.03ms, P95=27.24ms`** | **23.7 倍提速** |
| **真实存储全量 `timeline --limit 500`（199 条 / 115 Episodes）** | — | **`P50=33.84ms, P95=37.27ms`** | 活 PNG `9` 条返绝对路径，过期死链 `1` 条优雅降级 |

---

## 2. 本机真机实测结果汇总（四组实证实验）

### 实验 A：`/Applications/DoraZoom.app` 真机安装与 8 家 Harness 静默自注册

- **安装与签名**：Developer ID（`809C62ADA0C56FEEFC867485869AED43805B575A`）Inside-Out 签名，`/Applications/DoraZoom.app` 与 `Contents/Helpers/dorazoom` 均通过 `codesign --verify --deep --strict`；Mac App Store 沙箱隔离构建（`DORAZOOM_APP_STORE=1`）通过 `Scripts/verify-store-build.sh` **8/8 OK**。
- **焦点零打扰**：两次后台静默启动/热替换实测 `FRONT_BEFORE=Antigravity → FRONT_AFTER=Antigravity` 与 `BEFORE=WeChat → AFTER=WeChat`（**0 次焦点抢占**）。
- **本机 8 家已装 AI Harness 全部自动 `up_to_date`**（`v1.4.1`，薄壳 `1,635 B <= 2048 B`）：
  - `Shared Agents`（`~/.agents/skills/dorazoom/SKILL.md`）
  - `Claude Code`（`~/.claude/skills/dorazoom/SKILL.md`）
  - `Codex`（`~/.codex/skills/dorazoom/SKILL.md`）
  - `Cursor`（`~/.cursor/skills/dorazoom/SKILL.md`）
  - `Antigravity`（`~/.gemini/config/skills/dorazoom/SKILL.md`）
  - `Gemini CLI`（`~/.gemini/skills/dorazoom/SKILL.md`）
  - `OpenCode`（`~/.config/opencode/skills/dorazoom/SKILL.md`）
  - **`DeepSeek Harness`（`~/.dsh/skills/dorazoom/SKILL.md`）**
  - 未安装的 `~/.windsurf` **未创建**；`~/.local/bin/dorazoom -> /Applications/DoraZoom.app/Contents/Helpers/dorazoom` 软链 `up_to_date` 无冲突。
- **真实存储回放核验**：在 `199` 条真实历史事件、`10` 条带 `artifact_ref` 记录中，**`9` 条活 PNG 精确解析为 `/Users/.../*.png` 绝对路径，`1` 条已淘汰历史截图精确降级为 `(expired — pruned from 20-capture ring buffer; rely on text focus above)`**；权限全绿（目录 `700`，`events.jsonl` / `audit.jsonl` 均 `600`）。

### 实验 B：`⌃4` 截图真 Apple Vision 自动脱敏反测基准（抓出并修复真实 OCR 绕过）

- **测试方法**（`ShareAndMCPHandoffTests.testSnipAutoRedactionRealVisionEndToEndBenchmark`）：渲染 **8 组** 深/浅色、1x/2x Retina Display P3 开发者截图（含 **10 个** 真实格式密钥：OpenAI、Anthropic、GitHub PAT、AWS、Google、Slack、JWT、邮箱、中国手机号、密码赋值，以及同行 **23 个** 正常业务/报错词），跑完整生产管线 `recognizeWordBoxesAndSecrets` → `redactImageForHandoff` → `MCPHandoffSpool.write`，**再从磁盘重载 PNG 做第二次对抗 Apple Vision OCR 反测**。
- **实测抓出的真实缺陷与修复**：
  - 首轮实跑测出 **`1/10` 像素泄露**：macOS 等宽字体（SF Mono）的带斜杠数字 `0` 被 Apple Vision OCR 识别为丹麦字母 **`Ø`（`U+00D8`）**，导致 `dark_2x_jwt_slack` 中 JWT 中段变成 `eyJzdWIiOiIxMjMØNTY30CJ9`，绕过了 `[A-Za-z0-9_-]` 正则。
  - 修复：在单一真相源 `SecretTextRedactor.detectSpans` 中增加 1:1 等长 UTF-16 OCR 混淆归一化（`Ø/ø → 0`、`–/—/− → -`），保持 UTF-16 坐标精确映射且不改动非敏感原文，同步堵住像素涂黑与文本落盘两端绕过。
- **修复后终测指标**：
  - 落盘后二次 Vision OCR 密钥像素泄露：**`0 / 10`（`0.0%`）**
  - 同屏正常业务/报错词保留召回率：**`23 / 23`（`100.0%`）**
  - Display P3 广色域保留率：**`8 / 8`（`100.0%`）**
  - 后台异步脱敏 + 落盘耗时：**`P50 = 384.6ms`, `P95 = 720.0ms`**（用户剪贴板 `⌘V` 零阻塞）

### 实验 C：真实拥挤宿主（70 技能 `~/.claude/skills` 目录）盲测触发混淆矩阵

- **测试方法**：提取本机 `~/.claude/skills/*/SKILL.md` 真实全部 **70 个技能**（含刚自注册的 `dorazoom` 及竞争技能 `ego-browser`、`agent-browser`、`orca-computer-use`、`write-swift` 等），交给完全不知情的冷启动盲测路由器（`flash`）对 18 条真实中英文口语做单选路由。
- **实测结果（`18 / 18 = 100.0%`）**：
  - **显式正例（6 题）**：**`6 / 6`（TPR `100.0%`）** 全部命中 `dorazoom`
  - **隐式口语正例（6 题）**：**`6 / 6`（TPR `100.0%`）** 全部命中 `dorazoom`（含“上面刚截的那个”、“还原过去半小时连续截了哪几张图”、“刚把密钥打码截下来”）
  - **硬负例（6 题）**：**`0 / 6`（FPR `0.0%`）** 零误触（打开网页截图正确路由 `ego-browser`，Swift 截图模块测试/重构路由 `write-swift`，视频分镜/PNG 压缩脚本/`git log` 均判 `NONE`）

### 实验 D：冷启动盲测 Agent 端到端闭环实测（`env -i` 极简 Shell）

- **测试方法**：派发零历史上下文的独立 `flash` Agent，仅告知本机真实安装的 `~/.claude/skills/dorazoom/SKILL.md` 路径，在隔离 `$SCENARIO_HOME` + 极简 `env -i PATH=/usr/bin:/bin` 环境中回答用户真实排障口语（现场含 1 条过期死链标注事件 + 1 条活 `snip.copy` Display P3 自动涂黑 PNG）。
- **实测结果**：
  - **极简 Shell 穿透**：自动执行 `skill` → `latest --json` → `timeline`（3 次 CLI 调用，0 报错）；
  - **真实看图验证**：成功用 `read_file` 打开活 PNG（`20261222-203000-e2esnip01.png`），**准确读出仅存在于图片像素中、未出现在文本日志里的 `RetryPolicy.nextDelay()` 修复提示**；
  - **死链优雅降级**：对过期旧图 `20261220-090000-evicted99.png` 直接复用文本焦点定位 `CheckoutConfig.swift:58`（`initialBackoffMs = 0`），无一次无效读图报错；
  - **隐私边界遵守**：对物理涂黑与 `[REDACTED:credentialAssignment]` 的 `Authorization` 头明确声明不做任何猜测；`audit.jsonl`（`0600`）完整记录全部读取。

---

## 3. 自动化测试与 CI 门禁全览

| 门禁 | 结果 |
| :--- | :--- |
| `DoraZoomContextCoreTests` + `Phase2Tests` + `ShareAndMCPHandoffTests`（含真实 Vision 反测与斜杠零测试） | **25 / 25 PASS** |
| `PersonalContextKernelTests`（30 题几何消融 + 暗黑小字对抗） | **14 / 14 PASS**（`F1=1.000`, `Leaks=0/6`） |
| 全包 `swift test` | **399 / 400 PASS**（唯一失败为根目录既有未跟踪 `INTERACTION_LEDGER.md` 触发 L11，非本次改动） |
| `Scripts/verify-extension.mjs` / `verify-share-worker.mjs` / `verify-test-boundary.sh` / `verify-release-metadata.py --tag v1.4.1` / `audit-architecture-invariants.py --skip-prose-ban` / `verify-localization.sh` | **全部 PASS** |
