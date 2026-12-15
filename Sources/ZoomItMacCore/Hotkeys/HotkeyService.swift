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

    private nonisolated static let commandByID: [UInt32: AppCommand] = {
        var map: [UInt32: AppCommand] = [4: .zoomIn, 5: .zoomOut]
        for slot in AppSettings.HotKeySlot.allCases {
#if DORAZOOM_APP_STORE
            if slot == .demoType { continue }
#endif
            map[slot.primaryHotKeyID] = slot.primaryCommand
            if let companion = slot.shiftCompanion {
                map[companion.id] = companion.command
            }
        }
        return map
    }()

    nonisolated static func command(for id: UInt32) -> AppCommand? {
        commandByID[id]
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

        for slot in AppSettings.HotKeySlot.allCases {
            if slot == .demoType && !includeDemoType { continue }
            let hk = s.hotKey(for: slot)
            guard isShortcutBound(keyCode: hk.code, modifiers: hk.modifiers) else { continue }
            // Do not take over a shortcut already customized in an earlier version.
            if slot == .recordWindow,
               s.hasHotKeyConflict(assigning: .recordWindow, code: hk.code, modifiers: hk.modifiers, includeDemoType: includeDemoType) {
                continue
            }
            specs.append(.init(id: slot.primaryHotKeyID, command: slot.primaryCommand, code: hk.code, mods: hk.modifiers))
            if let companion = slot.shiftCompanion {
                let shifted = hk.modifiers ^ shiftBit
                if shifted != 0 {
                    specs.append(.init(id: companion.id, command: companion.command, code: hk.code, mods: shifted))
                }
            }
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
