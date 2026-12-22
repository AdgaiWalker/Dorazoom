import AppKit
import CoreGraphics
@_exported import DoraZoomContextCore
import Foundation

/// AppKit / CoreGraphics foreground window probe extensions on `DoraZoomContextCore.PersonalContextStore`.
/// All pure storage, redaction, blacklist, POSIX `O_APPEND`, stats, and audit logic live in `DoraZoomContextCore`.
extension PersonalContextStore {
    static func frontmostWindowTitle(forProcessID pid: pid_t) -> String? {
        guard pid > 0, !AppPresentation.isSilentTestMode else { return nil }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (info[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1.0) > 0,
                  let rawTitle = info[kCGWindowName as String] as? String else {
                continue
            }
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(140))
            }
        }
        return nil
    }

    /// Cold-start fallback when no external app activation has been observed yet:
    /// finds the frontmost visible standard window belonging to another app.
    /// Deliberately does NOT filter out blacklisted password managers so callers
    /// fail-closed instead of misattributing to a background window.
    static func frontmostExternalScene(
        excludingProcessID ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        externalScene(excludingProcessID: ownPID, containingScreenCapturePoint: nil)
    }

    /// Resolves the frontmost visible standard window directly beneath a Quartz
    /// global top-left screen point (used for region/previous-region snips so
    /// split-screen captures attribute to the actual captured app and enforce
    /// password-manager blacklisting).
    static func externalScene(
        atScreenCapturePoint point: CGPoint,
        excludingProcessID ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        externalScene(excludingProcessID: ownPID, containingScreenCapturePoint: point)
    }

    private static func externalScene(
        excludingProcessID ownPID: pid_t,
        containingScreenCapturePoint point: CGPoint?
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        guard !AppPresentation.isSilentTestMode else { return nil }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let ownBundleID = Bundle.main.bundleIdentifier
        let systemShellIDs: Set<String> = [
            "com.apple.WindowManager",
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui"
        ]
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  pid > 0, pid != ownPID,
                  (info[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1.0) > 0 else {
                continue
            }
            if let point {
                guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      !frame.isEmpty, !frame.isInfinite, frame.contains(point) else {
                    continue
                }
            }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != ownBundleID,
                  bundleID != "com.duola.dorazoom",
                  !systemShellIDs.contains(bundleID) else {
                continue
            }
            let rawTitle = (info[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? String(rawTitle!.prefix(140)) : nil
            return (
                pid,
                PersonalContextScene(
                    appID: bundleID,
                    appName: app.localizedName ?? bundleID,
                    windowTitle: title
                )
            )
        }
        return nil
    }
}
