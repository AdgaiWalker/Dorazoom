import Darwin
import Foundation

/// Product version metadata shared by the headless CLI and context library.
public enum DoraZoomContextInfo {
    public static let productName = "DoraZoom"
    public static let compiledVersion = "1.4.1"

    /// Honors `HOME` when explicitly overridden (for sandboxed CLI/test isolation),
    /// falling back to `FileManager.default.homeDirectoryForCurrentUser`.
    public static var effectiveHomeDirectoryURL: URL {
        if let envHome = ProcessInfo.processInfo.environment["HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envHome.isEmpty {
            return URL(fileURLWithPath: envHome, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Resolves the canonical real path of the running executable using
    /// `_NSGetExecutablePath` so invoking `dorazoom` via `PATH` never resolves
    /// against CWD.
    public static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                let rawPath = buffer.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "" }
                    return String(cString: base)
                }
                if !rawPath.isEmpty {
                    return URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
                }
            }
        }
        if let bundleExec = Bundle.main.executablePath, !bundleExec.isEmpty {
            return URL(fileURLWithPath: bundleExec).resolvingSymlinksInPath().path
        }
        let arg0 = CommandLine.arguments.first ?? ""
        if !arg0.isEmpty {
            return URL(fileURLWithPath: arg0).resolvingSymlinksInPath().path
        }
        return ""
    }

    /// Resolves `CFBundleShortVersionString` from `../../Info.plist` relative to
    /// `Contents/Helpers/dorazoom` when executed inside a `.app` bundle,
    /// falling back to `compiledVersion`.
    public static func resolveVersion(
        executablePath: String = DoraZoomContextInfo.currentExecutablePath(),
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
