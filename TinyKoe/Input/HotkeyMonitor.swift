import AppKit
import Carbon
import CoreGraphics
import Foundation

/// Monitors global hotkeys using:
/// - A passive `CGEventTap` for single modifier keys. NSEvent global/local
///   monitors are only a fallback while the tap cannot be created (no
///   Accessibility yet); the two never run together, because events from two
///   independent sources can interleave out of order and turn one physical
///   tap into two logical ones.
/// - Carbon `RegisterEventHotKey` for key combinations (intercepted system-wide, no AX permission needed)
/// - Temporary Carbon `RegisterEventHotKey` for Esc while a recording session is active
///
/// Listening is suspended while a `ShortcutField` is recording a new shortcut.
final class HotkeyMonitor {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    /// Esc: cancel the session in any phase.
    var onCancel: (() -> Void)?
    /// Trigger misfire (hold too short, or the modifier used in a chord):
    /// discard the session only if it is still listening.
    var onDiscard: (() -> Void)?

    var currentShortcut: Shortcut { shortcut }
    var currentTriggerMode: TriggerMode { triggerMode }

    private static let shortcutHotKeyID: UInt32 = 1
    private static let escapeHotKeyID: UInt32 = 2
    private static let signature: OSType = 0x544B4F45 // "TKOE"
    private static let doubleTapWindow: TimeInterval = 0.30
    private static let holdMinDuration: TimeInterval = 0.20

    private var shortcut: Shortcut = Settings.shared.shortcut
    private var triggerMode: TriggerMode = Settings.shared.triggerMode

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var axPollTimer: Timer?

    private var carbonHandler: EventHandlerRef?
    private var comboHotKeyRef: EventHotKeyRef?
    private var escapeHotKeyRef: EventHotKeyRef?

    private var isKeyDown = false
    private var isSessionActive = false
    private var keyDownTime: Date?
    private var lastTapTime: Date?
    private var otherKeyPressedDuringModifier = false
    private var isSuspended = false
    private var isStarted = false

    init() {
        installCarbonHandler()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortcutRecordingChanged(_:)),
            name: ShortcutField.recordingDidChange,
            object: nil
        )
    }

    @objc private func shortcutRecordingChanged(_ note: Notification) {
        let recording = (note.userInfo?[ShortcutField.isRecordingKey] as? Bool) ?? false
        guard recording != isSuspended else { return }
        isSuspended = recording
        resetState()
        stopShortcutListeners()
        if !recording && isStarted {
            startShortcutListeners()
        }
        Log.input.info("Hotkey listening \(recording ? "suspended" : "resumed", privacy: .public) for shortcut recording")
    }

    deinit {
        stop()
        if let handler = carbonHandler {
            RemoveEventHandler(handler)
        }
    }

    func reload(shortcut: Shortcut, triggerMode: TriggerMode) {
        self.shortcut = shortcut
        self.triggerMode = triggerMode
        resetState()
        stopShortcutListeners()
        if isStarted && !isSuspended {
            startShortcutListeners()
        }
    }

    func start() {
        isStarted = true
        reload(shortcut: Settings.shared.shortcut, triggerMode: Settings.shared.triggerMode)
    }

    func stop() {
        isStarted = false
        stopShortcutListeners()
        unregisterEscape()
    }

    func setSessionActive(_ active: Bool) {
        isSessionActive = active
        if active {
            registerEscape()
        } else {
            unregisterEscape()
        }
    }

    private func resetState() {
        isKeyDown = false
        keyDownTime = nil
        lastTapTime = nil
        otherKeyPressedDuringModifier = false
    }

    private func startShortcutListeners() {
        switch shortcut.kind {
        case .modifier:
            startEventTap()
            if eventTap == nil {
                // Fallback until Accessibility is granted and the tap exists.
                startNSEventMonitors()
                startAXRetryTimerIfNeeded()
            }
        case .combo:
            registerComboHotKey()
        }
    }

    private func stopShortcutListeners() {
        axPollTimer?.invalidate()
        axPollTimer = nil

        stopNSEventMonitors()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil

        if let ref = comboHotKeyRef {
            UnregisterEventHotKey(ref)
            comboHotKeyRef = nil
        }
    }

    // MARK: - NSEvent Global + Local Monitors (always-on coverage for single modifiers)

    private func startNSEventMonitors() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
            return event
        }
        Log.input.info("NSEvent monitors started for modifier \(self.shortcut.displayTitle, privacy: .public)")
    }

    private func stopNSEventMonitors() {
        if let g = globalMonitor {
            NSEvent.removeMonitor(g)
            globalMonitor = nil
        }
        if let l = localMonitor {
            NSEvent.removeMonitor(l)
            localMonitor = nil
        }
    }

    private func handleNSEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            handleOtherKeyDown()
            return
        }
        guard event.type == .flagsChanged else { return }
        let code = event.keyCode
        guard code == shortcut.keyCode else { return }
        let down = Shortcut.isModifierDown(keyCode: code, rawFlags: UInt64(event.modifierFlags.rawValue))
        handleModifierTransition(down: down)
    }

    // MARK: - Passive CGEventTap (recreated automatically once Accessibility is granted)

    private func startAXRetryTimerIfNeeded() {
        axPollTimer?.invalidate()
        guard eventTap == nil else { return }

        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard Permissions.accessibilityGranted else { return }
            Log.input.info("Accessibility granted; switching to CGEventTap")
            self.recreateEventTap()
            if self.eventTap != nil {
                // The tap is now the single source of modifier events.
                self.stopNSEventMonitors()
                self.isKeyDown = false
                timer.invalidate()
                self.axPollTimer = nil
            }
        }
    }

    private func recreateEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil
        startEventTap()
    }

    private func startEventTap() {
        // Without Accessibility, macOS 26 can still hand back a non-nil
        // listen-only tap that never receives a single key event. Treating
        // that as success would skip the NSEvent fallback and the permission
        // poll, leaving the shortcut dead. Only create the tap once granted.
        guard Permissions.accessibilityGranted else {
            Log.input.info("Accessibility not granted; using NSEvent monitors until it is")
            return
        }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            monitor.handleTapEvent(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) else {
            Log.input.info("CGEventTap creation failed; falling back to NSEvent monitors")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        Log.input.info("CGEventTap started for modifier \(self.shortcut.displayTitle, privacy: .public)")
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        if type == .keyDown {
            handleOtherKeyDown()
            return
        }

        guard type == .flagsChanged else { return }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard code == shortcut.keyCode else { return }

        let down = Shortcut.isModifierDown(keyCode: code, rawFlags: event.flags.rawValue)
        handleModifierTransition(down: down)
    }

    private func handleOtherKeyDown() {
        guard isKeyDown, !otherKeyPressedDuringModifier else { return }
        otherKeyPressedDuringModifier = true
        if triggerMode == .hold {
            // The modifier is being used as part of a chord (e.g. ⌥A). Only a
            // session this press started — i.e. one still listening — is
            // discarded; a finishing dictation is left alone.
            Log.input.debug("Other key pressed during modifier hold; discarding")
            DispatchQueue.main.async { [weak self] in
                self?.onDiscard?()
            }
        }
    }

    private func handleModifierTransition(down: Bool) {
        // Deduplicated across CGEventTap + NSEvent monitors via `isKeyDown`
        if down && !isKeyDown {
            isKeyDown = true
            otherKeyPressedDuringModifier = false
            handlePress()
        } else if !down && isKeyDown {
            isKeyDown = false
            handleRelease()
        }
    }

    // MARK: - Carbon Event HotKeys (combos + Esc)

    private func installCarbonHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userInfo in
                guard let event, let userInfo else { return noErr }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return noErr }
                let kind = GetEventKind(event)
                monitor.handleCarbonHotKey(id: hotKeyID.id, pressed: kind == UInt32(kEventHotKeyPressed))
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            userInfo,
            &carbonHandler
        )
        if status != noErr {
            Log.input.error("Failed to install Carbon event handler: \(status)")
        }
    }

    private func registerComboHotKey() {
        let id = EventHotKeyID(signature: Self.signature, id: Self.shortcutHotKeyID)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            shortcut.carbonModifiers,
            id,
            GetEventDispatcherTarget(),
            0,
            &comboHotKeyRef
        )
        if status != noErr {
            Log.input.error("Failed to register combo hotkey: \(status)")
        } else {
            Log.input.info("Carbon hotkey registered: \(self.shortcut.displayTitle, privacy: .public)")
        }
    }

    private func registerEscape() {
        guard escapeHotKeyRef == nil else { return }
        let id = EventHotKeyID(signature: Self.signature, id: Self.escapeHotKeyID)
        RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            id,
            GetEventDispatcherTarget(),
            0,
            &escapeHotKeyRef
        )
    }

    private func unregisterEscape() {
        if let ref = escapeHotKeyRef {
            UnregisterEventHotKey(ref)
            escapeHotKeyRef = nil
        }
    }

    private func handleCarbonHotKey(id: UInt32, pressed: Bool) {
        if id == Self.escapeHotKeyID {
            if pressed && isSessionActive {
                DispatchQueue.main.async { [weak self] in
                    self?.onCancel?()
                }
            }
            return
        }

        if id == Self.shortcutHotKeyID {
            if pressed {
                otherKeyPressedDuringModifier = false
                handlePress()
            } else {
                handleRelease()
            }
        }
    }

    // MARK: - Trigger state machine

    private func handlePress() {
        let now = Date()
        keyDownTime = now

        switch triggerMode {
        case .hold:
            DispatchQueue.main.async { [weak self] in
                self?.onStart?()
            }
        case .tap:
            if shortcut.kind == .combo {
                if isSessionActive {
                    DispatchQueue.main.async { [weak self] in self?.onStop?() }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.onStart?() }
                }
            }
        case .doubleTap:
            if isSessionActive {
                lastTapTime = nil
                DispatchQueue.main.async { [weak self] in self?.onStop?() }
            }
        }
    }

    private func handleRelease() {
        let now = Date()
        let held = keyDownTime.map { now.timeIntervalSince($0) } ?? 0
        keyDownTime = nil

        if otherKeyPressedDuringModifier {
            otherKeyPressedDuringModifier = false
            return
        }

        switch triggerMode {
        case .hold:
            if held < Self.holdMinDuration {
                Log.input.debug("Hold too short (\(Int(held * 1000))ms); discarding")
                DispatchQueue.main.async { [weak self] in self?.onDiscard?() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.onStop?() }
            }
        case .tap:
            if shortcut.kind == .modifier {
                if isSessionActive {
                    DispatchQueue.main.async { [weak self] in self?.onStop?() }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.onStart?() }
                }
            }
        case .doubleTap:
            guard !isSessionActive else { return }
            if let last = lastTapTime, now.timeIntervalSince(last) <= Self.doubleTapWindow {
                lastTapTime = nil
                DispatchQueue.main.async { [weak self] in self?.onStart?() }
            } else {
                lastTapTime = now
            }
        }
    }
}
