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

    private let leftDotLayer = CALayer()
    private let leftGlyphView: NSImageView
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
        borderLayer.lineWidth = 0.9
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.13).cgColor

        leftDotLayer.cornerRadius = 3.0

        refineButton.target = self
        refineButton.action = #selector(refineButtonTapped)

        addSubview(vfxBackground)
        addSubview(stageCanvas)
        layer?.addSublayer(borderLayer)
        layer?.addSublayer(leftDotLayer)
        addSubview(leftGlyphView)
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dark {
            glassTintLayer.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.24).cgColor
        } else {
            glassTintLayer.backgroundColor = NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16).cgColor
        }
        CATransaction.commit()

        if dark {
            refineButton.contentTintColor = NSColor.white.withAlphaComponent(0.90)
            refineButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.11).cgColor
            refineButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        } else {
            refineButton.contentTintColor = NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.18, alpha: 0.88)
            refineButton.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.06).cgColor
            refineButton.layer?.borderColor = NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.20, alpha: 0.14).cgColor
        }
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
        let primaryTextColor = dark
            ? NSColor.white.withAlphaComponent(0.94)
            : NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.15, alpha: 0.88)
        let whisperTextColor = dark
            ? NSColor.white.withAlphaComponent(0.44)
            : NSColor(calibratedRed: 0.12, green: 0.15, blue: 0.20, alpha: 0.48)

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
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let dark = isDarkAppearance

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
        let boosted = currentAudioLevel > 0 ? min(1.0, pow(min(1.0, currentAudioLevel * 3.4), 0.54)) : 0
        let color: NSColor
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.strokeColor = color.cgColor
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
        rightWhisperLabel.frame = NSRect(x: max(20, w - 45), y: midY - 6.5, width: 34, height: 13)

        switch currentMode {
        case .recording where hasRecordingPartialText:
            textLabel.frame = NSRect(x: 28, y: h - 20, width: max(60, w - 44), height: 15)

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
            textLabel.frame = NSRect(x: 28, y: midY - 8.5, width: max(60, w - 28 - Self.refineButtonW - 18), height: 17)

        case .notice:
            textLabel.frame = NSRect(x: 28, y: midY - 8, width: max(60, w - 42), height: 16)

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
        guard targetMode != .result && targetMode != .notice else { return }

        drawTopGlassHighlight(in: ctx)

        ctx.saveGState()
        ctx.setBlendMode(.normal)

        let e01 = smoothstep(t01)
        let e12 = smoothstep(t12)
        let e23 = smoothstep(t23)

        drawRecordingWaveGuide(in: ctx, e01: e01, e12: e12)
        drawParticleStream(in: ctx, e01: e01, e12: e12, e23: e23)

        if targetMode == .delivered && t23 > 0.22 {
            let emeraldPresence = smoothstep((t23 - 0.22) / 0.78)
            drawDeliveredCheckmark(in: ctx, presence: emeraldPresence, checkCenter: resolvedDeliveredCheckCenter())
        }

        if lockBurstElapsed >= 0 {
            drawLockBurst(in: ctx)
        }

        ctx.restoreGState()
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
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(1.8 - eased * 1.0)
        ctx.setStrokeColor((isDarkAppearance ? Self.iceBlue : Self.lightSapphire).cgColor(alphaScale: alpha))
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
        let emeraldColor = dark ? Self.crispEmerald : Self.lightEmerald
        let mintHighlight = dark ? Self.mintWhite : Self.lightJade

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
