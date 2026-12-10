import CoreGraphics
import Foundation

enum RecordingCaptureRequestFilter: Equatable, Sendable {
    case display(displayID: UInt32, excludingWindowIDs: [UInt32])
    case window(windowID: UInt32)
}

struct RecordingWindowDescriptor: Equatable, Sendable { var windowID: UInt32; var displayID: UInt32; var frameInDisplay: CGRect }

struct RecordingCaptureRequestPlan: Equatable, Sendable {
    var target: RecordingTarget; var filter: RecordingCaptureRequestFilter
    var displayID: UInt32; var windowID: UInt32?; var sourceRect: CGRect?
    var pixelWidth: Int; var pixelHeight: Int; var showsCursor: Bool
}

enum RecordingCaptureRequestPlanError: LocalizedError, Equatable {
    case displayNotFound(UInt32), noDisplayAvailable, windowNotFound(UInt32)
    case windowDisplayNotFound(windowID: UInt32, displayID: UInt32), invalidRegion(CGRect)

    var errorDescription: String? {
        switch self {
        case .displayNotFound(let id): AppLocalization.format("recording.error.plan.display_not_found", defaultValue: "Display %u is no longer available.", id)
        case .noDisplayAvailable: AppLocalization.string("recording.error.plan.no_display_available", defaultValue: "No display is available for recording.")
        case .windowNotFound(let id): AppLocalization.format("recording.error.plan.window_not_found", defaultValue: "Window %u is no longer available for recording.", id)
        case .windowDisplayNotFound(let wid, let did):
            AppLocalization.format("recording.error.plan.window_display_not_found", defaultValue: "Window %u belongs to display %u, which is no longer available.", wid, did)
        case .invalidRegion(let r):
            AppLocalization.format("recording.error.plan.invalid_region", defaultValue: "The selected recording region is invalid (%.0f × %.0f).", Double(r.width), Double(r.height))
        }
    }
}

enum RecordingCaptureRequestPlanner {
    static func plan(target: RecordingTarget, displays: [DisplayDescriptor], windows: [RecordingWindowDescriptor],
                     excludingWindowIDs: [UInt32] = []) throws -> RecordingCaptureRequestPlan {
        switch target {
        case .fullScreen(let displayID):
            guard let d = displays.first(where: { $0.id == displayID }) else { throw RecordingCaptureRequestPlanError.displayNotFound(displayID) }
            let r = CGRect(origin: .zero, size: d.frame.size)
            return make(target: target, filter: .display(displayID: displayID, excludingWindowIDs: excludingWindowIDs), display: d, windowID: nil, sourceRect: r, size: r.size)
        case .region(let x, let y, let w, let h):
            let r = CGRect(x: x, y: y, width: w, height: h)
            guard w > 0, h > 0 else { throw RecordingCaptureRequestPlanError.invalidRegion(r) }
            guard let d = displays.first else { throw RecordingCaptureRequestPlanError.noDisplayAvailable }
            return make(target: target, filter: .display(displayID: d.id, excludingWindowIDs: excludingWindowIDs), display: d, windowID: nil, sourceRect: r, size: r.size)
        case .window(let windowID):
            guard let win = windows.first(where: { $0.windowID == windowID }) else { throw RecordingCaptureRequestPlanError.windowNotFound(windowID) }
            guard let d = displays.first(where: { $0.id == win.displayID }) else {
                throw RecordingCaptureRequestPlanError.windowDisplayNotFound(windowID: windowID, displayID: win.displayID)
            }
            return make(target: target, filter: .window(windowID: windowID), display: d, windowID: windowID, sourceRect: nil, size: win.frameInDisplay.size)
        }
    }

    private static func make(target: RecordingTarget, filter: RecordingCaptureRequestFilter, display: DisplayDescriptor,
                             windowID: UInt32?, sourceRect: CGRect?, size: CGSize) -> RecordingCaptureRequestPlan {
        RecordingCaptureRequestPlan(target: target, filter: filter, displayID: display.id, windowID: windowID, sourceRect: sourceRect,
                                    pixelWidth: Int(size.width * display.scaleFactor), pixelHeight: Int(size.height * display.scaleFactor), showsCursor: true)
    }
}
