import Darwin
import Foundation
import XCTest
@testable import DoraZoomContextCore

final class DoraZoomContextCoreTests: XCTestCase {
    private func makeTempDir(prefix: String = "dorazoom-context-core-test") -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func posixMode(of url: URL) throws -> Int? {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue
    }

    private func makeMinimalPNGData(width: UInt32 = 320, height: UInt32 = 240) -> Data {
        var bytes: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG magic
            0x00, 0x00, 0x00, 0x0D,                         // IHDR length = 13
            0x49, 0x48, 0x44, 0x52                          // "IHDR"
        ]
        bytes.append(UInt8((width >> 24) & 0xFF))
        bytes.append(UInt8((width >> 16) & 0xFF))
        bytes.append(UInt8((width >> 8) & 0xFF))
        bytes.append(UInt8(width & 0xFF))
        bytes.append(UInt8((height >> 24) & 0xFF))
        bytes.append(UInt8((height >> 16) & 0xFF))
        bytes.append(UInt8((height >> 8) & 0xFF))
        bytes.append(UInt8(height & 0xFF))
        return Data(bytes)
    }

    // MARK: - SecretTextRedactor

    func testSecretTextRedactorRedactsAllCategoriesWithoutLeaking() {
        let samples: [(label: String, secret: String)] = [
            ("openai", "sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz123456"),
            ("anthropic", "sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWx"),
            ("github", "ghp_1234567890abcdefghij1234567890ab"),
            ("aws", "AKIAIOSFODNN7EXAMPLE"),
            ("google", "AIzaSyA1234567890abcdefghijklmnopqrs123"),
            ("slack", "xoxb-1234567890-1234567890-abcdefgh"),
            ("jwt", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"),
            ("pem", "-----BEGIN RSA PRIVATE KEY-----"),
            ("bearer", "Bearer super_secret_token_value_12345"),
            ("email", "alice.dev@example.com"),
            ("phone_us", "+1 (415) 555-0199"),
            ("phone_cn", "+86 13800138000"),
            ("assignment", "my_super_s3cret_pass"),
            ("jwt_slashed_zero_ocr", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMØNTY30CJ9.AbCdEfGhIjKlMnOpQrSt"),
            ("openai_endash_ocr", "sk–proj–AbCdEfGhIjKlMnOpQrStUvWxYz123456")
        ]

        for sample in samples {
            let input = sample.label == "assignment" ? "password=\(sample.secret)" : "val \(sample.secret) end"
            let result = SecretTextRedactor.redactText(input)
            XCTAssertGreaterThan(result.count, 0, "Expected redaction for \(sample.label)")
            XCTAssertFalse(result.redacted.contains(sample.secret), "Leaked \(sample.label) secret")
            XCTAssertTrue(result.redacted.contains("[REDACTED:"), "Missing placeholder for \(sample.label)")
        }
    }

    func testSecretTextRedactorPreservesNonSecrets() {
        let benign = [
            "released on 2026-12-22",
            "host 192.168.100.123 ready",
            "icon@2x.png",
            "password = nil",
            "token: self.token",
            "auth_token = getToken()",
            "secret: String"
        ]
        for line in benign {
            let result = SecretTextRedactor.redactText(line)
            XCTAssertEqual(result.count, 0, "Unexpected false positive on: \(line)")
            XCTAssertEqual(result.redacted, line)
        }
    }

    // MARK: - PersonalContextStore

    func testPersonalContextStoreEnforces0700And0600AndRedactsAndAudits() throws {
        let dir = makeTempDir()
        let secret = "sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz123456"

        let event = try XCTUnwrap(PersonalContextStore.append(
            tStart: Date(timeIntervalSince1970: 1_765_724_000),
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal", windowTitle: "Key \(secret)"),
            intent: "circle_highlight",
            focus: DeicticFocusResult(
                emphasizedText: ["token=\(secret)"],
                typedNotes: ["contact alice@example.com"],
                callouts: [DeicticCalloutFocus(step: 1, targetText: "call 13800138000")],
                gestureKinds: ["ellipse"],
                surroundingText: "safe context"
            ),
            directoryURL: dir,
            id: "evt_unit_1"
        ))

        XCTAssertGreaterThanOrEqual(event.redactedCount, 4)

        let eventsURL = PersonalContextStore.eventsFileURL(in: dir)
        XCTAssertEqual(try posixMode(of: dir), 0o700)
        XCTAssertEqual(try posixMode(of: eventsURL), 0o600)

        let rawEvents = try String(contentsOf: eventsURL, encoding: .utf8)
        XCTAssertFalse(rawEvents.contains(secret))
        XCTAssertFalse(rawEvents.contains("alice@example.com"))
        XCTAssertFalse(rawEvents.contains("13800138000"))

        let auditOK = PersonalContextStore.appendAudit(
            PersonalContextAuditEntry(
                ts: "2026-12-22T05:00:00.000Z",
                reader: "unit.test",
                tool: "cli.timeline",
                returnedCount: 1
            ),
            directoryURL: dir
        )
        XCTAssertTrue(auditOK)
        let auditURL = PersonalContextStore.auditFileURL(in: dir)
        XCTAssertEqual(try posixMode(of: auditURL), 0o600)

        let stats = PersonalContextStore.stats(directoryURL: dir)
        XCTAssertEqual(stats.eventCount, 1)
        XCTAssertEqual(stats.redactedCount, event.redactedCount)
        XCTAssertEqual(stats.agentReadCount, 1)

        PersonalContextStore.clear(directoryURL: dir)
        XCTAssertEqual(PersonalContextStore.stats(directoryURL: dir), .empty)
    }

    func testPersonalContextStoreDropsAllPasswordManagerBundleIDs() {
        let dir = makeTempDir()
        let blacklisted = [
            "com.agilebits.onepassword7",
            "com.apple.keychainaccess",
            "com.apple.Passwords",
            "com.bitwarden.desktop",
            "com.lastpass.LastPass",
            "com.dashlane.Dashlane",
            "com.keepassxc.keepassxc",
            "org.keepassx.keepassx"
        ]
        for bundleID in blacklisted {
            XCTAssertTrue(PersonalContextStore.isBlacklisted(bundleID: bundleID), "Should blacklist \(bundleID)")
            let res = PersonalContextStore.append(
                tStart: Date(),
                scene: PersonalContextScene(appID: bundleID, appName: "Vault"),
                intent: "circle_highlight",
                focus: .empty,
                directoryURL: dir
            )
            XCTAssertNil(res, "Must drop blacklisted app \(bundleID)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: PersonalContextStore.eventsFileURL(in: dir).path))
    }

    func testPersonalContextStoreConcurrentOAppendLinesRemainValidAndBounded() throws {
        let dir = makeTempDir()
        let group = DispatchGroup()
        let workers = 4
        let perWorker = 40
        let huge = String(repeating: "A", count: 5000)

        for w in 0..<workers {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                for i in 0..<perWorker {
                    PersonalContextStore.append(
                        tStart: Date(),
                        scene: PersonalContextScene(appID: "com.todesktop.cursor", appName: "Cursor", windowTitle: "W\(w)-\(i)"),
                        intent: "circle_highlight",
                        focus: DeicticFocusResult(
                            emphasizedText: [huge],
                            typedNotes: [],
                            callouts: [],
                            gestureKinds: ["ellipse"],
                            surroundingText: huge
                        ),
                        directoryURL: dir,
                        id: "evt_\(w)_\(i)"
                    )
                }
            }
        }
        group.wait()

        let raw = try Data(contentsOf: PersonalContextStore.eventsFileURL(in: dir))
        let lines = raw.split(separator: 0x0A, omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, workers * perWorker)
        let decoder = JSONDecoder()
        for line in lines {
            XCTAssertLessThanOrEqual(line.count + 1, PersonalContextStore.maxLineBytes)
            XCTAssertNoThrow(try decoder.decode(PersonalContextEvent.self, from: Data(line)))
        }
    }

    // MARK: - MCPHandoffStore

    func testMCPHandoffStoreValidatesPNGAndEnforcesModesAndLifecycle() throws {
        let dir = makeTempDir()

        XCTAssertThrowsError(try MCPHandoffStore.write(
            pngData: Data("not-a-png".utf8),
            width: 10,
            height: 10,
            directoryURL: dir
        )) { error in
            XCTAssertEqual(error as? MCPHandoffStoreError, .invalidPNG)
        }

        let png = makeMinimalPNGData(width: 640, height: 360)
        XCTAssertTrue(MCPHandoffStore.isValidPNG(png))
        let dims = try XCTUnwrap(MCPHandoffStore.pngDimensions(png))
        XCTAssertEqual(dims.width, 640)
        XCTAssertEqual(dims.height, 360)

        let write1 = try XCTUnwrap(MCPHandoffStore.write(
            pngData: png,
            width: dims.width,
            height: dims.height,
            calloutCount: 2,
            privacyCount: 1,
            source: "macos",
            directoryURL: dir,
            now: Date(timeIntervalSince1970: 1_765_724_100),
            id: "capAlpha"
        ))
        XCTAssertEqual(try posixMode(of: dir), 0o700)
        XCTAssertEqual(try posixMode(of: write1.imageURL), 0o600)
        XCTAssertEqual(try posixMode(of: write1.metadataURL), 0o600)
        XCTAssertEqual(try posixMode(of: write1.latestURL), 0o600)

        XCTAssertEqual(MCPHandoffStore.latest(directoryURL: dir)?.metadata.id, "capAlpha")
        XCTAssertEqual(MCPHandoffStore.get(id: "capAlpha", directoryURL: dir)?.metadata.calloutCount, 2)
        XCTAssertNil(MCPHandoffStore.get(id: "missing", directoryURL: dir))
        XCTAssertEqual(MCPHandoffStore.list(directoryURL: dir).count, 1)

        let removed = MCPHandoffStore.clear(directoryURL: dir)
        XCTAssertEqual(removed, 1) // 1 logical capture removed
        XCTAssertNil(MCPHandoffStore.latest(directoryURL: dir))
        XCTAssertTrue(MCPHandoffStore.list(directoryURL: dir).isEmpty)
    }

    func testMCPHandoffStorePrunesToMaxEntries() throws {
        let dir = makeTempDir()
        let png = makeMinimalPNGData(width: 100, height: 100)
        let base: TimeInterval = 1_765_720_000
        for i in 1...24 {
            _ = try XCTUnwrap(MCPHandoffStore.write(
                pngData: png,
                width: 100,
                height: 100,
                directoryURL: dir,
                now: Date(timeIntervalSince1970: base + Double(i)),
                id: String(format: "c%02d", i)
            ))
        }
        let listed = MCPHandoffStore.list(limit: 50, directoryURL: dir)
        XCTAssertEqual(listed.count, 20)
        XCTAssertEqual(listed.first?.metadata.id, "c24")
        XCTAssertEqual(listed.last?.metadata.id, "c05")
    }
}
