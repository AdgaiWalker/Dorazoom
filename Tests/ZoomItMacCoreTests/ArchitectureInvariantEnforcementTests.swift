import AppKit
import Foundation
import XCTest
@testable import ZoomItMacCore

/// Executable replacement for unstructured architectural, UX, privacy, & MAS prose
/// formerly kept in ARCHITECTURE.md, PRD.md, GOAL.md, REFACTOR_TECHNICAL_DESIGN.md, and UX guard docs.
final class ArchitectureInvariantEnforcementTests: XCTestCase {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func stripLineComments(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { line in
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("//") { return "" }
            if let range = line.range(of: "//") {
                let prefix = line[..<range.lowerBound]
                if !prefix.hasSuffix(":") {
                    return String(prefix)
                }
            }
            return line
        }.joined(separator: "\n")
    }

    func testSourceTreeEnforcesAll20ArchitecturalUXPrivacyAndMASBoundaries() throws {
        let sourcesRoot = repoRoot.appendingPathComponent("Sources/ZoomItMacCore", isDirectory: true)
        let fm = FileManager.default
        let enumerator = try XCTUnwrap(fm.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        var swiftFiles: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            swiftFiles.append(url)
        }
        XCTAssertGreaterThan(swiftFiles.count, 50)

        // L10: Zero external SwiftPM dependencies.
        let packageSwift = stripLineComments(try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8))
        XCTAssertFalse(packageSwift.contains(".package("), "L10 Package.swift must declare zero external SwiftPM dependencies")

        // L11: Pruned dead prose must remain deleted (enforce rules via executable lints & XCTests).
        let bannedProsePaths = [
            "VALIDATION.md", "GOAL.md", "ACCEPTANCE.md", "ARCHITECTURE.md", "PRD.md",
            "INTERACTION_LEDGER.md", ".workbuddy", "docs/DOMAIN_JUDGMENTS.md",
            "docs/REFACTOR_TECHNICAL_DESIGN.md", "docs/REFACTOR_ACCEPTANCE_REPORT.md",
            "docs/localization/IMPLEMENTATION.md", "docs/localization/MARKET_PRIORITIES.md",
            "docs/operations/LOW_FRICTION_PLAN.md", "docs/operations/MAC_APPSTORE_GOAL.md",
            "docs/operations/APP_REVIEW_2_1_DELIVERY_TODO.md", "docs/operations/RELEASE_TODO.md",
            "docs/operations/README.md", "docs/operations/design-qa.md", "docs/operations/plan.md",
            "docs/app-store/README.md", "docs/app-store/screenshots/README.md",
            "promo/DESIGN_SPEC.md", "website/README.md", "website/design-qa.md", "website/audit"
        ]
        for banned in bannedProsePaths {
            XCTAssertFalse(
                fm.fileExists(atPath: repoRoot.appendingPathComponent(banned).path),
                "L11 Pruned agent prose path must not reappear: \(banned)"
            )
        }

        // L15: Bundle, 10-locale & menu-bar accessory Info.plist invariants.
        let expectedLocales = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es-ES", "es-419", "pt-BR"]
        for relPlist in ["ZoomItInfo.plist", "AppStore/Info.plist"] {
            let plistURL = repoRoot.appendingPathComponent(relPlist)
            let dict = try XCTUnwrap(NSDictionary(contentsOf: plistURL) as? [String: Any], "L15 \(relPlist) must parse")
            if relPlist == "AppStore/Info.plist" {
                XCTAssertEqual(dict["LSUIElement"] as? Bool, true, "L15 \(relPlist): LSUIElement must be true")
            }
            XCTAssertEqual(dict["LSMinimumSystemVersion"] as? String, "14.0", "L15 \(relPlist): LSMinimumSystemVersion must be 14.0")
            XCTAssertEqual(dict["CFBundleLocalizations"] as? [String], expectedLocales, "L15 \(relPlist): 10 locales required")
            let bundleID = dict["CFBundleIdentifier"] as? String ?? ""
            XCTAssertTrue(bundleID.hasPrefix("com.duola.dorazoom"), "L15 \(relPlist): must use com.duola.dorazoom* identity")
        }

        // L20: Root SECURITY.md must not contain stale Microsoft security boilerplate.
        let securityText = try String(contentsOf: repoRoot.appendingPathComponent("SECURITY.md"), encoding: .utf8)
        XCTAssertFalse(
            securityText.contains("aka.ms/SECURITY.md") || securityText.contains("Microsoft takes the security"),
            "L20 SECURITY.md must not contain stale Microsoft security boilerplate"
        )

        let captureExporterFiles: Set<String> = [
            "Capture/SafeFileExport.swift",
            "Capture/ImageExporter.swift",
            "Capture/RecordingController.swift"
        ]
        let writeToRegex = try NSRegularExpression(pattern: #"\.write\s*\(\s*to\s*:"#)

        let overlayWindowTokens = [
            "OverlayWindow(", "LauncherWindow(", "TransientFeedbackPanel(",
            "PanoramaProgressWindow(", "BreakTimerWindow(", "NSPanel(contentRect:"
        ]
        let bareZeroRegex = try NSRegularExpression(pattern: #"(\.code|[Kk]eyCode|otherCode)\s*[!=]=\s*0\b"#)
        let flippedViewRegex = try NSRegularExpression(pattern: #"var\s+isFlipped\s*:\s*Bool\s*\{\s*true\s*\}"#)
        let staticVarRegex = try NSRegularExpression(pattern: #"\bstatic\s+var\b"#)

        for fileURL in swiftFiles.sorted(by: { $0.path < $1.path }) {
            let rel = fileURL.path.replacingOccurrences(of: sourcesRoot.path + "/", with: "")
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            let code = stripLineComments(raw)
            let fullRange = NSRange(code.startIndex..<code.endIndex, in: code)

            // L1: Single GPU CIContext owner.
            if rel != "Core/SharedGPUContext.swift" {
                XCTAssertFalse(code.contains("CIContext("), "L1 \(rel): CIContext must only be created in Core/SharedGPUContext.swift")
            }

            // L2: Single shareable-content enumeration entry point.
            let shareableNeedle = ["SCShareable", "Content."].joined()
            if rel != "Capture/DisplayCaptureEngine.swift" {
                XCTAssertFalse(code.contains(shareableNeedle), "L2 \(rel): shareable-content enumeration must only live in Capture/DisplayCaptureEngine.swift")
            }

            // L3: Single VirtualKeyCode table owner.
            if rel != "Core/VirtualKeyCode.swift" {
                XCTAssertFalse(code.contains(#"18: "1""#), "L3 \(rel): virtual keycode lookup tables must only live in Core/VirtualKeyCode.swift")
            }

            // L4: Zero deprecated synchronous tracks(withMediaType:).
            XCTAssertFalse(code.contains("tracks(withMediaType:"), "L4 \(rel): use async loadTracks(withMediaType:)")

            // L5: Flipped NSView double-flip prevention.
            if flippedViewRegex.firstMatch(in: code, range: fullRange) != nil {
                XCTAssertFalse(
                    code.contains(".isGeometryFlipped = true"),
                    "L5 \(rel): flipped NSView must never set sublayer.isGeometryFlipped = true (causes double-flip)"
                )
            }

            // L6: kVK_ANSI_A == 0 sentinel guard.
            for (idx, line) in code.components(separatedBy: .newlines).enumerated() {
                let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)
                if bareZeroRegex.firstMatch(in: line, range: lineRange) != nil {
                    let safe = ["modifiers", "Modifiers", "mods", "raw", "isShortcutBound"].contains { line.contains($0) }
                    XCTAssertTrue(safe, "L6 \(rel):\(idx + 1): bare keyCode == 0 check breaks kVK_ANSI_A (0)")
                }
            }

            // L7: Single System Settings privacy URL constructor.
            if rel != "Permissions/PermissionService.swift" {
                XCTAssertFalse(
                    code.contains("x-apple.systempreferences:"),
                    "L7 \(rel): System Settings privacy URLs must only be constructed in Permissions/PermissionService.swift"
                )
            }

            // L8: MAS compile-time guards for input taps and DemoType.
            if rel == "App/DemoTypeController.swift" {
                XCTAssertTrue(raw.contains("#if !DORAZOOM_APP_STORE"), "L8 \(rel): DemoTypeController must guard with #if !DORAZOOM_APP_STORE")
            }
            let postEventNeedle = ["CGRequestPost", "EventAccess("].joined()
            let listenEventNeedle = ["CGRequestListen", "EventAccess("].joined()
            if code.contains(postEventNeedle) || code.contains(listenEventNeedle) {
                XCTAssertTrue(raw.contains("DORAZOOM_APP_STORE"), "L8 \(rel): input event access requests must guard with DORAZOOM_APP_STORE")
            }

            // L9: Ephemeral / overlay windows must explicitly configure sharingType.
            if overlayWindowTokens.contains(where: { code.contains($0) }) {
                XCTAssertTrue(code.contains("sharingType"), "L9 \(rel): overlay/panel window must explicitly set sharingType")
            }

            // L12: Single process-wide NSCursor.hide/unhide owner.
            if rel != "Core/SharedGPUContext.swift" {
                XCTAssertFalse(code.contains("NSCursor.hide(") || code.contains("NSCursor.unhide("),
                               "L12 \(rel): NSCursor.hide/unhide must only live in CursorVisibilityGuard")
            }

            // L13: Non-modal Permission Center.
            if rel.hasPrefix("Permissions/PermissionCenter") {
                XCTAssertFalse(code.contains("NSAlert("), "L13 \(rel): PermissionCenter must remain non-modal")
            }

            // L14: Normal Settings window level.
            if rel == "Settings/SettingsWindowController.swift" {
                XCTAssertFalse(code.contains(".floating") || code.contains(".statusBar"),
                               "L14 \(rel): SettingsWindowController must use normal window level")
            }

            // L16: Every .createCGImage(...) call must pass explicit colorSpace: (transcript Failure Mode 2).
            var searchStart = code.startIndex
            while let matchRange = code.range(of: ".createCGImage(", range: searchStart..<code.endIndex) {
                var idx = matchRange.upperBound
                var depth = 1
                while idx < code.endIndex && depth > 0 {
                    if code[idx] == "(" { depth += 1 }
                    else if code[idx] == ")" { depth -= 1 }
                    idx = code.index(after: idx)
                }
                let argsSlice = String(code[matchRange.upperBound..<idx])
                XCTAssertTrue(
                    argsSlice.contains("colorSpace:"),
                    "L16 \(rel): .createCGImage(...) must pass explicit colorSpace: to preserve Display P3"
                )
                searchStart = idx
            }

            // L17: Stateless PrivacyAnnotationCompositor — no mutable static var latches (transcript Failure Mode 5).
            if rel == "Annotations/PrivacyAnnotationCompositor.swift" {
                XCTAssertNil(
                    staticVarRegex.firstMatch(in: code, range: fullRange),
                    "L17 \(rel): PrivacyAnnotationCompositor must not declare mutable static var state"
                )
            }

            // L18: Forbid modal alerts/sheets in Overlay/ and Annotations/.
            if rel.hasPrefix("Overlay/") || rel.hasPrefix("Annotations/") {
                for modalToken in ["NSAlert(", ".runModal(", ".beginSheetModal("] {
                    XCTAssertFalse(
                        code.contains(modalToken),
                        "L18 \(rel): Overlay/ and Annotations/ must never call \(modalToken)"
                    )
                }
            }

            // L19: Enforce atomic file writes in Capture exporters.
            if captureExporterFiles.contains(rel) {
                for match in writeToRegex.matches(in: code, range: fullRange) {
                    guard let matchRange = Range(match.range, in: code) else { continue }
                    var idx = matchRange.upperBound
                    var depth = 1
                    while idx < code.endIndex && depth > 0 {
                        if code[idx] == "(" { depth += 1 }
                        else if code[idx] == ")" { depth -= 1 }
                        idx = code.index(after: idx)
                    }
                    let argsSlice = String(code[matchRange.upperBound..<idx])
                    XCTAssertTrue(
                        argsSlice.contains("options:") && argsSlice.contains(".atomic"),
                        "L19 \(rel): .write(to:) in Capture exporters must pass options: .atomic (or use SafeFileExport)"
                    )
                }
            }
        }

        let snipCode = stripLineComments(try String(contentsOf: sourcesRoot.appendingPathComponent("Capture/SnipController.swift"), encoding: .utf8))
        XCTAssertTrue(snipCode.contains("self.sharingType = .none"), "L9 SnipWindow.init must enforce sharingType = .none")
    }

    @MainActor
    func testProductDefaultAndUXContractsFormerlyInPRDAndUXGuardProse() {
        XCTAssertFalse(AppSettings.defaults.launchAtLogin)
        XCTAssertFalse(AppSettings.defaults.saveSnipToDirectory)
        XCTAssertFalse(AppSettings.defaults.recordSystemAudio)
        XCTAssertFalse(AppSettings.defaults.recordMicrophone)
        XCTAssertFalse(AppSettings.defaults.recordShortcutKeys)

        let movie = RecordingOutputStrategy.defaultMovieProfile
        XCTAssertEqual(movie.fileExtension, "mov")
        XCTAssertEqual(movie.audioSampleRate, 48_000)
        XCTAssertEqual(movie.audioBitRate, 128_000)
        XCTAssertEqual(movie.audioChannelCount, 2)

        XCTAssertEqual(SettingsNavigationSectionID.allCases.count, 6)

        XCTAssertEqual(DrawingShortcutCommandPolicy.command(for: DrawingShortcut(key: "w", modifiers: [])), .setCanvas(.whiteboard))
        XCTAssertEqual(DrawingShortcutCommandPolicy.command(for: DrawingShortcut(key: "k", modifiers: [])), .setCanvas(.blackboard))
        XCTAssertNil(DrawingShortcutPolicy.zoomItDefault.shortcut(for: .setColor(.white)))
        XCTAssertNil(DrawingShortcutPolicy.zoomItDefault.shortcut(for: .setColor(.black)))

        XCTAssertFalse(ModeCoordinator.exitsOnZoomOutFloor(mode: .staticZoom))
        XCTAssertFalse(ModeCoordinator.exitsOnZoomOutFloor(mode: .liveZoom))

        let env = FeedbackPresentationEnvironment(reduceMotion: false, reduceTransparency: false, increaseContrast: false)
        let plan = FeedbackPresentationAdapter.plan(for: .modeEntered(.staticZoom), environment: env)
        XCTAssertEqual(plan.capturePolicy, .excluded)
        XCTAssertLessThanOrEqual(plan.duration, 2.5)
        XCTAssertGreaterThan(plan.duration, 0.3)
    }
}
