import CoreGraphics
import Foundation

// MARK: - ZoomScrollInputPolicy.swift

enum ZoomScrollInputPolicy {
    private static let mouseWheelLogarithmicStep: CGFloat = 0.06
    private static let preciseLogarithmicSensitivity: CGFloat = 0.0035
    private static let maximumPreciseDeltaPerEvent: CGFloat = 8

    static func targetZoomFactor(
        current: CGFloat,
        scrollingDeltaY: CGFloat,
        isPrecise: Bool,
        minimum: CGFloat,
        maximum: CGFloat
    ) -> CGFloat {
        guard minimum.isFinite, maximum.isFinite, minimum > 0, maximum >= minimum else {
            return current.isFinite ? current : 1
        }
        guard current.isFinite else { return minimum }
        guard scrollingDeltaY.isFinite, scrollingDeltaY != 0 else {
            return min(max(current, minimum), maximum)
        }

        let logarithmicDelta: CGFloat
        if isPrecise {
            let boundedDelta = min(
                max(scrollingDeltaY, -maximumPreciseDeltaPerEvent),
                maximumPreciseDeltaPerEvent
            )
            logarithmicDelta = boundedDelta * preciseLogarithmicSensitivity
        } else {
            logarithmicDelta = scrollingDeltaY > 0
                ? mouseWheelLogarithmicStep
                : -mouseWheelLogarithmicStep
        }

        let target = current * CGFloat(exp(Double(logarithmicDelta)))
        return min(max(target, minimum), maximum)
    }
}

// MARK: - LiveZoomInteractionPolicy.swift

enum OverlayMouseRouting: Equatable, Sendable {
    case passThroughToUnderlyingApp
    case captureInOverlay
}

enum SystemCursorVisibility: Equatable, Sendable {
    case visible
    case hidden
}

enum LiveMouseTracking: Equatable, Sendable {
    case global
    case none
}

enum LiveZoomGlobalTrackingEvent: Equatable, Sendable {
    case pointerMovement
    case scrollWheel
}

struct LiveZoomInteractionPresentation: Equatable, Sendable {
    var mouseRouting: OverlayMouseRouting
    var systemCursor: SystemCursorVisibility
    var mouseTracking: LiveMouseTracking
    var globalTrackingEvents: [LiveZoomGlobalTrackingEvent]
}

enum LiveZoomInteractionPolicy {
    static func presentation(
        interactionMode: AppMode,
        isDrawingMode: Bool,
        isSelectingRegion: Bool
    ) -> LiveZoomInteractionPresentation {
        if interactionMode == .liveZoom && !isDrawingMode && !isSelectingRegion {
            return LiveZoomInteractionPresentation(
                mouseRouting: .passThroughToUnderlyingApp,
                systemCursor: .visible,
                mouseTracking: .global,
                globalTrackingEvents: [.pointerMovement, .scrollWheel]
            )
        }

        return LiveZoomInteractionPresentation(
            mouseRouting: .captureInOverlay,
            systemCursor: .hidden,
            mouseTracking: .none,
            globalTrackingEvents: []
        )
    }
}

// MARK: - OverlayPointerPresentation.swift

enum OverlayPointerVisual: Equatable, Sendable {
    case hidden
    case magnifier
    case penRing(color: AnnotationColor, diameter: CGFloat, highContrast: Bool)
    case highlighterNib(color: AnnotationColor, width: CGFloat, highContrast: Bool)
    case toolCrosshair(tool: AnnotationTool, color: AnnotationColor, highContrast: Bool)
    case textCaret(highContrast: Bool)
}

enum OverlayPointerPresentation {
    static func visual(
        interactionMode: AppMode,
        isDrawingMode: Bool,
        isSelectingRegion: Bool,
        activeStrokeTool: AnnotationTool?,
        currentTool: AnnotationTool,
        style: AnnotationStyle,
        canvas: CanvasBackground,
        environment: FeedbackPresentationEnvironment
    ) -> OverlayPointerVisual {
        if isSelectingRegion {
            return .hidden
        }
        if isDrawingMode {
            let tool = activeStrokeTool ?? currentTool
            let color = visibleColor(style.color, canvas: canvas)
            let highContrast = environment.increaseContrast || color != style.color
            switch tool {
            case .pen:
                return .penRing(color: color, diameter: style.rootWidth, highContrast: highContrast)
            case .highlighter:
                return .highlighterNib(color: color, width: style.rootWidth, highContrast: highContrast)
            case .line, .rectangle, .ellipse, .arrow, .blur, .redact, .numberedCallout:
                return .toolCrosshair(tool: tool, color: color, highContrast: highContrast)
            case .text:
                return .textCaret(highContrast: highContrast)
            }
        }
        switch interactionMode {
        case .staticZoom, .liveZoom:
            return .magnifier
        case .typing:
            return .textCaret(highContrast: environment.increaseContrast)
        default:
            return .hidden
        }
    }

    private static func visibleColor(
        _ color: AnnotationColor,
        canvas: CanvasBackground
    ) -> AnnotationColor {
        switch (canvas, color) {
        case (.blackboard, .black): .white
        case (.whiteboard, .white): .black
        default: color
        }
    }
}

// MARK: - PointerResourceCatalog.swift

enum PointerResourceShape: Equatable, Sendable {
    case captureCrosshair
    case textScanCrosshair
    case recordFrameCrosshair
    case panoramaScrollCrosshair
}

enum PointerResourceTint: Equatable, Hashable, Sendable {
    case white
    case purple
    case red
    case blue
}

enum PointerScaleVariant: Equatable, Sendable {
    case oneX
    case twoX
}

struct PointerResource: Equatable, Sendable {
    var purpose: PointerPurpose
    var shape: PointerResourceShape
    var tint: PointerResourceTint
    var hotspot: CGPoint
    var scaleVariants: [PointerScaleVariant]
}

enum PointerResourceCatalog {
    static func resource(for purpose: PointerPurpose) -> PointerResource {
        PointerResource(
            purpose: purpose,
            shape: shape(for: purpose),
            tint: tint(for: purpose),
            hotspot: CGPoint(x: 12, y: 12),
            scaleVariants: [.oneX, .twoX]
        )
    }

    private static func shape(for purpose: PointerPurpose) -> PointerResourceShape {
        switch purpose {
        case .screenshot, .zoom, .draw:
            return .captureCrosshair
        case .ocr:
            return .textScanCrosshair
        case .recordingSelection:
            return .recordFrameCrosshair
        case .panoramaSelection:
            return .panoramaScrollCrosshair
        }
    }

    private static func tint(for purpose: PointerPurpose) -> PointerResourceTint {
        switch purpose {
        case .screenshot, .zoom, .draw:
            return .white
        case .ocr:
            return .purple
        case .recordingSelection:
            return .red
        case .panoramaSelection:
            return .blue
        }
    }
}
