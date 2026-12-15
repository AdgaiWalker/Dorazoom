import CoreGraphics
import Foundation

// MARK: - AppMode.swift

enum AppMode: Equatable {
    case idle
    case staticZoom
    case drawOnly
    case typing
    case liveZoom
    case captureSelection
    case panoramaCapture
    case recording
    case breakTimer
}

enum AutomationPlatformBoundary: Equatable, Sendable {
    case simulatedOnly
    case requiresRealMac
}

// MARK: - AppCommand.swift

enum AppCommand: Equatable, Sendable {
    case activateStaticZoom
    case activateLiveZoom
    case activateDrawWithoutZoom
    case zoomIn
    case zoomOut
    case adjustZoomFromScroll(scrollingDeltaY: CGFloat, isPrecise: Bool)
    case toggleTyping(rightAligned: Bool)
    case increaseFontSize
    case decreaseFontSize
    case setTool(AnnotationTool)
    case setColor(AnnotationColor)
    case setHighlightColor(AnnotationColor)
    case setCanvas(CanvasBackground)
    case increasePenWidth
    case decreasePenWidth
    case undo
    case clear
    case autoRedactSecrets
    case shareLink
    case snipRegion(save: Bool)
    case snipPreviousRegion
    case snipWindowAtPointer
    case snipOcr
    case startPanorama(save: Bool)
    case toggleRecording(RecordingScope)
    case toggleRecordingPause
    case startDemoType
    case resetDemoType
    case toggleBreakTimer
    case exit
}

// MARK: - AppSessionState.swift

enum RegionSelectionPurpose: Equatable, Sendable { case screenshotToClipboard, screenshotToFile, ocrToClipboard, recording }

enum InteractionState: Equatable, Sendable {
    case idle, staticZoom, liveZoom, drawing(live: Bool), typing(rightAligned: Bool)
    case regionSelection(RegionSelectionPurpose), panorama(save: Bool), demoType, timer
}

enum RecordingScope: Equatable, Sendable {
    case fullScreen, region, windowAtPointer
}

enum RecordingTarget: Equatable, Sendable {
    case fullScreen(displayID: UInt32)
    case region(x: Double, y: Double, width: Double, height: Double)
    case window(windowID: UInt32)
}

enum RecordingState: Equatable, Sendable {
    case idle
    case recording(target: RecordingTarget, elapsedSeconds: Int, includesSystemAudio: Bool, includesMicrophone: Bool, includesWebcam: Bool)
    var isRecording: Bool { if case .recording = self { true } else { false } }
    var includesWebcam: Bool { if case let .recording(_, _, _, _, w) = self { w } else { false } }
    var elapsedSeconds: Int? { if case let .recording(_, e, _, _, _) = self { e } else { nil } }
}

struct AnnotationState: Equatable, Sendable { var tool: AnnotationTool; var color: AnnotationColor; var isHighlighter: Bool }
enum CanvasBackgroundRenderFill: Equatable, Sendable { case none, white, black }

enum CanvasBackground: Equatable, Sendable {
    case transparent, whiteboard, blackboard
    var renderFill: CanvasBackgroundRenderFill {
        switch self { case .transparent: .none; case .whiteboard: .white; case .blackboard: .black }
    }
    var isCompositedIntoExports: Bool { self != .transparent }
}

struct AppSessionState: Equatable, Sendable {
    var interaction: InteractionState; var recording: RecordingState
    var annotation: AnnotationState; var canvas: CanvasBackground
    var isRecording: Bool { recording.isRecording }
}

enum PointerPurpose: Equatable, Sendable { case zoom, draw, screenshot, ocr, recordingSelection, panoramaSelection }
enum PointerFeedback: Equatable, Sendable { case system, crosshair(purpose: PointerPurpose), pen, text }
enum RecordingStatusFeedback: Equatable, Sendable { case hidden, visible(elapsedSeconds: Int) }
enum MenuBarFeedback: Equatable, Sendable { case idle, active, recording }
enum PaletteFeedback: Equatable, Sendable { case hidden, drawing(tool: AnnotationTool, color: AnnotationColor, canvas: CanvasBackground) }

struct InteractionPresentationSnapshot: Equatable, Sendable {
    var pointer: PointerFeedback; var recordingStatus: RecordingStatusFeedback
    var menuBar: MenuBarFeedback; var palette: PaletteFeedback

    static func derive(from state: AppSessionState) -> InteractionPresentationSnapshot {
        let pointer: PointerFeedback = switch state.interaction {
        case .idle: .system
        case .staticZoom, .liveZoom: .crosshair(purpose: .zoom)
        case .drawing: state.annotation.tool == .text ? .text : .pen
        case .typing: .text
        case .regionSelection(.screenshotToClipboard), .regionSelection(.screenshotToFile): .crosshair(purpose: .screenshot)
        case .regionSelection(.ocrToClipboard): .crosshair(purpose: .ocr)
        case .regionSelection(.recording): .crosshair(purpose: .recordingSelection)
        case .panorama: .crosshair(purpose: .panoramaSelection)
        case .demoType, .timer: .crosshair(purpose: .draw)
        }
        let palette: PaletteFeedback = switch state.interaction {
        case .drawing, .typing: .drawing(tool: state.annotation.tool, color: state.annotation.color, canvas: state.canvas)
        default: .hidden
        }
        return InteractionPresentationSnapshot(
            pointer: pointer,
            recordingStatus: state.recording.elapsedSeconds.map { .visible(elapsedSeconds: $0) } ?? .hidden,
            menuBar: state.isRecording ? .recording : (state.interaction == .idle ? .idle : .active),
            palette: palette
        )
    }
}

// MARK: - LiveZoomCommandPolicy.swift

enum LiveZoomCommandEffect: Equatable, Sendable {
    case toggleDrawingWithinLiveZoom
    case normalCommandHandling
}

enum LiveZoomCommandPolicy {
    static func effect(mode: AppMode, command: AppCommand) -> LiveZoomCommandEffect {
        guard mode == .liveZoom else {
            return .normalCommandHandling
        }

        switch command {
        case .activateStaticZoom, .activateDrawWithoutZoom:
            return .toggleDrawingWithinLiveZoom
        default:
            return .normalCommandHandling
        }
    }
}
