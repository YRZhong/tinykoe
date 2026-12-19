import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController!
    private var hudPanel: HUDPanel!
    private var hotkeyMonitor: HotkeyMonitor!
    private var sessionController: SessionController!
    private var settingsWindowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()
        AudioDevices.startObserving()

        hudPanel = HUDPanel()
        hotkeyMonitor = HotkeyMonitor()
        sessionController = SessionController(hud: hudPanel, hotkeyMonitor: hotkeyMonitor)

        statusItemController = StatusItemController(
            onToggleDictation: { [weak self] in self?.sessionController.toggleSession() },
            onOpenSettings: { [weak self] tab in self?.openSettings(tab: tab) },
            onQuit: { NSApp.terminate(nil) }
        )

        sessionController.onStateChange = { [weak self] state in
            self?.statusItemController.updateState(state)
        }

        hotkeyMonitor.onStart = { [weak self] in
            self?.sessionController.startSession()
        }
        hotkeyMonitor.onStop = { [weak self] in
            self?.sessionController.stopSession()
        }
        hotkeyMonitor.onCancel = { [weak self] in
            self?.sessionController.cancelSession()
        }
        hotkeyMonitor.onDiscard = { [weak self] in
            self?.sessionController.discardListeningSession()
        }
        hotkeyMonitor.start()
        ContextCapture.startPreparingElectronApps()
        Updater.shared.start()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange),
            name: Settings.didChange,
            object: nil
        )

        Log.app.info("tinykoe launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        sessionController.cancelSession()
        hotkeyMonitor.stop()
    }

    /// Only a changed shortcut or trigger mode needs the hotkey listeners
    /// rebuilt; typing an API key or hotwords must not tear them down.
    @objc private func settingsDidChange() {
        let shortcut = Settings.shared.shortcut
        let mode = Settings.shared.triggerMode
        guard shortcut != hotkeyMonitor.currentShortcut || mode != hotkeyMonitor.currentTriggerMode else { return }
        hotkeyMonitor.reload(shortcut: shortcut, triggerMode: mode)
    }

    private func openSettings(tab: Int = 0) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController()
        }
        settingsWindowController?.show(tab: tab)
    }

    /// A menu-bar app has no visible menu bar, but text fields still route
    /// ⌘C / ⌘V / ⌘A / ⌘Z through the main menu's key equivalents. Without an
    /// Edit menu those shortcuts do nothing in the Settings window.
    static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide TinyKoe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        return main
    }
}
