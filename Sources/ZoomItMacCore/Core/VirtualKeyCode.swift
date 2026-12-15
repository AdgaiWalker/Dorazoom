import Foundation

/// Single source of truth for macOS virtual key code names and NSMenu key
/// equivalents, shared by `LauncherPlan`, `StatusMenuPlan`, and Settings.
enum VirtualKeyCode {
    /// Human-readable display label (e.g. `"A"`, `"Return"`, `"↑"`).
    static let displayNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
        12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
        22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
        32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
        50: "`", 51: "Delete", 53: "Escape", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    /// Lowercase `NSMenuItem.keyEquivalent` strings.
    static let menuKeyEquivalents: [Int: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b",
        12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4",
        22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o",
        32: "u", 33: "[", 34: "i", 35: "p", 36: "\r", 37: "l", 38: "j", 39: "'", 40: "k",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 48: "\t", 49: " ",
        50: "`", 51: "\u{8}", 53: "\u{1b}", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    /// Formats a macOS virtual key code + raw `NSEvent.ModifierFlags.rawValue`
    /// bitmask into a canonical Apple HIG shortcut string (e.g. `"⌃1"`, `"⌃⇧4"`).
    static func formatShortcut(keyCode: Int, rawModifiers: UInt) -> String {
        var prefix = ""
        if rawModifiers & (1 << 18) != 0 { prefix += "⌃" }
        if rawModifiers & (1 << 19) != 0 { prefix += "⌥" }
        if rawModifiers & (1 << 17) != 0 { prefix += "⇧" }
        if rawModifiers & (1 << 20) != 0 { prefix += "⌘" }
        let key = displayNames[keyCode] ?? AppLocalization.format(
            "settings.shortcuts.unknown_key",
            defaultValue: "Key %d",
            keyCode
        )
        return prefix + key
    }
}
