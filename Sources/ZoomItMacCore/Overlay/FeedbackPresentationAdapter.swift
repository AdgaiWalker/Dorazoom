import Foundation

struct FeedbackPresentationEnvironment: Equatable, Sendable {
    var reduceMotion: Bool
    var reduceTransparency: Bool
    var increaseContrast: Bool
    static let `default` = FeedbackPresentationEnvironment(reduceMotion: false, reduceTransparency: false, increaseContrast: false)
}

enum FeedbackCompletion: Equatable, Sendable { case screenshotCopied, ocrCopied(characterCount: Int), secretsRedacted(count: Int), shareLinkCopied, recordingSaved }
enum FeedbackPresentationEvent: Equatable, Sendable {
    case modeEntered(InteractionState), zoomChanged(factor: CGFloat)
    case toolChanged(tool: AnnotationTool, color: AnnotationColor, width: CGFloat, canvas: CanvasBackground)
    case completed(FeedbackCompletion), warning(String), error(String)
}
enum TransientFeedbackKind: Equatable, Sendable { case mode, zoom, tool, completion, warning, error }
enum FeedbackCapturePolicy: Equatable, Sendable { case excluded }
enum FeedbackMaterial: Equatable, Sendable { case translucent, opaque }
enum FeedbackMotion: Equatable, Sendable { case shortFade, immediate }

struct TransientFeedbackPlan: Equatable, Sendable {
    var text: String; var kind: TransientFeedbackKind; var duration: TimeInterval
    var capturePolicy: FeedbackCapturePolicy; var palette: PaletteFeedback
    var material: FeedbackMaterial; var motion: FeedbackMotion
    var drawsHighContrastBorder: Bool; var usesMonospacedDigits: Bool
}

@MainActor protocol FeedbackDismissalToken: AnyObject { func cancel() }
@MainActor protocol FeedbackDismissalScheduling: AnyObject {
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> FeedbackDismissalToken
}
@MainActor protocol TransientFeedbackPresenting: AnyObject { func present(_ plan: TransientFeedbackPlan); func dismiss() }

@MainActor
final class FeedbackPresentationAdapter {
    private let feedback: InteractionFeedback
    private let scheduler: FeedbackDismissalScheduling
    private let presenter: TransientFeedbackPresenting
    private let environmentProvider: () -> FeedbackPresentationEnvironment
    private var hudLease: FeedbackLease?
    private var dismissal: FeedbackDismissalToken?

    init(feedback: InteractionFeedback, scheduler: FeedbackDismissalScheduling, presenter: TransientFeedbackPresenting,
         environmentProvider: @escaping () -> FeedbackPresentationEnvironment) {
        self.feedback = feedback; self.scheduler = scheduler; self.presenter = presenter; self.environmentProvider = environmentProvider
    }

    @discardableResult
    func present(_ event: FeedbackPresentationEvent) -> TransientFeedbackPlan {
        let plan = Self.plan(for: event, environment: environmentProvider())
        dismissal?.cancel(); hudLease?.end()
        let lease = feedback.begin(channel: .hud, content: .hud(plan.text))
        hudLease = lease; presenter.present(plan)
        dismissal = scheduler.schedule(after: plan.duration) { [weak self, weak lease] in
            lease?.end(); guard self?.hudLease === lease else { return }
            self?.hudLease = nil; self?.dismissal = nil; self?.presenter.dismiss()
        }
        return plan
    }

    func dismiss() { dismissal?.cancel(); dismissal = nil; hudLease?.end(); hudLease = nil; presenter.dismiss() }

    nonisolated static func plan(for event: FeedbackPresentationEvent, environment: FeedbackPresentationEnvironment) -> TransientFeedbackPlan {
        let c = content(for: event)
        return TransientFeedbackPlan(
            text: c.text, kind: c.kind, duration: c.duration, capturePolicy: .excluded, palette: .hidden,
            material: environment.reduceTransparency ? .opaque : .translucent,
            motion: environment.reduceMotion ? .immediate : .shortFade,
            drawsHighContrastBorder: environment.increaseContrast, usesMonospacedDigits: c.usesMonospacedDigits
        )
    }

    nonisolated private static func content(for event: FeedbackPresentationEvent) -> (text: String, kind: TransientFeedbackKind, duration: TimeInterval, usesMonospacedDigits: Bool) {
        switch event {
        case .modeEntered(let state): return (modeText(state), .mode, 0.9, false)
        case .zoomChanged(let factor): return ("\(Int((factor * 100).rounded()))%", .zoom, 0.9, true)
        case .toolChanged(let tool, let color, let width, let canvas):
            let prefix = canvas == .whiteboard ? text("feedback.canvas.whiteboard_prefix", "Whiteboard · ")
                : (canvas == .blackboard ? text("feedback.canvas.blackboard_prefix", "Blackboard · ") : "")
            return (AppLocalization.format("feedback.tool.summary", defaultValue: "%1$@%2$@ · %3$@ · %4$lld pt · Esc to exit",
                                           prefix, toolText(tool), color.displayName, Int64(width.rounded())), .tool, 1.0, true)
        case .completed(.screenshotCopied): return (text("feedback.completed.screenshot_copied", "Copied · Paste with ⌘V or ⌃V"), .completion, 1.2, false)
        case .completed(.ocrCopied(let n)):
            return (AppLocalization.format(n == 1 ? "feedback.completed.ocr_copied.one" : "feedback.completed.ocr_copied",
                                           defaultValue: n == 1 ? "Copied %lld character" : "Copied %lld characters", Int64(n)), .completion, 1.2, true)
        case .completed(.secretsRedacted(let n)):
            return (AppLocalization.format(n == 1 ? "feedback.completed.secrets_redacted.one" : "feedback.completed.secrets_redacted",
                                           defaultValue: n == 1 ? "Redacted %lld secret · ⌘Z to undo" : "Redacted %lld secrets · ⌘Z to undo", Int64(n)), .completion, 1.6, true)
        case .completed(.shareLinkCopied):
            return (text("feedback.completed.share_link_copied", "Share link copied · Expires in 7 days"), .completion, 1.8, false)
        case .completed(.recordingSaved): return (text("feedback.completed.recording_saved", "Recording saved"), .completion, 1.2, false)
        case .warning(let msg): return (msg, .warning, 1.6, false)
        case .error(let msg): return (msg, .error, 2.4, false)
        }
    }

    nonisolated private static func modeText(_ state: InteractionState) -> String {
        switch state {
        case .idle: text("feedback.mode.ready", "Ready")
        case .staticZoom: text("feedback.mode.static_zoom", "Static Zoom")
        case .liveZoom: text("feedback.mode.live_zoom", "Live Zoom")
        case .drawing(let live): live ? text("feedback.mode.live_drawing", "Live Drawing") : text("feedback.mode.drawing", "Drawing")
        case .typing(let r): r ? text("feedback.mode.right_aligned_text", "Right-Aligned Text") : text("feedback.mode.text", "Text")
        case .regionSelection(.screenshotToClipboard): text("feedback.mode.capture_region_to_clipboard", "Capture Region · Copy to Clipboard")
        case .regionSelection(.screenshotToFile): text("feedback.mode.capture_region_to_file", "Capture Region · Save to File")
        case .regionSelection(.ocrToClipboard): text("feedback.mode.extract_text_ocr", "Extract Text (OCR)")
        case .regionSelection(.recording): text("feedback.mode.select_recording_region", "Select Recording Region")
        case .panorama: text("feedback.mode.panorama_capture", "Panorama Capture")
        case .demoType: text("feedback.mode.demo_type", "DemoType")
        case .timer: text("feedback.mode.break_timer", "Break Timer")
        }
    }

    nonisolated private static func toolText(_ tool: AnnotationTool) -> String {
        switch tool {
        case .pen: text("annotation_tool.pen", "Pen")
        case .line: text("annotation_tool.line", "Line")
        case .rectangle: text("annotation_tool.rectangle", "Rectangle")
        case .ellipse: text("annotation_tool.ellipse", "Ellipse")
        case .arrow: text("annotation_tool.arrow", "Arrow")
        case .text: text("annotation_tool.text", "Text")
        case .highlighter: text("annotation_tool.highlighter", "Highlighter")
        case .blur: text("annotation_tool.blur", "Blur")
        case .redact: text("annotation_tool.redact", "Redact")
        case .numberedCallout: text("annotation_tool.numbered_callout", "Numbered Callout")
        }
    }

    nonisolated private static func text(_ key: String, _ defaultValue: String) -> String { AppLocalization.string(key, defaultValue: defaultValue) }
}
