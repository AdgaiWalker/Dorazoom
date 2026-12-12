import Foundation
import IOKit.pwr_mgt

// MARK: - AppInfo.swift

/// Product identity used across the UI (settings footer, about text).
public enum AppInfo {
    public static let productName = AppLocalization.string(
        "app.product_name",
        defaultValue: "DoraZoom"
    )
    public static var version: String {
        resolveVersion(from: Bundle.main.infoDictionary)
    }
    public static let copyright = AppLocalization.string(
        "app_info.copyright",
        defaultValue: "Copyright © 2026 未然界域科技工作室"
    )

    static func resolveVersion(from infoDictionary: [String: Any]?) -> String {
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            if let value = infoDictionary?[key] as? String, !value.isEmpty {
                return value
            }
        }
        return AppLocalization.string(
            "app_info.version.development",
            defaultValue: "Development"
        )
    }
}

// MARK: - AppReopenPolicy.swift

/// What DoraZoom should present when the user opens the app again.
enum AppReopenIntent: Equatable, Sendable {
    /// The user asked for the app: show the primary entry — the operation panel
    /// once it exists, the status menu until then.
    case showPrimaryEntry
    /// A capture is running. Surface its status instead of starting anything.
    case showRecordingStatus
    /// A login-item launch, or a reopen the user did not initiate: stay in the
    /// menu bar and do not steal focus.
    case stayInMenuBar
}

/// Single decision point for the reopen path.
///
/// `applicationShouldHandleReopen` and the cross-instance notification both
/// route through this policy so that double-clicking the app, picking a menu
/// item and pressing a hotkey cannot end up in three different behaviours.
enum AppReopenPolicy {
    static func intent(isUserInitiated: Bool, isRecording: Bool) -> AppReopenIntent {
        // A login-item launch is not an open request, so it must not raise a
        // window or take focus.
        guard isUserInitiated else { return .stayInMenuBar }

        // Reopening during a capture shows the recording state rather than
        // starting a second capture.
        return isRecording ? .showRecordingStatus : .showPrimaryEntry
    }
}

// MARK: - DemoTypeBuildAvailability.swift

/// Whether this build ships DemoType.
///
/// The App Store target compiles `DemoTypeController` out (see that file) so the
/// store binary carries no synthetic-input path and never asks for Input
/// Monitoring. Shared, testable UI models — the status menu plan, the settings
/// navigation plan, the shortcut-binding plan — read this flag instead of each
/// growing their own `#if`, which keeps both shapes of every plan unit-testable
/// from the one test target the package builds.
enum DemoTypeBuildAvailability {
#if DORAZOOM_APP_STORE
    static let isIncludedInBuild = false
#else
    static let isIncludedInBuild = true
#endif
}

// MARK: - PermissionRelaunchCoordinator.swift

@MainActor
final class PermissionRelaunchCoordinator {
    private let relaunchWindowSeconds: TimeInterval
    private var relaunchUntil: Date?

    init(relaunchWindowSeconds: TimeInterval = 120) {
        self.relaunchWindowSeconds = relaunchWindowSeconds
    }

    func notePermissionFlowMayRequireRelaunch(now: Date = Date()) {
        relaunchUntil = now.addingTimeInterval(relaunchWindowSeconds)
    }

    func noteExplicitQuit() {
        relaunchUntil = nil
    }

    func consumeRelaunchRequest(now: Date = Date()) -> Bool {
        guard let deadline = relaunchUntil else { return false }
        relaunchUntil = nil
        return now <= deadline
    }
}

// MARK: - IdleSleepAssertion.swift

/// Prevents the display from idle-sleeping — and therefore the screen saver
/// from starting — while held. Windows ZoomIt keeps the screen saver from
/// kicking in during the break timer; this is the macOS equivalent using an
/// `IOPMAssertion`.
///
/// The IOKit calls are injectable so the begin/end lifecycle can be unit
/// tested without touching real power management.
final class IdleSleepAssertion {
    private let create: (String) -> IOPMAssertionID?
    private let release: (IOPMAssertionID) -> Void
    private var assertionID: IOPMAssertionID?

    /// True while the assertion is held (display sleep / screen saver blocked).
    var isActive: Bool { assertionID != nil }

    init(
        create: @escaping (String) -> IOPMAssertionID? = IdleSleepAssertion.systemCreate,
        release: @escaping (IOPMAssertionID) -> Void = IdleSleepAssertion.systemRelease
    ) {
        self.create = create
        self.release = release
    }

    deinit {
        if let assertionID {
            release(assertionID)
        }
    }

    /// Acquires the assertion if not already held. Idempotent.
    func begin(reason: String) {
        guard assertionID == nil else { return }
        assertionID = create(reason)
    }

    /// Releases the assertion if held. Idempotent.
    func end() {
        guard let assertionID else { return }
        release(assertionID)
        self.assertionID = nil
    }

    private static func systemCreate(_ reason: String) -> IOPMAssertionID? {
        var id: IOPMAssertionID = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        return result == kIOReturnSuccess ? id : nil
    }

    private static func systemRelease(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}
