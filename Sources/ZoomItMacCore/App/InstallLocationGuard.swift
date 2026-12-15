import AppKit
import Foundation

struct InstallLocationAssessment: Equatable, Sendable {
    var needsMoveToApplications: Bool
    var duplicateBundleURLs: [URL]

    var hasDuplicates: Bool { !duplicateBundleURLs.isEmpty }
}

/// Pure policy evaluating whether DoraZoom is running from a volatile location
/// (mounted DMG, App Translocation sandbox, Downloads, Desktop) or colliding
/// with duplicate installations of the same bundle identifier.
enum InstallLocationPolicy {
    static func assess(
        bundleURL: URL,
        registeredBundleURLs: [URL],
        homeDirectoryPath: String = NSHomeDirectory(),
        isAppStoreBuild: Bool = Self.currentIsAppStoreBuild
    ) -> InstallLocationAssessment {
        let current = bundleURL.standardizedFileURL
        let needsMove = !isAppStoreBuild && isVolatileInstallPath(current.path, homeDirectoryPath: homeDirectoryPath)
        let duplicates = findDuplicateBundles(
            currentBundleURL: current,
            registeredBundleURLs: registeredBundleURLs
        )
        return InstallLocationAssessment(
            needsMoveToApplications: needsMove,
            duplicateBundleURLs: duplicates
        )
    }

    static var currentIsAppStoreBuild: Bool {
#if DORAZOOM_APP_STORE
        true
#else
        false
#endif
    }

    static func isVolatileInstallPath(_ path: String, homeDirectoryPath: String) -> Bool {
        guard path.hasSuffix(".app") else { return false }
        // Never nag developers running builds out of SwiftPM/Xcode build folders.
        if isDeveloperBuildArtifactPath(path) { return false }
        if path.hasPrefix("/Applications/") { return false }
        let userApps = homeDirectoryPath.hasSuffix("/")
            ? homeDirectoryPath + "Applications/"
            : homeDirectoryPath + "/Applications/"
        if path.hasPrefix(userApps) { return false }

        if path.hasPrefix("/Volumes/") { return true }
        if path.contains("/AppTranslocation/") { return true }

        let downloads = homeDirectoryPath.hasSuffix("/")
            ? homeDirectoryPath + "Downloads/"
            : homeDirectoryPath + "/Downloads/"
        let desktop = homeDirectoryPath.hasSuffix("/")
            ? homeDirectoryPath + "Desktop/"
            : homeDirectoryPath + "/Desktop/"
        return path.hasPrefix(downloads) || path.hasPrefix(desktop)
    }

    static func findDuplicateBundles(
        currentBundleURL: URL,
        registeredBundleURLs: [URL]
    ) -> [URL] {
        let currentPath = currentBundleURL.standardizedFileURL.path
        var seen: Set<String> = [currentPath]
        var duplicates: [URL] = []

        for candidate in registeredBundleURLs {
            let std = candidate.standardizedFileURL
            let path = std.path
            guard path.hasSuffix(".app"), !seen.contains(path) else { continue }
            guard !isIgnoredDuplicatePath(path) else { continue }
            seen.insert(path)
            duplicates.append(std)
        }
        return duplicates.sorted { $0.path < $1.path }
    }

    private static func isDeveloperBuildArtifactPath(_ path: String) -> Bool {
        path.contains("/.build/")
            || path.contains("/DerivedData/")
            || path.contains("/Xcode/Archives/")
    }

    private static func isIgnoredDuplicatePath(_ path: String) -> Bool {
        path.contains("/.Trash/")
            || path.contains("/Library/Caches/com.apple.SwiftUI.Drag-")
            || isDeveloperBuildArtifactPath(path)
    }
}

@MainActor
enum InstallLocationGuard {
    private static let declinedMoveVersionKey = "installGuard.declinedMoveVersion"

    static func currentAssessment(
        bundleURL: URL = Bundle.main.bundleURL,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> InstallLocationAssessment {
        let registered: [URL]
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            registered = NSWorkspace.shared
                .urlsForApplications(withBundleIdentifier: bundleIdentifier)
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        } else {
            registered = []
        }
        return InstallLocationPolicy.assess(
            bundleURL: bundleURL,
            registeredBundleURLs: registered
        )
    }

    static func revealDuplicateBundles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

#if !DORAZOOM_APP_STORE
    /// Prompts once per version if the user launched DoraZoom directly out of
    /// a mounted DMG, App Translocation, Downloads, or Desktop, offering a
    /// single-click move into Applications and clean relaunch.
    /// Returns `true` when the app is moving and terminating.
    @discardableResult
    static func promptToMoveToApplicationsIfNeeded(
        defaults: UserDefaults = .standard,
        bundleURL: URL = Bundle.main.bundleURL,
        currentVersion: String = AppInfo.version
    ) -> Bool {
        let assessment = currentAssessment(bundleURL: bundleURL)
        guard assessment.needsMoveToApplications else { return false }
        if defaults.string(forKey: declinedMoveVersionKey) == currentVersion { return false }

        let alert = NSAlert()
        alert.messageText = AppLocalization.string(
            "install_guard.move_title",
            defaultValue: "Move DoraZoom to Applications?"
        )
        alert.informativeText = AppLocalization.string(
            "install_guard.move_message",
            defaultValue: "DoraZoom is currently running from a temporary folder or disk image. Moving it to Applications keeps macOS Screen Recording permissions stable across updates and prevents duplicate app conflicts."
        )
        alert.addButton(withTitle: AppLocalization.string(
            "install_guard.move_confirm",
            defaultValue: "Move to Applications"
        ))
        alert.addButton(withTitle: AppLocalization.string(
            "install_guard.move_later",
            defaultValue: "Not Now"
        ))

        AppPresentation.activateAppIfInteractive()
        guard alert.runModal() == .alertFirstButtonReturn else {
            defaults.set(currentVersion, forKey: declinedMoveVersionKey)
            return false
        }

        guard let destinationURL = moveBundleToApplications(from: bundleURL) else {
            let errAlert = NSAlert()
            errAlert.messageText = AppLocalization.string(
                "install_guard.move_failed_title",
                defaultValue: "Could Not Move DoraZoom Automatically"
            )
            errAlert.informativeText = AppLocalization.string(
                "install_guard.move_failed_message",
                defaultValue: "Please drag DoraZoom.app into your Applications folder in Finder and open it from there."
            )
            errAlert.addButton(withTitle: AppLocalization.string("common.ok", defaultValue: "OK"))
            errAlert.runModal()
            return false
        }

        // Release the SingleInstance flock BEFORE spawning the moved app so the new instance
        // does not hit EWOULDBLOCK and self-terminate alongside the exiting old instance.
        SingleInstance.release()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destinationURL, configuration: cfg) { _, error in
            Task { @MainActor in
                if error == nil {
                    NSApplication.shared.terminate(nil)
                } else {
                    _ = SingleInstance.claimOrActivateExisting()
                }
            }
        }
        return true
    }

    static func moveBundleToApplications(
        from sourceURL: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        let appName = sourceURL.lastPathComponent.hasSuffix(".app") ? sourceURL.lastPathComponent : "DoraZoom.app"
        let systemApps = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let targetDir: URL
        if fileManager.isWritableFile(atPath: systemApps.path) {
            targetDir = systemApps
        } else {
            let userApps = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            do {
                try fileManager.createDirectory(at: userApps, withIntermediateDirectories: true)
            } catch {
                return nil
            }
            targetDir = userApps
        }

        let destinationURL = targetDir.appendingPathComponent(appName, isDirectory: true)
        let stagingURL = targetDir.appendingPathComponent(".\(appName).staging-\(UUID().uuidString)", isDirectory: true)

        do {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try fileManager.removeItem(at: stagingURL)
            }
            try fileManager.copyItem(at: sourceURL, to: stagingURL)
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingURL)
            } else {
                try fileManager.moveItem(at: stagingURL, to: destinationURL)
            }
            return destinationURL
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            return nil
        }
    }
#endif
}
