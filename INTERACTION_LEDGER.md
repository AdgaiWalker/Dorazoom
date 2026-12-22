# 交互统计账本 (Interaction Ledger)

> **三大必授权动因与 L0–L4 梯度**：**`L0`** 系统静默承受（零弹窗/`0 Token`） · **`L1`** 手势隐式单次授权 · **`L2`** 预填作用域风险签批 · **`L3`** 高危不可逆显式确认 · **`L4`** 绝对物理底线（禁明文凭据入盘或入 Prompt，同意也阻断）。
>
> **演进记录（2026-12-22）**：用户实测反馈上一版（41 个可见控件、双安装入口 + 画布工具栏 + 3 协议 Tab + 5 下载按钮）选项过多、不知点哪个，明确要求收敛为「**第 1 步先引导下载 APP → 第 2 步再自动展开 MCP 连接指引**」二步单轨流。本账本同步收口。

## 1. 现行五元意图控制与按需显现契约

| 场景与意图 | 触发微行为（零打字点火） | AI/系统静默注入与自治预执行 | 人的操控手柄（随时收起 / 无损回退） | 三界驻车点 & 事件标识 |
| :--- | :--- | :--- | :--- | :--- |
| 第 1 步下载 → 自动引导第 2 步连 MCP | 点击首屏唯一主按钮 `下载 DoraZoom`（`#primary-cta`） | 静息态不展示复杂 MCP 配置与多下载选项；点击下载触发 DMG 直链的同时，**自动在原位展开第 2 步 MCP 连接面板（`#next-step-mcp`）** | 已安装用户可点下方轻链接 `已安装？连接 MCP` 或 `用 Homebrew 安装` 直达；随时可点右上角关闭收起 | 下载为单次外链手势（`L1`），指引展开为本地静默（`L0`） · `ui.download_then_mcp` |
| 一键复制 MCP 命令 | 在第 2 步面板点击 `复制` | 纯可执行、零 `#` 注释的 `zsh` 安全命令，自动拉取至 `~/.dorazoom-mcp` 并执行 `--print-config`；剪贴板受限时静默降级 `execCommand` | 网页绝不自动执行本机命令，由用户粘贴进终端自行确认 | 零外部副作用（`L0`） · `ui.copy_mcp_cmd` |
| 静默桌面预览与脱敏核验 | 直接在 macOS 窗口拖动画圈，或点标题栏 `脱敏` 开关 / 按 `D` | 零工具栏噪音，纯本地实时刷新右侧 `personal-context/v1` JSON 与 `[REDACTED_API_KEY]` 涂黑效果 | 随时点击复原脱敏态，再次圈画自动替换焦点 | 本地渲染（`L0`） · `ui.preview_redact` |

## 2. Harness 内外动作与 L0–L4 授权边界全量盘点

| 授权等级 | 触及动因 | 用户交互动作 / 系统承受职责 | 绑定出口与前端能力（100% 穷举） | 授权凭证与拒权/异常回退机制 |
| :--- | :--- | :--- | :--- | :--- |
| `L0` 系统静默承受 | 无新增风险（`0 Token`） | 第 2 步 MCP 指引自动展开、Homebrew 命令条按需展开、桌面预览圈画与脱敏切换、中英切换、本地剪贴板复制 | `website/dist/index.html`（单文件内联 CSS/JS） | 零弹窗打扰、零网络上传、剪贴板失败自动退回降级复制 |
| `L1` 手势隐式授权 | 单次只读外链下载 | 点击 `下载 DoraZoom`（DMG）或展开底部折叠下载 `ZIP` / `Chrome 扩展` / `SHA-256` | GitHub Releases `v1.4.1` 静态直链 | 单次点击即下载，不拦截不弹窗 |
| `L2` 预填作用域签批 | 跨界本地执行（由用户在终端执行） | 用户复制 `dorazoom-mcp.mjs --print-config` 或 `brew install` 命令到本机终端 | 复制按钮（`command="--copy"`） | 网页绝不自动执行本机命令，完全交由用户审查粘贴 |
| `L3` 高危不可逆确认 | 本静态站点无高危不可逆服务端写操作 | N/A（仅客户端本地体验） | N/A | N/A |
| `L4` 不可越界物理底线 | 防泄密 | 官网体验不上传画面/文字；示例安全查询提示词显式声明禁索要明文凭据且零真实密钥 | `#ai-mcp-prompt`、本地零网络预览 | 硬阻断明文密钥进入示例与提示词 |

## 3. UX/UI 跨界授权与系统承受状态流向图

```mermaid
flowchart TD
    subgraph S1["1. 首屏单点入口（零选择焦虑）"]
        U_DL["唯一主动作: 点击 下载 DoraZoom"]
        U_ALT["次级轻入口: 已安装？连接 MCP / 用 Homebrew"]
    end
    subgraph S2["2. 系统静默承受与按需显现 (L0 · L4 底线)"]
        S_STEP2["原位自动展开 第2步 MCP 连接面板"]
        S_FLOOR["L4 物理底线 (零上传 · 禁明文凭据护栏)"]
    end
    subgraph S3["3. 用户确认执行 (L1 / L2)"]
        G_COPY["一键复制 zsh 安全 MCP 命令 -> 粘入终端"]
    end
    subgraph S4["4. 结果与无损收起"]
        EXEC_OK["剪贴板气泡 1.8s 退场 / 随时收起恢复静息态"]
    end
    U_DL -->|"L1 下载 DMG + L0 展开指引"| S_STEP2
    U_ALT -->|"L0 按需展开"| S_STEP2
    S_STEP2 --> S_FLOOR --> G_COPY --> EXEC_OK
```

## 4. 否决墓碑表（Anti-Pattern Tombstones · 防回退硬禁令）

> 新会话动刀前必读：以下方案经实战证伪已砍除，除非第 5 节对应假设被真实数据推翻，严禁回退。`ux_e2e.py audit <url> --ledger INTERACTION_LEDGER.md` 直接在真实浏览器中执行第四列断言。

| 墓碑编号 | 已否决反模式（禁止回退） | 认知损耗根因 | 机器断言 (`rule:selector`) |
| :--- | :--- | :--- | :--- |
| `TB-01` | 整页套居中卡片壳与多层阴影框堆叠 | 外框与堆叠制造后台模板压迫感，分散单点焦点 | `borderless_shell:.hero,.stage-wrap` |
| `TB-02` | 首屏静息态同时平铺下载、Homebrew、MCP 配置、多格式下载与协议 Tab | 41 个控件并列导致用户不知先点哪个；次级步骤应在下载后按需显现 | `rest_hidden:#next-step-mcp,#brew-drawer,#more-body` |
| `TB-03` | 主下载入口静息态被禁用或隐藏在二级菜单后 | 阻断 3 秒直达第一步下载链路 | `primary_enabled:#primary-cta` |
| `TB-04` | 有边框容器（命令条、代码框）内子按钮再叠加显式边框 | 双闭合边框产生高频视觉噪点 | `single_stroke_border:.install-bar,.code-box` |
| `TB-05` | 给外部 AI 的接入提示词缺少禁明文凭据负向护栏或混入真实密钥样本 | 诱导外部 Agent 向用户索要或泄露密码/私钥 | `prompt_guard:#ai-mcp-prompt` |

## 5. 体验假设与数据翻案阈值（Hypotheses & Thresholds）

| 假设编号 | 当前极简决策与假设 | 观测指标 | 保持现状条件 | 允许翻案阈值 |
| :--- | :--- | :--- | :--- | :--- |
| `HYP-01` | 首屏仅保留单一主按钮「下载 DoraZoom」，将 Homebrew/MCP 退为次级按需触发 | 首屏 3 秒直穿率 `fast_pierce_rate` | `< 0.40` 或样本 `< 5` | `fast_pierce_rate >= 0.40 (min_episodes=5)` |
| `HYP-02` | 点击下载后自动在原位展开第 2 步 MCP 连接命令，省去用户再找文档 | 触发后纯交互放弃率 `ui_abandon_rate` | `< 0.40` 或触发 `< 4` | `ui_abandon_rate >= 0.40 (min_triggers=4)` |
| `HYP-03` | 砍除画布 10 按钮工具栏与 3 协议 Tab，仅留单颗脱敏预览开关与底部单一折叠区 | 重复手动切换次数 `repeat_manual_count` | `< 3` 或样本 `< 5` | `repeat_manual_count >= 3 (min_episodes=5)` |
| `HYP-04` | 其余包（ZIP / 扩展 / SHA-256）与升级边界收进底部折叠区，不干扰主漏斗 | 死点次数 `dead_click_count` | `< 3` 或样本 `< 5` | `dead_click_count >= 3 (min_episodes=5)` |
