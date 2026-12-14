import AppKit
@preconcurrency import ScreenCaptureKit

enum WindowCaptureError: LocalizedError, Equatable {
    case windowDisappeared(UInt32)
    case imageCreationFailed

    var errorDescription: String? {
        switch self {
        case .windowDisappeared(let windowID):
            AppLocalization.format(
                "capture.error.window.disappeared",
                defaultValue: "Window %u is no longer available.",
                windowID
            )
        case .imageCreationFailed:
            AppLocalization.string(
                "capture.error.window.image_creation_failed",
                defaultValue: "The window image could not be created."
            )
        }
    }
}

@MainActor
protocol WindowCaptureService {
    func candidatesFrontToBack() async throws -> [WindowSnipCandidate]
    func pointerLocation() -> CGPoint
    func recordingWindow(on display: DisplayDescriptor) throws -> RecordingWindowDescriptor
    func capture(_ plan: WindowSnipRequestPlan) async throws -> CGImage
}

@MainActor
final class ScreenCaptureKitWindowCaptureService: WindowCaptureService {
    func recordingWindow(on display: DisplayDescriptor) throws -> RecordingWindowDescriptor {
        // Freeze the hit test before showing preflight. Quartz supplies z-order and
        // global top-left coordinates, including displays above the main screen.
        let pointer = MultiDisplayTargetingPolicy.localTopLeftPoint(fromAppKitPoint: NSEvent.mouseLocation, in: display)
        let bounds = CGDisplayBounds(display.id)
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let candidates = (info as? [[String: Any]] ?? []).compactMap {
            WindowSnipCandidate(onScreenInfo: $0, scaleFactor: display.scaleFactor)
        }
        return try RecordingWindowDescriptor.select(
            at: pointer, displayID: display.id, displayOrigin: bounds.origin,
            candidatesFrontToBack: candidates, excluding: ProcessInfo.processInfo.processIdentifier
        )
    }

    func candidatesFrontToBack() async throws -> [WindowSnipCandidate] {
        let content = try await DisplayCaptureEngine.shared.shareableContent(excludingDesktopWindows: true)
        return content.windows.map { window in
            WindowSnipCandidate(
                windowID: window.windowID,
                ownerProcessID: window.owningApplication?.processID ?? -1,
                frame: window.frame,
                layer: window.windowLayer,
                isOnScreen: window.isOnScreen,
                scaleFactor: scaleFactor(forScreenCaptureFrame: window.frame)
            )
        }
    }

    func pointerLocation() -> CGPoint {
        MultiDisplayTargetingPolicy.screenCapturePoint(
            fromAppKitPoint: NSEvent.mouseLocation,
            displayFrames: NSScreen.screens.map(\.frame)
        )
    }

    func capture(_ plan: WindowSnipRequestPlan) async throws -> CGImage {
        let content = try await DisplayCaptureEngine.shared.shareableContent(excludingDesktopWindows: true)
        guard let window = content.windows.first(where: { $0.windowID == plan.windowID }) else {
            throw WindowCaptureError.windowDisappeared(plan.windowID)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = plan.pixelWidth
        configuration.height = plan.pixelHeight
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = !plan.includeShadow
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        return image
    }

    private func scaleFactor(forScreenCaptureFrame frame: CGRect) -> CGFloat {
        let centerInAppKit = MultiDisplayTargetingPolicy.appKitPoint(
            fromScreenCapturePoint: CGPoint(x: frame.midX, y: frame.midY),
            displayFrames: NSScreen.screens.map(\.frame)
        )
        return NSScreen.screens.first(where: { $0.frame.contains(centerInAppKit) })?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 1
    }
}

extension WindowSnipCandidate {
    init?(onScreenInfo row: [String: Any], scaleFactor: CGFloat) {
        guard let id = row[kCGWindowNumber as String] as? UInt32, id != kCGNullWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? Int32, pid > 0,
              let layer = row[kCGWindowLayer as String] as? Int, layer == 0,
              (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let values = row[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: values as CFDictionary),
              !frame.isEmpty, !frame.isInfinite else { return nil }
        self.init(windowID: id, ownerProcessID: pid, frame: frame, layer: layer, isOnScreen: true, scaleFactor: scaleFactor)
    }
}
