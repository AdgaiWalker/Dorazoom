import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// MARK: - RecordingCaptureRequestPlan.swift

enum RecordingCaptureRequestFilter: Equatable, Sendable {
    case display(displayID: UInt32, excludingWindowIDs: [UInt32])
    case window(windowID: UInt32)
}

struct RecordingWindowDescriptor: Equatable, Sendable {
    var windowID: UInt32
    var ownerProcessID: Int32
    var displayID: UInt32
    var frameInDisplay: CGRect

    static func select(at localPointer: CGPoint, displayID: UInt32, displayOrigin: CGPoint,
                       candidatesFrontToBack: [WindowSnipCandidate], excluding ownProcessID: Int32) throws -> Self {
        let point = CGPoint(x: displayOrigin.x + localPointer.x, y: displayOrigin.y + localPointer.y)
        guard let match = WindowSnipCandidate.frontmost(at: point, in: candidatesFrontToBack, excluding: ownProcessID) else {
            throw RecordingCaptureRequestPlanError.noWindowAtPointer
        }
        return Self(windowID: match.windowID, ownerProcessID: match.ownerProcessID, displayID: displayID,
                    frameInDisplay: match.frame.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y))
    }

    func matches(id: UInt32, owner: Int32?, isOnScreen: Bool) -> Bool {
        windowID == id && ownerProcessID == owner && isOnScreen
    }
}

struct RecordingCaptureRequestPlan: Equatable, Sendable {
    var target: RecordingTarget; var filter: RecordingCaptureRequestFilter
    var displayID: UInt32; var window: RecordingWindowDescriptor?; var sourceRect: CGRect?
    var pixelWidth: Int; var pixelHeight: Int; var showsCursor: Bool

    // A window's on-screen position is for UI placement only. A desktop crop,
    // the zoom canvas and the final display snapshot can all contain other apps.
    var presentationRect: CGRect? { window?.frameInDisplay ?? sourceRect }
    var allowsDisplayFrames: Bool {
        if case .display = filter { return true }
        return false
    }
}

enum RecordingCaptureRequestPlanError: LocalizedError, Equatable {
    case displayNotFound(UInt32), noDisplayAvailable, noWindowAtPointer, windowNotFound(UInt32)
    case windowDisplayNotFound(windowID: UInt32, displayID: UInt32), invalidRegion(CGRect)

    var errorDescription: String? {
        switch self {
        case .displayNotFound(let id): AppLocalization.format("recording.error.plan.display_not_found", defaultValue: "Display %u is no longer available.", id)
        case .noDisplayAvailable: AppLocalization.string("recording.error.plan.no_display_available", defaultValue: "No display is available for recording.")
        case .noWindowAtPointer:
            AppLocalization.string("recording.error.plan.no_window_at_pointer", defaultValue: "Move the pointer over a window in another app and try again.")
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
            return make(target: target, filter: .display(displayID: displayID, excludingWindowIDs: excludingWindowIDs), display: d, window: nil, sourceRect: r, size: r.size)
        case .region(let x, let y, let w, let h):
            let r = CGRect(x: x, y: y, width: w, height: h)
            guard w > 0, h > 0 else { throw RecordingCaptureRequestPlanError.invalidRegion(r) }
            guard let d = displays.first else { throw RecordingCaptureRequestPlanError.noDisplayAvailable }
            return make(target: target, filter: .display(displayID: d.id, excludingWindowIDs: excludingWindowIDs), display: d, window: nil, sourceRect: r, size: r.size)
        case .window(let windowID):
            guard let win = windows.first(where: { $0.windowID == windowID }) else { throw RecordingCaptureRequestPlanError.windowNotFound(windowID) }
            guard let d = displays.first(where: { $0.id == win.displayID }) else {
                throw RecordingCaptureRequestPlanError.windowDisplayNotFound(windowID: windowID, displayID: win.displayID)
            }
            return make(target: target, filter: .window(windowID: windowID), display: d, window: win, sourceRect: nil, size: win.frameInDisplay.size)
        }
    }

    private static func make(target: RecordingTarget, filter: RecordingCaptureRequestFilter, display: DisplayDescriptor,
                             window: RecordingWindowDescriptor?, sourceRect: CGRect?, size: CGSize) -> RecordingCaptureRequestPlan {
        func pixels(_ length: CGFloat) -> Int {
            let value = Int(length * display.scaleFactor)
            // Single windows frequently have odd dimensions. H.264 needs even sizes.
            return window == nil ? value : max(2, value + value % 2)
        }
        return RecordingCaptureRequestPlan(target: target, filter: filter, displayID: display.id, window: window, sourceRect: sourceRect,
                                           pixelWidth: pixels(size.width), pixelHeight: pixels(size.height), showsCursor: true)
    }
}

// MARK: - RecordingOutputStrategy.swift

enum RecordingFileFormat: Equatable, Sendable { case mov, mp4, gif; static let `default`: RecordingFileFormat = .mov }
enum MovieContainer: Equatable, Sendable { case mov, mp4 }
enum MovieVideoCodec: Equatable, Sendable { case h264 }
enum MovieAudioCodec: Equatable, Sendable { case aac }

struct MovieRecordingProfile: Equatable, Sendable {
    var container: MovieContainer; var fileExtension: String
    var videoCodec: MovieVideoCodec; var audioCodec: MovieAudioCodec
    var audioSampleRate: Int = 48_000; var audioBitRate: Int = 128_000; var audioChannelCount: Int = 2
    var avFileType: AVFileType { container == .mov ? .mov : .mp4 }
    var saveContentType: UTType { container == .mov ? .quickTimeMovie : .mpeg4Movie }
}

enum RecordingFileNaming {
    static func suggestedMovieFilename(date: Date, profile: MovieRecordingProfile) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        return "DoraZoom \(f.string(from: date)).\(profile.fileExtension)"
    }
    static func temporaryMovieFilename(id: String = UUID().uuidString, profile: MovieRecordingProfile) -> String { "DoraZoom-\(id).\(profile.fileExtension)" }
    static func temporaryEditFilename(id: String = UUID().uuidString, profile: MovieRecordingProfile) -> String { "DoraZoom-edit-\(id).\(profile.fileExtension)" }
}

struct RecordingGifProfile: Equatable, Sendable {
    var fileExtension: String; var loopCount: Int; var colorDepthBits: Int
    static let zoomItDefault = RecordingGifProfile(fileExtension: "gif", loopCount: 0, colorDepthBits: 8)
    var saveContentType: UTType { .gif }
}

struct RecordingGifFramePlan: Equatable, Sendable { var frameID: String; var durationSeconds: Double }
struct RecordingGifOutputPlan: Equatable, Sendable { var profile: RecordingGifProfile; var frames: [RecordingGifFramePlan] }

protocol RecordingGifWriting: AnyObject { func writeGif(_ plan: RecordingGifOutputPlan) throws }
protocol RecordingMovieWriting: AnyObject { func writeMovie(_ profile: MovieRecordingProfile) throws }

enum RecordingOutputWriterRouter {
    static func write(format: RecordingFileFormat, gifFrames: [RecordingGifFramePlan], gifWriter: RecordingGifWriting, movieWriter: RecordingMovieWriting) throws {
        switch RecordingOutputStrategy.strategy(for: format) {
        case .movie(let profile): try movieWriter.writeMovie(profile)
        case .animatedImage(let profile): try gifWriter.writeGif(.init(profile: profile, frames: gifFrames))
        }
    }
}

enum RecordingOutputStrategy: Equatable, Sendable {
    case movie(MovieRecordingProfile), animatedImage(RecordingGifProfile)

    static var defaultMovieProfile: MovieRecordingProfile {
        guard case .movie(let p) = strategy(for: .default) else { preconditionFailure("Default recording format must use movie pipeline") }
        return p
    }

    static func strategy(for format: RecordingFileFormat) -> RecordingOutputStrategy {
        switch format {
        case .mov: .movie(.init(container: .mov, fileExtension: "mov", videoCodec: .h264, audioCodec: .aac))
        case .mp4: .movie(.init(container: .mp4, fileExtension: "mp4", videoCodec: .h264, audioCodec: .aac))
        case .gif: .animatedImage(.zoomItDefault)
        }
    }
}

// MARK: - RecordingMediaInputPlan.swift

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

// MARK: - RecordingInputOverlayPlan.swift

struct RecordingInputOverlayOptions: Equatable, Sendable { var showClicks: Bool; var showShortcuts: Bool }
enum RecordingMouseButton: Equatable, Sendable { case primary, secondary, other }

struct RecordingInputModifiers: OptionSet, Equatable, Sendable {
    let rawValue: UInt8
    static let control = RecordingInputModifiers(rawValue: 1 << 0)
    static let option = RecordingInputModifiers(rawValue: 1 << 1)
    static let shift = RecordingInputModifiers(rawValue: 1 << 2)
    static let command = RecordingInputModifiers(rawValue: 1 << 3)
}

enum RecordingSpecialKey: String, Equatable, Sendable {
    case tab = "Tab", escape = "Escape", enter = "Return", delete = "Delete"
    case leftArrow = "←", rightArrow = "→", downArrow = "↓", upArrow = "↑"
    var localizedLabel: String {
        switch self {
        case .tab: AppLocalization.string("recording.input_overlay.key.tab", defaultValue: "Tab")
        case .escape: AppLocalization.string("recording.input_overlay.key.escape", defaultValue: "Escape")
        case .enter: AppLocalization.string("recording.input_overlay.key.return", defaultValue: "Return")
        case .delete: AppLocalization.string("recording.input_overlay.key.delete", defaultValue: "Delete")
        case .leftArrow, .rightArrow, .downArrow, .upArrow: rawValue
        }
    }
}

enum RecordingInputKey: Equatable, Sendable { case character(String), special(RecordingSpecialKey) }

enum RecordingInputEvent: Equatable, Sendable {
    case click(point: CGPoint, button: RecordingMouseButton, uptime: TimeInterval, isAuthorized: Bool)
    case keyDown(key: RecordingInputKey, modifiers: RecordingInputModifiers, uptime: TimeInterval, isAuthorized: Bool)
    var uptime: TimeInterval { switch self { case .click(_, _, let t, _), .keyDown(_, _, let t, _): t } }
}

enum RecordingInputOverlayPresentation: Equatable, Sendable {
    case clickHighlight(center: CGPoint, duration: TimeInterval)
    case shortcut(label: String, duration: TimeInterval)
    var duration: TimeInterval { switch self { case .clickHighlight(_, let d), .shortcut(_, let d): d } }
}

enum RecordingInputOverlayPolicy {
    static let clickDuration: TimeInterval = 0.55
    static let shortcutDuration: TimeInterval = 1.2

    static func presentation(for event: RecordingInputEvent, options: RecordingInputOverlayOptions) -> RecordingInputOverlayPresentation? {
        switch event {
        case .click(let pt, _, _, let auth):
            return (options.showClicks && auth) ? .clickHighlight(center: pt, duration: clickDuration) : nil
        case .keyDown(let key, let mods, _, let auth):
            guard options.showShortcuts, auth, !mods.intersection([.control, .option, .command]).isEmpty else { return nil }
            if case .character = key, !mods.contains(.command), !mods.contains(.control) { return nil }
            let prefix = (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "") + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.command) ? "⌘" : "")
            let tail = switch key { case .character(let c): c.uppercased(); case .special(let k): k.localizedLabel }
            return .shortcut(label: prefix + tail, duration: shortcutDuration)
        }
    }
}

struct RecordingInputOverlayTimeline: Equatable, Sendable {
    private struct Entry: Equatable, Sendable { var presentation: RecordingInputOverlayPresentation; var expiresAt: TimeInterval }
    private var entries: [Entry] = []

    @discardableResult
    mutating func accept(_ event: RecordingInputEvent, options: RecordingInputOverlayOptions) -> Bool {
        guard let p = RecordingInputOverlayPolicy.presentation(for: event, options: options) else { return false }
        entries.append(Entry(presentation: p, expiresAt: event.uptime + p.duration)); return true
    }

    mutating func activePresentations(at uptime: TimeInterval) -> [RecordingInputOverlayPresentation] {
        entries.removeAll { $0.expiresAt <= uptime }; return entries.map(\.presentation)
    }
}

// MARK: - RecordingRecoveryPlan.swift

protocol RecordingRecoveryStoring: AnyObject {
    func save(_ manifest: RecordingRecoveryManifest) throws
    func remove(id: String) throws
    func loadAll() throws -> [RecordingRecoveryManifest]
    func fileState(for manifest: RecordingRecoveryManifest) -> RecordingRecoveryFileState
    func deleteMovie(for manifest: RecordingRecoveryManifest) throws
}

enum RecordingFragmentPolicy { static let movieFragmentIntervalSeconds: TimeInterval = 2 }
enum RecordingRecoveryPhase: String, Codable, Equatable, Sendable { case recording, paused, finalizing, finalized }

struct RecordingRecoveryManifest: Codable, Equatable, Sendable {
    var id: String; var temporaryPath: String; var createdAt: Date
    var phase: RecordingRecoveryPhase; var fragmentIntervalSeconds: TimeInterval
    var isPermanentHistory: Bool { false }
    static func start(id: String, temporaryPath: String, createdAt: Date) -> RecordingRecoveryManifest {
        .init(id: id, temporaryPath: temporaryPath, createdAt: createdAt, phase: .recording,
              fragmentIntervalSeconds: RecordingFragmentPolicy.movieFragmentIntervalSeconds)
    }
}

final class RecordingRecoverySession {
    private let store: RecordingRecoveryStoring
    private let now: () -> Date
    private let makeID: () -> String
    private(set) var activeManifest: RecordingRecoveryManifest?

    init(store: RecordingRecoveryStoring, now: @escaping () -> Date = Date.init, makeID: @escaping () -> String = { UUID().uuidString }) {
        self.store = store; self.now = now; self.makeID = makeID
    }

    func start(temporaryURL: URL) throws { try persist(.start(id: makeID(), temporaryPath: temporaryURL.path, createdAt: now())) }
    func setPhase(_ phase: RecordingRecoveryPhase) throws { guard var m = activeManifest else { return }; m.phase = phase; try persist(m) }
    func replaceTemporaryURL(_ url: URL) throws { guard var m = activeManifest else { return }; m.temporaryPath = url.path; try persist(m) }

    func clearAfterSuccessfulDisposition() throws {
        guard let m = activeManifest else { return }
        try store.remove(id: m.id); activeManifest = nil
    }

    private func persist(_ manifest: RecordingRecoveryManifest) throws { try store.save(manifest); activeManifest = manifest }
}

enum RecordingRecoveryFileState: Equatable, Sendable { case missing, fragmentedMovie(byteCount: Int64), finalizedMovie(byteCount: Int64) }
enum RecordingRecoveryDiscardReason: Equatable, Sendable { case movieMissing, movieEmpty }
enum RecordingRecoveryActionPlan: Equatable, Sendable { case recoverMovie(path: String, isFinalized: Bool), discardManifest(reason: RecordingRecoveryDiscardReason) }

enum RecordingRecoveryPlanner {
    static func plan(manifest: RecordingRecoveryManifest, file: RecordingRecoveryFileState) -> RecordingRecoveryActionPlan {
        switch file {
        case .missing: .discardManifest(reason: .movieMissing)
        case .fragmentedMovie(let b) where b <= 0: .discardManifest(reason: .movieEmpty)
        case .finalizedMovie(let b) where b <= 0: .discardManifest(reason: .movieEmpty)
        case .fragmentedMovie: .recoverMovie(path: manifest.temporaryPath, isFinalized: false)
        case .finalizedMovie: .recoverMovie(path: manifest.temporaryPath, isFinalized: manifest.phase == .finalized)
        }
    }
}

enum RecordingRecoverySimulationOperation: Equatable, Sendable { case save(String), remove(String) }

struct RecordingRecoverySimulationStore: Equatable, Sendable {
    private var manifestsByID: [String: RecordingRecoveryManifest] = [:]
    private(set) var operations: [RecordingRecoverySimulationOperation] = []
    let platformBoundary = AutomationPlatformBoundary.simulatedOnly

    mutating func save(_ manifest: RecordingRecoveryManifest) throws { manifestsByID[manifest.id] = manifest; operations.append(.save(manifest.id)) }
    mutating func remove(id: String) throws { manifestsByID[id] = nil; operations.append(.remove(id)) }
    func loadAll() throws -> [RecordingRecoveryManifest] {
        manifestsByID.values.sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id < $1.id }
    }
}

// MARK: - RecordingPreflightPlan.swift

struct RecordingPreflightAudioSelection: Equatable, Sendable {
    var systemAudio: Bool
    var microphone: Bool
    init(settings: AppSettings) { systemAudio = settings.recordSystemAudio; microphone = settings.recordMicrophone }
    func apply(to settings: inout AppSettings) { settings.recordSystemAudio = systemAudio; settings.recordMicrophone = microphone }
}

enum RecordingPreflightPermission: Equatable, Sendable { case notRequested, allowed, denied }
enum RecordingPreflightAvailability: Equatable, Sendable { case available, unavailable }
enum RecordingPreflightLevel: Equatable, Sendable { case audible(Float), silent, unknown, notApplicable }
enum RecordingPreflightSource: Equatable, Sendable {
    case disabled
    case enabled(permission: RecordingPreflightPermission, availability: RecordingPreflightAvailability, level: RecordingPreflightLevel)
}

struct RecordingPreflightInput: Equatable, Sendable {
    var targetName: String
    var targetAvailable: Bool
    var availableDiskBytes: Int64
    var requiredDiskBytes: Int64
    var systemAudio: RecordingPreflightSource
    var microphone: RecordingPreflightSource
    var camera: RecordingPreflightSource
}

enum RecordingPreflightDecision: Equatable, Sendable { case ready, requiresConfirmation, blocked }
enum RecordingPreflightIssue: Equatable, Sendable {
    case targetUnavailable, insufficientDisk(requiredBytes: Int64, availableBytes: Int64)
    case systemAudioPermissionRequired, systemAudioUnavailable, systemAudioSilent
    case microphonePermissionRequired, microphoneUnavailable, microphoneSilent
    case cameraPermissionRequired, cameraUnavailable
}
enum RecordingPreflightRowKind: Equatable, Sendable { case target, disk, systemAudio, microphone, camera }
enum RecordingPreflightRowStatus: Equatable, Sendable { case ready, disabled, warning, blocked }
struct RecordingPreflightRow: Equatable, Sendable { var kind: RecordingPreflightRowKind; var status: RecordingPreflightRowStatus; var detail: String }

struct RecordingPreflightPlan: Equatable, Sendable {
    var decision: RecordingPreflightDecision
    var issues: [RecordingPreflightIssue]
    var rows: [RecordingPreflightRow]
    var requestsOptionalPermission: Bool
    var platformBoundary: AutomationPlatformBoundary
    func row(for kind: RecordingPreflightRowKind) -> RecordingPreflightRow? { rows.first { $0.kind == kind } }
}

enum RecordingPreflightPlanner {
    static func plan(_ input: RecordingPreflightInput) -> RecordingPreflightPlan {
        var issues: [RecordingPreflightIssue] = [], rows: [RecordingPreflightRow] = []

        if input.targetAvailable {
            rows.append(.init(kind: .target, status: .ready, detail: input.targetName))
        } else {
            issues.append(.targetUnavailable)
            rows.append(.init(kind: .target, status: .blocked, detail: AppLocalization.string("recording.preflight.detail.target_unavailable", defaultValue: "The recording target is no longer available")))
        }

        if input.availableDiskBytes >= input.requiredDiskBytes {
            rows.append(.init(kind: .disk, status: .ready, detail: AppLocalization.string("recording.preflight.detail.disk_ready", defaultValue: "Enough space is available")))
        } else {
            issues.append(.insufficientDisk(requiredBytes: input.requiredDiskBytes, availableBytes: input.availableDiskBytes))
            rows.append(.init(kind: .disk, status: .blocked, detail: AppLocalization.string("recording.preflight.detail.disk_insufficient", defaultValue: "Not enough space is available")))
        }

        rows.append(sourceRow(kind: .systemAudio, source: input.systemAudio, issues: &issues))
        rows.append(sourceRow(kind: .microphone, source: input.microphone, issues: &issues))
        rows.append(sourceRow(kind: .camera, source: input.camera, issues: &issues))

        let decision: RecordingPreflightDecision = rows.contains { $0.status == .blocked }
            ? .blocked : (rows.contains { $0.status == .warning } ? .requiresConfirmation : .ready)
        return RecordingPreflightPlan(
            decision: decision, issues: issues, rows: rows,
            requestsOptionalPermission: issues.contains(.microphonePermissionRequired) || issues.contains(.cameraPermissionRequired),
            platformBoundary: .simulatedOnly
        )
    }

    private static func sourceRow(kind: RecordingPreflightRowKind, source: RecordingPreflightSource, issues: inout [RecordingPreflightIssue]) -> RecordingPreflightRow {
        guard case let .enabled(permission, availability, level) = source else {
            return .init(kind: kind, status: .disabled, detail: AppLocalization.string("recording.preflight.detail.disabled", defaultValue: "Not enabled"))
        }
        guard permission == .allowed else {
            issues.append(kind == .systemAudio ? .systemAudioPermissionRequired : (kind == .microphone ? .microphonePermissionRequired : (kind == .camera ? .cameraPermissionRequired : .targetUnavailable)))
            return .init(kind: kind, status: .blocked, detail: AppLocalization.string("recording.preflight.detail.permission_required", defaultValue: "Permission is required"))
        }
        guard availability == .available else {
            issues.append(kind == .systemAudio ? .systemAudioUnavailable : (kind == .microphone ? .microphoneUnavailable : (kind == .camera ? .cameraUnavailable : .targetUnavailable)))
            return .init(kind: kind, status: .blocked, detail: AppLocalization.string("recording.preflight.detail.input_unavailable", defaultValue: "The input is unavailable"))
        }
        switch level {
        case .silent:
            if kind == .systemAudio { issues.append(.systemAudioSilent) } else if kind == .microphone { issues.append(.microphoneSilent) }
            return .init(kind: kind, status: .warning, detail: AppLocalization.string("recording.preflight.detail.silent", defaultValue: "No sound detected"))
        case .unknown:
            return .init(kind: kind, status: .warning, detail: AppLocalization.string("recording.preflight.detail.level_unknown", defaultValue: "The current level could not be confirmed"))
        case .audible(let level):
            return .init(kind: kind, status: .ready, detail: AppLocalization.format("recording.preflight.detail.level_percent", defaultValue: "Level %d%%", Int(level * 100)))
        case .notApplicable:
            return .init(kind: kind, status: .ready, detail: AppLocalization.string("recording.preflight.detail.ready", defaultValue: "Ready"))
        }
    }
}
