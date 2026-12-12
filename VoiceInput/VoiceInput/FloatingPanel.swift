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
    private let contentView: ModernContentView
    private var visibilityGeneration = 0
    private var preferredWidth = FloatingPanel.minWidth
    private var presentationScreen: NSScreen?

    var onRefine: (() -> Void)?

    static let panelHeight: CGFloat = 72
    static let cornerRadius: CGFloat = 24
    private static let minWidth: CGFloat = 380
    private static let maxWidth: CGFloat = 600
    /// Distance from the visible screen bottom edge. Sits cleanly above the macOS Dock.
    private static let bottomOffset: CGFloat = 80

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.minWidth, height: Self.panelHeight)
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

        contentView = ModernContentView(frame: frame)
        panel.contentView = contentView
    }

    func show() {
        visibilityGeneration += 1
        presentationScreen = screenContainingMouse() ?? presentationScreen ?? NSScreen.main
        let width = preferredWidth
        let targetFrame = centeredFrame(width: width)

        if shouldReduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
            return
        }

        let startFrame = targetFrame.offsetBy(dx: 0, dy: -8).insetBy(dx: 14, dy: 4)
        panel.alphaValue = 0
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.30
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 1.45, 0.64, 1.0)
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
            // Upward lift evokes spoken words gliding smoothly into the editor above.
            endFrame = baseFrame.offsetBy(dx: 0, dy: 12)
            duration = 0.28
            timing = CAMediaTimingFunction(name: .easeOut)
        case .cancelled:
            endFrame = baseFrame.offsetBy(dx: 0, dy: -10).insetBy(dx: 8, dy: 2)
            duration = 0.22
            timing = CAMediaTimingFunction(name: .easeIn)
        case .standard:
            endFrame = baseFrame.insetBy(dx: 14, dy: 5)
            duration = 0.20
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
        contentView.updateLevel(level)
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
        let expanded = resting.insetBy(dx: -8, dy: -3)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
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
        let clampedWidth = min(Self.maxWidth, max(Self.minWidth, contentView.preferredTotalWidth()))
        preferredWidth = clampedWidth
        let newFrame = centeredFrame(width: clampedWidth)

        if shouldReduceMotion || !panel.isVisible {
            panel.setFrame(newFrame, display: true)
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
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

// MARK: - ModernContentView

private class ModernContentView: NSView {

    // MARK: Subviews
    private let vfxBackground: NSVisualEffectView
    private let shimmerView: ShimmerSweepView
    private let borderGlowView: AnimatedGlowBorderView
    private let orbView: AcousticOrbView
    private let statusLabel: NSTextField
    private let modeBadgeLabel: PillBadgeLabel
    private let targetAppLabel: NSTextField
    private let pipelineView: PipelineProgressView
    private let charBadgeLabel: PillBadgeLabel
    private let textLabel: NSTextField
    private let lockIconView: NSImageView
    private let waveformView: LiquidWaveformView
    private let refineButton: NSButton

    var onRefineClicked: (() -> Void)?
    var currentText: String { rawTranscriptText }

    private var currentMode: FloatingPanelMode = .recording
    private var metadata = FloatingHUDMetadata.default
    private var rawTranscriptText = ""
    private var customStatusOverride: String?

    // Layout constants
    private static let leftPad: CGFloat = 16
    private static let orbSize: CGFloat = 34
    private static let orbGap: CGFloat = 12
    private static let waveformW: CGFloat = 104
    private static let refineButtonW: CGFloat = 94
    private static let rightPad: CGFloat = 16

    override init(frame: NSRect) {
        let h = frame.height

        vfxBackground = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        vfxBackground.material = .hudWindow
        vfxBackground.blendingMode = .withinWindow
        vfxBackground.state = .active
        vfxBackground.wantsLayer = true
        vfxBackground.layer?.cornerRadius = FloatingPanel.cornerRadius
        vfxBackground.layer?.masksToBounds = true

        shimmerView = ShimmerSweepView(frame: NSRect(origin: .zero, size: frame.size))
        shimmerView.wantsLayer = true
        shimmerView.layer?.cornerRadius = FloatingPanel.cornerRadius
        shimmerView.layer?.masksToBounds = true

        borderGlowView = AnimatedGlowBorderView(frame: NSRect(origin: .zero, size: frame.size))

        orbView = AcousticOrbView(frame: NSRect(
            x: Self.leftPad,
            y: (h - Self.orbSize) / 2,
            width: Self.orbSize,
            height: Self.orbSize
        ))

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1

        modeBadgeLabel = PillBadgeLabel()
        modeBadgeLabel.isHidden = true

        targetAppLabel = NSTextField(labelWithString: "")
        targetAppLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        targetAppLabel.textColor = .secondaryLabelColor
        targetAppLabel.lineBreakMode = .byTruncatingTail
        targetAppLabel.maximumNumberOfLines = 1
        targetAppLabel.isHidden = true

        pipelineView = PipelineProgressView(frame: NSRect(x: 0, y: 0, width: 150, height: 18))
        pipelineView.isHidden = true

        charBadgeLabel = PillBadgeLabel()
        charBadgeLabel.isHidden = true

        lockIconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
        lockIconView.imageScaling = .scaleProportionallyUpOrDown
        lockIconView.contentTintColor = .secondaryLabelColor
        lockIconView.isHidden = true

        textLabel = NSTextField(labelWithString: "")
        textLabel.font = .systemFont(ofSize: 13, weight: .medium)
        textLabel.textColor = .labelColor
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1

        waveformView = LiquidWaveformView(frame: NSRect(
            x: frame.width - Self.rightPad - Self.waveformW,
            y: (h - 34) / 2,
            width: Self.waveformW,
            height: 34
        ))
        waveformView.isHidden = true

        refineButton = NSButton(frame: NSRect(
            x: frame.width - Self.rightPad - Self.refineButtonW,
            y: (h - 26) / 2,
            width: Self.refineButtonW,
            height: 26
        ))
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.font = .systemFont(ofSize: 12, weight: .medium)
        refineButton.isBordered = false
        refineButton.wantsLayer = true
        refineButton.contentTintColor = .controlAccentColor
        refineButton.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        refineButton.layer?.cornerRadius = 11
        refineButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.imagePosition = .imageLeading
        refineButton.toolTip = L10n.tr("floating.button.ai_refine.tooltip")
        refineButton.setAccessibilityLabel(L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.isHidden = true

        super.init(frame: frame)
        wantsLayer = true

        refineButton.target = self
        refineButton.action = #selector(refineButtonTapped)

        addSubview(vfxBackground)
        addSubview(shimmerView)
        addSubview(borderGlowView)
        addSubview(orbView)
        addSubview(statusLabel)
        addSubview(modeBadgeLabel)
        addSubview(targetAppLabel)
        addSubview(pipelineView)
        addSubview(charBadgeLabel)
        addSubview(lockIconView)
        addSubview(textLabel)
        addSubview(waveformView)
        addSubview(refineButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            refineButton.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            borderGlowView.refreshAppearance()
            modeBadgeLabel.refreshAppearance()
            charBadgeLabel.refreshAppearance()
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutContent()
    }

    private func layoutContent() {
        let w = bounds.width
        let h = bounds.height
        let midY = h / 2

        vfxBackground.frame = bounds
        shimmerView.frame = bounds
        borderGlowView.frame = bounds

        orbView.frame = NSRect(
            x: Self.leftPad,
            y: midY - Self.orbSize / 2,
            width: Self.orbSize,
            height: Self.orbSize
        )

        waveformView.frame = NSRect(
            x: w - Self.rightPad - Self.waveformW,
            y: midY - 17,
            width: Self.waveformW,
            height: 34
        )

        refineButton.frame = NSRect(
            x: w - Self.rightPad - Self.refineButtonW,
            y: midY - 13,
            width: Self.refineButtonW,
            height: 26
        )

        let rightExtra: CGFloat
        if !refineButton.isHidden {
            rightExtra = Self.refineButtonW + 10
        } else if !waveformView.isHidden {
            rightExtra = Self.waveformW + 10
        } else {
            rightExtra = 0
        }

        let contentX = Self.leftPad + Self.orbSize + Self.orbGap
        let maxContentW = max(60, w - contentX - Self.rightPad - rightExtra)

        // Top row layout
        let topY = midY + 5
        var cursorX = contentX
        let remainingTopWidth = { max(0, contentX + maxContentW - cursorX) }

        let statusSize = statusLabel.attributedStringValue.size().width
        let statusW = min(ceil(statusSize) + 4, remainingTopWidth())
        statusLabel.frame = NSRect(x: cursorX, y: topY, width: statusW, height: 16)
        cursorX += statusW

        if !modeBadgeLabel.isHidden {
            cursorX += 6
            let badgeW = min(modeBadgeLabel.intrinsicWidth, max(0, remainingTopWidth()))
            modeBadgeLabel.frame = NSRect(x: cursorX, y: topY - 1, width: badgeW, height: 18)
            cursorX += badgeW
        }

        if !pipelineView.isHidden {
            cursorX += 8
            let pipeW = min(pipelineView.preferredWidth, max(0, remainingTopWidth()))
            pipelineView.frame = NSRect(x: cursorX, y: topY - 1, width: pipeW, height: 18)
            cursorX += pipeW
        }

        if !charBadgeLabel.isHidden {
            cursorX += 6
            let charW = min(charBadgeLabel.intrinsicWidth, max(0, remainingTopWidth()))
            charBadgeLabel.frame = NSRect(x: cursorX, y: topY - 1, width: charW, height: 18)
            cursorX += charW
        }

        if !targetAppLabel.isHidden {
            cursorX += 6
            targetAppLabel.frame = NSRect(x: cursorX, y: topY, width: max(0, remainingTopWidth()), height: 16)
        }

        // Bottom row layout
        let bottomY = midY - 18
        if !lockIconView.isHidden {
            lockIconView.frame = NSRect(x: contentX, y: bottomY + 3, width: 12, height: 12)
            textLabel.frame = NSRect(x: contentX + 16, y: bottomY, width: max(0, maxContentW - 16), height: 19)
        } else {
            textLabel.frame = NSRect(x: contentX, y: bottomY, width: maxContentW, height: 19)
        }
    }

    // MARK: - Updates

    func updateLevel(_ level: Float) {
        waveformView.updateLevel(level)
        orbView.updateLevel(level)
        borderGlowView.updateAudioLevel(level)
    }

    func updateText(_ text: String) {
        rawTranscriptText = text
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
            orbView.setHandsFreeLocked(metadata.isHandsFreeLocked)
        }
        renderContent()
    }

    func playLockInPulse() {
        orbView.setHandsFreeLocked(true)
        orbView.playLockBurst()
        modeBadgeLabel.pulseAccent()
    }

    func setMode(_ mode: FloatingPanelMode) {
        currentMode = mode
        customStatusOverride = nil

        orbView.setMode(mode, handsFreeLocked: metadata.isHandsFreeLocked)
        borderGlowView.setMode(mode)
        shimmerView.setMode(mode)

        switch mode {
        case .recording:
            waveformView.isHidden = false
            waveformView.startAnimating()
            refineButton.isHidden = true
        case .finalizing, .refining:
            waveformView.stopAnimating()
            waveformView.isHidden = true
            refineButton.isHidden = true
        case .delivered, .notice:
            waveformView.stopAnimating()
            waveformView.isHidden = true
            refineButton.isHidden = true
        case .result:
            waveformView.stopAnimating()
            waveformView.isHidden = true
            refineButton.isHidden = false
        }

        renderContent()
    }

    func reloadLocalizedUI() {
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.toolTip = L10n.tr("floating.button.ai_refine.tooltip")
        refineButton.setAccessibilityLabel(L10n.tr("floating.button.ai_refine.accessibility"))
        pipelineView.reloadLocalizedTitles()
        renderContent()
    }

    func preferredTotalWidth() -> CGFloat {
        let leftArea = Self.leftPad + Self.orbSize + Self.orbGap
        var topW = ceil(statusLabel.attributedStringValue.size().width) + 4
        if !modeBadgeLabel.isHidden {
            topW += 6 + modeBadgeLabel.intrinsicWidth
        }
        if !pipelineView.isHidden {
            topW += 8 + pipelineView.preferredWidth
        }
        if !charBadgeLabel.isHidden {
            topW += 6 + charBadgeLabel.intrinsicWidth
        }
        if !targetAppLabel.isHidden {
            let appW = (targetAppLabel.stringValue as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium)
            ]).width
            topW += 6 + min(ceil(appW) + 4, 150)
        }

        var bottomW = (textLabel.stringValue as NSString).size(withAttributes: [
            .font: textLabel.font ?? NSFont.systemFont(ofSize: 13, weight: .medium)
        ]).width + 4
        if !lockIconView.isHidden {
            bottomW += 16
        }

        let rightExtra: CGFloat
        if !refineButton.isHidden {
            rightExtra = Self.refineButtonW + 10
        } else if !waveformView.isHidden {
            rightExtra = Self.waveformW + 10
        } else {
            rightExtra = 0
        }

        return leftArea + max(topW, bottomW) + rightExtra + Self.rightPad
    }

    private func renderContent() {
        switch currentMode {
        case .recording:
            if let override = customStatusOverride, !override.isEmpty, metadata.elapsedClock == "00:00" {
                statusLabel.stringValue = override
            } else {
                statusLabel.stringValue = metadata.elapsedClock
            }
            statusLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            statusLabel.textColor = .labelColor

            modeBadgeLabel.isHidden = false
            modeBadgeLabel.configure(
                text: L10n.tr(metadata.isHandsFreeLocked ? "floating.badge.handsfree" : "floating.badge.hold"),
                tint: metadata.isHandsFreeLocked ? .systemRed : .secondaryLabelColor,
                emphasized: metadata.isHandsFreeLocked
            )

            if let app = metadata.targetAppName, !app.isEmpty {
                targetAppLabel.isHidden = false
                targetAppLabel.stringValue = "→ \(app)"
            } else {
                targetAppLabel.isHidden = true
            }

            pipelineView.isHidden = true
            charBadgeLabel.isHidden = true

            if !rawTranscriptText.isEmpty {
                lockIconView.isHidden = true
                textLabel.font = .systemFont(ofSize: 13, weight: .medium)
                textLabel.textColor = .labelColor
                textLabel.stringValue = rawTranscriptText
            } else {
                configurePrivacySubtitle(includeEscHint: true)
            }

        case .finalizing:
            statusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            statusLabel.textColor = .labelColor
            statusLabel.stringValue = L10n.tr("floating.status.transcribing")
            modeBadgeLabel.isHidden = true
            targetAppLabel.isHidden = true
            charBadgeLabel.isHidden = true

            pipelineView.isHidden = false
            pipelineView.configure(activeStage: 1, includeAIStage: metadata.usesAIStage)

            if !rawTranscriptText.isEmpty {
                lockIconView.isHidden = true
                textLabel.font = .systemFont(ofSize: 13, weight: .medium)
                textLabel.textColor = .labelColor
                textLabel.stringValue = rawTranscriptText
            } else {
                lockIconView.isHidden = true
                textLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                textLabel.textColor = .secondaryLabelColor
                textLabel.stringValue = L10n.tr("floating.text.recognizing")
            }

        case .refining:
            statusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            statusLabel.textColor = .labelColor
            statusLabel.stringValue = L10n.tr("floating.status.refining")
            modeBadgeLabel.isHidden = true
            targetAppLabel.isHidden = true

            pipelineView.isHidden = false
            pipelineView.configure(activeStage: 2, includeAIStage: true)

            if metadata.characterCount > 0 {
                charBadgeLabel.isHidden = false
                charBadgeLabel.configure(
                    text: L10n.fmt("floating.meta.char_count", metadata.characterCount),
                    tint: .systemPurple,
                    emphasized: true
                )
            } else {
                charBadgeLabel.isHidden = true
            }

            lockIconView.isHidden = true
            textLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            textLabel.textColor = .labelColor
            textLabel.stringValue = rawTranscriptText.isEmpty ? L10n.tr("floating.text.refining_detail") : rawTranscriptText

        case .delivered:
            statusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            statusLabel.textColor = .systemGreen
            let charText = L10n.fmt("floating.meta.char_count", max(1, metadata.characterCount))
            let secText = String(format: "%.1fs", max(0.1, metadata.elapsedSeconds ?? 0.5))
            if let app = metadata.targetAppName, !app.isEmpty {
                statusLabel.stringValue = L10n.fmt("floating.delivered.summary", app, charText, secText)
            } else {
                statusLabel.stringValue = L10n.fmt("floating.delivered.summary_no_app", charText, secText)
            }
            modeBadgeLabel.isHidden = true
            targetAppLabel.isHidden = true
            pipelineView.isHidden = true
            charBadgeLabel.isHidden = true
            configurePrivacySubtitle(includeEscHint: false)

        case .result:
            statusLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = L10n.tr("floating.status.done")
            modeBadgeLabel.isHidden = true
            targetAppLabel.isHidden = true
            pipelineView.isHidden = true
            charBadgeLabel.isHidden = true
            lockIconView.isHidden = true
            textLabel.font = .systemFont(ofSize: 13, weight: .medium)
            textLabel.textColor = .labelColor
            textLabel.stringValue = rawTranscriptText

        case .notice:
            statusLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = customStatusOverride ?? L10n.tr("common.app_name")
            modeBadgeLabel.isHidden = true
            targetAppLabel.isHidden = true
            pipelineView.isHidden = true
            charBadgeLabel.isHidden = true
            lockIconView.isHidden = true
            textLabel.font = .systemFont(ofSize: 13, weight: .medium)
            textLabel.textColor = .labelColor
            textLabel.stringValue = rawTranscriptText
        }

        layoutContent()
    }

    private func configurePrivacySubtitle(includeEscHint: Bool) {
        lockIconView.isHidden = false
        let symbolName = metadata.isLocalPrivate ? "lock.fill" : "cloud.fill"
        lockIconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        lockIconView.contentTintColor = metadata.isLocalPrivate ? .systemGreen : .systemBlue

        var parts = [metadata.engineBadge]
        if !metadata.languageLabel.isEmpty {
            parts.append(metadata.languageLabel)
        }
        if !metadata.styleLabel.isEmpty {
            parts.append(metadata.styleLabel)
        }
        if includeEscHint {
            parts.append(L10n.tr("floating.hint.esc_cancel"))
        }

        textLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        textLabel.textColor = .secondaryLabelColor
        textLabel.stringValue = parts.joined(separator: " · ")
    }

    func reset() {
        rawTranscriptText = ""
        customStatusOverride = nil
        textLabel.stringValue = ""
        statusLabel.stringValue = ""
        orbView.stopAnimating()
        shimmerView.stopAnimating()
        borderGlowView.stopAnimating()
        pipelineView.stopAnimating()
        waveformView.stopAnimating()
        waveformView.isHidden = true
        waveformView.updateLevel(0)
        refineButton.isHidden = true
        modeBadgeLabel.isHidden = true
        targetAppLabel.isHidden = true
        pipelineView.isHidden = true
        charBadgeLabel.isHidden = true
        lockIconView.isHidden = true
        layoutContent()
    }

    func stopAnimating() {
        orbView.stopAnimating()
        shimmerView.stopAnimating()
        borderGlowView.stopAnimating()
        pipelineView.stopAnimating()
        waveformView.stopAnimating()
    }

    @objc private func refineButtonTapped() {
        onRefineClicked?()
    }
}

// MARK: - AnimatedGlowBorderView

private class AnimatedGlowBorderView: NSView {
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CAShapeLayer()
    private var currentMode: FloatingPanelMode = .notice

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradientLayer.type = .axial
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)

        maskLayer.fillColor = NSColor.clear.cgColor
        maskLayer.strokeColor = NSColor.white.cgColor
        maskLayer.lineWidth = 1.6

        layer?.addSublayer(gradientLayer)
        layer?.mask = maskLayer
        applyColors(for: .notice)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let maxSide = max(bounds.width, bounds.height) * 1.4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.bounds = CGRect(x: 0, y: 0, width: maxSide, height: maxSide)
        gradientLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let inset = bounds.insetBy(dx: 0.8, dy: 0.8)
        maskLayer.frame = bounds
        maskLayer.path = CGPath(
            roundedRect: inset,
            cornerWidth: FloatingPanel.cornerRadius - 0.8,
            cornerHeight: FloatingPanel.cornerRadius - 0.8,
            transform: nil
        )
        CATransaction.commit()
    }

    func setMode(_ mode: FloatingPanelMode) {
        currentMode = mode
        applyColors(for: mode)
        updateRotation(for: mode)
    }

    func updateAudioLevel(_ level: Float) {
        guard currentMode == .recording else { return }
        let clamped = min(1.0, max(0.0, CGFloat(level)))
        gradientLayer.opacity = Float(0.55 + clamped * 0.42)
    }

    func refreshAppearance() {
        applyColors(for: currentMode)
    }

    func stopAnimating() {
        gradientLayer.removeAnimation(forKey: "spin")
    }

    private func applyColors(for mode: FloatingPanelMode) {
        switch mode {
        case .recording:
            gradientLayer.colors = [
                NSColor.systemRed.withAlphaComponent(0.85).cgColor,
                NSColor.systemOrange.withAlphaComponent(0.75).cgColor,
                NSColor.systemPink.withAlphaComponent(0.85).cgColor,
            ]
            gradientLayer.opacity = 0.72
        case .finalizing:
            gradientLayer.colors = [
                NSColor.systemTeal.withAlphaComponent(0.88).cgColor,
                NSColor.systemCyan.withAlphaComponent(0.92).cgColor,
                NSColor.systemBlue.withAlphaComponent(0.75).cgColor,
            ]
            gradientLayer.opacity = 0.88
        case .refining:
            gradientLayer.colors = [
                NSColor.systemPurple.withAlphaComponent(0.95).cgColor,
                NSColor.systemIndigo.withAlphaComponent(0.90).cgColor,
                NSColor.systemCyan.withAlphaComponent(0.92).cgColor,
                NSColor.systemPink.withAlphaComponent(0.88).cgColor,
            ]
            gradientLayer.opacity = 0.92
        case .delivered, .result:
            gradientLayer.colors = [
                NSColor.systemGreen.withAlphaComponent(0.85).cgColor,
                NSColor.systemMint.withAlphaComponent(0.75).cgColor,
            ]
            gradientLayer.opacity = 0.78
        case .notice:
            gradientLayer.colors = [
                NSColor.separatorColor.withAlphaComponent(0.55).cgColor,
                NSColor.separatorColor.withAlphaComponent(0.35).cgColor,
            ]
            gradientLayer.opacity = 0.65
        }
    }

    private func updateRotation(for mode: FloatingPanelMode) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduceMotion, (mode == .finalizing || mode == .refining) else {
            gradientLayer.removeAnimation(forKey: "spin")
            return
        }
        let duration: CFTimeInterval = mode == .refining ? 2.4 : 3.2
        if gradientLayer.animation(forKey: "spin") == nil {
            let rot = CABasicAnimation(keyPath: "transform.rotation.z")
            rot.fromValue = 0
            rot.toValue = Double.pi * 2
            rot.duration = duration
            rot.repeatCount = .infinity
            rot.isRemovedOnCompletion = false
            gradientLayer.add(rot, forKey: "spin")
        }
    }
}

// MARK: - ShimmerSweepView

private class ShimmerSweepView: NSView {
    private let beamLayer = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        beamLayer.startPoint = CGPoint(x: 0, y: 0.5)
        beamLayer.endPoint = CGPoint(x: 1, y: 0.5)
        beamLayer.locations = [0, 0.5, 1]
        beamLayer.isHidden = true
        layer?.addSublayer(beamLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        beamLayer.frame = CGRect(x: -bounds.width * 0.4, y: 0, width: bounds.width * 0.45, height: bounds.height)
    }

    func setMode(_ mode: FloatingPanelMode) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduceMotion, (mode == .finalizing || mode == .refining) else {
            stopAnimating()
            return
        }
        let tint: NSColor = mode == .refining ? .systemPurple : .systemCyan
        beamLayer.colors = [
            NSColor.clear.cgColor,
            tint.withAlphaComponent(0.14).cgColor,
            NSColor.clear.cgColor,
        ]
        beamLayer.isHidden = false
        beamLayer.removeAnimation(forKey: "sweep")

        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -bounds.width * 0.25
        anim.toValue = bounds.width * 1.25
        anim.duration = mode == .refining ? 1.35 : 1.7
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isRemovedOnCompletion = false
        beamLayer.add(anim, forKey: "sweep")
    }

    func stopAnimating() {
        beamLayer.removeAnimation(forKey: "sweep")
        beamLayer.isHidden = true
    }
}

// MARK: - AcousticOrbView

private class AcousticOrbView: NSView {
    private let rippleLayer = CALayer()
    private let lockRingLayer = CAShapeLayer()
    private let orbitLayer = CAShapeLayer()
    private let coreLayer = CAGradientLayer()
    private let symbolView = NSImageView()
    private var currentMode: FloatingPanelMode = .notice

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        rippleLayer.backgroundColor = NSColor.systemRed.withAlphaComponent(0.28).cgColor
        rippleLayer.opacity = 0
        layer?.addSublayer(rippleLayer)

        lockRingLayer.fillColor = NSColor.clear.cgColor
        lockRingLayer.strokeColor = NSColor.systemOrange.withAlphaComponent(0.95).cgColor
        lockRingLayer.lineWidth = 2.0
        lockRingLayer.isHidden = true
        layer?.addSublayer(lockRingLayer)

        orbitLayer.fillColor = NSColor.clear.cgColor
        orbitLayer.strokeColor = NSColor.systemCyan.cgColor
        orbitLayer.lineWidth = 2.2
        orbitLayer.lineCap = .round
        orbitLayer.strokeStart = 0
        orbitLayer.strokeEnd = 0.68
        orbitLayer.isHidden = true
        layer?.addSublayer(orbitLayer)

        coreLayer.startPoint = CGPoint(x: 0, y: 1)
        coreLayer.endPoint = CGPoint(x: 1, y: 0)
        layer?.addSublayer(coreLayer)

        symbolView.imageScaling = .scaleProportionallyDown
        symbolView.contentTintColor = .white
        addSubview(symbolView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        rippleLayer.bounds = bounds
        rippleLayer.position = center
        rippleLayer.cornerRadius = bounds.width / 2

        lockRingLayer.bounds = bounds
        lockRingLayer.position = center
        lockRingLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)

        orbitLayer.bounds = bounds
        orbitLayer.position = center
        orbitLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: 2.0, dy: 2.0), transform: nil)

        let coreBounds = bounds.insetBy(dx: 5.5, dy: 5.5)
        coreLayer.bounds = CGRect(origin: .zero, size: coreBounds.size)
        coreLayer.position = center
        coreLayer.cornerRadius = coreBounds.width / 2

        symbolView.frame = bounds.insetBy(dx: 9, dy: 9)
        CATransaction.commit()
    }

    func setMode(_ mode: FloatingPanelMode, handsFreeLocked: Bool) {
        currentMode = mode
        orbitLayer.removeAnimation(forKey: "orbit")
        coreLayer.removeAnimation(forKey: "breathe")

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        switch mode {
        case .recording:
            orbitLayer.isHidden = true
            lockRingLayer.isHidden = !handsFreeLocked
            rippleLayer.opacity = 0.65
            coreLayer.colors = [NSColor.systemRed.cgColor, NSColor.systemOrange.cgColor]
            symbolView.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
            symbolView.contentTintColor = .white

        case .finalizing:
            lockRingLayer.isHidden = true
            rippleLayer.opacity = 0
            orbitLayer.isHidden = false
            orbitLayer.strokeColor = NSColor.systemCyan.cgColor
            coreLayer.colors = [NSColor.systemTeal.cgColor, NSColor.systemBlue.cgColor]
            symbolView.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
            symbolView.contentTintColor = .white
            if !reduceMotion {
                let rot = CABasicAnimation(keyPath: "transform.rotation.z")
                rot.fromValue = 0
                rot.toValue = Double.pi * 2
                rot.duration = 1.05
                rot.repeatCount = .infinity
                rot.isRemovedOnCompletion = false
                orbitLayer.add(rot, forKey: "orbit")
            }

        case .refining:
            lockRingLayer.isHidden = true
            rippleLayer.opacity = 0
            orbitLayer.isHidden = false
            orbitLayer.strokeColor = NSColor.systemPurple.cgColor
            coreLayer.colors = [NSColor.systemPurple.cgColor, NSColor.systemIndigo.cgColor]
            symbolView.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            symbolView.contentTintColor = .white
            if !reduceMotion {
                let rot = CABasicAnimation(keyPath: "transform.rotation.z")
                rot.fromValue = 0
                rot.toValue = Double.pi * 2
                rot.duration = 1.5
                rot.repeatCount = .infinity
                rot.isRemovedOnCompletion = false
                orbitLayer.add(rot, forKey: "orbit")

                let pulse = CABasicAnimation(keyPath: "transform.scale")
                pulse.fromValue = 0.94
                pulse.toValue = 1.08
                pulse.duration = 0.85
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.isRemovedOnCompletion = false
                coreLayer.add(pulse, forKey: "breathe")
            }

        case .delivered:
            lockRingLayer.isHidden = true
            orbitLayer.isHidden = true
            rippleLayer.opacity = 0
            coreLayer.colors = [NSColor.systemGreen.cgColor, NSColor.systemMint.cgColor]
            symbolView.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
            symbolView.contentTintColor = .white
            if !reduceMotion {
                let pop = CAKeyframeAnimation(keyPath: "transform.scale")
                pop.values = [0.7, 1.15, 1.0]
                pop.duration = 0.24
                coreLayer.add(pop, forKey: "pop")
            }

        case .result:
            lockRingLayer.isHidden = true
            orbitLayer.isHidden = true
            rippleLayer.opacity = 0
            coreLayer.colors = [NSColor.controlAccentColor.cgColor, NSColor.systemBlue.cgColor]
            symbolView.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            symbolView.contentTintColor = .white

        case .notice:
            lockRingLayer.isHidden = true
            orbitLayer.isHidden = true
            rippleLayer.opacity = 0
            coreLayer.colors = [NSColor.secondaryLabelColor.withAlphaComponent(0.6).cgColor, NSColor.tertiaryLabelColor.cgColor]
            symbolView.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
            symbolView.contentTintColor = .white
        }
    }

    func setHandsFreeLocked(_ locked: Bool) {
        guard currentMode == .recording else { return }
        lockRingLayer.isHidden = !locked
    }

    func playLockBurst() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let ringScale = CAKeyframeAnimation(keyPath: "transform.scale")
        ringScale.values = [1.45, 0.95, 1.0]
        ringScale.duration = 0.26
        lockRingLayer.add(ringScale, forKey: "lockBurst")
    }

    func updateLevel(_ level: Float) {
        guard currentMode == .recording else { return }
        let clamped = min(1.0, max(0.0, CGFloat(level)))
        let rippleScale = 1.0 + clamped * 0.55
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        rippleLayer.transform = CATransform3DMakeScale(rippleScale, rippleScale, 1)
        rippleLayer.opacity = Float(0.25 + clamped * 0.65)
        CATransaction.commit()
    }

    func stopAnimating() {
        orbitLayer.removeAnimation(forKey: "orbit")
        coreLayer.removeAnimation(forKey: "breathe")
        rippleLayer.opacity = 0
    }
}

// MARK: - PillBadgeLabel

private class PillBadgeLabel: NSTextField {
    private var tint: NSColor = .secondaryLabelColor
    private var emphasized = false

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        alignment = .center
        font = .systemFont(ofSize: 10.5, weight: .semibold)
        wantsLayer = true
        layer?.cornerRadius = 7
    }

    required init?(coder: NSCoder) { fatalError() }

    var intrinsicWidth: CGFloat {
        let w = (stringValue as NSString).size(withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        ]).width
        return ceil(w) + 14
    }

    func configure(text: String, tint: NSColor, emphasized: Bool) {
        self.stringValue = text
        self.tint = tint
        self.emphasized = emphasized
        refreshAppearance()
    }

    func refreshAppearance() {
        textColor = emphasized ? tint : .secondaryLabelColor
        layer?.backgroundColor = tint.withAlphaComponent(emphasized ? 0.16 : 0.12).cgColor
    }

    func pulseAccent() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.4, 1.0, 0.75, 1.0]
        fade.duration = 0.28
        layer?.add(fade, forKey: "pulse")
    }
}

// MARK: - PipelineProgressView

private class PipelineProgressView: NSView {
    private let stageLabels: [NSTextField] = [
        NSTextField(labelWithString: ""),
        NSTextField(labelWithString: ""),
        NSTextField(labelWithString: ""),
    ]
    private let dotLayers: [CALayer] = [CALayer(), CALayer(), CALayer()]
    private let connectors: [CALayer] = [CALayer(), CALayer()]
    private var includeAI = true
    private var activeIndex = 1

    var preferredWidth: CGFloat {
        let count = includeAI ? 3 : 2
        var total: CGFloat = 0
        for i in 0..<count {
            let textW = (stageLabels[i].stringValue as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
            ]).width
            total += 8 + ceil(textW) + (i < count - 1 ? 14 : 0)
        }
        return max(88, total + 4)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for connector in connectors {
            connector.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
            layer?.addSublayer(connector)
        }
        for i in 0..<3 {
            dotLayers[i].cornerRadius = 3
            layer?.addSublayer(dotLayers[i])

            stageLabels[i].font = .systemFont(ofSize: 10.5, weight: .medium)
            stageLabels[i].lineBreakMode = .byClipping
            addSubview(stageLabels[i])
        }
        reloadLocalizedTitles()
    }

    required init?(coder: NSCoder) { fatalError() }

    func reloadLocalizedTitles() {
        stageLabels[0].stringValue = L10n.tr("floating.stage.record")
        stageLabels[1].stringValue = L10n.tr("floating.stage.transcribe")
        stageLabels[2].stringValue = L10n.tr("floating.stage.refine")
        needsLayout = true
    }

    func configure(activeStage: Int, includeAIStage: Bool) {
        activeIndex = activeStage
        includeAI = includeAIStage
        stageLabels[2].isHidden = !includeAIStage
        dotLayers[2].isHidden = !includeAIStage
        connectors[1].isHidden = !includeAIStage

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for i in 0..<3 {
            dotLayers[i].removeAnimation(forKey: "dotPulse")
            if i < activeStage {
                dotLayers[i].backgroundColor = NSColor.systemGreen.cgColor
                stageLabels[i].textColor = .secondaryLabelColor
            } else if i == activeStage {
                let activeColor: NSColor = activeStage == 2 ? .systemPurple : .systemCyan
                dotLayers[i].backgroundColor = activeColor.cgColor
                stageLabels[i].textColor = .labelColor
                if !reduceMotion {
                    let pulse = CABasicAnimation(keyPath: "opacity")
                    pulse.fromValue = 0.45
                    pulse.toValue = 1.0
                    pulse.duration = 0.65
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    pulse.isRemovedOnCompletion = false
                    dotLayers[i].add(pulse, forKey: "dotPulse")
                }
            } else {
                dotLayers[i].backgroundColor = NSColor.tertiaryLabelColor.withAlphaComponent(0.45).cgColor
                stageLabels[i].textColor = .tertiaryLabelColor
            }
        }
        connectors[0].backgroundColor = (activeStage >= 1 ? NSColor.systemGreen : NSColor.separatorColor).withAlphaComponent(0.6).cgColor
        connectors[1].backgroundColor = (activeStage >= 2 ? NSColor.systemCyan : NSColor.separatorColor).withAlphaComponent(0.6).cgColor
        layout()
    }

    override func layout() {
        super.layout()
        let count = includeAI ? 3 : 2
        var x: CGFloat = 0
        let midY = bounds.midY
        for i in 0..<count {
            dotLayers[i].frame = CGRect(x: x, y: midY - 3, width: 6, height: 6)
            x += 8
            let textW = ceil((stageLabels[i].stringValue as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
            ]).width) + 2
            stageLabels[i].frame = NSRect(x: x, y: midY - 7, width: textW, height: 14)
            x += textW
            if i < count - 1 {
                x += 3
                connectors[i].frame = CGRect(x: x, y: midY - 0.5, width: 8, height: 1)
                x += 11
            }
        }
    }

    func stopAnimating() {
        for dot in dotLayers {
            dot.removeAnimation(forKey: "dotPulse")
        }
    }
}

// MARK: - LiquidWaveformView

private class LiquidWaveformView: NSView {

    private var level: CGFloat = 0
    private var barLevels: [CGFloat]
    private var phases: [CGFloat]
    private var animTimer: Timer?
    private var idleBreathPhase: CGFloat = 0

    private let barCount = 15
    private let barWidth: CGFloat = 3.0
    private let barGap: CGFloat = 3.5
    private let minBarHeight: CGFloat = 3.5
    private var maxBarHeight: CGFloat { max(minBarHeight + 2, bounds.height * 0.88) }

    override init(frame: NSRect) {
        barLevels = Array(repeating: 0, count: 15)
        phases = (0..<15).map { CGFloat($0) * 0.42 }
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        animTimer?.invalidate()
    }

    func updateLevel(_ level: Float) {
        self.level = min(1.0, max(0.0, CGFloat(level)))
    }

    func startAnimating() {
        guard animTimer == nil else { return }
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func stopAnimating() {
        animTimer?.invalidate()
        animTimer = nil
        level = 0
        barLevels = Array(repeating: 0, count: barCount)
        needsDisplay = true
    }

    private func tick() {
        idleBreathPhase += 0.08
        let center = CGFloat(barCount - 1) / 2.0

        for i in 0..<barCount {
            phases[i] += 0.14 + (CGFloat(i % 3) * 0.02)
            let dist = abs(CGFloat(i) - center) / center
            // Smooth center-weighted bell envelope gives organic human voice silhouette.
            let bell = max(0.28, cos(dist * .pi * 0.44))
            let harmonic = sin(phases[i]) * 0.32 + 0.68
            let quietRipple = (sin(idleBreathPhase + CGFloat(i) * 0.45) * 0.5 + 0.5) * 0.09
            let target = min(1.0, max(quietRipple, level * bell * harmonic))

            let rate: CGFloat = target > barLevels[i] ? 0.38 : (0.11 + dist * 0.04)
            barLevels[i] += (target - barLevels[i]) * rate
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap
        let startX = (bounds.width - totalW) / 2
        let midY = bounds.height / 2

        let clipPath = CGMutablePath()
        for i in 0..<barCount {
            let amp = barLevels[i]
            let barH = (maxBarHeight - minBarHeight) * amp + minBarHeight
            let x = startX + CGFloat(i) * (barWidth + barGap)
            let rect = CGRect(x: x, y: midY - barH / 2, width: barWidth, height: barH)
            clipPath.addRoundedRect(in: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2)
        }

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        let colors = [
            NSColor.systemRed.cgColor,
            NSColor.systemOrange.cgColor,
            NSColor.systemPink.cgColor,
            NSColor.systemPurple.cgColor,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.35, 0.72, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: startX, y: midY),
                end: CGPoint(x: startX + totalW, y: midY),
                options: []
            )
        }
        ctx.restoreGState()
    }
}
