import AppKit
import CoreGraphics
import XCTest
@testable import ZoomItMacCore

final class AIQuickCircleAndSecretRedactionTests: XCTestCase {
    // MARK: - SecretRedactionScanner Pattern Detection (15+ Patterns)

    func testDetectSecretsMatchesAllSupportedSecretPatterns() {
        let samples: [(label: String, text: String, expectedCategory: SecretRedactionCategory)] = [
            ("OpenAI sk- key", "OPENAI_API_KEY=" + "sk" + "-proj-AbCdEfGhIjKlMnOpQrStUvWxYz012345", .apiKey),
            ("Legacy sk- key", "key is " + "sk" + "-1234567890abcdefABCDEF1234567890", .apiKey),
            ("Anthropic key", "ANTHROPIC_API_KEY=" + "sk-ant" + "-api03-AbCdEfGhIjKlMnOpQrStUvWx", .apiKey),
            ("GitHub classic PAT", "ghp" + "_1234567890abcdefABCDEF1234567890ab", .apiKey),
            ("GitHub fine-grained PAT", "github_" + "pat_11ABCDEFG0123456789_abcdefghijklmnop", .apiKey),
            ("AWS Access Key ID", "aws_access_key_id = " + "AKIA" + "IOSFODNN7EXAMPLE", .apiKey),
            ("Google API Key", "AIza" + "SyDaGmWKa4JsXZ-HjGw7ISLn_3namBGewQe", .apiKey),
            ("Slack bot token", "SLACK_TOKEN=" + "xox" + "b-123456789012-1234567890123-abcdefGHIJKL", .apiKey),
            ("Slack user token", "xox" + "p-1234567890-1234567890-1234567890-abcdef123456", .apiKey),
            ("JWT", "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U", .jwt),
            ("Bearer header", "Authorization: Bearer tok_live_9876543210abcdef", .credentialAssignment),
            ("api_key assignment", "api_key=prod_9988776655443322", .credentialAssignment),
            ("token assignment", "token: \"tkn_77665544332211\"", .credentialAssignment),
            ("secret assignment", "client_secret=my-s3cr3t-value-99", .credentialAssignment),
            ("password assignment", "password=P@ssw0rd!2026", .credentialAssignment),
            ("PEM RSA header", "-----BEGIN " + "RSA PRIVATE KEY-----", .privateKey),
            ("PEM generic header", "-----BEGIN " + "PRIVATE KEY-----", .privateKey),
            ("Email address", "Contact alice.dev+ops@example.com for access", .email),
            ("US phone number", "Call +1 (415) 555-0199 right now", .phoneNumber),
            ("CN mobile number", "Phone: +86 138-0013-8000", .phoneNumber),
        ]

        for (index, sample) in samples.enumerated() {
            let box = RecognizedTextBox(
                text: sample.text,
                boundingBox: CGRect(x: 40, y: CGFloat(40 + index * 30), width: 600, height: 22)
            )
            let matches = SecretRedactionScanner.detectSecrets(in: [box])
            XCTAssertFalse(matches.isEmpty, "Expected secret match for \(sample.label): \(sample.text)")
            XCTAssertTrue(
                matches.contains(where: { $0.category == sample.expectedCategory }),
                "Expected category \(sample.expectedCategory) for \(sample.label), got \(matches.map(\.category))"
            )
        }
    }

    func testDetectSecretsAvoidsFalsePositivesOnNormalCodeAndUIText() {
        let benignLines = [
            "let token = nil",
            "var password: String",
            "let secret = self.loadSecret()",
            "api_key: null",
            "password = true",
            "token = false",
            "@MainActor final class ZoomCanvasView",
            "icon@2x.png and hero@3x.jpg",
            "Date: 2026-12-14 14:30:23 UTC",
            "Local IP: 192.168.1.100 port 8080",
            "macOS 14.0.1 (Build 23A344)",
            "Resolution: 1920x1080 @ 60Hz",
            "Press Esc to exit · Cmd+Z to undo",
            "sk-short",
        ]

        let observations = benignLines.enumerated().map { idx, text in
            RecognizedTextBox(text: text, boundingBox: CGRect(x: 20, y: CGFloat(idx * 28), width: 500, height: 20))
        }
        let matches = SecretRedactionScanner.detectSecrets(in: observations)
        XCTAssertTrue(matches.isEmpty, "Unexpected false positives: \(matches)")
    }

    func testSubLineBoundingBoxNarrowsToSecretRegionWithSafePadding() {
        let prefix = "User email is "
        let secret = "alice@example.com"
        let suffix = " in production logs"
        let fullLine = prefix + secret + suffix
        let lineBox = CGRect(x: 100, y: 200, width: 500, height: 20)

        let matches = SecretRedactionScanner.detectSecrets(in: [
            RecognizedTextBox(text: fullLine, boundingBox: lineBox)
        ])
        XCTAssertEqual(matches.count, 1)
        let rect = matches[0].rect

        // Sub-line rect should be narrower than the full line and positioned inside the middle band.
        XCTAssertGreaterThan(rect.minX, lineBox.minX + 50)
        XCTAssertLessThan(rect.maxX, lineBox.maxX - 50)
        // Safety padding should expand slightly beyond raw line height.
        XCTAssertLessThan(rect.minY, lineBox.minY)
        XCTAssertGreaterThan(rect.maxY, lineBox.maxY)
    }

    func testVisionBottomLeftNormalizedToTopLeftContentCoordinateConversion() {
        let contentSize = CGSize(width: 1440, height: 900)
        // Vision bottom-left box near top-left of screen: x=0.1..0.4, y=0.8..0.9
        let visionBox = CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.1)
        let converted = SecretRedactionScanner.contentRect(fromVisionNormalizedBox: visionBox, contentSize: contentSize)

        XCTAssertEqual(converted.minX, 144, accuracy: 0.01)
        XCTAssertEqual(converted.minY, 90, accuracy: 0.01)
        XCTAssertEqual(converted.width, 432, accuracy: 0.01)
        XCTAssertEqual(converted.height, 90, accuracy: 0.01)

        // Vision box at very bottom of screen: y=0.0..0.1 -> top-left y = 810..900
        let bottomBox = CGRect(x: 0.25, y: 0.0, width: 0.5, height: 0.1)
        let convertedBottom = SecretRedactionScanner.contentRect(fromVisionNormalizedBox: bottomBox, contentSize: contentSize)
        XCTAssertEqual(convertedBottom.minX, 360, accuracy: 0.01)
        XCTAssertEqual(convertedBottom.minY, 810, accuracy: 0.01)
        XCTAssertEqual(convertedBottom.height, 90, accuracy: 0.01)
    }

    // MARK: - Batch Single-Step Undoable Redaction & Reset Isolation

    @MainActor
    func testApplyBatchRedactionsUndoesInSingleStepPreservingUserDrawings() {
        let controller = AnnotationController()

        // User draws two annotations first.
        controller.begin(at: CGPoint(x: 10, y: 10), tool: .pen)
        controller.end(at: CGPoint(x: 80, y: 40))
        controller.begin(at: CGPoint(x: 100, y: 100), tool: .arrow)
        controller.end(at: CGPoint(x: 220, y: 180))
        let preScan = controller.annotationSnapshot
        XCTAssertEqual(preScan.count, 2)

        // Auto-redaction inserts 4 secret boxes (plus 1 invalid empty rect that should be skipped).
        let applied = controller.applyBatchRedactions([
            CGRect(x: 20, y: 200, width: 120, height: 22),
            CGRect(x: 20, y: 240, width: 140, height: 22),
            CGRect(x: 20, y: 280, width: 160, height: 22),
            CGRect(x: 20, y: 320, width: 100, height: 22),
            CGRect(x: 0, y: 0, width: 0, height: 10),
        ])
        XCTAssertEqual(applied, 4)
        XCTAssertEqual(controller.annotationSnapshot.count, 6)
        XCTAssertTrue(controller.annotationSnapshot.suffix(4).allSatisfy { $0.tool == .redact && $0.style.alpha == 1 })

        // Single undo removes ALL 4 auto-redacted boxes and restores exact pre-scan annotations.
        controller.undo()
        XCTAssertEqual(controller.annotationSnapshot, preScan)

        // Next undo removes the user's arrow, leaving the pen stroke intact.
        controller.undo()
        XCTAssertEqual(controller.annotationSnapshot.count, 1)
        XCTAssertEqual(controller.annotationSnapshot[0].tool, .pen)
    }

    @MainActor
    func testSubsequentEditAfterBatchRedactionCommitsCleanlyAndResetIsolatesState() {
        let controller = AnnotationController()
        let count = controller.applyBatchRedactions([
            CGRect(x: 50, y: 50, width: 100, height: 20),
            CGRect(x: 50, y: 90, width: 120, height: 20),
        ])
        XCTAssertEqual(count, 2)

        // Subsequent user edit after batch redaction.
        controller.begin(at: CGPoint(x: 300, y: 300), tool: .rectangle)
        controller.end(at: CGPoint(x: 400, y: 380))
        XCTAssertEqual(controller.annotationSnapshot.count, 3)

        // First undo removes only the subsequent rectangle.
        controller.undo()
        XCTAssertEqual(controller.annotationSnapshot.count, 2)
        XCTAssertTrue(controller.annotationSnapshot.allSatisfy { $0.tool == .redact })

        // Second undo removes the entire 2-box batch in one step.
        controller.undo()
        XCTAssertTrue(controller.annotationSnapshot.isEmpty)

        // Verify reset() wipes all batch undo state cleanly.
        _ = controller.applyBatchRedactions([
            CGRect(x: 10, y: 10, width: 80, height: 20),
            CGRect(x: 10, y: 40, width: 80, height: 20),
        ])
        controller.reset()
        XCTAssertTrue(controller.annotationSnapshot.isEmpty)
        XCTAssertFalse(controller.canUndo)
        controller.undo()
        XCTAssertTrue(controller.annotationSnapshot.isEmpty)
    }

    // MARK: - Smart Context Crop & Display P3 Preservation

    @MainActor
    func testSmartContextCropHandlesEmptyMinimumSizeClampingAndLargeCoverage() {
        let viewport = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // 1. Empty annotations -> full viewport.
        XCTAssertEqual(AnnotationContextCropPlanner.cropRect(for: [], in: viewport), viewport)

        // 2. Tiny annotation in center -> padded + enforces minimumSize (320 x 220).
        let tinyPen = Annotation(
            tool: .pen,
            points: [CGPoint(x: 700, y: 440), CGPoint(x: 720, y: 450)],
            style: .default
        )
        let tinyCrop = AnnotationContextCropPlanner.cropRect(for: [tinyPen], in: viewport)
        XCTAssertGreaterThanOrEqual(tinyCrop.width, 320)
        XCTAssertGreaterThanOrEqual(tinyCrop.height, 220)
        XCTAssertTrue(viewport.contains(tinyCrop))
        XCTAssertLessThan(tinyCrop.width, viewport.width)

        // 3. Corner callout -> clamped cleanly inside viewport bounds.
        let cornerCallout = Annotation(
            tool: .numberedCallout,
            points: [CGPoint(x: 15, y: 15)],
            style: AnnotationStyle(color: .red, rootWidth: 8, alpha: 1),
            calloutNumber: 1
        )
        let cornerCrop = AnnotationContextCropPlanner.cropRect(for: [cornerCallout], in: viewport)
        XCTAssertEqual(cornerCrop.minX, 0, accuracy: 0.01)
        XCTAssertEqual(cornerCrop.minY, 0, accuracy: 0.01)
        XCTAssertTrue(viewport.contains(cornerCrop))

        // 4. Annotations covering >= 75% of viewport -> returns full viewport.
        let largeRect = Annotation(
            tool: .rectangle,
            points: [CGPoint(x: 80, y: 60), CGPoint(x: 1360, y: 840)],
            style: .default
        )
        XCTAssertEqual(AnnotationContextCropPlanner.cropRect(for: [largeRect], in: viewport), viewport)
    }

    @MainActor
    func testSmartContextCropAccountsForArrowheadCalloutAndTextMetrics() {
        let arrow = Annotation(
            tool: .arrow,
            points: [CGPoint(x: 200, y: 200), CGPoint(x: 360, y: 200)],
            style: AnnotationStyle(color: .red, rootWidth: 10, alpha: 1)
        )
        let arrowBounds = AnnotationContextCropPlanner.boundingRect(for: arrow)
        XCTAssertNotNil(arrowBounds)
        // Arrowhead half-width is rootWidth * 2 = 20, so total height >= 40.
        XCTAssertGreaterThanOrEqual(arrowBounds!.height, 40)

        let callout = Annotation(
            tool: .numberedCallout,
            points: [CGPoint(x: 500, y: 500)],
            style: AnnotationStyle(color: .blue, rootWidth: 10, alpha: 1),
            calloutNumber: 2
        )
        let calloutBounds = AnnotationContextCropPlanner.boundingRect(for: callout)
        XCTAssertNotNil(calloutBounds)
        // Radius is max(12, 10 * 2.4) = 24 -> diameter 48.
        XCTAssertEqual(calloutBounds!.width, 48, accuracy: 0.01)
        XCTAssertEqual(calloutBounds!.height, 48, accuracy: 0.01)

        let textAnn = Annotation(
            tool: .text,
            points: [CGPoint(x: 400, y: 300)],
            style: .default,
            text: "Check API latency",
            fontSize: 28,
            fontName: "",
            rightAligned: false
        )
        let textBounds = AnnotationContextCropPlanner.boundingRect(for: textAnn)
        XCTAssertNotNil(textBounds)
        XCTAssertGreaterThan(textBounds!.width, 100)
        XCTAssertGreaterThan(textBounds!.height, 24)
    }

    @MainActor
    func testSmartContextCropPreservesDisplayP3ColorSpace() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        guard let ctx = CGContext(
            data: nil,
            width: 800,
            height: 600,
            bitsPerComponent: 8,
            bytesPerRow: 800 * 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate Display P3 CGContext")
            return
        }
        ctx.setFillColor(CGColor(colorSpace: p3, components: [0.2, 0.4, 0.8, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let sourceImage = try XCTUnwrap(ctx.makeImage())
        XCTAssertEqual(sourceImage.colorSpace?.name, CGColorSpace.displayP3)

        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let cropRect = CGRect(x: 100, y: 100, width: 320, height: 220)
        let cropped = try XCTUnwrap(AnnotationContextCropPlanner.cropImage(sourceImage, cropRect: cropRect, viewportBounds: viewport))

        XCTAssertEqual(cropped.width, 320)
        XCTAssertEqual(cropped.height, 220)
        XCTAssertEqual(cropped.colorSpace?.name, CGColorSpace.displayP3)
    }

    // MARK: - Shortcut Routing & Non-Modal Feedback Localization

    func testAutoRedactShortcutRoutesToCommandAndLocalizesAcrossAll10Locales() {
        let shortcut = DrawingShortcut(key: "d")
        XCTAssertEqual(DrawingShortcutPolicy.zoomItDefault.action(for: shortcut), .autoRedactSecrets)
        XCTAssertEqual(DrawingShortcutCommandPolicy.command(for: shortcut), .autoRedactSecrets)

        let planOne = FeedbackPresentationAdapter.plan(
            for: .completed(.secretsRedacted(count: 1)),
            environment: .default
        )
        XCTAssertEqual(planOne.kind, .completion)
        XCTAssertEqual(planOne.capturePolicy, .excluded)
        XCTAssertTrue(planOne.text.contains("1"))

        let planMany = FeedbackPresentationAdapter.plan(
            for: .completed(.secretsRedacted(count: 3)),
            environment: .default
        )
        XCTAssertEqual(planMany.kind, .completion)
        XCTAssertTrue(planMany.text.contains("3"))

        let newKeys = [
            "feedback.completed.secrets_redacted",
            "feedback.completed.secrets_redacted.one",
            "feedback.warning.no_secrets_found",
        ]
        for locale in AppLocalization.supportedLocaleIdentifiers {
            for key in newKeys {
                let localized = AppLocalization.string(key, defaultValue: "__MISSING__", localeIdentifier: locale)
                XCTAssertNotEqual(localized, "__MISSING__", "Missing \(key) for locale \(locale)")
            }
        }
    }

    func testOverlappingSecretSpansMergeFailClosedWithoutDroppingTrailingSecret() {
        // Password assignment overlaps an email address inside the credential value;
        // fail-closed span merging must cover the full union rather than dropping the tail.
        let line = "password=user.13800138000@example.com"
        let obs = RecognizedTextBox(text: line, boundingBox: CGRect(x: 0, y: 0, width: 400, height: 20))
        let matches = SecretRedactionScanner.detectSecrets(in: [obs])
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].matchedText, "user.13800138000@example.com")
    }

    func testSharedGPUContextPreferredColorSpaceRejectsExtendedRangeHDRAndKeeps8BitDisplayP3() throws {
        let extendedP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedDisplayP3))
        let resolved = SharedGPUContext.preferredColorSpace(for: extendedP3)
        XCTAssertFalse(CGColorSpaceUsesExtendedRange(resolved), "8-bit CGContext cannot use extended-range HDR color spaces")
        XCTAssertEqual(resolved.name, CGColorSpace.displayP3)
        let ctx = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: resolved,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        XCTAssertNotNil(ctx, "Resolved preferredColorSpace must always construct a valid 8-bit CGContext")
    }
}
