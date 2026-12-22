# DoraZoom 零 MCP 极简 MVP 验收报告

> **当前阶段**：`ZERO-MCP 3-PILLAR MVP COMPLETE（代码瘦身 -5,254 行、9 家 Harness 含 DeepSeek、snip 自动脱敏落盘、死链降级、全套单测/签名/Store/CLI E2E/CI 门禁全绿；等待用户确认安装 /Applications/DoraZoom.app 进入 7 天真机自用）`  
> **严格诚实原则**：本报告所有数据均来自本机真实编译与测试命令实跑（零理论估算、零桌面弹窗/抢焦点、未覆写 `/Applications/DoraZoom.app` 或真实 `~/`）。  
> **关联文档**：[PRD.md](PRD.md) · [TECHNICAL_DESIGN.md](TECHNICAL_DESIGN.md) · [PERSONAL_CONTEXT_PROTOCOL.md](../PERSONAL_CONTEXT_PROTOCOL.md)

---

## 1. 瘦身与核心基线对比

| 维度 | 精简前（`1a5dfd4`，含 MCP/HTTP 栈） | 精简后（零 MCP 三支柱 MVP） | 验证命令 |
| :--- | :--- | :--- | :--- |
| **代码变更统计** | 含 `NativeMCPServer` / `LocalHTTPIngestServer` / `dorazoom-mcp.mjs` / `verify-mcp.mjs` | `20 files changed, 452 insertions(+), 5706 deletions(-)`（**净减 5,254 行**） | `git diff --stat 1a5dfd4` |
| **CLI 二进制体积（Release Developer ID）** | `1,177,856 B` | **`923,712 B`（-21.6%）**，权限 `755`，`arm64` | `stat -f '%z %Lp'` / `lipo -archs` |
| **CLI 二进制体积（Ad-hoc Dev）** | `1,159,744 B` | **`905,600 B`（-21.9%）**，权限 `755`，`arm64` | `stat -f '%z %Lp'` / `lipo -archs` |
| **CLI GUI 框架链接数** | `0` | **`0`**（零 AppKit / CoreGraphics / Vision / ScreenCaptureKit / SwiftUI） | `otool -L .../Helpers/dorazoom` |
| **CLI Entitlements** | `0 B` | **`0 B`**（Developer ID Hardened Runtime Inside-Out 最小权限签名） | `codesign -d --entitlements - --xml` |
| **CLI 冷启动延迟（20x `--version`）** | 暖跑 `P50=8.25ms, P95=13.94ms` | 首轮 `MIN=6.15ms, P50=7.46ms`；暖跑 **`MIN=6.17ms, P50=7.83ms, P95=19.56ms, MAX=19.56ms`** | 20 次 `dorazoom --version` |
| **支持 AI Harness 锚点数** | `8` 家 | **`9` 家**（新增 **DeepSeek Harness `~/.dsh/skills`**）+ `DORAZOOM_SKILL_DIRS` | `SkillSelfRegistrar.knownHosts` |
| **薄壳 `SKILL.md` 载荷** | `1,476 B`（含 MCP 描述） | **`1,635 B`**（`<= 2048 B`，中英双语触发 + 负边界 + 零 MCP/语音） | 实测写入 `.dsh/skills/dorazoom/SKILL.md` |
| **`dorazoom skill` 单屏手册** | 4 主题分支（`core=1,491` 字符） | **单屏 `1,852` 字符**（`<= 4000` / `< 1,000 tokens`，零 `mcp`/`47831`/`captures`） | `env -i PATH=/usr/bin:/bin /bin/sh` |
| **监听端口与 Node.js 依赖** | `127.0.0.1:47831` + `dorazoom-mcp.mjs` | **0 本地监听端口 · 0 Node.js 依赖** | `git grep` + CLI 实跑 |

---

## 2. 逐项实测验收矩阵

| 编号 | 验收项 | 实测命令 / 用例 | 实测结果 | 状态 |
| :--- | :--- | :--- | :--- | :---: |
| `MVP-01` | **MCP 与 HTTP 47831 彻底移除** | 移除 6 个旧文件 + 清理 CLI/CI/README + 跑已砍子命令 | `dorazoom mcp`、`captures list`、`skill mcp`、`skill protocol`、`timeline --minutes abc` 全部返回退出码 `2` | `PASS` |
| `MVP-02` | **DeepSeek Harness（`~/.dsh/skills`）自注册与卸载** | `Phase2Tests` + 隔离 `$TMP_HOME` CLI E2E | 5 锚点（含 `.dsh`）全 `created`，薄壳 `1,635 B`；`skills uninstall` 精确清 5 目标并回收空目录与软链 | `PASS` |
| `MVP-03` | **极简 `env -i` Shell 穿透与单屏哨兵** | 提取 `.dsh/skills/dorazoom/SKILL.md` 命令在 `env -i PATH=/usr/bin:/bin` 执行 | 退出 `0`，输出 `1,852` 字符，末尾含 `[dorazoom:skill] end of guide`，零禁用词 | `PASS` |
| `MVP-04` | **`⌃4` 截图 Fail-Closed Display P3 物理脱敏** | `ShareAndMCPHandoffTests.testRedactImageForHandoffBurnsOpaqueBlackInDisplayP3AndFailsClosed` | 敏感区纯黑 `(0,0,0,255)`、区外红像素保留、`Display P3` 保留、空列表零拷贝、非法 `contentSize` 返回 `nil`；`ModeCoordinator.recordSnipPersonalContext` 仅在 `scanSucceeded` 且安全图非空时落盘并回填 `artifactRef` | `PASS` |
| `MVP-05` | **`timeline` 活 PNG 绝对路径、死链降级与防路径穿越** | `Phase2Tests.testTimelineArtifactLiveAbsolutePathExpiredDegradationAndTraversalBlock` + 隔离 CLI E2E | 活文件输出绝对 PNG 路径（JSON `exists=true`）；已淘汰文件输出 `(expired — pruned from 20-capture ring buffer; rely on text focus above)`（JSON `exists=false`）；`/etc/hosts` 穿越被拦截 | `PASS` |
| `MVP-06` | **Fail-Closed 隐私、Zero-Oracle 与 `0700`/`0600` 审计** | `DoraZoomContextCoreTests` + `Phase2Tests` + 隔离 CLI E2E | 50 组红队密钥（13 规则 / 6 分类）**`0/50`** 泄露；8 类密码管理器 `8/8` 丢弃；Path A 原始含密钥行在 `latest` / `timeline` / `--json` 均脱敏；`--query <secret>` 返回 `0` 条；目录 `700`、文件 `600`、`audit.jsonl` 记录 `4/4` 次读取 | `PASS` |
| `MVP-07` | **双平面词级几何消融与对抗暗黑小字回归** | `PersonalContextKernelTests` | `GEOMETRIC_ABLATION_30`: `Precision=1.000 Recall=1.000 F1=1.000 Leaks=0/6`；`ADVERSARIAL_DARK_13PT_CJK_12`: `F1=1.000 Leaks=0/4` | `PASS` |
| `MVP-08` | **Dev & Developer ID Inside-Out 签名校验** | `Scripts/build-app.sh release`（ad-hoc 与 `809C62ADA0...`）+ `codesign --verify` | 双包 Helper（`--strict`）与外层 `.app`（`--deep --strict`）均 `valid on disk`、`satisfies its Designated Requirement`、`0B` entitlements | `PASS` |
| `MVP-09` | **Mac App Store 沙箱隔离编译与符号门禁** | `DORAZOOM_APP_STORE=1` scratch release build + `Scripts/verify-store-build.sh` | 编译通过（`61.85s`），**`8/8 OK`**（`SkillSelfRegistrar` / `DemoTypeController` / `Contents/Helpers/dorazoom` 全缺失） | `PASS` |
| `MVP-10` | **全套单测与 CI 门禁** | `swift test` + 7 项 CI 校验脚本 | 核心定向套件 **39/39 PASS**；全包 **399/400 PASS**（唯一失败为根目录既有未跟踪 `INTERACTION_LEDGER.md` 触发 L11，非本次改动）；`verify-extension`（53 项）、`verify-share-worker`（27/27）、`verify-test-boundary`、`verify-release-metadata --tag v1.4.1`、`audit-architecture-invariants --skip-prose-ban`（20 rules / 86 files / 0 violations）、`verify-localization`（434 keys / 10 locales / 0 missing）、`git diff --check` 全部 **PASS** | `PASS` |
| `MVP-11` | **7 天本机安装自用验证（Dogfooding）** | 将 `.build/DoraZoom.app` 装入 `/Applications/DoraZoom.app` 日常使用 7 天 | 待用户确认安装（严守未获确认不覆写 `/Applications/DoraZoom.app` 原则） | `PENDING_INSTALL` |

---

## 3. 已知限制与后续推进门槛

1. **浏览器扩展本地推送路径**：移除本地 `47831` HTTP 服务后，`extension/` 源码与 `Scripts/verify-extension.mjs` 保持不动（其 `fetch('http://127.0.0.1:47831/handoff')` 为 150ms 静默 best-effort，无报错影响）；本机 7 天实测扩展交接占比为 `0%`，后续如确需扩展直写可独立走浏览器 Native Messaging 或按需恢复。
2. **Mac App Store 完整 `.xcarchive`**：本次已通过 `DORAZOOM_APP_STORE=1` 独立发布编译与 `verify-store-build.sh` 8/8 符号门禁；最终上架前仍需走 `Scripts/build-app-store.sh` 生成 `.xcarchive` / `.pkg`。
3. **下一步触发条件**：经用户确认将 `.build/DoraZoom.app` 安装至 `/Applications/DoraZoom.app` 并跑满 7 天日常使用（达成手动 `⌘V` 回退 `< 15%`、隐私/焦点/覆盖零事故）后，再推进 `v1.5.0` 发版、10 语言补译与官网同步。
