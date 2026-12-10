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