import Cocoa
import AVFoundation
import Speech
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "App")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    // MARK: - Services
    private let keyMonitor = KeyMonitor()
    private let audioEngine = AudioEngine()
    private let speechRecognizer = SpeechRecognizer()
    private let floatingPanel = FloatingPanel()
    private let textInjector = TextInjector()
    private let llmRefiner = LLMRefiner()
    private let asrService = ASRService()
    private let postEditObserver = PostInjectionEditObserver()

    // MARK: - UI
    private var statusItem: NSStatusItem!
    private var settingsWindowController: SettingsWindowController?
    private var historyWindowController: HistoryWindowController?
    private var snippetWindowController: SnippetWindowController?
    private var learningWindowController: LearningWindowController?
    private var isStatusItemRecording = false

    // MARK: - State
    private enum SessionState {
        case idle, recording, finalizing, refining, injecting, result
    }
    private var state: SessionState = .idle
    private var sessionID = UUID()
    private var sessionTask: Task<Void, Never>?
    private var appleFinalizeTask: Task<String, Never>?
    private var appleFinalizedText: String?
    private var sessionHasAppleRecognizer = false
    private var sessionTarget: TextInjector.TargetSnapshot?
    private var sessionWritingProfile = WritingProfile.defaultProfile
    private static let debouncedReleasePostRollNanoseconds: UInt64 = 40_000_000
    private static let recordingPostRollNanoseconds: UInt64 = 180_000_000
    private static let appleArbitrationWindowNanoseconds: UInt64 = 250_000_000
    // Let AppKit finish handing interaction back from the transient HUD before
    // posting Cmd+V. Injecting on the very next run-loop turn is noticeably
    // unreliable in browsers and Electron editors.
    private static let inputTargetStabilizationNanoseconds: UInt64 = 100_000_000
    private var pipelineStartedAt: TimeInterval = 0
    private var keyReleasedAt: TimeInterval = 0
    private var pipelineStageDurations: [String: Int] = [:]

    private enum RecognitionMode: String, CaseIterable {
        case local
        case balanced
        case cloud

        var displayName: String {
            switch self {
            case .local: return L10n.tr("recognition.mode.local")
            case .balanced: return L10n.tr("recognition.mode.balanced")
            case .cloud: return L10n.tr("recognition.mode.cloud")
            }
        }
    }

    private var statusToastTask: Task<Void, Never>?
    private lazy var statusMenu: NSMenu = {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }()
    private static let languageKey = "selectedLanguage"
    private static let defaultLanguage = "zh-CN"
    private static let languages: [(id: String, name: String)] = [
        ("zh-CN", "简体中文"),
        ("zh-TW", "繁體中文"),
        ("en-US", "English"),
        ("ja-JP", "日本語"),
        ("ko-KR", "한국어"),
    ]

    private var hotkeyTrigger: KeyMonitor.Trigger {
        get {
            let rawValue = UserDefaults.standard.string(forKey: KeyMonitor.Trigger.preferenceKey)
            return rawValue.flatMap(KeyMonitor.Trigger.init(rawValue:)) ?? .defaultTrigger
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: KeyMonitor.Trigger.preferenceKey)
            keyMonitor.trigger = newValue
            rebuildMenu()
        }
    }

    private static let recognitionModeKey = "recognitionMode"
    private var recognitionMode: RecognitionMode {
        get {
            let rawValue = UserDefaults.standard.string(forKey: Self.recognitionModeKey)
            return rawValue.flatMap(RecognitionMode.init(rawValue:)) ?? .cloud
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.recognitionModeKey)
            rebuildMenu()
        }
    }

    private static let disableAppleSpeechPreviewKey = "disableAppleSpeechPreview"
    private var disableAppleSpeechPreview: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.disableAppleSpeechPreviewKey) != nil else { return true }
            return defaults.bool(forKey: Self.disableAppleSpeechPreviewKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.disableAppleSpeechPreviewKey)
            rebuildMenu()
        }
    }

    private static let handsFreeModeKey = "handsFreeMode"
    private var handsFreeMode: Bool {
        get { UserDefaults.standard.bool(forKey: Self.handsFreeModeKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.handsFreeModeKey)
            rebuildMenu()
        }
    }

    private var selectedLanguage: String {
        get { UserDefaults.standard.string(forKey: Self.languageKey) ?? Self.defaultLanguage }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.languageKey)
            rebuildMenu()
        }
    }

    private var writingProfile: WritingProfile {
        get { WritingProfile.load() }
        set {
            newValue.save()
            rebuildMenu()
        }
    }

    // MARK: - LLM
    private static let llmEnabledKey = "llmEnabled"
    private var llmEnabled: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.llmEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.llmEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.llmEnabledKey)
            rebuildMenu()
        }
    }

    private static let llmAutoRefineKey = "llmAutoRefine"
    private var llmAutoRefine: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.llmAutoRefineKey) != nil else { return true }
            return defaults.bool(forKey: Self.llmAutoRefineKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.llmAutoRefineKey)
            rebuildMenu()
        }
    }

    private static let postEditAutoEvolveKey = "postEditAutoEvolveEnabled"
    private var postEditAutoEvolveEnabled: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.postEditAutoEvolveKey) != nil else { return true }
            return defaults.bool(forKey: Self.postEditAutoEvolveKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.postEditAutoEvolveKey)
            rebuildMenu()
        }
    }

    private static let conversationContextEnabledKey = "llmConversationContextEnabled"
    private var conversationContextEnabled: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.conversationContextEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.conversationContextEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.conversationContextEnabledKey)
            rebuildMenu()
        }
    }

    private static let llmClipboardContextEnabledKey = "llmClipboardContextEnabled"
    private var llmClipboardContextEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.llmClipboardContextEnabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.llmClipboardContextEnabledKey)
            rebuildMenu()
        }
    }

    private static let historyEnabledKey = "historyEnabled"
    private var historyEnabled: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.historyEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.historyEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.historyEnabledKey)
            rebuildMenu()
        }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The unit-test bundle uses the app as its host. Keep tests deterministic and
        // avoid requesting permissions or installing a global event tap in that host.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        if UserDefaults.standard.object(forKey: Self.languageKey) == nil {
            UserDefaults.standard.set(Self.defaultLanguage, forKey: Self.languageKey)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interfaceLanguageDidChange),
            name: .appInterfaceLanguageDidChange,
            object: nil
        )

        setupAppMenu()
        setupStatusItem()
        requestPermissions()
        keyMonitor.trigger = hotkeyTrigger
        startKeyMonitor()

        // Pre-heat audio and speech recognition to reduce first-recording latency
        audioEngine.warmup()
        if SpeechPrivacyPolicy.shouldStartAppleSpeech(
            isExternalPrimaryMode: recognitionMode == .cloud,
            hasExternalASRConfig: ASRConfig.load() != nil,
            disableAppleSpeechPreview: disableAppleSpeechPreview
        ) {
            speechRecognizer.prewarm(localeIdentifier: selectedLanguage)
        }

        // Run as menu bar accessory app (no dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Prompt accessibility on first launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.checkAccessibilityPermission()
        }
    }

    private func checkAccessibilityPermission() {
        let trusted = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        )
        if !trusted {
            logger.info("Accessibility permission not yet granted.")
            let alert = NSAlert()
            alert.messageText = L10n.tr("accessibility.alert.title")
            alert.informativeText = L10n.tr("accessibility.alert.message")
            alert.alertStyle = .informational
            alert.addButton(withTitle: L10n.tr("accessibility.alert.open_settings"))
            alert.addButton(withTitle: L10n.tr("accessibility.alert.later"))
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        }
    }

    // MARK: - App Menu (Dock)

    private func setupAppMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: L10n.tr("appmenu.about"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L10n.tr("appmenu.settings"), action: #selector(openLLMSettings(_:)), keyEquivalent: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L10n.tr("appmenu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Status Item

    private func setupStatusItem() {
        // Icon-only status items need a stable square hit target. `variableLength` can
        // collapse too far after the title is cleared, especially on newer macOS releases.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = statusMenu
        updateStatusBarIcon(recording: false)
        rebuildMenu()
    }

    private func statusBarActivityText(recording: Bool) -> String {
        if recording {
            return (handsFreeMode || sessionLockedHandsFree)
                ? L10n.fmt("statusbar.activity.handsfree_listening", hotkeyTrigger.displayName)
                : L10n.tr("statusbar.activity.hold_listening")
        }
        return handsFreeMode
            ? L10n.fmt("statusbar.activity.handsfree_idle", hotkeyTrigger.displayName)
            : L10n.fmt("statusbar.activity.hold_idle", hotkeyTrigger.displayName)
    }

    private func updateStatusBarTooltip(recording: Bool) {
        let activityText = statusBarActivityText(recording: recording)
        statusItem?.button?.toolTip = L10n.fmt("statusbar.tooltip", activityText)
        statusItem?.button?.setAccessibilityLabel(L10n.fmt("statusbar.accessibility", activityText))
    }

    private func updateStatusBarIcon(recording: Bool) {
        guard let button = statusItem.button else { return }
        isStatusItemRecording = recording

        let iconName = recording ? "StatusBarIconRecording" : "StatusBarIcon"
        let fallbackSymbol = recording ? "waveform" : "mic"
        let icon = NSImage(named: iconName)
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: "LocalVox")
        icon?.isTemplate = true
        icon?.size = NSSize(width: 18, height: 18)
        button.image = icon
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.title = ""

        updateStatusBarTooltip(recording: recording)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        populateMenu(menu)
    }

    private func rebuildMenu() {
        updateStatusBarTooltip(recording: isStatusItemRecording)
        populateMenu(statusMenu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let activityText = statusBarActivityText(recording: isStatusItemRecording)

        let titleItem = NSMenuItem(title: L10n.tr("common.app_name"), action: nil, keyEquivalent: "")
        titleItem.image = NSImage(named: isStatusItemRecording ? "StatusBarIconRecording" : "StatusBarIcon")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let usageItem = NSMenuItem(title: isStatusItemRecording ? L10n.tr("menu.status.listening") : L10n.fmt("menu.status.ready", activityText), action: nil, keyEquivalent: "")
        usageItem.isEnabled = false
        menu.addItem(usageItem)
        menu.addItem(.separator())

        // Language submenu
        let currentLanguageName = Self.languages.first(where: { $0.id == selectedLanguage })?.name ?? L10n.tr("common.not_selected")
        let langItem = NSMenuItem(title: L10n.fmt("menu.speech_language", currentLanguageName), action: nil, keyEquivalent: "")
        langItem.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        let langMenu = NSMenu()
        for lang in Self.languages {
            let item = NSMenuItem(title: lang.name, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.id
            item.state = lang.id == selectedLanguage ? .on : .off
            langMenu.addItem(item)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)

        // Interface language submenu
        let currentInterfaceLanguage = AppLocalization.shared.selectedLanguage
        let uiLangItem = NSMenuItem(
            title: L10n.fmt("menu.interface_language", currentInterfaceLanguage.displayName),
            action: nil,
            keyEquivalent: ""
        )
        uiLangItem.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: nil)
        let uiLangMenu = NSMenu()
        for language in AppInterfaceLanguage.allCases {
            let item = NSMenuItem(title: language.displayName, action: #selector(selectInterfaceLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.rawValue
            item.state = language == currentInterfaceLanguage ? .on : .off
            uiLangMenu.addItem(item)
        }
        uiLangItem.submenu = uiLangMenu
        menu.addItem(uiLangItem)

        let hotkeyItem = NSMenuItem(title: L10n.fmt("menu.hotkey", hotkeyTrigger.displayName), action: nil, keyEquivalent: "")
        hotkeyItem.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        let hotkeyMenu = NSMenu()
        var triggers = KeyMonitor.Trigger.presets
        if !triggers.contains(hotkeyTrigger) {
            triggers.insert(hotkeyTrigger, at: 0)
        }
        for trigger in triggers {
            let item = NSMenuItem(title: trigger.displayName, action: #selector(selectHotkeyTrigger(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = trigger.rawValue
            item.state = trigger == hotkeyTrigger ? .on : .off
            hotkeyMenu.addItem(item)
        }
        hotkeyMenu.addItem(.separator())
        let handsFreeItem = NSMenuItem(title: L10n.tr("menu.hotkey.handsfree"), action: #selector(toggleHandsFreeMode(_:)), keyEquivalent: "")
        handsFreeItem.target = self
        handsFreeItem.state = handsFreeMode ? .on : .off
        hotkeyMenu.addItem(handsFreeItem)
        hotkeyItem.submenu = hotkeyMenu
        menu.addItem(hotkeyItem)

        let recognitionItem = NSMenuItem(title: L10n.fmt("menu.recognition_mode", recognitionMode.displayName), action: nil, keyEquivalent: "")
        recognitionItem.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        let recognitionMenu = NSMenu()
        for mode in RecognitionMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectRecognitionMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == recognitionMode ? .on : .off
            recognitionMenu.addItem(item)
        }
        recognitionMenu.addItem(.separator())
        let skipAppleItem = NSMenuItem(
            title: L10n.tr("menu.recognition.skip_apple_speech"),
            action: #selector(toggleDisableAppleSpeechPreview(_:)),
            keyEquivalent: ""
        )
        skipAppleItem.target = self
        skipAppleItem.state = disableAppleSpeechPreview ? .on : .off
        recognitionMenu.addItem(skipAppleItem)
        recognitionItem.submenu = recognitionMenu
        menu.addItem(recognitionItem)

        let profile = writingProfile
        let writingItem = NSMenuItem(
            title: L10n.fmt("menu.writing_profile", profile.cleanupLevel.displayName, profile.scenario.displayName),
            action: nil,
            keyEquivalent: ""
        )
        writingItem.image = NSImage(systemSymbolName: "text.badge.checkmark", accessibilityDescription: nil)
        let writingMenu = NSMenu()
        let cleanupTitle = NSMenuItem(title: L10n.tr("menu.writing.cleanup_level"), action: nil, keyEquivalent: "")
        cleanupTitle.isEnabled = false
        writingMenu.addItem(cleanupTitle)
        for level in WritingCleanupLevel.allCases {
            let item = NSMenuItem(title: "\(level.displayName) · \(level.detail)", action: #selector(selectWritingCleanupLevel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level.rawValue
            item.state = level == profile.cleanupLevel ? .on : .off
            writingMenu.addItem(item)
        }
        writingMenu.addItem(.separator())
        let scenarioTitle = NSMenuItem(title: L10n.tr("menu.writing.scenario"), action: nil, keyEquivalent: "")
        scenarioTitle.isEnabled = false
        writingMenu.addItem(scenarioTitle)
        for scenario in WritingScenario.allCases {
            let item = NSMenuItem(title: scenario.displayName, action: #selector(selectWritingScenario(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = scenario.rawValue
            item.state = scenario == profile.scenario ? .on : .off
            writingMenu.addItem(item)
        }
        writingItem.submenu = writingMenu
        menu.addItem(writingItem)

        let hasRetryableAudio = AudioCacheManager.shared.hasRetryableAudio()
        if hasRetryableAudio {
            let retryItem = NSMenuItem(
                title: L10n.tr("menu.retry_cloud_asr"),
                action: #selector(retryLatestFailedCloudTranscription(_:)),
                keyEquivalent: ""
            )
            retryItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            retryItem.target = self
            retryItem.isEnabled = state == .idle
            menu.addItem(retryItem)

            let discardRetryItem = NSMenuItem(
                title: L10n.tr("menu.clear_pending_retry"),
                action: #selector(discardLatestFailedCloudAudio(_:)),
                keyEquivalent: ""
            )
            discardRetryItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            discardRetryItem.target = self
            menu.addItem(discardRetryItem)
        }

        let repasteItem = NSMenuItem(
            title: L10n.tr("menu.repaste_last"),
            action: #selector(repasteLastTranscription(_:)),
            keyEquivalent: ""
        )
        repasteItem.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        repasteItem.toolTip = L10n.tr("menu.repaste_last.tooltip")
        repasteItem.target = self
        repasteItem.isEnabled = state == .idle && !lastTranscribedText.isEmpty
        menu.addItem(repasteItem)

        let cancelItem = NSMenuItem(title: L10n.tr("menu.cancel_session"), action: #selector(cancelCurrentSession(_:)), keyEquivalent: "")
        cancelItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        cancelItem.target = self
        cancelItem.isEnabled = state != .idle
        menu.addItem(cancelItem)

        let resetInputStrategyItem = NSMenuItem(
            title: L10n.tr("menu.reset_input_adapter"),
            action: #selector(resetTextInjectionStrategies(_:)),
            keyEquivalent: ""
        )
        resetInputStrategyItem.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        resetInputStrategyItem.toolTip = L10n.tr("menu.reset_input_adapter.tooltip")
        resetInputStrategyItem.target = self
        menu.addItem(resetInputStrategyItem)

        let inputDiagnosticsItem = NSMenuItem(
            title: L10n.tr("menu.input_diagnostics"),
            action: #selector(showTextInjectionDiagnostics(_:)),
            keyEquivalent: ""
        )
        inputDiagnosticsItem.image = NSImage(systemSymbolName: "stethoscope", accessibilityDescription: nil)
        inputDiagnosticsItem.target = self
        menu.addItem(inputDiagnosticsItem)

        menu.addItem(.separator())

        // LLM submenu
        let llmItem = NSMenuItem(title: L10n.tr("menu.ai_refinement"), action: nil, keyEquivalent: "")
        llmItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        let llmMenu = NSMenu()

        let enableItem = NSMenuItem(title: L10n.tr("menu.ai_refinement.enable"), action: #selector(toggleLLM(_:)), keyEquivalent: "")
        enableItem.target = self
        enableItem.state = llmEnabled ? .on : .off
        llmMenu.addItem(enableItem)

        let autoRefineItem = NSMenuItem(title: L10n.tr("menu.ai_refinement.auto"), action: #selector(toggleAutoRefine(_:)), keyEquivalent: "")
        autoRefineItem.target = self
        autoRefineItem.state = llmAutoRefine ? .on : .off
        autoRefineItem.isEnabled = llmEnabled
        llmMenu.addItem(autoRefineItem)

        llmMenu.addItem(.separator())

        let settingsItem = NSMenuItem(title: L10n.tr("menu.ai_refinement.configure"), action: #selector(openLLMSettings(_:)), keyEquivalent: "")
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsItem.target = self
        llmMenu.addItem(settingsItem)

        llmItem.submenu = llmMenu
        menu.addItem(llmItem)

        let currentContextApplication = frontmostContextApplication()
        let contextItem = NSMenuItem(title: L10n.tr("menu.context_privacy"), action: nil, keyEquivalent: "")
        contextItem.image = NSImage(systemSymbolName: "hand.raised", accessibilityDescription: nil)
        let contextMenu = NSMenu()
        let conversationContextItem = NSMenuItem(
            title: L10n.tr("menu.context_privacy.app_and_cursor"),
            action: #selector(toggleConversationContext(_:)),
            keyEquivalent: ""
        )
        conversationContextItem.target = self
        conversationContextItem.state = conversationContextEnabled ? .on : .off
        contextMenu.addItem(conversationContextItem)

        let clipboardContextItem = NSMenuItem(title: L10n.tr("menu.context_privacy.clipboard"), action: #selector(toggleLLMClipboardContext(_:)), keyEquivalent: "")
        clipboardContextItem.target = self
        clipboardContextItem.state = llmClipboardContextEnabled ? .on : .off
        contextMenu.addItem(clipboardContextItem)

        if let application = currentContextApplication,
           let name = application.localizedName,
           !name.isEmpty {
            let blocked = ContextPrivacyStore.shared.isBlocked(application)
            let protectedApplication = ContextPrivacyStore.shared.isPermanentlyProtected(application)
            let currentAppItem = NSMenuItem(
                title: protectedApplication
                    ? L10n.fmt("menu.context_privacy.app_sensitive", name)
                    : (blocked ? L10n.fmt("menu.context_privacy.allow_app", name) : L10n.fmt("menu.context_privacy.block_app", name)),
                action: #selector(toggleCurrentApplicationContextBlock(_:)),
                keyEquivalent: ""
            )
            currentAppItem.target = self
            currentAppItem.state = blocked ? .on : .off
            currentAppItem.isEnabled = application.bundleIdentifier != nil && !protectedApplication
            contextMenu.addItem(currentAppItem)
        }

        let clearContextBlocksItem = NSMenuItem(title: L10n.tr("menu.context_privacy.clear_custom_blocks"), action: #selector(clearContextApplicationBlocks(_:)), keyEquivalent: "")
        clearContextBlocksItem.target = self
        contextMenu.addItem(clearContextBlocksItem)

        contextMenu.addItem(.separator())
        let privacyNote = NSMenuItem(title: L10n.tr("menu.context_privacy.note"), action: nil, keyEquivalent: "")
        privacyNote.isEnabled = false
        contextMenu.addItem(privacyNote)
        contextItem.submenu = contextMenu
        menu.addItem(contextItem)

        let snippetsItem = NSMenuItem(title: L10n.tr("menu.snippets"), action: #selector(openSnippets(_:)), keyEquivalent: "")
        snippetsItem.image = NSImage(systemSymbolName: "text.insert", accessibilityDescription: nil)
        snippetsItem.target = self
        menu.addItem(snippetsItem)

        let transformItem = NSMenuItem(title: L10n.tr("menu.clipboard_transform"), action: nil, keyEquivalent: "")
        transformItem.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
        let transformMenu = NSMenu()
        for transform in SelectionTransform.allCases {
            let item = NSMenuItem(title: "\(transform.displayName) · \(transform.detail)", action: #selector(transformClipboardText(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = transform.rawValue
            transformMenu.addItem(item)
        }
        let transformNote = NSMenuItem(title: L10n.tr("menu.clipboard_transform.note"), action: nil, keyEquivalent: "")
        transformNote.isEnabled = false
        transformMenu.addItem(.separator())
        transformMenu.addItem(transformNote)
        transformItem.submenu = transformMenu
        menu.addItem(transformItem)

        let learningItem = NSMenuItem(title: L10n.tr("menu.personal_learning"), action: nil, keyEquivalent: "")
        learningItem.image = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)
        let learningMenu = NSMenu()
        let autoEvolveItem = NSMenuItem(
            title: L10n.tr("menu.learning.auto_evolve"),
            action: #selector(togglePostEditAutoEvolve(_:)),
            keyEquivalent: ""
        )
        autoEvolveItem.target = self
        autoEvolveItem.state = postEditAutoEvolveEnabled ? .on : .off
        learningMenu.addItem(autoEvolveItem)
        let learningEnabledItem = NSMenuItem(title: L10n.tr("menu.learning.generate_suggestions"), action: #selector(toggleCorrectionLearning(_:)), keyEquivalent: "")
        learningEnabledItem.target = self
        learningEnabledItem.state = CorrectionLearningStore.shared.isEnabled ? .on : .off
        learningMenu.addItem(learningEnabledItem)
        let learningManagerItem = NSMenuItem(title: L10n.tr("menu.learning.view_suggestions"), action: #selector(openLearningSuggestions(_:)), keyEquivalent: "")
        learningManagerItem.target = self
        learningMenu.addItem(learningManagerItem)
        learningItem.submenu = learningMenu
        menu.addItem(learningItem)

        // History menu item
        let historyItem = NSMenuItem(title: L10n.tr("menu.history"), action: #selector(openHistory(_:)), keyEquivalent: "h")
        historyItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        historyItem.target = self
        menu.addItem(historyItem)

        let historyEnabledItem = NSMenuItem(title: L10n.tr("menu.history.save"), action: #selector(toggleHistoryEnabled(_:)), keyEquivalent: "")
        historyEnabledItem.target = self
        historyEnabledItem.state = historyEnabled ? .on : .off
        menu.addItem(historyEnabledItem)

        menu.addItem(.separator())

        let settingsMenuItem = NSMenuItem(title: L10n.tr("menu.settings"), action: #selector(openLLMSettings(_:)), keyEquivalent: ",")
        settingsMenuItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsMenuItem.target = self
        menu.addItem(settingsMenuItem)

        let permissionItem = NSMenuItem(title: L10n.tr("menu.permission_diagnostics"), action: #selector(showPermissionDiagnostics(_:)), keyEquivalent: "")
        permissionItem.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
        permissionItem.target = self
        menu.addItem(permissionItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.tr("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let langID = sender.representedObject as? String else { return }
        selectedLanguage = langID
    }

    @objc private func selectInterfaceLanguage(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let language = AppInterfaceLanguage(rawValue: rawValue) else {
            return
        }
        AppLocalization.shared.selectedLanguage = language
    }

    @objc private func interfaceLanguageDidChange() {
        setupAppMenu()
        rebuildMenu()
        floatingPanel.reloadLocalizedUI()
        settingsWindowController?.reloadLocalizedUI()
        historyWindowController?.reloadLocalizedUI()
        snippetWindowController?.reloadLocalizedUI()
        learningWindowController?.reloadLocalizedUI()
    }

    @objc private func selectHotkeyTrigger(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let trigger = KeyMonitor.Trigger(rawValue: rawValue) else {
            return
        }
        hotkeyTrigger = trigger
    }

    @objc private func toggleHandsFreeMode(_ sender: NSMenuItem) {
        handsFreeMode.toggle()
    }

    @objc private func selectRecognitionMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = RecognitionMode(rawValue: rawValue) else {
            return
        }
        recognitionMode = mode
        requestSpeechAuthorizationIfNeeded()
    }

    @objc private func toggleDisableAppleSpeechPreview(_ sender: NSMenuItem) {
        disableAppleSpeechPreview.toggle()
        requestSpeechAuthorizationIfNeeded()
    }

    @objc private func selectWritingCleanupLevel(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let cleanupLevel = WritingCleanupLevel(rawValue: rawValue) else {
            return
        }
        var profile = writingProfile
        profile.cleanupLevel = cleanupLevel
        writingProfile = profile
    }

    @objc private func selectWritingScenario(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let scenario = WritingScenario(rawValue: rawValue) else {
            return
        }
        var profile = writingProfile
        profile.scenario = scenario
        writingProfile = profile
    }

    @objc private func retryLatestFailedCloudTranscription(_ sender: Any?) {
        guard state == .idle else { return }
        guard let audioURL = AudioCacheManager.shared.latestRetryableAudioURL() else {
            rebuildMenu()
            showRetryStatus(L10n.tr("status.retry.none"))
            return
        }
        guard let config = ASRConfig.load() else {
            showRetryStatus(L10n.tr("status.retry.configure_cloud_first"))
            return
        }

        let retryRecordID = AudioCacheManager.shared.latestRetryableRecordID()
        let profile = writingProfile
        let sid = UUID()
        sessionID = sid
        sessionTarget = nil
        sessionWritingProfile = profile
        pipelineStartedAt = ProcessInfo.processInfo.systemUptime
        pipelineStageDurations = [:]
        state = .finalizing
        floatingPanel.setMode(.finalizing)
        floatingPanel.update(text: L10n.tr("status.retry.running"))
        floatingPanel.show()
        rebuildMenu()

        sessionTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let rawText = try await self.asrService.transcribe(
                    audioFileURL: audioURL,
                    config: config,
                    language: self.selectedLanguage,
                    recognitionHints: ReplacementDictionary.shared.recognitionHints
                )
                self.logPipelineStage("manual_cloud_retry_finished", since: self.pipelineStartedAt)
                guard !Task.isCancelled, self.sessionID == sid else { return }

                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw RetryFlowError.emptyTranscript
                }

                let dictionaryText = ReplacementDictionary.shared.apply(to: trimmed)
                let localProcessing = WritingProcessor.process(dictionaryText: dictionaryText, profile: profile)
                let snippetResult = expandSnippetIfNeeded(
                    localProcessing.text,
                    processingNote: localProcessing.processingNote,
                    permitsRefinement: localProcessing.shouldAttemptLLMRefinement
                )
                let finalText = snippetResult.text
                self.lastTranscribedText = finalText
                self.copyToPasteboard(finalText)
                AudioCacheManager.shared.discardLatestRetryableAudio()
                self.updateRecoveredRetryRecord(
                    recordID: retryRecordID,
                    rawText: trimmed,
                    dictionaryText: dictionaryText,
                    finalText: finalText,
                    profile: profile
                )
                self.rebuildMenu()
                self.floatingPanel.setMode(.notice)
                self.floatingPanel.update(text: L10n.tr("status.retry.completed_copied"))
                self.floatingPanel.show()

                guard await self.waitForActiveSession(nanoseconds: 1_500_000_000, sessionID: sid) else {
                    return
                }
                self.finishManualRetrySession(sessionID: sid)
            } catch {
                guard !Task.isCancelled, self.sessionID == sid else { return }
                self.loggerRetryFailure(error)
                self.updateRetryRecordFailure(recordID: retryRecordID, error: error)
                self.floatingPanel.setMode(.notice)
                self.floatingPanel.update(text: L10n.tr("status.retry.failed"))
                self.floatingPanel.show()

                guard await self.waitForActiveSession(nanoseconds: 1_800_000_000, sessionID: sid) else {
                    return
                }
                self.finishManualRetrySession(sessionID: sid)
            }
        }
    }

    @objc private func discardLatestFailedCloudAudio(_ sender: Any?) {
        let recordID = AudioCacheManager.shared.latestRetryableRecordID()
        AudioCacheManager.shared.discardLatestRetryableAudio()
        if let recordID,
           var record = TranscriptionHistory.shared.records.first(where: { $0.id == recordID }) {
            record.hasRetryableAudio = false
            record.processingNote = L10n.tr("history.note.retry_abandoned")
            TranscriptionHistory.shared.update(record)
        }
        rebuildMenu()
        showRetryStatus(L10n.tr("status.retry.cleared"))
    }

    @objc private func repasteLastTranscription(_ sender: Any?) {
        guard state == .idle else { return }

        let text = lastTranscribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            rebuildMenu()
            return
        }
        guard let target = textInjector.captureTarget() else {
            showRetryStatus(L10n.tr("status.repaste.no_target"))
            return
        }

        let sid = UUID()
        sessionID = sid
        sessionTarget = target
        state = .injecting
        rebuildMenu()

        sessionTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Menu tracking can briefly delay the target editor regaining focus.
            guard await self.waitForActiveSession(
                nanoseconds: Self.inputTargetStabilizationNanoseconds,
                sessionID: sid
            ) else {
                return
            }

            let injectionResult = await self.textInjector.inject(text, expectedTarget: target)
            guard !Task.isCancelled, self.sessionID == sid else { return }

            self.sessionTask = nil
            self.sessionTarget = nil
            self.state = .idle
            self.sessionID = UUID()
            self.rebuildMenu()

            switch injectionResult {
            case .success:
                self.showRetryStatus(L10n.tr("status.repaste.done"))
            case .cancelled:
                return
            case .permissionDenied:
                self.copyToPasteboard(text)
                self.showRetryStatus(L10n.tr("status.repaste.no_accessibility"))
            case .targetChanged:
                self.copyToPasteboard(text)
                self.showRetryStatus(L10n.tr("status.repaste.target_changed"))
            case .pasteboardFailure:
                self.showRetryStatus(L10n.tr("status.repaste.clipboard_error"))
            }
        }
    }

    @objc private func cancelCurrentSession(_ sender: Any?) {
        guard state != .idle else { return }
        resetSession()
        rebuildMenu()
    }

    @objc private func transformClipboardText(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let transform = SelectionTransform(rawValue: rawValue),
              let source = NSPasteboard.general.string(forType: .string),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showRetryStatus(L10n.tr("status.transform.empty_clipboard"))
            return
        }
        guard source.count <= 4_000 else {
            showRetryStatus(L10n.tr("status.transform.too_long"))
            return
        }
        let result = transform.apply(to: source)
        guard !result.isEmpty else {
            showRetryStatus(L10n.tr("status.transform.no_output"))
            return
        }
        copyToPasteboard(result)

        if historyEnabled {
            let target = textInjector.captureTarget()
            TranscriptionHistory.shared.add(
                TranscriptionRecord(
                    rawText: source,
                    dictionaryText: source,
                    finalText: result,
                    language: selectedLanguage,
                    cleanupLevel: .verbatim,
                    scenario: .general,
                    deliveryStatus: .copied,
                    targetApplication: target?.localizedName,
                    targetApplicationBundleID: target?.bundleIdentifier,
                    usedContext: false,
                    processingNote: L10n.fmt("history.note.transform_applied", transform.displayName),
                    failureDescription: nil,
                    hasRetryableAudio: false
                )
            )
        }
        showRetryStatus(L10n.fmt("status.transform.done", transform.displayName))
    }

    @objc private func resetTextInjectionStrategies(_ sender: Any?) {
        textInjector.resetStoredStrategies()
        rebuildMenu()
        showRetryStatus(L10n.tr("status.input_adapter.reset"))
    }

    @objc private func showTextInjectionDiagnostics(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("diagnostics.input.title")

        if let diagnostic = textInjector.lastDiagnostic {
            let strategy = diagnostic.strategy?.displayName ?? L10n.tr("diagnostics.input.not_entered")
            alert.informativeText = L10n.fmt(
                "diagnostics.input.summary",
                diagnostic.targetDisplayName,
                strategy,
                diagnostic.result.localizedDiagnosticName,
                diagnostic.elapsedMilliseconds
            )
        } else {
            alert.informativeText = L10n.tr("diagnostics.input.empty")
        }

        alert.addButton(withTitle: L10n.tr("common.close"))
        alert.addButton(withTitle: L10n.tr("diagnostics.input.reset_button"))
        if alert.runModal() == .alertSecondButtonReturn {
            resetTextInjectionStrategies(sender)
        }
    }

    @objc private func toggleLLM(_ sender: NSMenuItem) {
        llmEnabled.toggle()
    }

    @objc private func toggleAutoRefine(_ sender: NSMenuItem) {
        llmAutoRefine.toggle()
    }

    @objc private func toggleConversationContext(_ sender: NSMenuItem) {
        conversationContextEnabled.toggle()
    }

    @objc private func toggleLLMClipboardContext(_ sender: NSMenuItem) {
        llmClipboardContextEnabled.toggle()
    }

    @objc private func toggleCurrentApplicationContextBlock(_ sender: NSMenuItem) {
        guard let application = frontmostContextApplication() else { return }
        let blocked = ContextPrivacyStore.shared.isBlocked(application)
        ContextPrivacyStore.shared.setBlocked(!blocked, for: application)
        rebuildMenu()
    }

    @objc private func clearContextApplicationBlocks(_ sender: NSMenuItem) {
        ContextPrivacyStore.shared.removeAllUserBlocks()
        rebuildMenu()
    }

    @objc private func toggleHistoryEnabled(_ sender: NSMenuItem) {
        historyEnabled.toggle()
    }

    @objc private func toggleCorrectionLearning(_ sender: NSMenuItem) {
        CorrectionLearningStore.shared.isEnabled.toggle()
        rebuildMenu()
    }

    @objc private func togglePostEditAutoEvolve(_ sender: NSMenuItem) {
        postEditAutoEvolveEnabled.toggle()
    }

    private func presentManagedWindow(_ controller: NSWindowController?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        controller?.window?.makeKeyAndOrderFront(nil)
        controller?.window?.center()
    }

    @objc private func openLLMSettings(_ sender: Any?) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController()
            settingsWindowController?.onRecordingTriggerChanged = { [weak self] trigger in
                self?.hotkeyTrigger = trigger
            }
            settingsWindowController?.onRecordingTriggerCaptureChanged = { [weak self] isCapturing in
                self?.keyMonitor.isSuspended = isCapturing
            }
        }
        settingsWindowController?.reloadSettings()
        presentManagedWindow(settingsWindowController)
    }

    @objc private func openHistory(_ sender: Any?) {
        if historyWindowController == nil {
            historyWindowController = HistoryWindowController()
            historyWindowController?.onRestoreRaw = { [weak self] record in
                self?.restoreRawTextFromHistory(record)
            }
            historyWindowController?.onRequestCloudLearning = { [weak self] record in
                self?.requestCloudLearningSuggestions(for: record)
            }
        }
        presentManagedWindow(historyWindowController)
    }

    private func requestCloudLearningSuggestions(for record: TranscriptionRecord) {
        guard record.cloudValidationStatus == .differs,
              let cloudText = record.cloudValidatedText,
              !cloudText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            presentCloudLearningNotice(L10n.tr("cloud_learning.error.no_diff_text"))
            return
        }
        guard let config = LLMConfig.load() else {
            presentCloudLearningNotice(L10n.tr("cloud_learning.error.configure_llm"))
            return
        }

        logger.info("[CLOUD_LEARNING_STARTED] recordID=\(record.id.uuidString, privacy: .public)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let candidates = try await llmRefiner.suggestDictionaryCorrections(
                    localText: record.rawText,
                    cloudText: cloudText,
                    language: record.language,
                    config: config,
                    dictionaryEntries: ReplacementDictionary.shared.entries
                )
                guard !Task.isCancelled else { return }
                let proposedCount = CorrectionLearningStore.shared.propose(
                    candidates: candidates,
                    origin: .cloudReview,
                    existingDictionary: ReplacementDictionary.shared.entries
                )
                logger.info("[CLOUD_LEARNING_FINISHED] recordID=\(record.id.uuidString, privacy: .public) proposedCount=\(proposedCount, privacy: .public)")
                if proposedCount > 0 {
                    presentCloudLearningNotice(L10n.fmt("cloud_learning.result.generated", proposedCount))
                } else {
                    presentCloudLearningNotice(L10n.tr("cloud_learning.result.none_found"))
                }
            } catch {
                guard !Task.isCancelled else { return }
                logger.warning("[CLOUD_LEARNING_FAILED] reason=\(error.localizedDescription, privacy: .private)")
                presentCloudLearningNotice(L10n.tr("cloud_learning.error.unavailable"))
            }
        }
    }

    private func presentCloudLearningNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("cloud_learning.title")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.tr("common.ok"))
        alert.runModal()
    }

    @objc private func openSnippets(_ sender: Any?) {
        if snippetWindowController == nil {
            snippetWindowController = SnippetWindowController()
        }
        presentManagedWindow(snippetWindowController)
    }

    @objc private func openLearningSuggestions(_ sender: Any?) {
        if learningWindowController == nil {
            learningWindowController = LearningWindowController()
        } else {
            learningWindowController?.reload()
        }
        presentManagedWindow(learningWindowController)
    }

    @objc private func showPermissionDiagnostics(_ sender: Any?) {
        let microphoneStatus: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphoneStatus = L10n.tr("permission.status.authorized")
        case .notDetermined: microphoneStatus = L10n.tr("permission.status.not_determined")
        case .denied: microphoneStatus = L10n.tr("permission.status.denied")
        case .restricted: microphoneStatus = L10n.tr("permission.status.restricted")
        @unknown default: microphoneStatus = L10n.tr("permission.status.unknown")
        }

        let speechStatus: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speechStatus = L10n.tr("permission.status.authorized")
        case .notDetermined: speechStatus = L10n.tr("permission.status.not_determined")
        case .denied: speechStatus = L10n.tr("permission.status.denied")
        case .restricted: speechStatus = L10n.tr("permission.status.restricted")
        @unknown default: speechStatus = L10n.tr("permission.status.unknown")
        }

        let accessibilityStatus = AXIsProcessTrusted() ? L10n.tr("permission.status.authorized") : L10n.tr("permission.status.not_granted")
        let alert = NSAlert()
        alert.messageText = L10n.tr("permission.diagnostics.title")
        alert.informativeText = L10n.fmt("permission.diagnostics.body", microphoneStatus, speechStatus, accessibilityStatus)
        alert.addButton(withTitle: L10n.tr("permission.diagnostics.open_accessibility"))
        alert.addButton(withTitle: L10n.tr("common.close"))

        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Go back to accessory mode when user switches away unless any managed window is visible.
        let managedWindows = [
            settingsWindowController?.window,
            historyWindowController?.window,
            snippetWindowController?.window,
            learningWindowController?.window
        ]
        if !managedWindows.contains(where: { $0?.isVisible == true }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Permissions

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        requestSpeechAuthorizationIfNeeded()
    }

    private func requestSpeechAuthorizationIfNeeded() {
        guard SpeechPrivacyPolicy.shouldStartAppleSpeech(
            isExternalPrimaryMode: recognitionMode == .cloud,
            hasExternalASRConfig: ASRConfig.load() != nil,
            disableAppleSpeechPreview: disableAppleSpeechPreview
        ) else {
            return
        }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { _ in }
        }
    }

    // MARK: - Key Monitor

    private var upgradeTimer: Timer?

    private func startKeyMonitor() {
        keyMonitor.onTriggerDown = { [weak self] in
            DispatchQueue.main.async { self?.handleRecordingTriggerDown() }
        }
        keyMonitor.onTriggerUp = { [weak self] holdDuration in
            DispatchQueue.main.async {
                self?.handleRecordingTriggerUp(holdDuration: holdDuration)
            }
        }
        keyMonitor.onCancelPressed = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.state == .recording else { return }
                logger.info("[RECORDING_CANCELLED_BY_ESC]")
                self.resetSession()
                self.showRetryStatus(L10n.tr("status.recording.cancelled"))
            }
        }

        keyMonitor.start()
        logger.info("Key monitor started.")

        // Only poll for Accessibility upgrade while using the NSEvent fallback monitor.
        guard !keyMonitor.tryUpgradeToEventTap() else { return }
        upgradeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if self.keyMonitor.tryUpgradeToEventTap() {
                    timer.invalidate()
                    self.upgradeTimer = nil
                }
            }
        }
    }

    private func handleRecordingTriggerDown() {
        if state == .recording && (handsFreeMode || sessionLockedHandsFree) {
            stopRecordingSession(useShortPostRoll: false)
            return
        }
        if handsFreeMode && state != .idle {
            showRetryStatus(L10n.tr("status.session.busy"))
            return
        }
        startRecordingSession()
    }

    private func handleRecordingTriggerUp(holdDuration: TimeInterval) {
        guard state == .recording else { return }
        let hasVoice = audioEngine.hasDetectedVoice
        switch RecordingTriggerPolicy.releaseAction(
            holdDuration: holdDuration,
            hasDetectedVoice: hasVoice,
            sessionLockedHandsFree: sessionLockedHandsFree,
            explicitHandsFreeMode: handsFreeMode
        ) {
        case .ignore:
            return
        case .lockHandsFree:
            sessionLockedHandsFree = true
            updateRecordingStatusLabel()
            updateStatusBarTooltip(recording: true)
            logger.info("[RECORDING_LOCKED_HANDS_FREE] holdDuration=\(holdDuration, privacy: .public) hasVoice=\(hasVoice, privacy: .public)")
        case .stopRecording:
            stopRecordingSession(useShortPostRoll: true)
        }
    }

    // MARK: - Recording Session

    /// Snapshot the user's current context (active app, window title, same-app recent
    /// utterances, focused editor cursor text, and optional clipboard) before our panel
    /// steals focus. Used locally by the LLM refiner for context-aware disambiguation.
    private func captureRecordingContext() {
        textInjector.flushPendingClipboardRestoreIfNeeded()
        let frontmostNSApp = NSWorkspace.shared.frontmostApplication
        let application = frontmostNSApp.map {
            ContextApplication(
                bundleIdentifier: $0.bundleIdentifier,
                localizedName: $0.localizedName
            )
        }
        var context = RefinementContext(appName: application?.localizedName)

        if ContextPrivacyStore.shared.allowsContext(for: application),
           !isSecureTextFieldFocused() {
            if conversationContextEnabled {
                let windowTitle = captureFocusedWindowTitle(for: frontmostNSApp?.processIdentifier)
                let surrounding = captureFocusedEditorSurroundingText()
                let recentUtterances = ConversationContextBuilder.recentUtterances(
                    from: TranscriptionHistory.shared.records,
                    bundleIdentifier: application?.bundleIdentifier
                )
                let topicTerms = ConversationContextBuilder.extractTopicTerms(
                    from: recentUtterances,
                    windowTitle: windowTitle
                )
                context.windowTitle = windowTitle
                context.recentUtterances = recentUtterances
                context.topicTerms = topicTerms
                context.textBeforeCursor = surrounding.before
                context.textAfterCursor = surrounding.after
            }

            if llmClipboardContextEnabled,
               let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty {
                context.clipboardText = String(clip.prefix(LLMRefiner.maxClipboardContextLength))
            }
        }

        capturedRefinementContext = context
    }

    private func frontmostContextApplication() -> ContextApplication? {
        guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
        return ContextApplication(
            bundleIdentifier: application.bundleIdentifier,
            localizedName: application.localizedName
        )
    }

    private func captureFocusedWindowTitle(for pid: pid_t?) -> String? {
        guard AXIsProcessTrusted(), let pid, pid > 0 else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &windowValue
        ) == .success,
        let windowValue,
        CFGetTypeID(windowValue) == AXUIElementGetTypeID() else {
            return nil
        }

        let windowElement = unsafeBitCast(windowValue, to: AXUIElement.self)
        var titleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            windowElement,
            kAXTitleAttribute as CFString,
            &titleValue
        ) == .success,
        let title = titleValue as? String else {
            return nil
        }

        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(LLMRefiner.maxWindowTitleLength))
    }

    private func captureFocusedEditorSurroundingText() -> (before: String?, after: String?) {
        guard AXIsProcessTrusted() else { return (nil, nil) }
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        ) == .success,
        let focusedValue,
        CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return (nil, nil)
        }

        let focusedElement = unsafeBitCast(focusedValue, to: AXUIElement.self)
        var roleValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXRoleAttribute as CFString, &roleValue) == .success,
           let role = roleValue as? String,
           role == "AXSecureTextField" {
            return (nil, nil)
        }

        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedElement, kAXValueAttribute as CFString, &valueRef) == .success,
              let fullText = valueRef as? String,
              !fullText.isEmpty,
              fullText.count <= 50_000 else {
            return (nil, nil)
        }

        func normalized(_ raw: String) -> String? {
            let collapsed = raw
                .components(separatedBy: .newlines)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return collapsed.isEmpty ? nil : collapsed
        }

        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success,
           let rangeRef,
           CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            let axValue = unsafeBitCast(rangeRef, to: AXValue.self)
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetType(axValue) == .cfRange,
               AXValueGetValue(axValue, .cfRange, &cfRange),
               cfRange.location >= 0 {
                let totalUTF16 = fullText.utf16.count
                let startOffset = min(cfRange.location, totalUTF16)
                let rawEnd = cfRange.length > 0 ? startOffset + cfRange.length : startOffset
                let endOffset = min(max(rawEnd, startOffset), totalUTF16)

                let startIndex = String.Index(utf16Offset: startOffset, in: fullText)
                let endIndex = String.Index(utf16Offset: endOffset, in: fullText)

                let beforeRaw = String(fullText[fullText.startIndex..<startIndex].suffix(LLMRefiner.maxCursorBeforeLength))
                let afterRaw = String(fullText[endIndex..<fullText.endIndex].prefix(LLMRefiner.maxCursorAfterLength))
                return (normalized(beforeRaw), normalized(afterRaw))
            }
        }

        if fullText.count <= 4_000 {
            return (normalized(String(fullText.suffix(LLMRefiner.maxCursorBeforeLength))), nil)
        }
        return (nil, nil)
    }

    private func isSecureTextFieldFocused() -> Bool {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        ) == .success,
        let focusedValue,
        CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return false
        }

        let focusedElement = unsafeBitCast(focusedValue, to: AXUIElement.self)
        var roleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedElement,
            kAXRoleAttribute as CFString,
            &roleValue
        ) == .success,
        let role = roleValue as? String else {
            return false
        }
        // AppKit exposes this documented Accessibility role as a string rather than
        // a Swift-imported constant in the current macOS SDK.
        return role == "AXSecureTextField"
    }

    private func startRecordingSession() {
        switch state {
        case .idle:
            break
        case .recording:
            return
        default:
            resetSession()
            return
        }
        postEditObserver.cancel()
        sessionLockedHandsFree = handsFreeMode
        keyMonitor.isRecordingActive = true
        state = .recording
        let sid = UUID()
        sessionID = sid
        sessionHasAppleRecognizer = false
        pipelineStartedAt = ProcessInfo.processInfo.systemUptime
        keyReleasedAt = 0
        pipelineStageDurations = [:]
        sessionTarget = textInjector.captureTarget()
        sessionWritingProfile = writingProfile

        // Capture recording context before focus shifts to our panel
        captureRecordingContext()

        floatingPanel.update(text: "")
        floatingPanel.setMode(.recording)
        updateRecordingStatusLabel()
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, self.state == .recording else {
                    timer.invalidate()
                    return
                }
                self.updateRecordingStatusLabel()
            }
        }
        floatingPanel.show()

        // Update status bar icon to recording state
        updateStatusBarIcon(recording: true)

        logger.info("Starting recording session, language: \(self.selectedLanguage)")

        let shouldUseAppleSpeech = SpeechPrivacyPolicy.shouldStartAppleSpeech(
            isExternalPrimaryMode: recognitionMode == .cloud,
            hasExternalASRConfig: ASRConfig.load() != nil,
            disableAppleSpeechPreview: disableAppleSpeechPreview
        )

        // Configure audio tap callbacks BEFORE audioEngine.start() to avoid racing the
        // CoreAudio realtime tap thread.
        let recognizer = speechRecognizer
        audioEngine.onBuffer = shouldUseAppleSpeech ? { buffer, _ in
            recognizer.append(buffer)
        } : nil
        audioEngine.onInputInterrupted = { [weak self] in
            guard let self, self.sessionID == sid,
                  self.state == .recording || self.state == .finalizing else { return }
            self.resetSession()
            self.showRetryStatus(L10n.tr("status.mic.changed"))
        }
        audioEngine.onLevel = { [weak self] level in
            DispatchQueue.main.async {
                guard self?.sessionID == sid, self?.state == .recording else { return }
                self?.floatingPanel.update(level: level)
            }
        }

        do {
            try audioEngine.start()
            logPipelineStage("audio_started", since: pipelineStartedAt)
        } catch {
            logger.error("Failed to start audio engine: \(error.localizedDescription)")
            resetSession()
            showRetryStatus(L10n.tr("status.mic.unavailable"))
            return
        }

        if shouldUseAppleSpeech {
            do {
                try speechRecognizer.start(
                    localeIdentifier: selectedLanguage,
                    contextualStrings: ReplacementDictionary.shared.speechContextualStrings,
                    requireOnDevice: true
                )
                sessionHasAppleRecognizer = true
                speechRecognizer.onPartialText = { [weak self] text in
                    logger.debug("Partial transcript: \(text, privacy: .private)")
                    DispatchQueue.main.async {
                        guard let self = self, self.sessionID == sid else { return }
                        // Show live preview during recording AND during cloud-ASR finalizing
                        guard self.state == .recording || self.state == .finalizing else { return }
                        self.floatingPanel.update(text: text)
                    }
                }
            } catch {
                sessionHasAppleRecognizer = false
                logger.warning("Apple Speech unavailable for this session: \(error.localizedDescription)")
                if recognitionMode == .local {
                    resetSession()
                    return
                }
            }
        } else {
            sessionHasAppleRecognizer = false
            logger.info("[SPEECH_PRIVACY_SKIP_APPLE] Skipping Apple Speech preview in external-primary mode")
        }
    }

    // Recovery state deliberately lives only for this process. It does not change
    // the user's separate, opt-in transcription-history persistence setting.
    private var lastTranscribedText: String = ""
    private var resultDismissTimer: Timer?
    private var sessionLockedHandsFree = false
    private var recordingElapsedTimer: Timer?

    // Context captured at the moment recording starts (used by LLM refiner)
    private var capturedRefinementContext = RefinementContext()

    private func updateRecordingStatusLabel() {
        let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - pipelineStartedAt))
        let clock = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
        if handsFreeMode || sessionLockedHandsFree {
            floatingPanel.updateStatus(L10n.fmt("floating.recording.handsfree", clock, hotkeyTrigger.displayName))
        } else {
            floatingPanel.updateStatus(L10n.fmt("floating.recording.hold", clock))
        }
    }

    private func stopRecordingSession(useShortPostRoll: Bool = false) {
        guard state == .recording else { return }
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = nil
        keyMonitor.isRecordingActive = false
        sessionLockedHandsFree = false
        state = .finalizing
        let sid = sessionID
        let target = sessionTarget
        let language = selectedLanguage
        let selectedRecognitionMode = recognitionMode
        let profile = sessionWritingProfile
        let appleRecognizerAvailable = sessionHasAppleRecognizer
        keyReleasedAt = ProcessInfo.processInfo.systemUptime
        floatingPanel.setMode(.finalizing)

        let postRoll = useShortPostRoll ? Self.debouncedReleasePostRollNanoseconds : Self.recordingPostRollNanoseconds
        sessionTask?.cancel()
        sessionTask = Task { @MainActor in
            guard sessionID == sid else { return }

            // A short post-roll protects final consonants and words spoken while the
            // trigger key is physically travelling upward.
            guard await waitForActiveSession(
                nanoseconds: postRoll,
                sessionID: sid
            ) else {
                return
            }
            audioEngine.stop()
            let recordingMetrics = audioEngine.lastRecordingMetrics
            logPipelineStage("audio_ready", since: keyReleasedAt)

            var rawText = ""
            var externalASRFailureMessage: String?
            var deferredCloudValidation: DeferredCloudValidation?
            var pendingValidationAudioURL: URL?
            defer {
                if let url = pendingValidationAudioURL {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            let asrConfig = ASRConfig.load()
            let recognitionHints = ReplacementDictionary.shared.recognitionHints
            let recordedAudioURL = audioEngine.recordedFileURL
            let applePreview = appleRecognizerAvailable ? speechRecognizer.lastPartialText : ""

            if !applePreview.isEmpty {
                floatingPanel.update(text: applePreview)
                logger.info("Apple Speech preview: \(applePreview, privacy: .private)")
            } else {
                floatingPanel.update(text: L10n.tr("floating.text.recognizing"))
            }

            if appleRecognizerAvailable {
                startAppleFinalizeTask(sessionID: sid)
            }

            if selectedRecognitionMode == .cloud,
               let asrConfig,
               let recordedAudioURL {
                // Explicit cloud-first mode remains available for users who prefer
                // quality over latency. It is still bounded so an unreachable server
                // can never leave the interaction stuck indefinitely.
                let cloudStartedAt = ProcessInfo.processInfo.systemUptime
                logPipelineStage("cloud_request_started", since: keyReleasedAt)
                let cloudOutcome = await transcribeWithDeadline(
                    audioFileURL: recordedAudioURL,
                    config: asrConfig,
                    language: language,
                    recognitionHints: recognitionHints,
                    deadlineNanoseconds: LongSessionBudgetPolicy.asrDeadlineNanoseconds(forAudioDuration: recordingMetrics?.duration)
                )
                guard !Task.isCancelled, sessionID == sid else { return }

                switch cloudOutcome {
                case .transcript(let transcript) where !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    logPipelineStage("cloud_result", since: cloudStartedAt)
                    let appleFinal = await awaitAppleFinalizedFallback(
                        available: appleRecognizerAvailable,
                        applePreview: applePreview,
                        timeoutNanoseconds: Self.appleArbitrationWindowNanoseconds
                    )
                    guard !Task.isCancelled, sessionID == sid else { return }
                    rawText = TranscriptionSelector.choose(
                        cloud: transcript,
                        apple: appleFinal,
                        audioDuration: recordingMetrics?.duration
                    )
                case .timedOut:
                    externalASRFailureMessage = L10n.tr("status.asr.timeout")
                    logger.info("[CLOUD_PRIMARY_UNAVAILABLE] Falling back to local transcription.")
                    rawText = await awaitAppleFinalizedFallback(
                        available: appleRecognizerAvailable,
                        applePreview: applePreview,
                        timeoutNanoseconds: 1_000_000_000
                    )
                    guard !Task.isCancelled, sessionID == sid else { return }
                case .failed:
                    externalASRFailureMessage = L10n.tr("status.asr.unavailable")
                    logger.info("[CLOUD_PRIMARY_UNAVAILABLE] Falling back to local transcription.")
                    rawText = await awaitAppleFinalizedFallback(
                        available: appleRecognizerAvailable,
                        applePreview: applePreview,
                        timeoutNanoseconds: 1_000_000_000
                    )
                    guard !Task.isCancelled, sessionID == sid else { return }
                case .transcript:
                    logger.info("[CLOUD_PRIMARY_UNAVAILABLE] Falling back to local transcription.")
                    rawText = await awaitAppleFinalizedFallback(
                        available: appleRecognizerAvailable,
                        applePreview: applePreview,
                        timeoutNanoseconds: 1_000_000_000
                    )
                    guard !Task.isCancelled, sessionID == sid else { return }
                }
                cancelAppleFinalizeTask(cancelRecognizer: appleRecognizerAvailable)
            } else {
                // Default: local speech owns the interactive result. The optional
                // cloud request is scheduled only after the local text is delivered.
                rawText = await awaitAppleFinalizedFallback(
                    available: appleRecognizerAvailable,
                    applePreview: applePreview,
                    timeoutNanoseconds: 1_000_000_000
                )
                guard !Task.isCancelled, sessionID == sid else { return }
                cancelAppleFinalizeTask(cancelRecognizer: appleRecognizerAvailable)

                if rawText.isEmpty,
                   selectedRecognitionMode != .local,
                   let asrConfig,
                   let recordedAudioURL {
                    // Cloud is a bounded rescue path only when the local recognizer
                    // produced no usable text. It never turns a healthy local result
                    // into an error state.
                    floatingPanel.update(text: L10n.tr("floating.asr.cloud_fallback"))
                    let cloudStartedAt = ProcessInfo.processInfo.systemUptime
                    logPipelineStage("cloud_fallback_started", since: keyReleasedAt)
                    let cloudOutcome = await transcribeWithDeadline(
                        audioFileURL: recordedAudioURL,
                        config: asrConfig,
                        language: language,
                        recognitionHints: recognitionHints,
                        deadlineNanoseconds: 15_000_000_000
                    )
                    guard !Task.isCancelled, sessionID == sid else { return }
                    if case .transcript(let transcript) = cloudOutcome {
                        rawText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rawText.isEmpty {
                            logPipelineStage("cloud_fallback_result", since: cloudStartedAt)
                        }
                    } else {
                        logger.info("[CLOUD_FALLBACK_UNAVAILABLE] Local session remains usable.")
                    }
                } else if !rawText.isEmpty,
                          selectedRecognitionMode == .balanced,
                          let asrConfig,
                          let recordedAudioURL,
                          let validationAudioURL = duplicateAudioForCloudValidation(from: recordedAudioURL) {
                    pendingValidationAudioURL = validationAudioURL
                    deferredCloudValidation = DeferredCloudValidation(
                        audioFileURL: validationAudioURL,
                        config: asrConfig,
                        recognitionHints: recognitionHints
                    )
                    logPipelineStage("cloud_validation_scheduled", since: keyReleasedAt)
                }
            }

            audioEngine.cleanupRecordedFile()

            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            logger.debug("Final transcript: \(trimmed, privacy: .private)")
            guard !trimmed.isEmpty else {
                if let recordingMetrics, recordingMetrics.isTooShort {
                    floatingPanel.update(text: L10n.tr("status.recording.too_short"))
                    guard await waitForActiveSession(nanoseconds: 1_000_000_000, sessionID: sid) else {
                        return
                    }
                    resetSession()
                } else if let recordingMetrics, !recordingMetrics.containsVoice {
                    floatingPanel.update(text: L10n.tr("status.recording.no_speech"))
                    guard await waitForActiveSession(nanoseconds: 1_500_000_000, sessionID: sid) else {
                        return
                    }
                    resetSession()
                } else if let externalASRFailureMessage {
                    resetSession()
                    showRetryStatus(externalASRFailureMessage)
                } else {
                    resetSession()
                }
                return
            }

            // Keep the recognizer output and every local transformation distinct so
            // the user can inspect or recover the exact text later.
            let dictionaryText = ReplacementDictionary.shared.apply(to: trimmed)
            if dictionaryText != trimmed {
                logger.debug("[DICTIONARY_APPLIED] Dictionary replacement finished.")
            }
            let localProcessing = WritingProcessor.process(dictionaryText: dictionaryText, profile: profile)
            let snippetResult = expandSnippetIfNeeded(
                localProcessing.text,
                processingNote: localProcessing.processingNote,
                permitsRefinement: localProcessing.shouldAttemptLLMRefinement
            )
            var finalText = snippetResult.text
            var processingNote = snippetResult.processingNote

            guard sessionID == sid else { return }

            if snippetResult.shouldAttemptLLMRefinement,
               llmEnabled,
               llmAutoRefine,
               let llmConfig = LLMConfig.load() {
                state = .refining
                floatingPanel.setMode(.refining)
                floatingPanel.update(text: finalText)
                do {
                    let refined = try await refineBeforeInjection(
                        fallbackText: finalText,
                        sid: sid,
                        config: llmConfig,
                        profile: profile
                    )
                    if refined != finalText {
                        logger.debug("[WRITING_REFINEMENT_APPLIED] AI refinement accepted.")
                        finalText = refined
                        processingNote = L10n.fmt("history.note.ai_polished", profile.cleanupLevel.displayName, profile.scenario.displayName)
                    } else {
                        processingNote = L10n.tr("history.note.ai_unchanged")
                    }
                } catch {
                    guard !Task.isCancelled, sessionID == sid else { return }
                    logger.warning("[WRITING_REFINEMENT_SKIPPED] AI refinement skipped reason=\(error.localizedDescription, privacy: .private)")
                    processingNote = L10n.tr("history.note.ai_failed_local_kept")
                }
            } else if snippetResult.shouldAttemptLLMRefinement {
                processingNote = L10n.fmt("history.note.local_only", profile.cleanupLevel.displayName)
            }

            guard !Task.isCancelled, sessionID == sid else { return }

            // Keep the final result in memory before injection, so a rejected target
            // can still be recovered through the menu without re-recording.
            lastTranscribedText = finalText

            // Hide the HUD first, then give the source application a brief, bounded
            // moment to reclaim the focused editor. This is intentionally not just
            // `Task.yield()`: a zero-delay paste can land in the wrong responder.
            state = .injecting
            floatingPanel.update(text: finalText)

            floatingPanel.hide()
            guard await waitForActiveSession(
                nanoseconds: Self.inputTargetStabilizationNanoseconds,
                sessionID: sid
            ) else {
                return
            }

            let injectionResult = await textInjector.inject(finalText, expectedTarget: target)
            logPipelineStage("injection_finished", since: pipelineStartedAt)
            guard !Task.isCancelled, sessionID == sid else { return }

            let deliveryStatus: TranscriptionDeliveryStatus
            let failureDescription: String?
            switch injectionResult {
            case .success:
                deliveryStatus = .inserted
                failureDescription = nil
            case .cancelled:
                deliveryStatus = .cancelled
                failureDescription = L10n.tr("history.failure.cancelled")
            case .permissionDenied:
                copyToPasteboard(finalText)
                floatingPanel.show()
                floatingPanel.update(text: L10n.tr("status.inject.no_accessibility"))
                deliveryStatus = .copied
                failureDescription = L10n.tr("history.failure.no_accessibility")
            case .targetChanged:
                copyToPasteboard(finalText)
                floatingPanel.show()
                floatingPanel.update(text: L10n.tr("status.inject.target_changed"))
                deliveryStatus = .copied
                failureDescription = L10n.tr("history.failure.target_changed")
            case .pasteboardFailure:
                floatingPanel.show()
                floatingPanel.update(text: L10n.tr("status.inject.clipboard_error"))
                deliveryStatus = .failed
                failureDescription = L10n.tr("history.failure.clipboard_error")
            }

            saveTranscriptionRecord(
                id: sid,
                rawText: trimmed,
                dictionaryText: dictionaryText,
                finalText: finalText,
                language: language,
                profile: profile,
                deliveryStatus: deliveryStatus,
                processingNote: processingNote,
                failureDescription: failureDescription,
                hasRetryableAudio: false,
                target: target
            )

            if injectionResult == .success {
                if let deferredCloudValidation {
                    pendingValidationAudioURL = nil
                    startCloudValidation(
                        recordID: sid,
                        audioFileURL: deferredCloudValidation.audioFileURL,
                        config: deferredCloudValidation.config,
                        language: language,
                        recognitionHints: deferredCloudValidation.recognitionHints,
                        localText: trimmed
                    )
                }
                if postEditAutoEvolveEnabled,
                   let target,
                   !ContextPrivacyStore.shared.isPermanentlyProtected(frontmostContextApplication()) {
                    let injectedSnapshot = finalText
                    postEditObserver.observe(injectedText: injectedSnapshot, target: target) { [weak self] editedText in
                        guard let self else { return }
                        let result = CorrectionLearningStore.shared.recordPostEditObservation(
                            injectedText: injectedSnapshot,
                            editedText: editedText,
                            dictionary: ReplacementDictionary.shared
                        )
                        if !result.promoted.isEmpty {
                            let summary = result.promoted.map { "\($0.original)→\($0.replacement)" }.joined(separator: "、")
                            logger.info("[POST_EDIT_AUTO_EVOLVED] promotedCount=\(result.promoted.count, privacy: .public)")
                            if self.state == .idle {
                                self.showRetryStatus(L10n.fmt("status.learning.auto_learned", summary))
                            }
                        }
                    }
                }
            }

            if injectionResult == .cancelled {
                resetSession()
                return
            }

            if injectionResult != .success {
                guard await waitForActiveSession(nanoseconds: 1_500_000_000, sessionID: sid) else {
                    return
                }
                resetSession()
                return
            }

            // Show result panel if manual LLM refine is enabled
            if llmEnabled, !llmAutoRefine, LLMConfig.load() != nil {
                state = .result
                floatingPanel.setMode(.result)
                floatingPanel.update(text: finalText)
                floatingPanel.onRefine = { [weak self] in
                    self?.performLLMRefine()
                }
                floatingPanel.show()

                // Auto-dismiss after 3 seconds
                resultDismissTimer?.invalidate()
                resultDismissTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.state == .result, self.sessionID == sid else { return }
                        self.floatingPanel.hide()
                        self.state = .idle
                        self.sessionTarget = nil
                        self.resultDismissTimer = nil
                        self.updateStatusBarIcon(recording: false)
                    }
                }
            } else {
                state = .idle
            }

            updateStatusBarIcon(recording: false)
            sessionTask = nil
            if state != .result {
                sessionTarget = nil
            }
        }
    }

    private func refineBeforeInjection(
        fallbackText: String,
        sid: UUID,
        config: LLMConfig,
        profile: WritingProfile
    ) async throws -> String {
        let dictEntries = ReplacementDictionary.shared.entries
        let learnedHints = CorrectionLearningStore.shared.softCorrectionHints
        let language = selectedLanguage
        let refinementContext = capturedRefinementContext
        let refineTask = Task {
            try await self.llmRefiner.refine(
                fallbackText,
                language: language,
                config: config,
                dictionaryEntries: dictEntries,
                learnedHints: learnedHints,
                context: refinementContext,
                writingProfile: profile
            )
        }
        let refineTimeout = LongSessionBudgetPolicy.autoRefineTimeoutNanoseconds(forCharacterCount: fallbackText.count)
        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: refineTimeout)
                refineTask.cancel()
            } catch {
                // Cancellation means the refinement completed or the session ended.
            }
        }

        let refined: String
        do {
            refined = try await withTaskCancellationHandler(operation: {
                try await refineTask.value
            }, onCancel: {
                refineTask.cancel()
                timeoutTask.cancel()
            })
        } catch is CancellationError {
            timeoutTask.cancel()
            if Task.isCancelled {
                throw CancellationError()
            }
            throw AppFlowError.autoRefineTimedOut
        } catch {
            timeoutTask.cancel()
            throw error
        }
        timeoutTask.cancel()
        guard sessionID == sid else { return fallbackText }
        return refined.isEmpty ? fallbackText : refined
    }

    /// Manual refine triggered from result panel (kept for backward compatibility)
    private func performLLMRefine() {
        guard state == .result || state == .refining, let config = LLMConfig.load() else { return }
        resultDismissTimer?.invalidate()
        resultDismissTimer = nil
        sessionTask?.cancel()
        state = .refining
        floatingPanel.setMode(.refining)
        let sid = sessionID

        sessionTask = Task { @MainActor in
            defer {
                if sessionID == sid {
                    sessionTask = nil
                }
            }
            let dictEntries = ReplacementDictionary.shared.entries
            let learnedHints = CorrectionLearningStore.shared.softCorrectionHints
            do {
                let baseText = lastTranscribedText
                let refined = try await llmRefiner.refine(
                    baseText,
                    language: selectedLanguage,
                    config: config,
                    dictionaryEntries: dictEntries,
                    learnedHints: learnedHints,
                    context: capturedRefinementContext,
                    writingProfile: sessionWritingProfile
                )
                guard !Task.isCancelled, sessionID == sid else { return }
                logger.debug("After LLM refinement: \(refined, privacy: .private)")

                if refined != baseText {
                    lastTranscribedText = refined
                    copyToPasteboard(refined)
                    floatingPanel.update(text: L10n.tr("floating.manual_refine.copied"))
                } else {
                    floatingPanel.update(text: L10n.tr("floating.manual_refine.no_change"))
                }

                try? await Task.sleep(nanoseconds: 1_200_000_000)
            } catch {
                guard !Task.isCancelled, sessionID == sid else { return }
                logger.warning("LLM refinement failed: \(error.localizedDescription)")
                floatingPanel.update(text: L10n.fmt("floating.manual_refine.failed", error.localizedDescription))
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }

            guard !Task.isCancelled, sessionID == sid else { return }
            floatingPanel.hide()
            state = .idle
            sessionTarget = nil
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(text, forType: .string)
    }

    private func saveTranscriptionRecord(
        id: UUID,
        rawText: String,
        dictionaryText: String,
        finalText: String,
        language: String,
        profile: WritingProfile,
        deliveryStatus: TranscriptionDeliveryStatus,
        processingNote: String,
        failureDescription: String?,
        hasRetryableAudio: Bool,
        target: TextInjector.TargetSnapshot?
    ) {
        guard historyEnabled else { return }
        let record = TranscriptionRecord(
            id: id,
            rawText: rawText,
            dictionaryText: dictionaryText,
            finalText: finalText,
            language: language,
            cleanupLevel: profile.cleanupLevel,
            scenario: profile.scenario,
            deliveryStatus: deliveryStatus,
            targetApplication: target?.localizedName ?? capturedRefinementContext.appName,
            targetApplicationBundleID: target?.bundleIdentifier,
            usedContext: capturedRefinementContext.hasRichDisambiguationContext,
            processingNote: processingNote,
            failureDescription: failureDescription,
            hasRetryableAudio: hasRetryableAudio,
            stageDurations: pipelineStageDurations
        )
        TranscriptionHistory.shared.add(record)
        if deliveryStatus == .inserted || deliveryStatus == .copied {
            CorrectionLearningStore.shared.observe(
                rawText: rawText,
                finalText: finalText,
                existingDictionary: ReplacementDictionary.shared.entries
            )
        }
    }

    private func duplicateAudioForCloudValidation(from sourceURL: URL) -> URL? {
        let fileExtension = sourceURL.pathExtension.isEmpty ? "wav" : sourceURL.pathExtension
        let destinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceinput-cloud-validation-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return destinationURL
        } catch {
            logger.info("[CLOUD_VALIDATION_SKIPPED] Unable to retain local audio copy.")
            return nil
        }
    }

    private func startCloudValidation(
        recordID: UUID,
        audioFileURL: URL,
        config: ASRConfig,
        language: String,
        recognitionHints: [String],
        localText: String
    ) {
        let service = asrService
        Task { @MainActor [weak self] in
            defer { try? FileManager.default.removeItem(at: audioFileURL) }
            do {
                let cloudText = try await service.transcribe(
                    audioFileURL: audioFileURL,
                    config: config,
                    language: language,
                    recognitionHints: recognitionHints,
                    allowsRetry: false
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !Task.isCancelled else { return }
                let status = CloudValidationPolicy.status(local: localText, cloud: cloudText)
                logger.info(
                    "[CLOUD_VALIDATION_FINISHED] result=\(status.rawValue, privacy: .public)"
                )
                self?.updateCloudValidationRecord(
                    id: recordID,
                    status: status,
                    cloudText: cloudText.isEmpty ? nil : cloudText
                )
            } catch {
                guard !Task.isCancelled else { return }
                logger.info("[CLOUD_VALIDATION_UNAVAILABLE] Local input was not affected.")
                self?.updateCloudValidationRecord(
                    id: recordID,
                    status: .unavailable,
                    cloudText: nil
                )
            }
        }
    }

    private func updateCloudValidationRecord(
        id: UUID,
        status: CloudValidationStatus,
        cloudText: String?
    ) {
        guard historyEnabled,
              var record = TranscriptionHistory.shared.records.first(where: { $0.id == id }) else {
            return
        }
        record.cloudValidationStatus = status
        record.cloudValidatedText = cloudText
        switch status {
        case .verified:
            record.processingNote = L10n.tr("history.note.local_first_verified")
        case .differs:
            record.processingNote = L10n.tr("history.note.local_first_differs")
        case .unavailable:
            record.processingNote = L10n.tr("history.note.local_first_unavailable")
        }
        TranscriptionHistory.shared.update(record)
    }

    private func expandSnippetIfNeeded(
        _ text: String,
        processingNote: String,
        permitsRefinement: Bool
    ) -> (text: String, processingNote: String, shouldAttemptLLMRefinement: Bool) {
        switch VoiceSnippetStore.shared.expansion(for: text) {
        case .noMatch:
            return (text, processingNote, permitsRefinement)
        case .expanded(let snippet):
            return (
                snippet.content,
                L10n.fmt("history.note.snippet_expanded", snippet.trigger),
                false
            )
        case .ambiguous:
            return (
                text,
                L10n.tr("history.note.snippet_conflict"),
                permitsRefinement
            )
        }
    }

    private func restoreRawTextFromHistory(_ record: TranscriptionRecord) {
        guard state == .idle else { return }
        guard !record.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showRetryStatus(L10n.tr("status.restore_raw.empty"))
            return
        }
        guard let bundleIdentifier = record.targetApplicationBundleID,
              let application = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier == bundleIdentifier
              }) else {
            copyToPasteboard(record.rawText)
            showRetryStatus(L10n.tr("status.restore_raw.copied"))
            return
        }

        application.activate()
        let sid = UUID()
        sessionID = sid
        sessionTarget = nil
        state = .injecting
        rebuildMenu()

        sessionTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.waitForActiveSession(
                nanoseconds: 180_000_000,
                sessionID: sid
            ) else {
                return
            }
            guard let target = self.textInjector.captureTarget(),
                  target.bundleIdentifier == bundleIdentifier else {
                self.copyToPasteboard(record.rawText)
                self.finishManualRetrySession(sessionID: sid)
                self.showRetryStatus(L10n.tr("status.restore_raw.cannot_switch"))
                return
            }

            let result = await self.textInjector.inject(record.rawText, expectedTarget: target)
            guard !Task.isCancelled, self.sessionID == sid else { return }
            self.finishManualRetrySession(sessionID: sid)
            switch result {
            case .success:
                self.showRetryStatus(L10n.fmt("status.restore_raw.done", record.targetApplication ?? L10n.tr("common.target_app_fallback")))
            case .cancelled:
                return
            case .permissionDenied:
                self.copyToPasteboard(record.rawText)
                self.showRetryStatus(L10n.tr("status.restore_raw.no_accessibility"))
            case .targetChanged:
                self.copyToPasteboard(record.rawText)
                self.showRetryStatus(L10n.tr("status.restore_raw.target_changed"))
            case .pasteboardFailure:
                self.showRetryStatus(L10n.tr("status.restore_raw.failed"))
            }
        }
    }

    private func updateRecoveredRetryRecord(
        recordID: UUID?,
        rawText: String,
        dictionaryText: String,
        finalText: String,
        profile: WritingProfile
    ) {
        guard let recordID,
              var record = TranscriptionHistory.shared.records.first(where: { $0.id == recordID }) else {
            return
        }
        record.rawText = rawText
        record.dictionaryText = dictionaryText
        record.finalText = finalText
        record.cleanupLevel = profile.cleanupLevel
        record.scenario = profile.scenario
        record.deliveryStatus = .copied
        record.processingNote = L10n.tr("history.note.retry_completed")
        record.failureDescription = nil
        record.hasRetryableAudio = false
        record.stageDurations = pipelineStageDurations
        TranscriptionHistory.shared.update(record)
    }

    private func updateRetryRecordFailure(recordID: UUID?, error: Error) {
        guard let recordID,
              var record = TranscriptionHistory.shared.records.first(where: { $0.id == recordID }) else {
            return
        }
        record.deliveryStatus = .pendingRecovery
        record.processingNote = L10n.tr("history.note.retry_incomplete")
        record.failureDescription = L10n.fmt("history.failure.retry_failed", error.localizedDescription)
        record.hasRetryableAudio = AudioCacheManager.shared.hasRetryableAudio()
        TranscriptionHistory.shared.update(record)
    }

    private func showRetryStatus(_ text: String) {
        statusToastTask?.cancel()
        let sid = sessionID
        floatingPanel.setMode(.notice)
        floatingPanel.update(text: text)
        floatingPanel.show()
        statusToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled, self.state == .idle, self.sessionID == sid else { return }
            self.floatingPanel.hide()
            self.statusToastTask = nil
        }
    }

    private func finishManualRetrySession(sessionID expectedSessionID: UUID) {
        guard sessionID == expectedSessionID else { return }
        floatingPanel.hide()
        sessionTask = nil
        sessionTarget = nil
        state = .idle
        sessionID = UUID()
        rebuildMenu()
    }

    private func loggerRetryFailure(_ error: Error) {
        logger.warning("Manual cloud-ASR retry failed: \(error.localizedDescription, privacy: .private)")
    }

    private func resetSession() {
        postEditObserver.cancel()
        recordingElapsedTimer?.invalidate()
        recordingElapsedTimer = nil
        keyMonitor.isRecordingActive = false
        sessionLockedHandsFree = false
        resultDismissTimer?.invalidate()
        resultDismissTimer = nil
        statusToastTask?.cancel()
        statusToastTask = nil
        sessionID = UUID()
        sessionTask?.cancel()
        sessionTask = nil
        cancelAppleFinalizeTask(cancelRecognizer: true)
        sessionHasAppleRecognizer = false
        sessionTarget = nil
        audioEngine.stop()
        audioEngine.cleanupRecordedFile()
        floatingPanel.hide()
        state = .idle

        // Update status bar icon back to idle state
        updateStatusBarIcon(recording: false)
    }

    private func awaitAppleFinalizedFallback(
        available: Bool,
        applePreview: String,
        timeoutNanoseconds: UInt64
    ) async -> String {
        guard available else { return "" }
        let appleFinal = await currentAppleFinalizedText(timeoutNanoseconds: timeoutNanoseconds)
        return bestNonEmptyText(appleFinal, speechRecognizer.lastPartialText, applePreview)
    }

    private func startAppleFinalizeTask(sessionID expectedSessionID: UUID) {
        appleFinalizeTask?.cancel()
        appleFinalizedText = nil
        let recognizer = speechRecognizer
        appleFinalizeTask = Task { @MainActor [weak self] in
            let text = (try? await recognizer.finish()) ?? ""
            guard let self, self.sessionID == expectedSessionID, !Task.isCancelled else {
                return text
            }
            self.appleFinalizedText = text
            return text
        }
    }

    private func cancelAppleFinalizeTask(cancelRecognizer: Bool) {
        appleFinalizeTask?.cancel()
        appleFinalizeTask = nil
        appleFinalizedText = nil
        if cancelRecognizer {
            speechRecognizer.cancel()
        }
    }

    private func currentAppleFinalizedText(timeoutNanoseconds: UInt64) async -> String {
        if let appleFinalizedText {
            return appleFinalizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let finalizeTask = appleFinalizeTask else {
            return speechRecognizer.lastPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let timedResult = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await finalizeTask.value
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return (timedResult ?? appleFinalizedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func logPipelineStage(_ stage: String, since start: TimeInterval) {
        guard start > 0 else { return }
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        pipelineStageDurations[stage] = milliseconds
        logger.info("[PIPELINE_STAGE] stage=\(stage, privacy: .public) elapsedMs=\(milliseconds, privacy: .public)")
    }

    private func bestNonEmptyText(_ candidates: String...) -> String {
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    private enum CloudTranscriptionOutcome {
        case transcript(String)
        case timedOut
        case failed(String)
    }

    private struct DeferredCloudValidation {
        let audioFileURL: URL
        let config: ASRConfig
        let recognitionHints: [String]
    }

    private func transcribeWithDeadline(
        audioFileURL: URL,
        config: ASRConfig,
        language: String,
        recognitionHints: [String],
        deadlineNanoseconds: UInt64
    ) async -> CloudTranscriptionOutcome {
        let service = asrService
        return await withTaskGroup(of: CloudTranscriptionOutcome.self) { group in
            group.addTask {
                do {
                    return .transcript(
                        try await service.transcribe(
                            audioFileURL: audioFileURL,
                            config: config,
                            language: language,
                            recognitionHints: recognitionHints,
                            allowsRetry: false
                        )
                    )
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: deadlineNanoseconds)
                    return .timedOut
                } catch {
                    return .timedOut
                }
            }

            let outcome = await group.next() ?? .timedOut
            group.cancelAll()
            return outcome
        }
    }

    private func waitForActiveSession(nanoseconds: UInt64, sessionID expectedSessionID: UUID) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
        } catch {
            return false
        }

        return !Task.isCancelled && sessionID == expectedSessionID
    }

    private enum AppFlowError: LocalizedError {
        case autoRefineTimedOut

        var errorDescription: String? {
            switch self {
            case .autoRefineTimedOut:
                return L10n.tr("appflow.error.auto_refine_timed_out")
            }
        }
    }

    private enum RetryFlowError: LocalizedError {
        case emptyTranscript

        var errorDescription: String? {
            switch self {
            case .emptyTranscript:
                return L10n.tr("retryflow.error.empty_transcript")
            }
        }
    }
}
