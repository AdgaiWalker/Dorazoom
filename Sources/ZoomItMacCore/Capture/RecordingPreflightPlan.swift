import Foundation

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
