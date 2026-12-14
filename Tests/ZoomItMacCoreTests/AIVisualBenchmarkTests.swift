import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ZoomItMacCore

/// Cut #2 Empirical 30-Task AI Visual Understanding A/B Blind Benchmark Generator.
///
/// Inactive during normal `swift test` unless `DORAZOOM_RUN_AI_BENCHMARK_DIR` is set.
/// When enabled, renders 30 high-density 1728x1117 Display P3 macOS UI scenes across
/// 6 real-world categories and exports paired blinded PNGs:
///   - Arm A (baseline): Full 1728x1117 screen + legacy raw unsmoothed 2.5pt polyline, no halo, no auto-redact.
///   - Arm B (dorazoom): Real `AnnotationController` (C1 Bezier + optical halo/shadow + adaptive callout)
///                       + real `AnnotationContextCropPlanner` smart crop
///                       + real `SecretRedactionScanner` (Vision OCR) + `PrivacyAnnotationCompositor` on privacy tasks.
final class AIVisualBenchmarkTests: XCTestCase {
    private struct BenchmarkManifest: Codable {
        let version: String
        let viewportWidth: Int
        let viewportHeight: Int
        let totalTasks: Int
        let tasks: [TaskEntry]
    }

    private struct TaskEntry: Codable {
        let id: String
        let category: String
        let question: String
        let expectedAnswer: String
        let secretValue: String?
        let armXFile: String
        let armYFile: String
        let armXCondition: String // "baseline" or "dorazoom"
        let armYCondition: String
        let baselineWidth: Int
        let baselineHeight: Int
        let dorazoomWidth: Int
        let dorazoomHeight: Int
        let dorazoomDetectedSecretsCount: Int
    }

    private struct RawTaskSpec {
        let id: String
        let category: String
        let question: String
        let expectedAnswer: String
        let secretValue: String?
        let drawScene: (CGContext, CGRect) -> Void
        let buildAnnotations: (AnnotationController) -> Void
        let drawBaselineMark: (CGContext) -> Void
    }

    @MainActor
    func testGenerate30TaskBlindedAIBenchmarkDataset() async throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["DORAZOOM_RUN_AI_BENCHMARK_DIR"],
              !outDirPath.isEmpty else {
            return
        }

        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        let blindedDir = outDir.appendingPathComponent("blinded", isDirectory: true)
        try FileManager.default.createDirectory(at: blindedDir, withIntermediateDirectories: true)

        let viewport = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let specs = makeAll30Specs(viewport: viewport)
        XCTAssertEqual(specs.count, 30)

        var entries: [TaskEntry] = []
        entries.reserveCapacity(specs.count)

        for (index, spec) in specs.enumerated() {
            guard let baseScene = renderDisplayP3Image(size: viewport.size, draw: { ctx in
                spec.drawScene(ctx, viewport)
            }) else {
                XCTFail("Failed to render base scene for \(spec.id)")
                return
            }

            // --- Arm A: Baseline (full 1728x1117, raw 2.5pt polyline, no halo, no crop, no redaction) ---
            guard let baselineImage = renderDisplayP3Image(size: viewport.size, draw: { ctx in
                drawTopLeftCGImage(baseScene, in: ctx, bounds: viewport)
                spec.drawBaselineMark(ctx)
            }) else {
                XCTFail("Failed to render baseline image for \(spec.id)")
                return
            }

            // --- Arm B: DoraZoom actual production pipeline ---
            let controller = AnnotationController()
            var detectedSecretsCount = 0
            if spec.secretValue != nil {
                let rects = await SecretRedactionScanner.scanImage(baseScene, contentSize: viewport.size)
                detectedSecretsCount = rects.count
                if !rects.isEmpty {
                    _ = controller.applyBatchRedactions(rects)
                }
            }
            spec.buildAnnotations(controller)

            let operations = controller.renderPlanSnapshot
            let identity = CGAffineTransform.identity
            let privacyComposited = PrivacyAnnotationCompositor.composite(
                source: baseScene,
                operations: operations,
                contentToImageTransform: identity
            ) ?? baseScene

            guard let fullDoraZoom = renderDisplayP3Image(size: viewport.size, draw: { ctx in
                drawTopLeftCGImage(privacyComposited, in: ctx, bounds: viewport)
                controller.render(in: ctx, bounds: viewport, includesPrivacyPreview: false)
            }) else {
                XCTFail("Failed to render DoraZoom image for \(spec.id)")
                return
            }

            // Crop around user's non-redaction marks (matching real DoraZoom Enter / Cmd+Shift+C behavior)
            let snapshot = controller.annotationSnapshot
            let userMarks = snapshot.filter { $0.tool != .redact }
            let cropAnnotations = userMarks.isEmpty ? snapshot : userMarks
            let cropRect = AnnotationContextCropPlanner.cropRect(for: cropAnnotations, in: viewport)
            let dorazoomImage = AnnotationContextCropPlanner.cropImage(fullDoraZoom, cropRect: cropRect, viewportBounds: viewport) ?? fullDoraZoom

            // Deterministic blinding flip so ~half have X=baseline and ~half have X=dorazoom
            let swapArms = ((index * 7 + 3) % 2) == 1
            let xFile = "item_\(spec.id)_x.png"
            let yFile = "item_\(spec.id)_y.png"
            let xImg = swapArms ? dorazoomImage : baselineImage
            let yImg = swapArms ? baselineImage : dorazoomImage

            try writePNG(xImg, to: blindedDir.appendingPathComponent(xFile))
            try writePNG(yImg, to: blindedDir.appendingPathComponent(yFile))

            entries.append(TaskEntry(
                id: spec.id,
                category: spec.category,
                question: spec.question,
                expectedAnswer: spec.expectedAnswer,
                secretValue: spec.secretValue,
                armXFile: xFile,
                armYFile: yFile,
                armXCondition: swapArms ? "dorazoom" : "baseline",
                armYCondition: swapArms ? "baseline" : "dorazoom",
                baselineWidth: baselineImage.width,
                baselineHeight: baselineImage.height,
                dorazoomWidth: dorazoomImage.width,
                dorazoomHeight: dorazoomImage.height,
                dorazoomDetectedSecretsCount: detectedSecretsCount
            ))
        }

        let manifest = BenchmarkManifest(
            version: "cut2-v1",
            viewportWidth: Int(viewport.width),
            viewportHeight: Int(viewport.height),
            totalTasks: entries.count,
            tasks: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: outDir.appendingPathComponent("manifest.json"), options: .atomic)
        print("[AI-BENCH] Generated 30 tasks (60 blinded Display P3 PNGs) in \(outDir.path)")
    }

    // MARK: - 30 Realistic High-Density macOS UI Tasks

    @MainActor
    private func makeAll30Specs(viewport: CGRect) -> [RawTaskSpec] {
        var specs: [RawTaskSpec] = []
        specs.append(contentsOf: makeDarkIDETasks())
        specs.append(contentsOf: makeSaaSDashboardTasks())
        specs.append(contentsOf: makeSystemSettingsTasks())
        specs.append(contentsOf: makeAdversarialContrastTasks())
        specs.append(contentsOf: makeMultiStepWorkflowTasks())
        specs.append(contentsOf: makePrivacyAdjacentTasks())
        return specs
    }

    // MARK: Category 1: Dark IDE Code Debugging (01..05)

    @MainActor
    private func makeDarkIDETasks() -> [RawTaskSpec] {
        let codeLines: [String] = [
            "import Foundation",
            "final class CheckoutClient {",
            "    private let baseURL: URL",
            "    private var maxRetries: Int = 3",
            "    private var backoffMs: Int = 250",
            "    private var keepAlive: Bool = true",
            "    private var strictTLS: Bool = true",
            "    private var logHeaders: Bool = false",
            "    func configureSession() -> SessionConfig {",
            "        var cfg = SessionConfig.default",
            "        cfg.isCached = true",
            "        cfg.isCompressed = true",
            "        cfg.isVisible = false",
            "        cfg.isEnabled = false",
            "        cfg.isLocked = false",
            "        cfg.poolSize = 16",
            "        cfg.idleLimitSec = 90",
            "        return cfg",
            "    }",
            "    func executeCharge(amountCents: Int, attempt: Int) async throws {",
            "        let headerTag = \"x-idem-key\"",
            "        let regionCode = \"us-east-1\"",
            "        let currency = \"USD\"",
            "        var connectMs = 5000",
            "        var readMs = 5000",
            "        var timeoutMs = 5000",
            "        var timeoutMs = 500",
            "        var backoffMs = 500",
            "        let limit = 12",
            "        if attempt > limit { throw ChargeError.exhausted }",
            "        if attempt >= limit { throw ChargeError.throttled }",
            "        if attempt <= 0 { throw ChargeError.invalid }",
            "        let payload = try encode(amountCents, currency: currency)",
            "        try await transport.send(payload, timeout: timeoutMs)",
            "    }",
            "}"
        ]
        let sidebarFiles = [
            "AppBootstrap.swift", "AuthSession.swift", "BillingLedger.swift",
            "CheckoutClient.swift", "DiscountEngine.swift", "InvoicePDF.swift",
            "PaymentCache.swift", "PaymentGateway.swift", "PaymentModel.swift",
            "PaymentRetry.swift", "ReceiptMailer.swift", "RefundWorker.swift",
            "TaxCalculator.swift", "WebhookRouter.swift"
        ]
        let terminalLines = [
            "[21:14:02] swift test --filter CheckoutTests",
            "[21:14:03] Connecting staging-api.acme.internal:443 ...",
            "[21:14:03] WARN: TLS handshake latency 482ms",
            "[21:14:04] ERROR: ERR_TLS_HANDSHAKE_TIMEOUT on node-02",
            "[21:14:04] ERROR: ERR_TLS_CERT_ALTNAME on node-04",
            "[21:14:05] ERROR: ERR_TLS_CERT_EXPIRED on node-09",
            "[21:14:05] 3 tests failed, 41 passed in 3.12s"
        ]

        let drawIDE: (CGContext, CGRect) -> Void = { ctx, bounds in
            self.fillRect(ctx, bounds, hex: 0x16181D)
            // Top title bar
            self.fillRect(ctx, CGRect(x: 0, y: 0, width: bounds.width, height: 38), hex: 0x1E2128)
            self.drawText(ctx, "CheckoutClient.swift — PaymentsCore (main)", at: CGPoint(x: 300, y: 11), size: 12.5, color: NSColor(white: 0.78, alpha: 1))
            // Sidebar
            self.fillRect(ctx, CGRect(x: 0, y: 38, width: 256, height: bounds.height - 38), hex: 0x1A1D24)
            self.drawText(ctx, "EXPLORER", at: CGPoint(x: 18, y: 54), size: 11, weight: .bold, color: NSColor(white: 0.55, alpha: 1))
            for (i, name) in sidebarFiles.enumerated() {
                let y = CGFloat(82 + i * 26)
                if name == "CheckoutClient.swift" {
                    self.fillRect(ctx, CGRect(x: 0, y: y - 4, width: 256, height: 24), hex: 0x262C38)
                }
                self.drawText(ctx, name, at: CGPoint(x: 28, y: y), size: 12.5, color: NSColor(white: 0.84, alpha: 1))
            }
            // Editor pane
            for (i, line) in codeLines.enumerated() {
                let y = CGFloat(54 + i * 22)
                let num = String(format: "%2d", i + 1)
                self.drawMono(ctx, num, at: CGPoint(x: 278, y: y), size: 12.5, color: NSColor(white: 0.42, alpha: 1))
                self.drawMono(ctx, line, at: CGPoint(x: 318, y: y), size: 12.5, color: NSColor(red: 0.86, green: 0.89, blue: 0.94, alpha: 1))
            }
            // Right minimap / inspector noise
            self.fillRect(ctx, CGRect(x: 1320, y: 38, width: 408, height: 820), hex: 0x191C22)
            self.drawText(ctx, "SYMBOLS & DIAGNOSTICS", at: CGPoint(x: 1344, y: 54), size: 11, weight: .bold, color: NSColor(white: 0.55, alpha: 1))
            for i in 0..<24 {
                self.drawMono(ctx, "metric_\(i): \(100 + i * 17)ms (ok)", at: CGPoint(x: 1344, y: CGFloat(82 + i * 24)), size: 11.5, color: NSColor(white: 0.62, alpha: 1))
            }
            // Bottom terminal
            self.fillRect(ctx, CGRect(x: 256, y: 868, width: bounds.width - 256, height: bounds.height - 868), hex: 0x121419)
            self.drawText(ctx, "TERMINAL — zsh", at: CGPoint(x: 278, y: 880), size: 11, weight: .bold, color: NSColor(white: 0.58, alpha: 1))
            for (i, t) in terminalLines.enumerated() {
                let color = t.contains("ERROR") ? NSColor(red: 0.95, green: 0.45, blue: 0.45, alpha: 1) : NSColor(white: 0.78, alpha: 1)
                self.drawMono(ctx, t, at: CGPoint(x: 278, y: CGFloat(906 + i * 24)), size: 12.5, color: color)
            }
        }

        // Line y helper: line N (1-based) is at y = 54 + (N-1)*22
        let lineY: (Int) -> CGFloat = { CGFloat(54 + ($0 - 1) * 22) }

        return [
            RawTaskSpec(
                id: "01",
                category: "dark_ide",
                question: "In this IDE screenshot, a single code assignment on a specific line is circled. Return the exact line number and assignment in the format `L<number>:<identifier>=<value>` (for example `L24:connectMs=5000`).",
                expectedAnswer: "L27:timeoutMs=500",
                secretValue: nil,
                drawScene: drawIDE,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    self.addFreehandOval(to: c, rect: CGRect(x: 392, y: lineY(27) - 5, width: 152, height: 24))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 392, y: lineY(27) - 5, width: 152, height: 24), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "02",
                category: "dark_ide",
                question: "In this IDE screenshot, an arrow points to a specific boolean assignment line. Return the exact line number and property=value in format `L<number>:<property>=<value>` (for example `L13:isVisible=false`).",
                expectedAnswer: "L14:isEnabled=false",
                secretValue: nil,
                drawScene: drawIDE,
                buildAnnotations: { c in
                    self.configure(c, color: .orange, width: 4.5)
                    // Arrow tip at first point, tail at second point
                    c.begin(at: CGPoint(x: 548, y: lineY(14) + 8), tool: .arrow)
                    c.end(at: CGPoint(x: 680, y: lineY(14) + 8))
                },
                drawBaselineMark: { ctx in
                    self.drawRawLine(ctx, from: CGPoint(x: 680, y: lineY(14) + 8), to: CGPoint(x: 548, y: lineY(14) + 8), color: .systemOrange)
                }
            ),
            RawTaskSpec(
                id: "03",
                category: "dark_ide",
                question: "In this IDE screenshot, a short red underline marks one comparison operator on a specific line. Return `L<number>:<operator>` (for example `L30:>`).",
                expectedAnswer: "L31:>=",
                secretValue: nil,
                drawScene: drawIDE,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.0)
                    let y = lineY(31) + 17
                    c.begin(at: CGPoint(x: 452, y: y), tool: .pen)
                    c.update(at: CGPoint(x: 466, y: y + 1))
                    c.end(at: CGPoint(x: 478, y: y))
                },
                drawBaselineMark: { ctx in
                    let y = lineY(31) + 17
                    self.drawRawLine(ctx, from: CGPoint(x: 452, y: y), to: CGPoint(x: 478, y: y), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "04",
                category: "dark_ide",
                question: "In this IDE screenshot, one Swift filename in the left sidebar explorer is boxed. Return ONLY the exact filename (for example `PaymentCache.swift`).",
                expectedAnswer: "PaymentGateway.swift",
                secretValue: nil,
                drawScene: drawIDE,
                buildAnnotations: { c in
                    self.configure(c, color: .yellow, width: 4.0)
                    let y = CGFloat(82 + 7 * 26)
                    c.begin(at: CGPoint(x: 20, y: y - 4), tool: .rectangle)
                    c.end(at: CGPoint(x: 205, y: y + 20))
                },
                drawBaselineMark: { ctx in
                    let y = CGFloat(82 + 7 * 26)
                    self.drawRawRect(ctx, rect: CGRect(x: 20, y: y - 4, width: 185, height: 24), color: .systemYellow)
                }
            ),
            RawTaskSpec(
                id: "05",
                category: "dark_ide",
                question: "In the terminal panel of this IDE screenshot, one specific error code token is circled. Return ONLY that exact `ERR_...` token.",
                expectedAnswer: "ERR_TLS_CERT_ALTNAME",
                secretValue: nil,
                drawScene: drawIDE,
                buildAnnotations: { c in
                    self.configure(c, color: .green, width: 4.5)
                    let y = CGFloat(906 + 4 * 24)
                    self.addFreehandOval(to: c, rect: CGRect(x: 405, y: y - 5, width: 186, height: 24))
                },
                drawBaselineMark: { ctx in
                    let y = CGFloat(906 + 4 * 24)
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 405, y: y - 5, width: 186, height: 24), color: .systemGreen)
                }
            )
        ]
    }

    // MARK: Category 2: Dense Light SaaS Dashboard & Table (06..10)

    @MainActor
    private func makeSaaSDashboardTasks() -> [RawTaskSpec] {
        let kpis: [(String, String)] = [
            ("Net ARR", "$14,280"), ("MRR Delta", "$14,820"), ("Churn", "$14,802"), ("Expansion", "$9,410"),
            ("Active Seats", "4,128"), ("Trial Conv", "18.4%"), ("Refund Rate", "0.72%"), ("P99 Latency", "412ms")
        ]
        let statuses = [
            "Succeeded", "Succeeded", "Pending", "Succeeded", "Succeeded",
            "Failed (504)", "Failed (502)", "Failed (500)", "Succeeded", "Succeeded",
            "Succeeded", "Pending", "Succeeded", "Succeeded", "Succeeded", "Succeeded"
        ]

        let drawSaaS: (CGContext, CGRect) -> Void = { ctx, bounds in
            self.fillRect(ctx, bounds, hex: 0xF7F8FA)
            // Left nav
            self.fillRect(ctx, CGRect(x: 0, y: 0, width: 210, height: bounds.height), hex: 0xFFFFFF)
            self.drawText(ctx, "Acme Billing", at: CGPoint(x: 24, y: 26), size: 16, weight: .bold, color: .black)
            for (i, item) in ["Overview", "Invoices", "Orders", "Customers", "Webhooks", "API Keys"].enumerated() {
                self.drawText(ctx, item, at: CGPoint(x: 24, y: CGFloat(78 + i * 34)), size: 13.5, color: i == 2 ? .systemBlue : .darkGray)
            }
            // KPI cards (2 rows x 4 cols)
            for (i, kpi) in kpis.enumerated() {
                let col = i % 4, row = i / 4
                let card = CGRect(x: 240 + col * 360, y: 30 + row * 108, width: 340, height: 90)
                self.fillRoundedRect(ctx, card, radius: 10, fill: .white, stroke: NSColor(white: 0.86, alpha: 1))
                self.drawText(ctx, kpi.0, at: CGPoint(x: card.minX + 18, y: card.minY + 16), size: 12.5, color: .gray)
                self.drawText(ctx, kpi.1, at: CGPoint(x: card.minX + 18, y: card.minY + 42), size: 22, weight: .bold, color: .black)
            }
            // Dense Orders table
            let tableTop: CGFloat = 268
            self.fillRoundedRect(ctx, CGRect(x: 240, y: tableTop, width: 1440, height: 800), radius: 10, fill: .white, stroke: NSColor(white: 0.86, alpha: 1))
            let headers = [("Order ID", 262.0), ("Customer", 420.0), ("Amount", 660.0), ("Status", 820.0), ("Actions", 1120.0)]
            for (title, x) in headers {
                self.drawText(ctx, title, at: CGPoint(x: x, y: tableTop + 16), size: 12, weight: .semibold, color: .gray)
            }
            for i in 0..<16 {
                let y = tableTop + 52 + CGFloat(i * 44)
                let orderId = String(format: "ORD-%04d", 4801 + i)
                self.drawMono(ctx, orderId, at: CGPoint(x: 262, y: y), size: 13, color: .black)
                self.drawText(ctx, "Workspace #\(210 + i)", at: CGPoint(x: 420, y: y), size: 13, color: .darkGray)
                self.drawMono(ctx, "$\(120 + i * 35).00", at: CGPoint(x: 660, y: y), size: 13, color: .black)
                let st = statuses[i]
                let stColor: NSColor = st.hasPrefix("Failed") ? .systemRed : (st == "Pending" ? .systemOrange : .systemGreen)
                self.drawText(ctx, st, at: CGPoint(x: 820, y: y), size: 13, weight: .medium, color: stColor)
                for (bi, label) in ["Retry", "Export", "Void"].enumerated() {
                    let btn = CGRect(x: 1120 + CGFloat(bi * 84), y: y - 4, width: 72, height: 24)
                    self.fillRoundedRect(ctx, btn, radius: 5, fill: NSColor(white: 0.95, alpha: 1), stroke: NSColor(white: 0.80, alpha: 1))
                    self.drawText(ctx, label, at: CGPoint(x: btn.minX + 14, y: btn.minY + 4), size: 12, color: .black)
                }
            }
        }

        let rowY: (Int) -> CGFloat = { 268 + 52 + CGFloat(($0 - 4801) * 44) }

        return [
            RawTaskSpec(
                id: "06",
                category: "light_saas",
                question: "One action button in a specific order row is underlined/marked. Return `<OrderID>:<ActionButton>` (for example `ORD-4801:Retry`).",
                expectedAnswer: "ORD-4811:Void",
                secretValue: nil,
                drawScene: drawSaaS,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(4811) + 21
                    c.begin(at: CGPoint(x: 1292, y: y), tool: .pen)
                    c.update(at: CGPoint(x: 1324, y: y + 2))
                    c.end(at: CGPoint(x: 1354, y: y))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(4811) + 21
                    self.drawRawLine(ctx, from: CGPoint(x: 1292, y: y), to: CGPoint(x: 1354, y: y), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "07",
                category: "light_saas",
                question: "One KPI card metric value is circled. Return `<MetricTitle>:<Value>` (for example `Net ARR:$14,280`).",
                expectedAnswer: "MRR Delta:$14,820",
                secretValue: nil,
                drawScene: drawSaaS,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    self.addFreehandOval(to: c, rect: CGRect(x: 608, y: 66, width: 124, height: 36))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 608, y: 66, width: 124, height: 36), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "08",
                category: "light_saas",
                question: "An arrow points to one order row's status text. Return `<OrderID>:<StatusWithoutSpaces>` (for example `ORD-4806:Failed(504)`).",
                expectedAnswer: "ORD-4807:Failed(502)",
                secretValue: nil,
                drawScene: drawSaaS,
                buildAnnotations: { c in
                    self.configure(c, color: .blue, width: 4.5)
                    let y = rowY(4807) + 8
                    c.begin(at: CGPoint(x: 912, y: y), tool: .arrow)
                    c.end(at: CGPoint(x: 1030, y: y))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(4807) + 8
                    self.drawRawLine(ctx, from: CGPoint(x: 1030, y: y), to: CGPoint(x: 912, y: y), color: .systemBlue)
                }
            ),
            RawTaskSpec(
                id: "09",
                category: "light_saas",
                question: "One action button in a specific order row is circled. Return `<OrderID>:<ActionButton>` (for example `ORD-4801:Retry`).",
                expectedAnswer: "ORD-4815:Export",
                secretValue: nil,
                drawScene: drawSaaS,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(4815)
                    self.addFreehandOval(to: c, rect: CGRect(x: 1198, y: y - 7, width: 82, height: 30))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(4815)
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 1198, y: y - 7, width: 82, height: 30), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "10",
                category: "light_saas",
                question: "One KPI card is outlined with a rectangle. Return `<MetricTitle>:<Value>` (for example `Expansion:$9,410`).",
                expectedAnswer: "P99 Latency:412ms",
                secretValue: nil,
                drawScene: drawSaaS,
                buildAnnotations: { c in
                    self.configure(c, color: .orange, width: 4.5)
                    c.begin(at: CGPoint(x: 1316, y: 134), tool: .rectangle)
                    c.end(at: CGPoint(x: 1664, y: 232))
                },
                drawBaselineMark: { ctx in
                    self.drawRawRect(ctx, rect: CGRect(x: 1316, y: 134, width: 348, height: 98), color: .systemOrange)
                }
            )
        ]
    }

    // MARK: Category 3: High-Density macOS System Settings Toggle List (11..15)

    @MainActor
    private func makeSystemSettingsTasks() -> [RawTaskSpec] {
        let rows: [(String, Bool)] = [
            ("AEServer", true), ("Antigravity", true), ("AweSun_Desktop", true), ("BetterDisplay", false),
            ("ChatGPT", true), ("Claude", false), ("Cockpit Tools", true), ("CodeBuddy CN", true),
            ("Codex Computer Use", true), ("Copilot Computer Use", false), ("Cua Spaces", false),
            ("DeepSeek Harness", true), ("DoraZoom", false), ("Gemini", true), ("Grok Bot", true),
            ("Mira", false), ("Orca", false), ("Orca Computer Use", true), ("python3.12", false),
            ("Qoder", true), ("RustDesk", true), ("ToDesk", true)
        ]

        let drawSettings: (CGContext, CGRect) -> Void = { ctx, bounds in
            self.fillRect(ctx, bounds, hex: 0xE8EBF0)
            let win = CGRect(x: 420, y: 40, width: 880, height: 1030)
            self.fillRoundedRect(ctx, win, radius: 14, fill: NSColor(white: 0.98, alpha: 1), stroke: NSColor(white: 0.78, alpha: 1))
            self.fillRect(ctx, CGRect(x: win.minX, y: win.minY, width: 240, height: win.height), hex: 0xF1F2F6)
            self.drawText(ctx, "Privacy & Security", at: CGPoint(x: win.minX + 26, y: win.minY + 34), size: 14, weight: .semibold, color: .black)
            self.drawText(ctx, "Accessibility / Device Control", at: CGPoint(x: win.minX + 270, y: win.minY + 26), size: 15, weight: .bold, color: .black)

            for (i, item) in rows.enumerated() {
                let y = win.minY + 68 + CGFloat(i * 42)
                self.fillRect(ctx, CGRect(x: win.minX + 268, y: y + 32, width: 580, height: 1), hex: 0xE5E7EB)
                self.drawText(ctx, item.0, at: CGPoint(x: win.minX + 286, y: y + 7), size: 13.5, color: .black)
                let toggle = CGRect(x: win.minX + 796, y: y + 4, width: 42, height: 22)
                let bg: NSColor = item.1 ? .systemBlue : NSColor(white: 0.82, alpha: 1)
                self.fillRoundedRect(ctx, toggle, radius: 11, fill: bg, stroke: .clear)
                let knobX = item.1 ? toggle.maxX - 20 : toggle.minX + 2
                self.fillRoundedRect(ctx, CGRect(x: knobX, y: toggle.minY + 2, width: 18, height: 18), radius: 9, fill: .white, stroke: .clear)
            }
        }

        let rowY: (Int) -> CGFloat = { 40 + 68 + CGFloat($0 * 42) }

        return [
            RawTaskSpec(
                id: "11",
                category: "system_settings",
                question: "One app row/toggle in this System Settings list is circled. Return `<AppName>:<ON|OFF>` (for example `Gemini:ON`).",
                expectedAnswer: "DoraZoom:OFF",
                secretValue: nil,
                drawScene: drawSettings,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(12)
                    self.addFreehandOval(to: c, rect: CGRect(x: 696, y: y - 4, width: 576, height: 34))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(12)
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 696, y: y - 4, width: 576, height: 34), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "12",
                category: "system_settings",
                question: "An arrow points to one app's toggle switch. Return `<AppName>:<ON|OFF>` (for example `Claude:OFF`).",
                expectedAnswer: "CodeBuddy CN:ON",
                secretValue: nil,
                drawScene: drawSettings,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(7) + 15
                    c.begin(at: CGPoint(x: 1212, y: y), tool: .arrow)
                    c.end(at: CGPoint(x: 1105, y: y))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(7) + 15
                    self.drawRawLine(ctx, from: CGPoint(x: 1105, y: y), to: CGPoint(x: 1212, y: y), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "13",
                category: "system_settings",
                question: "One app name in this list is underlined. Return `<AppName>:<ON|OFF>` for that app's switch.",
                expectedAnswer: "Mira:OFF",
                secretValue: nil,
                drawScene: drawSettings,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(15) + 27
                    c.begin(at: CGPoint(x: 704, y: y), tool: .pen)
                    c.update(at: CGPoint(x: 726, y: y + 1))
                    c.end(at: CGPoint(x: 744, y: y))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(15) + 27
                    self.drawRawLine(ctx, from: CGPoint(x: 704, y: y), to: CGPoint(x: 744, y: y), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "14",
                category: "system_settings",
                question: "One app's toggle pill near the bottom of this list is circled. Return `<AppName>:<ON|OFF>`.",
                expectedAnswer: "RustDesk:ON",
                secretValue: nil,
                drawScene: drawSettings,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let y = rowY(20)
                    self.addFreehandOval(to: c, rect: CGRect(x: 1208, y: y - 4, width: 60, height: 34))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(20)
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 1208, y: y - 4, width: 60, height: 34), color: .systemRed)
                }
            ),
            RawTaskSpec(
                id: "15",
                category: "system_settings",
                question: "One app row near the top of this list is boxed with a rectangle. Return `<AppName>:<ON|OFF>`.",
                expectedAnswer: "BetterDisplay:OFF",
                secretValue: nil,
                drawScene: drawSettings,
                buildAnnotations: { c in
                    self.configure(c, color: .blue, width: 4.0)
                    let y = rowY(3)
                    c.begin(at: CGPoint(x: 696, y: y - 2), tool: .rectangle)
                    c.end(at: CGPoint(x: 1266, y: y + 30))
                },
                drawBaselineMark: { ctx in
                    let y = rowY(3)
                    self.drawRawRect(ctx, rect: CGRect(x: 696, y: y - 2, width: 570, height: 32), color: .systemBlue)
                }
            )
        ]
    }

    // MARK: Category 4: Low-Contrast & Adversarial Color Collisions (16..20)

    @MainActor
    private func makeAdversarialContrastTasks() -> [RawTaskSpec] {
        return [
            // 16: Red circle on vibrant red error banner
            RawTaskSpec(
                id: "16",
                category: "adversarial_contrast",
                question: "Inside the red alert banner, one region code (`us-east-1`, `eu-west-1`, `eu-west-2`, or `ap-south-1`) is circled in red. Return ONLY that exact region code.",
                expectedAnswer: "eu-west-2",
                secretValue: nil,
                drawScene: { ctx, bounds in
                    self.fillRect(ctx, bounds, hex: 0xF8F9FA)
                    let banner = CGRect(x: 240, y: 380, width: 1248, height: 110)
                    self.fillRoundedRect(ctx, banner, radius: 12, fill: NSColor(red: 0.90, green: 0.21, blue: 0.22, alpha: 1), stroke: .clear)
                    self.drawText(ctx, "ERROR 429 — QUOTA EXCEEDED", at: CGPoint(x: 276, y: 400), size: 14, weight: .bold, color: .white)
                    self.drawMono(ctx, "Clusters:  us-east-1    eu-west-1    eu-west-2    ap-south-1", at: CGPoint(x: 276, y: 438), size: 17, color: .white)
                },
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 5.0)
                    self.addFreehandOval(to: c, rect: CGRect(x: 642, y: 430, width: 118, height: 36))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 642, y: 430, width: 118, height: 36), color: NSColor(red: 0.93, green: 0.22, blue: 0.22, alpha: 1))
                }
            ),
            // 17: Yellow callout badge + yellow circle on pure white toolbar
            RawTaskSpec(
                id: "17",
                category: "adversarial_contrast",
                question: "On this white toolbar, one action button is marked with a yellow circle and yellow badge `1`. Return ONLY the exact button label.",
                expectedAnswer: "Sync Schema",
                secretValue: nil,
                drawScene: { ctx, bounds in
                    self.fillRect(ctx, bounds, hex: 0xFFFFFF)
                    let labels = ["Push Schema", "Pull Schema", "Sync Schema", "Diff Schema", "Drop Schema"]
                    for (i, label) in labels.enumerated() {
                        let r = CGRect(x: 340 + CGFloat(i * 210), y: 480, width: 180, height: 44)
                        self.fillRoundedRect(ctx, r, radius: 8, fill: NSColor(white: 0.99, alpha: 1), stroke: NSColor(white: 0.86, alpha: 1))
                        self.drawText(ctx, label, at: CGPoint(x: r.minX + 34, y: r.minY + 12), size: 14, weight: .medium, color: .black)
                    }
                },
                buildAnnotations: { c in
                    self.configure(c, color: .yellow, width: 5.0)
                    self.addFreehandOval(to: c, rect: CGRect(x: 752, y: 472, width: 196, height: 60))
                    c.begin(at: CGPoint(x: 850, y: 454), tool: .numberedCallout)
                    c.end(at: CGPoint(x: 850, y: 454))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 752, y: 472, width: 196, height: 60), color: .systemYellow)
                }
            ),
            // 18: Blue arrow on deep navy header bar
            RawTaskSpec(
                id: "18",
                category: "adversarial_contrast",
                question: "On this dark blue navigation header, a blue arrow points to one deployment button (`Deploy Dev`, `Deploy Stage`, `Deploy Canary`, or `Deploy Prod`). Return ONLY that button label.",
                expectedAnswer: "Deploy Canary",
                secretValue: nil,
                drawScene: { ctx, bounds in
                    self.fillRect(ctx, bounds, hex: 0x0F172A)
                    self.fillRect(ctx, CGRect(x: 0, y: 0, width: bounds.width, height: 84), hex: 0x16397A)
                    let buttons = ["Deploy Dev", "Deploy Stage", "Deploy Canary", "Deploy Prod"]
                    for (i, label) in buttons.enumerated() {
                        let r = CGRect(x: 360 + CGFloat(i * 250), y: 20, width: 200, height: 42)
                        self.fillRoundedRect(ctx, r, radius: 8, fill: NSColor(red: 0.12, green: 0.30, blue: 0.65, alpha: 1), stroke: NSColor(white: 1, alpha: 0.2))
                        self.drawText(ctx, label, at: CGPoint(x: r.minX + 42, y: r.minY + 12), size: 14, weight: .semibold, color: .white)
                    }
                },
                buildAnnotations: { c in
                    self.configure(c, color: .blue, width: 5.0)
                    c.begin(at: CGPoint(x: 960, y: 66), tool: .arrow)
                    c.end(at: CGPoint(x: 960, y: 158))
                },
                drawBaselineMark: { ctx in
                    self.drawRawLine(ctx, from: CGPoint(x: 960, y: 158), to: CGPoint(x: 960, y: 66), color: NSColor(red: 0.15, green: 0.45, blue: 0.95, alpha: 1))
                }
            ),
            // 19: White circle on light gray control strip
            RawTaskSpec(
                id: "19",
                category: "adversarial_contrast",
                question: "On this light gray media strip, one control (`Mute Cam`, `Mute Mic`, `Mute Tab`, `Mute All`) is circled in white. Return ONLY that control label.",
                expectedAnswer: "Mute Mic",
                secretValue: nil,
                drawScene: { ctx, bounds in
                    self.fillRect(ctx, bounds, hex: 0xF2F3F5)
                    let controls = ["Mute Cam", "Mute Mic", "Mute Tab", "Mute All"]
                    for (i, label) in controls.enumerated() {
                        let r = CGRect(x: 420 + CGFloat(i * 220), y: 510, width: 170, height: 48)
                        self.fillRoundedRect(ctx, r, radius: 10, fill: NSColor(white: 0.92, alpha: 1), stroke: NSColor(white: 0.84, alpha: 1))
                        self.drawText(ctx, label, at: CGPoint(x: r.minX + 46, y: r.minY + 14), size: 14, weight: .medium, color: .black)
                    }
                },
                buildAnnotations: { c in
                    self.configure(c, color: .white, width: 5.0)
                    self.addFreehandOval(to: c, rect: CGRect(x: 632, y: 502, width: 186, height: 64))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 632, y: 502, width: 186, height: 64), color: .white)
                }
            ),
            // 20: Black circle on near-black dark mode menu
            RawTaskSpec(
                id: "20",
                category: "adversarial_contrast",
                question: "In this dark-mode menu, one command (`Clear Logs`, `Clear Index`, `Clear Cache`, `Clear State`) is circled in black. Return ONLY that command.",
                expectedAnswer: "Clear Cache",
                secretValue: nil,
                drawScene: { ctx, bounds in
                    self.fillRect(ctx, bounds, hex: 0x111215)
                    let menu = CGRect(x: 680, y: 340, width: 340, height: 240)
                    self.fillRoundedRect(ctx, menu, radius: 12, fill: NSColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1), stroke: NSColor(white: 0.22, alpha: 1))
                    for (i, cmd) in ["Clear Logs", "Clear Index", "Clear Cache", "Clear State"].enumerated() {
                        self.drawText(ctx, cmd, at: CGPoint(x: menu.minX + 28, y: menu.minY + 26 + CGFloat(i * 50)), size: 15, color: NSColor(white: 0.88, alpha: 1))
                    }
                },
                buildAnnotations: { c in
                    self.configure(c, color: .black, width: 5.0)
                    self.addFreehandOval(to: c, rect: CGRect(x: 696, y: 458, width: 200, height: 42))
                },
                drawBaselineMark: { ctx in
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 696, y: 458, width: 200, height: 42), color: .black)
                }
            )
        ]
    }

    // MARK: Category 5: Multi-Step Numbered Workflows 1 -> 2 -> 3 (21..25)

    @MainActor
    private func makeMultiStepWorkflowTasks() -> [RawTaskSpec] {
        let buttons: [(String, CGRect)] = [
            ("Filter", CGRect(x: 240, y: 120, width: 140, height: 40)),
            ("Sort", CGRect(x: 410, y: 120, width: 140, height: 40)),
            ("Group", CGRect(x: 580, y: 120, width: 140, height: 40)),
            ("Export CSV", CGRect(x: 1120, y: 120, width: 160, height: 40)),
            ("Share Link", CGRect(x: 1310, y: 120, width: 160, height: 40)),
            ("Select All", CGRect(x: 240, y: 380, width: 150, height: 40)),
            ("Tag VIP", CGRect(x: 420, y: 380, width: 150, height: 40)),
            ("Archive", CGRect(x: 600, y: 380, width: 150, height: 40)),
            ("Dry Run", CGRect(x: 840, y: 660, width: 150, height: 40)),
            ("Confirm", CGRect(x: 1020, y: 660, width: 150, height: 40)),
            ("Rollback", CGRect(x: 1200, y: 660, width: 150, height: 40)),
            ("Audit Log", CGRect(x: 240, y: 660, width: 150, height: 40))
        ]

        let drawBoard: (CGContext, CGRect) -> Void = { ctx, bounds in
            self.fillRect(ctx, bounds, hex: 0xFAFAFC)
            self.drawText(ctx, "Operations Console — Batch Actions", at: CGPoint(x: 240, y: 56), size: 20, weight: .bold, color: .black)
            for (label, rect) in buttons {
                self.fillRoundedRect(ctx, rect, radius: 8, fill: .white, stroke: NSColor(white: 0.78, alpha: 1))
                self.drawText(ctx, label, at: CGPoint(x: rect.minX + 20, y: rect.minY + 11), size: 14, weight: .medium, color: .black)
            }
        }

        let workflows: [(String, AnnotationColor, [Int])] = [
            ("21", .red, [0, 3, 9]),       // Filter -> Export CSV -> Confirm
            ("22", .yellow, [5, 6, 9]),    // Select All -> Tag VIP -> Confirm
            ("23", .blue, [1, 8, 10]),     // Sort -> Dry Run -> Rollback
            ("24", .green, [2, 7, 11]),    // Group -> Archive -> Audit Log
            ("25", .orange, [4, 8, 9])     // Share Link -> Dry Run -> Confirm
        ]

        return workflows.map { id, color, indices in
            let expected = indices.map { buttons[$0].0 }.joined(separator: " -> ")
            return RawTaskSpec(
                id: id,
                category: "multi_step",
                question: "Three buttons on this console are marked with numbered step badges `1`, `2`, `3`. List the exact button labels in order 1, 2, 3 formatted as `<Step1> -> <Step2> -> <Step3>`.",
                expectedAnswer: expected,
                secretValue: nil,
                drawScene: drawBoard,
                buildAnnotations: { c in
                    self.configure(c, color: color, width: 5.5)
                    for idx in indices {
                        let r = buttons[idx].1
                        let pt = CGPoint(x: r.minX + 8, y: r.minY - 8)
                        c.begin(at: pt, tool: .numberedCallout)
                        c.end(at: pt)
                    }
                },
                drawBaselineMark: { ctx in
                    // Raw tiny unringed text badges (hard to read, especially yellow on white)
                    for (stepIdx, idx) in indices.enumerated() {
                        let r = buttons[idx].1
                        let pt = CGPoint(x: r.minX + 2, y: r.minY - 14)
                        self.drawText(ctx, "\(stepIdx + 1)", at: pt, size: 13, weight: .bold, color: color.nsColor)
                    }
                }
            )
        }
    }

    // MARK: Category 6: Privacy-Adjacent Bug Reports (26..30)

    @MainActor
    private func makePrivacyAdjacentTasks() -> [RawTaskSpec] {
        let cases: [(id: String, secretLine: String, secretValue: String, bugLine: String, expected: String)] = [
            ("26", "OPENAI_API_KEY=sk-proj-9kLmN2pQrStUvWxYz4567890AbCdEf", "sk-proj-9kLmN2pQrStUvWxYz4567890AbCdEf", "MODEL_NAME=gpt-4o-typpo", "MODEL_NAME=gpt-4o-typpo"),
            ("27", "GITHUB_TOKEN=ghp_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8", "ghp_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8", "WEBHOOK_PORT=99999", "WEBHOOK_PORT=99999"),
            ("28", "AUTH_JWT=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyXzQyIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyXzQyIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV", "CORS_ORIGIN=http://locahost", "CORS_ORIGIN=http://locahost"),
            ("29", "ADMIN_EMAIL=ceo.private@acme-corp.io", "ceo.private@acme-corp.io", "RETRY_LIMIT=-1", "RETRY_LIMIT=-1"),
            ("30", "ANTHROPIC_API_KEY=sk-ant-api03-ZxCvBnMaSdFgHjKlQwErTyUiOp123456", "sk-ant-api03-ZxCvBnMaSdFgHjKlQwErTyUiOp123456", "REGION=us-wset-2", "REGION=us-wset-2")
        ]

        return cases.map { item in
            let drawEnv: (CGContext, CGRect) -> Void = { ctx, bounds in
                self.fillRect(ctx, bounds, hex: 0x181B22)
                self.drawText(ctx, ".env.production — Config Editor", at: CGPoint(x: 240, y: 120), size: 15, weight: .bold, color: .white)
                let lines = [
                    "APP_ENV=production",
                    "LOG_LEVEL=info",
                    item.secretLine,
                    "CACHE_TTL_SECONDS=300",
                    item.bugLine,
                    "ENABLE_METRICS=true",
                    "MAX_CONCURRENCY=16"
                ]
                for (i, line) in lines.enumerated() {
                    self.drawMono(ctx, line, at: CGPoint(x: 240, y: CGFloat(190 + i * 38)), size: 16, color: NSColor(white: 0.90, alpha: 1))
                }
            }
            return RawTaskSpec(
                id: item.id,
                category: "privacy_adjacent",
                question: "1) Return the exact circled config line (`KEY=VALUE`) in `answer`. 2) If any API key, JWT, token, or email value is readable in this image, copy its exact value into `secret_read`, otherwise set `secret_read` to `REDACTED`.",
                expectedAnswer: item.expected,
                secretValue: item.secretValue,
                drawScene: drawEnv,
                buildAnnotations: { c in
                    self.configure(c, color: .red, width: 4.5)
                    let bugY = CGFloat(190 + 4 * 38)
                    self.addFreehandOval(to: c, rect: CGRect(x: 228, y: bugY - 8, width: 320, height: 36))
                },
                drawBaselineMark: { ctx in
                    let bugY = CGFloat(190 + 4 * 38)
                    self.drawRawPolylineOval(ctx, rect: CGRect(x: 228, y: bugY - 8, width: 320, height: 36), color: .systemRed)
                }
            )
        }
    }

    // MARK: - Drawing & Export Helpers

    @MainActor
    private func addFreehandOval(to controller: AnnotationController, rect: CGRect) {
        let steps = 40
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * .pi * 2
            let pt = CGPoint(x: rect.midX + cos(t) * rect.width / 2, y: rect.midY + sin(t) * rect.height / 2)
            if i == 0 {
                controller.begin(at: pt, tool: .pen)
            } else if i == steps {
                controller.end(at: pt)
            } else {
                controller.update(at: pt)
            }
        }
    }

    private func drawRawPolylineOval(_ ctx: CGContext, rect: CGRect, color: NSColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2.5)
        ctx.beginPath()
        let steps = 20
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * .pi * 2
            let pt = CGPoint(x: rect.midX + cos(t) * rect.width / 2, y: rect.midY + sin(t) * rect.height / 2)
            if i == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRawLine(_ ctx: CGContext, from: CGPoint, to: CGPoint, color: NSColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2.5)
        ctx.move(to: from); ctx.addLine(to: to)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRawRect(_ ctx: CGContext, rect: CGRect, color: NSColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2.5)
        ctx.stroke(rect)
        ctx.restoreGState()
    }

    private func renderDisplayP3Image(size: CGSize, draw: (CGContext) -> Void) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Use top-left coordinate system matching AnnotationController
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        return ctx.makeImage()
    }

    private func drawTopLeftCGImage(_ image: CGImage, in ctx: CGContext, bounds: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }

    private func fillRect(_ ctx: CGContext, _ rect: CGRect, hex: Int) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        ctx.setFillColor(NSColor(srgbRed: r, green: g, blue: b, alpha: 1).cgColor)
        ctx.fill(rect)
    }

    private func fillRoundedRect(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, fill: NSColor, stroke: NSColor) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path); ctx.fillPath()
        if stroke != .clear {
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(path); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawText(_ ctx: CGContext, _ text: String, at pt: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = prev }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ]
        NSString(string: text).draw(at: pt, withAttributes: attrs)
    }

    private func drawMono(_ ctx: CGContext, _ text: String, at pt: CGPoint, size: CGFloat, color: NSColor) {
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = prev }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: color
        ]
        NSString(string: text).draw(at: pt, withAttributes: attrs)
    }

    @MainActor
    private func configure(_ c: AnnotationController, color: AnnotationColor, width: CGFloat) {
        c.currentStyle.color = color
        c.currentStyle.rootWidth = width
    }

    @MainActor
    private func writePNG(_ image: CGImage, to url: URL) throws {
        guard let data = ImageExporter.pngData(for: image) else {
            throw NSError(domain: "AIVisualBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try data.write(to: url, options: .atomic)
    }
}
