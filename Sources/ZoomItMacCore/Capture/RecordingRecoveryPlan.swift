import Foundation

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
