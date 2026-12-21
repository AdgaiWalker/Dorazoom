import AppKit
import CryptoKit
import Foundation

struct AppReleaseInfo: Equatable, Sendable {
    var version: String
    var tagName: String
    var releasePageURL: URL
    var zipDownloadURL: URL
    var checksumsURL: URL
    var zipFilename: String
    var notes: String
}

enum AppUpdateCheckResult: Equatable, Sendable {
    case upToDate(currentVersion: String)
    case updateAvailable(AppReleaseInfo)
}

enum AppUpdateError: Error, Equatable, Sendable {
    case invalidResponse
    case checksumMissing
    case checksumMismatch
    case archiveExtractionFailed
    case signatureVerificationFailed
    case installFailed
}

/// Pure, testable update-policy & fail-closed verification helpers.
enum AppUpdatePolicy {
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/AdgaiWalker/Dorazoom/releases/latest")!
    static let allowedDownloadPrefix = "https://github.com/AdgaiWalker/Dorazoom/releases/download/"
    static let expectedTeamID = "26GG8J688T"
    static let expectedBundleID = "com.duola.dorazoom"
    // codesign -R treats an unprefixed argument as a requirements file path.
    static let designatedRequirement = #"=anchor apple generic and identifier "com.duola.dorazoom" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "26GG8J688T""#
    static let backgroundCheckIntervalSeconds: TimeInterval = 24 * 60 * 60

    static func parseSemver(_ raw: String) -> (Int, Int, Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        let parts = stripped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), let minor = Int(parts[1]), major >= 0, minor >= 0 else { return nil }
        let patch: Int
        if parts.count == 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            patch = p
        } else {
            patch = 0
        }
        return (major, minor, patch)
    }

    static func isNewer(remote: String, than current: String) -> Bool {
        guard let r = parseSemver(remote), let c = parseSemver(current) else { return false }
        if r.0 != c.0 { return r.0 > c.0 }
        if r.1 != c.1 { return r.1 > c.1 }
        return r.2 > c.2
    }

    static func parseGitHubRelease(data: Data) throws -> AppReleaseInfo {
        struct AssetPayload: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct ReleasePayload: Decodable {
            let tag_name: String
            let html_url: String
            let body: String?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [AssetPayload]
        }

        let payload = try JSONDecoder().decode(ReleasePayload.self, from: data)
        guard payload.draft != true, payload.prerelease != true,
              let parsed = parseSemver(payload.tag_name),
              let pageURL = URL(string: payload.html_url),
              pageURL.scheme == "https"
        else {
            throw AppUpdateError.invalidResponse
        }

        let version = "\(parsed.0).\(parsed.1).\(parsed.2)"
        let expectedZipName = "DoraZoom-\(version)-macOS.zip"

        guard let zipAsset = payload.assets.first(where: { $0.name == expectedZipName }),
              let sumsAsset = payload.assets.first(where: { $0.name == "SHA256SUMS.txt" }),
              zipAsset.browser_download_url.hasPrefix(allowedDownloadPrefix),
              sumsAsset.browser_download_url.hasPrefix(allowedDownloadPrefix),
              let zipURL = URL(string: zipAsset.browser_download_url),
              let sumsURL = URL(string: sumsAsset.browser_download_url)
        else {
            throw AppUpdateError.invalidResponse
        }

        return AppReleaseInfo(
            version: version,
            tagName: payload.tag_name,
            releasePageURL: pageURL,
            zipDownloadURL: zipURL,
            checksumsURL: sumsURL,
            zipFilename: expectedZipName,
            notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    static func extractSHA256(from sumsText: String, filename: String) -> String? {
        for rawLine in sumsText.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == filename, hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) {
                return hash
            }
        }
        return nil
    }

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func verifyCodesignDetails(
        _ output: String,
        expectedTeamID: String = expectedTeamID,
        expectedBundleID: String? = nil
    ) -> Bool {
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains("Signature=adhoc") { return false }
        let hasTeam = lines.contains("TeamIdentifier=\(expectedTeamID)")
        let hasDeveloperID = lines.contains { $0.hasPrefix("Authority=Developer ID Application:") }
        let hasBundleID = expectedBundleID.map { id in lines.contains("Identifier=\(id)") } ?? true
        return hasTeam && hasDeveloperID && hasBundleID
    }
}

#if !DORAZOOM_APP_STORE
@MainActor
final class AppUpdateController {
    private static let lastCheckTimestampKey = "appUpdate.lastCheckTimestamp"

    private let currentVersionProvider: () -> String
    private let defaults: UserDefaults
    private let onAvailableUpdateChanged: (String?) -> Void
    private var isChecking = false
    private(set) var availableRelease: AppReleaseInfo?

    var availableVersion: String? { availableRelease?.version }

    init(
        currentVersionProvider: @escaping () -> String = { AppInfo.version },
        defaults: UserDefaults = .standard,
        onAvailableUpdateChanged: @escaping (String?) -> Void = { _ in }
    ) {
        self.currentVersionProvider = currentVersionProvider
        self.defaults = defaults
        self.onAvailableUpdateChanged = onAvailableUpdateChanged
    }

    func checkInBackgroundIfDue(now: Date = Date()) {
        let lastCheck = defaults.double(forKey: Self.lastCheckTimestampKey)
        if lastCheck > 0, now.timeIntervalSince1970 - lastCheck < AppUpdatePolicy.backgroundCheckIntervalSeconds {
            return
        }
        defaults.set(now.timeIntervalSince1970, forKey: Self.lastCheckTimestampKey)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let result = try? await self.fetchUpdateStatus() {
                switch result {
                case .updateAvailable(let release):
                    self.availableRelease = release
                    self.onAvailableUpdateChanged(release.version)
                case .upToDate:
                    self.availableRelease = nil
                    self.onAvailableUpdateChanged(nil)
                }
            }
        }
    }

    func checkForUpdatesInteractively() {
        guard !isChecking else { return }
        isChecking = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            do {
                let result = try await self.fetchUpdateStatus()
                self.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckTimestampKey)
                switch result {
                case .upToDate(let current):
                    self.availableRelease = nil
                    self.onAvailableUpdateChanged(nil)
                    self.presentUpToDateAlert(currentVersion: current)
                case .updateAvailable(let release):
                    self.availableRelease = release
                    self.onAvailableUpdateChanged(release.version)
                    await self.presentUpdateAvailableAlert(release)
                }
            } catch {
                self.presentCheckFailedAlert()
            }
        }
    }

    private func fetchUpdateStatus() async throws -> AppUpdateCheckResult {
        var req = URLRequest(url: AppUpdatePolicy.latestReleaseAPIURL)
        req.timeoutInterval = 15
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DoraZoom/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppUpdateError.invalidResponse
        }
        let release = try AppUpdatePolicy.parseGitHubRelease(data: data)
        let current = currentVersionProvider()
        if AppUpdatePolicy.isNewer(remote: release.version, than: current) {
            return .updateAvailable(release)
        }
        return .upToDate(currentVersion: current)
    }

    @discardableResult
    private func presentAlert(title: String, message: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        AppPresentation.activateAppIfInteractive()
        return alert.runModal()
    }

    private func presentUpToDateAlert(currentVersion: String) {
        presentAlert(
            title: AppLocalization.string("update.up_to_date.title", defaultValue: "DoraZoom Is Up to Date"),
            message: AppLocalization.format("update.up_to_date.message", defaultValue: "DoraZoom %@ is currently the latest available version.", currentVersion),
            buttons: [AppLocalization.string("common.ok", defaultValue: "OK")]
        )
    }

    private func presentCheckFailedAlert() {
        let resp = presentAlert(
            title: AppLocalization.string("update.failed.title", defaultValue: "Could Not Check for Updates"),
            message: AppLocalization.string("update.failed.message", defaultValue: "Please check your internet connection or view the latest release on GitHub."),
            buttons: [AppLocalization.string("update.open_releases", defaultValue: "Open Release Page"), AppLocalization.string("common.cancel", defaultValue: "Cancel")]
        )
        if resp == .alertFirstButtonReturn, let url = URL(string: "https://github.com/AdgaiWalker/Dorazoom/releases/latest") {
            NSWorkspace.shared.open(url)
        }
    }

    private func presentUpdateAvailableAlert(_ release: AppReleaseInfo) async {
        let summary = release.notes.isEmpty
            ? AppLocalization.string("update.available.default_message", defaultValue: "A new notarized version of DoraZoom is ready to install.")
            : String(release.notes.prefix(420))
        let resp = presentAlert(
            title: AppLocalization.format("update.available.title", defaultValue: "DoraZoom %@ Is Available", release.version),
            message: summary,
            buttons: [
                AppLocalization.string("update.install_and_relaunch", defaultValue: "Install and Relaunch"),
                AppLocalization.string("update.open_releases", defaultValue: "Open Release Page"),
                AppLocalization.string("install_guard.move_later", defaultValue: "Not Now")
            ]
        )
        switch resp {
        case .alertFirstButtonReturn:
            do { try await downloadVerifyAndInstall(release) } catch { presentInstallFailedAlert(release) }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(release.releasePageURL)
        default: break
        }
    }

    private func presentInstallFailedAlert(_ release: AppReleaseInfo) {
        let resp = presentAlert(
            title: AppLocalization.string("update.install_failed.title", defaultValue: "Automatic Update Could Not Complete"),
            message: AppLocalization.string("update.install_failed.message", defaultValue: "Your current DoraZoom installation was left untouched. You can download the notarized installer directly from GitHub."),
            buttons: [AppLocalization.string("update.open_releases", defaultValue: "Open Release Page"), AppLocalization.string("common.cancel", defaultValue: "Cancel")]
        )
        if resp == .alertFirstButtonReturn { NSWorkspace.shared.open(release.releasePageURL) }
    }

    private func downloadVerifyAndInstall(_ release: AppReleaseInfo) async throws {
        let (sumsData, sumsResp) = try await URLSession.shared.data(from: release.checksumsURL)
        guard let sumsHTTP = sumsResp as? HTTPURLResponse, (200...299).contains(sumsHTTP.statusCode),
              let sumsText = String(data: sumsData, encoding: .utf8),
              let expectedHash = AppUpdatePolicy.extractSHA256(from: sumsText, filename: release.zipFilename)
        else {
            throw AppUpdateError.checksumMissing
        }

        let (zipData, zipResp) = try await URLSession.shared.data(from: release.zipDownloadURL)
        guard let zipHTTP = zipResp as? HTTPURLResponse, (200...299).contains(zipHTTP.statusCode) else {
            throw AppUpdateError.invalidResponse
        }

        // Fail-closed SHA-256 verification before touching disk extraction.
        let actualHash = AppUpdatePolicy.sha256Hex(of: zipData)
        guard actualHash == expectedHash else {
            throw AppUpdateError.checksumMismatch
        }

        let destinationURL = Bundle.main.bundleURL
        guard destinationURL.pathExtension == "app" else {
            throw AppUpdateError.installFailed
        }

        // Perform extraction, strict Apple designated-requirement codesign verification,
        // and atomic replacement off @MainActor so the UI never freezes.
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let stagingDir = fm.temporaryDirectory.appendingPathComponent("DoraZoomUpdate-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: stagingDir) }

            let zipPath = stagingDir.appendingPathComponent(release.zipFilename)
            try zipData.write(to: zipPath, options: .atomic)

            let extractedDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extractedDir, withIntermediateDirectories: true)

            guard runUpdateTool("/usr/bin/ditto", arguments: ["-xk", zipPath.path, extractedDir.path]).exitCode == 0 else {
                throw AppUpdateError.archiveExtractionFailed
            }

            let newAppURL = extractedDir.appendingPathComponent("DoraZoom.app", isDirectory: true)
            let appAttrs = try? newAppURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard appAttrs?.isDirectory == true, appAttrs?.isSymbolicLink != true else {
                throw AppUpdateError.archiveExtractionFailed
            }

            try verifyUpdateSignature(at: newAppURL)

            let siblingStaging = destinationURL.deletingLastPathComponent()
                .appendingPathComponent(".DoraZoom.update-\(UUID().uuidString).app", isDirectory: true)
            do {
                try fm.copyItem(at: newAppURL, to: siblingStaging)
                _ = try fm.replaceItemAt(destinationURL, withItemAt: siblingStaging)
            } catch {
                try? fm.removeItem(at: siblingStaging)
                throw AppUpdateError.installFailed
            }
        }.value

        // Release the SingleInstance flock BEFORE spawning the updated app so the new process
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
    }
}

private func runUpdateTool(_ executable: String, arguments: [String]) -> (exitCode: Int32, combinedOutput: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe
    do {
        try proc.run()
        // Drain pipe BEFORE waitUntilExit() to prevent 64KB pipe-buffer deadlock.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    } catch {
        return (-1, "")
    }
}
#endif

/// Shared by the updater and the offline release-archive check. Never installs or launches the app.
package func verifyUpdateSignature(at newAppURL: URL) throws {
    #if DORAZOOM_APP_STORE
    throw AppUpdateError.signatureVerificationFailed
    #else
    // Fail-closed Apple code-signature, designated requirement (-R), bundle ID & Team ID verification.
    let verifyRes = runUpdateTool(
        "/usr/bin/codesign",
        arguments: ["--verify", "--deep", "--strict", "-R", AppUpdatePolicy.designatedRequirement, "--", newAppURL.path]
    )
    let detailRes = runUpdateTool("/usr/bin/codesign", arguments: ["-dvv", "--", newAppURL.path])
    guard verifyRes.exitCode == 0,
          detailRes.exitCode == 0,
          AppUpdatePolicy.verifyCodesignDetails(
            detailRes.combinedOutput,
            expectedTeamID: AppUpdatePolicy.expectedTeamID,
            expectedBundleID: AppUpdatePolicy.expectedBundleID
          )
    else {
        throw AppUpdateError.signatureVerificationFailed
    }
    #endif
}
