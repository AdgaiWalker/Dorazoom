import AppKit
import Foundation

enum RecordingSaveFailureChoice: Equatable, Sendable {
    case chooseAnotherLocation
    case revealTemporaryFile
    case keepForLater
}

enum SafeFileExport {
    /// Returns true when `lhs` and `rhs` refer to the exact same underlying
    /// filesystem object — handling `/var` ↔ `/private/var` symlinks, APFS
    /// case-insensitive aliases, and hardlinks.
    static func areSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs.standardizedFileURL == rhs.standardizedFileURL {
            return true
        }
        if lhs.resolvingSymlinksInPath().standardizedFileURL == rhs.resolvingSymlinksInPath().standardizedFileURL {
            return true
        }
        if let lhsID = try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           let rhsID = try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
           lhsID.isEqual(rhsID) {
            return true
        }
        return false
    }

    /// Places an exported media file at `destinationURL` without ever deleting
    /// an existing file at `destinationURL` before replacement succeeds, and
    /// without destroying `sourceURL` if the write fails.
    static func placeFile(
        from sourceURL: URL,
        to destinationURL: URL,
        preserveSource: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        if areSameFile(sourceURL, destinationURL) {
            return
        }

        let destinationFolder = destinationURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: destinationFolder.path) {
            try fileManager.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        }

        if fileManager.fileExists(atPath: destinationURL.path) {
            let replacementDir = try fileManager.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: destinationURL,
                create: true
            )
            defer {
                try? fileManager.removeItem(at: replacementDir)
            }
            let stagingURL = replacementDir.appendingPathComponent(destinationURL.lastPathComponent)
            try fileManager.copyItem(at: sourceURL, to: stagingURL)
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingURL)
            if !preserveSource, !areSameFile(sourceURL, destinationURL) {
                try? fileManager.removeItem(at: sourceURL)
            }
        } else if preserveSource {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } else {
            try fileManager.moveItem(at: sourceURL, to: destinationURL)
        }
    }

    @MainActor
    static func presentRecordingSaveFailureAlert(
        error: Error,
        temporaryURL: URL
    ) -> RecordingSaveFailureChoice {
        AppPresentation.activateAppIfInteractive()
        let alert = NSAlert()
        alert.messageText = AppLocalization.string(
            "recording.save_failure.title",
            defaultValue: "DoraZoom could not save the recording"
        )
        alert.informativeText = error.localizedDescription + "\n\n" + AppLocalization.string(
            "recording.save_failure.preserved_notice",
            defaultValue: "Your recording is still preserved in a temporary file, so no footage was lost."
        )
        alert.addButton(withTitle: AppLocalization.string(
            "recording.save_failure.choose_another",
            defaultValue: "Choose Another Location…"
        ))
        alert.addButton(withTitle: AppLocalization.string(
            "recording.save_failure.reveal_temp",
            defaultValue: "Show Temporary File in Finder"
        ))
        alert.addButton(withTitle: AppLocalization.string(
            "recording.save_failure.keep_for_later",
            defaultValue: "Keep for Later"
        ))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .chooseAnotherLocation
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([temporaryURL])
            return .revealTemporaryFile
        default:
            return .keepForLater
        }
    }
}
