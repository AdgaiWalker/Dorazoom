import CoreGraphics

// MARK: - WindowSnipRequestPlan.swift

struct WindowSnipCandidate: Equatable, Sendable {
    var windowID: UInt32
    var ownerProcessID: Int32
    var frame: CGRect
    var layer: Int
    var isOnScreen: Bool
    var scaleFactor: CGFloat

    static func frontmost(at pointer: CGPoint, in candidates: [Self], excluding ownProcessID: Int32) -> Self? {
        candidates.first {
            $0.ownerProcessID != ownProcessID && $0.layer == 0 && $0.isOnScreen
                && !$0.frame.isEmpty && $0.frame.contains(pointer)
        }
    }
}

struct WindowSnipRequestPlan: Equatable, Sendable {
    var windowID: UInt32
    var includeShadow: Bool
    var pixelWidth: Int
    var pixelHeight: Int
    var outputOperations: [SnipExportOperation]
    var ownerProcessID: Int32 = 0
}

enum WindowSnipSessionState: Equatable, Sendable {
    case idle
    case targeted(windowID: UInt32)
}

enum WindowSnipCaptureResult: Equatable, Sendable {
    case copied
    case cancelled
    case windowDisappeared
    case failed
}

struct WindowSnipSession: Equatable, Sendable {
    private(set) var state: WindowSnipSessionState = .idle

    mutating func begin(
        pointer: CGPoint,
        candidatesFrontToBack: [WindowSnipCandidate],
        ownProcessID: Int32,
        includeShadow: Bool
    ) -> WindowSnipRequestPlan? {
        guard let target = WindowSnipCandidate.frontmost(at: pointer, in: candidatesFrontToBack, excluding: ownProcessID) else {
            state = .idle
            return nil
        }
        state = .targeted(windowID: target.windowID)
        return WindowSnipRequestPlan(
            windowID: target.windowID,
            includeShadow: includeShadow,
            pixelWidth: max(1, Int(target.frame.width * target.scaleFactor)),
            pixelHeight: max(1, Int(target.frame.height * target.scaleFactor)),
            outputOperations: [.pasteboardImage],
            ownerProcessID: target.ownerProcessID
        )
    }

    mutating func cancel() {
        state = .idle
    }

    mutating func captureFinished(_ result: WindowSnipCaptureResult) {
        state = .idle
    }
}

// MARK: - SnipExportPlan.swift

enum SnipExportOperation: Equatable, Sendable {
    case pasteboardImage
    case directoryFile
    case savePanel
    case ocrClipboard
}

enum SnipPasteboardOutput: Equatable, Sendable {
    case image(changeCount: Int)
    case ocrText(changeCount: Int, characterCount: Int)

    var changeCount: Int {
        switch self {
        case let .image(changeCount), let .ocrText(changeCount, _):
            changeCount
        }
    }

    var feedbackCompletion: FeedbackCompletion {
        switch self {
        case .image:
            .screenshotCopied
        case let .ocrText(_, characterCount):
            .ocrCopied(characterCount: characterCount)
        }
    }
}

enum SnipExportPlan {
    static func operations(for action: SnipAction, settings: AppSettings) -> [SnipExportOperation] {
        switch action {
        case .copyImage:
            return [.pasteboardImage]
        case .saveImage:
            var operations: [SnipExportOperation] = []
            if settings.copySnipToClipboardOnSave {
                operations.append(.pasteboardImage)
            }
            operations.append(settings.saveSnipToDirectory ? .directoryFile : .savePanel)
            return operations
        case .recognizeText:
            return [.ocrClipboard]
        }
    }
}

struct SnipExportExecutor<Image> {
    var copyToPasteboard: (Image) -> Int
    var writeToDirectory: (Image) -> Void
    var presentSavePanel: (Image) -> Void
    var copyOCR: (Image, @escaping (SnipPasteboardOutput) -> Void) -> Void

    func execute(
        image: Image,
        operations: [SnipExportOperation],
        onPasteboardOutput: @escaping (SnipPasteboardOutput) -> Void
    ) {
        for operation in operations {
            switch operation {
            case .pasteboardImage:
                onPasteboardOutput(.image(changeCount: copyToPasteboard(image)))
            case .directoryFile:
                writeToDirectory(image)
            case .savePanel:
                presentSavePanel(image)
            case .ocrClipboard:
                copyOCR(image, onPasteboardOutput)
            }
        }
    }
}

// MARK: - RegionSelectionFeedback.swift

enum RegionSelectionResource: Equatable, Hashable, Sendable {
    case selectionWindow
    case crosshairCursor
    case sizeHUD
}

struct RegionSelectionLifecycle: Equatable, Sendable {
    private(set) var isActive: Bool
    private var anchorPoint: CGPoint?
    private(set) var currentSelection: CGRect
    private(set) var currentFeedback: RegionSelectionFeedback?

    static func active() -> RegionSelectionLifecycle {
        RegionSelectionLifecycle(isActive: true, anchorPoint: nil, currentSelection: .zero, currentFeedback: nil)
    }

    var activeResources: [RegionSelectionResource] {
        guard isActive else { return [] }
        var resources: [RegionSelectionResource] = [.selectionWindow, .crosshairCursor]
        if currentFeedback != nil {
            resources.append(.sizeHUD)
        }
        return resources
    }

    mutating func beginSelection(at point: CGPoint) {
        isActive = true
        anchorPoint = point
        currentSelection = .zero
        currentFeedback = nil
    }

    mutating func updateSelection(to point: CGPoint, scale: CGFloat, container: CGRect) {
        guard isActive, let anchorPoint else { return }
        currentSelection = CGRect(
            x: min(anchorPoint.x, point.x),
            y: min(anchorPoint.y, point.y),
            width: abs(point.x - anchorPoint.x),
            height: abs(point.y - anchorPoint.y)
        )
        currentFeedback = RegionSelectionFeedback.presentation(
            selection: currentSelection,
            scale: scale,
            container: container
        )
    }

    mutating func finish() -> CGRect? {
        let selection = currentSelection
        reset()
        return selection.width >= 3 && selection.height >= 3 ? selection : nil
    }

    mutating func cancel() -> CGRect? {
        reset()
        return nil
    }

    private mutating func reset() {
        isActive = false
        anchorPoint = nil
        currentSelection = .zero
        currentFeedback = nil
    }
}

struct RegionSelectionFeedback: Equatable, Sendable {
    let text: String
    let frame: CGRect

    static func presentation(selection: CGRect, scale: CGFloat, container: CGRect) -> RegionSelectionFeedback? {
        guard selection.width >= 3, selection.height >= 3 else { return nil }

        let pixelWidth = max(1, Int((selection.width * scale).rounded()))
        let pixelHeight = max(1, Int((selection.height * scale).rounded()))
        let text = "\(pixelWidth) × \(pixelHeight)"
        let estimatedTextSize = CGSize(width: CGFloat(text.count) * 7 + 16, height: 22)
        let x = clamp(selection.minX, lower: container.minX + 6, upper: container.maxX - estimatedTextSize.width - 6)
        let preferredY = selection.minY - estimatedTextSize.height - 6
        let fallbackY = selection.maxY + 6
        let y = preferredY >= container.minY + 6
            ? preferredY
            : clamp(fallbackY, lower: container.minY + 6, upper: container.maxY - estimatedTextSize.height - 6)

        return RegionSelectionFeedback(
            text: text,
            frame: CGRect(origin: CGPoint(x: x, y: y), size: estimatedTextSize)
        )
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }
}

// MARK: - PreviousRegionSnipPolicy.swift

struct PreviousRegionDisplay: Equatable, Sendable {
    var id: UInt32
    var frame: CGRect
    var scaleFactor: CGFloat
}

struct PreviousRegionReusePlan: Equatable, Sendable {
    var displayID: UInt32
    var selectionInPoints: CGRect
    var pixelRect: CGRect
}

enum PreviousRegionFallbackReason: Equatable, Sendable {
    case noHistory
    case topologyChanged
    case displayUnavailable
}

enum PreviousRegionSnipPlan: Equatable, Sendable {
    case selectNew(reason: PreviousRegionFallbackReason)
    case reuse(PreviousRegionReusePlan)
}

struct PreviousRegionSnipMemory: Equatable, Sendable {
    static let exportOperations: [SnipExportOperation] = [.pasteboardImage]

    private struct Record: Equatable, Sendable {
        var selection: CGRect
        var displayID: UInt32
        var topology: [PreviousRegionDisplay]
    }

    private var record: Record?

    mutating func remember(
        selection: CGRect,
        displayID: UInt32,
        displays: [PreviousRegionDisplay]
    ) {
        let standardized = selection.standardized
        guard standardized.width > 0, standardized.height > 0,
              let display = displays.first(where: { $0.id == displayID }) else { return }
        let localBounds = CGRect(origin: .zero, size: display.frame.size)
        let clipped = localBounds.contains(standardized) ? standardized : standardized.intersection(localBounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return }
        record = Record(
            selection: clipped,
            displayID: displayID,
            topology: normalized(displays)
        )
    }

    mutating func plan(for displays: [PreviousRegionDisplay]) -> PreviousRegionSnipPlan {
        guard let record else { return .selectNew(reason: .noHistory) }
        let currentTopology = normalized(displays)
        guard currentTopology == record.topology else {
            self.record = nil
            return .selectNew(reason: .topologyChanged)
        }
        guard let display = currentTopology.first(where: { $0.id == record.displayID }) else {
            self.record = nil
            return .selectNew(reason: .displayUnavailable)
        }
        let scale = display.scaleFactor
        let localBounds = CGRect(origin: .zero, size: display.frame.size)
        let selection = localBounds.contains(record.selection) ? record.selection : record.selection.intersection(localBounds)
        guard !selection.isNull, selection.width > 0, selection.height > 0 else {
            self.record = nil
            return .selectNew(reason: .topologyChanged)
        }
        let maxPx = CGRect(x: 0, y: 0, width: display.frame.width * scale, height: display.frame.height * scale)
        let pixelRect = CGRect(
            x: selection.minX * scale,
            y: selection.minY * scale,
            width: selection.width * scale,
            height: selection.height * scale
        ).integral.intersection(maxPx)
        return .reuse(PreviousRegionReusePlan(
            displayID: record.displayID,
            selectionInPoints: selection,
            pixelRect: pixelRect
        ))
    }

    mutating func selectionCancelled() {
        // Cancellation is not a successful replacement and deliberately keeps
        // the last valid region available for the next explicit repeat action.
    }

    private func normalized(_ displays: [PreviousRegionDisplay]) -> [PreviousRegionDisplay] {
        displays.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            return lhs.frame.minY < rhs.frame.minY
        }
    }
}

extension PreviousRegionDisplay {
    init(_ descriptor: DisplayDescriptor) {
        self.init(
            id: descriptor.id,
            frame: descriptor.frame,
            scaleFactor: descriptor.scaleFactor
        )
    }
}
