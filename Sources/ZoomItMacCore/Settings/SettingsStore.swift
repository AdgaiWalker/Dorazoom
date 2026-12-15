import Foundation

struct AppSettings: Equatable, Sendable {
    enum HotKeySlot: CaseIterable, Sendable {
        case zoom, draw, live, snip, snipOcr, record, recordWindow, demoType, panorama, breakTimer

        var defaultsCodeKey: String {
            switch self {
            case .zoom: "hotKeyCode"
            case .draw: "drawHotKeyCode"
            case .live: "liveHotKeyCode"
            case .snip: "snipHotKeyCode"
            case .snipOcr: "snipOcrHotKeyCode"
            case .record: "recordHotKeyCode"
            case .recordWindow: "recordWindowHotKeyCode"
            case .demoType: "demoTypeHotKeyCode"
            case .panorama: "panoramaHotKeyCode"
            case .breakTimer: "breakHotKeyCode"
            }
        }

        var defaultsModifiersKey: String {
            switch self {
            case .zoom: "hotKeyModifiers"
            case .draw: "drawHotKeyModifiers"
            case .live: "liveHotKeyModifiers"
            case .snip: "snipHotKeyModifiers"
            case .snipOcr: "snipOcrHotKeyModifiers"
            case .record: "recordHotKeyModifiers"
            case .recordWindow: "recordWindowHotKeyModifiers"
            case .demoType: "demoTypeHotKeyModifiers"
            case .panorama: "panoramaHotKeyModifiers"
            case .breakTimer: "breakHotKeyModifiers"
            }
        }

        var primaryHotKeyID: UInt32 {
            switch self {
            case .zoom: 1
            case .draw: 2
            case .live: 3
            case .snip: 6
            case .record: 8
            case .panorama: 10
            case .breakTimer: 12
            case .snipOcr: 13
            case .demoType: 14
            case .recordWindow: 16
            }
        }

        var primaryCommand: AppCommand {
            switch self {
            case .zoom: .activateStaticZoom
            case .draw: .activateDrawWithoutZoom
            case .live: .activateLiveZoom
            case .snip: .snipRegion(save: false)
            case .snipOcr: .snipOcr
            case .record: .toggleRecording(.fullScreen)
            case .recordWindow: .toggleRecording(.windowAtPointer)
            case .demoType: .startDemoType
            case .panorama: .startPanorama(save: false)
            case .breakTimer: .toggleBreakTimer
            }
        }

        /// Shift-toggled global companion binding (e.g. Shift+Snip saves directly,
        /// Shift+Record selects a region, Shift+Panorama saves to file).
        var shiftCompanion: (id: UInt32, command: AppCommand)? {
            switch self {
            case .snip: (7, .snipRegion(save: true))
            case .record: (9, .toggleRecording(.region))
            case .panorama: (11, .startPanorama(save: true))
            case .demoType: (15, .resetDemoType)
            default: nil
            }
        }

        var isCoreSlot: Bool {
            switch self {
            case .zoom, .draw, .record, .snip: true
            default: false
            }
        }

        var settingsTitleKey: String {
            switch self {
            case .zoom: "settings.shortcuts.zoom"
            case .draw: "settings.shortcuts.draw"
            case .live: "settings.shortcuts.live_zoom"
            case .snip: "settings.shortcuts.snip"
            case .snipOcr: "settings.shortcuts.ocr"
            case .record: "settings.shortcuts.record"
            case .recordWindow: "settings.shortcuts.record_window"
            case .demoType: "settings.shortcuts.demo_type"
            case .panorama: "settings.shortcuts.panorama"
            case .breakTimer: "settings.shortcuts.break_timer"
            }
        }

        var settingsDefaultTitle: String {
            switch self {
            case .zoom: "Static Zoom:"
            case .draw: "Draw:"
            case .live: "Live Zoom:"
            case .snip: "Snip:"
            case .snipOcr: "OCR:"
            case .record: "Record:"
            case .recordWindow: "Record Window Under Pointer:"
            case .demoType: "DemoType:"
            case .panorama: "Panorama:"
            case .breakTimer: "Break Timer:"
            }
        }

        static var coreSettingsSlots: [HotKeySlot] { [.zoom, .draw, .record, .snip] }

        static var moreSettingsSlots: [HotKeySlot] {
#if DORAZOOM_APP_STORE
            [.live, .snipOcr, .recordWindow, .panorama, .breakTimer]
#else
            [.live, .snipOcr, .recordWindow, .panorama, .breakTimer, .demoType]
#endif
        }

        // Shift variants are also global bindings, even though only the base key is editable.
        func registeredModifiers(_ raw: UInt) -> Set<UInt> {
            shiftCompanion != nil ? [raw, raw ^ (1 << 17)] : [raw]
        }

        var codeKeyPath: WritableKeyPath<AppSettings, Int> {
            switch self {
            case .zoom: \.hotKeyCode
            case .draw: \.drawHotKeyCode
            case .live: \.liveHotKeyCode
            case .snip: \.snipHotKeyCode
            case .snipOcr: \.snipOcrHotKeyCode
            case .record: \.recordHotKeyCode
            case .recordWindow: \.recordWindowHotKeyCode
            case .demoType: \.demoTypeHotKeyCode
            case .panorama: \.panoramaHotKeyCode
            case .breakTimer: \.breakHotKeyCode
            }
        }

        var modifiersKeyPath: WritableKeyPath<AppSettings, UInt> {
            switch self {
            case .zoom: \.hotKeyModifiers
            case .draw: \.drawHotKeyModifiers
            case .live: \.liveHotKeyModifiers
            case .snip: \.snipHotKeyModifiers
            case .snipOcr: \.snipOcrHotKeyModifiers
            case .record: \.recordHotKeyModifiers
            case .recordWindow: \.recordWindowHotKeyModifiers
            case .demoType: \.demoTypeHotKeyModifiers
            case .panorama: \.panoramaHotKeyModifiers
            case .breakTimer: \.breakHotKeyModifiers
            }
        }
    }

    var defaultZoomFactor: CGFloat
    var maximumZoomFactor: CGFloat
    var minimumZoomFactor: CGFloat
    var rootPenWidth: CGFloat
    var animateZoom: Bool
    var smoothImage: Bool
    var launchAtLogin: Bool
    var typingFontName: String
    var typingFontSize: CGFloat
    var hotKeyCode: Int
    var hotKeyModifiers: UInt
    var drawHotKeyCode: Int
    var drawHotKeyModifiers: UInt
    var liveHotKeyCode: Int
    var liveHotKeyModifiers: UInt
    var snipHotKeyCode: Int
    var snipHotKeyModifiers: UInt
    var snipOcrHotKeyCode: Int
    var snipOcrHotKeyModifiers: UInt
    var recordHotKeyCode: Int
    var recordHotKeyModifiers: UInt
    var recordWindowHotKeyCode: Int
    var recordWindowHotKeyModifiers: UInt
    var demoTypeHotKeyCode: Int
    var demoTypeHotKeyModifiers: UInt
    var demoTypeFile: String
    var demoTypeSpeed: Int
    var demoTypeUserDriven: Bool
    var panoramaHotKeyCode: Int
    var panoramaHotKeyModifiers: UInt
    var breakHotKeyCode: Int
    var breakHotKeyModifiers: UInt
    var breakDurationMinutes: Int
    var breakTextColorRGB: UInt32
    var breakBackgroundColorRGB: UInt32
    var breakTimerPosition: Int
    var breakOpacity: Int
    var breakShowExpiredTime: Bool
    var breakPlaySound: Bool
    var breakSoundFile: String
    var breakBackgroundMode: Int
    var breakBackgroundStretch: Bool
    var breakBackgroundFile: String
    var recordSystemAudio: Bool
    var recordMicrophone: Bool
    var recordMouseClicks: Bool
    var recordShortcutKeys: Bool
    var recordNoiseCancellation: Bool
    var microphoneDeviceID: String
    var webcamEnabled: Bool
    var webcamDeviceID: String
    var webcamPosition: Int
    var webcamSize: Int
    var webcamShape: Int
    var copySnipToClipboardOnSave: Bool
    var includeWindowShadow: Bool
    var saveSnipToDirectory: Bool
    var snipSaveDirectory: String

    static let zoomLevels: [CGFloat] = [1.25, 1.5, 1.75, 2.0, 3.0, 4.0]

    static let defaults = AppSettings(
        defaultZoomFactor: 2, maximumZoomFactor: 32, minimumZoomFactor: 1,
        rootPenWidth: 5, animateZoom: true, smoothImage: true, launchAtLogin: false,
        typingFontName: "", typingFontSize: 20,
        hotKeyCode: 18, hotKeyModifiers: 1 << 18,
        drawHotKeyCode: 19, drawHotKeyModifiers: 1 << 18,
        liveHotKeyCode: 21, liveHotKeyModifiers: 1 << 18,
        snipHotKeyCode: 22, snipHotKeyModifiers: 1 << 18,
        snipOcrHotKeyCode: 22, snipOcrHotKeyModifiers: (1 << 18) | (1 << 19),
        recordHotKeyCode: 23, recordHotKeyModifiers: 1 << 18,
        recordWindowHotKeyCode: 23, recordWindowHotKeyModifiers: (1 << 18) | (1 << 19),
        demoTypeHotKeyCode: 26, demoTypeHotKeyModifiers: 1 << 18,
        demoTypeFile: "", demoTypeSpeed: 55, demoTypeUserDriven: false,
        panoramaHotKeyCode: 28, panoramaHotKeyModifiers: 1 << 18,
        breakHotKeyCode: 20, breakHotKeyModifiers: 1 << 18,
        breakDurationMinutes: 10, breakTextColorRGB: 0xFF0000, breakBackgroundColorRGB: 0xFFFFFF,
        breakTimerPosition: 4, breakOpacity: 100, breakShowExpiredTime: true,
        breakPlaySound: false, breakSoundFile: "", breakBackgroundMode: 0,
        breakBackgroundStretch: false, breakBackgroundFile: "",
        recordSystemAudio: false, recordMicrophone: false, recordMouseClicks: false,
        recordShortcutKeys: false, recordNoiseCancellation: false, microphoneDeviceID: "",
        webcamEnabled: false, webcamDeviceID: "", webcamPosition: 3, webcamSize: 1, webcamShape: 0,
        copySnipToClipboardOnSave: true, includeWindowShadow: true,
        saveSnipToDirectory: false, snipSaveDirectory: ""
    )

    /// Symmetric pairwise hotkey conflict check across all active slots.
    /// Treats `(0, 0)` as the unbound sentinel while allowing `kVK_ANSI_A == 0`
    /// paired with modifiers (e.g. `⌃A`, `⌃⌥A`).
    func hasHotKeyConflict(assigning slot: HotKeySlot, code: Int, modifiers: UInt, includeDemoType: Bool = true) -> Bool {
        guard HotkeyService.isShortcutBound(keyCode: code, modifiers: modifiers) else { return false }
        for other in HotKeySlot.allCases where other != slot {
            if !includeDemoType && other == .demoType { continue }
            let otherCode = self[keyPath: other.codeKeyPath]
            let otherMods = self[keyPath: other.modifiersKeyPath]
            if HotkeyService.isShortcutBound(keyCode: otherCode, modifiers: otherMods),
               otherCode == code,
               !slot.registeredModifiers(modifiers).isDisjoint(with: other.registeredModifiers(otherMods)) {
                return true
            }
        }
        return false
    }

    mutating func setHotKey(_ slot: HotKeySlot, code: Int, modifiers: UInt) {
        self[keyPath: slot.codeKeyPath] = code
        self[keyPath: slot.modifiersKeyPath] = modifiers
    }

    func hotKey(for slot: HotKeySlot) -> (code: Int, modifiers: UInt) {
        (self[keyPath: slot.codeKeyPath], self[keyPath: slot.modifiersKeyPath])
    }

    func sanitized() -> AppSettings {
        var s = self
        let safeMin = s.minimumZoomFactor.isFinite ? min(max(s.minimumZoomFactor, 1), 32) : 1
        let safeMax = s.maximumZoomFactor.isFinite ? min(max(s.maximumZoomFactor, safeMin), 32) : 32
        s.minimumZoomFactor = safeMin
        s.maximumZoomFactor = safeMax
        let def = s.defaultZoomFactor.isFinite ? s.defaultZoomFactor : 2
        s.defaultZoomFactor = min(max(def, safeMin), safeMax)
        s.rootPenWidth = s.rootPenWidth.isFinite ? min(max(s.rootPenWidth, 1), 64) : 5
        s.typingFontSize = s.typingFontSize.isFinite ? min(max(s.typingFontSize, 10), 600) : 20
        s.demoTypeSpeed = min(max(s.demoTypeSpeed, 10), 100)
        s.breakDurationMinutes = min(max(s.breakDurationMinutes, 1), 999)
        s.breakTextColorRGB &= 0x00FF_FFFF
        s.breakBackgroundColorRGB &= 0x00FF_FFFF
        s.breakTimerPosition = min(max(s.breakTimerPosition, 0), 8)
        s.breakOpacity = min(max(s.breakOpacity, 10), 100)
        s.breakBackgroundMode = min(max(s.breakBackgroundMode, 0), 2)
        s.webcamPosition = min(max(s.webcamPosition, 0), 4)
        s.webcamSize = min(max(s.webcamSize, 0), 4)
        s.webcamShape = min(max(s.webcamShape, 0), 3)
        return s
    }
}

protocol SettingsStore {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}

final class UserDefaultsSettingsStore: SettingsStore {
    private static var cgFloatFields: [(String, WritableKeyPath<AppSettings, CGFloat>)] { [
        ("defaultZoomFactor", \.defaultZoomFactor), ("maximumZoomFactor", \.maximumZoomFactor),
        ("minimumZoomFactor", \.minimumZoomFactor), ("rootPenWidth", \.rootPenWidth),
        ("typingFontSize", \.typingFontSize)
    ] }
    private static var boolFields: [(String, WritableKeyPath<AppSettings, Bool>)] { [
        ("animateZoom", \.animateZoom), ("smoothImage", \.smoothImage),
        ("launchAtLogin", \.launchAtLogin), ("demoTypeUserDriven", \.demoTypeUserDriven),
        ("breakShowExpiredTime", \.breakShowExpiredTime), ("breakPlaySound", \.breakPlaySound),
        ("breakBackgroundStretch", \.breakBackgroundStretch), ("recordSystemAudio", \.recordSystemAudio),
        ("recordMicrophone", \.recordMicrophone), ("recordMouseClicks", \.recordMouseClicks),
        ("recordShortcutKeys", \.recordShortcutKeys), ("recordNoiseCancellation", \.recordNoiseCancellation),
        ("webcamEnabled", \.webcamEnabled), ("copySnipToClipboardOnSave", \.copySnipToClipboardOnSave),
        ("includeWindowShadow", \.includeWindowShadow), ("saveSnipToDirectory", \.saveSnipToDirectory)
    ] }
    private static var intFields: [(String, WritableKeyPath<AppSettings, Int>)] {
        AppSettings.HotKeySlot.allCases.map { ($0.defaultsCodeKey, $0.codeKeyPath) } + [
            ("demoTypeSpeed", \.demoTypeSpeed),
            ("breakDurationMinutes", \.breakDurationMinutes), ("breakTimerPosition", \.breakTimerPosition),
            ("breakOpacity", \.breakOpacity), ("breakBackgroundMode", \.breakBackgroundMode),
            ("webcamPosition", \.webcamPosition), ("webcamSize", \.webcamSize), ("webcamShape", \.webcamShape)
        ]
    }
    private static var uintFields: [(String, WritableKeyPath<AppSettings, UInt>)] {
        AppSettings.HotKeySlot.allCases.map { ($0.defaultsModifiersKey, $0.modifiersKeyPath) }
    }
    private static var uint32Fields: [(String, WritableKeyPath<AppSettings, UInt32>)] { [
        ("breakTextColorRGB", \.breakTextColorRGB), ("breakBackgroundColorRGB", \.breakBackgroundColorRGB)
    ] }
    private static var stringFields: [(String, WritableKeyPath<AppSettings, String>)] { [
        ("typingFontName", \.typingFontName), ("demoTypeFile", \.demoTypeFile),
        ("breakSoundFile", \.breakSoundFile), ("breakBackgroundFile", \.breakBackgroundFile),
        ("microphoneDeviceID", \.microphoneDeviceID), ("webcamDeviceID", \.webcamDeviceID),
        ("snipSaveDirectory", \.snipSaveDirectory)
    ] }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasLaunchAtLoginPreference: Bool {
        defaults.object(forKey: "launchAtLogin") != nil
    }

    func load() -> AppSettings {
        var s = AppSettings.defaults
        for (k, kp) in Self.cgFloatFields where defaults.object(forKey: k) != nil { s[keyPath: kp] = defaults.double(forKey: k) }
        for (k, kp) in Self.boolFields where defaults.object(forKey: k) != nil { s[keyPath: kp] = defaults.bool(forKey: k) }
        for (k, kp) in Self.intFields where defaults.object(forKey: k) != nil { s[keyPath: kp] = defaults.integer(forKey: k) }
        for (k, kp) in Self.uintFields where defaults.object(forKey: k) != nil { s[keyPath: kp] = UInt(bitPattern: defaults.integer(forKey: k)) }
        for (k, kp) in Self.uint32Fields where defaults.object(forKey: k) != nil { s[keyPath: kp] = UInt32(truncatingIfNeeded: defaults.integer(forKey: k)) }
        for (k, kp) in Self.stringFields { if let v = defaults.string(forKey: k) { s[keyPath: kp] = v } }
        // Existing installations may already use the new default for a different action.
        if defaults.object(forKey: "recordWindowHotKeyCode") == nil,
           s.hasHotKeyConflict(assigning: .recordWindow, code: s.recordWindowHotKeyCode,
                               modifiers: s.recordWindowHotKeyModifiers, includeDemoType: DemoTypeBuildAvailability.isIncludedInBuild) {
            s.setHotKey(.recordWindow, code: 0, modifiers: 0)
        }
        return s.sanitized()
    }

    func save(_ settings: AppSettings) {
        let s = settings.sanitized()
        for (k, kp) in Self.cgFloatFields { defaults.set(s[keyPath: kp], forKey: k) }
        for (k, kp) in Self.boolFields { defaults.set(s[keyPath: kp], forKey: k) }
        for (k, kp) in Self.intFields { defaults.set(s[keyPath: kp], forKey: k) }
        for (k, kp) in Self.uintFields { defaults.set(Int(bitPattern: s[keyPath: kp]), forKey: k) }
        for (k, kp) in Self.uint32Fields { defaults.set(Int(s[keyPath: kp]), forKey: k) }
        for (k, kp) in Self.stringFields { defaults.set(s[keyPath: kp], forKey: k) }
    }
}
