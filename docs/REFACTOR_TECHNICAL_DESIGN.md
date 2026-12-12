# DoraZoom 架构重构与性能升级技术方案

- **仓库路径**：`/Users/happy/Desktop/GitHub 优化/Dorazoom`
- **基线版本**：`1.0.0 (4.0.3)`（macOS 14.0+，10 语种本地化，Mac App Store + Standalone 双构建）
- **当前体量**：`Sources/ZoomItMacCore` 共 **89 个 Swift 文件，14,486 行代码**
- **制定日期**：2026-12-11

## 1. 现状诊断与核心问题

### 1.1 性能瓶颈（100× 提速空间）

1. **实时缩放 60fps 管线存在全分辨率 GPU→CPU 回读（`Capture/LiveCaptureSession.swift` + `Overlay/ZoomCanvasView.swift`）**
   - 现状：每一帧回调都将 `CVPixelBuffer` 转为 `CIImage`，调用 `ciContext.createCGImage` 做 5K/6K 全分辨率回读与内存分配，装箱进 `SendableCGImage` 后通过 `Task { @MainActor }` 切到主线程，触发 `ZoomCanvasView.needsDisplay = true`，并在主线程 CoreGraphics 内软件执行 `ctx.draw(capturedFrame.image.cropping(to: scaledSource), in: bounds)`。
   - 代价：每帧都发生显存→内存同步拷贝、巨幅位图分配与主线程软件裁剪。
2. **120Hz 指针移动触发全屏软件重绘（`Overlay/ZoomCanvasView.swift`，614 行）**
   - 现状：`mouseMoved` 每次触发均无条件标记 `needsDisplay = true`，在 ProMotion 屏上每秒重绘 120 次整张 5K 底图、全部矢量标注与光标环；且在 `draw(_:)` 内每帧同步查询 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` / `ReduceTransparency` / `IncreaseContrast`。
3. **滚动长截图全量囤内存 + 结束批处理（`Capture/PanoramaStitcher.swift`，777 行）**
   - 现状：底层虽已使用 Accelerate（`vImageMatrixMultiply_ARGB8888ToPlanar8`、`vImageScale_Planar8`、`vDSP_fft_zrip`），但采集阶段将所有全尺寸 RGBA `[UInt8]` 帧全部滞留内存（60 帧 2K×1.5K 约 720MB），停滚后才统一批处理。同时 `isNearDuplicate` 重复计算 `luma(a)`/`luma(b)`，`stitch` 恢复时重复计算 `luma(frames[i - 1])`，且 `sad`、`maskedMAD`、`coherentShiftSupport`、`frameDifference`、`rowRGBDifference` 为标量 Swift 循环。
4. **重复 GPU 上下文与屏幕枚举**
   - `CIContext` 在 4 处独立创建，各自维护 GPU/Shader 缓存：
     - `Capture/RecordingController.swift:331`
     - `Capture/LiveCaptureSession.swift:21`
     - `Capture/WebcamOverlayController.swift:86`
     - `Annotations/PrivacyAnnotationCompositor.swift:6`
   - `SCShareableContent.excludingDesktopWindows` 在 5 个文件、6 处独立调用：
     - `Capture/ScreenCaptureService.swift:74`
     - `Capture/PanoramaController.swift:178`
     - `Capture/RecordingController.swift:601`
     - `Capture/LiveCaptureSession.swift:33`
     - `Capture/WindowCaptureService.swift:35, 56`

### 1.2 内聚与耦合问题（代码减半空间）

- **低内聚**：
  - 虚拟键码映射表（`keyNames` / `keyEquivalents`）在 `App/LauncherPlan.swift`、`App/StatusMenuPlan.swift`、`Settings/SettingsWindowController.swift` 三处重复维护。
  - 权限行手写 AppKit 列表在 `Permissions/PermissionCenterWindowController.swift` 与 `Settings/SettingsWindowController.swift` 两处重复实现。
  - 常规窗口全量手写 AppKit 布局与 `CallbackTrampoline`：`SettingsWindowController.swift` (1,040 行)、`PermissionDragGuidePanelController.swift` (591 行)、`LauncherWindowController.swift` (381 行)、`PermissionCenterWindowController.swift` (236 行)，合计 **2,248 行**。
  - 89 个文件中存在大量仅做单层数据转发的 `*Plan` / `*Policy` / `*Coordinator` / `*Adapter` 薄包装层。
- **隐式高耦合**：
  - `Core/ModeCoordinator.swift`（353 行）持有 15 个注入依赖与 6 个分散状态（`mode`、`modeBeforeTyping`、`isExiting`、`isSnipping`、`isRecordingActive`、`isRecordingPaused`），与 `AppDelegate` 及各 Controller 共用进程级资源（`NSCursor.hide()` 计数、窗口层级、热键）。
  - 采集层与渲染层在内存格式（`CGImage`）和线程模型（`@MainActor`）上强绑定。

### 1.3 边界条件与逻辑漏洞

1. **`LiveCaptureSession.swift` 无界帧反压 + 静默断流**：60fps 每帧 `Task { @MainActor }` 无丢帧/合并策略，主线程短暂阻塞即导致 5K `CGImage` 堆积；`SCStream(..., delegate: nil)` 未接 `SCStreamDelegate`，显示器热插拔、分辨率变更或中途撤销权限时流会静默死亡。
2. **`PrivacyAnnotationCompositor.swift` Display P3 色偏 + 55MB 整图拷贝**：强行使用 `CGColorSpaceCreateDeviceRGB()` 创建整幅 5K 位图上下文，丢失原始 `source.colorSpace`（Display P3），导致广色域截图色偏与饱和度塌陷。
3. **`ZoomCanvasView.swift` 多屏光标错位 + `NSCursor` 失衡 + 绘制期轮询**：`warpCursor` 依赖 `NSScreen.screens.first?.frame.height` 在多屏负坐标下易偏移；`NSCursor.hide()` / `unhide()` 进程级计数靠单 View 布尔值维护，易在弹窗抢焦点时失衡；`draw(_:)` 内高频查询系统无障碍设置。
4. **`VideoClipEditorController.swift` 废弃同步 API**：491、498、517 行调用已废弃的同步 `AVAsset.tracks(withMediaType:)`（`ClipSegment.load(asset:)` 已异步加载轨道但未缓存）。
5. **`PermissionDragGuidePanelController.swift` 误吸附弹窗 + 隐藏态空转**：`systemSettingsWindowFrame()` 匹配首个 `width >= 400 && height >= 300` 的 0 层窗口，可能吸附到系统设置二级弹窗；1 秒轮询 `Timer` 在浮窗隐藏后只要系统设置未退出仍持续空转。

## 2. 目标分层架构（高内聚、低耦合）

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                        UI Chrome (SwiftUI + @Observable)                │
│    SettingsView  │  LauncherView  │  PermissionCenterView  │  Toolbar   │
├─────────────────────────────────────────────────────────────────────────┤
│                    Thin AppKit Shell (Only Where Required)              │
│  ZoomOverlayWindow (CALayer×3) │ NSStatusItem │ GlobalHotkey │ DragTile │
├─────────────────────────────────────────────────────────────────────────┤
│                     6 Vertical Feature Domains (Zero Cross-Imports)     │
│    Zoom/   │   Annotate/   │   Capture/   │   Record/   │  Permissions/ │
├─────────────────────────────────────────────────────────────────────────┤
│                        3 Core Infrastructure Foundations                │
│  1. DisplayCaptureEngine (Actor: SCShareableContent + SCStream + Slot)  │
│  2. SharedGPUContext     (Metal CIContext + P3 ColorSpace + IOSurface)  │
│  3. AppSessionMachine    (Explicit Exclusive State Machine + Cursor)    │
└─────────────────────────────────────────────────────────────────────────┘
```

**架构红线**：
- **纵向高内聚**：89 个文件按 6 个业务域收敛到 **35–45 个文件**，净代码量压至 **7,000–7,500 行**。
- **横向低耦合**：6 个业务域互不直接引用，只通过 3 个底座和 `SettingsStore` 协作。

## 3. 分阶段实施设计

### Phase 1：止血与正确性修复（零架构破坏，可直接发 `4.0.4`）

| 编号 | 改动模块 | 具体实现方案 |
| :--- | :--- | :--- |
| P1-1 | `Core/SharedGPUContext.swift`（新增）+ 4 处调用点 | 提供单例 Metal-backed `CIContext`（`.useSoftwareRenderer: false`, `.cacheIntermediates: false`），替换 `RecordingController`、`LiveCaptureSession`、`WebcamOverlayController`、`PrivacyAnnotationCompositor` 中的 4 个独立实例。 |
| P1-2 | `Annotations/PrivacyAnnotationCompositor.swift` | 创建 `CGContext` 时优先保留 `source.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()`；当无有效隐私图元时直接短路返回原 `CGImage`。 |
| P1-3 | `Capture/LiveCaptureSession.swift` | 引入锁保护的 **Latest-Frame Slot**（主线程未消费完当前帧时自动覆盖丢弃中间帧，内存上界恒为 1 帧）；实现 `SCStreamDelegate` 的 `stream(_:didStopWithError:)`，断流时回调 `onStreamStopped(Error?)` 并由 `ModeCoordinator` 安全收尾。 |
| P1-4 | `Overlay/ZoomCanvasView.swift` + `Core/CursorVisibilityGuard.swift`（新增） | 在 `init` 缓存 `accessibilityDisplayShould*` 并监听 `accessibilityDisplayOptionsDidChangeNotification`；用进程级 `CursorVisibilityGuard` 托管 `NSCursor.hide()`/`unhide()` 确保退出归零；`warpCursor` 改用主屏（`origin == .zero`）高度做 Y 轴换算。 |
| P1-5 | `Capture/VideoClipEditorController.swift` | 在 `ClipSegment` 中缓存 `load(asset:)` 已异步加载的 `videoTrack: AVAssetTrack?` 与 `audioTracks: [AVAssetTrack]`，`buildComposition()` 与 `maxAudioTracks()` 直接读取缓存，彻底消除 491/498/517 行 3 个编译警告。 |
| P1-6 | `Permissions/PermissionDragGuidePanelController.swift` | 浮窗 `orderOut` 隐藏时立即 `invalidate()` 定时器，仅在可见/待授权期启动；`systemSettingsWindowFrame()` 改选同进程 0 层窗口中面积最大者，避免误吸附二级弹窗。 |

### Phase 2：100× 渲染与拼接管线升级

| 编号 | 改动模块 | 具体实现方案 |
| :--- | :--- | :--- |
| P2-1 | `Capture/LiveCaptureSession.swift` + `Overlay/OverlayWindowController.swift` | 采集回调直接提取 `CVPixelBufferGetIOSurface(pixelBuffer)` 写入 Latest-Frame Slot；实时预览路径不再调用 `ciContext.createCGImage`，仅在截图/保存/录屏取帧时按需导出 `CGImage`。 |
| P2-2 | `Overlay/ZoomCanvasView.swift` | 重构为 3 层硬件合成 `CALayer`：<br>1. `backdropLayer`：承载 `CGImage` 或实时 `IOSurface`，通过 `contentsRect` + `CATransaction.setDisableActions(true)` 做零拷贝硬件缩放/平移。<br>2. `annotationLayer`：仅在笔画增删/撤销/清空时重绘。<br>3. `cursorLayer`：40×40pt 独立图层，`mouseMoved` 仅更新 `position`。 |
| P2-3 | `Capture/PanoramaStitcher.swift` + `Capture/PanoramaController.swift` | 引入流式增量拼接会话 `StreamingPanoramaSession`：每收到一帧即在后台串行队列完成 luma 提取（缓存复用）、相位相关对齐、向量化（`vDSP`）重叠校验与条带追加，随后释放原始帧；`finish()` 直接返回已拼画布，实现停滚秒出与 10–30× 峰值内存下降。 |

### Phase 3：代码减半与高内聚收敛

| 编号 | 改动模块 | 具体实现方案 |
| :--- | :--- | :--- |
| P3-1 | `Core/VirtualKeyCode.swift`（新增） | 合并 `LauncherPlan.swift`、`StatusMenuPlan.swift`、`SettingsWindowController.swift` 三处重复键码与符号映射。 |
| P3-2 | `Capture/DisplayCaptureEngine.swift`（新增） | 统一封装全部 6 处 `SCShareableContent.excludingDesktopWindows` 调用，提供带短时缓存和显示器拓扑变更刷新的共享采集服务。 |
| P3-3 | `Core/ModeCoordinator.swift` | 将 6 个分散状态合并为单一显式互斥状态机 `AppSessionState`，统一管理进入/退出清理、`CursorVisibilityGuard` 配平与热键作用域。 |
| P3-4 | `Settings/` + `App/Launcher*` + `Permissions/` | 常规窗口迁至 SwiftUI (`NSHostingController` + `@Observable`)：`SettingsWindowController` (1,040→~300 行)、`LauncherWindowController` (381→~130 行)、`PermissionCenterWindowController` (236→~100 行，复用 `PermissionRowView`)、`PermissionDragGuidePanelController` 内部卡片迁至 SwiftUI（保留 AppKit `NSPanel` 与 `NSDraggingSource` 拖出）。 |
| P3-5 | 全目录拍平 | 合并仅做单层转发的 `*Plan` / `*Policy` / `*Adapter` 薄包装层，将 `Sources/ZoomItMacCore` 从 89 个文件、14,486 行收敛至 **≤45 文件、≤7,500 行**。 |

## 4. 风险控制与回滚策略

- **按阶段独立提交与发版**：Phase 1、Phase 2、Phase 3 各自形成可独立构建、可全量通过 `swift test` 和 `build-app-store.sh` 的稳定里程碑，任一阶段均可单独回滚。
- **AppKit 能力边界不动摇**：全屏穿透 Overlay 窗口、全局热键监听、`NSStatusItem`、以及 `PermissionDragGuidePanelController` 的原生文件拖出（`NSDraggingSource`）继续保留 AppKit 实现，避免 SwiftUI 在 macOS 桌面级底层交互上的能力缺口。
- **本地化零回归**：所有 SwiftUI 新视图必须继续通过 `AppLocalization.string(_:defaultValue:)` 复用现有 367 个词条键，严禁硬编码展示文案。
