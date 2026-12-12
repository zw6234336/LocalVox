import Cocoa
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "KeyMonitor")

enum RecordingTriggerPolicy {
    static let tapToLockThreshold: TimeInterval = 0.40
    static let silentTapLockWindow: TimeInterval = 0.80
    static let releaseDebounceInterval: TimeInterval = 0.16

    enum ReleaseAction: Equatable {
        case ignore
        case lockHandsFree
        case stopRecording
    }

    static func releaseAction(
        holdDuration: TimeInterval,
        hasDetectedVoice: Bool = true,
        sessionLockedHandsFree: Bool,
        explicitHandsFreeMode: Bool
    ) -> ReleaseAction {
        if explicitHandsFreeMode || sessionLockedHandsFree {
            return .ignore
        }
        if holdDuration < tapToLockThreshold {
            return .lockHandsFree
        }
        if !hasDetectedVoice && holdDuration < silentTapLockWindow {
            return .lockHandsFree
        }
        return .stopRecording
    }
}

final class KeyMonitor {
    struct Trigger: RawRepresentable, Hashable {
        static let preferenceKey = "hotkeyTrigger"

        private enum Kind: Hashable {
            case modifier
            case key
        }

        private let kind: Kind
        fileprivate let keyCode: Int64
        private let name: String
        fileprivate let cgFlag: CGEventFlags?
        fileprivate let nsFlag: NSEvent.ModifierFlags?

        static let function = Trigger(
            kind: .modifier,
            keyCode: 63, // kVK_Function
            name: "Fn",
            cgFlag: .maskSecondaryFn,
            nsFlag: .function
        )
        static let rightOption = Trigger(
            kind: .modifier,
            keyCode: 61, // kVK_RightOption
            name: "Right Option",
            cgFlag: .maskAlternate,
            nsFlag: .option
        )
        static let presets = [function, rightOption]
        static let defaultTrigger = function

        private init(
            kind: Kind,
            keyCode: Int64,
            name: String,
            cgFlag: CGEventFlags? = nil,
            nsFlag: NSEvent.ModifierFlags? = nil
        ) {
            self.kind = kind
            self.keyCode = keyCode
            self.name = name
            self.cgFlag = cgFlag
            self.nsFlag = nsFlag
        }

        init?(rawValue: String) {
            switch rawValue {
            case "function":
                self = .function
            case "rightOption":
                self = .rightOption
            default:
                guard rawValue.hasPrefix("key:"),
                      let keyCode = Int64(rawValue.dropFirst(4)),
                      keyCode >= 0 else {
                    return nil
                }
                self = Trigger(kind: .key, keyCode: keyCode, name: Self.name(for: keyCode))
            }
        }

        var rawValue: String {
            switch (kind, keyCode) {
            case (.modifier, 63): return "function"
            case (.modifier, 61): return "rightOption"
            default: return "key:\(keyCode)"
            }
        }

        var displayName: String {
            switch (kind, keyCode) {
            case (.modifier, 63):
                return "Fn"
            case (.modifier, 61):
                return L10n.tr("hotkey.right_option")
            default:
                return Self.name(for: keyCode)
            }
        }

        fileprivate var isModifier: Bool { kind == .modifier }

        // RawRepresentable supplies a generic equality overload based on rawValue.
        // This type's rawValue itself needs to identify the trigger, so relying on
        // that overload causes infinite recursion and eventually a stack overflow.
        static func == (lhs: Trigger, rhs: Trigger) -> Bool {
            lhs.kind == rhs.kind && lhs.keyCode == rhs.keyCode
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(kind)
            hasher.combine(keyCode)
        }

        static func capture(from event: NSEvent) -> Trigger? {
            let keyCode = Int64(event.keyCode)
            if event.type == .flagsChanged {
                if keyCode == function.keyCode { return .function }
                if keyCode == rightOption.keyCode { return .rightOption }
                return nil
            }

            guard event.type == .keyDown else { return nil }
            return Trigger(kind: .key, keyCode: keyCode, name: name(for: keyCode))
        }

        private static func name(for keyCode: Int64) -> String {
            let names: [Int64: String] = [
                0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
                11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
                20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
                29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L",
                38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
                47: ".", 48: "Tab", 49: L10n.tr("hotkey.space"), 50: "`", 51: "Delete", 53: "Esc",
                96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 109: "F10",
                111: "F12", 118: "F4", 120: "F2", 122: "F1"
            ]
            return names[keyCode] ?? L10n.fmt("hotkey.key_numbered", keyCode)
        }
    }

    var onTriggerDown: (() -> Void)?
    var onTriggerUp: ((TimeInterval) -> Void)?
    var onCancelPressed: (() -> Void)?
    var isRecordingActive = false
    var releaseDebounceInterval: TimeInterval = RecordingTriggerPolicy.releaseDebounceInterval
    var trigger: Trigger = .defaultTrigger {
        didSet {
            cancelPendingRelease()
            triggerIsDown = false
            triggerPressedAt = nil
        }
    }
    var isSuspended = false {
        didSet {
            cancelPendingRelease()
            triggerIsDown = false
            triggerPressedAt = nil
        }
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var triggerIsDown = false
    private var triggerPressedAt: TimeInterval?
    private var pendingReleaseWorkItem: DispatchWorkItem?
    private var globalMonitor: Any?
    private var usingEventTap = false

    deinit {
        stop()
    }

    func start() {
        // Try CGEvent tap first (requires Accessibility permission)
        if tryStartEventTap() {
            usingEventTap = true
            logger.info("Using CGEvent tap for Fn monitoring.")
            return
        }

        // Fallback: NSEvent global monitor (requires Input Monitoring but more forgiving)
        logger.info("CGEvent tap unavailable, falling back to NSEvent global monitor.")
        startGlobalMonitor()
    }

    func stop() {
        cancelPendingRelease()
        stopEventTap()
        stopGlobalMonitor()
        triggerIsDown = false
        triggerPressedAt = nil
    }

    // MARK: - CGEvent Tap

    private func tryStartEventTap() -> Bool {
        let eventTypes: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let eventMask = eventTypes.reduce(CGEventMask()) { mask, type in
            mask | (1 << type.rawValue)
        }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let monitor = Unmanaged<KeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleCGEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopEventTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            logger.warning("[KEY_TAP_DISABLED] reason=\(type.rawValue, privacy: .public) re-enabling event tap")
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard !isSuspended else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if isRecordingActive && type == .keyDown && keyCode == 53 && trigger.keyCode != 53 {
            cancelPendingRelease()
            triggerIsDown = false
            triggerPressedAt = nil
            DispatchQueue.main.async { [weak self] in
                self?.onCancelPressed?()
            }
            return nil
        }

        guard keyCode == trigger.keyCode else {
            return Unmanaged.passUnretained(event)
        }

        guard let triggerDown = triggerState(for: type, flags: event.flags) else {
            return Unmanaged.passUnretained(event)
        }
        let eventTime = event.timestamp > 0
            ? TimeInterval(event.timestamp) / 1_000_000_000.0
            : ProcessInfo.processInfo.systemUptime
        processTriggerState(triggerDown, now: eventTime)
        return nil // suppress the configured trigger's default system behavior
    }

    // MARK: - NSEvent Global Monitor (Fallback)

    private func startGlobalMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            self?.handleNSEvent(event)
        }
    }

    private func stopGlobalMonitor() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
    }

    private func handleNSEvent(_ event: NSEvent) {
        guard !isSuspended else { return }
        if isRecordingActive && event.type == .keyDown && Int64(event.keyCode) == 53 && trigger.keyCode != 53 {
            cancelPendingRelease()
            triggerIsDown = false
            triggerPressedAt = nil
            DispatchQueue.main.async { [weak self] in
                self?.onCancelPressed?()
            }
            return
        }
        guard Int64(event.keyCode) == trigger.keyCode,
              let triggerDown = triggerState(for: event.type, flags: event.modifierFlags) else {
            return
        }
        let eventTime = event.timestamp > 0
            ? event.timestamp
            : ProcessInfo.processInfo.systemUptime
        processTriggerState(triggerDown, now: eventTime)
    }

    private func triggerState(for eventType: CGEventType, flags: CGEventFlags) -> Bool? {
        if trigger.isModifier {
            guard eventType == .flagsChanged, let flag = trigger.cgFlag else { return nil }
            return flags.contains(flag)
        }
        if eventType == .keyDown { return true }
        if eventType == .keyUp { return false }
        return nil
    }

    private func triggerState(for eventType: NSEvent.EventType, flags: NSEvent.ModifierFlags) -> Bool? {
        if trigger.isModifier {
            guard eventType == .flagsChanged, let flag = trigger.nsFlag else { return nil }
            return flags.contains(flag)
        }
        if eventType == .keyDown { return true }
        if eventType == .keyUp { return false }
        return nil
    }

    private func cancelPendingRelease() {
        pendingReleaseWorkItem?.cancel()
        pendingReleaseWorkItem = nil
    }

    func processTriggerState(_ triggerDown: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if triggerDown {
            if let pending = pendingReleaseWorkItem {
                pending.cancel()
                pendingReleaseWorkItem = nil
                logger.info("[KEY_RELEASE_BOUNCE_CANCELLED] Resuming continuous hold without cutting recording")
                return
            }
            guard !triggerIsDown else { return }
            triggerIsDown = true
            triggerPressedAt = now
            logger.info("[KEY_TRIGGER_DOWN]")
            onTriggerDown?()
            return
        }

        guard triggerIsDown else { return }
        let holdDuration = max(0, now - (triggerPressedAt ?? now))
        if holdDuration < RecordingTriggerPolicy.tapToLockThreshold || releaseDebounceInterval <= 0 {
            cancelPendingRelease()
            triggerIsDown = false
            triggerPressedAt = nil
            logger.info("[KEY_TRIGGER_UP] immediate=true holdDuration=\(holdDuration, privacy: .public)")
            onTriggerUp?(holdDuration)
            return
        }

        cancelPendingRelease()
        var workItem: DispatchWorkItem?
        let scheduled = DispatchWorkItem { [weak self] in
            guard let self, let current = workItem, !current.isCancelled else { return }
            self.pendingReleaseWorkItem = nil
            self.triggerIsDown = false
            self.triggerPressedAt = nil
            logger.info("[KEY_TRIGGER_UP] immediate=false holdDuration=\(holdDuration, privacy: .public)")
            self.onTriggerUp?(holdDuration)
        }
        workItem = scheduled
        pendingReleaseWorkItem = scheduled
        DispatchQueue.main.asyncAfter(deadline: .now() + releaseDebounceInterval, execute: scheduled)
    }

    /// Attempt to upgrade from NSEvent monitor to CGEvent tap
    /// (call periodically after user grants Accessibility permission)
    @discardableResult
    func tryUpgradeToEventTap() -> Bool {
        if usingEventTap { return true }
        if tryStartEventTap() {
            stopGlobalMonitor()
            usingEventTap = true
            logger.info("Upgraded to CGEvent tap for Fn monitoring.")
            return true
        }
        return false
    }
}
