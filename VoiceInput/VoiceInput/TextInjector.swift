import Cocoa
import Carbon.HIToolbox
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "TextInjector")

enum TextInjectionStrategy: String, Equatable {
    case accessibility
    case pasteboard

    // A successful AX attribute write only means the target accepted the request;
    // it does not guarantee that a web-backed editor has rendered it. Cmd+V is
    // the common integration path used by native, browser and Electron editors.
    static let automaticDefault: TextInjectionStrategy = .pasteboard

    var displayName: String {
        switch self {
        case .accessibility:
            return L10n.tr("injector.strategy.accessibility")
        case .pasteboard:
            return L10n.tr("injector.strategy.pasteboard")
        }
    }
}

struct TextInjectionStrategyStore {
    private static let keyPrefix = "textInjectionStrategy."

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func preferredStrategy(for bundleIdentifier: String?) -> TextInjectionStrategy? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        guard let rawValue = defaults.string(forKey: key(for: bundleIdentifier)) else { return nil }
        return TextInjectionStrategy(rawValue: rawValue)
    }

    func remember(_ strategy: TextInjectionStrategy, for bundleIdentifier: String?) {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return }
        defaults.set(strategy.rawValue, forKey: key(for: bundleIdentifier))
    }

    func resetAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func key(for bundleIdentifier: String) -> String {
        Self.keyPrefix + bundleIdentifier
    }
}

@MainActor
final class TextInjector {

    enum InjectionResult: Equatable {
        case success
        case cancelled
        case permissionDenied
        case targetChanged
        case pasteboardFailure

        var diagnosticName: String {
            switch self {
            case .success: return "success"
            case .cancelled: return "cancelled"
            case .permissionDenied: return "permission_denied"
            case .targetChanged: return "target_changed"
            case .pasteboardFailure: return "pasteboard_failure"
            }
        }

        var localizedDiagnosticName: String {
            switch self {
            case .success: return L10n.tr("injector.result.success")
            case .cancelled: return L10n.tr("injector.result.cancelled")
            case .permissionDenied: return L10n.tr("injector.result.permission_denied")
            case .targetChanged: return L10n.tr("injector.result.target_changed")
            case .pasteboardFailure: return L10n.tr("injector.result.pasteboard_failure")
            }
        }
    }

    struct TargetSnapshot: Equatable {
        let processIdentifier: pid_t
        let bundleIdentifier: String?
        let localizedName: String?
    }

    struct InjectionDiagnostic: Equatable {
        let targetDisplayName: String
        let strategy: TextInjectionStrategy?
        let result: InjectionResult
        let elapsedMilliseconds: Int
    }

    private let strategyStore: TextInjectionStrategyStore
    private let pasteboardPreserver = PasteboardPreserver(pasteboard: .general)
    private(set) var lastDiagnostic: InjectionDiagnostic?

    init(defaults: UserDefaults = .standard) {
        strategyStore = TextInjectionStrategyStore(defaults: defaults)
    }

    func flushPendingClipboardRestoreIfNeeded() {
        pasteboardPreserver.flushPendingRestoreIfUnchanged()
    }

    func resetStoredStrategies() {
        strategyStore.resetAll()
        lastDiagnostic = nil
    }

    func captureTarget() -> TargetSnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return TargetSnapshot(
            processIdentifier: app.processIdentifier,
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName
        )
    }

    @discardableResult
    func inject(_ text: String, expectedTarget: TargetSnapshot? = nil) async -> InjectionResult {
        let targetSnapshot = expectedTarget ?? captureTarget()
        let startedAt = ProcessInfo.processInfo.systemUptime
        var result: InjectionResult = .cancelled
        var strategy: TextInjectionStrategy?

        defer {
            recordDiagnostic(
                target: targetSnapshot,
                strategy: strategy,
                result: result,
                startedAt: startedAt
            )
        }

        guard !Task.isCancelled else {
            return result
        }

        guard AXIsProcessTrusted() else {
            logger.warning("Injection aborted because Accessibility permission is unavailable.")
            result = .permissionDenied
            return result
        }

        // Remember the frontmost app BEFORE we do anything.
        guard isCurrentTarget(targetSnapshot) else {
            logger.warning("Injection aborted because the frontmost app changed.")
            result = .targetChanged
            return result
        }

        // Do not write kAXSelectedTextAttribute directly. Web-backed inputs can
        // report an AX success while dropping or failing to render the text. This
        // used to be remembered per app, making the false-positive persistent.
        // Always use the native paste path and overwrite any legacy record after
        // a successful insertion.
        let rememberedStrategy = strategyStore.preferredStrategy(for: targetSnapshot?.bundleIdentifier)
        if rememberedStrategy == .accessibility {
            logger.notice("Ignoring legacy accessibility injection preference; using pasteboard.")
        }
        strategy = .automaticDefault
        let pasteboard = NSPasteboard.general

        // Check if current input source is CJK IME
        let originalSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let needsSwitch = isCJKInputSource(originalSource)

        if needsSwitch {
            logger.debug("CJK input source detected, switching to ASCII.")
            switchToASCIIInput()
            guard await waitUnlessCancelled(nanoseconds: 30_000_000) else {
                restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
                result = .cancelled
                return result
            }
        }

        guard isCurrentTarget(targetSnapshot) else {
            logger.warning("Injection aborted after input-source switch because the target app changed.")
            restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
            result = .targetChanged
            return result
        }

        guard let written = pasteboardPreserver.writeTransientText(text) else {
            logger.error("Failed to set pasteboard content")
            restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
            result = .pasteboardFailure
            return result
        }
        let previousPasteboard = written.snapshot
        var injectedChangeCount = written.changeCount

        // Verify the content is what we expect
        if let currentContent = pasteboard.string(forType: .string), currentContent != text {
            logger.warning("Pasteboard content mismatch, forcing update...")
            if let rewrittenChangeCount = pasteboardPreserver.forceRewriteTransientText(text) {
                injectedChangeCount = rewrittenChangeCount
            }
            guard await waitUnlessCancelled(nanoseconds: 30_000_000) else {
                pasteboardPreserver.restoreImmediately(previousPasteboard, expectedChangeCount: injectedChangeCount)
                restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
                result = .cancelled
                return result
            }
        }

        // Wait for pasteboard to be ready
        guard await waitUnlessCancelled(nanoseconds: 20_000_000) else {
            pasteboardPreserver.restoreImmediately(previousPasteboard, expectedChangeCount: injectedChangeCount)
            restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
            result = .cancelled
            return result
        }

        guard isCurrentTarget(targetSnapshot) else {
            logger.warning("Injection aborted before paste because the target app changed.")
            pasteboardPreserver.restoreImmediately(previousPasteboard, expectedChangeCount: injectedChangeCount)
            restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
            result = .targetChanged
            return result
        }

        // Simulate Cmd+V
        simulatePaste()

        // Allow the target editor to consume the transient pasteboard item before
        // restoring the input source and scheduling restoration of the user's original
        // clipboard contents (if still unchanged).
        let pasteboardDelayCompleted = await waitUnlessCancelled(
            nanoseconds: pasteboardDispatchDelay(for: targetSnapshot)
        )
        let wasCancelledAfterPaste = !pasteboardDelayCompleted

        let targetChangedAfterPaste = !isCurrentTarget(targetSnapshot)
        if targetChangedAfterPaste {
            logger.warning("Target changed after paste event was posted.")
        }

        // Restore input source
        restoreInputSourceIfNeeded(needsSwitch: needsSwitch, originalSource: originalSource)
        if wasCancelledAfterPaste {
            result = .cancelled
            return result
        }
        result = targetChangedAfterPaste ? .targetChanged : .success
        if result == .success {
            strategyStore.remember(.pasteboard, for: targetSnapshot?.bundleIdentifier)
            pasteboardPreserver.scheduleRestore(
                previousPasteboard,
                expectedChangeCount: injectedChangeCount,
                afterNanoseconds: pasteboardRestoreDelay(for: targetSnapshot)
            )
        }
        return result
    }

    private func recordDiagnostic(
        target: TargetSnapshot?,
        strategy: TextInjectionStrategy?,
        result: InjectionResult,
        startedAt: TimeInterval
    ) {
        let elapsedMilliseconds = max(0, Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))
        let targetName = target?.localizedName ?? target?.bundleIdentifier ?? L10n.tr("injector.target_uncaptured")
        let diagnostic = InjectionDiagnostic(
            targetDisplayName: targetName,
            strategy: strategy,
            result: result,
            elapsedMilliseconds: elapsedMilliseconds
        )
        lastDiagnostic = diagnostic

        logger.info(
            "[TEXT_INJECTION_FINISHED] method=\(strategy?.rawValue ?? "none", privacy: .public) result=\(result.diagnosticName, privacy: .public) elapsedMs=\(elapsedMilliseconds, privacy: .public) target=\(targetName, privacy: .private)"
        )
    }

    private func waitUnlessCancelled(nanoseconds: UInt64) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func isCurrentTarget(_ snapshot: TargetSnapshot?) -> Bool {
        guard let snapshot else { return true }
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        guard app.processIdentifier == snapshot.processIdentifier,
              app.bundleIdentifier == snapshot.bundleIdentifier else {
            return false
        }

        // A CGWindow number identifies a window, not its focused text responder.
        // Browsers, Electron apps and document apps regularly recreate auxiliary
        // windows while an editor remains focused, producing false negatives here.
        // Keeping the process check protects against pasting into another app while
        // allowing the active editor in the original app to receive Cmd+V.
        return true
    }

    private func isSlowPasteTarget(_ snapshot: TargetSnapshot?) -> Bool {
        let bundleID = snapshot?.bundleIdentifier?.lowercased() ?? ""
        let appName = snapshot?.localizedName?.lowercased() ?? ""

        let slowBundleFragments = [
            "electron",
            "chrome",
            "safari",
            "firefox",
            "arc",
            "todesktop",
            "vscode",
            "cursor",
            "antigravity",
            "wechat",
            "xinwechat",
            "gemini",
            "feishu",
            "lark",
            "dingtalk",
            "wps",
            "slack",
            "discord",
            "notion",
            "obsidian",
            "rdc",
            "remotedesktop",
            "screensharing",
            "teamviewer",
            "anydesk"
        ]
        let slowNameFragments = [
            "code",
            "chrome",
            "safari",
            "firefox",
            "arc",
            "cursor",
            "antigravity",
            "wechat",
            "微信",
            "gemini",
            "feishu",
            "lark",
            "dingtalk",
            "wps",
            "slack",
            "discord",
            "notion",
            "obsidian",
            "remote desktop",
            "screen sharing",
            "teamviewer",
            "anydesk"
        ]

        return slowBundleFragments.contains(where: { bundleID.contains($0) }) ||
            slowNameFragments.contains(where: { appName.contains($0) })
    }

    private func pasteboardDispatchDelay(for snapshot: TargetSnapshot?) -> UInt64 {
        isSlowPasteTarget(snapshot) ? 300_000_000 : 140_000_000
    }

    private func pasteboardRestoreDelay(for snapshot: TargetSnapshot?) -> UInt64 {
        isSlowPasteTarget(snapshot) ? 600_000_000 : 350_000_000
    }

    private func restoreInputSourceIfNeeded(needsSwitch: Bool, originalSource: TISInputSource?) {
        if needsSwitch, let original = originalSource {
            TISSelectInputSource(original)
        }
    }

    // MARK: - Input Source

    private func isCJKInputSource(_ source: TISInputSource?) -> Bool {
        guard let source = source else { return false }

        if let asciiCapable = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) {
            let val = Unmanaged<CFBoolean>.fromOpaque(asciiCapable).takeUnretainedValue()
            if !CFBooleanGetValue(val) {
                return true
            }
        }

        if let sourceType = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) {
            let typeStr = Unmanaged<CFString>.fromOpaque(sourceType).takeUnretainedValue() as String
            if typeStr == (kTISTypeKeyboardInputMode as String) {
                return true
            }
        }

        if let sourceID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
            let idStr = Unmanaged<CFString>.fromOpaque(sourceID).takeUnretainedValue() as String
            if idStr.contains("inputmethod") {
                return true
            }
        }

        return false
    }

    private func switchToASCIIInput() {
        if let asciiSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            TISSelectInputSource(asciiSource)
        }
    }

    // MARK: - Paste Simulation

    private func simulatePaste() {
        let source = CGEventSource(stateID: .hidSystemState)

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true) // V = 9
        keyDown?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        keyUp?.flags = .maskCommand
        keyUp?.post(tap: .cghidEventTap)
    }
}

struct PasteboardSnapshot: Equatable {
    struct Representation: Equatable {
        let type: NSPasteboard.PasteboardType
        let data: Data
    }

    struct Item: Equatable {
        let representations: [Representation]
    }

    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    static let maxRepresentationBytes = 25 * 1_024 * 1_024

    let items: [Item]

    static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let capturedItems: [Item] = (pasteboard.pasteboardItems ?? []).compactMap { item in
            let representations: [Representation] = item.types.compactMap { type in
                guard type != transientType, type != autoGeneratedType else { return nil }
                let resolvedData = item.data(forType: type) ?? item.string(forType: type)?.data(using: .utf8)
                guard let data = resolvedData,
                      !data.isEmpty,
                      data.count <= maxRepresentationBytes else {
                    return nil
                }
                return Representation(type: type, data: data)
            }
            guard !representations.isEmpty else { return nil }
            return Item(representations: representations)
        }
        return PasteboardSnapshot(items: capturedItems)
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }

        let materializedItems: [NSPasteboardItem] = items.map { snapshotItem in
            let item = NSPasteboardItem()
            for representation in snapshotItem.representations {
                item.setData(representation.data, forType: representation.type)
            }
            return item
        }
        pasteboard.writeObjects(materializedItems)
    }
}

@MainActor
final class PasteboardPreserver {
    private let pasteboard: NSPasteboard
    private var pending: (snapshot: PasteboardSnapshot, expectedChangeCount: Int, task: Task<Void, Never>)?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    deinit {
        pending?.task.cancel()
    }

    func flushPendingRestoreIfUnchanged() {
        guard let active = pending else { return }
        active.task.cancel()
        pending = nil
        if pasteboard.changeCount == active.expectedChangeCount {
            active.snapshot.restore(to: pasteboard)
        }
    }

    func writeTransientText(_ text: String) -> (snapshot: PasteboardSnapshot, changeCount: Int)? {
        let baseSnapshot: PasteboardSnapshot
        if let active = pending {
            active.task.cancel()
            pending = nil
            if pasteboard.changeCount == active.expectedChangeCount {
                baseSnapshot = active.snapshot
            } else {
                baseSnapshot = PasteboardSnapshot.capture(from: pasteboard)
            }
        } else {
            baseSnapshot = PasteboardSnapshot.capture(from: pasteboard)
        }

        guard writeTransientItem(text) else { return nil }
        return (baseSnapshot, pasteboard.changeCount)
    }

    func forceRewriteTransientText(_ text: String) -> Int? {
        guard writeTransientItem(text) else { return nil }
        return pasteboard.changeCount
    }

    func restoreImmediately(_ snapshot: PasteboardSnapshot, expectedChangeCount: Int) {
        pending?.task.cancel()
        pending = nil
        if pasteboard.changeCount == expectedChangeCount {
            snapshot.restore(to: pasteboard)
        }
    }

    func scheduleRestore(
        _ snapshot: PasteboardSnapshot,
        expectedChangeCount: Int,
        afterNanoseconds delay: UInt64
    ) {
        pending?.task.cancel()
        pending = nil

        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            if self.pending?.expectedChangeCount == expectedChangeCount {
                self.pending = nil
            }
            guard self.pasteboard.changeCount == expectedChangeCount else {
                logger.debug("[CLIPBOARD_RESTORE_SKIPPED] Pasteboard changed since injection.")
                return
            }
            snapshot.restore(to: self.pasteboard)
            logger.info("[CLIPBOARD_RESTORED] Restored pre-dictation pasteboard contents.")
        }
        pending = (snapshot: snapshot, expectedChangeCount: expectedChangeCount, task: task)
    }

    private func writeTransientItem(_ text: String) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        item.setData(Data(), forType: PasteboardSnapshot.transientType)
        item.setData(Data(), forType: PasteboardSnapshot.autoGeneratedType)
        return pasteboard.writeObjects([item])
    }
}
