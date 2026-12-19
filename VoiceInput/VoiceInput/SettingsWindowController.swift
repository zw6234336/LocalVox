import Cocoa

final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {

    // MARK: - UI Properties

    // Persistent Header & Tabs
    private var headerTitleLabel: NSTextField!
    private var headerSubtitleLabel: NSTextField!
    private var interfaceLanguageLabel: NSTextField!
    private var interfaceLanguagePopup: NSPopUpButton!
    private var tabSegmentedControl: NSSegmentedControl!
    private var tabViews: [NSView] = []

    // Tab 0: General
    private var triggerTitleLabel: NSTextField!
    private var triggerHintLabel: NSTextField!
    private var recordingTriggerValueLabel: NSTextField!
    private var recordingTriggerCaptureButton: NSButton!
    private var recordingTriggerResetButton: NSButton!
    private var handsFreeCheckbox: NSButton!
    private var selectedRecordingTrigger: KeyMonitor.Trigger = .defaultTrigger
    private var recordingTriggerCaptureMonitor: Any?
    private var isCapturingRecordingTrigger = false

    private var recognitionSectionTitleLabel: NSTextField!
    private var recognitionSectionHintLabel: NSTextField!
    private var recognitionModeLabel: NSTextField!
    private var recognitionModePopup: NSPopUpButton!
    private var skipAppleSpeechCheckbox: NSButton!

    private var toolsSectionTitleLabel: NSTextField!
    private var toolsSectionHintLabel: NSTextField!
    private var hudThemeLabel: NSTextField!
    private var hudThemePopup: NSPopUpButton!
    private var historyEnabledCheckbox: NSButton!
    private var snippetsButton: NSButton!
    private var normalizeWhitespaceButton: NSButton!
    private var markdownListButton: NSButton!
    private var transformNoteLabel: NSTextField!

    // Tab 1: Models (ASR & LLM)
    private var asrSectionTitleLabel: NSTextField!
    private var asrSectionHintLabel: NSTextField!
    private var asrProviderLabel: NSTextField!
    private var asrURLLabel: NSTextField!
    private var asrKeyLabel: NSTextField!
    private var asrModelLabel: NSTextField!
    private var asrClearButton: NSButton!
    private var asrProviderPopup: NSPopUpButton!
    private var asrURLField: NSTextField!
    private var asrKeyField: NSSecureTextField!
    private var asrKeyPlainField: NSTextField!
    private var asrKeyEyeButton: NSButton!
    private var asrKeyVisible: Bool = false
    private var asrModelField: NSTextField!
    private var asrTestButton: NSButton!
    private var asrStatusLabel: NSTextField!
    private var asrStatusIndicator: NSImageView!

    private var llmSectionTitleLabel: NSTextField!
    private var llmSectionHintLabel: NSTextField!
    private var llmEnabledCheckbox: NSButton!
    private var llmAutoRefineCheckbox: NSButton!
    private var llmURLLabel: NSTextField!
    private var llmKeyLabel: NSTextField!
    private var llmModelLabel: NSTextField!
    private var llmClearButton: NSButton!
    private var llmURLField: NSTextField!
    private var llmKeyField: NSSecureTextField!
    private var llmKeyPlainField: NSTextField!
    private var llmKeyEyeButton: NSButton!
    private var llmKeyVisible: Bool = false
    private var llmModelField: NSTextField!
    private var llmTestButton: NSButton!
    private var llmStatusLabel: NSTextField!
    private var llmStatusIndicator: NSImageView!

    // Tab 2: Dictionary & Learning
    private var learningSectionTitleLabel: NSTextField!
    private var learningSectionHintLabel: NSTextField!
    private var postEditAutoEvolveCheckbox: NSButton!
    private var correctionLearningCheckbox: NSButton!
    private var reviewSuggestionsButton: NSButton!

    private var dictSectionTitleLabel: NSTextField!
    private var dictSectionHintLabel: NSTextField!
    private var vocabLabel: NSTextField!
    private var vocabField: NSTextField!
    private var dictAddButton: NSButton!
    private var dictRemoveButton: NSButton!
    private var dictOriginalColumn: NSTableColumn!
    private var dictReplacementColumn: NSTableColumn!
    private var dictTableView: NSTableView!
    private var dictEntries: [ReplacementEntry] = []

    // Tab 3: Privacy & Diagnostics
    private var privacySectionTitleLabel: NSTextField!
    private var privacySectionHintLabel: NSTextField!
    private var conversationContextCheckbox: NSButton!
    private var clipboardContextCheckbox: NSButton!
    private var recentAppBlockButton: NSButton!
    private var clearAppBlocksButton: NSButton!
    private var privacyNoteLabel: NSTextField!
    private var recentExternalApplication: ContextApplication?

    private var diagnosticsSectionTitleLabel: NSTextField!
    private var diagnosticsSectionHintLabel: NSTextField!
    private var permissionDiagnosticsButton: NSButton!
    private var inputDiagnosticsButton: NSButton!
    private var resetInputAdapterButton: NSButton!

    // Bottom bar & Async tasks
    private var saveButton: NSButton!
    private var saveStatusLabel: NSTextField!
    private var saveStatusWorkItem: DispatchWorkItem?
    private var asrTestTask: Task<Void, Never>?
    private var llmTestTask: Task<Void, Never>?

    // MARK: - Callbacks

    var onRecordingTriggerChanged: ((KeyMonitor.Trigger) -> Void)?
    var onRecordingTriggerCaptureChanged: ((Bool) -> Void)?
    var onPreferencesChanged: (() -> Void)?
    var onHUDThemeChanged: ((FloatingHUDTheme) -> Void)?
    var onRecognitionModeChanged: (() -> Void)?
    var onOpenSnippets: (() -> Void)?
    var onTransformClipboard: ((SelectionTransform) -> Void)?
    var onOpenLearningSuggestions: (() -> Void)?
    var onShowPermissionDiagnostics: (() -> Void)?
    var onShowTextInjectionDiagnostics: (() -> Void)?
    var onResetInputAdapters: (() -> Void)?

    // MARK: - UserDefaults Keys

    private enum PreferenceKey {
        static let handsFreeMode = "handsFreeMode"
        static let recognitionMode = "recognitionMode"
        static let disableAppleSpeechPreview = "disableAppleSpeechPreview"
        static let historyEnabled = "historyEnabled"
        static let llmEnabled = "llmEnabled"
        static let llmAutoRefine = "llmAutoRefine"
        static let postEditAutoEvolve = "postEditAutoEvolveEnabled"
        static let conversationContext = "llmConversationContextEnabled"
        static let clipboardContext = "llmClipboardContextEnabled"
    }

    // MARK: - Layout Constants

    private let windowWidth: CGFloat = 680
    private let windowHeight: CGFloat = 650
    private let cardInset: CGFloat = 16
    private let padding: CGFloat = 28
    private let labelWidth: CGFloat = 104
    private var fieldX: CGFloat { padding + labelWidth + 8 }
    private var fieldWidth: CGFloat { windowWidth - padding * 2 - labelWidth - 8 }
    private let fieldHeight: CGFloat = 24

    // MARK: - Init

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 650),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("settings.window.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true

        self.init(window: window)
        window.delegate = self
        setupUI()
        loadSettings()
    }

    var selectedTabIndex: Int {
        tabSegmentedControl?.selectedSegment ?? 0
    }

    func selectTab(_ index: Int) {
        guard tabViews.indices.contains(index) else { return }
        tabSegmentedControl?.selectedSegment = index
        for (i, view) in tabViews.enumerated() {
            view.isHidden = (i != index)
        }
    }

    // MARK: - UI Setup

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        // Persistent Header
        let headerIcon = NSImageView(frame: NSRect(x: padding, y: 594, width: 30, height: 30))
        headerIcon.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil)
        headerIcon.contentTintColor = .controlAccentColor
        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(headerIcon)

        headerTitleLabel = NSTextField(labelWithString: L10n.tr("settings.header.title"))
        headerTitleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        headerTitleLabel.frame = NSRect(x: padding + 40, y: 598, width: 300, height: 28)
        contentView.addSubview(headerTitleLabel)

        interfaceLanguageLabel = NSTextField(labelWithString: L10n.tr("settings.interface_language.label"))
        interfaceLanguageLabel.alignment = .right
        interfaceLanguageLabel.font = .systemFont(ofSize: 12)
        interfaceLanguageLabel.textColor = .secondaryLabelColor
        interfaceLanguageLabel.frame = NSRect(x: windowWidth - padding - 180 - 94, y: 601, width: 90, height: 18)
        contentView.addSubview(interfaceLanguageLabel)

        interfaceLanguagePopup = NSPopUpButton(frame: NSRect(x: windowWidth - padding - 180, y: 597, width: 180, height: 26), pullsDown: false)
        for language in AppInterfaceLanguage.allCases {
            interfaceLanguagePopup.addItem(withTitle: language.displayName)
        }
        interfaceLanguagePopup.target = self
        interfaceLanguagePopup.action = #selector(interfaceLanguageChanged)
        contentView.addSubview(interfaceLanguagePopup)

        headerSubtitleLabel = NSTextField(labelWithString: L10n.tr("settings.header.subtitle"))
        headerSubtitleLabel.font = .systemFont(ofSize: 12)
        headerSubtitleLabel.textColor = .secondaryLabelColor
        headerSubtitleLabel.lineBreakMode = .byTruncatingTail
        headerSubtitleLabel.frame = NSRect(x: padding + 40, y: 576, width: windowWidth - padding - 40 - padding, height: 17)
        contentView.addSubview(headerSubtitleLabel)

        tabSegmentedControl = NSSegmentedControl(
            labels: [
                L10n.tr("settings.tab.general"),
                L10n.tr("settings.tab.models"),
                L10n.tr("settings.tab.dictionary"),
                L10n.tr("settings.tab.privacy"),
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabSegmentChanged)
        )
        tabSegmentedControl.frame = NSRect(x: (windowWidth - 560) / 2, y: 532, width: 560, height: 28)
        tabSegmentedControl.selectedSegment = 0
        contentView.addSubview(tabSegmentedControl)

        contentView.addSubview(makeSeparator(y: 520))

        // Tab containers
        let containerFrame = NSRect(x: 0, y: 60, width: windowWidth, height: 460)
        let generalView = NSView(frame: containerFrame)
        let modelsView = NSView(frame: containerFrame)
        let dictionaryView = NSView(frame: containerFrame)
        let privacyView = NSView(frame: containerFrame)
        tabViews = [generalView, modelsView, dictionaryView, privacyView]

        setupGeneralTab(in: generalView)
        setupModelsTab(in: modelsView)
        setupDictionaryTab(in: dictionaryView)
        setupPrivacyTab(in: privacyView)

        for view in tabViews {
            contentView.addSubview(view)
        }
        selectTab(0)

        // Bottom Save Bar
        contentView.addSubview(makeSeparator(y: 56))

        let bottomY: CGFloat = 12
        saveButton = NSButton(title: L10n.tr("settings.save_button"), target: self, action: #selector(saveSettings))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.controlSize = .large
        saveButton.frame = NSRect(x: windowWidth - padding - 140, y: bottomY, width: 140, height: 32)
        contentView.addSubview(saveButton)

        saveStatusLabel = NSTextField(labelWithString: "")
        saveStatusLabel.font = NSFont.systemFont(ofSize: 12)
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.lineBreakMode = .byTruncatingMiddle
        saveStatusLabel.frame = NSRect(x: padding, y: bottomY + 7, width: windowWidth - padding * 2 - 152, height: 18)
        contentView.addSubview(saveStatusLabel)
    }

    private func setupGeneralTab(in view: NSView) {
        // Card 1: Trigger Key & Hands-Free
        view.addSubview(makeSectionCard(y: 336, height: 114))

        let triggerIcon = NSImageView(frame: NSRect(x: padding, y: 418, width: 18, height: 18))
        triggerIcon.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        triggerIcon.contentTintColor = .controlAccentColor
        triggerIcon.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(triggerIcon)

        triggerTitleLabel = NSTextField(labelWithString: L10n.tr("settings.trigger.title"))
        triggerTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        triggerTitleLabel.frame = NSRect(x: padding + 26, y: 417, width: 136, height: 20)
        view.addSubview(triggerTitleLabel)

        recordingTriggerValueLabel = NSTextField(labelWithString: "")
        recordingTriggerValueLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        recordingTriggerValueLabel.textColor = .labelColor
        recordingTriggerValueLabel.frame = NSRect(x: padding + 168, y: 417, width: 140, height: 20)
        view.addSubview(recordingTriggerValueLabel)

        recordingTriggerCaptureButton = NSButton(title: L10n.tr("settings.trigger.rebind"), target: self, action: #selector(beginRecordingTriggerCapture))
        recordingTriggerCaptureButton.bezelStyle = .rounded
        recordingTriggerCaptureButton.frame = NSRect(x: windowWidth - padding - 104 - 8 - 104, y: 413, width: 104, height: 28)
        recordingTriggerCaptureButton.toolTip = L10n.tr("settings.trigger.rebind.tooltip")
        view.addSubview(recordingTriggerCaptureButton)

        recordingTriggerResetButton = NSButton(title: L10n.tr("settings.trigger.reset_fn"), target: self, action: #selector(resetRecordingTrigger))
        recordingTriggerResetButton.bezelStyle = .rounded
        recordingTriggerResetButton.frame = NSRect(x: windowWidth - padding - 104, y: 413, width: 104, height: 28)
        view.addSubview(recordingTriggerResetButton)

        triggerHintLabel = NSTextField(labelWithString: L10n.tr("settings.trigger.hint"))
        triggerHintLabel.font = .systemFont(ofSize: 11)
        triggerHintLabel.textColor = .secondaryLabelColor
        triggerHintLabel.frame = NSRect(x: padding + 26, y: 392, width: windowWidth - padding * 2 - 26, height: 16)
        view.addSubview(triggerHintLabel)

        handsFreeCheckbox = makeCheckbox(
            title: L10n.tr("menu.hotkey.handsfree"),
            frame: NSRect(x: padding + 24, y: 354, width: windowWidth - padding * 2 - 24, height: 22),
            action: #selector(handsFreeChanged)
        )
        view.addSubview(handsFreeCheckbox)

        // Card 2: Recognition Strategy
        view.addSubview(makeSectionCard(y: 200, height: 126))

        let recognitionHeader = layoutSectionHeader(
            in: view,
            y: 298,
            title: L10n.tr("settings.general.recognition.title"),
            hint: L10n.tr("settings.general.recognition.hint"),
            symbolName: "waveform"
        )
        recognitionSectionTitleLabel = recognitionHeader.titleLabel
        recognitionSectionHintLabel = recognitionHeader.hintLabel

        recognitionModeLabel = makeLabel(L10n.tr("settings.general.recognition.mode_label"), y: 242)
        view.addSubview(recognitionModeLabel)

        recognitionModePopup = NSPopUpButton(frame: NSRect(x: fieldX, y: 240, width: fieldWidth, height: 26), pullsDown: false)
        for mode in RecognitionMode.allCases {
            recognitionModePopup.addItem(withTitle: mode.displayName)
        }
        recognitionModePopup.target = self
        recognitionModePopup.action = #selector(recognitionModeChanged)
        view.addSubview(recognitionModePopup)

        skipAppleSpeechCheckbox = makeCheckbox(
            title: L10n.tr("menu.recognition.skip_apple_speech"),
            frame: NSRect(x: fieldX, y: 212, width: fieldWidth, height: 22),
            action: #selector(skipAppleSpeechChanged)
        )
        view.addSubview(skipAppleSpeechCheckbox)

        // Card 3: Appearance, History & Quick Tools
        view.addSubview(makeSectionCard(y: 12, height: 178))

        let toolsHeader = layoutSectionHeader(
            in: view,
            y: 162,
            title: L10n.tr("settings.general.tools.title"),
            hint: L10n.tr("settings.general.tools.hint"),
            symbolName: "wand.and.stars"
        )
        toolsSectionTitleLabel = toolsHeader.titleLabel
        toolsSectionHintLabel = toolsHeader.hintLabel

        hudThemeLabel = makeLabel(L10n.tr("settings.hud_theme.label"), y: 110)
        view.addSubview(hudThemeLabel)

        hudThemePopup = NSPopUpButton(frame: NSRect(x: fieldX, y: 108, width: fieldWidth, height: 26), pullsDown: false)
        for theme in FloatingHUDTheme.allCases {
            hudThemePopup.addItem(withTitle: theme.displayName)
        }
        hudThemePopup.target = self
        hudThemePopup.action = #selector(hudThemeChanged)
        view.addSubview(hudThemePopup)

        historyEnabledCheckbox = makeCheckbox(
            title: L10n.tr("menu.history.save"),
            frame: NSRect(x: padding, y: 76, width: windowWidth - padding * 2, height: 22),
            action: #selector(historyEnabledChanged)
        )
        view.addSubview(historyEnabledCheckbox)

        snippetsButton = NSButton(title: L10n.tr("menu.snippets"), target: self, action: #selector(openSnippetsAction))
        snippetsButton.bezelStyle = .rounded
        snippetsButton.frame = NSRect(x: padding, y: 40, width: 180, height: 28)
        view.addSubview(snippetsButton)

        normalizeWhitespaceButton = NSButton(title: SelectionTransform.normalizeWhitespace.displayName, target: self, action: #selector(normalizeWhitespaceAction))
        normalizeWhitespaceButton.bezelStyle = .rounded
        normalizeWhitespaceButton.toolTip = SelectionTransform.normalizeWhitespace.detail
        normalizeWhitespaceButton.frame = NSRect(x: padding + 190, y: 40, width: 206, height: 28)
        view.addSubview(normalizeWhitespaceButton)

        markdownListButton = NSButton(title: SelectionTransform.markdownList.displayName, target: self, action: #selector(markdownListAction))
        markdownListButton.bezelStyle = .rounded
        markdownListButton.toolTip = SelectionTransform.markdownList.detail
        markdownListButton.frame = NSRect(x: windowWidth - padding - 218, y: 40, width: 218, height: 28)
        view.addSubview(markdownListButton)

        transformNoteLabel = NSTextField(labelWithString: L10n.tr("menu.clipboard_transform.note"))
        transformNoteLabel.font = .systemFont(ofSize: 11)
        transformNoteLabel.textColor = .secondaryLabelColor
        transformNoteLabel.frame = NSRect(x: padding, y: 18, width: windowWidth - padding * 2, height: 15)
        view.addSubview(transformNoteLabel)
    }

    private func setupModelsTab(in view: NSView) {
        // Card 1: ASR
        view.addSubview(makeSectionCard(y: 224, height: 226))

        let asrHeader = layoutSectionHeader(in: view, y: 420, title: L10n.tr("settings.asr.title"), hint: L10n.tr("settings.asr.hint"), iconName: "ASRIcon")
        asrSectionTitleLabel = asrHeader.titleLabel
        asrSectionHintLabel = asrHeader.hintLabel

        var y: CGFloat = 364
        asrProviderLabel = makeLabel(L10n.tr("settings.asr.provider"), y: y)
        view.addSubview(asrProviderLabel)
        asrProviderPopup = NSPopUpButton(frame: NSRect(x: fieldX, y: y - 2, width: fieldWidth, height: 28), pullsDown: false)
        for provider in ASRProvider.allCases {
            asrProviderPopup.addItem(withTitle: provider.displayName)
        }
        asrProviderPopup.target = self
        asrProviderPopup.action = #selector(asrProviderChanged)
        view.addSubview(asrProviderPopup)

        y -= 32
        asrURLLabel = makeLabel(L10n.tr("settings.asr.api_url"), y: y)
        view.addSubview(asrURLLabel)
        asrURLField = makeTextField(placeholder: "https://api.openai.com/v1/audio/transcriptions", y: y)
        view.addSubview(asrURLField)

        y -= 32
        asrKeyLabel = makeLabel(L10n.tr("settings.asr.api_key"), y: y)
        view.addSubview(asrKeyLabel)
        let keyFieldWidth = fieldWidth - 28
        asrKeyField = NSSecureTextField()
        asrKeyField.placeholderString = L10n.tr("settings.asr.key_placeholder.default")
        asrKeyField.frame = NSRect(x: fieldX, y: y, width: keyFieldWidth, height: fieldHeight)
        asrKeyField.bezelStyle = .roundedBezel
        view.addSubview(asrKeyField)

        asrKeyPlainField = NSTextField()
        asrKeyPlainField.placeholderString = L10n.tr("settings.asr.key_placeholder.default")
        asrKeyPlainField.frame = NSRect(x: fieldX, y: y, width: keyFieldWidth, height: fieldHeight)
        asrKeyPlainField.bezelStyle = .roundedBezel
        asrKeyPlainField.isHidden = true
        view.addSubview(asrKeyPlainField)

        asrKeyEyeButton = makeEyeButton(x: fieldX + keyFieldWidth + 4, y: y, action: #selector(toggleASRKeyVisibility))
        view.addSubview(asrKeyEyeButton)

        y -= 32
        asrModelLabel = makeLabel(L10n.tr("settings.asr.model"), y: y)
        view.addSubview(asrModelLabel)
        asrModelField = makeTextField(placeholder: "glm-asr-2512", y: y)
        view.addSubview(asrModelField)

        y -= 34
        asrTestButton = NSButton(title: L10n.tr("settings.asr.test_connection"), target: self, action: #selector(testASR))
        asrTestButton.bezelStyle = .rounded
        asrTestButton.frame = NSRect(x: windowWidth - padding - 122, y: y, width: 122, height: 28)
        if let icon = NSImage(named: "TestIcon") {
            icon.size = NSSize(width: 14, height: 14)
            asrTestButton.image = icon
            asrTestButton.imagePosition = .imageLeading
        }
        view.addSubview(asrTestButton)

        asrClearButton = NSButton(title: L10n.tr("common.clear_fields"), target: self, action: #selector(clearASR))
        asrClearButton.bezelStyle = .rounded
        asrClearButton.frame = NSRect(x: windowWidth - padding - 122 - 8 - 76, y: y, width: 76, height: 28)
        view.addSubview(asrClearButton)

        asrStatusLabel = NSTextField(labelWithString: "")
        asrStatusLabel.font = NSFont.systemFont(ofSize: 11)
        asrStatusLabel.textColor = .secondaryLabelColor
        asrStatusLabel.lineBreakMode = .byTruncatingMiddle
        asrStatusLabel.frame = NSRect(x: padding + 20, y: y + 4, width: windowWidth - padding * 2 - 20 - 122 - 8 - 76 - 12, height: 18)
        view.addSubview(asrStatusLabel)

        asrStatusIndicator = NSImageView(frame: NSRect(x: padding, y: y + 4, width: 16, height: 16))
        asrStatusIndicator.imageScaling = .scaleProportionallyUpOrDown
        asrStatusIndicator.isHidden = true
        view.addSubview(asrStatusIndicator)

        // Card 2: LLM
        view.addSubview(makeSectionCard(y: 8, height: 206))

        let llmHeader = layoutSectionHeader(in: view, y: 186, title: L10n.tr("settings.llm.title"), hint: L10n.tr("settings.llm.hint"), iconName: "LLMIcon")
        llmSectionTitleLabel = llmHeader.titleLabel
        llmSectionHintLabel = llmHeader.hintLabel

        llmEnabledCheckbox = makeCheckbox(
            title: L10n.tr("menu.ai_refinement.enable"),
            frame: NSRect(x: fieldX, y: 138, width: 230, height: 20),
            action: #selector(llmEnabledChanged)
        )
        view.addSubview(llmEnabledCheckbox)

        llmAutoRefineCheckbox = makeCheckbox(
            title: L10n.tr("menu.ai_refinement.auto"),
            frame: NSRect(x: fieldX + 238, y: 138, width: 274, height: 20),
            action: #selector(llmAutoRefineChanged)
        )
        view.addSubview(llmAutoRefineCheckbox)

        y = 108
        llmURLLabel = makeLabel(L10n.tr("settings.asr.api_url"), y: y)
        view.addSubview(llmURLLabel)
        llmURLField = makeTextField(placeholder: "https://api.openai.com/v1", y: y)
        view.addSubview(llmURLField)

        y -= 30
        llmKeyLabel = makeLabel(L10n.tr("settings.asr.api_key"), y: y)
        view.addSubview(llmKeyLabel)
        llmKeyField = NSSecureTextField()
        llmKeyField.placeholderString = L10n.tr("settings.llm.key_placeholder.default")
        llmKeyField.frame = NSRect(x: fieldX, y: y, width: keyFieldWidth, height: fieldHeight)
        llmKeyField.bezelStyle = .roundedBezel
        view.addSubview(llmKeyField)

        llmKeyPlainField = NSTextField()
        llmKeyPlainField.placeholderString = L10n.tr("settings.llm.key_placeholder.default")
        llmKeyPlainField.frame = NSRect(x: fieldX, y: y, width: keyFieldWidth, height: fieldHeight)
        llmKeyPlainField.bezelStyle = .roundedBezel
        llmKeyPlainField.isHidden = true
        view.addSubview(llmKeyPlainField)

        llmKeyEyeButton = makeEyeButton(x: fieldX + keyFieldWidth + 4, y: y, action: #selector(toggleLLMKeyVisibility))
        view.addSubview(llmKeyEyeButton)

        y -= 30
        llmModelLabel = makeLabel(L10n.tr("settings.asr.model"), y: y)
        view.addSubview(llmModelLabel)
        llmModelField = makeTextField(placeholder: "gpt-4o-mini", y: y)
        view.addSubview(llmModelField)

        y -= 34
        llmTestButton = NSButton(title: L10n.tr("settings.asr.test_connection"), target: self, action: #selector(testLLM))
        llmTestButton.bezelStyle = .rounded
        llmTestButton.frame = NSRect(x: windowWidth - padding - 122, y: y, width: 122, height: 28)
        if let icon = NSImage(named: "TestIcon") {
            icon.size = NSSize(width: 14, height: 14)
            llmTestButton.image = icon
            llmTestButton.imagePosition = .imageLeading
        }
        view.addSubview(llmTestButton)

        llmClearButton = NSButton(title: L10n.tr("common.clear_fields"), target: self, action: #selector(clearLLM))
        llmClearButton.bezelStyle = .rounded
        llmClearButton.frame = NSRect(x: windowWidth - padding - 122 - 8 - 76, y: y, width: 76, height: 28)
        view.addSubview(llmClearButton)

        llmStatusLabel = NSTextField(labelWithString: "")
        llmStatusLabel.font = NSFont.systemFont(ofSize: 11)
        llmStatusLabel.textColor = .secondaryLabelColor
        llmStatusLabel.lineBreakMode = .byTruncatingMiddle
        llmStatusLabel.frame = NSRect(x: padding + 20, y: y + 4, width: windowWidth - padding * 2 - 20 - 122 - 8 - 76 - 12, height: 18)
        view.addSubview(llmStatusLabel)

        llmStatusIndicator = NSImageView(frame: NSRect(x: padding, y: y + 4, width: 16, height: 16))
        llmStatusIndicator.imageScaling = .scaleProportionallyUpOrDown
        llmStatusIndicator.isHidden = true
        view.addSubview(llmStatusIndicator)
    }

    private func setupDictionaryTab(in view: NSView) {
        // Card 1: Personal Learning
        view.addSubview(makeSectionCard(y: 324, height: 126))

        let learningHeader = layoutSectionHeader(
            in: view,
            y: 422,
            title: L10n.tr("menu.personal_learning"),
            hint: L10n.tr("settings.learning.hint"),
            symbolName: "brain"
        )
        learningSectionTitleLabel = learningHeader.titleLabel
        learningSectionHintLabel = learningHeader.hintLabel

        postEditAutoEvolveCheckbox = makeCheckbox(
            title: L10n.tr("menu.learning.auto_evolve"),
            frame: NSRect(x: padding, y: 368, width: windowWidth - padding * 2, height: 20),
            action: #selector(postEditAutoEvolveChanged)
        )
        view.addSubview(postEditAutoEvolveCheckbox)

        correctionLearningCheckbox = makeCheckbox(
            title: L10n.tr("menu.learning.generate_suggestions"),
            frame: NSRect(x: padding, y: 338, width: 390, height: 20),
            action: #selector(correctionLearningChanged)
        )
        view.addSubview(correctionLearningCheckbox)

        reviewSuggestionsButton = NSButton(title: L10n.tr("menu.learning.view_suggestions"), target: self, action: #selector(openLearningSuggestionsAction))
        reviewSuggestionsButton.bezelStyle = .rounded
        reviewSuggestionsButton.frame = NSRect(x: windowWidth - padding - 220, y: 334, width: 220, height: 28)
        view.addSubview(reviewSuggestionsButton)

        // Card 2: Replacement Dictionary
        view.addSubview(makeSectionCard(y: 10, height: 302))

        let dictHeader = layoutSectionHeader(in: view, y: 282, title: L10n.tr("settings.dict.title"), hint: L10n.tr("settings.dict.hint"), iconName: "DictionaryIcon")
        dictSectionTitleLabel = dictHeader.titleLabel
        dictSectionHintLabel = dictHeader.hintLabel

        vocabLabel = makeLabel(L10n.tr("settings.dict.vocab_label"), y: 230)
        view.addSubview(vocabLabel)

        vocabField = makeTextField(placeholder: L10n.tr("settings.dict.vocab_placeholder"), y: 230)
        vocabField.toolTip = L10n.tr("settings.dict.vocab_tooltip")
        view.addSubview(vocabField)

        dictAddButton = NSButton(title: L10n.tr("common.add"), target: self, action: #selector(addDictEntry))
        dictAddButton.bezelStyle = .rounded
        dictAddButton.frame = NSRect(x: padding, y: 196, width: 84, height: 24)
        view.addSubview(dictAddButton)

        dictRemoveButton = NSButton(title: L10n.tr("common.delete"), target: self, action: #selector(removeDictEntry))
        dictRemoveButton.bezelStyle = .rounded
        dictRemoveButton.frame = NSRect(x: padding + 92, y: 196, width: 84, height: 24)
        view.addSubview(dictRemoveButton)

        let tableWidth = windowWidth - padding * 2
        let dictScrollView = NSScrollView(frame: NSRect(x: padding, y: 20, width: tableWidth, height: 168))
        dictScrollView.hasVerticalScroller = true
        dictScrollView.borderType = .bezelBorder
        dictScrollView.autohidesScrollers = true

        dictTableView = NSTableView()
        dictTableView.delegate = self
        dictTableView.dataSource = self
        dictTableView.rowHeight = 28
        dictTableView.gridStyleMask = [.solidHorizontalGridLineMask]
        dictTableView.allowsMultipleSelection = false
        dictTableView.usesAlternatingRowBackgroundColors = true

        let colWidth = (tableWidth - 4) / 2
        dictOriginalColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("original"))
        dictOriginalColumn.title = L10n.tr("settings.dict.col.original")
        dictOriginalColumn.width = colWidth
        dictOriginalColumn.isEditable = true
        dictTableView.addTableColumn(dictOriginalColumn)

        dictReplacementColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("replacement"))
        dictReplacementColumn.title = L10n.tr("settings.dict.col.replacement")
        dictReplacementColumn.width = colWidth
        dictReplacementColumn.isEditable = true
        dictTableView.addTableColumn(dictReplacementColumn)

        dictScrollView.documentView = dictTableView
        view.addSubview(dictScrollView)
    }

    private func setupPrivacyTab(in view: NSView) {
        // Card 1: Context & Privacy
        view.addSubview(makeSectionCard(y: 214, height: 236))

        let privacyHeader = layoutSectionHeader(
            in: view,
            y: 420,
            title: L10n.tr("menu.context_privacy"),
            hint: L10n.tr("settings.privacy.hint"),
            symbolName: "hand.raised"
        )
        privacySectionTitleLabel = privacyHeader.titleLabel
        privacySectionHintLabel = privacyHeader.hintLabel

        conversationContextCheckbox = makeCheckbox(
            title: L10n.tr("menu.context_privacy.app_and_cursor"),
            frame: NSRect(x: padding, y: 362, width: windowWidth - padding * 2, height: 22),
            action: #selector(conversationContextChanged)
        )
        view.addSubview(conversationContextCheckbox)

        clipboardContextCheckbox = makeCheckbox(
            title: L10n.tr("menu.context_privacy.clipboard"),
            frame: NSRect(x: padding, y: 332, width: windowWidth - padding * 2, height: 22),
            action: #selector(clipboardContextChanged)
        )
        view.addSubview(clipboardContextCheckbox)

        recentAppBlockButton = NSButton(title: L10n.tr("settings.privacy.no_recent_app"), target: self, action: #selector(toggleRecentApplicationBlock))
        recentAppBlockButton.bezelStyle = .rounded
        recentAppBlockButton.frame = NSRect(x: padding, y: 288, width: 390, height: 28)
        view.addSubview(recentAppBlockButton)

        clearAppBlocksButton = NSButton(title: L10n.tr("menu.context_privacy.clear_custom_blocks"), target: self, action: #selector(clearContextBlocksAction))
        clearAppBlocksButton.bezelStyle = .rounded
        clearAppBlocksButton.frame = NSRect(x: windowWidth - padding - 222, y: 288, width: 222, height: 28)
        view.addSubview(clearAppBlocksButton)

        privacyNoteLabel = NSTextField(labelWithString: L10n.tr("menu.context_privacy.note"))
        privacyNoteLabel.font = .systemFont(ofSize: 11)
        privacyNoteLabel.textColor = .secondaryLabelColor
        privacyNoteLabel.frame = NSRect(x: padding, y: 244, width: windowWidth - padding * 2, height: 18)
        view.addSubview(privacyNoteLabel)

        // Card 2: Diagnostics & Input Adapter
        view.addSubview(makeSectionCard(y: 54, height: 148))

        let diagnosticsHeader = layoutSectionHeader(
            in: view,
            y: 172,
            title: L10n.tr("settings.diagnostics.title"),
            hint: L10n.tr("settings.diagnostics.hint"),
            symbolName: "stethoscope"
        )
        diagnosticsSectionTitleLabel = diagnosticsHeader.titleLabel
        diagnosticsSectionHintLabel = diagnosticsHeader.hintLabel

        permissionDiagnosticsButton = NSButton(title: L10n.tr("menu.permission_diagnostics"), target: self, action: #selector(openPermissionDiagnosticsAction))
        permissionDiagnosticsButton.bezelStyle = .rounded
        permissionDiagnosticsButton.frame = NSRect(x: padding, y: 92, width: 198, height: 28)
        view.addSubview(permissionDiagnosticsButton)

        inputDiagnosticsButton = NSButton(title: L10n.tr("menu.input_diagnostics"), target: self, action: #selector(openInputDiagnosticsAction))
        inputDiagnosticsButton.bezelStyle = .rounded
        inputDiagnosticsButton.frame = NSRect(x: padding + 208, y: 92, width: 204, height: 28)
        view.addSubview(inputDiagnosticsButton)

        resetInputAdapterButton = NSButton(title: L10n.tr("menu.reset_input_adapter"), target: self, action: #selector(resetInputAdaptersAction))
        resetInputAdapterButton.bezelStyle = .rounded
        resetInputAdapterButton.toolTip = L10n.tr("menu.reset_input_adapter.tooltip")
        resetInputAdapterButton.frame = NSRect(x: windowWidth - padding - 202, y: 92, width: 202, height: 28)
        view.addSubview(resetInputAdapterButton)
    }

    // MARK: - UI Helpers

    private func layoutSectionHeader(
        in view: NSView,
        y: CGFloat,
        title: String,
        hint: String,
        iconName: String? = nil,
        symbolName: String? = nil
    ) -> (nextY: CGFloat, titleLabel: NSTextField, hintLabel: NSTextField) {
        var curY = y
        var titleX = padding

        if let iconName, let icon = NSImage(named: iconName) {
            let iconView = NSImageView(frame: NSRect(x: padding, y: curY - 4, width: 28, height: 28))
            iconView.image = icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            view.addSubview(iconView)
            titleX += 36
        } else if let symbolName, let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let iconView = NSImageView(frame: NSRect(x: padding, y: curY - 2, width: 20, height: 20))
            iconView.image = icon
            iconView.contentTintColor = .controlAccentColor
            iconView.imageScaling = .scaleProportionallyUpOrDown
            view.addSubview(iconView)
            titleX += 28
        }

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.frame = NSRect(x: titleX, y: curY, width: windowWidth - titleX - padding, height: 20)
        view.addSubview(titleLabel)

        curY -= 20
        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.frame = NSRect(x: titleX, y: curY, width: windowWidth - titleX - padding, height: 16)
        view.addSubview(hintLabel)

        return (curY, titleLabel, hintLabel)
    }

    private func makeLabel(_ text: String, y: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        label.font = NSFont.systemFont(ofSize: 13)
        label.frame = NSRect(x: padding, y: y, width: labelWidth, height: fieldHeight)
        return label
    }

    private func makeTextField(placeholder: String, y: CGFloat) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.bezelStyle = .roundedBezel
        field.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: fieldHeight)
        return field
    }

    private func makeCheckbox(title: String, frame: NSRect, action: Selector) -> NSButton {
        let checkbox = NSButton(checkboxWithTitle: title, target: self, action: action)
        checkbox.frame = frame
        return checkbox
    }

    private func makeEyeButton(x: CGFloat, y: CGFloat, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.image = NSImage(systemSymbolName: "eye", accessibilityDescription: L10n.tr("settings.key.show.accessibility"))
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.imageScaling = .scaleProportionallyUpOrDown
        btn.contentTintColor = .secondaryLabelColor
        btn.frame = NSRect(x: x, y: y, width: 24, height: fieldHeight)
        btn.target = self
        btn.action = action
        return btn
    }

    private func makeSeparator(y: CGFloat) -> NSBox {
        let sep = NSBox()
        sep.boxType = .separator
        sep.frame = NSRect(x: cardInset, y: y, width: windowWidth - cardInset * 2, height: 1)
        return sep
    }

    private func makeSectionCard(y: CGFloat, height: CGFloat) -> NSVisualEffectView {
        let card = NSVisualEffectView(frame: NSRect(x: cardInset, y: y, width: windowWidth - cardInset * 2, height: height))
        card.material = .contentBackground
        card.blendingMode = .withinWindow
        card.state = .followsWindowActiveState
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.masksToBounds = true
        return card
    }

    // MARK: - Key Visibility Helpers

    private var currentASRKey: String {
        asrKeyVisible ? asrKeyPlainField.stringValue : asrKeyField.stringValue
    }

    private var currentLLMKey: String {
        llmKeyVisible ? llmKeyPlainField.stringValue : llmKeyField.stringValue
    }

    @objc private func toggleASRKeyVisibility() {
        asrKeyVisible.toggle()
        if asrKeyVisible {
            asrKeyPlainField.stringValue = asrKeyField.stringValue
            asrKeyField.isHidden = true
            asrKeyPlainField.isHidden = false
            asrKeyEyeButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: L10n.tr("settings.key.hide.accessibility"))
        } else {
            asrKeyField.stringValue = asrKeyPlainField.stringValue
            asrKeyPlainField.isHidden = true
            asrKeyField.isHidden = false
            asrKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: L10n.tr("settings.key.show.accessibility"))
        }
    }

    @objc private func toggleLLMKeyVisibility() {
        llmKeyVisible.toggle()
        if llmKeyVisible {
            llmKeyPlainField.stringValue = llmKeyField.stringValue
            llmKeyField.isHidden = true
            llmKeyPlainField.isHidden = false
            llmKeyEyeButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: L10n.tr("settings.key.hide.accessibility"))
        } else {
            llmKeyField.stringValue = llmKeyPlainField.stringValue
            llmKeyPlainField.isHidden = true
            llmKeyField.isHidden = false
            llmKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: L10n.tr("settings.key.show.accessibility"))
        }
    }

    // MARK: - Load / Save

    private func loadSettings() {
        syncInterfaceLanguageSelection()
        syncPreferenceControls()

        let defaults = UserDefaults.standard
        selectedRecordingTrigger = defaults.string(forKey: KeyMonitor.Trigger.preferenceKey)
            .flatMap(KeyMonitor.Trigger.init(rawValue:)) ?? .defaultTrigger
        updateRecordingTriggerDisplay()

        // ASR
        let provider: ASRProvider
        if let providerRaw = defaults.string(forKey: "asrProvider") {
            provider = ASRProvider(rawValue: providerRaw) ?? .custom
        } else {
            provider = ASRProvider.defaultProvider
        }
        if let index = ASRProvider.allCases.firstIndex(of: provider) {
            asrProviderPopup.selectItem(at: index)
        }
        asrURLField.stringValue = defaults.string(forKey: "asrBaseURL") ?? provider.defaultBaseURL
        let asrKey = KeychainHelper.load(key: "asrAPIKey")
                     ?? defaults.string(forKey: "asrAPIKey")
                     ?? ""
        setASRKeyValue(asrKey)
        asrModelField.stringValue = defaults.string(forKey: "asrModel") ?? provider.defaultModel
        updateASRKeyPlaceholder(for: provider)

        // LLM
        let hasSavedLLMBaseURL = defaults.object(forKey: "llmBaseURL") != nil
        let hasSavedLLMModel = defaults.object(forKey: "llmModel") != nil
        let defaultLLMBaseURL = (!hasSavedLLMBaseURL && !hasSavedLLMModel) ? LLMConfig.localDefaultBaseURL : ""
        let defaultLLMModel = (!hasSavedLLMBaseURL && !hasSavedLLMModel) ? LLMConfig.localDefaultModel : ""
        llmURLField.stringValue = defaults.string(forKey: "llmBaseURL") ?? defaultLLMBaseURL
        let llmKey = KeychainHelper.load(key: "llmAPIKey")
                     ?? defaults.string(forKey: "llmAPIKey")
                     ?? ""
        setLLMKeyValue(llmKey)
        llmModelField.stringValue = defaults.string(forKey: "llmModel") ?? defaultLLMModel
        updateLLMKeyPlaceholder(for: llmURLField.stringValue)

        // Dictionary
        vocabField.stringValue = ReplacementDictionary.shared.customVocabulary.joined(separator: ", ")
        dictEntries = ReplacementDictionary.shared.entries
        dictTableView.reloadData()
    }

    func syncPreferenceControls() {
        let defaults = UserDefaults.standard
        handsFreeCheckbox?.state = defaults.bool(forKey: PreferenceKey.handsFreeMode) ? .on : .off

        let recognitionRaw = defaults.string(forKey: PreferenceKey.recognitionMode)
        let recognitionMode = recognitionRaw.flatMap(RecognitionMode.init(rawValue:)) ?? .cloud
        if let index = RecognitionMode.allCases.firstIndex(of: recognitionMode) {
            recognitionModePopup?.selectItem(at: index)
        }

        let skipApple = defaults.object(forKey: PreferenceKey.disableAppleSpeechPreview) != nil
            ? defaults.bool(forKey: PreferenceKey.disableAppleSpeechPreview)
            : true
        skipAppleSpeechCheckbox?.state = skipApple ? .on : .off

        let hudTheme = FloatingHUDTheme.current(defaults: defaults)
        if let themeIndex = FloatingHUDTheme.allCases.firstIndex(of: hudTheme) {
            hudThemePopup?.selectItem(at: themeIndex)
        }

        let historyEnabled = defaults.object(forKey: PreferenceKey.historyEnabled) != nil
            ? defaults.bool(forKey: PreferenceKey.historyEnabled)
            : true
        historyEnabledCheckbox?.state = historyEnabled ? .on : .off

        let llmEnabled = defaults.object(forKey: PreferenceKey.llmEnabled) != nil
            ? defaults.bool(forKey: PreferenceKey.llmEnabled)
            : true
        llmEnabledCheckbox?.state = llmEnabled ? .on : .off

        let llmAutoRefine = defaults.object(forKey: PreferenceKey.llmAutoRefine) != nil
            ? defaults.bool(forKey: PreferenceKey.llmAutoRefine)
            : true
        llmAutoRefineCheckbox?.state = llmAutoRefine ? .on : .off
        llmAutoRefineCheckbox?.isEnabled = llmEnabled

        let postEditAutoEvolve = defaults.object(forKey: PreferenceKey.postEditAutoEvolve) != nil
            ? defaults.bool(forKey: PreferenceKey.postEditAutoEvolve)
            : true
        postEditAutoEvolveCheckbox?.state = postEditAutoEvolve ? .on : .off
        correctionLearningCheckbox?.state = CorrectionLearningStore.shared.isEnabled ? .on : .off

        let conversationContext = defaults.object(forKey: PreferenceKey.conversationContext) != nil
            ? defaults.bool(forKey: PreferenceKey.conversationContext)
            : true
        conversationContextCheckbox?.state = conversationContext ? .on : .off

        let clipboardContext = defaults.bool(forKey: PreferenceKey.clipboardContext)
        clipboardContextCheckbox?.state = clipboardContext ? .on : .off

        updateRecentAppPrivacyControl()
    }

    private func setASRKeyValue(_ value: String) {
        asrKeyVisible = false
        asrKeyField.stringValue = value
        asrKeyPlainField.stringValue = value
        asrKeyField.isHidden = false
        asrKeyPlainField.isHidden = true
        asrKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: L10n.tr("settings.key.show.accessibility"))
    }

    private func setLLMKeyValue(_ value: String) {
        llmKeyVisible = false
        llmKeyField.stringValue = value
        llmKeyPlainField.stringValue = value
        llmKeyField.isHidden = false
        llmKeyPlainField.isHidden = true
        llmKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: L10n.tr("settings.key.show.accessibility"))
    }

    func reloadSettings(recentExternalApplication: ContextApplication? = nil) {
        if let recentExternalApplication {
            self.recentExternalApplication = recentExternalApplication
        }
        loadSettings()
    }

    func reloadLocalizedUI() {
        window?.title = L10n.tr("settings.window.title")
        headerTitleLabel?.stringValue = L10n.tr("settings.header.title")
        headerSubtitleLabel?.stringValue = L10n.tr("settings.header.subtitle")
        interfaceLanguageLabel?.stringValue = L10n.tr("settings.interface_language.label")
        if let popup = interfaceLanguagePopup {
            for (index, language) in AppInterfaceLanguage.allCases.enumerated() where index < popup.numberOfItems {
                popup.item(at: index)?.title = language.displayName
            }
            syncInterfaceLanguageSelection()
        }

        tabSegmentedControl?.setLabel(L10n.tr("settings.tab.general"), forSegment: 0)
        tabSegmentedControl?.setLabel(L10n.tr("settings.tab.models"), forSegment: 1)
        tabSegmentedControl?.setLabel(L10n.tr("settings.tab.dictionary"), forSegment: 2)
        tabSegmentedControl?.setLabel(L10n.tr("settings.tab.privacy"), forSegment: 3)

        // Tab 0
        triggerTitleLabel?.stringValue = L10n.tr("settings.trigger.title")
        recordingTriggerCaptureButton?.title = isCapturingRecordingTrigger ? L10n.tr("common.cancel") : L10n.tr("settings.trigger.rebind")
        recordingTriggerCaptureButton?.toolTip = L10n.tr("settings.trigger.rebind.tooltip")
        recordingTriggerResetButton?.title = L10n.tr("settings.trigger.reset_fn")
        triggerHintLabel?.stringValue = L10n.tr("settings.trigger.hint")
        updateRecordingTriggerDisplay()
        handsFreeCheckbox?.title = L10n.tr("menu.hotkey.handsfree")

        recognitionSectionTitleLabel?.stringValue = L10n.tr("settings.general.recognition.title")
        recognitionSectionHintLabel?.stringValue = L10n.tr("settings.general.recognition.hint")
        recognitionModeLabel?.stringValue = L10n.tr("settings.general.recognition.mode_label")
        let selectedRecognitionIndex = recognitionModePopup?.indexOfSelectedItem ?? -1
        if let popup = recognitionModePopup {
            for (index, mode) in RecognitionMode.allCases.enumerated() where index < popup.numberOfItems {
                popup.item(at: index)?.title = mode.displayName
            }
            if selectedRecognitionIndex >= 0 && selectedRecognitionIndex < popup.numberOfItems {
                popup.selectItem(at: selectedRecognitionIndex)
            }
        }
        skipAppleSpeechCheckbox?.title = L10n.tr("menu.recognition.skip_apple_speech")

        toolsSectionTitleLabel?.stringValue = L10n.tr("settings.general.tools.title")
        toolsSectionHintLabel?.stringValue = L10n.tr("settings.general.tools.hint")
        hudThemeLabel?.stringValue = L10n.tr("settings.hud_theme.label")
        let selectedThemeIndex = hudThemePopup?.indexOfSelectedItem ?? -1
        if let popup = hudThemePopup {
            for (index, theme) in FloatingHUDTheme.allCases.enumerated() where index < popup.numberOfItems {
                popup.item(at: index)?.title = theme.displayName
            }
            if selectedThemeIndex >= 0 && selectedThemeIndex < popup.numberOfItems {
                popup.selectItem(at: selectedThemeIndex)
            }
        }
        historyEnabledCheckbox?.title = L10n.tr("menu.history.save")
        snippetsButton?.title = L10n.tr("menu.snippets")
        normalizeWhitespaceButton?.title = SelectionTransform.normalizeWhitespace.displayName
        normalizeWhitespaceButton?.toolTip = SelectionTransform.normalizeWhitespace.detail
        markdownListButton?.title = SelectionTransform.markdownList.displayName
        markdownListButton?.toolTip = SelectionTransform.markdownList.detail
        transformNoteLabel?.stringValue = L10n.tr("menu.clipboard_transform.note")

        // Tab 1
        asrSectionTitleLabel?.stringValue = L10n.tr("settings.asr.title")
        asrSectionHintLabel?.stringValue = L10n.tr("settings.asr.hint")
        asrProviderLabel?.stringValue = L10n.tr("settings.asr.provider")
        asrURLLabel?.stringValue = L10n.tr("settings.asr.api_url")
        asrKeyLabel?.stringValue = L10n.tr("settings.asr.api_key")
        asrModelLabel?.stringValue = L10n.tr("settings.asr.model")
        asrTestButton?.title = L10n.tr("settings.asr.test_connection")
        asrClearButton?.title = L10n.tr("common.clear_fields")
        let selectedProviderIndex = asrProviderPopup?.indexOfSelectedItem ?? -1
        if let popup = asrProviderPopup {
            for (index, provider) in ASRProvider.allCases.enumerated() where index < popup.numberOfItems {
                popup.item(at: index)?.title = provider.displayName
            }
            if selectedProviderIndex >= 0 && selectedProviderIndex < popup.numberOfItems {
                popup.selectItem(at: selectedProviderIndex)
            }
        }
        let selectedProvider = ASRProvider.allCases.indices.contains(selectedProviderIndex)
            ? ASRProvider.allCases[selectedProviderIndex]
            : .custom
        updateASRKeyPlaceholder(for: selectedProvider)
        asrKeyEyeButton?.image = NSImage(
            systemSymbolName: asrKeyVisible ? "eye.slash" : "eye",
            accessibilityDescription: L10n.tr(asrKeyVisible ? "settings.key.hide.accessibility" : "settings.key.show.accessibility")
        )

        llmSectionTitleLabel?.stringValue = L10n.tr("settings.llm.title")
        llmSectionHintLabel?.stringValue = L10n.tr("settings.llm.hint")
        llmEnabledCheckbox?.title = L10n.tr("menu.ai_refinement.enable")
        llmAutoRefineCheckbox?.title = L10n.tr("menu.ai_refinement.auto")
        llmURLLabel?.stringValue = L10n.tr("settings.asr.api_url")
        llmKeyLabel?.stringValue = L10n.tr("settings.asr.api_key")
        llmModelLabel?.stringValue = L10n.tr("settings.asr.model")
        llmTestButton?.title = L10n.tr("settings.asr.test_connection")
        llmClearButton?.title = L10n.tr("common.clear_fields")
        updateLLMKeyPlaceholder(for: llmURLField?.stringValue ?? "")
        llmKeyEyeButton?.image = NSImage(
            systemSymbolName: llmKeyVisible ? "eye.slash" : "eye",
            accessibilityDescription: L10n.tr(llmKeyVisible ? "settings.key.hide.accessibility" : "settings.key.show.accessibility")
        )

        // Tab 2
        learningSectionTitleLabel?.stringValue = L10n.tr("menu.personal_learning")
        learningSectionHintLabel?.stringValue = L10n.tr("settings.learning.hint")
        postEditAutoEvolveCheckbox?.title = L10n.tr("menu.learning.auto_evolve")
        correctionLearningCheckbox?.title = L10n.tr("menu.learning.generate_suggestions")
        reviewSuggestionsButton?.title = L10n.tr("menu.learning.view_suggestions")

        dictSectionTitleLabel?.stringValue = L10n.tr("settings.dict.title")
        dictSectionHintLabel?.stringValue = L10n.tr("settings.dict.hint")
        vocabLabel?.stringValue = L10n.tr("settings.dict.vocab_label")
        vocabField?.placeholderString = L10n.tr("settings.dict.vocab_placeholder")
        vocabField?.toolTip = L10n.tr("settings.dict.vocab_tooltip")
        dictAddButton?.title = L10n.tr("common.add")
        dictRemoveButton?.title = L10n.tr("common.delete")
        dictOriginalColumn?.title = L10n.tr("settings.dict.col.original")
        dictReplacementColumn?.title = L10n.tr("settings.dict.col.replacement")
        dictTableView?.headerView?.needsDisplay = true

        // Tab 3
        privacySectionTitleLabel?.stringValue = L10n.tr("menu.context_privacy")
        privacySectionHintLabel?.stringValue = L10n.tr("settings.privacy.hint")
        conversationContextCheckbox?.title = L10n.tr("menu.context_privacy.app_and_cursor")
        clipboardContextCheckbox?.title = L10n.tr("menu.context_privacy.clipboard")
        clearAppBlocksButton?.title = L10n.tr("menu.context_privacy.clear_custom_blocks")
        privacyNoteLabel?.stringValue = L10n.tr("menu.context_privacy.note")
        updateRecentAppPrivacyControl()

        diagnosticsSectionTitleLabel?.stringValue = L10n.tr("settings.diagnostics.title")
        diagnosticsSectionHintLabel?.stringValue = L10n.tr("settings.diagnostics.hint")
        permissionDiagnosticsButton?.title = L10n.tr("menu.permission_diagnostics")
        inputDiagnosticsButton?.title = L10n.tr("menu.input_diagnostics")
        resetInputAdapterButton?.title = L10n.tr("menu.reset_input_adapter")
        resetInputAdapterButton?.toolTip = L10n.tr("menu.reset_input_adapter.tooltip")

        saveButton?.title = L10n.tr("settings.save_button")
    }

    private func syncInterfaceLanguageSelection() {
        let selected = AppLocalization.shared.selectedLanguage
        if let index = AppInterfaceLanguage.allCases.firstIndex(of: selected) {
            interfaceLanguagePopup?.selectItem(at: index)
        }
    }

    private func updateRecentAppPrivacyControl() {
        guard let recentAppBlockButton else { return }
        guard let application = recentExternalApplication,
              let name = application.localizedName,
              !name.isEmpty else {
            recentAppBlockButton.title = L10n.tr("settings.privacy.no_recent_app")
            recentAppBlockButton.isEnabled = false
            return
        }
        let blocked = ContextPrivacyStore.shared.isBlocked(application)
        let protectedApplication = ContextPrivacyStore.shared.isPermanentlyProtected(application)
        recentAppBlockButton.title = protectedApplication
            ? L10n.fmt("menu.context_privacy.app_sensitive", name)
            : (blocked ? L10n.fmt("menu.context_privacy.allow_app", name) : L10n.fmt("menu.context_privacy.block_app", name))
        recentAppBlockButton.isEnabled = application.bundleIdentifier != nil && !protectedApplication
    }

    // MARK: - Actions

    @objc private func tabSegmentChanged() {
        selectTab(tabSegmentedControl.selectedSegment)
    }

    @objc private func interfaceLanguageChanged() {
        guard let index = interfaceLanguagePopup?.indexOfSelectedItem,
              AppInterfaceLanguage.allCases.indices.contains(index) else { return }
        AppLocalization.shared.selectedLanguage = AppInterfaceLanguage.allCases[index]
    }

    @objc private func handsFreeChanged() {
        UserDefaults.standard.set(handsFreeCheckbox.state == .on, forKey: PreferenceKey.handsFreeMode)
        onPreferencesChanged?()
    }

    @objc private func recognitionModeChanged() {
        let index = recognitionModePopup.indexOfSelectedItem
        guard RecognitionMode.allCases.indices.contains(index) else { return }
        let mode = RecognitionMode.allCases[index]
        UserDefaults.standard.set(mode.rawValue, forKey: PreferenceKey.recognitionMode)
        onRecognitionModeChanged?()
    }

    @objc private func skipAppleSpeechChanged() {
        UserDefaults.standard.set(skipAppleSpeechCheckbox.state == .on, forKey: PreferenceKey.disableAppleSpeechPreview)
        onRecognitionModeChanged?()
    }

    @objc private func hudThemeChanged() {
        let index = hudThemePopup.indexOfSelectedItem
        guard FloatingHUDTheme.allCases.indices.contains(index) else { return }
        let theme = FloatingHUDTheme.allCases[index]
        UserDefaults.standard.set(theme.rawValue, forKey: FloatingHUDTheme.preferenceKey)
        onHUDThemeChanged?(theme)
    }

    @objc private func historyEnabledChanged() {
        UserDefaults.standard.set(historyEnabledCheckbox.state == .on, forKey: PreferenceKey.historyEnabled)
        onPreferencesChanged?()
    }

    @objc private func openSnippetsAction() {
        onOpenSnippets?()
    }

    @objc private func normalizeWhitespaceAction() {
        onTransformClipboard?(.normalizeWhitespace)
    }

    @objc private func markdownListAction() {
        onTransformClipboard?(.markdownList)
    }

    @objc private func llmEnabledChanged() {
        let enabled = llmEnabledCheckbox.state == .on
        UserDefaults.standard.set(enabled, forKey: PreferenceKey.llmEnabled)
        llmAutoRefineCheckbox.isEnabled = enabled
        onPreferencesChanged?()
    }

    @objc private func llmAutoRefineChanged() {
        UserDefaults.standard.set(llmAutoRefineCheckbox.state == .on, forKey: PreferenceKey.llmAutoRefine)
        onPreferencesChanged?()
    }

    @objc private func postEditAutoEvolveChanged() {
        UserDefaults.standard.set(postEditAutoEvolveCheckbox.state == .on, forKey: PreferenceKey.postEditAutoEvolve)
        onPreferencesChanged?()
    }

    @objc private func correctionLearningChanged() {
        CorrectionLearningStore.shared.isEnabled = (correctionLearningCheckbox.state == .on)
        onPreferencesChanged?()
    }

    @objc private func openLearningSuggestionsAction() {
        onOpenLearningSuggestions?()
    }

    @objc private func conversationContextChanged() {
        UserDefaults.standard.set(conversationContextCheckbox.state == .on, forKey: PreferenceKey.conversationContext)
        onPreferencesChanged?()
    }

    @objc private func clipboardContextChanged() {
        UserDefaults.standard.set(clipboardContextCheckbox.state == .on, forKey: PreferenceKey.clipboardContext)
        onPreferencesChanged?()
    }

    @objc private func toggleRecentApplicationBlock() {
        guard let application = recentExternalApplication else { return }
        let blocked = ContextPrivacyStore.shared.isBlocked(application)
        ContextPrivacyStore.shared.setBlocked(!blocked, for: application)
        updateRecentAppPrivacyControl()
        onPreferencesChanged?()
    }

    @objc private func clearContextBlocksAction() {
        ContextPrivacyStore.shared.removeAllUserBlocks()
        updateRecentAppPrivacyControl()
        onPreferencesChanged?()
        showTransientStatus(L10n.tr("settings.privacy.blocks_cleared"), color: .secondaryLabelColor)
    }

    @objc private func openPermissionDiagnosticsAction() {
        onShowPermissionDiagnostics?()
    }

    @objc private func openInputDiagnosticsAction() {
        onShowTextInjectionDiagnostics?()
    }

    @objc private func resetInputAdaptersAction() {
        onResetInputAdapters?()
    }

    private func showTransientStatus(_ text: String, color: NSColor) {
        saveStatusWorkItem?.cancel()
        saveStatusLabel.textColor = color
        saveStatusLabel.stringValue = text
        saveStatusLabel.toolTip = nil
        let clearItem = DispatchWorkItem { [weak self] in
            self?.saveStatusLabel.stringValue = ""
        }
        saveStatusWorkItem = clearItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: clearItem)
    }

    @objc private func saveSettings() {
        window?.makeFirstResponder(nil)
        saveStatusWorkItem?.cancel()

        // Validate ASR URL if provided
        let asrURL = asrURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asrURL.isEmpty {
            guard APIEndpointPolicy.isAllowed(asrURL) else {
                saveStatusLabel.textColor = .systemRed
                saveStatusLabel.stringValue = L10n.tr("settings.status.asr_url_invalid")
                saveStatusLabel.toolTip = saveStatusLabel.stringValue
                return
            }
        }

        // Validate LLM URL if provided
        let llmURL = llmURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !llmURL.isEmpty {
            guard APIEndpointPolicy.isAllowed(llmURL) else {
                saveStatusLabel.textColor = .systemRed
                saveStatusLabel.stringValue = L10n.tr("settings.status.llm_url_invalid")
                saveStatusLabel.toolTip = saveStatusLabel.stringValue
                return
            }
        }

        var validatedEntries: [ReplacementEntry] = []
        var seenOriginals = Set<String>()
        for entry in dictEntries {
            let original = ReplacementRulePolicy.normalizedTerm(entry.original)
            let replacement = ReplacementRulePolicy.normalizedTerm(entry.replacement)
            if original.isEmpty && replacement.isEmpty {
                continue
            }
            if let message = ReplacementRulePolicy.validationMessage(original: original, replacement: replacement) {
                saveStatusLabel.textColor = .systemRed
                saveStatusLabel.stringValue = L10n.fmt("settings.status.dict_rule_invalid", message)
                saveStatusLabel.toolTip = saveStatusLabel.stringValue
                return
            }
            if seenOriginals.insert(original).inserted {
                validatedEntries.append(ReplacementEntry(id: entry.id, original: original, replacement: replacement))
            }
        }

        // Save ASR
        let providerIndex = asrProviderPopup.indexOfSelectedItem
        let provider = ASRProvider.allCases.indices.contains(providerIndex) ? ASRProvider.allCases[providerIndex] : .custom
        let asrConfig = ASRConfig(
            provider: provider,
            baseURL: asrURL,
            apiKey: currentASRKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: asrModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        // Save LLM
        let llmConfig = LLMConfig(
            baseURL: llmURL,
            apiKey: currentLLMKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: llmModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        do {
            try asrConfig.save()
            try llmConfig.save()
        } catch {
            saveStatusLabel.textColor = .systemRed
            saveStatusLabel.stringValue = "✗ \(error.localizedDescription)"
            return
        }

        // Save Dictionary & Hotword Vocabulary
        let vocabulary = VocabularyPolicy.parse(from: vocabField.stringValue)
        vocabField.stringValue = vocabulary.joined(separator: ", ")
        ReplacementDictionary.shared.replaceCustomVocabulary(with: vocabulary)
        dictEntries = validatedEntries
        dictTableView.reloadData()
        ReplacementDictionary.shared.replaceAll(with: validatedEntries)

        UserDefaults.standard.set(selectedRecordingTrigger.rawValue, forKey: KeyMonitor.Trigger.preferenceKey)
        onRecordingTriggerChanged?(selectedRecordingTrigger)

        showTransientStatus(L10n.fmt("settings.status.saved", selectedRecordingTrigger.displayName), color: .systemGreen)
    }

    // MARK: - Clear Actions

    @objc private func clearASR() {
        asrTestTask?.cancel()
        asrTestTask = nil
        asrTestButton.isEnabled = true
        if let customIndex = ASRProvider.allCases.firstIndex(of: .custom) {
            asrProviderPopup.selectItem(at: customIndex)
        }
        asrURLField.stringValue = ""
        setASRKeyValue("")
        asrModelField.stringValue = ""
        updateASRKeyPlaceholder(for: .custom)
        asrStatusLabel.stringValue = ""
        asrStatusIndicator.isHidden = true
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = L10n.tr("settings.status.asr_cleared")
    }

    @objc private func asrProviderChanged() {
        asrTestTask?.cancel()
        asrTestTask = nil
        asrTestButton.isEnabled = true
        let index = asrProviderPopup.indexOfSelectedItem
        guard ASRProvider.allCases.indices.contains(index) else { return }
        let provider = ASRProvider.allCases[index]
        asrURLField.stringValue = provider.defaultBaseURL
        asrModelField.stringValue = provider.defaultModel
        updateASRKeyPlaceholder(for: provider)
        asrStatusLabel.stringValue = ""
        asrStatusIndicator.isHidden = true
    }

    private func updateASRKeyPlaceholder(for provider: ASRProvider) {
        let placeholder: String
        switch provider {
        case .cohereTranscribe:
            placeholder = L10n.tr("settings.asr.key_placeholder.cohere")
        case .senseVoice:
            placeholder = L10n.tr("settings.asr.key_placeholder.sensevoice")
        default:
            placeholder = L10n.tr("settings.asr.key_placeholder.default")
        }
        asrKeyField.placeholderString = placeholder
        asrKeyPlainField.placeholderString = placeholder
    }

    @objc private func clearLLM() {
        llmTestTask?.cancel()
        llmTestTask = nil
        llmTestButton.isEnabled = true
        llmURLField.stringValue = ""
        setLLMKeyValue("")
        llmModelField.stringValue = ""
        updateLLMKeyPlaceholder(for: "")
        llmStatusLabel.stringValue = ""
        llmStatusIndicator.isHidden = true
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = L10n.tr("settings.status.llm_cleared")
    }

    private func updateLLMKeyPlaceholder(for baseURL: String) {
        let placeholder = LLMConfig.allowsEmptyAPIKey(for: baseURL)
            ? L10n.tr("settings.llm.key_placeholder.local")
            : L10n.tr("settings.llm.key_placeholder.default")
        llmKeyField.placeholderString = placeholder
        llmKeyPlainField.placeholderString = placeholder
    }

    // MARK: - Recording Trigger

    @objc private func beginRecordingTriggerCapture() {
        if isCapturingRecordingTrigger {
            stopRecordingTriggerCapture()
            saveStatusLabel.textColor = .secondaryLabelColor
            saveStatusLabel.stringValue = L10n.tr("settings.status.rebind_cancelled")
            return
        }

        isCapturingRecordingTrigger = true
        onRecordingTriggerCaptureChanged?(true)
        recordingTriggerCaptureButton.title = L10n.tr("common.cancel")
        recordingTriggerResetButton.isEnabled = false
        saveButton.isEnabled = false
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = L10n.tr("settings.status.press_key_prompt")

        recordingTriggerCaptureMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown]
        ) { [weak self] event in
            guard let self, self.isCapturingRecordingTrigger else { return event }
            guard let trigger = KeyMonitor.Trigger.capture(from: event) else { return event }

            self.selectedRecordingTrigger = trigger
            self.updateRecordingTriggerDisplay()
            self.stopRecordingTriggerCapture()
            self.saveStatusLabel.textColor = .secondaryLabelColor
            self.saveStatusLabel.stringValue = L10n.tr("settings.status.trigger_updated")
            return nil
        }
    }

    @objc private func resetRecordingTrigger() {
        selectedRecordingTrigger = .defaultTrigger
        updateRecordingTriggerDisplay()
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = L10n.tr("settings.status.trigger_reset_fn")
    }

    private func updateRecordingTriggerDisplay() {
        recordingTriggerValueLabel.stringValue = selectedRecordingTrigger.displayName
    }

    private func stopRecordingTriggerCapture() {
        if let monitor = recordingTriggerCaptureMonitor {
            NSEvent.removeMonitor(monitor)
            recordingTriggerCaptureMonitor = nil
        }
        isCapturingRecordingTrigger = false
        onRecordingTriggerCaptureChanged?(false)
        recordingTriggerCaptureButton?.title = L10n.tr("settings.trigger.rebind")
        recordingTriggerCaptureButton?.isEnabled = true
        recordingTriggerResetButton?.isEnabled = true
        saveButton?.isEnabled = true
    }

    func windowWillClose(_ notification: Notification) {
        stopRecordingTriggerCapture()
        asrTestTask?.cancel()
        asrTestTask = nil
        llmTestTask?.cancel()
        llmTestTask = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        stopRecordingTriggerCapture()
    }

    deinit {
        stopRecordingTriggerCapture()
    }

    // MARK: - Dictionary Actions

    @objc private func addDictEntry() {
        dictEntries.append(ReplacementEntry(original: "", replacement: ""))
        dictTableView.reloadData()
        let newRow = dictEntries.count - 1
        dictTableView.selectRowIndexes(IndexSet(integer: newRow), byExtendingSelection: false)
        dictTableView.editColumn(0, row: newRow, with: nil, select: true)
    }

    @objc private func removeDictEntry() {
        let row = dictTableView.selectedRow
        guard row >= 0 && row < dictEntries.count else { return }
        dictEntries.remove(at: row)
        dictTableView.reloadData()
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        return dictEntries.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < dictEntries.count else { return nil }
        let entry = dictEntries[row]
        if tableColumn?.identifier.rawValue == "original" {
            return entry.original
        } else if tableColumn?.identifier.rawValue == "replacement" {
            return entry.replacement
        }
        return nil
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard row < dictEntries.count, let value = object as? String else { return }
        if tableColumn?.identifier.rawValue == "original" {
            dictEntries[row].original = value
        } else if tableColumn?.identifier.rawValue == "replacement" {
            dictEntries[row].replacement = value
        }
    }

    // MARK: - Test Actions

    @objc private func testASR() {
        let providerIndex = asrProviderPopup.indexOfSelectedItem
        let provider = ASRProvider.allCases.indices.contains(providerIndex) ? ASRProvider.allCases[providerIndex] : .custom
        let config = ASRConfig(
            provider: provider,
            baseURL: asrURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: currentASRKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: asrModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !config.baseURL.isEmpty,
              !config.model.isEmpty,
              config.provider.allowsEmptyAPIKey || !config.apiKey.isEmpty else {
            asrStatusLabel.textColor = .systemOrange
            asrStatusLabel.stringValue = config.provider.allowsEmptyAPIKey ? L10n.tr("settings.test.asr_missing_no_key") : L10n.tr("settings.test.asr_missing_all")
            asrStatusLabel.toolTip = asrStatusLabel.stringValue
            asrStatusIndicator.isHidden = true
            return
        }
        guard APIEndpointPolicy.isAllowed(config.baseURL) else {
            asrStatusLabel.textColor = .systemRed
            asrStatusLabel.stringValue = L10n.tr("settings.test.invalid_url")
            asrStatusLabel.toolTip = L10n.tr("settings.test.invalid_url.tooltip")
            asrStatusIndicator.image = NSImage(named: "ErrorIndicator")
            asrStatusIndicator.isHidden = false
            return
        }

        asrTestTask?.cancel()
        asrStatusLabel.textColor = .secondaryLabelColor
        asrStatusLabel.stringValue = L10n.tr("settings.test.testing")
        asrStatusIndicator.image = NSImage(named: "ProcessingIndicator")
        asrStatusIndicator.isHidden = false
        asrTestButton.isEnabled = false

        asrTestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.asrTestTask = nil }
            do {
                let result = try await ASRService().testConnection(config: config)
                guard !Task.isCancelled else { return }
                self.asrStatusLabel.textColor = .systemGreen
                self.asrStatusLabel.stringValue = result
                self.asrStatusLabel.toolTip = result
                self.asrStatusIndicator.image = NSImage(named: "SuccessIndicator")
                self.asrTestButton.isEnabled = true
            } catch is CancellationError {
                self.asrTestButton.isEnabled = true
            } catch {
                guard !Task.isCancelled else { return }
                self.asrStatusLabel.textColor = .systemRed
                self.asrStatusLabel.stringValue = error.localizedDescription
                self.asrStatusLabel.toolTip = error.localizedDescription
                self.asrStatusIndicator.image = NSImage(named: "ErrorIndicator")
                self.asrTestButton.isEnabled = true
            }
        }
    }

    @objc private func testLLM() {
        let config = LLMConfig(
            baseURL: llmURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: currentLLMKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: llmModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let allowsEmptyKey = LLMConfig.allowsEmptyAPIKey(for: config.baseURL)
        guard !config.baseURL.isEmpty, !config.model.isEmpty, allowsEmptyKey || !config.apiKey.isEmpty else {
            llmStatusLabel.textColor = .systemOrange
            llmStatusLabel.stringValue = allowsEmptyKey ? L10n.tr("settings.test.llm_missing_no_key") : L10n.tr("settings.test.llm_missing_all")
            llmStatusLabel.toolTip = llmStatusLabel.stringValue
            llmStatusIndicator.isHidden = true
            return
        }
        guard APIEndpointPolicy.isAllowed(config.baseURL) else {
            llmStatusLabel.textColor = .systemRed
            llmStatusLabel.stringValue = L10n.tr("settings.test.invalid_url")
            llmStatusLabel.toolTip = L10n.tr("settings.test.invalid_url.tooltip")
            llmStatusIndicator.image = NSImage(named: "ErrorIndicator")
            llmStatusIndicator.isHidden = false
            return
        }

        llmTestTask?.cancel()
        llmStatusLabel.textColor = .secondaryLabelColor
        llmStatusLabel.stringValue = L10n.tr("settings.test.testing")
        llmStatusIndicator.image = NSImage(named: "ProcessingIndicator")
        llmStatusIndicator.isHidden = false
        llmTestButton.isEnabled = false

        llmTestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.llmTestTask = nil }
            do {
                let result = try await LLMRefiner().testConnection(config: config)
                guard !Task.isCancelled else { return }
                self.llmStatusLabel.textColor = .systemGreen
                self.llmStatusLabel.stringValue = result
                self.llmStatusLabel.toolTip = result
                self.llmStatusIndicator.image = NSImage(named: "SuccessIndicator")
                self.llmTestButton.isEnabled = true
            } catch is CancellationError {
                self.llmTestButton.isEnabled = true
            } catch {
                guard !Task.isCancelled else { return }
                self.llmStatusLabel.textColor = .systemRed
                self.llmStatusLabel.stringValue = error.localizedDescription
                self.llmStatusLabel.toolTip = error.localizedDescription
                self.llmStatusIndicator.image = NSImage(named: "ErrorIndicator")
                self.llmTestButton.isEnabled = true
            }
        }
    }
}
