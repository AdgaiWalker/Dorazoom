# 交互统计账本 (Interaction Ledger)

> **三大必授权动因与 L0–L4 梯度**：**`L0`** 系统静默承受（零弹窗/`0 Token`） · **`L1`** 手势隐式单次授权 · **`L2`** 预填作用域风险签批 · **`L3`** 高危不可逆显式确认 · **`L4`** 绝对物理底线（禁明文凭据入盘或入 Prompt，同意也阻断）。

## 1. 现行五元意图控制与按需显现契约

| 场景与意图 | 触发微行为（零打字点火） | AI/系统静默注入与自治预执行 | 人的操控手柄（手改硬锁 / 急停切手动） | 三界驻车点 & 事件标识 |
| :--- | :--- | :--- | :--- | :--- |
| 安装与接入复制 | 点击首屏命令条 `复制`（`#primary-cta`）或协议代码块 `复制` | 静息态零教程；本地确定性剥离 `$ ` 提示符写入剪贴板，气泡播报 `已复制` 并在 `1.8s` 后自动退场 | 不禁用按钮，支持随时重复点击与键盘焦点停留；剪贴板受限时静默降级 `execCommand` | 零外部副作用（`L0`） · `ui.copy_cmd` |
| 实时圈画与脱敏演示 | 在 macOS 桌面舞台拖动圈画、点击/按 `D` 切换密钥脱敏、切换 `Cursor / Claude / Codex` 或修改单行补充 | 浏览器纯本地计算并实时同步右侧 AI 上下文与脱敏状态；静息态零冗余导出条，**落笔完成圈画即自动在原位显现预览与复制/存图动作** | 备注框手改即锁 `data-user-dirty="true"` 防 `ux:background-sync` / `refreshState()` 覆写；IME `500ms` 防误提交；清空画布自动收起导出条、撤销立即可逆 | 本地渲染（`L0`）；圈画自动显现或点击 `复制给 AI` 显现导出条 · `ui.canvas_mark` |
| 协议查阅与演示回放 | 切换 `MCP / Schema / HTTP` Tab 或点击 `演示` / 折叠边界 | Tab 原位复用面板并支持 `hidden="until-found"` 页内搜索；演示视频按需加载原生 `<dialog closedby="any">` | 方向键 / `Home` / `End` 切 Tab；`Esc` 或点击遮罩无损关闭弹窗并交回焦点 | 媒体加载按需（`L1`） · `ui.protocol_tab` |

## 2. Harness 内外动作与 L0–L4 授权边界全量盘点

| 授权等级 | 触及动因 | 用户交互动作 / 系统承受职责 | 绑定出口与前端能力（100% 穷举） | 授权凭证与拒权/异常回退机制 |
| :--- | :--- | :--- | :--- | :--- |
| `L0` 系统静默承受 | 无新增风险（`0 Token`） | 画布渲染、实时 `personal-context/v1` JSON 合成、脏值锁定、中英切换、本地剪贴板复制、回合日志缓冲 | `website/dist/index.html`（单文件内联 CSS/JS） | 零弹窗打扰、零网络上传、剪贴板失败自动退回降级复制 |
| `L1` 手势隐式授权 | 单次只读外链或媒体加载 | 点击下载 `DMG` / `ZIP` / `扩展` / `SHA-256`、打开视频演示 `<dialog>` | GitHub Releases `v1.4.1` 静态直链、`assets/dorazoom-promo.mp4` | 单次点击即授权；`Esc` 或点击外部立即暂停并关闭 |
| `L2` 预填作用域签批 | 跨界本地执行（由用户在终端执行） | 用户复制 `brew install`、`--print-config` 或 `curl /context/events` 到本机终端 | 复制按钮（`command="--copy"`） | 网页绝不自动执行本机命令，完全交由用户审查粘贴 |
| `L3` 高危不可逆确认 | 本静态站点无高危不可逆服务端写操作 | N/A（仅客户端本地体验） | N/A | N/A |
| `L4` 不可越界物理底线 | 防泄密 | 官网体验不上传画面/文字；示例 AI 接入提示词显式声明禁索要明文凭据且零真实密钥 | `#ai-mcp-prompt`、本地零网络画布导出 | 硬阻断明文密钥进入示例与提示词 |

## 3. UX/UI 跨界授权与系统承受状态流向图

```mermaid
flowchart TD
    subgraph S1["1. 用户自然微行为层"]
        U_ACT["微行为: 复制命令 / 画布圈画 / 切协议Tab / 点导出"]
        U_ABORT["刹车: Esc / 撤销 / 清空 / 重改备注"]
    end
    subgraph S2["2. 系统静默承受层 (L0 · 0 Token · L4 底线)"]
        S_DET["本地 JSON 映射 · 脏值硬锁 · IME 500ms 守卫"]
        S_FLOOR["L4 物理底线 (零上传 · 禁明文凭据护栏)"]
    end
    subgraph S3["3. 按需显现与单次手势闸门 (L1)"]
        G_AUTH["点导出显现 PNG 动作 / 点演示开 dialog / 点折叠看边界"]
    end
    subgraph S4["4. 结果与无损回退"]
        EXEC_OK["局部状态更新 / 剪贴板气泡 1.8s 退场"]
        FALLBACK["<= 200ms 无损回退 -> 保留用户手改值与画布"]
    end
    U_ACT --> S_DET --> S_FLOOR
    S_FLOOR -->|"L0 本地消化"| EXEC_OK
    S_FLOOR -->|"按需显现/媒体"| G_AUTH
    G_AUTH -->|"用户触发"| EXEC_OK
    G_AUTH -->|"Esc/取消"| FALLBACK
    U_ABORT --> FALLBACK
```

## 4. 否决墓碑表（Anti-Pattern Tombstones · 防回退硬禁令）

> 新会话动刀前必读：以下方案经实战证伪已砍除，除非第 5 节对应假设被真实数据推翻，严禁回退。`ux_e2e.py audit <url> --ledger INTERACTION_LEDGER.md` 直接在真实浏览器中执行第四列断言。

| 墓碑编号 | 已否决反模式（禁止回退） | 认知损耗根因 | 机器断言 (`rule:selector`) |
| :--- | :--- | :--- | :--- |
| `TB-01` | 整页套居中卡片壳与多层阴影框堆叠 | 外框与冗余副标题制造后台模板压迫感，分散单点焦点 | `borderless_shell:.hero,.stage-wrap` |
| `TB-02` | 首屏静息态裸露导出预览区、升级警告段或默认展开的 FAQ | 用户未发起导出或排障前强行征收大段阅读注意力税 | `rest_hidden:#export-drawer,#upgrade-body` |
| `TB-03` | 主安装复制按钮静息态被禁用或隐藏在二级弹窗后 | 阻断 3 秒直达主动作链路 | `primary_enabled:#primary-cta` |
| `TB-04` | 有边框容器（命令条、工具条、代码框）内子按钮再叠加显式边框 | 双闭合边框产生高频视觉噪点 | `single_stroke_border:.install-bar,.toolbar,.code-box` |
| `TB-05` | 后台同步或重置事件覆写用户在备注输入框中的手改内容 | 剥夺用户对意图文本的最高操控权 | `dirty_input_pinned:#prompt-text` |
| `TB-06` | 给外部 AI 的接入提示词缺少禁明文凭据负向护栏或混入密钥样本 | 诱导外部 Agent 向用户索要或泄露密码/私钥 | `prompt_guard:#ai-mcp-prompt` |

## 5. 体验假设与数据翻案阈值（Hypotheses & Thresholds）

| 假设编号 | 当前极简决策与假设 | 观测指标 | 保持现状条件 | 允许翻案阈值 |
| :--- | :--- | :--- | :--- | :--- |
| `HYP-01` | 砍除 4 步说明卡、场景图文块与常驻 FAQ，仅留画布+协议+安装直链 | 首屏 3 秒直穿率 `fast_pierce_rate` | `< 0.40` 或样本 `< 5` | `fast_pierce_rate >= 0.40 (min_episodes=5)` |
| `HYP-02` | PNG 导出预览与复制/保存按钮仅在点击「导出 PNG」后按需显现 | 触发后纯交互放弃率 `ui_abandon_rate` | `< 0.40` 或触发 `< 4` | `ui_abandon_rate >= 0.40 (min_triggers=4)` |
| `HYP-03` | 升级提示与能力边界收进默认折叠的单一 `<details>`，不占静息态版面 | 重复手动切换次数 `repeat_manual_count` | `< 3` 或样本 `< 5` | `repeat_manual_count >= 3 (min_episodes=5)` |
| `HYP-04` | 协议区默认直接展示可复制命令与 JSON，无前置长段落教程 | 死点次数 `dead_click_count` | `< 3` 或样本 `< 5` | `dead_click_count >= 3 (min_episodes=5)` |
