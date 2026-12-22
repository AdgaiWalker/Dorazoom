import Foundation

/// Product version metadata shared by the headless CLI and context library.
public enum DoraZoomContextInfo {
    public static let productName = "DoraZoom"
    public static let compiledVersion = "1.4.1"

    /// Resolves `CFBundleShortVersionString` from `../../Info.plist` relative to
    /// `Contents/Helpers/dorazoom` when executed inside a `.app` bundle,
    /// falling back to `compiledVersion`.
    public static func resolveVersion(
        executablePath: String = CommandLine.arguments.first ?? "",
        fallback: String = compiledVersion
    ) -> String {
        guard !executablePath.isEmpty else { return fallback }
        let execURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        let helpersDir = execURL.deletingLastPathComponent()
        guard helpersDir.lastPathComponent == "Helpers" else { return fallback }
        let contentsDir = helpersDir.deletingLastPathComponent()
        guard contentsDir.lastPathComponent == "Contents" else { return fallback }
        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String else {
            return fallback
        }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    public static var version: String {
        resolveVersion()
    }
}
