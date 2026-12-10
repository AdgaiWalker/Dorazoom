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
        for (keyCode, id): (Int, UInt32) in [(kVK_UpArrow, 4), (kVK_DownArrow, 5)] {
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(keyCode), UInt32(optionKey), EventHotKeyID(signature: Self.signature, id: id), target, 0, &ref) == noErr, let ref {
                navHotKeyRefs.append(ref)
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

    private nonisolated static func command(for id: UInt32) -> AppCommand? {
        switch id {
        case 1: .activateStaticZoom
        case 2: .activateDrawWithoutZoom
        case 3: .activateLiveZoom
        case 4: .zoomIn
        case 5: .zoomOut
        case 6: .snipRegion(save: false)
        case 7: .snipRegion(save: true)
        case 8: .toggleRecording(region: false)
        case 9: .toggleRecording(region: true)
        case 10: .startPanorama(save: false)
        case 11: .startPanorama(save: true)
        case 12: .toggleBreakTimer
        case 13: .snipOcr
#if !DORAZOOM_APP_STORE
        case 14: .startDemoType
        case 15: .resetDemoType
#endif
        default: nil
        }
    }

    private func registerHotKey() {
        unregisterHotKey()
        let s = settingsStore.load()
        let shiftBit = NSEvent.ModifierFlags.shift.rawValue
        var specs: [(id: UInt32, command: AppCommand, code: Int, mods: UInt)] = [
            (1, .activateStaticZoom, s.hotKeyCode, s.hotKeyModifiers),
            (2, .activateDrawWithoutZoom, s.drawHotKeyCode, s.drawHotKeyModifiers),
            (3, .activateLiveZoom, s.liveHotKeyCode, s.liveHotKeyModifiers),
            (6, .snipRegion(save: false), s.snipHotKeyCode, s.snipHotKeyModifiers),
            (7, .snipRegion(save: true), s.snipHotKeyCode, s.snipHotKeyModifiers ^ shiftBit),
            (8, .toggleRecording(region: false), s.recordHotKeyCode, s.recordHotKeyModifiers),
            (9, .toggleRecording(region: true), s.recordHotKeyCode, s.recordHotKeyModifiers ^ shiftBit),
            (10, .startPanorama(save: false), s.panoramaHotKeyCode, s.panoramaHotKeyModifiers),
            (11, .startPanorama(save: true), s.panoramaHotKeyCode, s.panoramaHotKeyModifiers ^ shiftBit),
            (12, .toggleBreakTimer, s.breakHotKeyCode, s.breakHotKeyModifiers)
        ]
        if s.snipOcrHotKeyCode != 0 {
            specs.append((13, .snipOcr, s.snipOcrHotKeyCode, s.snipOcrHotKeyModifiers))
        }
#if !DORAZOOM_APP_STORE
        if s.demoTypeHotKeyCode != 0 {
            specs.append((14, .startDemoType, s.demoTypeHotKeyCode, s.demoTypeHotKeyModifiers))
            specs.append((15, .resetDemoType, s.demoTypeHotKeyCode, s.demoTypeHotKeyModifiers ^ shiftBit))
        }
#endif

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
