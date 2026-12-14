import CoreGraphics
import XCTest
@testable import ZoomItMacCore

final class WindowRecordingTests: XCTestCase {
    private let control: UInt = 1 << 18
    private let shift: UInt = 1 << 17
    private let option: UInt = 1 << 19

    func testDefaultRecordingShortcutsRouteThroughBothHotkeyPaths() throws {
        for includeDemo in [true, false] {
            let specs = HotkeyService.registrationSpecs(for: .defaults, includeDemoType: includeDemo)
            for (extra, scope): (UInt, RecordingScope) in [(0, .fullScreen), (shift, .region), (option, .windowAtPointer)] {
                let matches = specs.filter { $0.code == 23 && $0.mods == control | extra }
                XCTAssertEqual(matches.count, 1)
                let spec = try XCTUnwrap(matches.first)
                XCTAssertEqual(spec.command, .toggleRecording(scope))
                XCTAssertEqual(HotkeyService.command(for: spec.id), spec.command)
            }
        }
    }

    func testWindowShortcutCanBeReboundOrDisabledWithoutChangingRegionRecording() {
        var s = AppSettings.defaults
        s.setHotKey(.recordWindow, code: 0, modifiers: control | option)
        let specs = HotkeyService.registrationSpecs(for: s)
        XCTAssertEqual(specs.first { $0.command == .toggleRecording(.windowAtPointer) }?.code, 0)
        XCTAssertTrue(specs.contains { $0.command == .toggleRecording(.region) && $0.mods == control | shift })
        s.setHotKey(.recordWindow, code: 0, modifiers: 0)
        XCTAssertFalse(HotkeyService.registrationSpecs(for: s).contains { $0.command == .toggleRecording(.windowAtPointer) })
    }

    func testWindowShortcutRespectsExistingShortcutsAndShiftVariantsInBothDirections() {
        let s = AppSettings.defaults
        XCTAssertTrue(s.hasHotKeyConflict(assigning: .recordWindow, code: 23, modifiers: control | shift))
        XCTAssertTrue(s.hasHotKeyConflict(assigning: .recordWindow, code: 22, modifiers: control | shift))
        XCTAssertTrue(s.hasHotKeyConflict(assigning: .record, code: 23, modifiers: control | option | shift))
        XCTAssertFalse(s.hasHotKeyConflict(assigning: .recordWindow, code: 23, modifiers: control | option))
    }

    func testUpgradePreservesPriorCustomBindingAndPersistsReplacement() throws {
        let suite = "WindowRecordingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(23, forKey: "drawHotKeyCode")
        defaults.set(Int(control | option), forKey: "drawHotKeyModifiers")
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var settings = store.load()
        let matches = HotkeyService.registrationSpecs(for: settings).filter { $0.code == 23 && $0.mods == control | option }
        XCTAssertEqual(matches.map(\.command), [.activateDrawWithoutZoom])
        XCTAssertEqual(settings.recordWindowHotKeyModifiers, 0)
        settings.setHotKey(.recordWindow, code: 24, modifiers: control)
        store.save(settings)
        XCTAssertEqual(store.load().recordWindowHotKeyCode, 24)
        XCTAssertEqual(store.load().recordWindowHotKeyModifiers, control)
    }

    private func candidate(_ id: UInt32, pid: Int32 = 30, layer: Int = 0, visible: Bool = true) -> WindowSnipCandidate {
        WindowSnipCandidate(windowID: id, ownerProcessID: pid,
                            frame: CGRect(x: -1550, y: -750, width: 501, height: 301),
                            layer: layer, isOnScreen: visible, scaleFactor: 1)
    }

    func testQuartzMetadataYieldsTheExpectedCandidateAndSkipsTransparentWindows() throws {
        let frame = CGRect(x: -20, y: -50, width: 401, height: 201)
        var row: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: 101),
            kCGWindowOwnerPID as String: NSNumber(value: 41),
            kCGWindowLayer as String: NSNumber(value: 0),
            kCGWindowBounds as String: frame.dictionaryRepresentation,
            kCGWindowAlpha as String: NSNumber(value: 1.0)
        ]
        let result = try XCTUnwrap(WindowSnipCandidate(onScreenInfo: row, scaleFactor: 2))
        XCTAssertEqual(result.windowID, 101)
        XCTAssertEqual(result.ownerProcessID, 41)
        XCTAssertEqual(result.frame, frame)
        row[kCGWindowAlpha as String] = NSNumber(value: 0.0)
        XCTAssertNil(WindowSnipCandidate(onScreenInfo: row, scaleFactor: 2))
    }

    func testPointerChoosesFrontmostEligibleWindowOnAnotherDisplay() throws {
        let selected = try RecordingWindowDescriptor.select(
            at: CGPoint(x: 90, y: 90), displayID: 7, displayOrigin: CGPoint(x: -1600, y: -800),
            candidatesFrontToBack: [candidate(1, pid: 99), candidate(2, layer: 20), candidate(3, visible: false),
                                    candidate(4), candidate(5)], excluding: 99
        )
        XCTAssertEqual(selected.windowID, 4)
        XCTAssertEqual(selected.displayID, 7)
        XCTAssertEqual(selected.frameInDisplay, CGRect(x: 50, y: 50, width: 501, height: 301))
    }

    func testNoWindowAtPointerDoesNotSelectAnotherWindowOrDisplay() {
        XCTAssertThrowsError(try RecordingWindowDescriptor.select(
            at: .zero, displayID: 1, displayOrigin: .zero, candidatesFrontToBack: [candidate(2)], excluding: 99
        )) { error in
            XCTAssertEqual(error as? RecordingCaptureRequestPlanError, .noWindowAtPointer)
        }
    }

    func testWindowIdentityMustSurvivePreflight() {
        let window = RecordingWindowDescriptor(windowID: 123, ownerProcessID: 30, displayID: 7, frameInDisplay: .zero)
        XCTAssertTrue(window.matches(id: 123, owner: 30, isOnScreen: true))
        XCTAssertFalse(window.matches(id: 123, owner: nil, isOnScreen: true))
        XCTAssertFalse(window.matches(id: 123, owner: 31, isOnScreen: true))
        XCTAssertFalse(window.matches(id: 124, owner: 30, isOnScreen: true))
        XCTAssertFalse(window.matches(id: 123, owner: 30, isOnScreen: false))
    }

    func testWindowUsesOnlyFilteredPixelsAndEvenMovieDimensions() throws {
        let window = RecordingWindowDescriptor(windowID: 123, ownerProcessID: 30, displayID: 7,
                                               frameInDisplay: CGRect(x: -12, y: 32, width: 501, height: 301))
        let display = DisplayDescriptor(id: 7, frame: CGRect(x: 0, y: 0, width: 900, height: 700), scaleFactor: 1)
        let plan = try RecordingCaptureRequestPlanner.plan(target: .window(windowID: 123), displays: [display], windows: [window])
        XCTAssertEqual(plan.filter, .window(windowID: 123))
        XCTAssertEqual(plan.presentationRect, window.frameInDisplay)
        XCTAssertNil(plan.sourceRect)
        XCTAssertFalse(plan.allowsDisplayFrames)
        XCTAssertEqual(plan.pixelWidth, 502)
        XCTAssertEqual(plan.pixelHeight, 302)
        for target in [RecordingTarget.fullScreen(displayID: 7), .region(x: 10, y: 20, width: 100, height: 100)] {
            let other = try RecordingCaptureRequestPlanner.plan(target: target, displays: [display], windows: [])
            XCTAssertTrue(other.allowsDisplayFrames)
            XCTAssertEqual(other.sourceRect, other.presentationRect)
        }
    }
}
