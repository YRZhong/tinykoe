import AppKit
import ServiceManagement
import TinyKoeKit

/// Native macOS Settings window crafted with pure white canvas, whisper-thin
/// hairline cards, centered icon-over-label tab bar, and generous whitespace.
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate, NSTextViewDelegate, NSWindowDelegate {
    private static let accentBlue = NSColor(red: 0.16, green: 0.42, blue: 0.95, alpha: 1.0)
    private static let windowWidth: CGFloat = 780
    private static let windowHeight: CGFloat = 580

    private static let canvasColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.12, alpha: 1.0)
            : .white
    }

    private static let titleColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.95, alpha: 1.0)
            : NSColor(white: 0.11, alpha: 1.0)
    }

    private static let sectionHeaderColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.62, alpha: 1.0)
            : NSColor(white: 0.43, alpha: 1.0)
    }

    private static let subtitleColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.58, alpha: 1.0)
            : NSColor(white: 0.50, alpha: 1.0)
    }

    private let settings = Settings.shared

    private var tabButtons: [IconTabButton] = []
    private let tabView = NSTabView()
    private var selectedTabIndex = 0

    // General controls
    private let shortcutField = ShortcutField(shortcut: Settings.shared.shortcut)
    private let triggerPopUp = NSPopUpButton()
    private let microphonePopUp = NSPopUpButton()
    private let pressReturnSwitch = NSSwitch()
    private let cjkSpacingSwitch = NSSwitch()
    private let muteWhileRecordingSwitch = NSSwitch()
    private let soundEffectsSwitch = NSSwitch()
    private let launchAtLoginSwitch = NSSwitch()

    private let micStatusLabel = NSTextField(labelWithString: "")
    private let axStatusLabel = NSTextField(labelWithString: "")
    private let screenStatusLabel = NSTextField(labelWithString: "")
    private let micGrantedIcon = NSImageView()
    private let axGrantedIcon = NSImageView()
    private let screenGrantedIcon = NSImageView()
    private let micButton = NSButton(title: "Grant", target: nil, action: nil)
    private let axButton = NSButton(title: "Open Settings", target: nil, action: nil)
    private let screenButton = NSButton(title: "Open Settings", target: nil, action: nil)

    // Provider controls
    private let engineSwitch = NSSegmentedControl()
    private let imeNoteCard = CardView()
    private let doubaoStack = NSStackView()

    private let keySectionHeader = NSTextField(labelWithString: "")
    private let keySubtitleLabel = NSTextField(labelWithString: "")
    private let modelPopUp = NSPopUpButton()
    private let modelSubtitleLabel = NSTextField(labelWithString: "")
    private let modelHairline = HairlineView()
    private var modelRow: NSView!
    private let screenshotHairline = HairlineView()
    private var screenshotRow: NSView!
    private var contextRow: NSView!
    private let hotwordsHairline = HairlineView()
    private let contextSectionHeader = NSTextField(labelWithString: "")
    /// The engine whose key the key field holds. Edits are saved to this
    /// engine's key even if the engine changes elsewhere (e.g. the menu).
    private var keyEngine: Engine = .doubaoASR
    /// The microphone choice the General tab shows.
    private var displayedMicrophoneUID: String?
    /// The engine the Provider tab is laid out for.
    private var displayedEngine: Engine?
    /// The key field has edits not yet written to the Keychain.
    private var apiKeyDirty = false

    private let keyBox = InputBoxView()
    private let hotwordsBox = InputBoxView()
    private let secureKeyField = NSSecureTextField()
    private let plainKeyField = NSTextField()
    private let revealKeyButton = NSButton()
    private var isAPIKeyVisible = false
    private var apiKeySaveTimer: Timer?
    /// Re-reads the permissions while the window is open. Access is granted in
    /// System Settings, and nothing tells the app when that happens: TinyKoe
    /// does not always become active again when the user comes back.
    private var permissionTimer: Timer?
    private var firstResponderObservation: NSKeyValueObservation?
    private let testButton = NSButton(title: "Test", target: nil, action: nil)
    /// What the key subtitle says when no test result is showing.
    private var keyHint = ""

    private let hotwordsScroll = NSScrollView()
    private let hotwordsTextView = NSTextView()
    private let hotwordUsageLabel = NSTextField(labelWithString: "")
    private let sendContextSwitch = NSSwitch()
    private let screenshotSwitch = NSSwitch()

    // Usage controls
    private let heatmapView = HeatmapView()
    private let todayCharsValue = NSTextField(labelWithString: "0")
    private let totalCharsValue = NSTextField(labelWithString: "0")
    private let speakingTimeValue = NSTextField(labelWithString: "0s")
    private let streakValue = NSTextField(labelWithString: "0 days")

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.initialFirstResponder = nil
        window.autorecalculatesKeyViewLoop = false
        window.center()
        super.init(window: window)
        window.delegate = self
        firstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateInputFocus() }
        }

        buildUI()
        syncFromSettings()
        refreshPermissions()
        refreshStats()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(usageDidChange),
            name: UsageStore.didChange,
            object: nil
        )
        // The engine can also be switched from the menu bar.
        NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // The microphone can also be picked from the menu bar.
            if self.displayedMicrophoneUID != self.settings.microphone?.uid {
                self.reloadMicrophones()
            }
            guard self.displayedEngine != self.settings.engine else { return }
            self.updateEngineVisibility()
        }
        NotificationCenter.default.addObserver(
            forName: AudioDevices.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadMicrophones()
        }
        // Coming back from System Settings: show the new permission state.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.refreshPermissions()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func show(tab: Int? = nil) {
        if let tab, (0..<tabButtons.count).contains(tab) {
            selectTab(tab)
        }
        syncFromSettings()
        refreshPermissions()
        refreshStats()
        heatmapView.refresh()
        startPermissionTimer()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        clearFocus()
        // AppKit may assign an initial first responder once the window becomes
        // key; clear again after that pass.
        DispatchQueue.main.async { [weak self] in self?.clearFocus() }
    }

    /// No text field should hold the cursor until the user clicks into one.
    func clearFocus() {
        window?.makeFirstResponder(nil)
    }

    func selectTab(_ index: Int) {
        selectedTabIndex = index
        tabView.selectTabViewItem(at: index)
        clearFocus()
        for (idx, btn) in tabButtons.enumerated() {
            btn.isActive = (idx == index)
        }
        if index == 0 { refreshPermissions() }
        if index == 2 {
            refreshStats()
            heatmapView.refresh()
        }
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        // Frosted translucent window canvas so Liquid Glass breathes naturally with the desktop
        let canvas = NSVisualEffectView()
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.material = .underWindowBackground
        canvas.blendingMode = .behindWindow
        canvas.state = .active
        contentView.addSubview(canvas)

        let tintOverlay = CanvasBackgroundView()
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(tintOverlay)

        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: contentView.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            tintOverlay.topAnchor.constraint(equalTo: canvas.topAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])

        // Top icon-over-label tabs — each tab is an independent item floating directly in the header
        let tabDefs: [(String, String, String)] = [
            ("General", "gearshape", "gearshape.fill"),
            ("Provider", "waveform", "waveform"),
            ("Usage", "square.grid.3x3", "square.grid.3x3.fill"),
            ("About", "info.circle", "info.circle.fill"),
        ]

        let tabStack = NSStackView()
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        tabStack.orientation = .horizontal
        tabStack.alignment = .centerY
        tabStack.spacing = 10

        for (idx, def) in tabDefs.enumerated() {
            let btn = IconTabButton(
                title: def.0,
                symbolName: def.1,
                activeSymbolName: def.2,
                accent: Self.accentBlue
            )
            btn.tag = idx
            btn.target = self
            btn.action = #selector(tabButtonClicked(_:))
            tabButtons.append(btn)
            tabStack.addArrangedSubview(btn)
        }

        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.tabViewType = .noTabsNoBorder

        let items: [(String, NSView)] = [
            ("general", wrapInScrollView(buildGeneralTab())),
            ("provider", wrapInScrollView(buildProviderTab())),
            ("usage", wrapInScrollView(buildUsageTab())),
            ("about", buildAboutTab()),
        ]
        for (id, view) in items {
            let item = NSTabViewItem(identifier: id)
            item.view = view
            tabView.addTabViewItem(item)
        }

        let hairline = HairlineView()
        hairline.translatesAutoresizingMaskIntoConstraints = false

        canvas.addSubview(tabStack)
        canvas.addSubview(hairline)
        canvas.addSubview(tabView)

        NSLayoutConstraint.activate([
            tabStack.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 34),
            tabStack.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),

            hairline.topAnchor.constraint(equalTo: tabStack.bottomAnchor, constant: 8),
            hairline.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            tabView.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            tabView.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            tabView.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])

        selectTab(0)
    }

    // MARK: - General Tab

    private func buildGeneralTab() -> NSView {
        let root = NSView()

        shortcutField.onShortcutChange = { [weak self] shortcut in
            self?.settings.shortcut = shortcut
        }
        shortcutField.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        triggerPopUp.addItems(withTitles: TriggerMode.allCases.map(\.title))
        triggerPopUp.target = self
        triggerPopUp.action = #selector(triggerChanged)
        triggerPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 215).isActive = true

        microphonePopUp.target = self
        microphonePopUp.action = #selector(microphoneChanged)
        microphonePopUp.widthAnchor.constraint(equalToConstant: 215).isActive = true
        (microphonePopUp.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail

        let shortcutCard = CardView()
        embed(makeCardList([
            makeSettingRow(title: "Shortcut", subtitle: "Single modifier key or key combination", control: shortcutField),
            HairlineView(),
            makeSettingRow(title: "Trigger Mode", subtitle: "How the shortcut starts and stops dictation", control: triggerPopUp),
            HairlineView(),
            makeSettingRow(title: "Microphone", subtitle: "Falls back to the system default when unplugged", control: microphonePopUp),
        ]), in: shortcutCard)

        pressReturnSwitch.controlSize = .small
        pressReturnSwitch.target = self
        pressReturnSwitch.action = #selector(pressReturnToggled)
        cjkSpacingSwitch.controlSize = .small
        cjkSpacingSwitch.target = self
        cjkSpacingSwitch.action = #selector(cjkSpacingToggled)
        muteWhileRecordingSwitch.controlSize = .small
        muteWhileRecordingSwitch.target = self
        muteWhileRecordingSwitch.action = #selector(muteWhileRecordingToggled)
        soundEffectsSwitch.controlSize = .small
        soundEffectsSwitch.target = self
        soundEffectsSwitch.action = #selector(soundEffectsToggled)
        launchAtLoginSwitch.controlSize = .small
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(launchAtLoginToggled)

        let behaviorCard = CardView()
        embed(makeCardList([
            makeSettingRow(title: "Sound effects", subtitle: "Play subtle chimes on start, completion, and errors", control: soundEffectsSwitch),
            HairlineView(),
            makeSettingRow(title: "Mute audio while recording", subtitle: "Temporarily mute system sound during dictation", control: muteWhileRecordingSwitch),
            HairlineView(),
            makeSettingRow(title: "Press Return after paste", subtitle: "Automatically submit after inserting text", control: pressReturnSwitch),
            HairlineView(),
            makeSettingRow(title: "Space between Chinese and English", subtitle: "Adds a space where CJK text meets English words or numbers", control: cjkSpacingSwitch),
            HairlineView(),
            makeSettingRow(title: "Launch at login", subtitle: "Start TinyKoe automatically when you log in", control: launchAtLoginSwitch),
        ]), in: behaviorCard)

        micButton.target = self
        micButton.action = #selector(requestMic)
        axButton.target = self
        axButton.action = #selector(requestAX)
        screenButton.target = self
        screenButton.action = #selector(requestScreen)

        let permCard = CardView()
        embed(makeCardList([
            makePermissionRow(title: "Microphone", subtitle: "Required to capture your voice", status: micStatusLabel, grantedIcon: micGrantedIcon, button: micButton),
            HairlineView(),
            makePermissionRow(title: "Accessibility", subtitle: "Required for modifier hotkeys, paste, and text context", status: axStatusLabel, grantedIcon: axGrantedIcon, button: axButton),
            HairlineView(),
            makePermissionRow(title: "Screen Recording", subtitle: "Optional — used only when screenshot context is enabled", status: screenStatusLabel, grantedIcon: screenGrantedIcon, button: screenButton),
        ]), in: permCard)

        let page = NSStackView(views: [
            makeSectionHeader("Input"),
            shortcutCard,
            spacer(10),
            makeSectionHeader("Behavior"),
            behaviorCard,
            spacer(10),
            makeSectionHeader("Permissions"),
            permCard,
        ])
        page.translatesAutoresizingMaskIntoConstraints = false
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8

        root.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            page.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            page.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            page.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            shortcutCard.widthAnchor.constraint(equalTo: page.widthAnchor),
            behaviorCard.widthAnchor.constraint(equalTo: page.widthAnchor),
            permCard.widthAnchor.constraint(equalTo: page.widthAnchor),
        ])
        return root
    }

    // MARK: - Provider Tab

    private func buildProviderTab() -> NSView {
        let root = NSView()

        engineSwitch.segmentCount = Engine.allCases.count
        engineSwitch.segmentStyle = .rounded
        engineSwitch.trackingMode = .selectOne
        let segmentWidths: [Engine: CGFloat] = [.doubaoIME: 136, .doubaoASR: 100, .openAI: 76, .gemini: 76]
        for (index, engine) in Engine.allCases.enumerated() {
            engineSwitch.setLabel(engine.title, forSegment: index)
            engineSwitch.setWidth(segmentWidths[engine] ?? 100, forSegment: index)
        }
        engineSwitch.target = self
        engineSwitch.action = #selector(engineChanged)

        let engineCard = CardView()
        embed(makeSettingRow(
            title: "Speech Engine",
            subtitle: "The free built-in IME, or your own API key",
            control: engineSwitch
        ), in: engineCard)

        // Doubao IME info card
        let imeTitle = NSTextField(labelWithString: "Ready out of the box")
        imeTitle.font = .systemFont(ofSize: 13.5, weight: .medium)
        imeTitle.textColor = Self.titleColor
        let imeDesc = NSTextField(wrappingLabelWithString: "Doubao IME automatically registers a device on first use and streams Opus audio. No API key required.")
        imeDesc.font = .systemFont(ofSize: 12)
        imeDesc.textColor = Self.subtitleColor

        let imeText = NSStackView(views: [imeTitle, imeDesc])
        imeText.orientation = .vertical
        imeText.alignment = .leading
        imeText.spacing = 3
        embed(imeText, in: imeNoteCard, padding: NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18))

        // Doubao ASR cards

        // Masked API key field with eye icon toggle. The fields are borderless
        // inside a drawn box so the text stops short of the eye button and is
        // vertically centered, matching the Hotwords box.
        keyBox.widthAnchor.constraint(equalToConstant: 280).isActive = true
        keyBox.heightAnchor.constraint(equalToConstant: 26).isActive = true

        for field in [secureKeyField, plainKeyField] as [NSTextField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.placeholderString = "Paste X-Api-Key"
            field.delegate = self
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = .systemFont(ofSize: 13)
            field.textColor = Self.titleColor
            field.usesSingleLineMode = true
            field.lineBreakMode = .byClipping
            field.cell?.isScrollable = true
            field.cell?.wraps = false
        }
        plainKeyField.isHidden = true

        revealKeyButton.translatesAutoresizingMaskIntoConstraints = false
        revealKeyButton.isBordered = false
        revealKeyButton.imagePosition = .imageOnly
        revealKeyButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "Show API key")
        revealKeyButton.contentTintColor = Self.subtitleColor
        revealKeyButton.target = self
        revealKeyButton.action = #selector(toggleAPIKeyVisibility)
        revealKeyButton.toolTip = "Show or hide API key"
        revealKeyButton.refusesFirstResponder = true

        keyBox.addSubview(secureKeyField)
        keyBox.addSubview(plainKeyField)
        keyBox.addSubview(revealKeyButton)
        NSLayoutConstraint.activate([
            revealKeyButton.trailingAnchor.constraint(equalTo: keyBox.trailingAnchor, constant: -7),
            revealKeyButton.centerYAnchor.constraint(equalTo: keyBox.centerYAnchor),
            revealKeyButton.widthAnchor.constraint(equalToConstant: 20),
            revealKeyButton.heightAnchor.constraint(equalToConstant: 20),
        ])
        for field in [secureKeyField, plainKeyField] as [NSTextField] {
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: keyBox.leadingAnchor, constant: 9),
                field.trailingAnchor.constraint(equalTo: revealKeyButton.leadingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: keyBox.centerYAnchor),
            ])
        }

        testButton.bezelStyle = .rounded
        testButton.target = self
        testButton.action = #selector(testAPIKey)

        let keyRight = NSStackView(views: [keyBox, testButton])
        keyRight.orientation = .horizontal
        keyRight.alignment = .centerY
        keyRight.spacing = 8

        // Test results replace the subtitle, so the row never changes size.
        // A long error is cut short; the tooltip has all of it.
        keySubtitleLabel.lineBreakMode = .byTruncatingTail
        keySubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        modelPopUp.target = self
        modelPopUp.action = #selector(modelChanged)
        modelRow = makeSettingRow(title: "Model", subtitle: "", control: modelPopUp, subtitleLabel: modelSubtitleLabel)

        keySectionHeader.translatesAutoresizingMaskIntoConstraints = false
        keySectionHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        keySectionHeader.textColor = Self.sectionHeaderColor

        let asrCard = CardView()
        embed(makeCardList([
            makeSettingRow(title: "API Key", subtitle: "", control: keyRight, subtitleLabel: keySubtitleLabel),
            modelHairline,
            modelRow,
        ]), in: asrCard)

        // Context & Hotwords card
        sendContextSwitch.controlSize = .small
        sendContextSwitch.target = self
        sendContextSwitch.action = #selector(contextToggled)
        screenshotSwitch.controlSize = .small
        screenshotSwitch.target = self
        screenshotSwitch.action = #selector(screenshotToggled)

        hotwordsTextView.isRichText = false
        hotwordsTextView.drawsBackground = false
        hotwordsTextView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hotwordsTextView.textColor = Self.titleColor
        hotwordsTextView.delegate = self
        hotwordsTextView.textContainerInset = NSSize(width: 8, height: 8)
        hotwordsTextView.isVerticallyResizable = true
        hotwordsTextView.isHorizontallyResizable = false
        hotwordsTextView.minSize = NSSize(width: 0, height: 76)
        hotwordsTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        hotwordsTextView.autoresizingMask = [.width]
        hotwordsTextView.textContainer?.widthTracksTextView = true
        hotwordsTextView.textContainer?.containerSize = NSSize(width: 680, height: CGFloat.greatestFiniteMagnitude)
        hotwordsTextView.frame = NSRect(x: 0, y: 0, width: 680, height: 76)

        hotwordsScroll.documentView = hotwordsTextView
        hotwordsScroll.drawsBackground = false
        hotwordsScroll.hasVerticalScroller = true
        hotwordsScroll.autohidesScrollers = true
        hotwordsScroll.borderType = .noBorder

        hotwordsTextView.focusRingType = .none
        embed(hotwordsScroll, in: hotwordsBox, padding: NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1))
        hotwordsBox.heightAnchor.constraint(equalToConstant: 78).isActive = true

        let hotwordHeader = NSTextField(labelWithString: "Hotwords")
        hotwordHeader.font = .systemFont(ofSize: 13.5, weight: .medium)
        hotwordHeader.textColor = Self.titleColor
        let hotwordHint = NSTextField(labelWithString: "One term per line (e.g. TinyKoe, Sparkle)")
        hotwordHint.font = .systemFont(ofSize: 11.5)
        hotwordHint.textColor = Self.subtitleColor
        let hotwordTitles = NSStackView(views: [hotwordHeader, hotwordHint])
        hotwordTitles.orientation = .vertical
        hotwordTitles.alignment = .leading
        hotwordTitles.spacing = 2

        hotwordUsageLabel.font = .systemFont(ofSize: 11.5)
        hotwordUsageLabel.textColor = Self.subtitleColor

        let hotwordSection = NSStackView(views: [hotwordTitles, hotwordsBox, hotwordUsageLabel])
        hotwordSection.orientation = .vertical
        hotwordSection.alignment = .leading
        hotwordSection.spacing = 8
        hotwordsBox.widthAnchor.constraint(equalTo: hotwordSection.widthAnchor).isActive = true

        screenshotRow = makeSettingRow(title: "Include screenshot", subtitle: "Attaches compressed active window JPEG", control: screenshotSwitch)

        contextRow = makeSettingRow(title: "Send window context", subtitle: "Reads surrounding text via Accessibility", control: sendContextSwitch)

        let ctxCard = CardView()
        embed(makeCardList([
            contextRow,
            screenshotHairline,
            screenshotRow,
            hotwordsHairline,
            hotwordSection,
        ]), in: ctxCard)

        doubaoStack.translatesAutoresizingMaskIntoConstraints = false
        doubaoStack.orientation = .vertical
        doubaoStack.alignment = .leading
        doubaoStack.spacing = 8
        doubaoStack.addArrangedSubview(keySectionHeader)
        doubaoStack.addArrangedSubview(asrCard)
        doubaoStack.addArrangedSubview(spacer(8))
        contextSectionHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        contextSectionHeader.textColor = Self.sectionHeaderColor
        doubaoStack.addArrangedSubview(contextSectionHeader)
        doubaoStack.addArrangedSubview(ctxCard)
        asrCard.widthAnchor.constraint(equalTo: doubaoStack.widthAnchor).isActive = true
        ctxCard.widthAnchor.constraint(equalTo: doubaoStack.widthAnchor).isActive = true

        let page = NSStackView(views: [
            makeSectionHeader("Engine"),
            engineCard,
            spacer(8),
            imeNoteCard,
            doubaoStack,
        ])
        page.translatesAutoresizingMaskIntoConstraints = false
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8

        root.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            page.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            page.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            page.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            engineCard.widthAnchor.constraint(equalTo: page.widthAnchor),
            imeNoteCard.widthAnchor.constraint(equalTo: page.widthAnchor),
            doubaoStack.widthAnchor.constraint(equalTo: page.widthAnchor),
        ])
        return root
    }

    // MARK: - Usage Tab

    private func buildUsageTab() -> NSView {
        let root = NSView()

        let overviewRow = NSStackView(views: [
            makeOverviewCard(valueLabel: todayCharsValue, subtitle: "Chars Today"),
            makeOverviewCard(valueLabel: totalCharsValue, subtitle: "Total Chars"),
            makeOverviewCard(valueLabel: speakingTimeValue, subtitle: "Speaking Time"),
            makeOverviewCard(valueLabel: streakValue, subtitle: "Current Streak"),
        ])
        overviewRow.translatesAutoresizingMaskIntoConstraints = false
        overviewRow.distribution = .fillEqually
        overviewRow.spacing = 12

        heatmapView.translatesAutoresizingMaskIntoConstraints = false

        let clearButton = NSButton(title: "Clear Usage…", target: self, action: #selector(confirmClearUsage))
        clearButton.bezelStyle = .rounded
        clearButton.translatesAutoresizingMaskIntoConstraints = false

        let overviewHeader = makeSectionHeader("Overview")
        let activityHeader = makeSectionHeader("Daily Activity")

        root.addSubview(overviewHeader)
        root.addSubview(overviewRow)
        root.addSubview(activityHeader)
        root.addSubview(heatmapView)
        root.addSubview(clearButton)

        NSLayoutConstraint.activate([
            overviewHeader.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            overviewHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),

            overviewRow.topAnchor.constraint(equalTo: overviewHeader.bottomAnchor, constant: 10),
            overviewRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            overviewRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            overviewRow.heightAnchor.constraint(equalToConstant: 82),

            activityHeader.topAnchor.constraint(equalTo: overviewRow.bottomAnchor, constant: 24),
            activityHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),

            heatmapView.topAnchor.constraint(equalTo: activityHeader.bottomAnchor, constant: 10),
            heatmapView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            heatmapView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            heatmapView.heightAnchor.constraint(equalToConstant: HeatmapView.preferredHeight),

            clearButton.topAnchor.constraint(equalTo: heatmapView.bottomAnchor, constant: 14),
            clearButton.trailingAnchor.constraint(equalTo: heatmapView.trailingAnchor),
            clearButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
        ])

        return root
    }

    // MARK: - About Tab

    private func buildAboutTab() -> NSView {
        let root = NSView()

        // Hero section with real AppIcon
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = loadAppIcon()
        iconView.widthAnchor.constraint(equalToConstant: 88).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 88).isActive = true

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

        let title = NSTextField(labelWithString: "TinyKoe")
        title.font = .systemFont(ofSize: 24, weight: .bold)
        title.textColor = Self.titleColor

        let versionPill = PillBadgeView(text: "Version \(version) (\(build))")

        let checkUpdatesButton = NSButton(title: "Check for Updates…", target: self, action: #selector(checkForUpdates))
        checkUpdatesButton.bezelStyle = .rounded

        let versionRow = NSStackView(views: [versionPill, checkUpdatesButton])
        versionRow.orientation = .horizontal
        versionRow.alignment = .centerY
        versionRow.spacing = 10

        let tagline = NSTextField(labelWithString: "Fast, minimal press-to-talk voice input for macOS.")
        tagline.font = .systemFont(ofSize: 13, weight: .regular)
        tagline.textColor = Self.subtitleColor

        let heroStack = NSStackView(views: [iconView, spacer(4), title, versionRow, spacer(2), tagline])
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        heroStack.orientation = .vertical
        heroStack.alignment = .centerX
        heroStack.spacing = 6

        // Highlights card — clean, restrained typography without decorative icons
        let githubButton = NSButton(title: "View on GitHub", target: self, action: #selector(openGitHub))
        githubButton.bezelStyle = .rounded

        let infoCard = CardView()
        embed(makeCardList([
            makeAboutInfoRow(
                title: "Private by Design",
                subtitle: "Audio streams directly to your chosen engine. Zero transcripts are ever saved."
            ),
            HairlineView(),
            makeAboutInfoRow(
                title: "Pure Native macOS",
                subtitle: "Built with Swift & AppKit for Apple Silicon. Updates via Sparkle."
            ),
            HairlineView(),
            makeAboutLinkRow(
                title: "Inspired by Koe",
                subtitle: "A minimalist rewrite of Koe focused on speed, clarity, and tiny footprint.",
                button: githubButton
            ),
        ]), in: infoCard)

        let footer = NSTextField(labelWithString: "Designed for effortless dictation.")
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.font = .systemFont(ofSize: 11.5, weight: .regular)
        footer.textColor = Self.subtitleColor

        root.addSubview(heroStack)
        root.addSubview(infoCard)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            heroStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            heroStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),

            infoCard.topAnchor.constraint(equalTo: heroStack.bottomAnchor, constant: 22),
            infoCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 52),
            infoCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -52),

            footer.topAnchor.constraint(equalTo: infoCard.bottomAnchor, constant: 16),
            footer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])
        return root
    }

    private func loadAppIcon() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }

    private func makeAboutInfoRow(title: String, subtitle: String) -> NSView {
        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLbl.textColor = Self.titleColor

        let subLbl = NSTextField(labelWithString: subtitle)
        subLbl.font = .systemFont(ofSize: 12, weight: .regular)
        subLbl.textColor = Self.subtitleColor

        let textCol = NSStackView(views: [titleLbl, subLbl])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3
        return textCol
    }

    private func makeAboutLinkRow(title: String, subtitle: String, button: NSButton) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let left = makeAboutInfoRow(title: title, subtitle: subtitle)
        left.translatesAutoresizingMaskIntoConstraints = false

        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.required, for: .horizontal)

        row.addSubview(left)
        row.addSubview(button)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            left.topAnchor.constraint(equalTo: row.topAnchor),
            left.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -14),

            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    @objc private func checkForUpdates() {
        Updater.shared.checkForUpdates()
    }

    @objc private func openGitHub() {
        if let url = URL(string: "https://github.com/missuo/tinykoe") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - UI Builders

    private func wrapInScrollView(_ document: NSView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let flipped = FlippedDocumentView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        document.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(document)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: flipped.topAnchor),
            document.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            document.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])

        scroll.documentView = flipped
        NSLayoutConstraint.activate([
            flipped.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }

    private func makeSectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = Self.sectionHeaderColor
        return label
    }

    private func makeOverviewCard(valueLabel: NSTextField, subtitle: String) -> NSView {
        let card = CardView()
        valueLabel.font = .systemFont(ofSize: 24, weight: .bold)
        valueLabel.textColor = Self.titleColor

        let sub = NSTextField(labelWithString: subtitle)
        sub.font = .systemFont(ofSize: 12, weight: .regular)
        sub.textColor = Self.subtitleColor

        let stack = NSStackView(views: [valueLabel, sub])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        return card
    }

    private func makeCardList(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        for v in views {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    /// Pass `subtitleLabel` to keep a reference to a subtitle that changes.
    private func makeSettingRow(
        title: String,
        subtitle: String,
        control: NSView,
        subtitleLabel: NSTextField? = nil
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLbl.textColor = Self.titleColor

        let subLbl = subtitleLabel ?? NSTextField(labelWithString: "")
        subLbl.stringValue = subtitle
        subLbl.font = .systemFont(ofSize: 11.5, weight: .regular)
        subLbl.textColor = Self.subtitleColor

        let left = NSStackView(views: [titleLbl, subLbl])
        left.translatesAutoresizingMaskIntoConstraints = false
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 2

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(left)
        row.addSubview(control)

        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            left.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            left.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            left.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -16),

            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
            control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func makePermissionRow(
        title: String,
        subtitle: String,
        status: NSTextField,
        grantedIcon: NSImageView,
        button: NSButton
    ) -> NSView {
        status.font = .systemFont(ofSize: 12, weight: .medium)
        grantedIcon.translatesAutoresizingMaskIntoConstraints = false
        grantedIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Granted")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        grantedIcon.contentTintColor = .systemGreen
        grantedIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        grantedIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true

        button.bezelStyle = .rounded
        let right = NSStackView(views: [grantedIcon, status, button])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 10
        return makeSettingRow(title: title, subtitle: subtitle, control: right)
    }

    private func spacer(_ height: CGFloat) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    private func embed(
        _ child: NSView,
        in container: NSView,
        padding: NSEdgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
    ) {
        child.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: container.topAnchor, constant: padding.top),
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: padding.left),
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -padding.right),
            child.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -padding.bottom),
        ])
    }

    // MARK: - State Sync

    private func syncFromSettings() {
        saveAPIKeyNow()
        loadKeyField(for: settings.engine.needsAPIKey ? settings.engine : keyEngine)
        reloadMicrophones()
        hotwordsTextView.string = settings.hotwordsText
        updateHotwordUsage()
        sendContextSwitch.state = settings.sendWindowContext ? .on : .off
        screenshotSwitch.state = settings.includeScreenshot ? .on : .off
        screenshotSwitch.isEnabled = settings.sendWindowContext
        shortcutField.setShortcut(settings.shortcut)
        if let idx = TriggerMode.allCases.firstIndex(of: settings.triggerMode) {
            triggerPopUp.selectItem(at: idx)
        }
        pressReturnSwitch.state = settings.pressReturnAfterPaste ? .on : .off
        cjkSpacingSwitch.state = settings.spaceBetweenCJKAndLatin ? .on : .off
        muteWhileRecordingSwitch.state = settings.muteAudioWhileRecording ? .on : .off
        soundEffectsSwitch.state = settings.playSoundEffects ? .on : .off
        launchAtLoginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        updateEngineVisibility()
    }

    func updateEngineVisibility() {
        let engine = settings.engine
        displayedEngine = engine
        engineSwitch.selectedSegment = Engine.allCases.firstIndex(of: engine) ?? 0
        imeNoteCard.isHidden = engine.needsAPIKey
        doubaoStack.isHidden = !engine.needsAPIKey
        if engine.needsAPIKey {
            loadKeyField(for: engine)
        }

        keySectionHeader.stringValue = engine.title
        let placeholder: String
        switch engine {
        case .openAI:
            keyHint = "Create one at platform.openai.com/api-keys"
            placeholder = "Paste OpenAI API key"
        case .gemini:
            keyHint = "Create one at aistudio.google.com/apikey"
            placeholder = "Paste Gemini API key"
        case .doubaoASR, .doubaoIME:
            keyHint = "Supports both Pay-as-you-go and Agent Plan keys"
            placeholder = "Paste X-Api-Key"
        }
        secureKeyField.placeholderString = placeholder
        plainKeyField.placeholderString = placeholder

        let models = modelChoices(for: engine)
        modelPopUp.removeAllItems()
        modelPopUp.addItems(withTitles: models.titles)
        modelPopUp.selectItem(at: models.selected)
        modelSubtitleLabel.stringValue = models.summary
        modelRow.isHidden = models.titles.isEmpty
        modelHairline.isHidden = models.titles.isEmpty

        // Gemini takes hotwords but no window text.
        contextSectionHeader.stringValue = engine.supportsContext ? "Context & Hotwords" : "Vocabulary"
        contextRow.isHidden = !engine.supportsContext
        hotwordsHairline.isHidden = !engine.supportsContext
        screenshotRow.isHidden = !engine.supportsScreenshot
        screenshotHairline.isHidden = !engine.supportsScreenshot
        setTestStatus("")
    }

    /// The model picker for engines that offer more than one model.
    private func modelChoices(for engine: Engine) -> (titles: [String], selected: Int, summary: String) {
        switch engine {
        case .openAI:
            let current = settings.openAIModel
            return (OpenAIModel.allCases.map(\.title), OpenAIModel.allCases.firstIndex(of: current) ?? 0, current.summary)
        case .gemini:
            let current = settings.geminiModel
            return (GeminiModel.allCases.map(\.title), GeminiModel.allCases.firstIndex(of: current) ?? 0, current.summary)
        case .doubaoIME, .doubaoASR:
            return ([], 0, "")
        }
    }

    /// Rebuilds the microphone list: devices come and go.
    private func reloadMicrophones() {
        displayedMicrophoneUID = settings.microphone?.uid
        let menu = MicrophoneMenu.items(action: nil, target: nil)
        microphonePopUp.removeAllItems()
        for item in menu.items {
            microphonePopUp.menu?.addItem(item)
        }
        microphonePopUp.selectItem(at: menu.selected)
    }

    /// Shows `engine`'s key in the key field, first saving any edit to the
    /// key that was there.
    private func loadKeyField(for engine: Engine) {
        guard engine.needsAPIKey else { return }
        if keyEngine != engine {
            saveAPIKeyNow()
            keyEngine = engine
        }
        guard !apiKeyDirty else { return }
        let key = settings.apiKey(for: engine)
        secureKeyField.stringValue = key
        plainKeyField.stringValue = key
    }

    private func refreshPermissions() {
        let mic = Permissions.microphoneGranted
        micGrantedIcon.isHidden = !mic
        micStatusLabel.isHidden = mic
        micStatusLabel.stringValue = "Not granted"
        micStatusLabel.textColor = .systemOrange
        micButton.isHidden = mic

        let ax = Permissions.accessibilityGranted
        axGrantedIcon.isHidden = !ax
        axStatusLabel.isHidden = ax
        axStatusLabel.stringValue = "Not granted"
        axStatusLabel.textColor = .systemOrange
        axButton.isHidden = ax

        let screen = Permissions.screenRecordingGranted
        screenGrantedIcon.isHidden = !screen
        screenStatusLabel.isHidden = screen
        screenStatusLabel.stringValue = "Optional"
        screenStatusLabel.textColor = Self.subtitleColor
        screenButton.isHidden = screen
    }

    private func refreshStats() {
        let s = UsageStore.shared.stats()
        todayCharsValue.stringValue = formatCount(s.todayChars)
        totalCharsValue.stringValue = formatCount(s.totalChars)
        speakingTimeValue.stringValue = formatDuration(seconds: s.totalSeconds)
        streakValue.stringValue = s.streakDays == 1 ? "1 day" : "\(s.streakDays) days"
    }

    private func formatDuration(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        if mins < 60 { return "\(mins)m" }
        return String(format: "%.1fh", Double(seconds) / 3600.0)
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 100_000 { return String(format: "%.0fk", Double(n) / 1000.0) }
        if n >= 10_000 { return String(format: "%.1fk", Double(n) / 1000.0) }
        return "\(n)"
    }

    private func currentAPIKeyText() -> String {
        (isAPIKeyVisible ? plainKeyField.stringValue : secureKeyField.stringValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Actions

    @objc private func tabButtonClicked(_ sender: IconTabButton) {
        selectTab(sender.tag)
    }

    @objc private func engineChanged() {
        let index = engineSwitch.selectedSegment
        guard Engine.allCases.indices.contains(index) else { return }
        settings.engine = Engine.allCases[index]
        updateEngineVisibility()
    }

    @objc private func modelChanged() {
        let index = modelPopUp.indexOfSelectedItem
        switch settings.engine {
        case .openAI:
            guard OpenAIModel.allCases.indices.contains(index) else { return }
            settings.openAIModel = OpenAIModel.allCases[index]
        case .gemini:
            guard GeminiModel.allCases.indices.contains(index) else { return }
            settings.geminiModel = GeminiModel.allCases[index]
        case .doubaoIME, .doubaoASR:
            return
        }
        modelSubtitleLabel.stringValue = modelChoices(for: settings.engine).summary
        setTestStatus("")
    }

    @objc private func microphoneChanged() {
        guard let item = microphonePopUp.selectedItem else { return }
        MicrophoneMenu.choose(item)
    }

    @objc private func toggleAPIKeyVisibility() {
        // If the key is being edited, keep editing in the field that becomes visible.
        let editor = window?.firstResponder as? NSTextView
        let wasEditing = editor != nil
            && (editor?.delegate as? NSTextField === secureKeyField || editor?.delegate as? NSTextField === plainKeyField)
        isAPIKeyVisible.toggle()
        defer {
            if wasEditing {
                let target: NSTextField = isAPIKeyVisible ? plainKeyField : secureKeyField
                window?.makeFirstResponder(target)
                target.currentEditor()?.selectedRange = NSRange(location: target.stringValue.utf16.count, length: 0)
            }
        }
        if isAPIKeyVisible {
            plainKeyField.stringValue = secureKeyField.stringValue
            secureKeyField.isHidden = true
            plainKeyField.isHidden = false
            revealKeyButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "Hide API key")
        } else {
            secureKeyField.stringValue = plainKeyField.stringValue
            plainKeyField.isHidden = true
            secureKeyField.isHidden = false
            revealKeyButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "Show API key")
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSecureTextField, field === secureKeyField {
            plainKeyField.stringValue = field.stringValue
            apiKeyDirty = true
            scheduleAPIKeySave()
        } else if let field = obj.object as? NSTextField, field === plainKeyField {
            secureKeyField.stringValue = field.stringValue
            apiKeyDirty = true
            scheduleAPIKeySave()
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === secureKeyField || (obj.object as? NSTextField) === plainKeyField {
            saveAPIKeyNow()
        }
    }

    /// The key is written to the Keychain once typing pauses, not on every
    /// keystroke.
    private func scheduleAPIKeySave() {
        setTestStatus("")
        apiKeySaveTimer?.invalidate()
        apiKeySaveTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.saveAPIKeyNow()
        }
    }

    /// Shows a test result in place of the key subtitle; "" brings the
    /// subtitle back.
    private func setTestStatus(_ text: String, color: NSColor = SettingsWindowController.subtitleColor) {
        keySubtitleLabel.stringValue = text.isEmpty ? keyHint : text
        keySubtitleLabel.textColor = text.isEmpty ? Self.subtitleColor : color
        keySubtitleLabel.toolTip = text.isEmpty ? nil : text
    }

    /// Highlights the input box that holds the cursor. Driven by the window's
    /// first responder (not begin/end-editing callbacks, which only fire on
    /// the first keystroke).
    private func updateInputFocus() {
        let responder = window?.firstResponder
        var editing: NSView? = responder as? NSView
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            editing = editor.delegate as? NSView
        }
        keyBox.isFocused = editing === secureKeyField || editing === plainKeyField
        hotwordsBox.isFocused = editing === hotwordsTextView
    }

    private func saveAPIKeyNow() {
        apiKeySaveTimer?.invalidate()
        apiKeySaveTimer = nil
        guard apiKeyDirty else { return }
        apiKeyDirty = false
        settings.setAPIKey(currentAPIKeyText(), for: keyEngine)
    }

    func windowWillClose(_ notification: Notification) {
        saveAPIKeyNow()
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    private func startPermissionTimer() {
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
        // Keep ticking while a menu or popup is open.
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    func textDidChange(_ notification: Notification) {
        if (notification.object as? NSTextView) === hotwordsTextView {
            settings.hotwordsText = hotwordsTextView.string
            updateHotwordUsage()
        }
    }

    @objc private func contextToggled() {
        settings.sendWindowContext = sendContextSwitch.state == .on
        screenshotSwitch.isEnabled = settings.sendWindowContext
    }

    @objc private func screenshotToggled() {
        let on = screenshotSwitch.state == .on
        settings.includeScreenshot = on
        // Without Screen Recording access the screenshot is silently skipped,
        // so ask right away instead of letting the switch do nothing.
        if on && !Permissions.screenRecordingGranted {
            Permissions.requestScreenRecording()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.refreshPermissions()
            }
        }
    }

    /// "12 terms · ~40 / 100 tokens"; turns orange once terms would be dropped.
    private func updateHotwordUsage() {
        let words = settings.hotwords
        let fitted = TokenEstimate.fitHotwords(words)
        guard !words.isEmpty else {
            hotwordUsageLabel.stringValue = "Up to about \(TokenEstimate.hotwordBudget) tokens are sent with each request"
            hotwordUsageLabel.textColor = Self.subtitleColor
            return
        }
        let terms = words.count == 1 ? "1 term" : "\(words.count) terms"
        if fitted.dropped > 0 {
            let total = words.reduce(0) { $0 + max(1, TokenEstimate.count($1)) }
            hotwordUsageLabel.stringValue = "\(terms) · ~\(total) / \(TokenEstimate.hotwordBudget) tokens — the last \(fitted.dropped) won't be sent"
            hotwordUsageLabel.textColor = .systemOrange
        } else {
            hotwordUsageLabel.stringValue = "\(terms) · ~\(fitted.tokens) / \(TokenEstimate.hotwordBudget) tokens"
            hotwordUsageLabel.textColor = Self.subtitleColor
        }
    }

    @objc private func triggerChanged() {
        let idx = triggerPopUp.indexOfSelectedItem
        if TriggerMode.allCases.indices.contains(idx) {
            settings.triggerMode = TriggerMode.allCases[idx]
        }
    }

    @objc private func pressReturnToggled() {
        settings.pressReturnAfterPaste = pressReturnSwitch.state == .on
    }

    @objc private func cjkSpacingToggled() {
        settings.spaceBetweenCJKAndLatin = cjkSpacingSwitch.state == .on
    }

    @objc private func muteWhileRecordingToggled() {
        settings.muteAudioWhileRecording = muteWhileRecordingSwitch.state == .on
    }

    @objc private func soundEffectsToggled() {
        settings.playSoundEffects = soundEffectsSwitch.state == .on
    }

    @objc private func launchAtLoginToggled() {
        do {
            if launchAtLoginSwitch.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.app.error("Launch at login update failed: \(error.localizedDescription)")
            launchAtLoginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
    }

    @objc private func testAPIKey() {
        let key = currentAPIKeyText()
        guard !key.isEmpty else {
            setTestStatus("Enter an API key first.", color: .systemOrange)
            return
        }
        saveAPIKeyNow()
        testButton.isEnabled = false

        let provider: ASRProvider
        let testing: String
        let passed: String
        switch keyEngine {
        case .openAI:
            let model = settings.openAIModel
            provider = model == .live
                ? OpenAIRealtimeProvider(apiKey: key)
                : OpenAITranscribeProvider(apiKey: key)
            testing = "Testing key with \(model.rawValue)…"
            passed = "Key works with \(model.rawValue)."
        case .gemini:
            let model = settings.geminiModel
            provider = model == .live
                ? GeminiLiveProvider(apiKey: key)
                : GeminiTranscribeProvider(apiKey: key)
            testing = "Testing key with \(model.rawValue)…"
            passed = "Key works with \(model.rawValue)."
        case .doubaoASR, .doubaoIME:
            let plan = DoubaoPlan.detect(apiKey: key)
            provider = DoubaoProvider(apiKey: key)
            testing = "Testing \(plan.displayName) key…"
            passed = "\(plan.displayName) key works."
        }
        setTestStatus(testing, color: Self.subtitleColor)

        Task { [weak self] in
            do {
                try await provider.verify()
                await MainActor.run {
                    self?.testButton.isEnabled = true
                    self?.setTestStatus(passed, color: .systemGreen)
                }
            } catch {
                await MainActor.run {
                    self?.testButton.isEnabled = true
                    self?.setTestStatus("Failed: \(error.localizedDescription)", color: .systemRed)
                }
            }
        }
    }

    @objc private func confirmClearUsage() {
        let alert = NSAlert()
        alert.messageText = "Clear Usage History?"
        alert.informativeText = "This removes all daily dictation counts stored locally on this Mac."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    UsageStore.shared.clearAll()
                }
            }
        }
    }

    @objc private func usageDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshStats()
        }
    }

    @objc private func requestMic() {
        if Permissions.microphoneUndetermined {
            Permissions.requestMicrophone { [weak self] _ in self?.refreshPermissions() }
        } else {
            Permissions.openMicrophoneSettings()
        }
    }

    @objc private func requestAX() {
        Permissions.requestAccessibility()
        Permissions.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshPermissions()
        }
    }

    @objc private func requestScreen() {
        Permissions.requestScreenRecording()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshPermissions()
        }
    }
}

// MARK: - Appearance-Aware Native Drawing Primitives

private final class PillBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = text
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.72, alpha: 1.0)
                : NSColor(white: 0.42, alpha: 1.0)
        }
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        (isDark ? NSColor(white: 1.0, alpha: 0.08) : NSColor(white: 0.0, alpha: 0.05)).setFill()
        path.fill()
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class CanvasBackgroundView: NSView {
    /// Clicking empty space ends text editing, like System Settings.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Subtle frosted veil over behind-window vibrancy for Liquid Glass airy depth
        (isDark ? NSColor(white: 0.11, alpha: 0.62) : NSColor.white.withAlphaComponent(0.76)).setFill()
        dirtyRect.fill()
    }
}

private final class CardView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        (isDark ? NSColor(white: 0.17, alpha: 0.72) : NSColor.white.withAlphaComponent(0.88)).setFill()
        path.fill()
        (isDark ? NSColor(white: 1.0, alpha: 0.13) : NSColor(white: 0.0, alpha: 0.09)).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

private final class InputBoxView: NSView {
    var isFocused = false {
        didSet { if isFocused != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        (isDark ? NSColor(white: 0.12, alpha: 1.0) : NSColor(white: 0.985, alpha: 1.0)).setFill()
        path.fill()
        if isFocused {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
        } else {
            (isDark ? NSColor(white: 1.0, alpha: 0.14) : NSColor(white: 0.0, alpha: 0.13)).setStroke()
            path.lineWidth = 1.0
        }
        path.stroke()
    }
}

private final class HairlineView: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor(white: 1.0, alpha: 0.09) : NSColor(white: 0.0, alpha: 0.08)).setFill()
        bounds.fill()
    }
}

@available(macOS 26.0, *)
private final class PassThroughGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Independent icon-above-label tab item with its own individual Liquid Glass highlight when selected.
private final class IconTabButton: NSControl {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let normalImage: NSImage?
    private let activeImage: NSImage?
    private let accent: NSColor
    private var activeGlassView: NSView?

    var isActive: Bool = false {
        didSet {
            updateAppearance()
            needsDisplay = true
        }
    }

    init(title: String, symbolName: String, activeSymbolName: String, accent: NSColor) {
        self.accent = accent
        let cfg = NSImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        self.normalImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(cfg)
        self.activeImage = NSImage(systemSymbolName: activeSymbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(cfg)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        if #available(macOS 26.0, *) {
            let glass = PassThroughGlassView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = 10
            glass.isHidden = true
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            activeGlassView = glass
        }

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.wantsLayer = true
        iconView.layer?.zPosition = 10
        iconView.imageScaling = .scaleProportionallyDown

        label.translatesAutoresizingMaskIntoConstraints = false
        label.wantsLayer = true
        label.layer?.zPosition = 10
        label.stringValue = title
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.alignment = .center

        addSubview(iconView)
        addSubview(label)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            heightAnchor.constraint(equalToConstant: 54),

            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            label.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        if let action {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isActive, activeGlassView == nil else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let pill = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        (isDark ? NSColor(white: 1.0, alpha: 0.08) : NSColor(white: 0.0, alpha: 0.04)).setFill()
        pill.fill()
    }

    private func updateAppearance() {
        activeGlassView?.isHidden = !isActive
        let inactiveColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.62, alpha: 1.0)
                : NSColor(white: 0.45, alpha: 1.0)
        }
        if isActive {
            iconView.image = activeImage
            iconView.contentTintColor = accent
            label.textColor = accent
        } else {
            iconView.image = normalImage
            iconView.contentTintColor = inactiveColor
            label.textColor = inactiveColor
        }
    }
}
