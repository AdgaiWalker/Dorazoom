import XCTest
@testable import ZoomItMacCore

final class InstallLocationGuardTests: XCTestCase {
    private let home = "/Users/tester"

    func testVolatileInstallLocationsTriggerMovePromptForStandaloneBuilds() {
        let volatilePaths = [
            "/Volumes/DoraZoom 1.1.3/DoraZoom.app",
            "/private/var/folders/ab/cd/T/AppTranslocation/1234/d/DoraZoom.app",
            "/Users/tester/Downloads/DoraZoom.app",
            "/Users/tester/Desktop/DoraZoom.app",
        ]
        for path in volatilePaths {
            let assessment = InstallLocationPolicy.assess(
                bundleURL: URL(fileURLWithPath: path),
                registeredBundleURLs: [URL(fileURLWithPath: path)],
                homeDirectoryPath: home,
                isAppStoreBuild: false
            )
            XCTAssertTrue(assessment.needsMoveToApplications, "Expected move prompt for \(path)")
            XCTAssertFalse(assessment.hasDuplicates)
        }
    }

    func testStableAndDeveloperPathsAndAppStoreBuildsNeverPromptToMove() {
        let nonPromptPaths = [
            "/Applications/DoraZoom.app",
            "/Users/tester/Applications/DoraZoom.app",
            "/Users/tester/src/Dorazoom/.build/DoraZoom Dev.app",
            "/Users/tester/Library/Developer/Xcode/DerivedData/DoraZoom/DoraZoom.app",
        ]
        for path in nonPromptPaths {
            let assessment = InstallLocationPolicy.assess(
                bundleURL: URL(fileURLWithPath: path),
                registeredBundleURLs: [URL(fileURLWithPath: path)],
                homeDirectoryPath: home,
                isAppStoreBuild: false
            )
            XCTAssertFalse(assessment.needsMoveToApplications, "Must not prompt for \(path)")
        }

        let storeAssessment = InstallLocationPolicy.assess(
            bundleURL: URL(fileURLWithPath: "/Volumes/DoraZoom/DoraZoom.app"),
            registeredBundleURLs: [],
            homeDirectoryPath: home,
            isAppStoreBuild: true
        )
        XCTAssertFalse(storeAssessment.needsMoveToApplications)
    }

    func testDuplicateBundleDetectionFlagsRealConflictsAndIgnoresTrashAndCaches() {
        let current = URL(fileURLWithPath: "/Applications/DoraZoom.app")
        let registered = [
            current,
            URL(fileURLWithPath: "/Applications/DoraZoom.app"),
            URL(fileURLWithPath: "/Users/tester/Applications/DoraZoom.app"),
            URL(fileURLWithPath: "/Users/tester/Downloads/DoraZoom.app"),
            URL(fileURLWithPath: "/Users/tester/.Trash/DoraZoom.app"),
            URL(fileURLWithPath: "/Users/tester/Library/Caches/com.apple.SwiftUI.Drag-ABCD/DoraZoom.app"),
            URL(fileURLWithPath: "/Users/tester/repo/.build/DoraZoom.app"),
        ]

        let assessment = InstallLocationPolicy.assess(
            bundleURL: current,
            registeredBundleURLs: registered,
            homeDirectoryPath: home,
            isAppStoreBuild: false
        )

        XCTAssertFalse(assessment.needsMoveToApplications)
        XCTAssertEqual(
            assessment.duplicateBundleURLs.map(\.path),
            [
                "/Users/tester/Applications/DoraZoom.app",
                "/Users/tester/Downloads/DoraZoom.app",
            ]
        )
    }
}
