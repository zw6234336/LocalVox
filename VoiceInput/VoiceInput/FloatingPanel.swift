import Cocoa
import QuartzCore

// MARK: - Mode & Metadata

enum FloatingPanelMode {
    case recording
    case finalizing
    case refining
    case delivered
    case result
    case notice
}

enum FloatingPanelDismissStyle {
    case standard
    case delivered
    case cancelled
}

enum FloatingHUDTheme: String, CaseIterable {
    case porcelainBlue
    case inkWash
    case acousticTech

    static let preferenceKey = "floatingHUDTheme"
    static let defaultTheme: FloatingHUDTheme = .porcelainBlue

    static func current(defaults: UserDefaults = .standard) -> FloatingHUDTheme {
        guard let raw = defaults.string(forKey: preferenceKey) else {
            return defaultTheme
        }
        if raw == "porcelainInk" {
            return .porcelainBlue
        }
        return FloatingHUDTheme(rawValue: raw) ?? defaultTheme
    }

    var displayName: String {
        switch self {
        case .porcelainBlue: return L10n.tr("settings.hud_theme.porcelain_blue")
        case .inkWash: return L10n.tr("settings.hud_theme.ink_wash")
        case .acousticTech: return L10n.tr("settings.hud_theme.acoustic_tech")
        }
    }

    var usesTraditionalSeal: Bool {
        self == .porcelainBlue || self == .inkWash
    }
}

struct FloatingHUDMetadata: Equatable {
    var targetAppName: String?
    var engineBadge: String
    var isLocalPrivate: Bool
    var languageLabel: String
    var styleLabel: String
    var isHandsFreeLocked: Bool
    var elapsedClock: String
    var characterCount: Int
    var elapsedSeconds: TimeInterval?
    var usesAIStage: Bool

    static let `default` = FloatingHUDMetadata(
        targetAppName: nil,
        engineBadge: L10n.tr("floating.engine.apple"),
        isLocalPrivate: true,
        languageLabel: "",
        styleLabel: "",
        isHandsFreeLocked: false,
        elapsedClock: "00:00",
        characterCount: 0,
        elapsedSeconds: nil,
        usesAIStage: false
    )
}

// MARK: - FloatingPanel

@MainActor
final class FloatingPanel {

    private let panel: HUDPanel
    private let contentView: ParticleStreamCapsuleView
    private var visibilityGeneration = 0
    private var preferredWidth = FloatingPanel.recordingWidth
    private var presentationScreen: NSScreen?

    var onRefine: (() -> Void)?

    static var activeTheme: FloatingHUDTheme {
        get { FloatingHUDTheme.current() }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: FloatingHUDTheme.preferenceKey) }
    }
    static let panelHeight: CGFloat = 46
    static let cornerRadius: CGFloat = 23
    private static let recordingWidth: CGFloat = 212
    /// Distance from the visible screen bottom edge. Sits cleanly above the macOS Dock.
    private static let bottomOffset: CGFloat = 80

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.recordingWidth, height: Self.panelHeight)
        panel = HUDPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true

        contentView = ParticleStreamCapsuleView(frame: frame)
        panel.contentView = contentView
    }

    func show() {
        visibilityGeneration += 1
        presentationScreen = screenContainingMouse() ?? presentationScreen ?? NSScreen.main

        let targetWidth = contentView.preferredTotalWidth()
        preferredWidth = targetWidth
        let targetFrame = centeredFrame(width: targetWidth)

        if panel.isVisible && panel.alphaValue > 0.85 {
            panel.alphaValue = 1
            adjustWidth()
            return
        }

        if shouldReduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
            return
        }

        let startFrame = targetFrame.offsetBy(dx: 0, dy: -6).insetBy(dx: 12, dy: 4)
        panel.alphaValue = 0
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.30, 1.38, 0.60, 1.0)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    func hide(style: FloatingPanelDismissStyle = .standard) {
        visibilityGeneration += 1
        let generation = visibilityGeneration
        contentView.stopAnimating()

        if shouldReduceMotion || !panel.isVisible {
            panel.alphaValue = 0
            panel.orderOut(nil)
            contentView.reset()
            return
        }

        let baseFrame = panel.frame
        let endFrame: NSRect
        let duration: TimeInterval
        let timing: CAMediaTimingFunction

        switch style {
        case .delivered:
            endFrame = baseFrame.offsetBy(dx: 0, dy: 14)
            duration = 0.25
            timing = CAMediaTimingFunction(name: .easeOut)
        case .cancelled:
            endFrame = baseFrame.offsetBy(dx: 0, dy: -10).insetBy(dx: 8, dy: 2)
            duration = 0.19
            timing = CAMediaTimingFunction(name: .easeIn)
        case .standard:
            endFrame = baseFrame.insetBy(dx: 12, dy: 4)
            duration = 0.19
            timing = CAMediaTimingFunction(name: .easeIn)
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = timing
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 0
            panel.animator().setFrame(endFrame, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.visibilityGeneration == generation else { return }
                self.panel.orderOut(nil)
                self.contentView.reset()
            }
        })
    }

    func update(level: Float) {
        let clamped = min(1.0, max(0.0, level))
        update(spectrum: AudioEngine.VoiceSpectrum(
            level: clamped,
            low: clamped * 0.85,
            mid: clamped,
            high: clamped * 0.65
        ))
    }

    func update(spectrum: AudioEngine.VoiceSpectrum) {
        contentView.updateSpectrum(spectrum)
    }

    func update(text: String) {
        contentView.updateText(text)
        adjustWidth()
    }

    func updateStatus(_ status: String) {
        contentView.updateStatus(status)
        adjustWidth()
    }

    func update(metadata: FloatingHUDMetadata) {
        contentView.updateMetadata(metadata)
        adjustWidth()
    }

    func triggerHandsFreeLockPulse() {
        contentView.playLockInPulse()
        guard panel.isVisible, !shouldReduceMotion else { return }

        let resting = centeredFrame(width: preferredWidth)
        let expanded = resting.insetBy(dx: -7, dy: -2.5)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.09
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(expanded, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panel.isVisible else { return }
                let target = self.centeredFrame(width: self.preferredWidth)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1.0)
                    ctx.allowsImplicitAnimation = true
                    self.panel.animator().setFrame(target, display: true)
                }
            }
        })
    }

    func setMode(_ mode: FloatingPanelMode) {
        contentView.setMode(mode)
        if mode == .result {
            panel.ignoresMouseEvents = false
            contentView.onRefineClicked = { [weak self] in
                self?.onRefine?()
            }
        } else {
            panel.ignoresMouseEvents = true
        }
        adjustWidth()
    }

    func reloadLocalizedUI() {
        contentView.reloadLocalizedUI()
        adjustWidth()
    }

    func reloadTheme() {
        contentView.reloadTheme()
        if panel.isVisible {
            adjustWidth()
        }
    }

    func previewThemeBriefly() {
        visibilityGeneration += 1
        contentView.updateMetadata(.default)
        contentView.updateText("")
        contentView.setMode(.recording)
        contentView.reloadTheme()
        show()
        let gen = visibilityGeneration

        let pulses: [(TimeInterval, AudioEngine.VoiceSpectrum)] = [
            (0.10, AudioEngine.VoiceSpectrum(level: 0.42, low: 0.48, mid: 0.36, high: 0.25)),
            (0.55, AudioEngine.VoiceSpectrum(level: 0.62, low: 0.70, mid: 0.54, high: 0.38)),
            (1.05, AudioEngine.VoiceSpectrum(level: 0.18, low: 0.20, mid: 0.16, high: 0.10)),
            (1.45, .silent)
        ]
        for (delay, spectrum) in pulses {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.visibilityGeneration == gen else { return }
                self.update(spectrum: spectrum)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.90) { [weak self] in
            guard let self, self.visibilityGeneration == gen else { return }
            self.hide(style: .standard)
        }
    }

    // MARK: - Layout

    private func adjustWidth() {
        let targetWidth = contentView.preferredTotalWidth()
        preferredWidth = targetWidth
        let newFrame = centeredFrame(width: targetWidth)

        if shouldReduceMotion || !panel.isVisible {
            panel.setFrame(newFrame, display: true)
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(newFrame, display: true)
        }
    }

    private func centeredFrame(width: CGFloat) -> NSRect {
        guard let screen = presentationScreen ?? NSScreen.main else {
            return NSRect(x: 100, y: 80, width: width, height: Self.panelHeight)
        }
        let screenFrame = screen.visibleFrame
        let x = screenFrame.midX - width / 2
        let y = screenFrame.minY + Self.bottomOffset
        return NSRect(x: x, y: y, width: width, height: Self.panelHeight)
    }

    private func screenContainingMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first {
            NSMouseInRect(mouseLocation, $0.frame, false)
        }
    }

    private var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

// MARK: - HUDPanel

private class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - ParticleStreamCapsuleView

private final class ParticleStreamCapsuleView: NSView {

    private let vfxBackground: NSVisualEffectView
    private let glassTintLayer = CALayer()
    private let stageCanvas: AcousticParticleStageView
    private let borderLayer = CAShapeLayer()
    private let innerPorcelainRimLayer = CAShapeLayer()

    private let leftDotLayer = CALayer()
    private let leftGlyphView: NSImageView
    private let sealStampContainer = NSView()
    private let sealStampLabel = NSTextField(labelWithString: "")
    private let rightWhisperLabel: NSTextField
    private let textLabel: NSTextField
    private let refineButton: NSButton

    var onRefineClicked: (() -> Void)?

    private var currentMode: FloatingPanelMode = .recording
    private var metadata = FloatingHUDMetadata.default
    private var rawTranscriptText = ""
    private var customStatusOverride: String?
    private var currentAudioLevel: CGFloat = 0

    // Compact stage widths: 212 -> 168 -> 192 -> 144
    private static let recordingWidth: CGFloat = 212
    private static let finalizingWidth: CGFloat = 168
    private static let refiningWidth: CGFloat = 192
    private static let deliveredWidth: CGFloat = 144
    private static let partialMinWidth: CGFloat = 280
    private static let partialMaxWidth: CGFloat = 420
    private static let textMinWidth: CGFloat = 220
    private static let textMaxWidth: CGFloat = 440
    private static let refineButtonW: CGFloat = 82

    override init(frame: NSRect) {
        vfxBackground = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        vfxBackground.material = .hudWindow
        vfxBackground.blendingMode = .behindWindow
        vfxBackground.state = .active
        vfxBackground.isEmphasized = false
        vfxBackground.wantsLayer = true
        vfxBackground.layer?.cornerRadius = FloatingPanel.cornerRadius
        vfxBackground.layer?.masksToBounds = true

        stageCanvas = AcousticParticleStageView(frame: NSRect(origin: .zero, size: frame.size))
        stageCanvas.wantsLayer = true
        stageCanvas.layer?.cornerRadius = FloatingPanel.cornerRadius
        stageCanvas.layer?.masksToBounds = true

        leftGlyphView = NSImageView(frame: NSRect(x: 11, y: (frame.height - 10) / 2, width: 10, height: 10))
        leftGlyphView.imageScaling = .scaleProportionallyUpOrDown
        leftGlyphView.isHidden = true

        sealStampContainer.frame = NSRect(x: 10.5, y: (frame.height - 17) / 2, width: 17, height: 17)
        sealStampContainer.wantsLayer = true
        sealStampContainer.layer?.cornerRadius = 3.5
        sealStampContainer.layer?.masksToBounds = true
        sealStampContainer.isHidden = true

        sealStampLabel.alignment = .center
        sealStampLabel.isEditable = false
        sealStampLabel.isSelectable = false
        sealStampLabel.isBezeled = false
        sealStampLabel.drawsBackground = false
        sealStampLabel.maximumNumberOfLines = 1
        sealStampLabel.font = NSFont(name: "STSongti-SC-Bold", size: 9.5)
            ?? NSFont(name: "Songti SC", size: 9.5)
            ?? NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        sealStampContainer.addSubview(sealStampLabel)

        rightWhisperLabel = NSTextField(labelWithString: "")
        rightWhisperLabel.alignment = .right
        rightWhisperLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        rightWhisperLabel.textColor = NSColor.white.withAlphaComponent(0.42)
        rightWhisperLabel.lineBreakMode = .byClipping
        rightWhisperLabel.maximumNumberOfLines = 1
        rightWhisperLabel.alphaValue = 0
        rightWhisperLabel.isHidden = true

        textLabel = NSTextField(labelWithString: "")
        textLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        textLabel.textColor = NSColor.white.withAlphaComponent(0.93)
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.isHidden = true

        refineButton = NSButton(frame: NSRect(
            x: frame.width - 10 - Self.refineButtonW,
            y: (frame.height - 24) / 2,
            width: Self.refineButtonW,
            height: 24
        ))
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.font = .systemFont(ofSize: 11, weight: .medium)
        refineButton.isBordered = false
        refineButton.wantsLayer = true
        refineButton.contentTintColor = NSColor.white.withAlphaComponent(0.90)
        refineButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.11).cgColor
        refineButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        refineButton.layer?.borderWidth = 0.8
        refineButton.layer?.cornerRadius = 12
        refineButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.imagePosition = .imageLeading
        refineButton.toolTip = L10n.tr("floating.button.ai_refine.tooltip")
        refineButton.setAccessibilityLabel(L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.isHidden = true

        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = FloatingPanel.cornerRadius
        layer?.masksToBounds = true

        vfxBackground.layer?.addSublayer(glassTintLayer)
        updateGlassBackdrop()

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineWidth = (FloatingPanel.activeTheme == .porcelainBlue) ? 1.0 : ((FloatingPanel.activeTheme == .inkWash) ? 0.95 : 0.9)
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.13).cgColor

        innerPorcelainRimLayer.fillColor = NSColor.clear.cgColor
        innerPorcelainRimLayer.lineWidth = (FloatingPanel.activeTheme == .porcelainBlue) ? 0.85 : 0.55
        innerPorcelainRimLayer.strokeColor = NSColor.clear.cgColor
        innerPorcelainRimLayer.isHidden = true

        leftDotLayer.cornerRadius = 3.0

        refineButton.target = self
        refineButton.action = #selector(refineButtonTapped)

        addSubview(vfxBackground)
        addSubview(stageCanvas)
        layer?.addSublayer(borderLayer)
        layer?.addSublayer(innerPorcelainRimLayer)
        layer?.addSublayer(leftDotLayer)
        addSubview(leftGlyphView)
        addSubview(sealStampContainer)
        addSubview(rightWhisperLabel)
        addSubview(textLabel)
        addSubview(refineButton)

        renderContent()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutContent()
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGlassBackdrop()
        renderContent()
        stageCanvas.needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func updateGlassBackdrop() {
        let dark = isDarkAppearance
        let theme = FloatingPanel.activeTheme
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch theme {
        case .porcelainBlue, .inkWash:
            glassTintLayer.backgroundColor = NSColor.clear.cgColor
        case .acousticTech:
            if dark {
                glassTintLayer.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.24).cgColor
            } else {
                glassTintLayer.backgroundColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16).cgColor
            }
        }
        CATransaction.commit()

        if dark {
            refineButton.contentTintColor = NSColor.white.withAlphaComponent(0.90)
            refineButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.11).cgColor
            refineButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        } else {
            switch theme {
            case .porcelainBlue:
                refineButton.contentTintColor = NSColor(calibratedRed: 0.08, green: 0.24, blue: 0.42, alpha: 0.90)
                refineButton.layer?.backgroundColor = NSColor(calibratedRed: 0.17, green: 0.42, blue: 0.64, alpha: 0.10).cgColor
                refineButton.layer?.borderColor = NSColor(calibratedRed: 0.17, green: 0.42, blue: 0.64, alpha: 0.22).cgColor
            case .inkWash:
                refineButton.contentTintColor = NSColor(calibratedRed: 0.18, green: 0.19, blue: 0.21, alpha: 0.90)
                refineButton.layer?.backgroundColor = NSColor(calibratedRed: 0.18, green: 0.19, blue: 0.21, alpha: 0.08).cgColor
                refineButton.layer?.borderColor = NSColor(calibratedRed: 0.18, green: 0.19, blue: 0.21, alpha: 0.20).cgColor
            case .acousticTech:
                refineButton.contentTintColor = NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.18, alpha: 0.88)
                refineButton.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.06).cgColor
                refineButton.layer?.borderColor = NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.14).cgColor
            }
        }
    }

    func reloadTheme() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch FloatingPanel.activeTheme {
        case .porcelainBlue:
            borderLayer.lineWidth = 1.0
            innerPorcelainRimLayer.lineWidth = 0.85
        case .inkWash:
            borderLayer.lineWidth = 0.95
            innerPorcelainRimLayer.lineWidth = 0.55
        case .acousticTech:
            borderLayer.lineWidth = 0.9
        }
        CATransaction.commit()
        updateGlassBackdrop()
        renderContent()
        stageCanvas.needsDisplay = true
    }

    // MARK: - Public Updates

    func updateSpectrum(_ spectrum: AudioEngine.VoiceSpectrum) {
        currentAudioLevel = min(1.0, max(0.0, CGFloat(spectrum.level)))
        stageCanvas.updateSpectrum(spectrum)
        updateBorderAppearance()
    }

    func updateText(_ text: String) {
        let hadPartial = hasRecordingPartialText
        rawTranscriptText = text
        if currentMode == .recording && hadPartial != hasRecordingPartialText {
            stageCanvas.setHasLivePartialText(hasRecordingPartialText)
        }
        renderContent()
    }

    func updateStatus(_ status: String) {
        customStatusOverride = status
        renderContent()
    }

    func updateMetadata(_ metadata: FloatingHUDMetadata) {
        let lockChanged = metadata.isHandsFreeLocked != self.metadata.isHandsFreeLocked
        self.metadata = metadata
        if lockChanged && currentMode == .recording {
            stageCanvas.setHandsFreeLocked(metadata.isHandsFreeLocked)
        }
        renderContent()
    }

    func playLockInPulse() {
        stageCanvas.setHandsFreeLocked(true)
        stageCanvas.triggerLockBurst()
        updateLeftAnchor()
        updateBorderAppearance()
        renderContent()
    }

    func setMode(_ mode: FloatingPanelMode) {
        currentMode = mode
        customStatusOverride = nil
        stageCanvas.setMode(
            mode,
            handsFreeLocked: metadata.isHandsFreeLocked,
            hasPartialText: hasRecordingPartialText
        )
        renderContent()
    }

    func reloadLocalizedUI() {
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.toolTip = L10n.tr("floating.button.ai_refine.tooltip")
        refineButton.setAccessibilityLabel(L10n.tr("floating.button.ai_refine.accessibility"))
        renderContent()
    }

    func stopAnimating() {
        stageCanvas.stopAnimating()
    }

    func reset() {
        rawTranscriptText = ""
        customStatusOverride = nil
        currentAudioLevel = 0
        textLabel.stringValue = ""
        rightWhisperLabel.stringValue = ""
        rightWhisperLabel.alphaValue = 0
        leftGlyphView.isHidden = true
        leftDotLayer.isHidden = true
        sealStampContainer.isHidden = true
        sealStampContainer.layer?.removeAnimation(forKey: "sealBreath")
        sealStampLabel.stringValue = ""
        rightWhisperLabel.isHidden = true
        textLabel.isHidden = true
        refineButton.isHidden = true
        stageCanvas.reset()
        layoutContent()
    }

    // MARK: - Sizing

    private var hasRecordingPartialText: Bool {
        currentMode == .recording && !rawTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func preferredTotalWidth() -> CGFloat {
        switch currentMode {
        case .recording:
            if hasRecordingPartialText {
                let textW = ceil((rawTranscriptText as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium)
                ]).width)
                return min(Self.partialMaxWidth, max(Self.partialMinWidth, textW + 58))
            }
            return Self.recordingWidth

        case .finalizing:
            return Self.finalizingWidth

        case .refining:
            return Self.refiningWidth

        case .delivered:
            return Self.deliveredWidth

        case .result:
            let textW = ceil((textLabel.stringValue as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium)
            ]).width)
            return min(Self.textMaxWidth, max(Self.textMinWidth, 30 + textW + 12 + Self.refineButtonW + 12))

        case .notice:
            let textW = ceil((textLabel.stringValue as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium)
            ]).width)
            return min(Self.textMaxWidth, max(Self.textMinWidth, 30 + textW + 18))
        }
    }

    // MARK: - Rendering & Layout

    private static func parseClockSeconds(_ clock: String) -> Int {
        let parts = clock.split(separator: ":")
        guard parts.count == 2,
              let minutes = Int(parts[0]),
              let seconds = Int(parts[1]) else {
            return 0
        }
        return max(0, minutes * 60 + seconds)
    }

    private func setRightWhisperVisible(_ visible: Bool, animated: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !visible {
            rightWhisperLabel.alphaValue = 0
            rightWhisperLabel.isHidden = true
            return
        }

        let wasHidden = rightWhisperLabel.isHidden || rightWhisperLabel.alphaValue < 0.05
        rightWhisperLabel.isHidden = false
        if !animated || reduceMotion || !wasHidden {
            rightWhisperLabel.alphaValue = 1
            return
        }

        rightWhisperLabel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            rightWhisperLabel.animator().alphaValue = 1
        }
    }

    private func renderContent() {
        updateGlassBackdrop()
        updateLeftAnchor()
        updateBorderAppearance()

        let dark = isDarkAppearance
        let theme = FloatingPanel.activeTheme
        let primaryTextColor: NSColor
        let whisperTextColor: NSColor
        switch theme {
        case .porcelainBlue:
            primaryTextColor = dark
                ? NSColor(calibratedRed: 0.94, green: 0.97, blue: 0.995, alpha: 0.94)
                : NSColor(calibratedRed: 0.08, green: 0.20, blue: 0.34, alpha: 0.92)
            whisperTextColor = dark
                ? NSColor(calibratedRed: 0.68, green: 0.81, blue: 0.91, alpha: 0.56)
                : NSColor(calibratedRed: 0.18, green: 0.34, blue: 0.50, alpha: 0.56)
        case .inkWash:
            primaryTextColor = dark
                ? NSColor(calibratedRed: 0.93, green: 0.92, blue: 0.90, alpha: 0.94)
                : NSColor(calibratedRed: 0.10, green: 0.105, blue: 0.115, alpha: 0.92)
            whisperTextColor = dark
                ? NSColor(calibratedRed: 0.66, green: 0.68, blue: 0.70, alpha: 0.54)
                : NSColor(calibratedRed: 0.34, green: 0.35, blue: 0.37, alpha: 0.56)
        case .acousticTech:
            primaryTextColor = dark
                ? NSColor.white.withAlphaComponent(0.94)
                : NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.15, alpha: 0.88)
            whisperTextColor = dark
                ? NSColor.white.withAlphaComponent(0.44)
                : NSColor(calibratedRed: 0.12, green: 0.15, blue: 0.20, alpha: 0.48)
        }

        switch currentMode {
        case .recording:
            stageCanvas.startAnimating()
            refineButton.isHidden = true

            if hasRecordingPartialText {
                setRightWhisperVisible(false, animated: false)
                textLabel.isHidden = false
                textLabel.lineBreakMode = .byTruncatingHead
                textLabel.font = .systemFont(ofSize: 12, weight: .medium)
                textLabel.textColor = primaryTextColor
                textLabel.stringValue = rawTranscriptText
            } else {
                textLabel.isHidden = true
                let elapsedSeconds = Self.parseClockSeconds(metadata.elapsedClock)
                let shouldRevealTimer = elapsedSeconds >= 4
                rightWhisperLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                rightWhisperLabel.textColor = whisperTextColor
                if let override = customStatusOverride, !override.isEmpty, metadata.elapsedClock == "00:00" {
                    rightWhisperLabel.stringValue = override
                } else {
                    rightWhisperLabel.stringValue = metadata.elapsedClock
                }
                setRightWhisperVisible(shouldRevealTimer, animated: true)
            }

        case .finalizing:
            stageCanvas.startAnimating()
            textLabel.isHidden = true
            refineButton.isHidden = true
            rightWhisperLabel.font = .systemFont(ofSize: 10, weight: .medium)
            rightWhisperLabel.textColor = whisperTextColor
            rightWhisperLabel.stringValue = L10n.tr("floating.stage.transcribe")
            setRightWhisperVisible(true, animated: false)

        case .refining:
            stageCanvas.startAnimating()
            textLabel.isHidden = true
            refineButton.isHidden = true
            rightWhisperLabel.font = .systemFont(ofSize: 10, weight: .medium)
            rightWhisperLabel.textColor = whisperTextColor
            rightWhisperLabel.stringValue = L10n.tr("floating.stage.refine")
            setRightWhisperVisible(true, animated: false)

        case .delivered:
            stageCanvas.startAnimating()
            setRightWhisperVisible(false, animated: false)
            refineButton.isHidden = true
            textLabel.isHidden = false
            textLabel.font = .systemFont(ofSize: 12, weight: .medium)
            textLabel.textColor = primaryTextColor
            let count = max(1, metadata.characterCount)
            textLabel.stringValue = L10n.fmt("floating.meta.char_count", count)

        case .result:
            stageCanvas.stopAnimatingForStaticOverlay()
            setRightWhisperVisible(false, animated: false)
            textLabel.isHidden = false
            textLabel.lineBreakMode = .byTruncatingTail
            textLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            textLabel.textColor = primaryTextColor
            textLabel.stringValue = rawTranscriptText
            refineButton.isHidden = false

        case .notice:
            stageCanvas.stopAnimatingForStaticOverlay()
            setRightWhisperVisible(false, animated: false)
            refineButton.isHidden = true
            textLabel.isHidden = false
            textLabel.lineBreakMode = .byTruncatingTail
            textLabel.font = .systemFont(ofSize: 12, weight: .medium)
            textLabel.textColor = primaryTextColor
            textLabel.stringValue = rawTranscriptText
        }

        layoutContent()
    }

    private func updateLeftAnchor() {
        leftDotLayer.removeAnimation(forKey: "dotBreath")
        sealStampContainer.layer?.removeAnimation(forKey: "sealBreath")
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let dark = isDarkAppearance
        let theme = FloatingPanel.activeTheme

        if theme.usesTraditionalSeal {
            leftDotLayer.isHidden = true
            leftGlyphView.isHidden = true

            if currentMode == .delivered {
                sealStampContainer.isHidden = true
                return
            }

            let sealText: String
            let sealBg: NSColor
            var sealBorder = NSColor.white.withAlphaComponent(0.22)
            var sealBorderWidth: CGFloat = 0.6
            var breatheRange: (from: CGFloat, duration: CFTimeInterval)? = nil

            switch currentMode {
            case .recording:
                if metadata.isHandsFreeLocked {
                    sealText = "锁"
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.78, green: 0.22, blue: 0.18, alpha: 0.96)
                        : NSColor(calibratedRed: 0.64, green: 0.14, blue: 0.11, alpha: 0.96)
                    sealBorder = NSColor.white.withAlphaComponent(0.55)
                    sealBorderWidth = 0.8
                } else {
                    sealText = "声"
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.84, green: 0.28, blue: 0.23, alpha: 0.94)
                        : NSColor(calibratedRed: 0.72, green: 0.20, blue: 0.15, alpha: 0.95)
                    breatheRange = (from: 0.78, duration: 1.1)
                }
            case .finalizing:
                sealText = "译"
                if theme == .porcelainBlue {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.24, green: 0.52, blue: 0.78, alpha: 0.92)
                        : NSColor(calibratedRed: 0.13, green: 0.33, blue: 0.56, alpha: 0.92)
                } else {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.34, green: 0.36, blue: 0.39, alpha: 0.92)
                        : NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.19, alpha: 0.92)
                }
                breatheRange = (from: 0.68, duration: 0.85)
            case .refining:
                sealText = "润"
                if theme == .porcelainBlue {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.30, green: 0.58, blue: 0.84, alpha: 0.92)
                        : NSColor(calibratedRed: 0.08, green: 0.24, blue: 0.42, alpha: 0.94)
                } else {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.42, green: 0.44, blue: 0.48, alpha: 0.92)
                        : NSColor(calibratedRed: 0.09, green: 0.095, blue: 0.105, alpha: 0.94)
                }
            case .result:
                sealText = "成"
                if theme == .porcelainBlue {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.68, alpha: 0.92)
                        : NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.44, alpha: 0.94)
                } else {
                    sealBg = dark
                        ? NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.48, alpha: 0.92)
                        : NSColor(calibratedRed: 0.14, green: 0.40, blue: 0.34, alpha: 0.94)
                }
            case .notice:
                sealText = "警"
                sealBg = dark
                    ? NSColor(calibratedRed: 0.88, green: 0.48, blue: 0.08, alpha: 0.95)
                    : NSColor(calibratedRed: 0.74, green: 0.33, blue: 0.05, alpha: 0.95)
                sealBorder = NSColor.white.withAlphaComponent(0.28)
            case .delivered:
                sealText = ""
                sealBg = .clear
            }

            sealStampContainer.isHidden = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sealStampContainer.layer?.backgroundColor = sealBg.cgColor
            sealStampContainer.layer?.borderColor = sealBorder.cgColor
            sealStampContainer.layer?.borderWidth = sealBorderWidth
            CATransaction.commit()

            sealStampLabel.textColor = NSColor(calibratedRed: 0.99, green: 0.98, blue: 0.96, alpha: 0.96)
            sealStampLabel.stringValue = sealText
            sealStampLabel.sizeToFit()
            let labelH = sealStampLabel.frame.height
            sealStampLabel.frame = NSRect(x: 0, y: (17.0 - labelH) / 2.0, width: 17.0, height: labelH)

            if !reduceMotion, let breathe = breatheRange {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = breathe.from
                pulse.toValue = 1.0
                pulse.duration = breathe.duration
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                sealStampContainer.layer?.add(pulse, forKey: "sealBreath")
            }
            return
        }

        sealStampContainer.isHidden = true

        switch currentMode {
        case .recording:
            let recordRed = dark
                ? NSColor(calibratedRed: 1.0, green: 0.33, blue: 0.29, alpha: 0.94)
                : NSColor(calibratedRed: 0.90, green: 0.22, blue: 0.20, alpha: 0.94)
            if metadata.isHandsFreeLocked {
                leftDotLayer.isHidden = true
                leftGlyphView.isHidden = false
                leftGlyphView.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
                leftGlyphView.contentTintColor = recordRed
            } else {
                leftGlyphView.isHidden = true
                leftDotLayer.isHidden = false
                leftDotLayer.backgroundColor = recordRed.cgColor
                if !reduceMotion {
                    let pulse = CABasicAnimation(keyPath: "opacity")
                    pulse.fromValue = 0.55
                    pulse.toValue = 1.0
                    pulse.duration = 0.85
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    leftDotLayer.add(pulse, forKey: "dotBreath")
                }
            }

        case .finalizing:
            leftGlyphView.isHidden = true
            leftDotLayer.isHidden = false
            leftDotLayer.backgroundColor = (dark
                ? NSColor(calibratedRed: 0.74, green: 0.90, blue: 0.99, alpha: 0.88)
                : NSColor(calibratedRed: 0.01, green: 0.52, blue: 0.78, alpha: 0.90)
            ).cgColor
            if !reduceMotion {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.48
                pulse.toValue = 1.0
                pulse.duration = 0.75
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                leftDotLayer.add(pulse, forKey: "dotBreath")
            }

        case .refining:
            leftDotLayer.isHidden = true
            leftGlyphView.isHidden = false
            leftGlyphView.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            leftGlyphView.contentTintColor = dark
                ? NSColor(calibratedRed: 0.65, green: 0.71, blue: 0.99, alpha: 0.92)
                : NSColor(calibratedRed: 0.31, green: 0.27, blue: 0.90, alpha: 0.92)

        case .delivered:
            leftDotLayer.isHidden = true
            leftGlyphView.isHidden = true

        case .result:
            leftGlyphView.isHidden = true
            leftDotLayer.isHidden = false
            leftDotLayer.backgroundColor = (dark
                ? NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 0.94)
                : NSColor(calibratedRed: 0.02, green: 0.59, blue: 0.41, alpha: 0.94)
            ).cgColor

        case .notice:
            leftDotLayer.isHidden = true
            leftGlyphView.isHidden = false
            leftGlyphView.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)
            leftGlyphView.contentTintColor = dark
                ? NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.14, alpha: 0.95)
                : NSColor(calibratedRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.95)
        }
    }

    private func updateBorderAppearance() {
        let dark = isDarkAppearance
        let theme = FloatingPanel.activeTheme
        let boosted = currentAudioLevel > 0 ? min(1.0, pow(min(1.0, currentAudioLevel * 3.4), 0.54)) : 0
        let color: NSColor
        var innerColor: NSColor? = nil
        switch theme {
        case .porcelainBlue:
            if dark {
                innerColor = NSColor(calibratedRed: 0.82, green: 0.91, blue: 0.98, alpha: 0.16)
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.55, green: 0.74, blue: 0.92, alpha: 0.32 + boosted * 0.16)
                case .finalizing, .refining:
                    color = NSColor(calibratedRed: 0.55, green: 0.74, blue: 0.92, alpha: 0.38)
                case .delivered:
                    color = NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.68, alpha: 0.42)
                case .notice:
                    color = NSColor(calibratedRed: 0.88, green: 0.48, blue: 0.08, alpha: 0.46)
                case .result:
                    color = NSColor(calibratedRed: 0.55, green: 0.74, blue: 0.92, alpha: 0.30)
                }
            } else {
                innerColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.65)
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.33, green: 0.50, blue: 0.65, alpha: 0.36 + boosted * 0.16)
                case .finalizing, .refining:
                    color = NSColor(calibratedRed: 0.17, green: 0.42, blue: 0.64, alpha: 0.42)
                case .delivered:
                    color = NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.44, alpha: 0.44)
                case .notice:
                    color = NSColor(calibratedRed: 0.74, green: 0.33, blue: 0.05, alpha: 0.48)
                case .result:
                    color = NSColor(calibratedRed: 0.33, green: 0.50, blue: 0.65, alpha: 0.34)
                }
            }
        case .inkWash:
            if dark {
                innerColor = NSColor(calibratedRed: 0.78, green: 0.78, blue: 0.76, alpha: 0.10)
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.76, green: 0.76, blue: 0.74, alpha: 0.22 + boosted * 0.14)
                case .finalizing, .refining:
                    color = NSColor(calibratedRed: 0.76, green: 0.76, blue: 0.74, alpha: 0.28)
                case .delivered:
                    color = NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.48, alpha: 0.34)
                case .notice:
                    color = NSColor(calibratedRed: 0.88, green: 0.48, blue: 0.08, alpha: 0.42)
                case .result:
                    color = NSColor(calibratedRed: 0.76, green: 0.76, blue: 0.74, alpha: 0.22)
                }
            } else {
                innerColor = NSColor(calibratedRed: 0.22, green: 0.22, blue: 0.21, alpha: 0.10)
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.20, green: 0.21, blue: 0.22, alpha: 0.24 + boosted * 0.14)
                case .finalizing, .refining:
                    color = NSColor(calibratedRed: 0.18, green: 0.19, blue: 0.21, alpha: 0.30)
                case .delivered:
                    color = NSColor(calibratedRed: 0.14, green: 0.40, blue: 0.34, alpha: 0.34)
                case .notice:
                    color = NSColor(calibratedRed: 0.74, green: 0.33, blue: 0.05, alpha: 0.42)
                case .result:
                    color = NSColor(calibratedRed: 0.20, green: 0.21, blue: 0.22, alpha: 0.24)
                }
            }
        case .acousticTech:
            if dark {
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.76, green: 0.90, blue: 1.0, alpha: 0.14 + boosted * 0.14)
                case .finalizing:
                    color = NSColor(calibratedRed: 0.74, green: 0.90, blue: 0.99, alpha: 0.24)
                case .refining:
                    color = NSColor(calibratedRed: 0.65, green: 0.71, blue: 0.99, alpha: 0.24)
                case .delivered:
                    color = NSColor(calibratedRed: 0.24, green: 0.84, blue: 0.62, alpha: 0.34)
                case .notice:
                    color = NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.14, alpha: 0.34)
                case .result:
                    color = NSColor.white.withAlphaComponent(0.16)
                }
            } else {
                switch currentMode {
                case .recording:
                    color = NSColor(calibratedRed: 0.06, green: 0.12, blue: 0.22, alpha: 0.10 + boosted * 0.12)
                case .finalizing:
                    color = NSColor(calibratedRed: 0.01, green: 0.52, blue: 0.78, alpha: 0.22)
                case .refining:
                    color = NSColor(calibratedRed: 0.31, green: 0.27, blue: 0.90, alpha: 0.22)
                case .delivered:
                    color = NSColor(calibratedRed: 0.02, green: 0.59, blue: 0.41, alpha: 0.30)
                case .notice:
                    color = NSColor(calibratedRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.38)
                case .result:
                    color = NSColor(calibratedRed: 0.06, green: 0.12, blue: 0.22, alpha: 0.12)
                }
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.strokeColor = color.cgColor
        if let innerColor {
            innerPorcelainRimLayer.isHidden = false
            innerPorcelainRimLayer.strokeColor = innerColor.cgColor
        } else {
            innerPorcelainRimLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func layoutContent() {
        let w = bounds.width
        let h = bounds.height
        let midY = h / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        vfxBackground.frame = bounds
        glassTintLayer.frame = bounds
        stageCanvas.frame = bounds

        let borderInset = bounds.insetBy(dx: 0.5, dy: 0.5)
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: borderInset,
            cornerWidth: FloatingPanel.cornerRadius - 0.5,
            cornerHeight: FloatingPanel.cornerRadius - 0.5,
            transform: nil
        )

        let innerDelta: CGFloat = (FloatingPanel.activeTheme == .inkWash) ? 2.6 : 1.8
        let innerInset = bounds.insetBy(dx: innerDelta, dy: innerDelta)
        innerPorcelainRimLayer.frame = bounds
        innerPorcelainRimLayer.path = CGPath(
            roundedRect: innerInset,
            cornerWidth: FloatingPanel.cornerRadius - innerDelta,
            cornerHeight: FloatingPanel.cornerRadius - innerDelta,
            transform: nil
        )

        let dotSize: CGFloat = (currentMode == .result || currentMode == .notice) ? 6.5 : 6.0
        leftDotLayer.cornerRadius = dotSize / 2
        leftDotLayer.frame = CGRect(x: 15 - dotSize / 2, y: midY - dotSize / 2, width: dotSize, height: dotSize)
        CATransaction.commit()

        let glyphSize: CGFloat
        let glyphX: CGFloat
        if currentMode == .notice {
            glyphSize = 12.0
            glyphX = 10.0
        } else if currentMode == .refining {
            glyphSize = 10.5
            glyphX = 10.5
        } else {
            glyphSize = 10.0
            glyphX = 10.5
        }
        leftGlyphView.frame = NSRect(x: glyphX, y: midY - glyphSize / 2, width: glyphSize, height: glyphSize)
        sealStampContainer.frame = NSRect(x: 10.5, y: midY - 8.5, width: 17, height: 17)
        let sealLabelH = sealStampLabel.frame.height
        if sealLabelH > 0 {
            sealStampLabel.frame = NSRect(x: 0, y: (17.0 - sealLabelH) / 2.0, width: 17.0, height: sealLabelH)
        }
        rightWhisperLabel.frame = NSRect(x: max(20, w - 45), y: midY - 6.5, width: 34, height: 13)

        let textLeading: CGFloat = FloatingPanel.activeTheme.usesTraditionalSeal ? 34 : 28

        switch currentMode {
        case .recording where hasRecordingPartialText:
            textLabel.frame = NSRect(x: textLeading, y: h - 20, width: max(60, w - textLeading - 16), height: 15)

        case .delivered:
            let textW = ceil((textLabel.stringValue as NSString).size(withAttributes: [
                .font: textLabel.font ?? NSFont.systemFont(ofSize: 12, weight: .medium)
            ]).width) + 2
            let checkW: CGFloat = 15
            let gap: CGFloat = 6
            let clusterW = checkW + gap + textW
            let clusterStartX = (w - clusterW) / 2
            stageCanvas.setDeliveredCheckCenter(CGPoint(x: clusterStartX + checkW / 2, y: midY))
            textLabel.frame = NSRect(x: clusterStartX + checkW + gap, y: midY - 8, width: textW, height: 16)

        case .result:
            refineButton.frame = NSRect(x: w - 10 - Self.refineButtonW, y: midY - 12, width: Self.refineButtonW, height: 24)
            textLabel.frame = NSRect(x: textLeading, y: midY - 8.5, width: max(60, w - textLeading - Self.refineButtonW - 18), height: 17)

        case .notice:
            textLabel.frame = NSRect(x: textLeading, y: midY - 8, width: max(60, w - textLeading - 14), height: 16)

        default:
            break
        }
    }

    @objc private func refineButtonTapped() {
        onRefineClicked?()
    }
}

// MARK: - AcousticParticleStageView

/// Direction 2: 110-particle conservation-of-matter Acoustic Stream (`212x46pt`).
/// Act 1 (Recording): Unpinned glowing river of 3-band particles that stretch into comet trails when speaking.
/// Act 2 (Finalizing): Horizontal photon stream swept by a white-cyan optical scanning wavefront.
/// Act 3 (Refining): Particles physically flock into 5 glowing word clusters brushed by a warm champagne cursor.
/// Act 4 (Delivered): Particles drift upward into emerald stardust while a crisp emerald ✓ draws.
private final class AcousticParticleStageView: NSView {

    private struct RGBColor {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        func cgColor(alphaScale: CGFloat = 1.0) -> CGColor {
            NSColor(calibratedRed: r, green: g, blue: b, alpha: a * alphaScale).cgColor
        }

        static func lerp(_ c0: RGBColor, _ c1: RGBColor, _ t: CGFloat) -> RGBColor {
            let k = min(1.0, max(0.0, t))
            return RGBColor(
                r: c0.r + (c1.r - c0.r) * k,
                g: c0.g + (c1.g - c0.g) * k,
                b: c0.b + (c1.b - c0.b) * k,
                a: c0.a + (c1.a - c0.a) * k
            )
        }

        static let pureWhite = RGBColor(r: 1.0, g: 1.0, b: 1.0, a: 1.0)
    }

    private enum ParticleLayer {
        case low
        case mid
        case high
    }

    private struct StreamParticle {
        var uX: CGFloat
        let speed: CGFloat
        let radius: CGFloat
        let scatterY: CGFloat
        let phase: CGFloat
        let layer: ParticleLayer
        let colorMix: CGFloat
        let clusterIndex: Int
        let localClusterT: CGFloat
        var lastX: CGFloat
        var lastY: CGFloat
    }

    // Golden-Middle High-Tech Palette (Glacier-Cyan / Ice-Sky / Deep Cobalt-Indigo)
    private static let glacierCyan = RGBColor(r: 0.22, g: 0.74, b: 0.97, a: 1.0)    // #38BDF8
    private static let iceSky = RGBColor(r: 0.49, g: 0.83, b: 0.99, a: 1.0)         // #7DD3FC
    private static let iceBlue = RGBColor(r: 0.73, g: 0.90, b: 0.99, a: 1.0)        // #BAE6FD
    private static let cobaltIndigo = RGBColor(r: 0.39, g: 0.40, b: 0.95, a: 1.0)   // #6366F1
    private static let indigoLight = RGBColor(r: 0.51, g: 0.55, b: 0.97, a: 1.0)    // #818CF8
    private static let periwinkle = RGBColor(r: 0.65, g: 0.71, b: 0.99, a: 1.0)     // #A5B4FC
    private static let lavenderIce = RGBColor(r: 0.88, g: 0.91, b: 1.00, a: 1.0)    // #E0E7FF
    private static let silverIce = RGBColor(r: 0.76, g: 0.90, b: 1.00, a: 1.0)      // #C2E5FF
    private static let iceCursor = RGBColor(r: 0.88, g: 0.95, b: 1.00, a: 1.0)      // #E0F2FE
    private static let mintWhite = RGBColor(r: 0.43, g: 0.91, b: 0.72, a: 1.0)      // #6EE7B7
    private static let softMint = RGBColor(r: 0.65, g: 0.95, b: 0.82, a: 1.0)       // #A7F3D0
    private static let crispEmerald = RGBColor(r: 0.24, g: 0.84, b: 0.62, a: 1.0)

    // Light-Mode Adaptive Optical Palette (Cool Sapphire / Deep Azure / Royal Indigo)
    private static let lightSapphire = RGBColor(r: 0.01, g: 0.52, b: 0.78, a: 1.0)  // #0284C7
    private static let lightCerulean = RGBColor(r: 0.05, g: 0.65, b: 0.91, a: 1.0)  // #0EA5E9
    private static let lightRoyal = RGBColor(r: 0.15, g: 0.39, b: 0.92, a: 1.0)     // #2563EB
    private static let lightDeepAzure = RGBColor(r: 0.00, g: 0.38, b: 0.78, a: 1.0) // #0061C7
    private static let lightIndigo = RGBColor(r: 0.31, g: 0.27, b: 0.90, a: 1.0)    // #4F46E5
    private static let lightCursorInk = RGBColor(r: 0.22, g: 0.19, b: 0.64, a: 1.0) // #3730A3
    private static let lightEmerald = RGBColor(r: 0.02, g: 0.59, b: 0.41, a: 1.0)   // #059669
    private static let lightJade = RGBColor(r: 0.06, g: 0.73, b: 0.51, a: 1.0)      // #10B981

    // Option A: Porcelain Cobalt & Ink Wash Palette (青花瓷韵)
    private static let porcelainDeepCobalt = RGBColor(r: 0.09, g: 0.15, b: 0.33, a: 1.0) // #172554 浓苏麻离青
    private static let porcelainCobalt = RGBColor(r: 0.12, g: 0.23, b: 0.54, a: 1.0)     // #1E3A8A 苏麻离青
    private static let porcelainRoyal = RGBColor(r: 0.11, g: 0.31, b: 0.85, a: 1.0)      // #1D4ED8 霁蓝
    private static let porcelainAzure = RGBColor(r: 0.23, g: 0.51, b: 0.96, a: 1.0)      // #3B82F6 淡青花
    private static let porcelainMistBlue = RGBColor(r: 0.58, g: 0.77, b: 0.99, a: 1.0)   // #93C5FD 釉下天青
    private static let porcelainMoonWhite = RGBColor(r: 0.93, g: 0.96, b: 1.00, a: 1.0)  // #EFF6FF 月白瓷光
    private static let inkCharcoal = RGBColor(r: 0.20, g: 0.25, b: 0.33, a: 1.0)         // #334155 松烟墨
    private static let inkMist = RGBColor(r: 0.39, g: 0.45, b: 0.55, a: 1.0)             // #64748B 淡墨青黛
    private static let cinnabarSeal = RGBColor(r: 0.78, g: 0.24, b: 0.19, a: 1.0)        // #C83E31 朱砂印
    private static let cinnabarLight = RGBColor(r: 0.96, g: 0.44, b: 0.38, a: 1.0)       // #F57061 暖朱砂
    private static let celadonJade = RGBColor(r: 0.06, g: 0.46, b: 0.43, a: 1.0)         // #0F766E 秘色青瓷
    private static let celadonMint = RGBColor(r: 0.20, g: 0.83, b: 0.60, a: 1.0)         // #34D399 玉青

    // Song Dynasty Ru-Ware Celadon Palette (宋代天青瓷 · 天青等烟雨)
    private static let tianqingDeep = RGBColor(r: 0.08, g: 0.29, b: 0.37, a: 1.0)        // #144A5E 沉靛青
    private static let tianqingMid = RGBColor(r: 0.14, g: 0.42, b: 0.49, a: 1.0)         // #236B7E 烟雨青
    private static let tianqingSoft = RGBColor(r: 0.29, g: 0.58, b: 0.61, a: 1.0)        // #4A939B 远山青碧
    private static let tianqingMist = RGBColor(r: 0.48, g: 0.72, b: 0.72, a: 1.0)        // #7BB8B7 雨过天青
    private static let tianqingMoon = RGBColor(r: 0.95, g: 0.98, b: 0.97, a: 1.0)        // #F2FAF8 月白瓷光
    private static let tianqingInk = RGBColor(r: 0.17, g: 0.27, b: 0.31, a: 1.0)         // #2B464E 淡青墨
    private static let songCeladonJade = RGBColor(r: 0.08, g: 0.42, b: 0.37, a: 1.0)     // #146C5E 秘色翠青

    // Blue-Leaning Porcelain Blue Palette (天青青花 · 蓝>绿纯正天青)
    private static let qinghuaDeep = RGBColor(r: 0.08, g: 0.24, b: 0.42, a: 1.0)         // #153E6C 浓釉青花
    private static let qinghuaMain = RGBColor(r: 0.17, g: 0.42, b: 0.64, a: 1.0)         // #2B6CA3 景德镇青花蓝
    private static let qinghuaSoft = RGBColor(r: 0.43, g: 0.61, b: 0.76, a: 1.0)         // #6E9BC2 烟雨灰蓝
    private static let qinghuaMist = RGBColor(r: 0.68, g: 0.81, b: 0.91, a: 1.0)         // #AECFE8 雨过天青蓝
    private static let qinghuaMoon = RGBColor(r: 0.95, g: 0.97, b: 0.995, a: 1.0)        // #F2F8FE 月白釉光

    // Chinese Ink Wash Palette (淡墨水墨 · 五色墨与宣纸)
    private static let inkJiao = RGBColor(r: 0.08, g: 0.085, b: 0.095, a: 1.0)           // #141618 焦墨
    private static let inkNong = RGBColor(r: 0.18, g: 0.19, b: 0.21, a: 1.0)             // #2E3136 浓墨
    private static let inkDan = RGBColor(r: 0.42, g: 0.44, b: 0.47, a: 1.0)              // #6B7078 淡墨
    private static let inkQing = RGBColor(r: 0.66, g: 0.68, b: 0.71, a: 1.0)             // #A8ADB5 清墨
    private static let inkPaperMoon = RGBColor(r: 0.92, g: 0.91, b: 0.89, a: 1.0)        // #EBE8E3 宣纸月白
    private static let pineJade = RGBColor(r: 0.14, g: 0.40, b: 0.34, a: 1.0)            // #246657 松竹青

    private let particleCount = 75
    private let wordClusterCount = 5
    private let wordRatios: [CGFloat] = [0.15, 0.23, 0.13, 0.22, 0.15] // sum = 0.88, gaps = 0.12
    private var particles: [StreamParticle] = []

    private var timer: Timer?
    private var lastTickTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var totalTime: CGFloat = 0
    private var waveScroll: CGFloat = 0

    // Continuous morph parameters
    private var targetMode: FloatingPanelMode = .recording
    private var t01: CGFloat = 0 // 0: Recording river -> 1: Finalizing photon stream
    private var t12: CGFloat = 0 // 0: Finalizing -> 1: Refining 5 word-clusters
    private var t23: CGFloat = 0 // 0: Pre-delivery -> 1: Delivered emerald stardust + check
    private var deliveredFromRefining = false

    // 3-band speech-calibrated envelope
    private var rawSpectrum = AudioEngine.VoiceSpectrum.silent
    private var displayLevel: CGFloat = 0
    private var displayLow: CGFloat = 0
    private var displayMid: CGFloat = 0
    private var displayHigh: CGFloat = 0

    private var hasLivePartialText = false
    private var handsFreeLocked = false

    private var lockBurstElapsed: CGFloat = -1
    private let lockBurstDuration: CGFloat = 0.42

    private var deliveredElapsed: CGFloat = 0
    private var deliveredCheckCenter: CGPoint = .zero

    private var scanPhase: CGFloat = 0
    private var refineCursorPhase: CGFloat = 0

    private var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        particles = Self.makeParticles(count: particleCount, clusters: wordClusterCount)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        timer?.invalidate()
    }

    private static func makeParticles(count: Int, clusters: Int) -> [StreamParticle] {
        // Golden-ratio quasirandom sequence for silky, artifact-free particle distribution
        var list: [StreamParticle] = []
        list.reserveCapacity(count)
        let perCluster = count / clusters
        for i in 0..<count {
            let fi = CGFloat(i)
            let q1 = (fi * 0.61803398875).truncatingRemainder(dividingBy: 1.0)
            let q2 = (fi * 0.38196601125 + 0.17).truncatingRemainder(dividingBy: 1.0)
            let q3 = (fi * 0.75487766625 + 0.31).truncatingRemainder(dividingBy: 1.0)

            let layer: ParticleLayer
            let radius: CGFloat
            let speed: CGFloat
            if i < 20 {
                layer = .low
                radius = 1.40 + q2 * 0.55 // 1.40 - 1.95pt
                speed = 42.0 + q3 * 12.0 // 42 - 54 pt/s
            } else if i < 50 {
                layer = .mid
                radius = 1.05 + q2 * 0.45 // 1.05 - 1.50pt
                speed = 52.0 + q3 * 18.0 // 52 - 70 pt/s
            } else {
                layer = .high
                radius = 0.80 + q2 * 0.35 // 0.80 - 1.15pt
                speed = 22.0 + q3 * 12.0 // 22 - 34 pt/s parallax depth
            }

            let clusterIndex = min(clusters - 1, i / perCluster)
            let localIdx = i - clusterIndex * perCluster
            let localT = CGFloat(localIdx) / CGFloat(max(1, perCluster - 1))

            list.append(StreamParticle(
                uX: q1,
                speed: speed,
                radius: radius,
                scatterY: (q3 * 2.0 - 1.0) * 6.2,
                phase: q2 * .pi * 2.0,
                layer: layer,
                colorMix: q2,
                clusterIndex: clusterIndex,
                localClusterT: localT,
                lastX: 0,
                lastY: 23
            ))
        }
        return list
    }

    private func perceptualBoost(_ raw: Float, gain: CGFloat, exponent: CGFloat) -> CGFloat {
        let scaled = min(1.0, max(0.0, CGFloat(raw) * gain))
        return scaled > 0 ? pow(scaled, exponent) : 0
    }

    func updateSpectrum(_ spectrum: AudioEngine.VoiceSpectrum) {
        rawSpectrum = spectrum
        if shouldReduceMotion {
            displayLevel = perceptualBoost(spectrum.level, gain: 3.4, exponent: 0.54)
            displayLow = perceptualBoost(spectrum.low, gain: 3.5, exponent: 0.54)
            displayMid = perceptualBoost(spectrum.mid, gain: 3.6, exponent: 0.54)
            displayHigh = perceptualBoost(spectrum.high, gain: 4.0, exponent: 0.52)
            needsDisplay = true
        }
    }

    func setHasLivePartialText(_ hasPartial: Bool) {
        hasLivePartialText = hasPartial
        needsDisplay = true
    }

    func setHandsFreeLocked(_ locked: Bool) {
        handsFreeLocked = locked
        needsDisplay = true
    }

    func setDeliveredCheckCenter(_ point: CGPoint) {
        deliveredCheckCenter = point
        needsDisplay = true
    }

    func triggerLockBurst() {
        lockBurstElapsed = 0
        needsDisplay = true
    }

    func setMode(_ mode: FloatingPanelMode, handsFreeLocked: Bool, hasPartialText: Bool) {
        let previousMode = targetMode
        targetMode = mode
        self.handsFreeLocked = handsFreeLocked
        self.hasLivePartialText = hasPartialText

        switch mode {
        case .recording:
            t01 = 0
            t12 = 0
            t23 = 0
            deliveredFromRefining = false
        case .finalizing:
            if previousMode == .notice || previousMode == .result || previousMode == .delivered {
                t01 = 1
            }
            t12 = 0
            t23 = 0
            deliveredFromRefining = false
            if previousMode != .finalizing {
                scanPhase = 0
            }
        case .refining:
            t01 = 1
            t23 = 0
            if previousMode != .refining {
                refineCursorPhase = 0
                if previousMode != .finalizing {
                    t12 = 1
                }
            }
        case .delivered:
            t01 = 1
            if previousMode == .refining || t12 > 0.35 {
                deliveredFromRefining = true
                t12 = 1
            } else {
                deliveredFromRefining = false
                t12 = 0
            }
            if previousMode != .delivered {
                t23 = 0
                deliveredElapsed = 0
            }
        case .result, .notice:
            break
        }

        if shouldReduceMotion || mode == .result || mode == .notice {
            snapMorphToTarget()
        }
        needsDisplay = true
    }

    func startAnimating() {
        if shouldReduceMotion {
            snapMorphToTarget()
            needsDisplay = true
            return
        }
        guard timer == nil else { return }
        lastTickTime = ProcessInfo.processInfo.systemUptime
        let newTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.stepFrame()
        }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    func stopAnimatingForStaticOverlay() {
        stopAnimating()
        snapMorphToTarget()
        needsDisplay = true
    }

    func reset() {
        stopAnimating()
        rawSpectrum = .silent
        displayLevel = 0
        displayLow = 0
        displayMid = 0
        displayHigh = 0
        totalTime = 0
        waveScroll = 0
        lockBurstElapsed = -1
        deliveredElapsed = 0
        scanPhase = 0
        refineCursorPhase = 0
        targetMode = .recording
        t01 = 0
        t12 = 0
        t23 = 0
        deliveredFromRefining = false
        hasLivePartialText = false
        handsFreeLocked = false
        particles = Self.makeParticles(count: particleCount, clusters: wordClusterCount)
        needsDisplay = true
    }

    private func snapMorphToTarget() {
        switch targetMode {
        case .recording:
            t01 = 0
            t12 = 0
            t23 = 0
        case .finalizing:
            t01 = 1
            t12 = 0
            t23 = 0
        case .refining:
            t01 = 1
            t12 = 1
            t23 = 0
        case .delivered:
            t01 = 1
            t23 = 1
            deliveredElapsed = 0.45
        case .result, .notice:
            t01 = 0
            t12 = 0
            t23 = 0
        }
    }

    private func stepFrame() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = CGFloat(min(1.0 / 24.0, max(1.0 / 120.0, now - lastTickTime)))
        lastTickTime = now
        totalTime += dt

        displayLevel = follow(current: displayLevel, target: perceptualBoost(rawSpectrum.level, gain: 3.4, exponent: 0.54), dt: dt)
        displayLow = follow(current: displayLow, target: perceptualBoost(rawSpectrum.low, gain: 3.5, exponent: 0.54), dt: dt)
        displayMid = follow(current: displayMid, target: perceptualBoost(rawSpectrum.mid, gain: 3.6, exponent: 0.54), dt: dt)
        displayHigh = follow(current: displayHigh, target: perceptualBoost(rawSpectrum.high, gain: 4.0, exponent: 0.52), dt: dt)

        let lockGust: CGFloat
        if lockBurstElapsed >= 0 {
            lockBurstElapsed += dt
            if lockBurstElapsed > lockBurstDuration {
                lockBurstElapsed = -1
                lockGust = 0
            } else {
                lockGust = sin(.pi * (lockBurstElapsed / lockBurstDuration)) * 0.55
            }
        } else {
            lockGust = 0
        }

        waveScroll += dt * (2.3 + displayLevel * 6.8 + lockGust * 3.5)

        switch targetMode {
        case .recording:
            t01 = 0
            t12 = 0
            t23 = 0
        case .finalizing:
            t01 = min(1.0, t01 + dt / 0.22)
            t12 = 0
            t23 = 0
        case .refining:
            t01 = 1.0
            t12 = min(1.0, t12 + dt / 0.42)
            t23 = 0
        case .delivered:
            t01 = 1.0
            t23 = min(1.0, t23 + dt / 0.24)
            deliveredElapsed = min(1.2, deliveredElapsed + dt)
        case .result, .notice:
            break
        }

        if targetMode == .finalizing || (targetMode == .refining && t12 < 0.99) || (targetMode == .delivered && !deliveredFromRefining && t23 < 0.75) {
            scanPhase = (scanPhase + dt / 0.92).truncatingRemainder(dividingBy: 1.0)
        }
        if targetMode == .refining || (targetMode == .delivered && deliveredFromRefining && t23 < 0.75) {
            refineCursorPhase = (refineCursorPhase + dt / 1.18).truncatingRemainder(dividingBy: 1.0)
        }

        // Advance horizontal stream flow (slows smoothly as particles lock into word clusters)
        let streamSpan = max(120, bounds.width + 20)
        let driftFactor = (1.0 - smoothstep(t12)) * (1.0 - smoothstep(t23))
        if driftFactor > 0.01 {
            let speedMult = (0.38 + displayLevel * 0.92 + lockGust * 0.50 + smoothstep(t01) * 0.60) * driftFactor
            for i in 0..<particles.count {
                particles[i].uX = (particles[i].uX + (particles[i].speed * speedMult * dt) / streamSpan)
                    .truncatingRemainder(dividingBy: 1.0)
            }
        }

        needsDisplay = true
    }

    private func follow(current: CGFloat, target: CGFloat, dt: CGFloat) -> CGFloat {
        let rate: CGFloat = target > current ? 28.0 : 10.5
        return current + (target - current) * min(1.0, dt * rate)
    }

    private func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(1.0, max(0.0, x))
        return t * t * (3.0 - 2.0 * t)
    }

    // MARK: - CoreGraphics Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 12 else { return }
        let theme = FloatingPanel.activeTheme

        switch theme {
        case .porcelainBlue:
            drawPorcelainBlueBackdrop(in: ctx)
        case .inkWash:
            drawInkWashBackdrop(in: ctx)
        case .acousticTech:
            break
        }

        guard targetMode != .result && targetMode != .notice else { return }

        if theme == .acousticTech {
            drawTopGlassHighlight(in: ctx)
        }

        ctx.saveGState()
        ctx.setBlendMode(.normal)

        let e01 = smoothstep(t01)
        let e12 = smoothstep(t12)
        let e23 = smoothstep(t23)

        switch theme {
        case .porcelainBlue:
            drawPorcelainBlueStage(in: ctx, e01: e01, e12: e12, e23: e23)
        case .inkWash:
            drawInkWashStage(in: ctx, e01: e01, e12: e12, e23: e23)
        case .acousticTech:
            drawRecordingWaveGuide(in: ctx, e01: e01, e12: e12)
            drawParticleStream(in: ctx, e01: e01, e12: e12, e23: e23)
        }

        if targetMode == .delivered && t23 > 0.22 {
            let emeraldPresence = smoothstep((t23 - 0.22) / 0.78)
            drawDeliveredCheckmark(in: ctx, presence: emeraldPresence, checkCenter: resolvedDeliveredCheckCenter())
        }

        if lockBurstElapsed >= 0 {
            drawLockBurst(in: ctx)
        }

        ctx.restoreGState()
    }

    private func drawPorcelainBlueBackdrop(in ctx: CGContext) {
        let w = bounds.width
        let h = bounds.height
        let dark = isDarkAppearance

        ctx.saveGState()
        let capsulePath = CGPath(
            roundedRect: bounds,
            cornerWidth: FloatingPanel.cornerRadius,
            cornerHeight: FloatingPanel.cornerRadius,
            transform: nil
        )
        ctx.addPath(capsulePath)
        ctx.clip()

        // 1. Curved Blue-Leaning Sky-Celadon Porcelain Glaze (strictly Blue > Green, ZERO green cast)
        let glazeColors: [CGColor]
        let glazeLocations: [CGFloat]
        if dark {
            glazeColors = [
                RGBColor(r: 0.09, g: 0.14, b: 0.21, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.06, g: 0.11, b: 0.17, a: 1.0).cgColor(alphaScale: 0.88),
                RGBColor(r: 0.04, g: 0.08, b: 0.13, a: 1.0).cgColor(alphaScale: 0.90)
            ]
            glazeLocations = [0.0, 0.48, 1.0]
        } else {
            glazeColors = [
                RGBColor(r: 0.93, g: 0.955, b: 0.985, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.85, g: 0.91, b: 0.955, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.77, g: 0.855, b: 0.92, a: 1.0).cgColor(alphaScale: 0.88),
                RGBColor(r: 0.83, g: 0.895, b: 0.945, a: 1.0).cgColor(alphaScale: 0.90)
            ]
            glazeLocations = [0.0, 0.36, 0.78, 1.0]
        }
        if let glazeGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: glazeColors as CFArray,
            locations: glazeLocations
        ) {
            ctx.drawLinearGradient(glazeGradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        }

        // 2. Glossy Ceramic Specular Sheen Band (陶瓷曲面釉光)
        let sheenRect = CGRect(x: 6.0, y: h * 0.56, width: max(12.0, w - 12.0), height: max(6.0, h - 2.0 - h * 0.56))
        let sheenRadius = min(sheenRect.height * 0.5, FloatingPanel.cornerRadius - 3.0)
        let sheenPath = CGPath(roundedRect: sheenRect, cornerWidth: sheenRadius, cornerHeight: sheenRadius, transform: nil)
        if let sheenGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                RGBColor.pureWhite.cgColor(alphaScale: dark ? 0.13 : 0.54),
                RGBColor.pureWhite.cgColor(alphaScale: 0.0)
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.saveGState()
            ctx.addPath(sheenPath)
            ctx.clip()
            ctx.drawLinearGradient(
                sheenGrad,
                start: CGPoint(x: 0, y: sheenRect.maxY),
                end: CGPoint(x: 0, y: sheenRect.minY),
                options: []
            )
            ctx.restoreGState()
        }

        // 3. Delicate Curved Ice-Crackle Hairlines (蝉翼开片 — Bezier curves along shoulders)
        let cracklePath = CGMutablePath()
        cracklePath.move(to: CGPoint(x: 9.0, y: h * 0.78))
        cracklePath.addCurve(
            to: CGPoint(x: 34.0, y: h * 0.68),
            control1: CGPoint(x: 16.0, y: h * 0.62),
            control2: CGPoint(x: 25.0, y: h * 0.60)
        )
        cracklePath.move(to: CGPoint(x: 19.0, y: h * 0.62))
        cracklePath.addQuadCurve(
            to: CGPoint(x: 26.0, y: h * 0.24),
            control: CGPoint(x: 24.0, y: h * 0.44)
        )

        let rightAnchor = max(56.0, w - 42.0)
        cracklePath.move(to: CGPoint(x: rightAnchor, y: h * 0.28))
        cracklePath.addCurve(
            to: CGPoint(x: w - 9.0, y: h * 0.36),
            control1: CGPoint(x: w - 31.0, y: h * 0.46),
            control2: CGPoint(x: w - 20.0, y: h * 0.49)
        )
        cracklePath.move(to: CGPoint(x: w - 26.0, y: h * 0.45))
        cracklePath.addQuadCurve(
            to: CGPoint(x: w - 18.0, y: h * 0.80),
            control: CGPoint(x: w - 23.0, y: h * 0.64)
        )

        ctx.saveGState()
        ctx.translateBy(x: 0, y: 0.5)
        ctx.addPath(cracklePath)
        ctx.setLineWidth(0.5)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(RGBColor.pureWhite.cgColor(alphaScale: dark ? 0.07 : 0.36))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(cracklePath)
        ctx.setLineWidth(0.5)
        ctx.setLineCap(.round)
        let crackInk = dark
            ? Self.qinghuaMist.cgColor(alphaScale: 0.14)
            : RGBColor(r: 0.42, g: 0.56, b: 0.69, a: 1.0).cgColor(alphaScale: 0.16)
        ctx.setStrokeColor(crackInk)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.restoreGState()
    }

    private func drawInkWashBackdrop(in ctx: CGContext) {
        let w = bounds.width
        let h = bounds.height
        let dark = isDarkAppearance

        ctx.saveGState()
        let capsulePath = CGPath(
            roundedRect: bounds,
            cornerWidth: FloatingPanel.cornerRadius,
            cornerHeight: FloatingPanel.cornerRadius,
            transform: nil
        )
        ctx.addPath(capsulePath)
        ctx.clip()

        let paperColors: [CGColor]
        let paperLocations: [CGFloat]
        if dark {
            paperColors = [
                RGBColor(r: 0.10, g: 0.105, b: 0.115, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.07, g: 0.075, b: 0.085, a: 1.0).cgColor(alphaScale: 0.88),
                RGBColor(r: 0.05, g: 0.055, b: 0.065, a: 1.0).cgColor(alphaScale: 0.90)
            ]
            paperLocations = [0.0, 0.5, 1.0]
        } else {
            paperColors = [
                RGBColor(r: 0.97, g: 0.96, b: 0.94, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.95, g: 0.94, b: 0.91, a: 1.0).cgColor(alphaScale: 0.86),
                RGBColor(r: 0.92, g: 0.905, b: 0.875, a: 1.0).cgColor(alphaScale: 0.88)
            ]
            paperLocations = [0.0, 0.5, 1.0]
        }
        if let paperGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: paperColors as CFArray,
            locations: paperLocations
        ) {
            ctx.drawLinearGradient(paperGrad, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        }

        // Soft paper fiber highlight at top edge
        let sheenRect = CGRect(x: 8.0, y: h * 0.60, width: max(12.0, w - 16.0), height: max(5.0, h - 2.0 - h * 0.60))
        let sheenRadius = min(sheenRect.height * 0.5, FloatingPanel.cornerRadius - 3.0)
        let sheenPath = CGPath(roundedRect: sheenRect, cornerWidth: sheenRadius, cornerHeight: sheenRadius, transform: nil)
        if let sheenGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                RGBColor.pureWhite.cgColor(alphaScale: dark ? 0.08 : 0.36),
                RGBColor.pureWhite.cgColor(alphaScale: 0.0)
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.saveGState()
            ctx.addPath(sheenPath)
            ctx.clip()
            ctx.drawLinearGradient(
                sheenGrad,
                start: CGPoint(x: 0, y: sheenRect.maxY),
                end: CGPoint(x: 0, y: sheenRect.minY),
                options: []
            )
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private func drawPorcelainBlueStage(in ctx: CGContext, e01: CGFloat, e12: CGFloat, e23: CGFloat) {
        let w = bounds.width
        let midY = bounds.midY
        let centerY: CGFloat = (hasLivePartialText && targetMode == .recording) ? 13.5 : midY
        let startX: CGFloat = 33.0
        let endX: CGFloat = max(startX + 40.0, w - 14.0)
        let stageW = endX - startX
        let dark = isDarkAppearance

        let lockSurge: CGFloat = lockBurstElapsed >= 0
            ? sin(.pi * min(1.0, lockBurstElapsed / lockBurstDuration)) * 0.45
            : 0
        let lowEnergy = min(1.0, (displayLow * 0.7 + displayMid * 0.3) + lockSurge)
        let midEnergy = min(1.0, displayMid + lockSurge * 0.85)
        let collapse = 1.0 - max(e01, e12)
        let fadeDelivered = 1.0 - smoothstep(e23)
        guard fadeDelivered > 0.01 else { return }

        let waveFade = (1.0 - smoothstep(min(1.0, e12 * 1.35))) * fadeDelivered
        let step: CGFloat = 2.5

        func envelope(_ x: CGFloat) -> CGFloat {
            smoothstep((x - startX) / 22.0) * smoothstep((endX - x) / 22.0)
        }

        func skyWaveY(_ x: CGFloat) -> CGFloat {
            sin(x * 0.026 - waveScroll * 0.50 + 1.5) * 0.65
                + sin(x * 0.048 - waveScroll * 0.68) * 0.35
        }

        func cobaltWaveY(_ x: CGFloat) -> CGFloat {
            sin(x * 0.034 - waveScroll * 0.86) * 0.68
                + sin(x * 0.064 - waveScroll * 1.18 + 0.8) * 0.32
        }

        let scanX = startX - 10.0 + scanPhase * (stageW + 20.0)
        let lockSweepX = startX - 8.0 + smoothstep(t12) * (stageW + 16.0)

        if waveFade > 0.02 {
            // 1. Airy translucent sky-blue distant wave
            let mAmp = (2.2 + midEnergy * 9.5) * collapse
            let mBottomOffset = (2.2 + midEnergy * 3.8) * collapse
            var mTopPts: [CGPoint] = []
            var mBotPts: [CGPoint] = []
            mTopPts.reserveCapacity(Int(stageW / step) + 2)
            mBotPts.reserveCapacity(Int(stageW / step) + 2)

            var mx = startX
            while mx <= endX {
                let env = envelope(mx)
                mTopPts.append(CGPoint(x: mx, y: centerY + skyWaveY(mx) * mAmp * env))
                mBotPts.append(CGPoint(x: mx, y: centerY - mBottomOffset * env))
                if mx == endX { break }
                mx = min(endX, mx + step)
            }

            if mTopPts.count > 1 {
                let mPath = CGMutablePath()
                mPath.move(to: mTopPts[0])
                for p in mTopPts.dropFirst() { mPath.addLine(to: p) }
                for p in mBotPts.reversed() { mPath.addLine(to: p) }
                mPath.closeSubpath()

                let washTopAlpha = (0.13 + midEnergy * 0.10) * waveFade
                let washColor = dark ? Self.qinghuaMist : Self.qinghuaSoft
                if let washGrad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        washColor.cgColor(alphaScale: washTopAlpha),
                        washColor.cgColor(alphaScale: 0.0)
                    ] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    ctx.saveGState()
                    ctx.addPath(mPath)
                    ctx.clip()
                    ctx.drawLinearGradient(
                        washGrad,
                        start: CGPoint(x: startX, y: centerY + mAmp + 2.0),
                        end: CGPoint(x: startX, y: centerY - mBottomOffset - 2.0),
                        options: []
                    )
                    ctx.restoreGState()
                }
            }

            // 2. Irregular organic diagonal misty rain threads (江南微雨)
            let rainColor = dark ? Self.qinghuaMoon : Self.qinghuaMain
            let rainCount = 9
            let usableSpan = max(20.0, stageW - 14.0)
            let rainH = bounds.height - 10.0
            ctx.saveGState()
            ctx.setLineWidth(0.50)
            ctx.setLineCap(.round)
            for rIdx in 0..<rainCount {
                let q1 = (CGFloat(rIdx) * 0.61803398875 + 0.13).truncatingRemainder(dividingBy: 1.0)
                let rx = startX + 7.0 + q1 * usableSpan
                let edgeEnv = envelope(rx)
                guard edgeEnv > 0.08 else { continue }

                let q2 = (CGFloat(rIdx) * 0.38196601125 + 0.27).truncatingRemainder(dividingBy: 1.0)
                let fallSpeed = 0.22 + q2 * 0.22 // 0.22 .. 0.44
                let rainLen = 4.5 + q1 * 4.5    // 4.5 .. 9.0pt
                let uY = (q2 + totalTime * fallSpeed).truncatingRemainder(dividingBy: 1.0)
                let ryTop = bounds.height - 5.0 - uY * rainH
                let ryMid = ryTop - rainLen * 0.5
                let fadeY = smoothstep(ryMid / 10.0) * smoothstep((bounds.height - ryMid) / 10.0)
                let rainAlpha = (0.10 + lowEnergy * 0.16) * edgeEnv * fadeY * waveFade
                guard rainAlpha > 0.01 else { continue }

                ctx.setStrokeColor(rainColor.cgColor(alphaScale: rainAlpha))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: rx, y: ryTop))
                ctx.addLine(to: CGPoint(x: rx - rainLen * 0.32, y: ryTop - rainLen))
                ctx.strokePath()
            }
            ctx.restoreGState()

            // 3. Companion delicate cobalt hairline (0.55pt)
            let compPath = CGMutablePath()
            var kx = startX
            var compStarted = false
            while kx <= endX {
                let env = envelope(kx)
                let cY = sin(kx * 0.052 - waveScroll * 1.16 + 1.1) * 0.64
                    + sin(kx * 0.088 - waveScroll * 1.48) * 0.36
                let cAmp = (1.5 + midEnergy * 9.0) * collapse * env
                let pt = CGPoint(x: kx, y: centerY + cY * cAmp)
                if !compStarted {
                    compPath.move(to: pt)
                    compStarted = true
                } else {
                    compPath.addLine(to: pt)
                }
                if kx == endX { break }
                kx = min(endX, kx + step)
            }

            let compAlpha = (0.18 + midEnergy * 0.18) * waveFade
            let compColor = dark ? Self.qinghuaMist : Self.qinghuaSoft
            if let compGrad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    compColor.cgColor(alphaScale: 0.0),
                    compColor.cgColor(alphaScale: compAlpha),
                    compColor.cgColor(alphaScale: compAlpha),
                    compColor.cgColor(alphaScale: 0.0)
                ] as CFArray,
                locations: [0.0, 0.15, 0.85, 1.0]
            ) {
                ctx.saveGState()
                ctx.addPath(compPath)
                ctx.setLineWidth(0.55)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(compGrad, start: CGPoint(x: startX, y: centerY), end: CGPoint(x: endX, y: centerY), options: [])
                ctx.restoreGState()
            }

            // 4. Primary fine underglaze porcelain cloud-water outline (0.85pt -> 1.75pt)
            let lowAmp = (2.4 + (13.6 - 2.4) * pow(lowEnergy, 0.78)) * collapse
            var ridgeSamples: [(pt: CGPoint, waveY: CGFloat, env: CGFloat)] = []
            ridgeSamples.reserveCapacity(Int(stageW / step) + 2)
            var cx = startX
            while cx <= endX {
                let env = envelope(cx)
                let wy = cobaltWaveY(cx)
                ridgeSamples.append((pt: CGPoint(x: cx, y: centerY + wy * lowAmp * env), waveY: wy, env: env))
                if cx == endX { break }
                cx = min(endX, cx + step)
            }

            if ridgeSamples.count > 1 {
                ctx.saveGState()
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                for i in 0..<(ridgeSamples.count - 1) {
                    let s0 = ridgeSamples[i]
                    let s1 = ridgeSamples[i + 1]
                    let midWaveY = (s0.waveY + s1.waveY) * 0.5
                    let midEnv = (s0.env + s1.env) * 0.5
                    let press = smoothstep((abs(midWaveY) - 0.16) / 0.74) * (0.26 + lowEnergy * 0.74)
                    let width = (0.85 + press * 0.90 * collapse) * max(0.30, midEnv)
                    let lineColor = dark
                        ? RGBColor.lerp(Self.qinghuaMist, Self.qinghuaMoon, press)
                        : RGBColor.lerp(Self.qinghuaMain, Self.qinghuaDeep, press)
                    let lineAlpha = ((dark ? 0.34 : 0.38) + press * 0.44) * midEnv * waveFade
                    guard lineAlpha > 0.01 else { continue }

                    ctx.setLineWidth(width)
                    ctx.setStrokeColor(lineColor.cgColor(alphaScale: lineAlpha))
                    ctx.beginPath()
                    ctx.move(to: s0.pt)
                    ctx.addLine(to: s1.pt)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }

            // 5. 22 Leaping Glazed Porcelain Beads / Raindrops (青花釉珠 / 月白雨珠)
            let beadCount = min(22, particles.count)
            for i in 0..<beadCount {
                let p = particles[i]
                let px = startX + p.uX * stageW
                let env = envelope(px)
                guard env > 0.08 else { continue }

                let wy = cobaltWaveY(px)
                let bounceSign: CGFloat = wy >= 0 ? 1.0 : -1.0
                let bounce = pow(abs(wy), 1.3) * (1.2 + lowEnergy * 4.2) * bounceSign * (1.0 - e01 * 0.65)
                let py = centerY + (wy * lowAmp + bounce) * env + (p.scatterY * 0.24) * env

                let crest = smoothstep((abs(wy) - 0.22) / 0.68)
                let r = (1.15 + p.colorMix * 0.95) * (0.90 + lowEnergy * 0.24 + crest * 0.16)
                let beadColor: RGBColor
                if i % 3 == 0 {
                    beadColor = dark ? Self.qinghuaMoon : Self.qinghuaDeep
                } else if i % 3 == 1 {
                    beadColor = dark ? Self.qinghuaMist : Self.qinghuaMain
                } else {
                    beadColor = dark ? Self.qinghuaSoft : Self.qinghuaMist
                }
                let beadAlpha = ((dark ? 0.36 : 0.42) + crest * 0.38 + lowEnergy * 0.20) * env * waveFade
                ctx.setFillColor(beadColor.cgColor(alphaScale: min(0.95, beadAlpha)))
                ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))

                // Signature ceramic bead specular glint dot at upper-left
                let glintR = r * 0.36
                if glintR > 0.30 {
                    let gx = px - r * 0.28
                    let gy = py + r * 0.28
                    ctx.setFillColor(RGBColor.pureWhite.cgColor(alphaScale: min(0.92, beadAlpha * 0.78)))
                    ctx.fillEllipse(in: CGRect(x: gx - glintR, y: gy - glintR, width: glintR * 2, height: glintR * 2))
                }
            }
        }

        // Act 2 & Act 3: Porcelain cobalt jade ruler & calligraphy strokes + vermilion proofreading brush
        drawTraditionalProcessingStage(
            in: ctx,
            startX: startX,
            endX: endX,
            stageW: stageW,
            e01: e01,
            t12: t12,
            e23: e23,
            fadeDelivered: fadeDelivered,
            scanX: scanX,
            lockSweepX: lockSweepX,
            baseStrokeColor: dark ? Self.qinghuaMist : Self.qinghuaMain,
            deepStrokeColor: dark ? Self.qinghuaMoon : Self.qinghuaDeep,
            glowInnerColor: dark ? Self.qinghuaMist : Self.qinghuaSoft,
            glowMidColor: dark ? Self.qinghuaSoft : Self.qinghuaMain
        )
    }

    private func drawInkWashStage(in ctx: CGContext, e01: CGFloat, e12: CGFloat, e23: CGFloat) {
        let w = bounds.width
        let midY = bounds.midY
        let centerY: CGFloat = (hasLivePartialText && targetMode == .recording) ? 13.5 : midY
        let startX: CGFloat = 33.0
        let endX: CGFloat = max(startX + 40.0, w - 14.0)
        let stageW = endX - startX
        let dark = isDarkAppearance

        let lockSurge: CGFloat = lockBurstElapsed >= 0
            ? sin(.pi * min(1.0, lockBurstElapsed / lockBurstDuration)) * 0.45
            : 0
        let lowEnergy = min(1.0, (displayLow * 0.7 + displayMid * 0.3) + lockSurge)
        let midEnergy = min(1.0, displayMid + lockSurge * 0.85)
        let collapse = 1.0 - max(e01, e12)
        let fadeDelivered = 1.0 - smoothstep(e23)
        guard fadeDelivered > 0.01 else { return }

        let waveFade = (1.0 - smoothstep(min(1.0, e12 * 1.35))) * fadeDelivered
        let step: CGFloat = 2.5

        func envelope(_ x: CGFloat) -> CGFloat {
            smoothstep((x - startX) / 22.0) * smoothstep((endX - x) / 22.0)
        }

        func mountainWaveY(_ x: CGFloat) -> CGFloat {
            sin(x * 0.027 - waveScroll * 0.52 + 1.8) * 0.65
                + sin(x * 0.051 - waveScroll * 0.74) * 0.35
        }

        func brushWaveY(_ x: CGFloat) -> CGFloat {
            sin(x * 0.036 - waveScroll * 0.88) * 0.68
                + sin(x * 0.070 - waveScroll * 1.24 + 0.9) * 0.32
        }

        let scanX = startX - 10.0 + scanPhase * (stageW + 20.0)
        let lockSweepX = startX - 8.0 + smoothstep(t12) * (stageW + 16.0)

        if waveFade > 0.02 {
            // 1. Broad billowing light-ink wash (淡墨云水泼墨)
            let mAmp = (2.8 + midEnergy * 11.2) * collapse
            let mBottomOffset = (2.6 + midEnergy * 4.5) * collapse
            var mTopPts: [CGPoint] = []
            var mBotPts: [CGPoint] = []
            mTopPts.reserveCapacity(Int(stageW / step) + 2)
            mBotPts.reserveCapacity(Int(stageW / step) + 2)

            var mx = startX
            while mx <= endX {
                let env = envelope(mx)
                mTopPts.append(CGPoint(x: mx, y: centerY + mountainWaveY(mx) * mAmp * env))
                mBotPts.append(CGPoint(x: mx, y: centerY - mBottomOffset * env))
                if mx == endX { break }
                mx = min(endX, mx + step)
            }

            if mTopPts.count > 1 {
                let mPath = CGMutablePath()
                mPath.move(to: mTopPts[0])
                for p in mTopPts.dropFirst() { mPath.addLine(to: p) }
                for p in mBotPts.reversed() { mPath.addLine(to: p) }
                mPath.closeSubpath()

                let washAlpha = ((dark ? 0.14 : 0.15) + midEnergy * 0.12) * waveFade
                let washInk = dark ? Self.inkQing : Self.inkDan
                if let inkGrad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        washInk.cgColor(alphaScale: washAlpha),
                        washInk.cgColor(alphaScale: 0.0)
                    ] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    ctx.saveGState()
                    ctx.addPath(mPath)
                    ctx.clip()
                    ctx.drawLinearGradient(
                        inkGrad,
                        start: CGPoint(x: startX, y: centerY + mAmp + 2.0),
                        end: CGPoint(x: startX, y: centerY - mBottomOffset - 2.0),
                        options: []
                    )
                    ctx.restoreGState()
                }
            }

            // 2. Dry-brush 飞白 echo thread (0.60pt)
            let feibaiPath = CGMutablePath()
            var fx = startX
            var fbStarted = false
            while fx <= endX {
                let env = envelope(fx)
                let fY = sin(fx * 0.056 - waveScroll * 1.24 + 1.2) * 0.62
                    + sin(fx * 0.095 - waveScroll * 1.62) * 0.38
                let fAmp = (1.6 + midEnergy * 9.8) * collapse * env
                let pt = CGPoint(x: fx, y: centerY + fY * fAmp)
                if !fbStarted {
                    feibaiPath.move(to: pt)
                    fbStarted = true
                } else {
                    feibaiPath.addLine(to: pt)
                }
                if fx == endX { break }
                fx = min(endX, fx + step)
            }

            let fbAlpha = (0.14 + midEnergy * 0.18) * waveFade
            let fbInk = dark ? Self.inkQing : Self.inkNong
            if let fbGrad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    fbInk.cgColor(alphaScale: 0.0),
                    fbInk.cgColor(alphaScale: fbAlpha),
                    fbInk.cgColor(alphaScale: fbAlpha),
                    fbInk.cgColor(alphaScale: 0.0)
                ] as CFArray,
                locations: [0.0, 0.15, 0.85, 1.0]
            ) {
                ctx.saveGState()
                ctx.addPath(feibaiPath)
                ctx.setLineWidth(0.60)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(fbGrad, start: CGPoint(x: startX, y: centerY), end: CGPoint(x: endX, y: centerY), options: [])
                ctx.restoreGState()
            }

            // 3. Dramatic wet-ink calligraphic 提按 main ribbon (0.65pt -> 3.9pt)
            let lowAmp = (2.6 + (15.0 - 2.6) * pow(lowEnergy, 0.78)) * collapse
            var ridgeSamples: [(pt: CGPoint, waveY: CGFloat, env: CGFloat)] = []
            ridgeSamples.reserveCapacity(Int(stageW / step) + 2)
            var cx = startX
            while cx <= endX {
                let env = envelope(cx)
                let wy = brushWaveY(cx)
                ridgeSamples.append((pt: CGPoint(x: cx, y: centerY + wy * lowAmp * env), waveY: wy, env: env))
                if cx == endX { break }
                cx = min(endX, cx + step)
            }

            if ridgeSamples.count > 1 {
                ctx.saveGState()
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                for i in 0..<(ridgeSamples.count - 1) {
                    let s0 = ridgeSamples[i]
                    let s1 = ridgeSamples[i + 1]
                    let midWaveY = (s0.waveY + s1.waveY) * 0.5
                    let midEnv = (s0.env + s1.env) * 0.5
                    let press = smoothstep((abs(midWaveY) - 0.10) / 0.80) * (0.28 + lowEnergy * 0.72)
                    let width = (0.65 + press * 3.25 * collapse) * max(0.25, midEnv)
                    let inkColor = dark
                        ? RGBColor.lerp(Self.inkQing, Self.inkPaperMoon, press)
                        : RGBColor.lerp(Self.inkDan, Self.inkJiao, press)
                    let inkAlpha = ((dark ? 0.34 : 0.36) + press * 0.56) * midEnv * waveFade
                    guard inkAlpha > 0.01 else { continue }

                    ctx.setLineWidth(width)
                    ctx.setStrokeColor(inkColor.cgColor(alphaScale: inkAlpha))
                    ctx.beginPath()
                    ctx.move(to: s0.pt)
                    ctx.addLine(to: s1.pt)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }

            // 4. 26 Matte Organic Jumping Ink Splatters (焦墨/浓墨/淡墨 飞白墨点 — zero glossy specular!)
            let splatterCount = min(26, particles.count)
            for i in 0..<splatterCount {
                let p = particles[i]
                let px = startX + p.uX * stageW
                let env = envelope(px)
                guard env > 0.08 else { continue }

                let wy = brushWaveY(px)
                let scatterSpread = (0.42 + lowEnergy * 0.65) * (1.0 - e01 * 0.45)
                let py = centerY + wy * lowAmp * env + p.scatterY * scatterSpread * env

                let crest = smoothstep((abs(wy) - 0.20) / 0.70)
                let r = (0.75 + p.colorMix * 1.45) * (0.85 + lowEnergy * 0.32 + crest * 0.24)
                let inkDropColor: RGBColor
                if i % 3 == 0 {
                    inkDropColor = dark ? Self.inkPaperMoon : Self.inkJiao
                } else if i % 3 == 1 {
                    inkDropColor = dark ? Self.inkQing : Self.inkNong
                } else {
                    inkDropColor = dark ? Self.inkDan : Self.inkDan
                }
                let dropAlpha = ((dark ? 0.26 : 0.28) + crest * 0.44 + lowEnergy * 0.22) * env * waveFade
                ctx.setFillColor(inkDropColor.cgColor(alphaScale: min(0.94, dropAlpha)))
                ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            }
        }

        // Act 2 & Act 3: Matte ink brush-ruler sweep & bold calligraphy strokes + vermilion proofreading brush
        drawTraditionalProcessingStage(
            in: ctx,
            startX: startX,
            endX: endX,
            stageW: stageW,
            e01: e01,
            t12: t12,
            e23: e23,
            fadeDelivered: fadeDelivered,
            scanX: scanX,
            lockSweepX: lockSweepX,
            baseStrokeColor: dark ? Self.inkQing : Self.inkNong,
            deepStrokeColor: dark ? Self.inkPaperMoon : Self.inkJiao,
            glowInnerColor: dark ? Self.inkQing : Self.inkDan,
            glowMidColor: dark ? Self.inkDan : Self.inkNong
        )
    }

    private func drawTraditionalProcessingStage(
        in ctx: CGContext,
        startX: CGFloat,
        endX: CGFloat,
        stageW: CGFloat,
        e01: CGFloat,
        t12: CGFloat,
        e23: CGFloat,
        fadeDelivered: CGFloat,
        scanX: CGFloat,
        lockSweepX: CGFloat,
        baseStrokeColor: RGBColor,
        deepStrokeColor: RGBColor,
        glowInnerColor: RGBColor,
        glowMidColor: RGBColor
    ) {
        let midY = bounds.midY
        let dark = isDarkAppearance

        // Act 2 (.finalizing): 1.4x18pt vertical brush-ruler bar sweeping across water axis
        if e01 > 0.15 && t12 < 0.12 {
            let scanPresence = smoothstep((e01 - 0.15) / 0.45) * (1.0 - smoothstep(t12 / 0.12))
            if scanX >= startX - 2 && scanX <= endX + 2 {
                drawRadialGlow(
                    in: ctx,
                    center: CGPoint(x: scanX, y: midY),
                    radius: 10,
                    innerColor: glowInnerColor.cgColor(alphaScale: (dark ? 0.30 : 0.22) * scanPresence),
                    midColor: glowMidColor.cgColor(alphaScale: (dark ? 0.12 : 0.08) * scanPresence)
                )
                let barRect = CGRect(x: scanX - 0.7, y: midY - 9.0, width: 1.4, height: 18.0)
                let barPath = CGPath(roundedRect: barRect, cornerWidth: 0.7, cornerHeight: 0.7, transform: nil)
                ctx.saveGState()
                ctx.addPath(barPath)
                ctx.setFillColor(deepStrokeColor.cgColor(alphaScale: 0.88 * scanPresence))
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // Act 3 (.refining): 5 calligraphic tapered word-strokes revealed left-to-right + 朱笔点校
        if t12 > 0.01 && fadeDelivered > 0.02 {
            let wordTotalSpan = stageW * 0.84
            let wordStartX = startX + (stageW - wordTotalSpan) * 0.42
            let wordGapW = (wordTotalSpan * 0.12) / CGFloat(wordClusterCount - 1)
            let refineCursorX = wordStartX + (-0.06 + refineCursorPhase * 1.14) * wordTotalSpan

            var clusterX = wordStartX
            for cIdx in 0..<wordClusterCount {
                let segW = wordTotalSpan * wordRatios[cIdx]
                let segCenterX = clusterX + segW * 0.5
                let segNorm = min(1.0, max(0.0, (segCenterX - startX) / max(1.0, stageW)))
                let localReveal: CGFloat = t12 >= 0.999 ? 1.0 : smoothstep(t12 * 1.42 - segNorm * 0.42)

                if localReveal > 0.02 {
                    let sStep: CGFloat = 2.0
                    var prevPt: CGPoint?
                    let strokeStepCount = max(2, Int(ceil(segW / sStep)))
                    ctx.saveGState()
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)

                    for k in 0...strokeStepCount {
                        let u = CGFloat(k) / CGFloat(strokeStepCount)
                        let px = clusterX + u * segW
                        let sway = sin(u * .pi * 1.2 + CGFloat(cIdx) * 1.1) * 0.55
                        let py = midY + sway + e23 * (7.0 + CGFloat(cIdx % 3) * 2.5)
                        let pt = CGPoint(x: px, y: py)

                        if let p0 = prevPt {
                            let profile = u < 0.25 ? (0.72 + (u / 0.25) * 0.28) : (1.0 - ((u - 0.25) / 0.75) * 0.58)
                            let strokeW = (1.1 + 1.5 * profile) * localReveal

                            let nearCursor = (t12 > 0.55 && e23 < 0.45)
                                ? max(0, 1.0 - abs(px - refineCursorX) / 18.0) * smoothstep((t12 - 0.55) / 0.35)
                                : 0
                            let nearLock = (t12 > 0.02 && t12 < 0.94)
                                ? max(0, 1.0 - abs(px - lockSweepX) / 16.0)
                                : 0

                            var strokeColor = RGBColor.lerp(baseStrokeColor, deepStrokeColor, 0.35 + profile * 0.55)
                            if nearLock > 0.04 {
                                strokeColor = RGBColor.lerp(strokeColor, dark ? deepStrokeColor : glowInnerColor, nearLock * 0.65)
                            }
                            if nearCursor > 0.04 {
                                strokeColor = RGBColor.lerp(strokeColor, dark ? Self.cinnabarLight : Self.cinnabarSeal, nearCursor * 0.85)
                            }

                            let alpha = (0.58 + profile * 0.32 + max(nearCursor, nearLock) * 0.14) * localReveal * fadeDelivered
                            ctx.setLineWidth(strokeW)
                            ctx.setStrokeColor(strokeColor.cgColor(alphaScale: min(0.96, alpha)))
                            ctx.beginPath()
                            ctx.move(to: p0)
                            ctx.addLine(to: pt)
                            ctx.strokePath()
                        }
                        prevPt = pt
                    }
                    ctx.restoreGState()
                }
                clusterX += segW + wordGapW
            }

            // Left-to-right lock-sweep bar
            if t12 > 0.02 && t12 < 0.94 && e23 < 0.35 {
                let lockPresence = smoothstep((t12 - 0.02) / 0.14)
                    * (1.0 - smoothstep((t12 - 0.80) / 0.14))
                    * (1.0 - smoothstep(e23 / 0.35))
                if lockPresence > 0.01 && lockSweepX >= startX - 2 && lockSweepX <= endX + 2 {
                    drawRadialGlow(
                        in: ctx,
                        center: CGPoint(x: lockSweepX, y: midY),
                        radius: 9,
                        innerColor: glowInnerColor.cgColor(alphaScale: (dark ? 0.34 : 0.22) * lockPresence),
                        midColor: glowMidColor.cgColor(alphaScale: (dark ? 0.14 : 0.08) * lockPresence)
                    )
                    let lockRect = CGRect(x: lockSweepX - 0.65, y: midY - 9.0, width: 1.3, height: 18.0)
                    let lockPath = CGPath(roundedRect: lockRect, cornerWidth: 0.65, cornerHeight: 0.65, transform: nil)
                    ctx.saveGState()
                    ctx.addPath(lockPath)
                    ctx.setFillColor(deepStrokeColor.cgColor(alphaScale: 0.90 * lockPresence))
                    ctx.fillPath()
                    ctx.restoreGState()
                }
            }

            // 1.6x16pt Vermilion Proofreading Brush (朱笔点校)
            if t12 > 0.55 && e23 < 0.45 {
                let caretPresence = smoothstep((t12 - 0.55) / 0.35) * (1.0 - smoothstep(e23 / 0.45))
                if refineCursorX >= wordStartX - 6 && refineCursorX <= wordStartX + wordTotalSpan + 6 {
                    let nibColor = dark ? Self.cinnabarLight : Self.cinnabarSeal
                    drawRadialGlow(
                        in: ctx,
                        center: CGPoint(x: refineCursorX, y: midY),
                        radius: 10,
                        innerColor: nibColor.cgColor(alphaScale: (dark ? 0.34 : 0.24) * caretPresence),
                        midColor: nibColor.cgColor(alphaScale: (dark ? 0.12 : 0.08) * caretPresence)
                    )
                    let caretRect = CGRect(x: refineCursorX - 0.8, y: midY - 8.0, width: 1.6, height: 16.0)
                    let caretPath = CGPath(roundedRect: caretRect, cornerWidth: 0.8, cornerHeight: 0.8, transform: nil)
                    ctx.saveGState()
                    ctx.addPath(caretPath)
                    ctx.setFillColor(nibColor.cgColor(alphaScale: 0.94 * caretPresence))
                    ctx.fillPath()
                    ctx.restoreGState()
                }
            }
        }
    }

    private func drawTopGlassHighlight(in ctx: CGContext) {
        let w = bounds.width
        let y = bounds.height - 1.3
        let insetX: CGFloat = min(24, w * 0.18)
        let startX = insetX
        let endX = w - insetX
        guard endX > startX else { return }

        let path = CGMutablePath()
        path.move(to: CGPoint(x: startX, y: y))
        path.addLine(to: CGPoint(x: endX, y: y))

        let specularAlpha: CGFloat = isDarkAppearance ? 0.16 : 0.58
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                RGBColor.pureWhite.cgColor(alphaScale: 0.0),
                RGBColor.pureWhite.cgColor(alphaScale: specularAlpha),
                RGBColor.pureWhite.cgColor(alphaScale: specularAlpha),
                RGBColor.pureWhite.cgColor(alphaScale: 0.0)
            ] as CFArray,
            locations: [0.0, 0.28, 0.72, 1.0]
        ) else { return }

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(0.7)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: startX, y: y), end: CGPoint(x: endX, y: y), options: [])
        ctx.restoreGState()
    }

    private func drawRecordingWaveGuide(in ctx: CGContext, e01: CGFloat, e12: CGFloat) {
        let fadeOut = 1.0 - smoothstep(min(1.0, e12 * 1.35))
        guard fadeOut > 0.02 else { return }

        let w = bounds.width
        let centerY: CGFloat = (hasLivePartialText && targetMode == .recording) ? 13.5 : bounds.midY
        let lockSurge: CGFloat = lockBurstElapsed >= 0
            ? sin(.pi * min(1.0, lockBurstElapsed / lockBurstDuration)) * 0.45
            : 0
        let collapse = 1.0 - max(e01, e12)
        let step: CGFloat = 3.0

        // 1. Secondary Harmonic Companion Filament (0.55pt, drawn beneath primary filament)
        let midEnergy = min(1.0, displayMid + lockSurge * 0.85)
        let midIdle: CGFloat = hasLivePartialText ? 0.9 : 1.7
        let midMax: CGFloat = hasLivePartialText ? 6.8 : 14.8
        let midAmp = (midIdle + (midMax - midIdle) * pow(midEnergy, 0.82)) * collapse
        let midPhase = waveScroll * 1.24 + 1.2

        let midPath = CGMutablePath()
        var mx: CGFloat = 0
        var midStarted = false
        while mx <= w {
            let mWaveY = sin(mx * 0.062 - midPhase) * 0.65
                + sin(mx * 0.062 * 1.68 - midPhase * 1.35) * 0.35
            let pt = CGPoint(x: mx, y: centerY + mWaveY * midAmp)
            if !midStarted {
                midPath.move(to: pt)
                midStarted = true
            } else {
                midPath.addLine(to: pt)
            }
            if mx == w { break }
            mx = min(w, mx + step)
        }

        let dark = isDarkAppearance
        let midAlpha = ((dark ? 0.09 : 0.08) + midEnergy * (dark ? 0.16 : 0.15)) * fadeOut
        let midColors: [CGColor] = dark
            ? [
                Self.cobaltIndigo.cgColor(alphaScale: 0.0),
                Self.cobaltIndigo.cgColor(alphaScale: midAlpha),
                Self.indigoLight.cgColor(alphaScale: midAlpha),
                Self.periwinkle.cgColor(alphaScale: midAlpha),
                Self.periwinkle.cgColor(alphaScale: 0.0)
            ]
            : [
                Self.lightIndigo.cgColor(alphaScale: 0.0),
                Self.lightIndigo.cgColor(alphaScale: midAlpha),
                Self.cobaltIndigo.cgColor(alphaScale: midAlpha),
                Self.lightRoyal.cgColor(alphaScale: midAlpha),
                Self.lightRoyal.cgColor(alphaScale: 0.0)
            ]
        if let midGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: midColors as CFArray,
            locations: [0.0, 0.16, 0.50, 0.84, 1.0]
        ) {
            ctx.saveGState()
            ctx.addPath(midPath)
            ctx.setLineWidth(0.55)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(midGradient, start: CGPoint(x: 0, y: centerY), end: CGPoint(x: w, y: centerY), options: [])
            ctx.restoreGState()
        }

        // 2. Primary Optical Wave Guide (0.95pt)
        let lowEnergy = min(1.0, (displayLow * 0.7 + displayMid * 0.3) + lockSurge)
        let lowIdle: CGFloat = hasLivePartialText ? 1.0 : 2.1
        let lowMax: CGFloat = hasLivePartialText ? 7.8 : 17.6
        let lowAmp = (lowIdle + (lowMax - lowIdle) * pow(lowEnergy, 0.82)) * collapse

        let primaryPath = CGMutablePath()
        var primarySamples: [(pt: CGPoint, waveY: CGFloat)] = []
        primarySamples.reserveCapacity(Int(w / step) + 2)
        var x: CGFloat = 0
        var started = false
        while x <= w {
            let waveY = sin(x * 0.044 - waveScroll) * 0.65
                + sin(x * 0.044 * 1.68 - waveScroll * 1.35) * 0.35
            let pt = CGPoint(x: x, y: centerY + waveY * lowAmp)
            primarySamples.append((pt: pt, waveY: waveY))
            if !started {
                primaryPath.move(to: pt)
                started = true
            } else {
                primaryPath.addLine(to: pt)
            }
            if x == w { break }
            x = min(w, x + step)
        }

        let guideAlpha = ((dark ? 0.15 : 0.18) + lowEnergy * (dark ? 0.25 : 0.26)) * fadeOut
        let primaryColors: [CGColor] = dark
            ? [
                Self.glacierCyan.cgColor(alphaScale: 0.0),
                Self.glacierCyan.cgColor(alphaScale: guideAlpha),
                Self.iceSky.cgColor(alphaScale: guideAlpha),
                Self.indigoLight.cgColor(alphaScale: guideAlpha),
                Self.indigoLight.cgColor(alphaScale: 0.0)
            ]
            : [
                Self.lightSapphire.cgColor(alphaScale: 0.0),
                Self.lightSapphire.cgColor(alphaScale: guideAlpha),
                Self.lightCerulean.cgColor(alphaScale: guideAlpha),
                Self.lightRoyal.cgColor(alphaScale: guideAlpha),
                Self.lightRoyal.cgColor(alphaScale: 0.0)
            ]
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: primaryColors as CFArray,
            locations: [0.0, 0.14, 0.50, 0.86, 1.0]
        ) {
            ctx.saveGState()
            ctx.addPath(primaryPath)
            ctx.setLineWidth(0.95)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: centerY), end: CGPoint(x: w, y: centerY), options: [])
            ctx.restoreGState()
        }

        // 3. Crest-Only Luminous Glint on Primary Filament (ice-white in Dark Mode, deep azure in Light Mode)
        if lowEnergy > 0.06 && max(e01, e12) < 0.85 && primarySamples.count > 1 {
            let edgeMarginX = max(1.0, w * 0.14)
            let collapseAlpha = 1.0 - max(e01, e12)
            let glintColor = dark ? RGBColor.pureWhite : Self.lightDeepAzure
            let glintStrength: CGFloat = dark ? 0.55 : 0.62
            ctx.saveGState()
            ctx.setLineWidth(0.95)
            ctx.setLineCap(.round)
            for i in 0..<(primarySamples.count - 1) {
                let s0 = primarySamples[i]
                let s1 = primarySamples[i + 1]
                let midWaveY = (s0.waveY + s1.waveY) * 0.5
                let crest = smoothstep((abs(midWaveY) - 0.42) / 0.52)
                guard crest > 0.04 else { continue }

                let midX = (s0.pt.x + s1.pt.x) * 0.5
                let edgeFade = min(1.0, midX / edgeMarginX) * min(1.0, (w - midX) / edgeMarginX)
                let glintAlpha = crest * lowEnergy * glintStrength * edgeFade * fadeOut * collapseAlpha
                guard glintAlpha > 0.01 else { continue }

                ctx.setStrokeColor(glintColor.cgColor(alphaScale: glintAlpha))
                ctx.beginPath()
                ctx.move(to: s0.pt)
                ctx.addLine(to: s1.pt)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    private func drawParticleStream(in ctx: CGContext, e01: CGFloat, e12: CGFloat, e23: CGFloat) {
        let w = bounds.width
        let midY = bounds.midY
        let centerY: CGFloat = (hasLivePartialText && targetMode == .recording) ? 13.5 : midY
        let span = w + 20
        let edgeMargin = max(14, w * 0.12)

        let lockSurge: CGFloat
        if lockBurstElapsed >= 0 {
            lockSurge = sin(.pi * min(1.0, lockBurstElapsed / lockBurstDuration)) * 0.45
        } else {
            lockSurge = 0
        }

        // Target word cluster layout for Act 3 (.refining)
        let wordTotalSpan = w * 0.74
        let wordStartX = (w - wordTotalSpan) / 2
        let wordGapW = (wordTotalSpan * 0.12) / CGFloat(wordClusterCount - 1)
        var clusterStarts: [CGFloat] = []
        var clusterWidths: [CGFloat] = []
        clusterStarts.reserveCapacity(wordClusterCount)
        clusterWidths.reserveCapacity(wordClusterCount)
        var cursorX = wordStartX
        for ratio in wordRatios {
            let ww = wordTotalSpan * ratio
            clusterStarts.append(cursorX)
            clusterWidths.append(ww)
            cursorX += ww + wordGapW
        }

        let scanX = -0.15 * w + scanPhase * 1.30 * w
        let lockSweepX = -0.08 * w + smoothstep(t12) * 1.18 * w
        let refineCursorX = wordStartX + (-0.08 + refineCursorPhase * 1.18) * wordTotalSpan

        let streamCollapse = max(e01, e12)
        let fadeDelivered = 1.0 - smoothstep(e23)
        guard fadeDelivered > 0.01 else { return }

        for i in stride(from: particles.count - 1, through: 0, by: -1) {
            let p = particles[i]

            // 1. Unpinned flowing river position (Recording -> Finalizing photon stream)
            let streamX = -10.0 + p.uX * span
            let bandEnergy: CGFloat
            let layerIdle: CGFloat
            let layerMax: CGFloat
            let spatialFreq: CGFloat
            let speedPhase: CGFloat
            let phaseOffset: CGFloat
            let scatterScale: CGFloat

            switch p.layer {
            case .low:
                bandEnergy = min(1.0, (displayLow * 0.7 + displayMid * 0.3) + lockSurge)
                layerIdle = hasLivePartialText ? 1.0 : 2.1
                layerMax = hasLivePartialText ? 7.8 : 17.6
                spatialFreq = 0.044
                speedPhase = waveScroll
                phaseOffset = p.phase * 0.08
                scatterScale = 0.24 + bandEnergy * 0.34
            case .mid:
                bandEnergy = min(1.0, displayMid + lockSurge * 0.85)
                layerIdle = hasLivePartialText ? 0.9 : 1.7
                layerMax = hasLivePartialText ? 6.8 : 14.8
                spatialFreq = 0.062
                speedPhase = waveScroll * 1.24 + 1.2
                phaseOffset = p.phase * 0.14
                scatterScale = 0.42 + bandEnergy * 0.36
            case .high:
                bandEnergy = min(1.0, (displayHigh * 0.65 + displayMid * 0.35) + lockSurge * 0.60)
                layerIdle = hasLivePartialText ? 0.6 : 1.2
                layerMax = hasLivePartialText ? 4.0 : 9.4
                spatialFreq = 0.036
                speedPhase = waveScroll * 0.68 + 0.7
                phaseOffset = p.phase * 0.35
                scatterScale = 0.95
            }

            let amp = (layerIdle + (layerMax - layerIdle) * pow(bandEnergy, 0.82)) * (1.0 - streamCollapse)
            let waveY = sin(streamX * spatialFreq - speedPhase + phaseOffset) * 0.65
                + sin(streamX * spatialFreq * 1.68 - speedPhase * 1.35) * 0.35
            let passedFinalScan = e01 * smoothstep((scanX - streamX + 14.0) / 28.0)
            let scatterTight = scatterScale * (1.0 - e01 * 0.35 - passedFinalScan * 0.35)
            let streamY = centerY + waveY * amp * (1.0 - passedFinalScan * 0.5) + p.scatterY * scatterTight

            // 2. Finalizing -> Refining left-to-right laser-locked flocking inside 5 word clusters
            let cIdx = p.clusterIndex
            let wordTargetX = clusterStarts[cIdx] + p.localClusterT * clusterWidths[cIdx]
            let wordTargetY = midY + (p.scatterY * 0.28) + sin(totalTime * 4.5 + p.phase) * 0.85

            let anchorX = particles[i].lastX == 0 ? streamX : particles[i].lastX
            let anchorY = particles[i].lastX == 0 ? streamY : particles[i].lastY
            let xNorm = min(1.0, max(0.0, anchorX / max(1.0, w)))
            let localT12: CGFloat
            if t12 <= 0.001 {
                localT12 = 0
            } else if t12 >= 0.999 {
                localT12 = 1
            } else {
                localT12 = smoothstep(t12 * 1.42 - xNorm * 0.42)
            }

            var px: CGFloat
            var py: CGFloat
            if t12 >= 0.999 {
                px = wordTargetX
                py = wordTargetY
            } else if localT12 <= 0.005 {
                px = streamX
                py = streamY
                particles[i].lastX = streamX
                particles[i].lastY = streamY
            } else {
                px = anchorX + (wordTargetX - anchorX) * localT12
                py = anchorY + (wordTargetY - anchorY) * localT12
            }

            // 3. Delivered upward stardust dispersal
            if e23 > 0.001 {
                py += e23 * (11.0 + abs(p.scatterY) * 1.5)
                px += (p.scatterY * 0.9) * e23
            }

            // Edge alpha feathering for flowing river; full visibility inside central word clusters
            let leftFade = min(1.0, max(0.0, px / edgeMargin))
            let rightFade = min(1.0, max(0.0, (w - px) / edgeMargin))
            let riverEdgeAlpha = leftFade * rightFade
            let edgeAlpha = riverEdgeAlpha + (1.0 - riverEdgeAlpha) * localT12

            guard edgeAlpha > 0.02 else { continue }

            let dark = isDarkAppearance
            // Dual Adaptive High-Tech Color Grammar
            let recColor: RGBColor
            switch p.layer {
            case .low:
                recColor = dark
                    ? RGBColor.lerp(Self.glacierCyan, Self.iceSky, p.colorMix)
                    : RGBColor.lerp(Self.lightSapphire, Self.lightCerulean, p.colorMix)
            case .mid:
                recColor = dark
                    ? RGBColor.lerp(Self.iceSky, Self.iceBlue, p.colorMix)
                    : RGBColor.lerp(Self.lightCerulean, Self.lightRoyal, p.colorMix)
            case .high:
                recColor = dark
                    ? RGBColor.lerp(Self.cobaltIndigo, Self.indigoLight, p.colorMix)
                    : RGBColor.lerp(Self.lightIndigo, Self.indigoLight, p.colorMix)
            }
            let finColor = dark
                ? RGBColor.lerp(Self.glacierCyan, Self.iceBlue, p.colorMix)
                : RGBColor.lerp(Self.lightSapphire, Self.lightRoyal, p.colorMix)
            let refColor = dark
                ? RGBColor.lerp(Self.periwinkle, Self.lavenderIce, p.colorMix)
                : RGBColor.lerp(Self.lightIndigo, Self.cobaltIndigo, p.colorMix)
            let delColor = dark
                ? RGBColor.lerp(Self.mintWhite, Self.softMint, p.colorMix)
                : RGBColor.lerp(Self.lightEmerald, Self.lightJade, p.colorMix)

            var color = RGBColor.lerp(recColor, finColor, e01)
            color = RGBColor.lerp(color, refColor, localT12)
            color = RGBColor.lerp(color, delColor, e23)

            // Crest-directional peak highlighting (ice-white in Dark Mode, deep azure in Light Mode)
            let crest = smoothstep((abs(waveY) - 0.30) / 0.58)
            if bandEnergy > 0.02 && e23 < 0.8 {
                let crestWeight = (1.0 - e01) * crest + e01 * 0.55
                let peakBoost = (p.layer == .high ? (0.10 + crestWeight * 0.28) : (0.18 + crestWeight * 0.72)) * bandEnergy
                let peakTarget = dark ? RGBColor.pureWhite : Self.lightDeepAzure
                color = RGBColor.lerp(color, peakTarget, peakBoost * (1.0 - e23))
            }

            // Crisp optical scan bar / laser lock beam / AI cursor flare
            let scanFlare = e01 * (1.0 - localT12) * max(0, 1.0 - abs(px - scanX) / 22.0)
            let lockBeamFlare = (t12 > 0.01 && t12 < 0.97)
                ? (1.0 - e23) * smoothstep(t12 / 0.12) * (1.0 - smoothstep((t12 - 0.85) / 0.15)) * max(0, 1.0 - abs(px - lockSweepX) / 20.0)
                : 0
            let cursorFlare = localT12 * smoothstep((t12 - 0.55) / 0.45) * (1.0 - e23) * max(0, 1.0 - abs(px - refineCursorX) / 20.0)
            let flare = max(scanFlare, max(lockBeamFlare, cursorFlare))
            if flare > 0.05 {
                let flareTarget = dark
                    ? (flare == cursorFlare ? Self.iceCursor : RGBColor.pureWhite)
                    : (flare == cursorFlare ? Self.lightCursorInk : Self.lightDeepAzure)
                color = RGBColor.lerp(color, flareTarget, flare * 0.88)
            }

            // Pure razor-crisp circular dots — zero smearing streaks and zero hazy halos
            let r = p.radius * (1.0 + bandEnergy * (0.06 + crest * 0.18) * (1.0 - localT12) + flare * 0.26)
            let restFloor: CGFloat = p.layer == .high ? (dark ? 0.26 : 0.18) : (dark ? 0.42 : 0.44)
            let speechGain: CGFloat = p.layer == .high ? (0.18 + crest * 0.24) : (0.20 + crest * 0.40)
            let baseAlpha = (restFloor + p.colorMix * 0.08 + bandEnergy * speechGain + e01 * 0.16 + localT12 * 0.26 + flare * 0.36) * edgeAlpha * fadeDelivered
            let clampedAlpha = min(0.98, baseAlpha)

            ctx.setFillColor(color.cgColor(alphaScale: clampedAlpha))
            ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
        }

        let dark = isDarkAppearance

        // Sleek 1.2x16pt optical scan bar during Act 2 (.finalizing)
        if e01 > 0.20 && t12 < 0.08 {
            let scanPresence = smoothstep((e01 - 0.20) / 0.45) * (1.0 - smoothstep(t12 / 0.08))
            if scanX >= -4 && scanX <= w + 4 {
                drawRadialGlow(
                    in: ctx,
                    center: CGPoint(x: scanX, y: midY),
                    radius: 9,
                    innerColor: (dark ? Self.iceBlue : Self.lightCerulean).cgColor(alphaScale: (dark ? 0.32 : 0.22) * scanPresence),
                    midColor: (dark ? Self.glacierCyan : Self.lightSapphire).cgColor(alphaScale: (dark ? 0.12 : 0.08) * scanPresence)
                )
                let scanRect = CGRect(x: scanX - 0.6, y: midY - 8.0, width: 1.2, height: 16.0)
                let scanPath = CGPath(roundedRect: scanRect, cornerWidth: 0.6, cornerHeight: 0.6, transform: nil)
                ctx.saveGState()
                ctx.addPath(scanPath)
                ctx.setFillColor((dark ? RGBColor.pureWhite : Self.lightDeepAzure).cgColor(alphaScale: (dark ? 0.88 : 0.84) * scanPresence))
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // Left-to-right 1.2x16pt crisp laser lock beam during .refining sweep
        if t12 > 0.02 && t12 < 0.96 && e23 < 0.35 {
            let lockPresence = smoothstep((t12 - 0.02) / 0.14)
                * (1.0 - smoothstep((t12 - 0.82) / 0.14))
                * (1.0 - smoothstep(e23 / 0.35))
            if lockPresence > 0.01 && lockSweepX >= -4 && lockSweepX <= w + 4 {
                drawRadialGlow(
                    in: ctx,
                    center: CGPoint(x: lockSweepX, y: midY),
                    radius: 9,
                    innerColor: (dark ? Self.iceBlue : Self.lightIndigo).cgColor(alphaScale: (dark ? 0.38 : 0.24) * lockPresence),
                    midColor: (dark ? Self.periwinkle : Self.lightCerulean).cgColor(alphaScale: (dark ? 0.16 : 0.09) * lockPresence)
                )
                let lockRect = CGRect(x: lockSweepX - 0.6, y: midY - 8.0, width: 1.2, height: 16.0)
                let lockPath = CGPath(roundedRect: lockRect, cornerWidth: 0.6, cornerHeight: 0.6, transform: nil)
                ctx.saveGState()
                ctx.addPath(lockPath)
                ctx.setFillColor((dark ? RGBColor.pureWhite : Self.lightRoyal).cgColor(alphaScale: (dark ? 0.92 : 0.86) * lockPresence))
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // Fine 1.5x14pt AI cursor sweeping across word dot-matrix tracks
        if t12 > 0.65 && e23 < 0.45 {
            let caretPresence = smoothstep((t12 - 0.65) / 0.35) * (1.0 - smoothstep(e23 / 0.45))
            if refineCursorX >= wordStartX - 6 && refineCursorX <= wordStartX + wordTotalSpan + 6 {
                drawRadialGlow(
                    in: ctx,
                    center: CGPoint(x: refineCursorX, y: midY),
                    radius: 10,
                    innerColor: (dark ? Self.periwinkle : Self.lightIndigo).cgColor(alphaScale: (dark ? 0.44 : 0.24) * caretPresence),
                    midColor: (dark ? Self.iceCursor : Self.lightRoyal).cgColor(alphaScale: (dark ? 0.16 : 0.08) * caretPresence)
                )
                let caretRect = CGRect(x: refineCursorX - 0.75, y: midY - 7.0, width: 1.5, height: 14.0)
                let caretPath = CGPath(roundedRect: caretRect, cornerWidth: 0.75, cornerHeight: 0.75, transform: nil)
                ctx.saveGState()
                ctx.addPath(caretPath)
                ctx.setFillColor((dark ? RGBColor.pureWhite : Self.lightCursorInk).cgColor(alphaScale: (dark ? 0.94 : 0.90) * caretPresence))
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
    }

    private func drawLockBurst(in ctx: CGContext) {
        let progress = min(1.0, max(0.0, lockBurstElapsed / lockBurstDuration))
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let alpha = (1.0 - progress) * 0.65
        let insetX = (bounds.width * 0.36) * (1.0 - eased)
        let insetY = (bounds.height * 0.36) * (1.0 - eased)
        let rect = bounds.insetBy(dx: max(1.5, insetX), dy: max(1.5, insetY))
        let radius = min(rect.height / 2, FloatingPanel.cornerRadius)

        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let ringColor: RGBColor
        if FloatingPanel.activeTheme.usesTraditionalSeal {
            ringColor = isDarkAppearance ? Self.cinnabarLight : Self.cinnabarSeal
        } else {
            ringColor = isDarkAppearance ? Self.iceBlue : Self.lightSapphire
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(1.8 - eased * 1.0)
        ctx.setStrokeColor(ringColor.cgColor(alphaScale: alpha))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func resolvedDeliveredCheckCenter() -> CGPoint {
        deliveredCheckCenter == .zero ? CGPoint(x: bounds.width * 0.34, y: bounds.midY) : deliveredCheckCenter
    }

    private func drawDeliveredCheckmark(in ctx: CGContext, presence: CGFloat, checkCenter: CGPoint) {
        let w = bounds.width
        let midY = bounds.midY
        let dark = isDarkAppearance
        let emeraldColor: RGBColor
        let mintHighlight: RGBColor
        switch FloatingPanel.activeTheme {
        case .porcelainBlue:
            emeraldColor = dark ? Self.celadonMint : Self.qinghuaMain
            mintHighlight = dark ? Self.softMint : Self.qinghuaMist
        case .inkWash:
            emeraldColor = dark ? Self.celadonMint : Self.pineJade
            mintHighlight = dark ? Self.softMint : Self.celadonMint
        case .acousticTech:
            emeraldColor = dark ? Self.crispEmerald : Self.lightEmerald
            mintHighlight = dark ? Self.mintWhite : Self.lightJade
        }

        // Whisper-subtle emerald touch behind centered checkmark
        drawRadialGlow(
            in: ctx,
            center: CGPoint(x: w * 0.5, y: midY),
            radius: max(w * 0.36, 48),
            innerColor: emeraldColor.cgColor(alphaScale: 0.14 * presence),
            midColor: mintHighlight.cgColor(alphaScale: 0.05 * presence)
        )

        let drawProgress = min(1.0, max(0.0, (deliveredElapsed - 0.03) / 0.22))
        guard drawProgress > 0.01 else { return }

        let p0 = CGPoint(x: checkCenter.x - 4.8, y: checkCenter.y - 0.3)
        let p1 = CGPoint(x: checkCenter.x - 1.2, y: checkCenter.y - 3.6)
        let p2 = CGPoint(x: checkCenter.x + 5.2, y: checkCenter.y + 3.8)

        let checkPath = CGMutablePath()
        checkPath.move(to: p0)
        if drawProgress <= 0.40 {
            let seg = drawProgress / 0.40
            checkPath.addLine(to: CGPoint(
                x: p0.x + (p1.x - p0.x) * seg,
                y: p0.y + (p1.y - p0.y) * seg
            ))
        } else {
            checkPath.addLine(to: p1)
            let seg = min(1.0, (drawProgress - 0.40) / 0.60)
            checkPath.addLine(to: CGPoint(
                x: p1.x + (p2.x - p1.x) * seg,
                y: p1.y + (p2.y - p1.y) * seg
            ))
        }

        ctx.saveGState()
        ctx.addPath(checkPath)
        ctx.setLineWidth(2.2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(emeraldColor.cgColor(alphaScale: presence))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRadialGlow(
        in ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        innerColor: CGColor,
        midColor: CGColor
    ) {
        let transparent = NSColor(calibratedRed: 0, green: 0, blue: 0, alpha: 0).cgColor
        let colors = [innerColor, midColor, transparent] as CFArray
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: [0.0, 0.45, 1.0]
        ) else { return }
        ctx.saveGState()
        ctx.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
        )
        ctx.restoreGState()
    }
}
