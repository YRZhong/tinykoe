import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController!
    private var hudPanel: HUDPanel!
    private var hotkeyMonitor: HotkeyMonitor!
    private var sessionController: SessionController!
    private var settingsWindowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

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
}
