import CoreGraphics
import Foundation

struct RecordingInputOverlayOptions: Equatable, Sendable { var showClicks: Bool; var showShortcuts: Bool }
enum RecordingMouseButton: Equatable, Sendable { case primary, secondary, other }

struct RecordingInputModifiers: OptionSet, Equatable, Sendable {
    let rawValue: UInt8
    static let control = RecordingInputModifiers(rawValue: 1 << 0)
    static let option = RecordingInputModifiers(rawValue: 1 << 1)
    static let shift = RecordingInputModifiers(rawValue: 1 << 2)
    static let command = RecordingInputModifiers(rawValue: 1 << 3)
}

enum RecordingSpecialKey: String, Equatable, Sendable {
    case tab = "Tab", escape = "Escape", enter = "Return", delete = "Delete"
    case leftArrow = "←", rightArrow = "→", downArrow = "↓", upArrow = "↑"
    var localizedLabel: String {
        switch self {
        case .tab: AppLocalization.string("recording.input_overlay.key.tab", defaultValue: "Tab")
        case .escape: AppLocalization.string("recording.input_overlay.key.escape", defaultValue: "Escape")
        case .enter: AppLocalization.string("recording.input_overlay.key.return", defaultValue: "Return")
        case .delete: AppLocalization.string("recording.input_overlay.key.delete", defaultValue: "Delete")
        case .leftArrow, .rightArrow, .downArrow, .upArrow: rawValue
        }
    }
}

enum RecordingInputKey: Equatable, Sendable { case character(String), special(RecordingSpecialKey) }

enum RecordingInputEvent: Equatable, Sendable {
    case click(point: CGPoint, button: RecordingMouseButton, uptime: TimeInterval, isAuthorized: Bool)
    case keyDown(key: RecordingInputKey, modifiers: RecordingInputModifiers, uptime: TimeInterval, isAuthorized: Bool)
    var uptime: TimeInterval { switch self { case .click(_, _, let t, _), .keyDown(_, _, let t, _): t } }
}

enum RecordingInputOverlayPresentation: Equatable, Sendable {
    case clickHighlight(center: CGPoint, duration: TimeInterval)
    case shortcut(label: String, duration: TimeInterval)
    var duration: TimeInterval { switch self { case .clickHighlight(_, let d), .shortcut(_, let d): d } }
}

enum RecordingInputOverlayPolicy {
    static let clickDuration: TimeInterval = 0.55
    static let shortcutDuration: TimeInterval = 1.2

    static func presentation(for event: RecordingInputEvent, options: RecordingInputOverlayOptions) -> RecordingInputOverlayPresentation? {
        switch event {
        case .click(let pt, _, _, let auth):
            return (options.showClicks && auth) ? .clickHighlight(center: pt, duration: clickDuration) : nil
        case .keyDown(let key, let mods, _, let auth):
            guard options.showShortcuts, auth, !mods.intersection([.control, .option, .command]).isEmpty else { return nil }
            if case .character = key, !mods.contains(.command), !mods.contains(.control) { return nil }
            let prefix = (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "") + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.command) ? "⌘" : "")
            let tail = switch key { case .character(let c): c.uppercased(); case .special(let k): k.localizedLabel }
            return .shortcut(label: prefix + tail, duration: shortcutDuration)
        }
    }
}

struct RecordingInputOverlayTimeline: Equatable, Sendable {
    private struct Entry: Equatable, Sendable { var presentation: RecordingInputOverlayPresentation; var expiresAt: TimeInterval }
    private var entries: [Entry] = []

    @discardableResult
    mutating func accept(_ event: RecordingInputEvent, options: RecordingInputOverlayOptions) -> Bool {
        guard let p = RecordingInputOverlayPolicy.presentation(for: event, options: options) else { return false }
        entries.append(Entry(presentation: p, expiresAt: event.uptime + p.duration)); return true
    }

    mutating func activePresentations(at uptime: TimeInterval) -> [RecordingInputOverlayPresentation] {
        entries.removeAll { $0.expiresAt <= uptime }; return entries.map(\.presentation)
    }
}
