#if !DORAZOOM_APP_STORE
import AppKit
import Carbon.HIToolbox

/// Types a script into the frontmost app (excluded from App Store builds).
@MainActor
final class DemoTypeController {
    private enum DemoTypeError: Error, LocalizedError {
        case noFileSpecified, fileTooLarge, unrecognizedContent, loadingFailed
        var errorDescription: String? {
            switch self {
            case .noFileSpecified: AppLocalization.string("demo_type.error.no_file_specified", defaultValue: "No DemoType file specified")
            case .fileTooLarge: AppLocalization.string("demo_type.error.unsupported_file_size", defaultValue: "Unsupported DemoType file size")
            case .unrecognizedContent: AppLocalization.string("demo_type.error.unrecognized_content", defaultValue: "Unrecognized DemoType file content")
            case .loadingFailed: AppLocalization.string("demo_type.error.loading_failed", defaultValue: "Error loading DemoType file")
            }
        }
    }

    private enum Token: Equatable { case text(String), key(CGKeyCode), pause(Int), end, paste(String) }
    enum TestToken: Equatable { case text(String), key(String), pause(Int), end, paste(String) }
    struct UserDrivenStepResult: Equatable { var token: TestToken?; var ended: Bool; var nextOffset: Int }

    private static let maxInputSize = 1_048_576, minDelayMs = 10, maxDelayMs = 100
    private static let injectedEventMarker: Int64 = 0x5A495444
    private static let endControl = "[end]", startControl = "[start]"

    private let settingsStore: SettingsStore
    private var text = "", sourceKey = ""
    private var sourceModifiedDate: Date?
    private var segmentStarts: [String.Index] = []
    private var index: String.Index?
    private var task: Task<Void, Never>?
    private var userKeyContinuation: CheckedContinuation<Bool, Never>?
    private var userKeyMonitor: Any?
    private var userEventTap: CFMachPort?
    private var userEventSource: CFRunLoopSource?
    private var userKeyTimeoutTask: Task<Void, Never>?

    init(settingsStore: SettingsStore) { self.settingsStore = settingsStore }

    func startOrStop() {
        if let task, !task.isCancelled { cancelActiveTask(); return }
        do {
            let s = settingsStore.load()
            try loadTextIfNeeded(settings: s)
            let saved = index ?? text.startIndex
            let start = saved >= text.endIndex ? text.startIndex : saved
            task = Task { [weak self] in await self?.run(from: start, settings: s) }
        } catch { NSAlert(error: error).runModal() }
    }

    func reset() {
        if let task, !task.isCancelled { cancelActiveTask(); return }
        guard let current = index else { index = text.startIndex; return }
        if let last = segmentStarts.last, current <= last { segmentStarts.removeLast() }
        index = segmentStarts.last ?? text.startIndex
    }

    private func run(from start: String.Index, settings: AppSettings) async {
        var cursor = start, stoppedAtEnd = false
        await waitForHotKeyRelease()
        while cursor < text.endIndex, !Task.isCancelled {
            if settings.demoTypeUserDriven, !(await waitForUserKey()) { break }
            let res = await emitNextToken(startingAt: cursor, userDriven: settings.demoTypeUserDriven)
            cursor = res.nextIndex
            if res.ended { stoppedAtEnd = true; break }
            if !settings.demoTypeUserDriven {
                let r = Self.typingDelayRangeForTesting(slider: settings.demoTypeSpeed)
                try? await Task.sleep(nanoseconds: UInt64(Int.random(in: r)) * 1_000_000)
            }
        }
        index = (cursor >= text.endIndex && !stoppedAtEnd) ? text.startIndex : cursor
        task = nil
    }

    private func emitNextToken(startingAt cursor: String.Index, userDriven: Bool) async -> (nextIndex: String.Index, ended: Bool) {
        guard let tok = nextToken(startingAt: cursor) else { return (text.index(after: cursor), false) }
        switch tok.value {
        case .text(let s): type(s)
        case .key(let kc): postKey(kc)
        case .pause(let sec): if !userDriven, sec > 0 { try? await Task.sleep(nanoseconds: UInt64(min(sec, 3600)) * 1_000_000_000) }
        case .paste(let s): paste(s)
        case .end: segmentStarts.append(tok.nextIndex); return (tok.nextIndex, true)
        }
        return (tok.nextIndex, false)
    }

    private func nextToken(startingAt cursor: String.Index) -> (value: Token, nextIndex: String.Index)? {
        guard cursor < text.endIndex else { return nil }
        if text[cursor] == "[", let tok = controlToken(startingAt: cursor) { return tok }
        return (.text(String(text[cursor])), text.index(after: cursor))
    }

    private func controlToken(startingAt cursor: String.Index) -> (value: Token, nextIndex: String.Index)? {
        let limit = text.index(cursor, offsetBy: 32, limitedBy: text.endIndex) ?? text.endIndex
        guard let close = text[cursor..<limit].firstIndex(of: "]") else { return nil }
        let after = text.index(after: close)
        let ctrl = String(text[cursor..<after]).lowercased()
        switch ctrl {
        case "[end]": return (.end, after)
        case "[enter]": return (.key(CGKeyCode(kVK_Return)), after)
        case "[up]": return (.key(CGKeyCode(kVK_UpArrow)), after)
        case "[down]": return (.key(CGKeyCode(kVK_DownArrow)), after)
        case "[left]": return (.key(CGKeyCode(kVK_LeftArrow)), after)
        case "[right]": return (.key(CGKeyCode(kVK_RightArrow)), after)
        case "[paste]":
            guard let end = text.range(of: "[/paste]", options: .caseInsensitive, range: after..<text.endIndex) else { return nil }
            return (.paste(String(text[after..<end.lowerBound])), end.upperBound)
        default:
            if ctrl.hasPrefix("[pause:"), ctrl.hasSuffix("]"), let sec = Int(ctrl.dropFirst(7).dropLast()), sec >= 0 {
                return (.pause(min(sec, 3600)), after)
            }
            return nil
        }
    }

    private func loadTextIfNeeded(settings: AppSettings) throws {
        if let clip = NSPasteboard.general.string(forType: .string), clip.hasPrefix(Self.startControl) {
            sourceKey = "clipboard"; sourceModifiedDate = nil
            text = Self.clean(String(clip.dropFirst(Self.startControl.count)))
            index = text.startIndex; segmentStarts = []
            guard !text.isEmpty else { throw DemoTypeError.unrecognizedContent }
            return
        }
        guard !settings.demoTypeFile.isEmpty else { throw DemoTypeError.noFileSpecified }
        let url = URL(fileURLWithPath: settings.demoTypeFile)
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if sourceKey == url.path, sourceModifiedDate == modified, !text.isEmpty { return }
        guard let data = try? Data(contentsOf: url) else { throw DemoTypeError.loadingFailed }
        guard !data.isEmpty, data.count <= Self.maxInputSize else { throw DemoTypeError.fileTooLarge }
        guard let loaded = Self.decode(data) else { throw DemoTypeError.unrecognizedContent }
        let cleaned = Self.clean(loaded); guard !cleaned.isEmpty else { throw DemoTypeError.unrecognizedContent }
        sourceKey = url.path; sourceModifiedDate = modified; text = cleaned; index = text.startIndex; segmentStarts = []
    }

    // MARK: - Testing hooks

    static func decodeForTesting(_ data: Data) -> String? { decode(data) }
    static func cleanForTesting(_ input: String) -> String { clean(input) }

    static func typingDelayRangeForTesting(slider: Int) -> ClosedRange<Int> {
        let speed = (minDelayMs + maxDelayMs) - min(max(slider, minDelayMs), maxDelayMs)
        return max(speed - speed, 1)...max(speed + speed, 1)
    }

    private static func makeTestController(_ input: String) -> DemoTypeController {
        let c = DemoTypeController(settingsStore: UserDefaultsSettingsStore(defaults: UserDefaults(suiteName: "ZoomItMac.DemoTypeController.Test") ?? .standard))
        c.text = clean(input); return c
    }

    private static func toTestToken(_ tok: Token) -> TestToken {
        switch tok {
        case .text(let s): .text(s)
        case .key(let kc): .key(keyNameForTesting(kc))
        case .pause(let s): .pause(s)
        case .end: .end
        case .paste(let s): .paste(s)
        }
    }

    private static func keyNameForTesting(_ kc: CGKeyCode) -> String {
        switch Int(kc) {
        case kVK_Return: "enter"
        case kVK_UpArrow: "up"
        case kVK_DownArrow: "down"
        case kVK_LeftArrow: "left"
        case kVK_RightArrow: "right"
        default: "\(kc)"
        }
    }

    static func tokensForTesting(_ input: String) -> [TestToken] {
        let c = makeTestController(input); var cur = c.text.startIndex, out: [TestToken] = []
        while cur < c.text.endIndex, let tok = c.nextToken(startingAt: cur) { out.append(toTestToken(tok.value)); cur = tok.nextIndex }
        return out
    }

    static func userDrivenStepForTesting(_ input: String, offset: Int) -> UserDrivenStepResult {
        let c = makeTestController(input), bounded = min(max(offset, 0), c.text.count)
        let cur = c.text.index(c.text.startIndex, offsetBy: bounded)
        guard let tok = c.nextToken(startingAt: cur) else { return UserDrivenStepResult(token: nil, ended: false, nextOffset: bounded) }
        return UserDrivenStepResult(token: toTestToken(tok.value), ended: tok.value == .end, nextOffset: c.text.distance(from: c.text.startIndex, to: tok.nextIndex))
    }

    static func completedUserDrivenEntryOffsetForTesting(_ input: String, startOffset: Int) -> Int {
        let c = makeTestController(input)
        var cur = c.text.index(c.text.startIndex, offsetBy: min(max(startOffset, 0), c.text.count)), ended = false
        while cur < c.text.endIndex, let tok = c.nextToken(startingAt: cur) {
            cur = tok.nextIndex; if tok.value == .end { ended = true; break }
        }
        if cur >= c.text.endIndex && !ended { cur = c.text.startIndex }
        return c.text.distance(from: c.text.startIndex, to: cur)
    }

    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        return String(data: data, encoding: .utf8)
    }

    private static func clean(_ input: String) -> String {
        var out = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        out.removeAll { ch in ch != "\n" && ch != "\t" && ch.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control } }
        if out.first == "\n" { out.removeFirst() }
        out = trimNewline(around: "[end]", in: out, trimLeft: true, trimRight: true)
        out = trimNewline(around: "[paste]", in: out, trimLeft: false, trimRight: true)
        out = trimNewline(around: "[/paste]", in: out, trimLeft: true, trimRight: false)
        if let lastEnd = out.range(of: endControl, options: [.backwards, .caseInsensitive]) {
            if out[lastEnd.upperBound...].allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" }) {
                out.removeSubrange(lastEnd.upperBound..<out.endIndex)
            }
        }
        return out
    }

    private static func trimNewline(around control: String, in input: String, trimLeft: Bool, trimRight: Bool) -> String {
        var out = input, searchStart = out.startIndex
        while searchStart < out.endIndex,
              let range = out.range(of: control, options: .caseInsensitive, range: searchStart..<out.endIndex) {
            var startOff = out.distance(from: out.startIndex, to: range.lowerBound)
            let tokLen = out.distance(from: range.lowerBound, to: range.upperBound)
            if trimLeft, startOff > 0 {
                let prev = out.index(before: range.lowerBound)
                if out[prev] == "\n" { out.remove(at: prev); startOff -= 1 }
            }
            let after = out.index(out.startIndex, offsetBy: startOff + tokLen)
            if trimRight, after < out.endIndex, out[after] == "\n" { out.remove(at: after) }
            searchStart = out.index(out.startIndex, offsetBy: startOff + tokLen)
        }
        return out
    }

    private func waitForHotKeyRelease() async {
        let mask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        for _ in 0..<100 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func cancelActiveTask() { task?.cancel(); task = nil; finishWaitingForUserKey(proceed: false) }

    private func waitForUserKey() async -> Bool {
        await withCheckedContinuation { cont in
            userKeyContinuation = cont
            if !installBlockingUserKeyTap() {
                userKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                    Task { @MainActor in self?.finishWaitingForUserKey(proceed: ev.keyCode != UInt16(kVK_Escape)) }
                }
            }
            userKeyTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000); self?.finishWaitingForUserKey(proceed: false)
            }
        }
    }

    private func installBlockingUserKeyTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let c = Unmanaged<DemoTypeController>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated { if let t = c.userEventTap { CGEvent.tapEnable(tap: t, enable: true) } }
                    return Unmanaged.passUnretained(event)
                }
                if event.getIntegerValueField(.eventSourceUserData) == DemoTypeController.injectedEventMarker {
                    return Unmanaged.passUnretained(event)
                }
                let proceed = event.getIntegerValueField(.keyboardEventKeycode) != Int64(kVK_Escape)
                Task { @MainActor in c.finishWaitingForUserKey(proceed: proceed) }
                return nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        userEventTap = tap; userEventSource = src; return true
    }

    private func finishWaitingForUserKey(proceed: Bool) {
        userKeyTimeoutTask?.cancel(); userKeyTimeoutTask = nil
        if let m = userKeyMonitor { NSEvent.removeMonitor(m); userKeyMonitor = nil }
        if let t = userEventTap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = userEventSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes); userEventSource = nil }
        userEventTap = nil
        let cont = userKeyContinuation; userKeyContinuation = nil; cont?.resume(returning: proceed)
    }

    private func type(_ string: String) {
        let units = Array(string.utf16); guard !units.isEmpty else { return }
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            units.withUnsafeBufferPointer { ev?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            ev?.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventMarker)
            ev?.post(tap: .cghidEventTap)
        }
    }

    private func postKey(_ kc: CGKeyCode, flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: kc, keyDown: down)
            if !flags.isEmpty { ev?.flags = flags }
            ev?.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventMarker)
            ev?.post(tap: .cghidEventTap)
        }
    }

    private func paste(_ string: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(string, forType: .string)
        postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }
}
#endif
