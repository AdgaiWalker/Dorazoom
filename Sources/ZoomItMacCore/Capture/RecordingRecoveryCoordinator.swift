import AppKit
import SwiftUI

final class FileRecordingRecoveryStore: RecordingRecoveryStoring {
    private let fileManager: FileManager
    private let directory: URL
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
    private let decoder = JSONDecoder()

    init(fileManager: FileManager = .default, directory: URL? = nil) {
        self.fileManager = fileManager
        self.directory = directory ?? (fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory)
            .appendingPathComponent("DoraZoom", isDirectory: true).appendingPathComponent("Recording Recovery", isDirectory: true)
    }

    func save(_ manifest: RecordingRecoveryManifest) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(manifest).write(to: manifestURL(id: manifest.id), options: .atomic)
    }

    func remove(id: String) throws {
        let url = manifestURL(id: id)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    func loadAll() throws -> [RecordingRecoveryManifest] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? decoder.decode(RecordingRecoveryManifest.self, from: $0) } }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func fileState(for manifest: RecordingRecoveryManifest) -> RecordingRecoveryFileState {
        guard fileManager.fileExists(atPath: manifest.temporaryPath) else { return .missing }
        let size = ((try? fileManager.attributesOfItem(atPath: manifest.temporaryPath)[.size]) as? NSNumber)?.int64Value ?? 0
        return manifest.phase == .finalized ? .finalizedMovie(byteCount: size) : .fragmentedMovie(byteCount: size)
    }

    func deleteMovie(for manifest: RecordingRecoveryManifest) throws {
        if fileManager.fileExists(atPath: manifest.temporaryPath) { try fileManager.removeItem(atPath: manifest.temporaryPath) }
    }

    private func manifestURL(id: String) -> URL { directory.appendingPathComponent(id).appendingPathExtension("json") }
}

@MainActor
final class RecordingRecoveryCoordinator: NSObject, NSWindowDelegate {
    private let store: RecordingRecoveryStoring
    private var pending: [RecordingRecoveryManifest] = []
    private var window: NSWindow?
    private var currentManifest: RecordingRecoveryManifest?

    init(store: RecordingRecoveryStoring) { self.store = store; super.init() }

    func presentPendingIfNeeded() { pending = (try? store.loadAll()) ?? []; presentNext() }

    private func presentNext() {
        while let manifest = pending.first {
            switch RecordingRecoveryPlanner.plan(manifest: manifest, file: store.fileState(for: manifest)) {
            case .discardManifest: try? store.remove(id: manifest.id); pending.removeFirst()
            case .recoverMovie(_, let isFinalized): presentWindow(manifest: manifest, isFinalized: isFinalized); return
            }
        }
    }

    private func presentWindow(manifest: RecordingRecoveryManifest, isFinalized: Bool) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 190), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = AppLocalization.string("recording.recovery.window.title", defaultValue: "Recover an Unfinished Recording")
        w.level = .normal; w.isReleasedWhenClosed = false; w.delegate = self
        let message = isFinalized
            ? AppLocalization.string("recording.recovery.message.finalized", defaultValue: "DoraZoom found a completed recording that has not been exported.")
            : AppLocalization.string("recording.recovery.message.fragmented", defaultValue: "DoraZoom found a fragmented MOV that may be recoverable through its last written fragment.")
        let hosting = NSHostingController(rootView: VStack(alignment: .leading, spacing: 18) {
            Text(message).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(AppLocalization.string("recording.recovery.action.recover_to", defaultValue: "Recover To…")) { [weak self] in self?.recoverPressed() }
                    .keyboardShortcut(.defaultAction)
                Button(AppLocalization.string("recording.recovery.action.discard", defaultValue: "Discard")) { [weak self] in self?.discardPressed() }
            }
        }.padding(24).frame(width: 460, alignment: .leading))
        hosting.sizingOptions = .preferredContentSize
        w.contentViewController = hosting
        w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        currentManifest = manifest; window = w
    }

    private func recoverPressed() {
        guard let m = currentManifest else { return }
        let tempURL = URL(fileURLWithPath: m.temporaryPath)
        while true {
            let p = NSSavePanel()
            p.nameFieldStringValue = AppLocalization.string("recording.recovery.suggested_filename", defaultValue: "DoraZoom Recovered.mov")
            p.allowedContentTypes = [.quickTimeMovie]
            p.canCreateDirectories = true
            guard p.runModal() == .OK, let dest = p.url else { return }
            do {
                try SafeFileExport.placeFile(from: tempURL, to: dest, preserveSource: false)
            } catch {
                if SafeFileExport.presentRecordingSaveFailureAlert(error: error, temporaryURL: tempURL) != .chooseAnotherLocation {
                    return
                }
                continue
            }
            try? store.remove(id: m.id)
            completeCurrent()
            return
        }
    }

    func windowWillClose(_ notification: Notification) {
        if currentManifest != nil {
            completeCurrent()
        }
    }

    private func discardPressed() {
        guard let m = currentManifest else { return }
        try? store.deleteMovie(for: m); try? store.remove(id: m.id); completeCurrent()
    }

    private func completeCurrent() {
        window?.delegate = nil
        window?.orderOut(nil); window = nil; currentManifest = nil
        if !pending.isEmpty { pending.removeFirst() }
        presentNext()
    }
}
