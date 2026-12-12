import Cocoa
import QuartzCore

// MARK: - Mode

enum FloatingPanelMode {
    case recording
    case finalizing
    case refining
    case result
    case notice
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

    static let panelHeight: CGFloat = 64
    static let cornerRadius: CGFloat = 20
    private static let minWidth: CGFloat = 300
    private static let maxWidth: CGFloat = 580
    /// Distance from the visible screen bottom edge. Chosen to sit above the macOS Dock
    /// and any persistent system UI (typically 50–75pt) while staying visually distinct.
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
        positionPanel(width: width)
        panel.orderFrontRegardless()

        let targetFrame = centeredFrame(width: width)
        if shouldReduceMotion {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            return
        }

        panel.alphaValue = 0
        panel.setFrame(panel.frame.insetBy(dx: 16, dy: 6), display: false)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.30
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1.0) // spring
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    func hide() {
        visibilityGeneration += 1
        let generation = visibilityGeneration
        contentView.stopAnimating()

        if shouldReduceMotion {
            panel.alphaValue = 0
            panel.orderOut(nil)
            contentView.reset()
            return
        }

        let shrunkFrame = panel.frame.insetBy(dx: 16, dy: 6)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 0
            panel.animator().setFrame(shrunkFrame, display: true)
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
        adjustWidth(for: text)
    }

    func updateStatus(_ status: String) {
        contentView.updateStatus(status)
        adjustWidth(for: contentView.currentText)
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
        adjustWidth(for: contentView.currentText)
    }

    func reloadLocalizedUI() {
        contentView.reloadLocalizedUI()
        adjustWidth(for: contentView.currentText)
    }

    // MARK: - Layout

    private func adjustWidth(for text: String) {
        let textWidth = contentView.preferredTextWidth(for: text)
        // Left side: padding(16) + indicator area(28) + gap(8) = 52
        let leftArea: CGFloat = 52
        // Right side extras
        let rightExtra: CGFloat
        if contentView.isActionButtonVisible {
            rightExtra = 100   // refineButtonW(92) + gap(8)
        } else if contentView.isWaveformVisible {
            rightExtra = 68   // waveform(60) + gap(8)
        } else {
            rightExtra = 0
        }
        let totalWidth = leftArea + textWidth + 16 + rightExtra
        let clampedWidth = min(Self.maxWidth, max(Self.minWidth, totalWidth))
        preferredWidth = clampedWidth
        let newFrame = centeredFrame(width: clampedWidth)

        if shouldReduceMotion {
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

    private func positionPanel(width: CGFloat) {
        panel.setFrame(centeredFrame(width: width), display: false)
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
    private let pulsingDot: PulsingDotView
    private let spinner: NSProgressIndicator
    private let waveformView: WaveformView
    private let statusLabel: NSTextField
    private let textLabel: NSTextField
    private let refineButton: NSButton

    var onRefineClicked: (() -> Void)?
    var isActionButtonVisible: Bool { !refineButton.isHidden }
    var isWaveformVisible: Bool { !waveformView.isHidden }
    var currentText: String { textLabel.stringValue }

    // Layout constants
    private static let leftPad: CGFloat = 16
    private static let indicatorW: CGFloat = 28
    private static let indicatorGap: CGFloat = 8
    private static let waveformW: CGFloat = 60
    private static let rightPad: CGFloat = 16
    private var currentMode: FloatingPanelMode = .recording
    private static let refineButtonW: CGFloat = 92

    override init(frame: NSRect) {
        let h = frame.height

        // Frosted glass background — fills bounds, clipped to pill shape
        vfxBackground = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        vfxBackground.material = .hudWindow
        vfxBackground.blendingMode = .withinWindow
        vfxBackground.state = .active
        vfxBackground.wantsLayer = true
        vfxBackground.layer?.cornerRadius = FloatingPanel.cornerRadius
        vfxBackground.layer?.masksToBounds = true

        // Red pulsing dot — recording indicator
        let dotSize: CGFloat = 10
        pulsingDot = PulsingDotView(frame: NSRect(
            x: Self.leftPad + (Self.indicatorW - dotSize) / 2,
            y: (h - dotSize) / 2,
            width: dotSize, height: dotSize
        ))
        pulsingDot.isHidden = true

        // Spinner — processing indicator
        let spinSize: CGFloat = 16
        spinner = NSProgressIndicator(frame: NSRect(
            x: Self.leftPad + (Self.indicatorW - spinSize) / 2,
            y: (h - spinSize) / 2,
            width: spinSize, height: spinSize
        ))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        // Waveform — audio visualization (right side, recording mode)
        waveformView = WaveformView(frame: NSRect(
            x: frame.width - Self.rightPad - Self.waveformW,
            y: (h - 32) / 2,
            width: Self.waveformW, height: 32
        ))
        waveformView.isHidden = true

        // Phase label makes asynchronous states understandable at a glance.
        let textX = Self.leftPad + Self.indicatorW + Self.indicatorGap
        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.frame = NSRect(x: textX, y: h / 2 + 4, width: max(0, frame.width - textX - Self.rightPad), height: 14)

        // Main text label
        textLabel = NSTextField(labelWithString: "")
        textLabel.font = .systemFont(ofSize: 13, weight: .medium)
        textLabel.textColor = .labelColor
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.frame = NSRect(x: textX, y: h / 2 - 19, width: max(0, frame.width - textX - Self.rightPad), height: 20)

        // AI refine button (result mode)
        refineButton = NSButton(frame: NSRect(
            x: frame.width - Self.rightPad - Self.refineButtonW,
            y: (h - 26) / 2,
            width: Self.refineButtonW, height: 26
        ))
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.font = .systemFont(ofSize: 12, weight: .medium)
        refineButton.isBordered = false
        refineButton.wantsLayer = true
        refineButton.contentTintColor = .controlAccentColor
        refineButton.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        refineButton.layer?.cornerRadius = 10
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
        addSubview(pulsingDot)
        addSubview(spinner)
        addSubview(waveformView)
        addSubview(statusLabel)
        addSubview(textLabel)
        addSubview(refineButton)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            refineButton.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        let w = bounds.width
        let h = bounds.height
        let midY = h / 2

        vfxBackground.frame = bounds

        let dotSize: CGFloat = 10
        pulsingDot.frame = NSRect(
            x: Self.leftPad + (Self.indicatorW - dotSize) / 2,
            y: midY - dotSize / 2,
            width: dotSize, height: dotSize
        )

        let spinSize: CGFloat = 16
        spinner.frame = NSRect(
            x: Self.leftPad + (Self.indicatorW - spinSize) / 2,
            y: midY - spinSize / 2,
            width: spinSize, height: spinSize
        )

        waveformView.frame = NSRect(
            x: w - Self.rightPad - Self.waveformW,
            y: (h - 32) / 2,
            width: Self.waveformW, height: 32
        )

        refineButton.frame = NSRect(
            x: w - Self.rightPad - Self.refineButtonW,
            y: (h - 26) / 2,
            width: Self.refineButtonW, height: 26
        )

        let rightExtra: CGFloat
        if !refineButton.isHidden {
            rightExtra = Self.refineButtonW + 8
        } else if !waveformView.isHidden {
            rightExtra = Self.waveformW + 8
        } else {
            rightExtra = 0
        }
        let textX = Self.leftPad + Self.indicatorW + Self.indicatorGap
        statusLabel.frame = NSRect(
            x: textX, y: h / 2 + 4,
            width: max(0, w - textX - Self.rightPad - rightExtra),
            height: 14
        )
        textLabel.frame = NSRect(
            x: textX, y: h / 2 - 19,
            width: max(0, w - textX - Self.rightPad - rightExtra),
            height: 20
        )
    }

    // MARK: - Update

    func updateLevel(_ level: Float) {
        waveformView.updateLevel(level)
    }

    func updateText(_ text: String) {
        textLabel.stringValue = text
    }

    func preferredTextWidth(for text: String) -> CGFloat {
        let mainWidth = (text as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium)
        ]).width
        let statusWidth = (statusLabel.stringValue as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium)
        ]).width
        return max(mainWidth, statusWidth)
    }

    func setMode(_ mode: FloatingPanelMode) {
        currentMode = mode
        switch mode {
        case .recording:
            pulsingDot.isHidden = false
            pulsingDot.startPulsing()
            spinner.stopAnimation(nil)
            waveformView.isHidden = false
            waveformView.startAnimating()
            textLabel.isHidden = false
            statusLabel.stringValue = L10n.tr("floating.status.listening")
            refineButton.isHidden = true

        case .finalizing:
            pulsingDot.stopPulsing()
            pulsingDot.isHidden = true
            spinner.startAnimation(nil)
            waveformView.stopAnimating()
            waveformView.isHidden = true
            textLabel.isHidden = false
            statusLabel.stringValue = L10n.tr("floating.status.transcribing")
            if textLabel.stringValue.isEmpty {
                textLabel.stringValue = L10n.tr("floating.text.recognizing")
            }
            refineButton.isHidden = true

        case .refining:
            pulsingDot.stopPulsing()
            pulsingDot.isHidden = true
            spinner.startAnimation(nil)
            waveformView.stopAnimating()
            waveformView.isHidden = true
            textLabel.isHidden = false
            statusLabel.stringValue = L10n.tr("floating.status.refining")
            textLabel.stringValue = L10n.tr("floating.text.refining")
            refineButton.isHidden = true

        case .result:
            pulsingDot.stopPulsing()
            pulsingDot.isHidden = true
            spinner.stopAnimation(nil)
            waveformView.stopAnimating()
            waveformView.isHidden = true
            textLabel.isHidden = false
            statusLabel.stringValue = L10n.tr("floating.status.done")
            refineButton.isHidden = false

        case .notice:
            pulsingDot.stopPulsing()
            pulsingDot.isHidden = true
            spinner.stopAnimation(nil)
            waveformView.stopAnimating()
            waveformView.isHidden = true
            textLabel.isHidden = false
            statusLabel.stringValue = L10n.tr("common.app_name")
            refineButton.isHidden = true
        }
        resizeSubviews(withOldSize: bounds.size)
    }

    func reloadLocalizedUI() {
        refineButton.title = L10n.tr("floating.button.ai_refine")
        refineButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: L10n.tr("floating.button.ai_refine.accessibility"))
        refineButton.toolTip = L10n.tr("floating.button.ai_refine.tooltip")
        refineButton.setAccessibilityLabel(L10n.tr("floating.button.ai_refine.accessibility"))
        switch currentMode {
        case .recording:
            statusLabel.stringValue = L10n.tr("floating.status.listening")
        case .finalizing:
            statusLabel.stringValue = L10n.tr("floating.status.transcribing")
        case .refining:
            statusLabel.stringValue = L10n.tr("floating.status.refining")
            textLabel.stringValue = L10n.tr("floating.text.refining")
        case .result:
            statusLabel.stringValue = L10n.tr("floating.status.done")
        case .notice:
            statusLabel.stringValue = L10n.tr("common.app_name")
        }
        resizeSubviews(withOldSize: bounds.size)
    }

    func updateStatus(_ status: String) {
        statusLabel.stringValue = status
        resizeSubviews(withOldSize: bounds.size)
    }

    func reset() {
        textLabel.stringValue = ""
        statusLabel.stringValue = ""
        pulsingDot.stopPulsing()
        pulsingDot.isHidden = true
        spinner.stopAnimation(nil)
        waveformView.stopAnimating()
        waveformView.isHidden = true
        waveformView.updateLevel(0)
        refineButton.isHidden = true
        resizeSubviews(withOldSize: bounds.size)
    }

    func stopAnimating() {
        pulsingDot.stopPulsing()
        spinner.stopAnimation(nil)
        waveformView.stopAnimating()
    }

    @objc private func refineButtonTapped() {
        onRefineClicked?()
    }
}

// MARK: - PulsingDotView

private class PulsingDotView: NSView {

    private var pulseLayer: CALayer?
    private var dotLayer: CALayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        pulseLayer?.frame = bounds
        pulseLayer?.cornerRadius = bounds.width / 2
        let dotFrame = bounds.insetBy(dx: 1, dy: 1)
        dotLayer?.frame = dotFrame
        dotLayer?.cornerRadius = dotFrame.width / 2
    }

    private func setupLayers() {
        let pulse = CALayer()
        pulse.frame = bounds
        pulse.cornerRadius = bounds.width / 2
        pulse.backgroundColor = NSColor.systemRed.withAlphaComponent(0.35).cgColor
        pulse.opacity = 0
        layer?.addSublayer(pulse)
        pulseLayer = pulse

        let dot = CALayer()
        let dotFrame = bounds.insetBy(dx: 1, dy: 1)
        dot.frame = dotFrame
        dot.cornerRadius = dotFrame.width / 2
        dot.backgroundColor = NSColor.systemRed.cgColor
        layer?.addSublayer(dot)
        dotLayer = dot
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pulseLayer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.35).cgColor
            dotLayer?.backgroundColor = NSColor.systemRed.cgColor
        }
    }

    func startPulsing() {
        guard pulseLayer?.animation(forKey: "pulse") == nil else { return }

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 2.6

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.8
        opacity.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 1.2
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false

        pulseLayer?.add(group, forKey: "pulse")
    }

    func stopPulsing() {
        pulseLayer?.removeAnimation(forKey: "pulse")
        pulseLayer?.opacity = 0
    }
}

// MARK: - WaveformView

private class WaveformView: NSView {

    private var level: CGFloat = 0
    private var smoothedLevel: CGFloat = 0
    private var phases: [CGFloat]
    private var animTimer: Timer?

    private let barCount = 7
    private let barWidth: CGFloat = 4
    private let barGap: CGFloat = 3
    private let minBarHeight: CGFloat = 4
    private var maxBarHeight: CGFloat { max(minBarHeight + 1, bounds.height * 0.85) }
    /// Radians advanced per animation frame (1/30 s). Controls how fast the wave cycles.
    private let phaseStepRadians: CGFloat = 0.18
    /// Amplitude multiplier for normalising sin() from [-1, 1] to [0, 1].
    private static let waveAmplitude: CGFloat = 0.5
    private static let waveOffset: CGFloat = 0.5

    private static let attackRate: CGFloat = 0.35
    private static let releaseRate: CGFloat = 0.10

    override init(frame: NSRect) {
        phases = (0..<7).map { CGFloat($0) * (.pi / 3.5) }
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        animTimer?.invalidate()
    }

    func updateLevel(_ level: Float) {
        self.level = CGFloat(level)
    }

    func startAnimating() {
        guard animTimer == nil else { return }
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func stopAnimating() {
        animTimer?.invalidate()
        animTimer = nil
        smoothedLevel = 0
        needsDisplay = true
    }

    private func tick() {
        let target = level
        if target > smoothedLevel {
            smoothedLevel += (target - smoothedLevel) * Self.attackRate
        } else {
            smoothedLevel += (target - smoothedLevel) * Self.releaseRate
        }
        for i in 0..<phases.count {
            phases[i] += phaseStepRadians
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap
        let startX = (bounds.width - totalW) / 2
        let midY = bounds.height / 2
        let color = NSColor.controlAccentColor

        for i in 0..<barCount {
            let normalizedWave = sin(phases[i]) * Self.waveAmplitude + Self.waveOffset
            let barH = (maxBarHeight - minBarHeight) * normalizedWave * smoothedLevel + minBarHeight
            let x = startX + CGFloat(i) * (barWidth + barGap)
            let rect = CGRect(x: x, y: midY - barH / 2, width: barWidth, height: barH)

            ctx.setFillColor(color.cgColor)
            let path = CGPath(roundedRect: rect,
                              cornerWidth: barWidth / 2,
                              cornerHeight: barWidth / 2,
                              transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }
    }
}
