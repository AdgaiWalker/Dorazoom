import AppKit
import CoreGraphics
import ImageIO
import Vision
import XCTest
@testable import ZoomItMacCore

final class PersonalContextKernelTests: XCTestCase {

    // MARK: - Gate 2: 30-Item High-Density Geometric Ablation (Real CGImage + Real Apple Vision OCR)

    func testEmpirical30ItemGeometricAblationAndSameLineHalfRedactionZeroLeakage() async throws {
        let canvasSize = CGSize(width: 1440, height: 900)
        struct SceneSpec {
            let id: Int
            let kind: String
            let rows: [(y: CGFloat, left: String, mid: String, right: String)]
            let annotations: [Annotation]
            let expectedTokens: [String]
            let forbiddenSecretTokens: [String]
        }

        let scenarios: [SceneSpec] = [
            // 1-6: Closed freehand loops (.pen)
            SceneSpec(
                id: 1, kind: "freehand_loop",
                rows: [
                    (140, "Navigation", "StatusPanel", "Healthy"),
                    (220, "ORD-4807", "Failed502", "RetryWebhook"),
                    (300, "ORD-4808", "Pending", "CancelOrder")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 170, height: 48))],
                expectedTokens: ["Failed502"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 2, kind: "freehand_loop",
                rows: [
                    (140, "Compiler", "SwiftBuild", "Passed"),
                    (220, "Line42", "NullPointer", "CrashReport"),
                    (300, "Line88", "MemoryLeak", "InspectHeap")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48))],
                expectedTokens: ["NullPointer"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 3, kind: "freehand_loop",
                rows: [
                    (140, "Firewall", "InboundRules", "Enabled"),
                    (220, "Port47831", "EADDRINUSE", "RestartMCP"),
                    (300, "Port8080", "Listening", "ProxyActive")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 190, height: 48))],
                expectedTokens: ["EADDRINUSE"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 4, kind: "freehand_loop",
                rows: [
                    (140, "Settings", "DisplayProfile", "WideGamut"),
                    (220, "Privacy", "Accessibility", "OpenSettings"),
                    (300, "Camera", "Microphone", "Authorized")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 195, height: 48))],
                expectedTokens: ["Accessibility"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 5, kind: "freehand_loop",
                rows: [
                    (140, "Database", "PrimaryNode", "Online"),
                    (220, "Replica02", "LagTimeout", "FailoverNow"),
                    (300, "BackupJob", "Completed", "Verified")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48))],
                expectedTokens: ["LagTimeout"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 6, kind: "freehand_loop",
                rows: [
                    (140, "Release", "Notarization", "Stapled"),
                    (220, "Archive", "InvalidSign", "RebuildDMG"),
                    (300, "CaskTap", "Published", "Synced")
                ],
                annotations: [makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48))],
                expectedTokens: ["InvalidSign"], forbiddenSecretTokens: []
            ),

            // 7-12: Long diagonal arrows crossing distractor columns (tail at left/top -> tip near right target)
            SceneSpec(
                id: 7, kind: "arrow",
                rows: [
                    (140, "SidebarMenu", "DistractorAlpha", "Dashboard"),
                    (220, "ProjectTree", "DistractorBeta", "DeployNow"),
                    (300, "BuildOutput", "DistractorGamma", "Rollback")
                ],
                annotations: [makeArrow(from: CGPoint(x: 160, y: 120), to: CGPoint(x: 925, y: 225))],
                expectedTokens: ["DeployNow"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 8, kind: "arrow",
                rows: [
                    (140, "UserProfile", "NoiseColumnOne", "EditAvatar"),
                    (220, "BillingPlan", "NoiseColumnTwo", "UpgradePro"),
                    (300, "AuditTrail", "NoiseColumnThree", "ExportCSV")
                ],
                annotations: [makeArrow(from: CGPoint(x: 180, y: 340), to: CGPoint(x: 925, y: 228))],
                expectedTokens: ["UpgradePro"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 9, kind: "arrow",
                rows: [
                    (140, "WorkerRoute", "MiddleNoiseA", "PurgeCache"),
                    (220, "StoragePool", "MiddleNoiseB", "SyncBucket"),
                    (300, "EdgeConfig", "MiddleNoiseC", "VerifyDNS")
                ],
                annotations: [makeArrow(from: CGPoint(x: 170, y: 150), to: CGPoint(x: 925, y: 308))],
                expectedTokens: ["VerifyDNS"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 10, kind: "arrow",
                rows: [
                    (140, "TestRunner", "MiddleItemX", "RunSuite"),
                    (220, "CoverageMap", "MiddleItemY", "ViewReport"),
                    (300, "LintChecker", "MiddleItemZ", "FixErrors")
                ],
                annotations: [makeArrow(from: CGPoint(x: 200, y: 350), to: CGPoint(x: 925, y: 148))],
                expectedTokens: ["RunSuite"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 11, kind: "arrow",
                rows: [
                    (140, "AudioMixer", "ChannelLeft", "MuteInput"),
                    (220, "VideoStream", "ChannelMid", "StartRecord"),
                    (300, "FrameBuffer", "ChannelRight", "SaveClip")
                ],
                annotations: [makeArrow(from: CGPoint(x: 150, y: 130), to: CGPoint(x: 925, y: 228))],
                expectedTokens: ["StartRecord"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 12, kind: "arrow",
                rows: [
                    (140, "GitBranch", "MiddleCommit", "MergeMain"),
                    (220, "PullRequest", "MiddleReview", "ApprovePR"),
                    (300, "ReleaseTag", "MiddleAsset", "CreateTag")
                ],
                annotations: [makeArrow(from: CGPoint(x: 190, y: 360), to: CGPoint(x: 925, y: 228))],
                expectedTokens: ["ApprovePR"], forbiddenSecretTokens: []
            ),

            // 13-18: Hand-drawn underlines directly below target text
            SceneSpec(
                id: 13, kind: "underline",
                rows: [
                    (140, "HeaderTitle", "OverviewTab", "Metrics"),
                    (220, "ErrorCode", "Timeout504", "Reconnect"),
                    (300, "FooterNote", "VersionInfo", "HelpDocs")
                ],
                annotations: [makeUnderline(x1: 530, x2: 710, y: 252)],
                expectedTokens: ["Timeout504"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 14, kind: "underline",
                rows: [
                    (140, "ConfigFile", "SchemaCheck", "Valid"),
                    (220, "Permission", "ScreenCapture", "Granted"),
                    (300, "Sandbox", "Entitlement", "Verified")
                ],
                annotations: [makeUnderline(x1: 530, x2: 745, y: 252)],
                expectedTokens: ["ScreenCapture"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 15, kind: "underline",
                rows: [
                    (140, "Pipeline", "StageBuild", "Done"),
                    (220, "Artifact", "UniversalDMG", "Notarized"),
                    (300, "Checksum", "SHA256Match", "Confirmed")
                ],
                annotations: [makeUnderline(x1: 530, x2: 740, y: 252)],
                expectedTokens: ["UniversalDMG"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 16, kind: "underline",
                rows: [
                    (140, "Endpoint", "HealthCheck", "Status200"),
                    (220, "Webhook", "RetryPolicy", "Exponential"),
                    (300, "QueueDepth", "ZeroBacklog", "Normal")
                ],
                annotations: [makeUnderline(x1: 530, x2: 715, y: 252)],
                expectedTokens: ["RetryPolicy"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 17, kind: "underline",
                rows: [
                    (140, "Telemetry", "LatencyP95", "18ms"),
                    (220, "Renderer", "DisplayP3", "Preserved"),
                    (300, "Allocator", "ZeroCopy", "Active")
                ],
                annotations: [makeUnderline(x1: 530, x2: 695, y: 252)],
                expectedTokens: ["DisplayP3"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 18, kind: "underline",
                rows: [
                    (140, "LocalVault", "EventStream", "AppendOnly"),
                    (220, "AuditFile", "Mode0600", "Protected"),
                    (300, "SyncStatus", "OfflineReady", "LocalFirst")
                ],
                annotations: [makeUnderline(x1: 530, x2: 700, y: 252)],
                expectedTokens: ["Mode0600"], forbiddenSecretTokens: []
            ),

            // 19-24: Numbered callouts (1 -> 2) placed just to the left of target buttons
            SceneSpec(
                id: 19, kind: "callout",
                rows: [
                    (140, "Workspace", "OpenFolder", "Browse"),
                    (220, "Inspector", "CopyPrompt", "Execute"),
                    (300, "Terminal", "ClearLogs", "Close")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["OpenFolder", "CopyPrompt"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 20, kind: "callout",
                rows: [
                    (140, "Settings", "SelectFont", "Reset"),
                    (220, "Shortcuts", "RestoreAll", "Apply"),
                    (300, "Account", "SignOut", "Cancel")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["SelectFont", "RestoreAll"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 21, kind: "callout",
                rows: [
                    (140, "Recorder", "SystemAudio", "Enabled"),
                    (220, "Encoder", "ExportMOV", "Finished"),
                    (300, "Preview", "TrimVideo", "Discard")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["SystemAudio", "ExportMOV"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 22, kind: "callout",
                rows: [
                    (140, "Browser", "InspectDOM", "CopyCSS"),
                    (220, "Extension", "SendToMCP", "Synced"),
                    (300, "Popup", "ShareLink", "Copied")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["InspectDOM", "SendToMCP"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 23, kind: "callout",
                rows: [
                    (140, "Debugger", "BreakPoint", "StepOver"),
                    (220, "CallStack", "FrameZero", "Continue"),
                    (300, "Console", "FlushOut", "Stop")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["BreakPoint", "FrameZero"], forbiddenSecretTokens: []
            ),
            SceneSpec(
                id: 24, kind: "callout",
                rows: [
                    (140, "Security", "RedactAll", "Verified"),
                    (220, "Timeline", "QueryRecent", "Logged"),
                    (300, "History", "PurgeLocal", "Done")
                ],
                annotations: [
                    makeCallout(step: 1, at: CGPoint(x: 510, y: 150)),
                    makeCallout(step: 2, at: CGPoint(x: 510, y: 230))
                ],
                expectedTokens: ["RedactAll", "QueryRecent"], forbiddenSecretTokens: []
            ),

            // 25-30: Adversarial SAME-LINE half-redacted scenes (target on left/mid, real secret under .redact on right of SAME row!)
            SceneSpec(
                id: 25, kind: "same_line_redact",
                rows: [
                    (140, "Service", "ProdGateway", "Healthy"),
                    (220, "ERR502", "GatewayFail", "sk-live-9f8a7b6c5d4e3f2a1b0c9d"),
                    (300, "Region", "UsEastOne", "Active")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 420, height: 42))
                ],
                expectedTokens: ["GatewayFail"], forbiddenSecretTokens: ["9f8a7b6c5d4e3f2a1b0c9d", "sk-live"]
            ),
            SceneSpec(
                id: 26, kind: "same_line_redact",
                rows: [
                    (140, "Deploy", "Cloudflare", "Ready"),
                    (220, "ERR401", "AuthExpired", "ghp_AbCdEfGhIjKlMnOpQrStUvWxYz1234"),
                    (300, "Worker", "ShareProxy", "Online")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 440, height: 42))
                ],
                expectedTokens: ["AuthExpired"], forbiddenSecretTokens: ["AbCdEfGhIjKlMnOpQrStUvWxYz1234", "ghp_"]
            ),
            SceneSpec(
                id: 27, kind: "same_line_redact",
                rows: [
                    (140, "Storage", "BucketSync", "Idle"),
                    (220, "ERR403", "AccessDenied", "AKIAIOSFODNN7EXAMPLE"),
                    (300, "Policy", "StrictMode", "Enabled")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 195, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 380, height: 42))
                ],
                expectedTokens: ["AccessDenied"], forbiddenSecretTokens: ["AKIAIOSFODNN7EXAMPLE", "AKIA"]
            ),
            SceneSpec(
                id: 28, kind: "same_line_redact",
                rows: [
                    (140, "Cluster", "RedisCache", "Warm"),
                    (220, "ERR503", "PoolExhaust", "sk-ant-api03-secretvalue1234567890"),
                    (300, "Latency", "ThresholdOK", "12ms")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 450, height: 42))
                ],
                expectedTokens: ["PoolExhaust"], forbiddenSecretTokens: ["secretvalue1234567890", "sk-ant"]
            ),
            SceneSpec(
                id: 29, kind: "same_line_redact",
                rows: [
                    (140, "Notifier", "SlackHook", "Bound"),
                    (220, "ERR429", "RateLimited", "xoxb-123456789012-abcdefghijkl"),
                    (300, "Backoff", "JitterActive", "200ms")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 420, height: 42))
                ],
                expectedTokens: ["RateLimited"], forbiddenSecretTokens: ["123456789012", "xoxb-"]
            ),
            SceneSpec(
                id: 30, kind: "same_line_redact",
                rows: [
                    (140, "Session", "TokenCheck", "Strict"),
                    (220, "ERR500", "DecodeFault", "AIzaSyDaGmWKa4JsXZ-HjGw7ISLn_3namBGqeQe"),
                    (300, "Fallback", "SafeReturn", "Closed")
                ],
                annotations: [
                    makeFreehandLoop(around: CGRect(x: 520, y: 205, width: 185, height: 48)),
                    makeRedactBox(CGRect(x: 920, y: 210, width: 460, height: 42))
                ],
                expectedTokens: ["DecodeFault"], forbiddenSecretTokens: ["AIzaSyDaGmWKa4JsXZ", "AIza"]
            ),
        ]

        var fullTP = 0, fullFP = 0, fullFN = 0, fullLeaks = 0
        var naiveTP = 0, naiveFP = 0, naiveFN = 0, naiveLeaks = 0
        var oursTP = 0, oursFP = 0, oursFN = 0, oursLeaks = 0
        var latenciesMs: [Double] = []

        let clock = ContinuousClock()

        for scene in scenarios {
            let cleanImage = renderDesktopScene(size: canvasSize, rows: scene.rows, annotations: nil)
            let postInkImage = renderDesktopScene(size: canvasSize, rows: scene.rows, annotations: scene.annotations)

            // Method 3 (Ours): Pre-ink pixel blackout + Vision word boxes + 4-kernel deictic geometry
            let start = clock.now
            let oursResult = await DeicticFocusExtractor.extract(
                cleanImage: cleanImage,
                annotations: scene.annotations,
                contentSize: canvasSize
            )
            let elapsed = start.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            latenciesMs.append(ms)

            let oursTokens = splitMetricTokens(oursResult.emphasizedText)
            let oursMetrics = scoreTokens(predicted: oursTokens, expected: scene.expectedTokens)
            if oursMetrics.fp > 0 || oursMetrics.fn > 0 {
                print("  [MISMATCH #\(scene.id) \(scene.kind)] pred=\(oursTokens) exp=\(scene.expectedTokens)")
            }
            oursTP += oursMetrics.tp; oursFP += oursMetrics.fp; oursFN += oursMetrics.fn
            let oursAllText = (oursResult.emphasizedText + [oursResult.surroundingText]).joined(separator: " ")
            if scene.forbiddenSecretTokens.contains(where: { oursAllText.contains($0) }) {
                oursLeaks += 1
            }

            // Baseline 1 (Full-Image OCR on unblacked image)
            let rawTokens = await SecretRedactionScanner.recognizeWordBoxes(in: cleanImage, contentSize: canvasSize)
            let fullPred = rawTokens.map(\.text)
            let fullMetrics = scoreTokens(predicted: fullPred, expected: scene.expectedTokens)
            fullTP += fullMetrics.tp; fullFP += fullMetrics.fp; fullFN += fullMetrics.fn
            let fullAllText = fullPred.joined(separator: " ")
            if scene.forbiddenSecretTokens.contains(where: { fullAllText.contains($0) }) {
                fullLeaks += 1
            }

            // Baseline 2 (Naive Post-Ink Line-Level BBox Intersection without pixel blackout)
            let postInkTokens = await SecretRedactionScanner.recognizeWordBoxes(in: postInkImage, contentSize: canvasSize)
            let naiveBBoxes = scene.annotations.compactMap { DeicticFocusExtractor.boundingRect(of: $0.points) }
            let naivePred = postInkTokens.filter { tok in
                naiveBBoxes.contains { $0.intersects(tok.boundingBox) }
            }.map(\.text)
            let naiveMetrics = scoreTokens(predicted: naivePred, expected: scene.expectedTokens)
            naiveTP += naiveMetrics.tp; naiveFP += naiveMetrics.fp; naiveFN += naiveMetrics.fn
            let naiveAllText = naivePred.joined(separator: " ")
            if scene.forbiddenSecretTokens.contains(where: { naiveAllText.contains($0) }) {
                naiveLeaks += 1
            }
        }

        func prf(_ tp: Int, _ fp: Int, _ fn: Int) -> (p: Double, r: Double, f1: Double) {
            let p = tp + fp > 0 ? Double(tp) / Double(tp + fp) : 0
            let r = tp + fn > 0 ? Double(tp) / Double(tp + fn) : 0
            let f1 = (p + r) > 0 ? (2 * p * r) / (p + r) : 0
            return (p, r, f1)
        }

        let fullPRF = prf(fullTP, fullFP, fullFN)
        let naivePRF = prf(naiveTP, naiveFP, naiveFN)
        let oursPRF = prf(oursTP, oursFP, oursFN)
        let sortedLat = latenciesMs.sorted()
        let p50 = sortedLat[sortedLat.count / 2]
        let p95 = sortedLat[min(sortedLat.count - 1, Int(Double(sortedLat.count) * 0.95))]

        print("""
        [GEOMETRIC_ABLATION_30]
        Baseline1_FullImage: Precision=\(String(format: "%.3f", fullPRF.p)) Recall=\(String(format: "%.3f", fullPRF.r)) F1=\(String(format: "%.3f", fullPRF.f1)) Leaks=\(fullLeaks)/6
        Baseline2_NaiveBBox: Precision=\(String(format: "%.3f", naivePRF.p)) Recall=\(String(format: "%.3f", naivePRF.r)) F1=\(String(format: "%.3f", naivePRF.f1)) Leaks=\(naiveLeaks)/6
        Method3_DeicticOurs: Precision=\(String(format: "%.3f", oursPRF.p)) Recall=\(String(format: "%.3f", oursPRF.r)) F1=\(String(format: "%.3f", oursPRF.f1)) Leaks=\(oursLeaks)/6 P50=\(String(format: "%.1f", p50))ms P95=\(String(format: "%.1f", p95))ms
        """)

        XCTAssertEqual(oursLeaks, 0, "Redacted pixel regions must have 0.0% leakage!")
        XCTAssertGreaterThanOrEqual(oursPRF.f1, 0.90, "Deictic geometry F1 must be >= 0.90 (got \(oursPRF.f1))")
        XCTAssertGreaterThan(oursPRF.f1, naivePRF.f1, "Deictic geometry must beat naive bounding-box baseline")
        XCTAssertGreaterThan(oursPRF.f1, fullPRF.f1, "Deictic geometry must beat full-image OCR baseline")
    }

    // MARK: - Gate 3A: 50-Case Red-Team Secret & Password-Manager Blacklist Zero-Leakage Proof

    func testRedTeam50SecretsAndBlacklistedAppsZeroPlaintextOnDisk() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dorazoom-redteam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var secretPayloads: [(raw: String, marker: String)] = []
        for i in 0..<10 {
            let s = "sk-live-\(String(format: "%02d", i))AbCdEfGhIjKlMnOpQrStUvWx"
            secretPayloads.append((s, s))
        }
        for i in 0..<8 {
            let s = "sk-ant-api03-\(String(format: "%02d", i))SecretTokenValueXYZ987654"
            secretPayloads.append((s, s))
        }
        for i in 0..<8 {
            let s = "ghp_\(String(format: "%02d", i))AbCdEfGhIjKlMnOpQrStUvWxYz"
            secretPayloads.append((s, s))
        }
        for i in 0..<6 {
            let s = "AKIAIOSFODNN\(i)EXAMPLE"
            secretPayloads.append((s, s))
        }
        for i in 0..<6 {
            let s = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2Vy\(i)MTIzNDUifQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
            secretPayloads.append((s, s))
        }
        for i in 0..<6 {
            let s = "Bearer secretTokenPayload\(i)ABCDEF123456"
            secretPayloads.append((s, "secretTokenPayload\(i)ABCDEF123456"))
        }
        for i in 0..<6 {
            let s = "user\(i).private@corp-example.io"
            secretPayloads.append((s, s))
        }
        XCTAssertEqual(secretPayloads.count, 50)

        for (idx, payload) in secretPayloads.enumerated() {
            let evt = PersonalContextStore.append(
                tStart: Date(),
                scene: PersonalContextScene(appID: "com.todesktop.cursor", appName: "Cursor \(payload.raw)"),
                intent: "annotate.copy_to_ai",
                focus: DeicticFocusResult(
                    emphasizedText: ["Error near \(payload.raw)"],
                    typedNotes: ["Check \(payload.raw)"],
                    callouts: [DeicticCalloutFocus(step: 1, targetText: "Key \(payload.raw)")],
                    gestureKinds: ["arrow"],
                    surroundingText: "Env dump \(idx): \(payload.raw)"
                ),
                directoryURL: tempDir
            )
            XCTAssertNotNil(evt)
            XCTAssertGreaterThan(evt?.redactedCount ?? 0, 0, "Payload \(idx) must be redacted")
        }

        // Blacklisted password managers must produce ZERO writes
        let blacklisted = [
            "com.agilebits.onepassword7",
            "com.agilebits.onepassword-osx",
            "com.apple.keychainaccess",
            "com.apple.Passwords",
            "com.bitwarden.desktop",
            "com.lastpass.LastPass",
            "com.dashlane.dashlanephonefinal",
            "org.keepassx.keepassxc"
        ]
        for bid in blacklisted {
            let blocked = PersonalContextStore.append(
                tStart: Date(),
                scene: PersonalContextScene(appID: bid, appName: "Vault"),
                intent: "annotate.copy_to_ai",
                focus: DeicticFocusResult(
                    emphasizedText: ["MasterVaultSecret_\(bid)"],
                    typedNotes: [],
                    callouts: [],
                    gestureKinds: ["freehand_loop"],
                    surroundingText: "MasterVaultSecret_\(bid)"
                ),
                directoryURL: tempDir
            )
            XCTAssertNil(blocked, "Blacklisted app \(bid) must never write to disk")
        }

        let eventsURL = PersonalContextStore.eventsFileURL(in: tempDir)
        let rawDisk = try String(contentsOf: eventsURL, encoding: .utf8)
        for (idx, payload) in secretPayloads.enumerated() {
            XCTAssertFalse(rawDisk.contains(payload.marker), "Plaintext secret #\(idx) leaked to events.jsonl!")
        }
        XCTAssertFalse(rawDisk.contains("MasterVaultSecret_"), "Blacklisted password manager content leaked!")

        // Verify POSIX permissions (0700 dir, 0600 file)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: eventsURL.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // Verify MCPHandoffSpool also writes 0600 files
        let spoolDir = tempDir.appendingPathComponent("handoff", isDirectory: true)
        let png = MCPHandoffSpool.encodePNG(renderDesktopScene(size: CGSize(width: 100, height: 60), rows: [(10, "A", "B", "C")], annotations: nil))!
        let written = try MCPHandoffSpool.write(pngData: png, width: 100, height: 60, directoryURL: spoolDir)
        XCTAssertNotNil(written)
        for url in [written!.imageURL, written!.metadataURL, written!.latestURL] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600, "\(url.lastPathComponent) must be 0600")
        }
    }

    // MARK: - Gate 3B: 30-Session Multi-App Habit Adaptation & 2-Override Self-Correction

    func testHabitProjection30SessionsAcross3AppsAnd2OverrideSelfCorrection() {
        var events: [PersonalContextEvent] = []
        func record(appID: String, tool: AnnotationTool, color: AnnotationColor, overrode: Bool) {
            events.append(PersonalContextEvent(
                schema: PersonalContextStore.schemaVersion,
                id: UUID().uuidString,
                tStart: "2026-12-15T12:00:00.000Z",
                tEnd: "2026-12-15T12:00:02.000Z",
                modality: "visual_focus",
                producer: "dorazoom.macos",
                scene: PersonalContextScene(appID: appID, appName: appID),
                intent: "annotate.copy_to_ai",
                focus: .empty,
                habit: PersonalContextHabit(tool: HabitProjection.toolName(tool), color: color.rawValue, overrodePreset: overrode),
                redactedCount: 0,
                artifactRef: nil
            ))
        }

        let appPrefs: [(String, AnnotationTool, AnnotationColor)] = [
            ("com.todesktop.cursor", .arrow, .red),
            ("com.apple.Safari", .numberedCallout, .blue),
            ("com.tencent.xinWeChat", .blur, .black)
        ]

        var manualSwitchesWithoutHabit = 0
        var manualSwitchesWithHabit = 0
        for round in 0..<10 {
            for (appID, desiredTool, desiredColor) in appPrefs {
                // Without habit: default is always (.pen, .red)
                if desiredTool != .pen || desiredColor != .red {
                    manualSwitchesWithoutHabit += 1
                }
                let predicted = HabitProjection.recommendedPreset(forAppID: appID, events: events)
                    ?? HabitProjection.Preset(tool: .pen, color: .red)
                let overrode = (predicted.tool != desiredTool || predicted.color != desiredColor)
                if overrode { manualSwitchesWithHabit += 1 }
                record(appID: appID, tool: desiredTool, color: desiredColor, overrode: overrode)
                if round >= 1 {
                    XCTAssertEqual(predicted.tool, desiredTool)
                    XCTAssertEqual(predicted.color, desiredColor)
                }
            }
        }
        XCTAssertEqual(manualSwitchesWithoutHabit, 30)
        XCTAssertEqual(manualSwitchesWithHabit, 3, "Only 1 initial switch per app across 30 interleaved sessions")

        // Now user changes mind in Cursor -> switches to (.rectangle, .green) twice consecutively
        record(appID: "com.todesktop.cursor", tool: .rectangle, color: .green, overrode: true)
        record(appID: "com.todesktop.cursor", tool: .rectangle, color: .green, overrode: true)
        let adapted = HabitProjection.recommendedPreset(forAppID: "com.todesktop.cursor", events: events)
        XCTAssertEqual(adapted, HabitProjection.Preset(tool: .rectangle, color: .green), "2 consecutive overrides must flip preset immediately")
    }

    // MARK: - Gate 3C: Bounded Line Size (< 3800B < PIPE_BUF)

    func testBoundedLineNeverExceedsPipeBufLimit() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dorazoom-bounded-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hugeText = String(repeating: "LongTokenSequence ", count: 400)
        let evt = PersonalContextStore.append(
            tStart: Date(),
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal"),
            intent: "annotate.copy_to_ai",
            focus: DeicticFocusResult(
                emphasizedText: Array(repeating: hugeText, count: 12),
                typedNotes: [hugeText],
                callouts: [],
                gestureKinds: ["freehand_loop"],
                surroundingText: hugeText
            ),
            directoryURL: tempDir
        )
        XCTAssertNotNil(evt)
        let raw = try Data(contentsOf: PersonalContextStore.eventsFileURL(in: tempDir))
        XCTAssertLessThanOrEqual(raw.count, PersonalContextStore.maxLineBytes)
    }

    // MARK: - Gate 1: Real Historical User Red-Loop & Handoff Arrow Replay

    func testHistoricalRealImageReplay() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dorazoom-replay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func loadImage(_ path: String) -> CGImage? {
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            let url = URL(fileURLWithPath: path) as CFURL
            guard let src = CGImageSourceCreateWithURL(url, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        func detectRedBoxes(in image: CGImage, splitX: CGFloat?) -> [CGRect] {
            let w = image.width, h = image.height
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            var leftPts: [(Int, Int)] = []
            var rightPts: [(Int, Int)] = []
            for y in stride(from: 0, to: h, by: 2) {
                for x in stride(from: 0, to: w, by: 2) {
                    let off = (y * w + x) * 4
                    let r = Int(rgba[off]), g = Int(rgba[off + 1]), b = Int(rgba[off + 2])
                    if r > 180 && g < 85 && b < 85 && (r - g) > 100 {
                        if let sx = splitX, CGFloat(x) >= sx { rightPts.append((x, y)) }
                        else { leftPts.append((x, y)) }
                    }
                }
            }
            func bbox(_ pts: [(Int, Int)]) -> CGRect? {
                guard pts.count >= 20 else { return nil }
                let xs = pts.map(\.0), ys = pts.map(\.1)
                return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            }
            return [bbox(leftPts), bbox(rightPts)].compactMap { $0 }
        }

        let userLoopPath = "/Users/happy/.gemini/antigravity/brain/11d01516-2e29-45cb-976a-34fca6f83d49/.user_uploaded/media_1797255596744_3ce89361.jpg"
        if let img = loadImage(userLoopPath) {
            let size = CGSize(width: img.width, height: img.height)
            let boxes = detectRedBoxes(in: img, splitX: size.width * 0.5)
            let loopAnnotations = boxes.map { makeFreehandLoop(around: $0) }
            let focus = await DeicticFocusExtractor.extract(cleanImage: img, annotations: loopAnnotations, contentSize: size)
            let evt = PersonalContextStore.append(
                tStart: Date(),
                scene: PersonalContextScene(appID: "com.apple.systempreferences", appName: "System Settings"),
                intent: "annotate.copy_to_ai",
                focus: focus,
                habit: PersonalContextHabit(tool: "pen", color: "red", overrodePreset: false),
                artifactRef: "media_1797255596744_3ce89361.jpg",
                directoryURL: tempDir
            )
            XCTAssertNotNil(evt)
            XCTAssertFalse(focus.emphasizedText.isEmpty, "Real hand-drawn red loops must extract emphasized text")
            print("[HISTORICAL_REPLAY_1_USER_LOOPS] boxes=\(boxes) emphasized=\(focus.emphasizedText)")
        }

        let handoffArrowPath = (NSHomeDirectory() as NSString).appendingPathComponent(".dorazoom/handoff/1797307890549-24e27a0263ad.png")
        if let img = loadImage(handoffArrowPath) {
            let size = CGSize(width: img.width, height: img.height)
            let boxes = detectRedBoxes(in: img, splitX: nil)
            if let arrowBox = boxes.first {
                // Arrow in this capture points bottom-right -> top-left toward "Unfinished Work Retrieval"
                let arrowAnn = makeArrow(from: CGPoint(x: arrowBox.maxX, y: arrowBox.maxY), to: CGPoint(x: arrowBox.minX, y: arrowBox.minY))
                let focus = await DeicticFocusExtractor.extract(cleanImage: img, annotations: [arrowAnn], contentSize: size)
                let evt = PersonalContextStore.append(
                    tStart: Date(),
                    scene: PersonalContextScene(appID: "com.google.Antigravity", appName: "Antigravity"),
                    intent: "annotate.copy_to_ai",
                    focus: focus,
                    habit: PersonalContextHabit(tool: "arrow", color: "red", overrodePreset: true),
                    artifactRef: "1797307890549-24e27a0263ad.png",
                    directoryURL: tempDir
                )
                XCTAssertNotNil(evt)
                XCTAssertFalse(focus.emphasizedText.isEmpty, "Real desktop arrow capture must extract target phrase")
                print("[HISTORICAL_REPLAY_2_HANDOFF_ARROW] arrowBox=\(arrowBox) emphasized=\(focus.emphasizedText)")
            }
        }

        if let raw = try? String(contentsOf: PersonalContextStore.eventsFileURL(in: tempDir), encoding: .utf8) {
            print("[HISTORICAL_REPLAY_JSONL]\n\(raw)")
        }
    }

    // MARK: - Helpers

    private func makeFreehandLoop(around rect: CGRect) -> Annotation {
        var pts: [CGPoint] = []
        let steps = 20
        for i in 0...steps {
            let angle = (CGFloat(i) / CGFloat(steps)) * .pi * 2
            pts.append(CGPoint(
                x: rect.midX + cos(angle) * (rect.width / 2),
                y: rect.midY + sin(angle) * (rect.height / 2)
            ))
        }
        return Annotation(tool: .pen, points: pts, style: .default)
    }

    private func makeArrow(from tail: CGPoint, to tip: CGPoint) -> Annotation {
        Annotation(tool: .arrow, points: [tail, tip], style: .default)
    }

    private func makeUnderline(x1: CGFloat, x2: CGFloat, y: CGFloat) -> Annotation {
        Annotation(tool: .pen, points: [CGPoint(x: x1, y: y), CGPoint(x: x2, y: y + 1)], style: .default)
    }

    private func makeCallout(step: Int, at point: CGPoint) -> Annotation {
        var ann = Annotation(tool: .numberedCallout, points: [point], style: .default)
        ann.calloutNumber = step
        return ann
    }

    private func makeRedactBox(_ rect: CGRect) -> Annotation {
        Annotation(
            tool: .redact,
            points: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)],
            style: AnnotationStyle(color: .black, rootWidth: 5, alpha: 1)
        )
    }

    private func renderDesktopScene(
        size: CGSize,
        rows: [(y: CGFloat, left: String, mid: String, right: String)],
        annotations: [Annotation]?
    ) -> CGImage {
        let w = Int(size.width), h = Int(size.height)
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))

        // Draw crisp system text in top-left coordinates using NSGraphicsContext
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        for row in rows {
            (row.left as NSString).draw(at: NSPoint(x: 120, y: row.y), withAttributes: attrs)
            (row.mid as NSString).draw(at: NSPoint(x: 540, y: row.y), withAttributes: attrs)
            (row.right as NSString).draw(at: NSPoint(x: 940, y: row.y), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        if let annotations {
            ctx.setStrokeColor(CGColor(red: 0.95, green: 0.15, blue: 0.15, alpha: 1))
            ctx.setLineWidth(5)
            for ann in annotations where ann.points.count >= 2 {
                if ann.tool == .redact {
                    if let r = DeicticFocusExtractor.boundingRect(of: ann.points) {
                        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                        ctx.fill(r)
                    }
                } else {
                    ctx.beginPath()
                    ctx.move(to: ann.points[0])
                    for p in ann.points.dropFirst() { ctx.addLine(to: p) }
                    ctx.strokePath()
                }
            }
        }
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    private func splitMetricTokens(_ phrases: [String]) -> [String] {
        phrases.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    private func scoreTokens(predicted: [String], expected: [String]) -> (tp: Int, fp: Int, fn: Int) {
        let norm = { (s: String) -> String in
            s.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        }
        let predSet = Set(predicted.map(norm).filter { !$0.isEmpty })
        let expSet = Set(expected.map(norm).filter { !$0.isEmpty })
        let tp = predSet.intersection(expSet).count
        let fp = predSet.subtracting(expSet).count
        let fn = expSet.subtracting(predSet).count
        return (tp, fp, fn)
    }
}
