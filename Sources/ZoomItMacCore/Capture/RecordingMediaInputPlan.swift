import Foundation

enum RecordingMediaSource: Equatable, Sendable { case video, systemAudio, microphone, webcam }
enum RecordingMediaPermissionRequest: Equatable, Sendable { case microphone, camera }
struct RecordingMediaInputPermissions: Equatable, Sendable { var microphone: MicrophonePermission; var camera: MicrophonePermission }
struct RecordingMediaSample: Equatable, Sendable { var source: RecordingMediaSource; var sourceTimestampSeconds: Double; var durationSeconds: Double }
struct RecordingMediaTimelineEntry: Equatable, Sendable { var source: RecordingMediaSource; var presentationSeconds: Double; var durationSeconds: Double }

struct RecordingMediaInputPlan: Equatable, Sendable {
    var includesSystemAudio: Bool; var includesMicrophone: Bool; var includesWebcam: Bool
    var permissionRequests: [RecordingMediaPermissionRequest]
    var timeline: [RecordingMediaTimelineEntry]
    var platformBoundary: AutomationPlatformBoundary
}

enum RecordingMediaInputPlanner {
    static func plan(settings: AppSettings, permissions: RecordingMediaInputPermissions, samples: [RecordingMediaSample]) -> RecordingMediaInputPlan {
        var requests: [RecordingMediaPermissionRequest] = []
        let incMic = settings.recordMicrophone && permissions.microphone == .granted
        if settings.recordMicrophone && permissions.microphone == .notDetermined { requests.append(.microphone) }
        let incCam = settings.webcamEnabled && permissions.camera == .granted
        if settings.webcamEnabled && permissions.camera == .notDetermined { requests.append(.camera) }

        var enabled: Set<RecordingMediaSource> = [.video]
        if settings.recordSystemAudio { enabled.insert(.systemAudio) }
        if incMic { enabled.insert(.microphone) }
        if incCam { enabled.insert(.webcam) }

        let active = samples.filter { enabled.contains($0.source) }
        let origin = active.map(\.sourceTimestampSeconds).min() ?? 0
        let timeline = active.map {
            RecordingMediaTimelineEntry(source: $0.source, presentationSeconds: (($0.sourceTimestampSeconds - origin) * 100).rounded() / 100,
                                        durationSeconds: ($0.durationSeconds * 100).rounded() / 100)
        }
        return RecordingMediaInputPlan(includesSystemAudio: settings.recordSystemAudio, includesMicrophone: incMic,
                                       includesWebcam: incCam, permissionRequests: requests, timeline: timeline, platformBoundary: .simulatedOnly)
    }
}

enum RecordingWebcamPictureInPicturePlanner {
    static func initialFrame(area: CGRect, position: WebcamOverlayController.Position,
                             size: WebcamOverlayController.Size, shape: WebcamOverlayController.Shape,
                             cameraAspectRatio: CGFloat) -> CGRect {
        guard let frac = size.widthFraction else { return area.integral }
        let m: CGFloat = 8
        var w = area.width * frac, h = shape.isSquare ? w : w / max(cameraAspectRatio, 0.01)
        let maxW = max(1, area.width - 2 * m), maxH = max(1, area.height - 2 * m)
        if w > maxW || h > maxH { let s = min(maxW / w, maxH / h, 1); w *= s; h *= s }
        let origin: CGPoint = switch position {
        case .topLeft: CGPoint(x: area.minX + m, y: area.maxY - m - h)
        case .topRight: CGPoint(x: area.maxX - m - w, y: area.maxY - m - h)
        case .bottomLeft: CGPoint(x: area.minX + m, y: area.minY + m)
        case .bottomRight: CGPoint(x: area.maxX - m - w, y: area.minY + m)
        case .center: CGPoint(x: area.midX - w / 2, y: area.midY - h / 2)
        }
        return CGRect(origin: origin, size: CGSize(width: w, height: h)).integral
    }

    static func draggedFrame(mouseOnScreen: CGPoint, grabOffset: CGSize, currentSize: CGSize, area: CGRect) -> CGRect {
        let p = CGPoint(x: mouseOnScreen.x - grabOffset.width, y: mouseOnScreen.y - grabOffset.height), m: CGFloat = 8
        let corners = [
            CGPoint(x: area.minX + m, y: area.minY + m), CGPoint(x: area.maxX - m - currentSize.width, y: area.minY + m),
            CGPoint(x: area.minX + m, y: area.maxY - m - currentSize.height), CGPoint(x: area.maxX - m - currentSize.width, y: area.maxY - m - currentSize.height)
        ]
        let nearest = corners.min { pow($0.x - p.x, 2) + pow($0.y - p.y, 2) < pow($1.x - p.x, 2) + pow($1.y - p.y, 2) } ?? p
        return CGRect(origin: nearest, size: currentSize).integral
    }
}
