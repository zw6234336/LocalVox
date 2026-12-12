import Cocoa

final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {

    // MARK: - UI Properties

    // ASR fields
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

    // Recording trigger
    private var recordingTriggerValueLabel: NSTextField!
    private var recordingTriggerCaptureButton: NSButton!
    private var recordingTriggerResetButton: NSButton!
    private var selectedRecordingTrigger: KeyMonitor.Trigger = .defaultTrigger
    private var recordingTriggerCaptureMonitor: Any?
    private var isCapturingRecordingTrigger = false

    // LLM fields
    private var llmURLField: NSTextField!
    private var llmKeyField: NSSecureTextField!
    private var llmKeyPlainField: NSTextField!
    private var llmKeyEyeButton: NSButton!
    private var llmKeyVisible: Bool = false
    private var llmModelField: NSTextField!
    private var llmTestButton: NSButton!
    private var llmStatusLabel: NSTextField!
    private var llmStatusIndicator: NSImageView!

    // Dictionary fields
    private var dictTableView: NSTableView!
    private var dictEntries: [ReplacementEntry] = []

    // Bottom bar
    private var saveButton: NSButton!
    private var saveStatusLabel: NSTextField!
    private var saveStatusWorkItem: DispatchWorkItem?
    private var asrTestTask: Task<Void, Never>?
    private var llmTestTask: Task<Void, Never>?

    var onRecordingTriggerChanged: ((KeyMonitor.Trigger) -> Void)?
    var onRecordingTriggerCaptureChanged: ((Bool) -> Void)?

    // MARK: - Layout Constants

    private let windowWidth: CGFloat = 600
    private let padding: CGFloat = 24
    private let labelWidth: CGFloat = 80
    private var fieldWidth: CGFloat { windowWidth - padding * 2 - labelWidth - 8 }
    private let fieldHeight: CGFloat = 24
    private let sectionGap: CGFloat = 20

    // MARK: - Init

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 850),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "LocalVox 设置"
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

    // MARK: - UI Setup

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let headerIcon = NSImageView(frame: NSRect(x: padding, y: 800, width: 30, height: 30))
        headerIcon.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil)
        headerIcon.contentTintColor = .controlAccentColor
        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(headerIcon)

        let titleLabel = NSTextField(labelWithString: "LocalVox 设置")
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.frame = NSRect(x: padding + 40, y: 804, width: windowWidth - padding * 2 - 40, height: 28)
        contentView.addSubview(titleLabel)

        let subtitleLabel = NSTextField(labelWithString: "配置录音触发键、识别服务、文本优化与个人术语，所有密钥仅保存在本机钥匙串。")
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.frame = NSRect(x: padding + 40, y: 786, width: windowWidth - padding * 2 - 40, height: 17)
        contentView.addSubview(subtitleLabel)

        contentView.addSubview(makeSeparator(y: 774))

        // ── Recording Trigger ──
        let triggerIcon = NSImageView(frame: NSRect(x: padding, y: 729, width: 18, height: 18))
        triggerIcon.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        triggerIcon.contentTintColor = .controlAccentColor
        triggerIcon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(triggerIcon)

        let triggerTitle = NSTextField(labelWithString: "录音触发键")
        triggerTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        triggerTitle.frame = NSRect(x: padding + 26, y: 728, width: 86, height: 20)
        contentView.addSubview(triggerTitle)

        recordingTriggerValueLabel = NSTextField(labelWithString: "")
        recordingTriggerValueLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        recordingTriggerValueLabel.textColor = .labelColor
        recordingTriggerValueLabel.frame = NSRect(x: padding + 116, y: 728, width: 116, height: 20)
        contentView.addSubview(recordingTriggerValueLabel)

        recordingTriggerCaptureButton = NSButton(title: "重新绑定", target: self, action: #selector(beginRecordingTriggerCapture))
        recordingTriggerCaptureButton.bezelStyle = .rounded
        recordingTriggerCaptureButton.frame = NSRect(x: 354, y: 724, width: 86, height: 28)
        recordingTriggerCaptureButton.toolTip = "按住一个按键，松开即可结束录音"
        contentView.addSubview(recordingTriggerCaptureButton)

        recordingTriggerResetButton = NSButton(title: "恢复 Fn", target: self, action: #selector(resetRecordingTrigger))
        recordingTriggerResetButton.bezelStyle = .rounded
        recordingTriggerResetButton.frame = NSRect(x: 448, y: 724, width: 78, height: 28)
        contentView.addSubview(recordingTriggerResetButton)

        let triggerHint = NSTextField(labelWithString: "按住开始录音，松开完成转写；推荐使用 Fn、右 Option 或功能键。")
        triggerHint.font = .systemFont(ofSize: 11)
        triggerHint.textColor = .secondaryLabelColor
        triggerHint.frame = NSRect(x: padding + 26, y: 708, width: windowWidth - padding * 2 - 26, height: 16)
        contentView.addSubview(triggerHint)

        var y: CGFloat = 678

        // ── ASR Section ──
        y = layoutSectionHeader(in: contentView, y: y, title: "语音识别 (ASR)", hint: "配置云端语音识别服务；留空则使用本地 Apple 语音识别", iconName: "ASRIcon")

        y -= 32
        contentView.addSubview(makeLabel("服务商:", y: y))
        asrProviderPopup = NSPopUpButton(frame: NSRect(x: padding + labelWidth + 8, y: y - 2, width: fieldWidth, height: 28), pullsDown: false)
        for provider in ASRProvider.allCases {
            asrProviderPopup.addItem(withTitle: provider.displayName)
        }
        asrProviderPopup.target = self
        asrProviderPopup.action = #selector(asrProviderChanged)
        contentView.addSubview(asrProviderPopup)

        y -= 32
        contentView.addSubview(makeLabel("API URL:", y: y))
        asrURLField = makeTextField(placeholder: "https://api.openai.com/v1/audio/transcriptions", y: y)
        contentView.addSubview(asrURLField)

        y -= 32
        contentView.addSubview(makeLabel("API Key:", y: y))
        let asrKeyFieldWidth = fieldWidth - 28
        asrKeyField = NSSecureTextField()
        asrKeyField.placeholderString = "your-api-key"
        asrKeyField.frame = NSRect(x: padding + labelWidth + 8, y: y, width: asrKeyFieldWidth, height: fieldHeight)
        asrKeyField.bezelStyle = .roundedBezel
        contentView.addSubview(asrKeyField)

        asrKeyPlainField = NSTextField()
        asrKeyPlainField.placeholderString = "your-api-key"
        asrKeyPlainField.frame = NSRect(x: padding + labelWidth + 8, y: y, width: asrKeyFieldWidth, height: fieldHeight)
        asrKeyPlainField.bezelStyle = .roundedBezel
        asrKeyPlainField.isHidden = true
        contentView.addSubview(asrKeyPlainField)

        asrKeyEyeButton = makeEyeButton(x: padding + labelWidth + 8 + asrKeyFieldWidth + 4, y: y, action: #selector(toggleASRKeyVisibility))
        contentView.addSubview(asrKeyEyeButton)

        y -= 32
        contentView.addSubview(makeLabel("模型:", y: y))
        asrModelField = makeTextField(placeholder: "glm-asr-2512", y: y)
        contentView.addSubview(asrModelField)

        y -= 36
        asrTestButton = NSButton(title: " 测试连接", target: self, action: #selector(testASR))
        asrTestButton.bezelStyle = .rounded
        asrTestButton.controlSize = .regular
        asrTestButton.frame = NSRect(x: windowWidth - padding - 90, y: y, width: 90, height: 28)
        if let icon = NSImage(named: "TestIcon") {
            icon.size = NSSize(width: 14, height: 14)
            asrTestButton.image = icon
            asrTestButton.imagePosition = .imageLeading
        }
        contentView.addSubview(asrTestButton)

        let asrClearButton = NSButton(title: "清除", target: self, action: #selector(clearASR))
        asrClearButton.bezelStyle = .rounded
        asrClearButton.frame = NSRect(x: windowWidth - padding - 90 - 60, y: y, width: 52, height: 28)
        contentView.addSubview(asrClearButton)

        asrStatusLabel = NSTextField(labelWithString: "")
        asrStatusLabel.font = NSFont.systemFont(ofSize: 11)
        asrStatusLabel.textColor = .secondaryLabelColor
        asrStatusLabel.lineBreakMode = .byTruncatingMiddle
        asrStatusLabel.frame = NSRect(x: padding + 20, y: y + 4, width: 330, height: 18)
        contentView.addSubview(asrStatusLabel)

        asrStatusIndicator = NSImageView(frame: NSRect(x: padding, y: y + 4, width: 16, height: 16))
        asrStatusIndicator.imageScaling = .scaleProportionallyUpOrDown
        asrStatusIndicator.isHidden = true
        contentView.addSubview(asrStatusIndicator)

        y -= sectionGap + 4
        contentView.addSubview(makeSeparator(y: y))

        y -= sectionGap + 4

        // ── LLM Section ──
        y = layoutSectionHeader(in: contentView, y: y, title: "文本纠错 (LLM)", hint: "可选，用大模型修正语音转写中的谐音、术语等错误", iconName: "LLMIcon")

        y -= 32
        contentView.addSubview(makeLabel("API URL:", y: y))
        llmURLField = makeTextField(placeholder: "https://api.openai.com/v1", y: y)
        contentView.addSubview(llmURLField)

        y -= 32
        contentView.addSubview(makeLabel("API Key:", y: y))
        let llmKeyFieldWidth = fieldWidth - 28
        llmKeyField = NSSecureTextField()
        llmKeyField.placeholderString = "sk-..."
        llmKeyField.frame = NSRect(x: padding + labelWidth + 8, y: y, width: llmKeyFieldWidth, height: fieldHeight)
        llmKeyField.bezelStyle = .roundedBezel
        contentView.addSubview(llmKeyField)

        llmKeyPlainField = NSTextField()
        llmKeyPlainField.placeholderString = "sk-..."
        llmKeyPlainField.frame = NSRect(x: padding + labelWidth + 8, y: y, width: llmKeyFieldWidth, height: fieldHeight)
        llmKeyPlainField.bezelStyle = .roundedBezel
        llmKeyPlainField.isHidden = true
        contentView.addSubview(llmKeyPlainField)

        llmKeyEyeButton = makeEyeButton(x: padding + labelWidth + 8 + llmKeyFieldWidth + 4, y: y, action: #selector(toggleLLMKeyVisibility))
        contentView.addSubview(llmKeyEyeButton)

        y -= 32
        contentView.addSubview(makeLabel("模型:", y: y))
        llmModelField = makeTextField(placeholder: "gpt-4o-mini", y: y)
        contentView.addSubview(llmModelField)

        y -= 36
        llmTestButton = NSButton(title: " 测试连接", target: self, action: #selector(testLLM))
        llmTestButton.bezelStyle = .rounded
        llmTestButton.controlSize = .regular
        llmTestButton.frame = NSRect(x: windowWidth - padding - 90, y: y, width: 90, height: 28)
        if let icon = NSImage(named: "TestIcon") {
            icon.size = NSSize(width: 14, height: 14)
            llmTestButton.image = icon
            llmTestButton.imagePosition = .imageLeading
        }
        contentView.addSubview(llmTestButton)

        let llmClearButton = NSButton(title: "清除", target: self, action: #selector(clearLLM))
        llmClearButton.bezelStyle = .rounded
        llmClearButton.frame = NSRect(x: windowWidth - padding - 90 - 60, y: y, width: 52, height: 28)
        contentView.addSubview(llmClearButton)

        llmStatusLabel = NSTextField(labelWithString: "")
        llmStatusLabel.font = NSFont.systemFont(ofSize: 11)
        llmStatusLabel.textColor = .secondaryLabelColor
        llmStatusLabel.lineBreakMode = .byTruncatingMiddle
        llmStatusLabel.frame = NSRect(x: padding + 20, y: y + 4, width: 330, height: 18)
        contentView.addSubview(llmStatusLabel)

        llmStatusIndicator = NSImageView(frame: NSRect(x: padding, y: y + 4, width: 16, height: 16))
        llmStatusIndicator.imageScaling = .scaleProportionallyUpOrDown
        llmStatusIndicator.isHidden = true
        contentView.addSubview(llmStatusIndicator)

        y -= sectionGap + 4
        contentView.addSubview(makeSeparator(y: y))

        y -= sectionGap + 4

        // ── Dictionary Section ──
        y = layoutSectionHeader(in: contentView, y: y, title: "替换词典", hint: "添加语音识别常见错误词，配合 LLM 可根据上下文智能替换", iconName: "DictionaryIcon")

        y -= 10

        let addButton = NSButton(title: "添加", target: self, action: #selector(addDictEntry))
        addButton.bezelStyle = .rounded
        addButton.frame = NSRect(x: padding, y: y - 24, width: 52, height: 24)
        contentView.addSubview(addButton)

        let removeButton = NSButton(title: "删除", target: self, action: #selector(removeDictEntry))
        removeButton.bezelStyle = .rounded
        removeButton.frame = NSRect(x: padding + 56, y: y - 24, width: 52, height: 24)
        contentView.addSubview(removeButton)

        y -= 32

        let tableHeight: CGFloat = max(y - 72, 120)
        let tableY: CGFloat = y - tableHeight
        let tableWidth = windowWidth - padding * 2

        let dictScrollView = NSScrollView(frame: NSRect(x: padding, y: tableY, width: tableWidth, height: tableHeight))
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
        let originalColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("original"))
        originalColumn.title = "识别错误"
        originalColumn.width = colWidth
        originalColumn.isEditable = true
        dictTableView.addTableColumn(originalColumn)

        let replacementColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("replacement"))
        replacementColumn.title = "替换为"
        replacementColumn.width = colWidth
        replacementColumn.isEditable = true
        dictTableView.addTableColumn(replacementColumn)

        dictScrollView.documentView = dictTableView
        contentView.addSubview(dictScrollView)

        // ── Bottom Save Bar ──
        let bottomY: CGFloat = 16
        saveButton = NSButton(title: "保存设置", target: self, action: #selector(saveSettings))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.controlSize = .large
        saveButton.frame = NSRect(x: windowWidth - padding - 110, y: bottomY, width: 110, height: 34)
        contentView.addSubview(saveButton)

        saveStatusLabel = NSTextField(labelWithString: "")
        saveStatusLabel.font = NSFont.systemFont(ofSize: 12)
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.lineBreakMode = .byTruncatingMiddle
        saveStatusLabel.frame = NSRect(x: padding, y: bottomY + 8, width: 300, height: 18)
        contentView.addSubview(saveStatusLabel)

        // Subtle grouped surfaces make the three independent configuration areas easier to scan.
        contentView.addSubview(makeSectionCard(y: 484, height: 220), positioned: .below, relativeTo: nil)
        contentView.addSubview(makeSectionCard(y: 282, height: 188), positioned: .below, relativeTo: nil)
        contentView.addSubview(makeSectionCard(y: 52, height: 216), positioned: .below, relativeTo: nil)
        contentView.addSubview(makeSectionCard(y: 708, height: 58), positioned: .below, relativeTo: nil)
        contentView.addSubview(makeSeparator(y: 52))
    }

    // MARK: - UI Helpers

    private func layoutSectionHeader(in view: NSView, y: CGFloat, title: String, hint: String, iconName: String? = nil) -> CGFloat {
        var curY = y
        var titleX = padding

        // Add icon if provided
        if let iconName = iconName, let icon = NSImage(named: iconName) {
            let iconView = NSImageView(frame: NSRect(x: padding, y: curY - 4, width: 28, height: 28))
            iconView.image = icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            view.addSubview(iconView)
            titleX += 36
        }

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.frame = NSRect(x: titleX, y: curY, width: 400, height: 20)
        view.addSubview(titleLabel)

        curY -= 22
        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.frame = NSRect(x: titleX, y: curY, width: windowWidth - titleX - padding, height: 16)
        view.addSubview(hintLabel)

        return curY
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
        field.frame = NSRect(x: padding + labelWidth + 8, y: y, width: fieldWidth, height: fieldHeight)
        return field
    }

    private func makeEyeButton(x: CGFloat, y: CGFloat, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示密钥")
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
        sep.frame = NSRect(x: padding, y: y, width: windowWidth - padding * 2, height: 1)
        return sep
    }

    private func makeSectionCard(y: CGFloat, height: CGFloat) -> NSVisualEffectView {
        let card = NSVisualEffectView(frame: NSRect(x: 12, y: y, width: windowWidth - 24, height: height))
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
            asrKeyEyeButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "隐藏密钥")
        } else {
            asrKeyField.stringValue = asrKeyPlainField.stringValue
            asrKeyPlainField.isHidden = true
            asrKeyField.isHidden = false
            asrKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示密钥")
        }
    }

    @objc private func toggleLLMKeyVisibility() {
        llmKeyVisible.toggle()
        if llmKeyVisible {
            llmKeyPlainField.stringValue = llmKeyField.stringValue
            llmKeyField.isHidden = true
            llmKeyPlainField.isHidden = false
            llmKeyEyeButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "隐藏密钥")
        } else {
            llmKeyField.stringValue = llmKeyPlainField.stringValue
            llmKeyPlainField.isHidden = true
            llmKeyField.isHidden = false
            llmKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示密钥")
        }
    }

    // MARK: - Load / Save

    private func loadSettings() {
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
        dictEntries = ReplacementDictionary.shared.entries
        dictTableView.reloadData()
    }

    private func setASRKeyValue(_ value: String) {
        asrKeyVisible = false
        asrKeyField.stringValue = value
        asrKeyPlainField.stringValue = value
        asrKeyField.isHidden = false
        asrKeyPlainField.isHidden = true
        asrKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示密钥")
    }

    private func setLLMKeyValue(_ value: String) {
        llmKeyVisible = false
        llmKeyField.stringValue = value
        llmKeyPlainField.stringValue = value
        llmKeyField.isHidden = false
        llmKeyPlainField.isHidden = true
        llmKeyEyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "显示密钥")
    }

    func reloadSettings() {
        loadSettings()
    }

    @objc private func saveSettings() {
        window?.makeFirstResponder(nil)
        saveStatusWorkItem?.cancel()

        // Validate ASR URL if provided
        let asrURL = asrURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !asrURL.isEmpty {
            guard APIEndpointPolicy.isAllowed(asrURL) else {
                saveStatusLabel.textColor = .systemRed
                saveStatusLabel.stringValue = "✗ ASR URL 需使用 HTTPS；本机或内网可用 HTTP"
                saveStatusLabel.toolTip = saveStatusLabel.stringValue
                return
            }
        }

        // Validate LLM URL if provided
        let llmURL = llmURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !llmURL.isEmpty {
            guard APIEndpointPolicy.isAllowed(llmURL) else {
                saveStatusLabel.textColor = .systemRed
                saveStatusLabel.stringValue = "✗ LLM URL 需使用 HTTPS；本机或内网可用 HTTP"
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
                saveStatusLabel.stringValue = "✗ 词典规则无效：\(message)"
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

        // Save Dictionary
        dictEntries = validatedEntries
        dictTableView.reloadData()
        ReplacementDictionary.shared.replaceAll(with: validatedEntries)

        UserDefaults.standard.set(selectedRecordingTrigger.rawValue, forKey: KeyMonitor.Trigger.preferenceKey)
        onRecordingTriggerChanged?(selectedRecordingTrigger)

        saveStatusLabel.textColor = .systemGreen
        saveStatusLabel.stringValue = "✓ 设置已保存 · 触发键：\(selectedRecordingTrigger.displayName)"
        saveStatusLabel.toolTip = nil
        let clearItem = DispatchWorkItem { [weak self] in
            self?.saveStatusLabel.stringValue = ""
        }
        saveStatusWorkItem = clearItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: clearItem)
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
        saveStatusLabel.stringValue = "ASR 配置已清空，保存后生效"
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
            placeholder = "可留空（本机 Cohere Transcribe 无需 Key）"
        case .senseVoice:
            placeholder = "可留空（SenseVoice 默认无需 Key）"
        default:
            placeholder = "your-api-key"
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
        saveStatusLabel.stringValue = "LLM 配置已清空，保存后生效"
    }

    private func updateLLMKeyPlaceholder(for baseURL: String) {
        let placeholder = LLMConfig.allowsEmptyAPIKey(for: baseURL)
            ? "可留空（本机模型无需 Key）"
            : "sk-..."
        llmKeyField.placeholderString = placeholder
        llmKeyPlainField.placeholderString = placeholder
    }

    // MARK: - Recording Trigger

    @objc private func beginRecordingTriggerCapture() {
        if isCapturingRecordingTrigger {
            stopRecordingTriggerCapture()
            saveStatusLabel.textColor = .secondaryLabelColor
            saveStatusLabel.stringValue = "已取消重新绑定"
            return
        }

        isCapturingRecordingTrigger = true
        onRecordingTriggerCaptureChanged?(true)
        recordingTriggerCaptureButton.title = "取消"
        recordingTriggerResetButton.isEnabled = false
        saveButton.isEnabled = false
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = "请按下要用于录音的单个按键"

        recordingTriggerCaptureMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown]
        ) { [weak self] event in
            guard let self, self.isCapturingRecordingTrigger else { return event }
            guard let trigger = KeyMonitor.Trigger.capture(from: event) else { return event }

            self.selectedRecordingTrigger = trigger
            self.updateRecordingTriggerDisplay()
            self.stopRecordingTriggerCapture()
            self.saveStatusLabel.textColor = .secondaryLabelColor
            self.saveStatusLabel.stringValue = "触发键已更新，点击“保存设置”后生效"
            return nil
        }
    }

    @objc private func resetRecordingTrigger() {
        selectedRecordingTrigger = .defaultTrigger
        updateRecordingTriggerDisplay()
        saveStatusLabel.textColor = .secondaryLabelColor
        saveStatusLabel.stringValue = "已恢复为 Fn，点击“保存设置”后生效"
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
        recordingTriggerCaptureButton?.title = "重新绑定"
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
            asrStatusLabel.stringValue = config.provider.allowsEmptyAPIKey ? "请填写 ASR URL 和模型" : "请填写所有 ASR 字段"
            asrStatusLabel.toolTip = asrStatusLabel.stringValue
            asrStatusIndicator.isHidden = true
            return
        }
        guard APIEndpointPolicy.isAllowed(config.baseURL) else {
            asrStatusLabel.textColor = .systemRed
            asrStatusLabel.stringValue = "API URL 无效或不安全"
            asrStatusLabel.toolTip = "请使用 HTTPS；本机或内网模型可使用 HTTP"
            asrStatusIndicator.image = NSImage(named: "ErrorIndicator")
            asrStatusIndicator.isHidden = false
            return
        }

        asrTestTask?.cancel()
        asrStatusLabel.textColor = .secondaryLabelColor
        asrStatusLabel.stringValue = "测试中…"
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
            llmStatusLabel.stringValue = allowsEmptyKey ? "请填写 LLM URL 和模型" : "请填写所有 LLM 字段"
            llmStatusLabel.toolTip = llmStatusLabel.stringValue
            llmStatusIndicator.isHidden = true
            return
        }
        guard APIEndpointPolicy.isAllowed(config.baseURL) else {
            llmStatusLabel.textColor = .systemRed
            llmStatusLabel.stringValue = "API URL 无效或不安全"
            llmStatusLabel.toolTip = "请使用 HTTPS；本机或内网模型可使用 HTTP"
            llmStatusIndicator.image = NSImage(named: "ErrorIndicator")
            llmStatusIndicator.isHidden = false
            return
        }

        llmTestTask?.cancel()
        llmStatusLabel.textColor = .secondaryLabelColor
        llmStatusLabel.stringValue = "测试中…"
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
