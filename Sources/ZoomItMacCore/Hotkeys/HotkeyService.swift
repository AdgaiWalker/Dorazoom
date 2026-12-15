import AppKit
import Carbon.HIToolbox

@MainActor
final class HotkeyService {
    private let settingsStore: SettingsStore
    private let commandHandler: (AppCommand) -> Void
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var navHotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var fallbackEventTap: SystemHotkeyFallbackEventTap?
    private(set) var requiresInputListeningFallback = false
    private let fallbackPermissionSession = HotkeyFallbackPermissionSession()
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?

    private static let signature = fourCharacterCode("ZITM")

    init(
        settingsStore: SettingsStore,
        permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
        commandHandler: @escaping (AppCommand) -> Void
    ) {
        self.settingsStore = settingsStore
        self.permissionRelaunchCoordinator = permissionRelaunchCoordinator
        self.commandHandler = commandHandler
    }

    func start() {
        installEventHandlerIfNeeded()
        registerHotKey()
    }

    func reloadHotkey() { registerHotKey() }

    func stop() {
        unregisterHotKey()
        endLiveZoomNavigation()
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
        eventHandlerRef = nil
    }

    func beginLiveZoomNavigation() {
        installEventHandlerIfNeeded()
        endLiveZoomNavigation()
        let target = GetApplicationEventTarget()
        // Register Control+Up/Down first to match DoraZoom's Control-based
        // shortcut family, plus Option+Up/Down as a fallback when macOS
        // Mission Control / App Exposé occupies Control+Up/Down.
        for modifier in [UInt32(controlKey), UInt32(optionKey)] {
            for (keyCode, id): (Int, UInt32) in [(kVK_UpArrow, 4), (kVK_DownArrow, 5)] {
                var ref: EventHotKeyRef?
                if RegisterEventHotKey(UInt32(keyCode), modifier, EventHotKeyID(signature: Self.signature, id: id), target, 0, &ref) == noErr, let ref {
                    navHotKeyRefs.append(ref)
                }
            }
        }
    }

    func endLiveZoomNavigation() {
        navHotKeyRefs.forEach { UnregisterEventHotKey($0) }
        navHotKeyRefs.removeAll()
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr else { return status }
                guard hotKeyID.signature == HotkeyService.signature, let command = HotkeyService.command(for: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let service = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in service.commandHandler(command) }
                return noErr
            },
            1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef
        )
    }

    nonisolated static func command(for id: UInt32) -> AppCommand? {
        switch id {
        case 1: .activateStaticZoom
        case 2: .activateDrawWithoutZoom
        case 3: .activateLiveZoom
        case 4: .zoomIn
        case 5: .zoomOut
        case 6: .snipRegion(save: false)
        case 7: .snipRegion(save: true)
        case 8: .toggleRecording(.fullScreen)
        case 9: .toggleRecording(.region)
        case 10: .startPanorama(save: false)
        case 11: .startPanorama(save: true)
        case 12: .toggleBreakTimer
        case 13: .snipOcr
        case 16: .toggleRecording(.windowAtPointer)
#if !DORAZOOM_APP_STORE
        case 14: .startDemoType
        case 15: .resetDemoType
#endif
        default: nil
        }
    }

    struct RegistrationSpec: Equatable, Sendable {
        let id: UInt32
        let command: AppCommand
        let code: Int
        let mods: UInt
    }

    /// Returns true iff a shortcut slot is bound. Note that `kVK_ANSI_A == 0`,
    /// so `keyCode == 0` with non-zero modifiers (e.g. `⌃A`, `⌃⌥A`) is valid,
    /// whereas `(0, 0)` is the canonical unbound sentinel.
    nonisolated static func isShortcutBound(keyCode: Int, modifiers: UInt) -> Bool {
        !(keyCode == 0 && modifiers == 0)
    }

    nonisolated static func registrationSpecs(
        for s: AppSettings,
        includeDemoType: Bool = DemoTypeBuildAvailability.isIncludedInBuild
    ) -> [RegistrationSpec] {
        let shiftBit = NSEvent.ModifierFlags.shift.rawValue
        var specs: [RegistrationSpec] = []

        func appendIfBound(_ id: UInt32, _ command: AppCommand, code: Int, mods: UInt) {
            guard isShortcutBound(keyCode: code, modifiers: mods) else { return }
            specs.append(RegistrationSpec(id: id, command: command, code: code, mods: mods))
        }

        func appendShiftCompanion(_ id: UInt32, _ command: AppCommand, code: Int, baseMods: UInt) {
            let shifted = baseMods ^ shiftBit
            guard shifted != 0 else { return }
            specs.append(.init(id: id, command: command, code: code, mods: shifted))
        }

        appendIfBound(1, .activateStaticZoom, code: s.hotKeyCode, mods: s.hotKeyModifiers)
        appendIfBound(2, .activateDrawWithoutZoom, code: s.drawHotKeyCode, mods: s.drawHotKeyModifiers)
        appendIfBound(3, .activateLiveZoom, code: s.liveHotKeyCode, mods: s.liveHotKeyModifiers)
        if isShortcutBound(keyCode: s.snipHotKeyCode, modifiers: s.snipHotKeyModifiers) {
            specs.append(.init(id: 6, command: .snipRegion(save: false), code: s.snipHotKeyCode, mods: s.snipHotKeyModifiers))
            appendShiftCompanion(7, .snipRegion(save: true), code: s.snipHotKeyCode, baseMods: s.snipHotKeyModifiers)
        }
        if isShortcutBound(keyCode: s.recordHotKeyCode, modifiers: s.recordHotKeyModifiers) {
            specs.append(.init(id: 8, command: .toggleRecording(.fullScreen), code: s.recordHotKeyCode, mods: s.recordHotKeyModifiers))
            appendShiftCompanion(9, .toggleRecording(.region), code: s.recordHotKeyCode, baseMods: s.recordHotKeyModifiers)
        }
        if isShortcutBound(keyCode: s.panoramaHotKeyCode, modifiers: s.panoramaHotKeyModifiers) {
            specs.append(.init(id: 10, command: .startPanorama(save: false), code: s.panoramaHotKeyCode, mods: s.panoramaHotKeyModifiers))
            appendShiftCompanion(11, .startPanorama(save: true), code: s.panoramaHotKeyCode, baseMods: s.panoramaHotKeyModifiers)
        }
        appendIfBound(12, .toggleBreakTimer, code: s.breakHotKeyCode, mods: s.breakHotKeyModifiers)
        appendIfBound(13, .snipOcr, code: s.snipOcrHotKeyCode, mods: s.snipOcrHotKeyModifiers)
        if includeDemoType, isShortcutBound(keyCode: s.demoTypeHotKeyCode, modifiers: s.demoTypeHotKeyModifiers) {
            specs.append(.init(id: 14, command: .startDemoType, code: s.demoTypeHotKeyCode, mods: s.demoTypeHotKeyModifiers))
            appendShiftCompanion(15, .resetDemoType, code: s.demoTypeHotKeyCode, baseMods: s.demoTypeHotKeyModifiers)
        }
        // Do not take over a shortcut already customized in an earlier version.
        if !s.hasHotKeyConflict(assigning: .recordWindow, code: s.recordWindowHotKeyCode,
                                modifiers: s.recordWindowHotKeyModifiers, includeDemoType: includeDemoType) {
            appendIfBound(16, .toggleRecording(.windowAtPointer), code: s.recordWindowHotKeyCode, mods: s.recordWindowHotKeyModifiers)
        }
        return specs
    }

    private func registerHotKey() {
        unregisterHotKey()
        let s = settingsStore.load()
        let specs = Self.registrationSpecs(for: s)

        let target = GetApplicationEventTarget()
        var fallbackBindings: [HotkeyFallbackBinding] = []
        for spec in specs {
            let flags = NSEvent.ModifierFlags(rawValue: spec.mods)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(spec.code), carbonModifiers(from: flags),
                                             EventHotKeyID(signature: Self.signature, id: spec.id), target, 0, &ref)
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            } else {
#if !DORAZOOM_APP_STORE
                let binding = HotkeyFallbackBinding(command: spec.command, keyCode: spec.code, modifiers: keyboardModifiers(from: flags))
                fallbackBindings.append(binding)
                NSLog("DoraZoom Carbon hotkey registration failed; command=%@ keyCode=%d status=%d. Falling back to event tap.",
                      String(describing: spec.command), spec.code, status)
#else
                NSLog("DoraZoom Carbon hotkey registration failed; command=%@ keyCode=%d status=%d. No fallback event tap in this build.",
                      String(describing: spec.command), spec.code, status)
#endif
            }
        }
        startFallbackEventTapIfNeeded(for: fallbackBindings)
    }

    private func unregisterHotKey() {
        fallbackEventTap?.stop()
        fallbackEventTap = nil
        requiresInputListeningFallback = false
        hotKeyRefs.forEach { UnregisterEventHotKey($0) }
        hotKeyRefs.removeAll()
    }

    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var c: UInt32 = 0
        if flags.contains(.command) { c |= UInt32(cmdKey) }
        if flags.contains(.option) { c |= UInt32(optionKey) }
        if flags.contains(.control) { c |= UInt32(controlKey) }
        if flags.contains(.shift) { c |= UInt32(shiftKey) }
        return c
    }

    private func keyboardModifiers(from flags: NSEvent.ModifierFlags) -> Set<KeyboardModifier> {
        var m: Set<KeyboardModifier> = []
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.command) { m.insert(.command) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.option) { m.insert(.option) }
        return m
    }

    private func startFallbackEventTapIfNeeded(for bindings: [HotkeyFallbackBinding]) {
#if DORAZOOM_APP_STORE
        requiresInputListeningFallback = false
#else
        requiresInputListeningFallback = !bindings.isEmpty
        guard !bindings.isEmpty else { return }
        let tap = SystemHotkeyFallbackEventTap(
            bindings: bindings,
            permissionRelaunchCoordinator: permissionRelaunchCoordinator,
            permissionSession: fallbackPermissionSession,
            commandHandler: commandHandler
        )
        fallbackEventTap = tap
        _ = tap.start()
#endif
    }
}

func fourCharacterCode(_ string: String) -> OSType {
    string.utf8.reduce(0) { ($0 << 8) + OSType($1) }
}
