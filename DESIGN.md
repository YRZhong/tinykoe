# TinyKoe Design

TinyKoe is a minimal rewrite of [Koe](https://github.com/missuo/koe): hold a shortcut, speak, release, and the transcript is pasted into the frontmost app.

- Pure Swift + AppKit, 0% SwiftUI; the only third-party dependency is Sparkle (auto-update)
- No config files: settings live in `UserDefaults`, the API key in the Keychain, usage in `usage.json`
- UI language: English
- Bundle ID: `sb.moe.tinykoe`, macOS 14+, Apple Silicon
- Build: XcodeGen + Makefile; the update feed is `appcast.xml` on GitHub Releases

## 1. Recognition engines

| Engine | Auth | Protocol | Context / hotwords |
|---|---|---|---|
| **Doubao IME** (default, free) | Automatic device registration on first use, `device_id` stored in UserDefaults; the WebSocket uses the IME's built-in app key | Protobuf over WebSocket, Opus audio, 20 ms per frame | Not supported |
| **Doubao ASR** (Pay-as-you-go and Agent Plan) | `X-Api-Key` | Volcengine binary protocol, gzip, PCM 200 ms per packet | Supported |

### 1.1 Doubao ASR

The user enters a single API key. The billing plan is detected from the key, so there is nothing to choose:

| Key | Plan | Endpoint |
|---|---|---|
| Starts with `ark-` | Agent Plan | `wss://openspeech.bytedance.com/api/v3/plan/sauc/bigmodel_async` |
| Anything else | Pay-as-you-go | `wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async` |

- The resource ID is fixed to `volc.seedasr.sauc.duration` (Doubao Streaming ASR 2.0).
- Endpoints are hard-coded with no custom URL, so nobody accidentally uses `ark.cn-beijing.volces.com` (which is billed extra).
- The legacy console credentials (`X-Api-App-Key` / `X-Api-Access-Key`) are not supported.
- `enable_itn`, `enable_punc`, `enable_ddc` and `enable_nonstream` (second-pass recognition) are always on.
- The key is stored under a single Keychain account, `doubao-asr`. Keys that earlier builds stored per plan are migrated on first read.
- A failed handshake is mapped from its HTTP status to a readable error: 401 → invalid key, 403 → the key has no access to Streaming ASR 2.0, 429 → rate limited or quota exhausted.
- The **Test** button in Settings connects, sends 200 ms of silence and waits for the server's final result, so it only reports success when the key, endpoint and resource all work end to end.

### 1.2 Context and hotwords (Doubao ASR only)

Hotwords and context go into the same `request.corpus.context` JSON string, and both take effect together (verified):

```json
{
  "hotwords": [{"word": "TinyKoe"}, {"word": "Sparkle"}],
  "context_type": "dialog_ctx",
  "context_data": [
    {"text": "<text before the cursor>"},
    {"text": "<selected text>"},
    {"text": "<text after the cursor>"},
    {"text": "<visible window text>"},
    {"text": "<App — window title>"},
    {"image_url": "data:image/jpeg;base64,..."}
  ]
}
```

- **Hotwords**: a text box on the Provider tab, one term per line. Hotwords passed inline are limited to about 100 tokens on the bidirectional streaming endpoint. Below the box, the term count and an estimated token count update live (CJK ≈ 1 token per character, other text ≈ 1 token per 4 characters). Past the limit the line turns orange and says how many trailing terms will not be sent; terms are sent in order until the budget is used up.
- **Window context** (`Send window context`, on by default): captured through the Accessibility API when the shortcut is pressed, in parallel with recording and connecting.
  - Reads the focused element's `AXValue` + `AXSelectedTextRange` and takes about 300 characters before the cursor, the selection, and about 100 characters after it.
  - When the input's content is not available (terminals, some Electron apps), walks the window to a limited depth (≤ 6 levels, ≤ 120 nodes) and collects visible static text.
  - Electron apps are detected by the presence of `Electron Framework.framework` inside the `.app`, not by guessing from the bundle ID. They only build their accessibility tree after `AXManualAccessibility` is set, and they build it asynchronously, so the flag is set as soon as such an app is activated; by the time the user starts speaking, the content is readable.
  - Nothing is read while a password field (subrole `AXSecureTextField`) has focus, and password fields are skipped during the window walk.
  - `context_data` is ordered newest to oldest and kept within 800 tokens.
  - **Time budget**: text gets at most 150 ms and the screenshot at most 600 ms, independently. On timeout the result is dropped without waiting for the slow task. Each AX call has an 80 ms messaging timeout, so a hung frontmost app cannot stall recording.
- **Protocol parsing**: all server data is treated as untrusted. Length fields in both protobuf and Volcengine binary frames are range-checked first; malformed data yields a protocol error instead of crashing the process.
- **Screenshot context** (`Include screenshot`, off by default): ScreenCaptureKit captures the frontmost app's topmost window (chosen by window-server z-order, not by the order SCShareableContent happens to return), with the long edge capped at 1280 px and the JPEG at ≤ 360 KB (lower quality first, then really downscale the pixels). It is sent as a data URL in `image_url`. Turning the switch on without Screen Recording permission immediately triggers the system prompt.
  - **Test result**: the server accepts both a data URL and raw base64 without errors, but no effect on recognition was observed. Text context, by contrast, has a very clear effect (all proper nouns corrected).

## 2. Triggers

The user picks one of three modes in Settings:

| Mode | Action |
|---|---|
| **Hold** | Hold to talk, release to finish (a hold under 200 ms is a misfire, see 2.1) |
| **Tap** | Tap once to start, tap again to finish |
| **Double-tap** | Tap twice to start (the second press within 350 ms of the first release, neither a hold), tap once to finish |

- The shortcut is either a single modifier key (Fn, left/right ⌥ ⌘ ⌃ ⇧) or a key combination (e.g. ⌥Space).
  - Left and right modifiers are told apart: key down/up is read from the device-specific left/right flag bits rather than the generic ⌥ flag. For example, with Right ⌥ as the trigger, releasing it while Left ⌥ is held is still recognized as a release.
  - A combination must include ⌃, ⌥ or ⌘. Shift-only combinations (e.g. ⇧A) are rejected, since they would intercept every capital A system-wide.
- **Single modifier**: a listen-only CGEventTap (flagsChanged only) is the only source of modifier events. Without Accessibility permission no tap is created at all; NSEvent monitors serve as a fallback, permission is checked every 1.5 s, and the app switches to the tap once granted. A flagsChanged-only tap needs no Input Monitoring permission.
  - TCC ties each grant to the app's code signature. An Input Monitoring entry made for a differently signed build (e.g. a local dev build pinned to its cdhash) acts as a denial, although System Settings still shows the switch as on; macOS then creates the tap but keeps disabling it. Fix: `tccutil reset ListenEvent sb.moe.tinykoe`.
  - If the tap is disabled and cannot be revived three times in a row (outside Secure Event Input), the app falls back to the NSEvent monitors and tries the tap again after a minute, so the shortcut keeps working either way. Tap creation failing is not used as the signal, because on macOS 26 a tap can be created without permission yet never receive a key event. The two sources never run together, so out-of-order events cannot turn one press into two.
  - macOS disables every keyboard tap while Secure Event Input is on (any focused password field, including the API key field in Settings) and sends no notification when it ends. A watchdog checks the tap every second and re-enables it, or recreates it, once secure input is off.
  - Replaced taps are invalidated, not just disabled, so they do not pile up in the window server.
  - Chord detection (the modifier used with another key) uses NSEvent keyDown monitors, which need only Accessibility; a listen-only tap would need the separate Input Monitoring permission to see keyDown. The Globe key event (key code 179) that macOS sends after a short Fn tap is ignored.
- **Key combination**: Carbon `RegisterEventHotKey`, intercepted system-wide so it never reaches the frontmost app, and no Accessibility permission needed.
- **Recording a shortcut**: a pressed modifier is only a candidate; pressing a regular key next records a combination, and releasing the modifier alone records a single-modifier shortcut. Global shortcut listening is paused while recording, and recording ends automatically when the window loses focus.
- `Start Dictation` / `Stop Dictation` in the menu bar also start and stop dictation.

### 2.1 Cancel and misfires

- **Esc cancels** in all three modes. Pressing Esc during a session immediately stops recording, disconnects and closes the HUD; nothing is pasted and no usage is recorded. The HUD's cancel button does the same.
  - Implementation: a Carbon hotkey for Esc is registered only while a session is active and unregistered when it ends, so Esc is intercepted only during a session.
- **Hold misfire**: releasing within 200 ms counts as a misfire and is silently discarded.
- **Modifier used in a chord**: when the shortcut is a single modifier (e.g. Right ⌥) and another key is pressed while it is held (e.g. ⌥A), it is treated as an ordinary key combination and the recording is silently discarded.
- Misfires and chords **only discard a session that is still recording**. A session that has been released and is waiting for its result is left alone, so an accidental shortcut press never throws away what was said.

## 3. Output: Paste & restore

1. Back up the entire clipboard.
2. Write the transcript marked with `org.nspasteboard.TransientType` so clipboard managers ignore it.
3. Post ⌘V at the session level from a private event source, so it does not combine with modifiers the user is holding.
4. Optional `Press Return after paste`: press Return 150 ms later (giving Electron / web apps time to insert the text asynchronously), after checking again that the frontmost app has not changed.
5. After 1.5 s, restore the original contents if the clipboard was not changed in the meantime.

The text is **copied without pasting** (the HUD shows `Copied` and the text stays on the clipboard) when:

- the frontmost app differs from the one where recording started;
- Accessibility permission is missing;
- Secure Event Input is on (a password field has focus, or a terminal has Secure Keyboard Entry enabled). The system drops synthetic key events then, so a paste would always fail.

## 4. A session

```
Press ───┬─ Recorder.start()            audio goes into a buffer first
         ├─ ContextCapture              (in parallel, with a time budget)
         └─ Provider.connect(context)   once connected, replay buffered audio in order, then stream live
Speaking    HUD shows the level meter + live text
Release ──── Recorder.stop() → finishInput() after the captured tail is sent → wait for the final result (up to 6 s)
         └─ Paster → UsageStore.record(chars, seconds) → HUD ✓
Esc ──────── any phase: cancel everything
Misfire ──── recording phase only: silently discard
```

- **Threading**: session state is only read and written on the main thread. Audio format conversion happens on the audio thread, and converted chunks are handed back to the main thread in capture order; provider events are also handled on the main thread.
- **Keep results on error**: if recognition fails or the server disconnects early, any text already recognized is still pasted or copied, and the HUD shows an orange `Pasted partial result` / `Copied partial result`. An error is reported only when there is no text at all.
- **Timeout**: with no final result 6 s after release, the last interim result is used; with no interim result either, `No response from server` is shown.
- Optional: mute system output while recording (`Mute audio while recording`), and play sounds on start / completion / error (`Sound effects`).

## 5. UI

- **Menu bar**: SF Symbol `waveform`, red while recording, translucent while recognizing. Menu items:
  - `Start Dictation` / `Stop Dictation`
  - Current shortcut and trigger mode, today's character count and streak (read-only)
  - `Engine` submenu: Doubao IME (Free) / Doubao ASR
  - `Usage & Activity…`, `Settings…`, `Check for Updates…`, `About TinyKoe`, `Quit TinyKoe`
- **HUD**: a non-activating `NSPanel` centered at the bottom of the screen.
  - While recording: a level waveform in the middle, live text that grows upward (fading out at the top when long, showing only the tail), plus cancel and done buttons.
  - Status pill: Finishing… / ✓ Pasted / Copied / partial result (orange) / error (red). If nothing has been recognized yet at release, `Finishing…` is shown as a placeholder.
- **Settings window**: four tabs; changes apply immediately. The API key is written to the Keychain 0.6 s after typing stops or when the field loses focus, not on every keystroke.
  - No input is focused when the window opens or a tab is switched; clicking empty space ends editing.
  - The app has a hidden main menu (Edit / Window) so ⌘C ⌘V ⌘A ⌘Z and ⌘W work in text fields.
  - **General**: Shortcut, Trigger Mode; Sound effects, Mute audio while recording, Press Return after paste, Launch at login; permission status (Microphone / Accessibility / Screen Recording), refreshed when the app becomes active again
  - **Provider**: Engine; API Key (with show/hide and Test); Send window context, Include screenshot, Hotwords
  - **Usage**: overview numbers + heatmap
  - **About**: version, check for updates, GitHub

## 6. Usage heatmap

- Aggregated per day only; no transcript text is ever stored: `{"2026-12-18": {"sessions": 32, "chars": 1240, "seconds": 410}}`
- Stored at `~/Library/Application Support/tinykoe/usage.json`; can be cleared from the Usage tab.
- Shown on the Usage tab of the Settings window: a 53-week × 7-day grid with 5 levels by **character count** (quartiles of the non-zero days).
- Overview: Today, Total, Speaking time, Streak; hovering a cell shows that day's details.

## 7. Code layout

```
TinyKoe/
├─ App/        main.swift, AppDelegate.swift
├─ Session/    SessionController.swift
├─ Audio/      Recorder.swift, SystemMuter.swift, SoundEffects.swift
├─ ASR/        ASRProvider.swift, Gzip.swift
│  ├─ DoubaoIME/  DoubaoIMEProvider.swift, Protobuf.swift, DeviceRegistry.swift, OpusEncoder.swift
│  └─ Doubao/     DoubaoProvider.swift, BinaryFrame.swift
├─ Context/    ContextCapture.swift, WindowScreenshot.swift
├─ Input/      Shortcut.swift, HotkeyMonitor.swift
├─ Output/     Paster.swift
├─ Usage/      UsageStore.swift
├─ UI/         StatusItemController.swift, HeatmapView.swift, HUDPanel.swift,
│              SettingsWindowController.swift, ShortcutField.swift
└─ Support/    Settings.swift, Keychain.swift, Permissions.swift, Log.swift,
               Updater.swift, TokenEstimate.swift
```

## 8. Technology choices

| Need | Choice |
|---|---|
| WebSocket | `URLSessionWebSocketTask` |
| Opus | `AVAudioConverter` → `kAudioFormatOpus` (built into the system) |
| gzip | System zlib (`import zlib`) |
| Protobuf | Hand-written encoder/decoder |
| Recording | `AVAudioEngine` input tap → 16 kHz Int16 mono |
| Launch at login | `SMAppService.mainApp` |
| Screenshot | ScreenCaptureKit `SCScreenshotManager` |
| Auto-update | Sparkle 2 (EdDSA-signed, checks once a day) |
