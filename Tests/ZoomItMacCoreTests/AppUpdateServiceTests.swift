import XCTest
@testable import ZoomItMacCore

final class AppUpdateServiceTests: XCTestCase {
    func testSemverComparisonHandlesStandardAndPrefixedVersionsAndRejectsPrereleases() {
        XCTAssertTrue(AppUpdatePolicy.isNewer(remote: "1.2.0", than: "1.1.3"))
        XCTAssertTrue(AppUpdatePolicy.isNewer(remote: "v1.2.0", than: "1.1.3"))
        XCTAssertTrue(AppUpdatePolicy.isNewer(remote: "2.0", than: "1.9.9"))
        XCTAssertFalse(AppUpdatePolicy.isNewer(remote: "1.1.3", than: "1.1.3"))
        XCTAssertFalse(AppUpdatePolicy.isNewer(remote: "1.1.2", than: "1.1.3"))
        XCTAssertFalse(AppUpdatePolicy.isNewer(remote: "1.2.0-beta.1", than: "1.1.3"))
        XCTAssertNil(AppUpdatePolicy.parseSemver("invalid"))
    }

    func testParseGitHubReleaseAcceptsOfficialAssetsAndRejectsUntrustedHosts() throws {
        let validJSON = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/AdgaiWalker/Dorazoom/releases/tag/v1.2.0",
          "body": "Built-in updater and mouse tools",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "DoraZoom-1.2.0-macOS.zip",
              "browser_download_url": "https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.2.0/DoraZoom-1.2.0-macOS.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.2.0/SHA256SUMS.txt"
            }
          ]
        }
        """
        let release = try AppUpdatePolicy.parseGitHubRelease(data: Data(validJSON.utf8))
        XCTAssertEqual(release.version, "1.2.0")
        XCTAssertEqual(release.zipFilename, "DoraZoom-1.2.0-macOS.zip")

        let spoofedJSON = validJSON.replacingOccurrences(
            of: "https://github.com/AdgaiWalker/Dorazoom/releases/download/v1.2.0/DoraZoom-1.2.0-macOS.zip",
            with: "https://evil.example.com/DoraZoom-1.2.0-macOS.zip"
        )
        XCTAssertThrowsError(try AppUpdatePolicy.parseGitHubRelease(data: Data(spoofedJSON.utf8)))
    }

    func testChecksumExtractionAndSHA256Verification() {
        let sample = Data("dorazoom-zip-bytes".utf8)
        let digest = AppUpdatePolicy.sha256Hex(of: sample)
        XCTAssertEqual(digest.count, 64)

        let sums = """
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  DoraZoom-1.2.0-macOS.dmg
        \(digest)  DoraZoom-1.2.0-macOS.zip
        """
        XCTAssertEqual(AppUpdatePolicy.extractSHA256(from: sums, filename: "DoraZoom-1.2.0-macOS.zip"), digest)
        XCTAssertNil(AppUpdatePolicy.extractSHA256(from: sums, filename: "missing.zip"))
    }

    func testCodesignRequirementIsInlineAndPinsBothIdentities() {
        let requirement = AppUpdatePolicy.designatedRequirement
        XCTAssertTrue(requirement.hasPrefix("=anchor apple generic and "),
                      "codesign -R reads an unprefixed value as a file path")
        XCTAssertTrue(requirement.contains("identifier \"\(AppUpdatePolicy.expectedBundleID)\""))
        XCTAssertTrue(requirement.contains("certificate leaf[subject.OU] = \"\(AppUpdatePolicy.expectedTeamID)\""))
    }

    func testCodesignVerificationRequiresExpectedTeamIDAndDeveloperIDAuthority() {
        let validOutput = """
        Authority=Developer ID Application: cong ni (26GG8J688T)
        Authority=Developer ID Certification Authority
        TeamIdentifier=26GG8J688T
        """
        XCTAssertTrue(AppUpdatePolicy.verifyCodesignDetails(validOutput))

        let wrongTeam = """
        Authority=Developer ID Application: someone else (ZZZZZZZZZZ)
        TeamIdentifier=ZZZZZZZZZZ
        """
        XCTAssertFalse(AppUpdatePolicy.verifyCodesignDetails(wrongTeam))

        let adhoc = """
        Signature=adhoc
        TeamIdentifier=not set
        """
        XCTAssertFalse(AppUpdatePolicy.verifyCodesignDetails(adhoc))
    }

    func testStatusMenuIncludesUpdatesOnlyOutsideAppStoreAndShowsVersionWhenAvailable() {
        let perms = PermissionCenterPlan(rows: [], platformBoundary: .simulatedOnly)
        let standaloneIdle = StatusMenuPlan.make(
            status: .idle,
            permissions: perms,
            settings: .defaults,
            updatesAvailable: true,
            availableUpdateVersion: nil
        )
        XCTAssertNotNil(standaloneIdle.item(.checkForUpdates))
        XCTAssertEqual(standaloneIdle.item(.checkForUpdates)?.needsAttention, false)

        let standaloneWithUpdate = StatusMenuPlan.make(
            status: .idle,
            permissions: perms,
            settings: .defaults,
            updatesAvailable: true,
            availableUpdateVersion: "1.2.1"
        )
        XCTAssertEqual(standaloneWithUpdate.item(.checkForUpdates)?.needsAttention, true)
        XCTAssertTrue(standaloneWithUpdate.item(.checkForUpdates)?.title.contains("1.2.1") == true)

        let appStorePlan = StatusMenuPlan.make(
            status: .idle,
            permissions: perms,
            settings: .defaults,
            updatesAvailable: false,
            availableUpdateVersion: "1.2.1"
        )
        XCTAssertNil(appStorePlan.item(.checkForUpdates))
    }

    @MainActor
    func testOverlayActionBarSyncsToolAndColorBidirectionally() {
        let bar = OverlayActionBarController()
        bar.show(on: NSRect(x: 0, y: 0, width: 1440, height: 900), initialTool: .pen, initialColor: .red, onAction: { _ in })
        defer { bar.close() }

        XCTAssertEqual(bar.activeTool, .pen)
        XCTAssertEqual(bar.activeColor, .red)

        bar.syncState(tool: .arrow, color: .blue, isTyping: false)
        XCTAssertEqual(bar.activeTool, .arrow)
        XCTAssertEqual(bar.activeColor, .blue)
    }

    func testCodesignVerificationRejectsAdHocAndSpoofedIdentifiersAndAcceptsValidDeveloperID() {
        let valid = """
        Executable=/tmp/DoraZoom.app/Contents/MacOS/ZoomIt
        Identifier=com.duola.dorazoom
        Format=app bundle with Mach-O universal (x86_64 arm64)
        Authority=Developer ID Application: cong ni (26GG8J688T)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=26GG8J688T
        """
        XCTAssertTrue(AppUpdatePolicy.verifyCodesignDetails(valid, expectedBundleID: AppUpdatePolicy.expectedBundleID))

        // Crafted ad-hoc binary trying to spoof TeamIdentifier inside Identifier=
        let spoofedAdHoc = """
        Executable=/tmp/evil.app/Contents/MacOS/ZoomIt
        Identifier=TeamIdentifier=26GG8J688T
        Signature=adhoc
        TeamIdentifier=not set
        """
        XCTAssertFalse(AppUpdatePolicy.verifyCodesignDetails(spoofedAdHoc, expectedBundleID: AppUpdatePolicy.expectedBundleID))

        // Valid Developer ID from a DIFFERENT app signed by same team must be rejected
        let wrongBundleID = """
        Identifier=com.duola.otherapp
        Authority=Developer ID Application: cong ni (26GG8J688T)
        TeamIdentifier=26GG8J688T
        """
        XCTAssertFalse(AppUpdatePolicy.verifyCodesignDetails(wrongBundleID, expectedBundleID: AppUpdatePolicy.expectedBundleID))

        // Missing Developer ID authority
        let missingAuthority = """
        Identifier=com.duola.dorazoom
        TeamIdentifier=26GG8J688T
        """
        XCTAssertFalse(AppUpdatePolicy.verifyCodesignDetails(missingAuthority, expectedBundleID: AppUpdatePolicy.expectedBundleID))
    }
}
