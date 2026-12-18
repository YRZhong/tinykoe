import AppKit
import Carbon

/// Compact AppKit button that captures either a single modifier key or a key combination.
///
/// A modifier is only a *candidate* while it is held: pressing a regular key
/// turns it into a combo (⌥Space), and releasing it alone commits it as a
/// single-modifier shortcut (Right ⌥). While recording, the global hotkey
/// monitor is suspended (via `recordingDidChange`) so the current shortcut
/// neither starts a dictation nor gets swallowed by its Carbon registration.
final class ShortcutField: NSButton {
    static let recordingDidChange = Notification.Name("TinyKoeShortcutRecordingDidChange")
    static let isRecordingKey = "isRecording"

    var onShortcutChange: ((Shortcut) -> Void)?

    private var currentShortcut: Shortcut = .defaultShortcut
    private var isRecording = false
    private var localMonitor: Any?
    /// Modifier pressed alone so far; committed on release if no key follows.
    private var candidateModifier: UInt16?
    /// Another key or modifier joined the candidate, so it is not a lone modifier.
    private var candidateSpoiled = false

    init(shortcut: Shortcut) {
        self.currentShortcut = shortcut
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        font = .systemFont(ofSize: 12.5, weight: .medium)
        target = self
        action = #selector(toggleRecording)
        updateTitle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopRecording()
    }

    func setShortcut(_ shortcut: Shortcut) {
        currentShortcut = shortcut
        updateTitle()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopRecording() }
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        guard !isRecording else { return }
        isRecording = true
        candidateModifier = nil
        candidateSpoiled = false
        title = "Press shortcut… (Esc to cancel)"
        NotificationCenter.default.post(
            name: Self.recordingDidChange, object: self, userInfo: [Self.isRecordingKey: true]
        )
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handleEvent(event) ? nil : event
        }
        // Losing focus (e.g. clicking another app) ends recording, otherwise
        // the global hotkey would stay suspended.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowResigned),
            name: NSWindow.didResignKeyNotification, object: window
        )
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        candidateModifier = nil
        candidateSpoiled = false
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.post(
            name: Self.recordingDidChange, object: self, userInfo: [Self.isRecordingKey: false]
        )
        updateTitle()
    }

    @objc private func windowResigned() {
        stopRecording()
    }

    private func handleEvent(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let code = event.keyCode
            if code == UInt16(kVK_Escape) {
                stopRecording()
                return true
            }
            candidateSpoiled = true
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            // A combo needs ⌃, ⌥ or ⌘. Shift alone is rejected: ⇧A would be
            // registered system-wide and swallow every capital A.
            guard !flags.intersection([.control, .option, .command]).isEmpty else {
                NSSound.beep()
                title = "Use ⌃, ⌥ or ⌘ with a key (Esc to cancel)"
                return true
            }
            var carbonMods: UInt32 = 0
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }

            let shortcut = Shortcut(kind: .combo, keyCode: code, carbonModifiers: carbonMods)
            commit(shortcut)
            return true
        }

        if event.type == .flagsChanged {
            let code = event.keyCode
            guard Shortcut.modifierKeyCodes.contains(code) else { return false }
            let isDown = Shortcut.isModifierDown(keyCode: code, rawFlags: UInt64(event.modifierFlags.rawValue))

            if isDown {
                if candidateModifier == nil {
                    candidateModifier = code
                    candidateSpoiled = false
                } else if candidateModifier != code {
                    // A second modifier joined: this is the start of a combo
                    // like ⌃⌥Space, not a lone modifier.
                    candidateSpoiled = true
                }
            } else if code == candidateModifier {
                let spoiled = candidateSpoiled
                candidateModifier = nil
                candidateSpoiled = false
                if !spoiled {
                    commit(Shortcut(kind: .modifier, keyCode: code, carbonModifiers: 0))
                }
            }
            // Never swallow modifier changes: the window still needs them.
            return false
        }
        return false
    }

    private func commit(_ shortcut: Shortcut) {
        currentShortcut = shortcut
        stopRecording()
        onShortcutChange?(shortcut)
    }

    private func updateTitle() {
        title = currentShortcut.displayTitle
    }
}
