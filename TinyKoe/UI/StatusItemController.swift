import AppKit

final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private let toggleDictationItem = NSMenuItem()
    private let statusInfoItem = NSMenuItem()
    private let todayInfoItem = NSMenuItem()
    private let engineMenu = NSMenu()
    private let imeEngineItem = NSMenuItem()
    private let asrEngineItem = NSMenuItem()
    private let openAIEngineItem = NSMenuItem()
    private let geminiEngineItem = NSMenuItem()
    private let microphoneMenu = NSMenu()

    private var currentState: SessionController.State = .idle

    private let onToggleDictation: () -> Void
    private let onOpenSettings: (Int) -> Void
    private let onQuit: () -> Void

    init(
        onToggleDictation: @escaping () -> Void,
        onOpenSettings: @escaping (Int) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.onToggleDictation = onToggleDictation
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        menu.showsStateColumn = false
        buildMenu()

        statusItem.menu = menu
        updateState(.idle)
    }

    private func buildMenu() {
        // Primary action: Start / Stop Dictation
        toggleDictationItem.title = "Start Dictation"
        toggleDictationItem.target = self
        toggleDictationItem.action = #selector(toggleDictation)
        menu.addItem(toggleDictationItem)

        // Subtle live status lines
        statusInfoItem.isEnabled = false
        todayInfoItem.isEnabled = false
        menu.addItem(statusInfoItem)
        menu.addItem(todayInfoItem)

        menu.addItem(.separator())

        // Engine quick switcher submenu
        let engineRoot = NSMenuItem(title: "Engine", action: nil, keyEquivalent: "")

        imeEngineItem.title = "Doubao IME (Free)"
        imeEngineItem.target = self
        imeEngineItem.action = #selector(selectDoubaoIME)

        asrEngineItem.title = "Doubao ASR"
        asrEngineItem.target = self
        asrEngineItem.action = #selector(selectDoubaoASR)

        openAIEngineItem.title = "OpenAI"
        openAIEngineItem.target = self
        openAIEngineItem.action = #selector(selectOpenAI)

        geminiEngineItem.title = "Gemini"
        geminiEngineItem.target = self
        geminiEngineItem.action = #selector(selectGemini)

        engineMenu.addItem(imeEngineItem)
        engineMenu.addItem(asrEngineItem)
        engineMenu.addItem(openAIEngineItem)
        engineMenu.addItem(geminiEngineItem)
        engineRoot.submenu = engineMenu
        menu.addItem(engineRoot)

        // Filled in each time it opens: devices come and go.
        let microphoneRoot = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        microphoneMenu.delegate = self
        microphoneRoot.submenu = microphoneMenu
        menu.addItem(microphoneRoot)

        menu.addItem(.separator())

        let usageItem = NSMenuItem(title: "Usage & Activity…", action: #selector(openUsage), keyEquivalent: "")
        usageItem.target = self
        menu.addItem(usageItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showConfigWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let checkUpdatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkUpdatesItem.target = self
        menu.addItem(checkUpdatesItem)

        let aboutItem = NSMenuItem(title: "About TinyKoe", action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit TinyKoe", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func updateState(_ state: SessionController.State) {
        currentState = state
        guard let button = statusItem.button else { return }
        let baseImage = NSImage(systemSymbolName: "waveform", accessibilityDescription: "TinyKoe")

        switch state {
        case .idle:
            baseImage?.isTemplate = true
            button.image = baseImage
            button.contentTintColor = nil
            button.alphaValue = 1.0
        case .listening:
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let colored = baseImage?.withSymbolConfiguration(config)
            colored?.isTemplate = false
            button.image = colored
            button.contentTintColor = .systemRed
            button.alphaValue = 1.0
        case .finishing:
            baseImage?.isTemplate = true
            button.image = baseImage
            button.contentTintColor = nil
            button.alphaValue = 0.45
        }
        refreshMenuItems()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuItems()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === microphoneMenu else { return }
        let list = MicrophoneMenu.items(action: #selector(selectMicrophone(_:)), target: self)
        menu.removeAllItems()
        for (index, item) in list.items.enumerated() {
            item.state = index == list.selected ? .on : .off
            menu.addItem(item)
        }
    }

    private func refreshMenuItems() {
        switch currentState {
        case .idle:
            toggleDictationItem.title = "Start Dictation"
            toggleDictationItem.isEnabled = true
        case .listening:
            toggleDictationItem.title = "Stop Dictation"
            toggleDictationItem.isEnabled = true
        case .finishing:
            toggleDictationItem.title = "Finishing…"
            toggleDictationItem.isEnabled = false
        }

        let settings = Settings.shared
        let shortcutStr = settings.shortcut.displayTitle
        statusInfoItem.title = "Shortcut: \(shortcutStr)  ·  \(settings.triggerMode.title)"

        let stats = UsageStore.shared.stats()
        todayInfoItem.title = "Today: \(stats.todayChars) chars  ·  Streak: \(stats.streakDays)d"

        imeEngineItem.state = settings.engine == .doubaoIME ? .on : .off
        asrEngineItem.state = settings.engine == .doubaoASR ? .on : .off
        openAIEngineItem.state = settings.engine == .openAI ? .on : .off
        geminiEngineItem.state = settings.engine == .gemini ? .on : .off
    }

    @objc private func toggleDictation() {
        onToggleDictation()
    }

    @objc private func selectDoubaoIME() {
        Settings.shared.engine = .doubaoIME
    }

    @objc private func selectDoubaoASR() {
        Settings.shared.engine = .doubaoASR
    }

    @objc private func selectOpenAI() {
        Settings.shared.engine = .openAI
    }

    @objc private func selectGemini() {
        Settings.shared.engine = .gemini
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        MicrophoneMenu.choose(sender)
    }

    @objc private func showConfigWindow() {
        onOpenSettings(0)
    }

    @objc private func openUsage() {
        onOpenSettings(2)
    }

    @objc private func checkForUpdates() {
        Updater.shared.checkForUpdates()
    }

    @objc private func openAbout() {
        onOpenSettings(3)
    }

    @objc private func quit() {
        onQuit()
    }
}
