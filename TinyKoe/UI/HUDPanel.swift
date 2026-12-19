import AppKit
import QuartzCore

/// Slim, jewel-like jet-black capsule HUD inspired by Typeless:
/// - Compact `120 × 32` pill while listening before speech arrives.
/// - Expands smoothly upward to a trim `340pt` fixed width with 1–3 lines of live ASR text.
/// - Truly voice-reactive waveform: completely calm dots when silent, ripples outward from center with real mic dB.
final class HUDPanel: NSPanel {
    var onCancelClick: (() -> Void)?
    var onConfirmClick: (() -> Void)?

    private static let bottomMargin: CGFloat = 60
    private static let compactWidth: CGFloat = 122
    private static let compactHeight: CGFloat = 34
    private static let expandedWidth: CGFloat = 340
    private static let controlBarHeight: CGFloat = 34
    private static let lineHeight: CGFloat = 19
    private static let maxLines: CGFloat = 3
    private static let maxTextViewportHeight: CGFloat = lineHeight * maxLines // 57pt
    private static let textHorizontalInset: CGFloat = 14
    private static let textTopInset: CGFloat = 10
    private static let textToBarGap: CGFloat = 4

    private enum Mode {
        case listeningCompact
        case listeningText
        case finishing
        case status
    }

    private let backgroundView = CapsuleBackgroundView()
    private let cancelButton = HUDCircleButton(symbol: "xmark", style: .darkCircle)
    private let confirmButton = HUDCircleButton(symbol: "checkmark", style: .whiteCircle)
    private let waveView = VoiceWaveView()
    private let controlBar = NSView()

    private let textContainerView = NSView()
    private let textScrollView = NSScrollView()
    private let textView = NSTextView()
    private let topFadeMask = CAGradientLayer()

    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var statusRow = NSStackView()

    private var textHeightConstraint: NSLayoutConstraint!
    private var mode: Mode = .listeningCompact
    private var dismissTimer: Timer?

    init() {
        let initialRect = NSRect(x: 0, y: 0, width: Self.compactWidth, height: Self.compactHeight)
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = false

        setupViews(frame: initialRect)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func setupViews(frame: NSRect) {
        backgroundView.frame = frame
        backgroundView.autoresizingMask = [.width, .height]
        contentView = backgroundView

        // Slim bottom control bar: [ (×)  |||||||||  (✓) ]
        controlBar.translatesAutoresizingMaskIntoConstraints = false

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.toolTip = "Cancel (Esc)"

        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)
        confirmButton.toolTip = "Finish & paste"

        waveView.translatesAutoresizingMaskIntoConstraints = false

        controlBar.addSubview(cancelButton)
        controlBar.addSubview(waveView)
        controlBar.addSubview(confirmButton)

        // Multi-line scrolling text viewport (above control bar, hidden until speech arrives)
        textContainerView.translatesAutoresizingMaskIntoConstraints = false
        textContainerView.wantsLayer = true
        textContainerView.layer?.masksToBounds = true
        textContainerView.isHidden = true

        textScrollView.translatesAutoresizingMaskIntoConstraints = false
        textScrollView.drawsBackground = false
        textScrollView.borderType = .noBorder
        textScrollView.hasVerticalScroller = false
        textScrollView.hasHorizontalScroller = false
        textScrollView.autohidesScrollers = true
        textScrollView.automaticallyAdjustsContentInsets = false
        textScrollView.contentInsets = NSEdgeInsetsZero

        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.autoresizingMask = [.width]

        textScrollView.documentView = textView
        textContainerView.addSubview(textScrollView)

        topFadeMask.colors = [
            NSColor.clear.cgColor,
            NSColor.black.cgColor,
            NSColor.black.cgColor,
        ]
        topFadeMask.locations = [0.0, 0.25, 1.0]
        topFadeMask.startPoint = CGPoint(x: 0.5, y: 1.0)
        topFadeMask.endPoint = CGPoint(x: 0.5, y: 0.0)

        // Compact high-contrast status toast row
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.imageScaling = .scaleProportionallyDown
        statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.lineBreakMode = .byTruncatingTail
        statusRow = NSStackView(views: [statusIcon, statusLabel])
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        statusRow.isHidden = true

        backgroundView.addSubview(textContainerView)
        backgroundView.addSubview(controlBar)
        backgroundView.addSubview(statusRow)

        textHeightConstraint = textContainerView.heightAnchor.constraint(equalToConstant: Self.lineHeight)

        NSLayoutConstraint.activate([
            controlBar.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            controlBar.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            controlBar.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),
            controlBar.heightAnchor.constraint(equalToConstant: Self.controlBarHeight),

            cancelButton.leadingAnchor.constraint(equalTo: controlBar.leadingAnchor, constant: 5),
            cancelButton.centerYAnchor.constraint(equalTo: controlBar.centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 22),
            cancelButton.heightAnchor.constraint(equalToConstant: 22),

            confirmButton.trailingAnchor.constraint(equalTo: controlBar.trailingAnchor, constant: -5),
            confirmButton.centerYAnchor.constraint(equalTo: controlBar.centerYAnchor),
            confirmButton.widthAnchor.constraint(equalToConstant: 22),
            confirmButton.heightAnchor.constraint(equalToConstant: 22),

            waveView.centerXAnchor.constraint(equalTo: controlBar.centerXAnchor),
            waveView.centerYAnchor.constraint(equalTo: controlBar.centerYAnchor),
            waveView.widthAnchor.constraint(equalToConstant: 48),
            waveView.heightAnchor.constraint(equalToConstant: 24),

            textContainerView.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor, constant: Self.textHorizontalInset),
            textContainerView.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor, constant: -Self.textHorizontalInset),
            textContainerView.bottomAnchor.constraint(equalTo: controlBar.topAnchor, constant: -Self.textToBarGap),
            textHeightConstraint,

            textScrollView.topAnchor.constraint(equalTo: textContainerView.topAnchor),
            textScrollView.leadingAnchor.constraint(equalTo: textContainerView.leadingAnchor),
            textScrollView.trailingAnchor.constraint(equalTo: textContainerView.trailingAnchor),
            textScrollView.bottomAnchor.constraint(equalTo: textContainerView.bottomAnchor),

            statusIcon.widthAnchor.constraint(equalToConstant: 14),
            statusIcon.heightAnchor.constraint(equalToConstant: 14),

            statusRow.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
            statusRow.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor),
            statusRow.leadingAnchor.constraint(greaterThanOrEqualTo: backgroundView.leadingAnchor, constant: 14),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: backgroundView.trailingAnchor, constant: -14),
        ])
    }

    // MARK: - Public API

    func showListening() {
        cancelDismiss()
        statusIcon.removeAllSymbolEffects(animated: false)
        mode = .listeningCompact
        ignoresMouseEvents = false
        statusRow.isHidden = true
        controlBar.isHidden = false
        confirmButton.isEnabled = true
        textContainerView.isHidden = true
        textContainerView.layer?.mask = nil
        textView.string = ""
        waveView.reset()
        waveView.setActive(true)
        layoutPanel(width: Self.compactWidth, height: Self.compactHeight, animated: false)
        orderFrontRegardless()
    }

    func updateLevel(_ level: Float) {
        waveView.pushLevel(level)
    }

    func updateText(_ text: String, animated: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard mode == .listeningCompact || mode == .listeningText else { return }

        let wasCompact = (mode == .listeningCompact)
        mode = .listeningText
        textContainerView.isHidden = false

        let textWidth = Self.expandedWidth - Self.textHorizontalInset * 2
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.lineHeight
        style.maximumLineHeight = Self.lineHeight
        style.lineBreakMode = .byWordWrapping

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style,
        ]
        let attrStr = NSAttributedString(string: trimmed, attributes: attrs)
        textView.textStorage?.setAttributedString(attrStr)

        textView.frame = NSRect(x: 0, y: 0, width: textWidth, height: 10)
        textView.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let usedHeight = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? Self.lineHeight
        let lines = max(1, ceil(usedHeight / Self.lineHeight))
        let visibleLines = min(Self.maxLines, lines)
        let viewportHeight = visibleLines * Self.lineHeight
        let isOverflowing = usedHeight > Self.maxTextViewportHeight + 1

        textHeightConstraint.constant = viewportHeight
        textView.frame = NSRect(x: 0, y: 0, width: textWidth, height: max(viewportHeight, ceil(usedHeight)))

        if isOverflowing {
            topFadeMask.frame = CGRect(x: 0, y: 0, width: textWidth, height: viewportHeight)
            textContainerView.layer?.mask = topFadeMask
        } else {
            textContainerView.layer?.mask = nil
        }

        let targetHeight = Self.textTopInset + viewportHeight + Self.textToBarGap + Self.controlBarHeight
        let shouldAnimate = animated && (wasCompact || abs(frame.height - targetHeight) > 1)
        layoutPanel(width: Self.expandedWidth, height: targetHeight, animated: shouldAnimate)

        if isOverflowing {
            let maxY = max(0, textView.frame.height - viewportHeight)
            textScrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            textScrollView.reflectScrolledClipView(textScrollView.contentView)
        } else {
            textScrollView.contentView.scroll(to: .zero)
            textScrollView.reflectScrolledClipView(textScrollView.contentView)
        }
    }

    func showFinishing() {
        cancelDismiss()
        waveView.setActive(false)
        confirmButton.isEnabled = false
        if textContainerView.isHidden {
            // Nothing recognized yet (always the case for engines without
            // live text, like gpt-transcribe): shrink to a status pill
            // instead of opening an empty text area.
            showStatusSymbol("waveform", color: .white, text: "Transcribing…", duration: nil)
            statusIcon.addSymbolEffect(.pulse, options: .repeating)
            return
        }
        mode = .finishing
        textView.textColor = NSColor.white.withAlphaComponent(0.72)
    }

    /// `partial`: the session ended early (error or dropped connection) and
    /// only the text recognized so far was used.
    func showDone(partial: Bool = false) {
        if partial {
            showStatusSymbol("exclamationmark.circle.fill", color: .systemOrange, text: "Pasted partial result", duration: 2.2)
        } else {
            showStatusSymbol("checkmark.circle.fill", color: .systemGreen, text: "Pasted", duration: 0.9)
        }
    }

    func showCopied(partial: Bool = false) {
        showStatusSymbol(
            "doc.on.clipboard.fill",
            color: partial ? .systemOrange : .white,
            text: partial ? "Copied partial result" : "Copied",
            duration: partial ? 2.2 : 1.4
        )
    }

    func showError(_ message: String) {
        showStatusSymbol("exclamationmark.circle.fill", color: NSColor(red: 1.0, green: 0.36, blue: 0.36, alpha: 1.0), text: message, duration: 2.6)
    }

    func hide() {
        cancelDismiss()
        waveView.setActive(false)
        confirmButton.isEnabled = true
        orderOut(nil)
    }

    // MARK: - Helpers

    /// `duration: nil` keeps the pill up until the next state replaces it.
    private func showStatusSymbol(_ symbol: String, color: NSColor, text: String, duration: TimeInterval?) {
        cancelDismiss()
        statusIcon.removeAllSymbolEffects(animated: false)
        mode = .status
        ignoresMouseEvents = true
        waveView.setActive(false)
        confirmButton.isEnabled = true
        controlBar.isHidden = true
        textContainerView.isHidden = true
        statusRow.isHidden = false

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)?
            .withSymbolConfiguration(config)
        statusIcon.contentTintColor = color
        statusLabel.textColor = .white
        statusLabel.stringValue = text

        let font = statusLabel.font ?? .systemFont(ofSize: 12.5, weight: .medium)
        let textW = (text as NSString).size(withAttributes: [.font: font]).width
        let targetW = min(360, max(112, ceil(textW) + 50))
        layoutPanel(width: targetW, height: 32, animated: isVisible)
        orderFrontRegardless()

        guard let duration else { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            self?.orderOut(nil)
        }
    }

    private func layoutPanel(width: CGFloat, height: CGFloat, animated: Bool) {
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = (screenFrame.midX - width / 2).rounded()
        let y = (screenFrame.minY + Self.bottomMargin).rounded()
        let target = NSRect(x: x, y: y, width: width.rounded(), height: height.rounded())
        backgroundView.cornerRadius = min(18, height / 2)

        if animated && isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().setFrame(target, display: true)
            }
        } else {
            setFrame(target, display: true)
        }
        backgroundView.needsDisplay = true
    }

    private func cancelDismiss() {
        dismissTimer?.invalidate()
        dismissTimer = nil
    }

    @objc private func cancelTapped() {
        onCancelClick?()
    }

    @objc private func confirmTapped() {
        onConfirmClick?()
    }
}

// MARK: - Slim Jet-Black HUD Drawing Components

private final class CapsuleBackgroundView: NSView {
    var cornerRadius: CGFloat = 16

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        NSColor(white: 0.03, alpha: 0.96).setFill()
        path.fill()
        NSColor(white: 0.42, alpha: 0.80).setStroke()
        path.lineWidth = 1.15
        path.stroke()
    }
}

/// Precision 22×22 circular button: `.darkCircle` (left ×) or `.whiteCircle` (right ✓).
private final class HUDCircleButton: NSControl {
    enum Style {
        case darkCircle
        case whiteCircle
    }

    private let iconView = NSImageView()
    private let style: Style
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(symbol: String, style: Style) {
        self.style = style
        super.init(frame: .zero)

        let weight: NSFont.Weight = style == .whiteCircle ? .bold : .medium
        let size: CGFloat = 10.0
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
        iconView.contentTintColor = style == .whiteCircle ? .black : .white

        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let action {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let d = min(bounds.width, bounds.height)
        let circleRect = NSRect(
            x: (bounds.width - d) / 2,
            y: (bounds.height - d) / 2,
            width: d,
            height: d
        )
        switch style {
        case .darkCircle:
            let alpha: CGFloat = isHovered ? 0.34 : 0.22
            NSColor.white.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
        case .whiteCircle:
            let alpha: CGFloat = isEnabled ? (isHovered ? 0.88 : 1.0) : 0.45
            NSColor.white.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
        }
    }
}

/// Truly voice-reactive 9-bar waveform:
/// - Completely still calm dots when silent (zero fake animation)
/// - Real microphone dB samples ripple outward symmetrically from center on every syllable
private final class VoiceWaveView: NSView {
    private let barCount = 9
    private let halfCount = 5 // center + 4 steps outward
    private var incomingLevel: CGFloat = 0
    /// Real amplitude history rippling from center (index 0) to outer bars (index 4).
    private var rippleHistory: [CGFloat] = [0, 0, 0, 0, 0]
    private var displayedBars: [CGFloat] = Array(repeating: 0, count: 9)
    private var timer: Timer?
    private var tickCount = 0
    private var isActive = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func reset() {
        incomingLevel = 0
        rippleHistory = Array(repeating: 0, count: halfCount)
        displayedBars = Array(repeating: 0, count: barCount)
        tickCount = 0
        needsDisplay = true
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            startTimer()
        } else {
            stopTimer()
            incomingLevel = 0
            rippleHistory = Array(repeating: 0, count: halfCount)
            displayedBars = Array(repeating: 0, count: barCount)
            needsDisplay = true
        }
    }

    func pushLevel(_ level: Float) {
        let v = CGFloat(min(max(level, 0), 1))
        if v >= incomingLevel {
            incomingLevel = v
        } else {
            incomingLevel = incomingLevel * 0.30 + v * 0.70
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        tickCount += 1
        // Every tick shifts the real loudness ripple cleanly outward with zero flattening
        if tickCount % 2 == 0 {
            for i in stride(from: halfCount - 1, through: 1, by: -1) {
                rippleHistory[i] = rippleHistory[i - 1] * 0.85
            }
            rippleHistory[0] = incomingLevel
            incomingLevel *= 0.35
        }

        let center = barCount / 2
        // Outer bars only bloom tall on loud voice (thresholded), giving massive quiet-vs-loud visual contrast
        let thresholds: [CGFloat] = [0.45, 0.25, 0.10, 0.0, 0.0, 0.0, 0.10, 0.25, 0.45]
        let scales: [CGFloat] = [0.75, 0.90, 0.98, 1.00, 1.00, 1.00, 0.98, 0.90, 0.75]
        for i in 0..<barCount {
            let dist = abs(i - center)
            let raw = rippleHistory[min(dist, halfCount - 1)]
            let thresh = thresholds[i]
            let scaled = raw > thresh ? min(1.0, ((raw - thresh) / (1.0 - thresh)) * scales[i]) : 0
            let rate: CGFloat = scaled > displayedBars[i] ? 0.90 : 0.32
            displayedBars[i] += (scaled - displayedBars[i]) * rate
            if displayedBars[i] < 0.005 { displayedBars[i] = 0 }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let barW: CGFloat = 2.2
        let gap: CGFloat = 2.6
        let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
        let startX = (w - totalW) / 2

        let color = isActive
            ? NSColor.white
            : NSColor.white.withAlphaComponent(0.35)
        color.setFill()

        let minBarH: CGFloat = 2.6 // calm neat dots when silent
        for i in 0..<barCount {
            let amp = isActive ? displayedBars[i] : 0
            let barH = minBarH + (h - minBarH) * amp
            let x = startX + CGFloat(i) * (barW + gap)
            let y = (h - barH) / 2
            let path = NSBezierPath(
                roundedRect: NSRect(x: x, y: y, width: barW, height: barH),
                xRadius: barW / 2,
                yRadius: barW / 2
            )
            path.fill()
        }
    }
}
