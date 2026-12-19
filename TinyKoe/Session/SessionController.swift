import AppKit
import Foundation
import TinyKoeKit

/// Drives one dictation at a time: recorder → ASR provider → paste.
///
/// Threading: every method and callback runs on the main thread. The recorder
/// delivers PCM on main, provider events are hopped to main, and the async
/// connect work resumes on the main actor, so session state never races.
final class SessionController {
    enum State {
        case idle
        case listening
        case finishing
    }

    var onStateChange: ((State) -> Void)?

    private let recorder = Recorder()
    private let systemMuter = SystemMuter()
    private let hud: HUDPanel
    private let hotkeyMonitor: HotkeyMonitor

    private var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    private var provider: ASRProvider?
    private var providerConnected = false
    /// Audio captured before the provider connected, replayed in order.
    private var bufferedPCM: [Data] = []
    /// The user released / stopped; finish the input once connected.
    private var finishRequested = false
    /// `finishInput()` has been sent; later audio must not reach the provider.
    private var inputFinished = false
    private var latestText = ""
    private var frontmostPID: pid_t?
    private var sessionStartTime: Date?
    private var finishTimer: Timer?
    private var activeSessionID = UUID()

    init(hud: HUDPanel, hotkeyMonitor: HotkeyMonitor) {
        self.hud = hud
        self.hotkeyMonitor = hotkeyMonitor

        recorder.onPCM = { [weak self] data in
            self?.handlePCM(data)
        }
        recorder.onLevel = { [weak self] level in
            self?.hud.updateLevel(level)
        }
        hud.onCancelClick = { [weak self] in
            self?.cancelSession()
        }
        hud.onConfirmClick = { [weak self] in
            self?.stopSession()
        }
    }

    func toggleSession() {
        switch state {
        case .idle:
            startSession()
        case .listening:
            stopSession()
        case .finishing:
            break
        }
    }

    func startSession() {
        guard state == .idle else { return }

        if Permissions.microphoneUndetermined {
            Permissions.requestMicrophone { [weak self] granted in
                if !granted {
                    SoundEffects.shared.playError()
                    self?.hud.showError("Microphone denied")
                }
            }
            return
        }
        guard Permissions.microphoneGranted else {
            SoundEffects.shared.playError()
            hud.showError("Microphone denied")
            return
        }

        let settings = Settings.shared
        let engine = settings.engine
        if engine.needsAPIKey && settings.apiKey(for: engine).isEmpty {
            SoundEffects.shared.playError()
            hud.showError("API key missing")
            return
        }

        let sessionID = UUID()
        activeSessionID = sessionID
        state = .listening
        latestText = ""
        providerConnected = false
        finishRequested = false
        inputFinished = false
        bufferedPCM.removeAll(keepingCapacity: true)
        sessionStartTime = Date()

        let frontApp = NSWorkspace.shared.frontmostApplication
        frontmostPID = frontApp?.processIdentifier
        hotkeyMonitor.setSessionActive(true)
        hud.showListening()

        // Play subtle start chime; if mute-while-recording is enabled, let the brief chime finish (~110ms) before muting.
        SoundEffects.shared.playStart()
        if settings.muteAudioWhileRecording {
            let muteDelay: TimeInterval = settings.playSoundEffects ? 0.11 : 0.0
            if muteDelay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + muteDelay) { [weak self] in
                    guard let self, self.activeSessionID == sessionID, self.state == .listening else { return }
                    self.systemMuter.muteIfNeeded()
                }
            } else {
                systemMuter.muteIfNeeded()
            }
        }

        let newProvider = makeProvider(settings: settings)
        provider = newProvider
        newProvider.onEvent = { [weak self] event in
            DispatchQueue.main.async {
                self?.handleASREvent(event, sessionID: sessionID)
            }
        }

        // Start recording immediately so audio buffers while connecting & capturing context.
        do {
            try recorder.start(sampleRate: newProvider.sampleRate, device: settings.activeMicrophone)
        } catch {
            Log.audio.error("Recorder failed to start: \(error.localizedDescription)")
            abortSession(showError: error.localizedDescription)
            return
        }

        let includeContext = engine.supportsContext && settings.sendWindowContext
        let includeScreenshot = includeContext && engine.supportsScreenshot && settings.includeScreenshot
        let hotwords = engine.supportsHotwords ? settings.hotwords : []

        Task { @MainActor [weak self] in
            let context = await ContextCapture.capture(
                frontmostApp: frontApp,
                hotwords: hotwords,
                includeWindowContext: includeContext,
                includeScreenshot: includeScreenshot
            )
            guard let self, self.isCurrent(sessionID) else { return }

            do {
                try await newProvider.connect(context: context)
            } catch {
                guard self.isCurrent(sessionID) else { return }
                Log.asr.error("Provider connect failed: \(error.localizedDescription)")
                self.abortSession(showError: error.localizedDescription)
                return
            }

            guard self.isCurrent(sessionID) else {
                newProvider.close()
                return
            }
            // Replay the backlog before marking the provider live, so newer
            // audio can never overtake older buffered audio.
            for chunk in self.bufferedPCM {
                newProvider.sendAudio(chunk)
            }
            self.bufferedPCM.removeAll(keepingCapacity: false)
            self.providerConnected = true
            if self.finishRequested {
                self.sendFinishInput()
            }
        }
    }

    func stopSession() {
        guard state == .listening else { return }
        state = .finishing
        recorder.stop()
        systemMuter.restore()
        hud.showFinishing()

        let sessionID = activeSessionID
        // Chunks captured right before `recorder.stop()` are already queued on
        // main; finish the input after them so the tail of speech is kept.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSessionID == sessionID, self.state == .finishing else { return }
            self.finishRequested = true
            if self.providerConnected {
                self.sendFinishInput()
            }
        }

        let audioSeconds = sessionStartTime.map { Date().timeIntervalSince($0) } ?? 0
        let timeout = provider?.finishTimeout(audioSeconds: audioSeconds) ?? 6
        finishTimer?.invalidate()
        finishTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            guard let self, self.activeSessionID == sessionID, self.state == .finishing else { return }
            Log.asr.warning("Finish timed out; using latest interim text")
            if self.latestText.isEmpty {
                self.abortSession(showError: "No response from server")
            } else {
                self.completeSession(text: self.latestText, partial: true)
            }
        }
    }

    /// Esc, the HUD cancel button, or quitting: drop the session in any phase.
    func cancelSession() {
        guard state != .idle else { return }
        Log.app.info("Session cancelled")
        abortSession(showError: nil)
    }

    /// A trigger misfire (hold too short, or the modifier was used as part of
    /// a chord). Only discards a session that is still listening, so a stray
    /// key press can never throw away a dictation that is already finishing.
    func discardListeningSession() {
        guard state == .listening else { return }
        Log.app.info("Session discarded (trigger misfire)")
        abortSession(showError: nil)
    }

    private func isCurrent(_ sessionID: UUID) -> Bool {
        activeSessionID == sessionID && state != .idle
    }

    private func sendFinishInput() {
        guard !inputFinished, let provider else { return }
        inputFinished = true
        provider.finishInput()
    }

    private func handlePCM(_ data: Data) {
        guard state != .idle, !inputFinished else { return }
        if providerConnected, let provider {
            provider.sendAudio(data)
        } else {
            bufferedPCM.append(data)
        }
    }

    private func handleASREvent(_ event: ASREvent, sessionID: UUID) {
        guard isCurrent(sessionID) else { return }

        switch event {
        case .interim(let text), .definite(let text):
            latestText = text
            if state == .listening {
                hud.updateText(Self.format(text))
            }
        case .final(let text):
            if !text.isEmpty { latestText = text }
            if state == .finishing {
                completeSession(text: latestText)
            } else {
                hud.updateText(Self.format(latestText))
            }
        case .closed:
            if state == .finishing {
                completeSession(text: latestText)
            } else {
                // The server ended the session while the user is still talking.
                Log.asr.warning("Server closed the session while listening")
                finishEarly(reason: "Connection closed")
            }
        case .error(let message):
            Log.asr.error("ASR error: \(message, privacy: .public)")
            finishEarly(reason: message)
        }
    }

    /// Ends the session after a failure, keeping whatever was recognized.
    private func finishEarly(reason: String) {
        if latestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            abortSession(showError: reason)
        } else {
            completeSession(text: latestText, partial: true)
        }
    }

    private func completeSession(text: String, partial: Bool = false) {
        finishTimer?.invalidate()
        finishTimer = nil

        let duration = sessionStartTime.map { Date().timeIntervalSince($0) } ?? 0
        let targetPID = frontmostPID
        let cleaned = Self.format(text).trimmingCharacters(in: .whitespacesAndNewlines)

        cleanup()

        guard !cleaned.isEmpty else {
            hud.hide()
            return
        }

        let outcome = Paster.paste(
            cleaned,
            expectedPID: targetPID,
            pressReturn: Settings.shared.pressReturnAfterPaste
        )
        UsageStore.shared.record(chars: cleaned.count, seconds: duration)
        if partial {
            SoundEffects.shared.playError()
        } else {
            SoundEffects.shared.playSuccess()
        }

        switch outcome {
        case .pasted:
            hud.showDone(partial: partial)
        case .copiedOnly:
            hud.showCopied(partial: partial)
        }
    }

    private func abortSession(showError: String?) {
        finishTimer?.invalidate()
        finishTimer = nil
        cleanup()
        if let msg = showError {
            SoundEffects.shared.playError()
            hud.showError(msg)
        } else {
            hud.hide()
        }
    }

    private func cleanup() {
        recorder.stop()
        systemMuter.restore()
        provider?.onEvent = nil
        provider?.close()
        provider = nil
        providerConnected = false
        finishRequested = false
        inputFinished = false
        bufferedPCM.removeAll(keepingCapacity: false)
        hotkeyMonitor.setSessionActive(false)
        state = .idle
    }

    /// Output formatting applied to every engine's text.
    private static func format(_ text: String) -> String {
        Settings.shared.spaceBetweenCJKAndLatin ? CJKSpacing.apply(text) : text
    }

    private func makeProvider(settings: Settings) -> ASRProvider {
        switch settings.engine {
        case .doubaoIME:
            return DoubaoIMEProvider()
        case .doubaoASR:
            return DoubaoProvider(apiKey: settings.apiKey)
        case .openAI:
            switch settings.openAIModel {
            case .live: return OpenAIRealtimeProvider(apiKey: settings.openAIKey)
            case .transcribe: return OpenAITranscribeProvider(apiKey: settings.openAIKey)
            }
        case .gemini:
            switch settings.geminiModel {
            case .live: return GeminiLiveProvider(apiKey: settings.geminiKey)
            case .transcribe: return GeminiTranscribeProvider(apiKey: settings.geminiKey)
            }
        }
    }
}
