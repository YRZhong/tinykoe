# TinyKoe

**Hold a key, speak, let go. Your words appear wherever you're typing.**

TinyKoe is a tiny voice-input app for macOS that lives in your menu bar. Press your shortcut, talk, and the transcript is pasted straight into the app you're using: your editor, chat, browser or terminal. It is a minimal rewrite of [Koe](https://github.com/missuo/koe) in pure Swift and AppKit.

[Website](https://tiny.koe.li) · [Download](https://github.com/missuo/tinykoe/releases/latest) · [Design notes](DESIGN.md)

## Highlights

- **Free out of the box.** The default engine, Doubao IME, needs no account and no API key.
- **Bring your own key.** Use Doubao ASR or OpenAI's latest transcription models (`gpt-live-transcribe` and `gpt-transcribe`) with your own API key.
- **Context-aware accuracy.** With your own key, TinyKoe sends the text around your cursor and your own hotwords along with the audio, so names and jargon come out right.
- **Pastes where you are.** The transcript is pasted into the frontmost app and your clipboard is restored afterwards.
- **Your shortcut, your way.** Use a single modifier like Fn or Right ⌥, or a combination like ⌥Space. Choose hold-to-talk, tap, or double-tap.
- **Tiny and native.** Swift + AppKit, no SwiftUI, no Electron, about 5 MB. Settings live in `UserDefaults`, API keys in the Keychain; there are no config files.
- **See your streak.** A GitHub-style heatmap shows how much you dictate each day.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon Mac

## Install

1. Download the latest `TinyKoe-x.y.z-arm64.dmg` from [Releases](https://github.com/missuo/tinykoe/releases/latest).
2. Open it and drag **tinykoe.app** into **Applications**.
3. Launch TinyKoe. A waveform icon appears in the menu bar.
4. Grant the permissions it asks for (see [Permissions](#permissions)).

TinyKoe is signed with a Developer ID and notarized by Apple, and it updates itself through [Sparkle](https://sparkle-project.org). Use **Check for Updates…** in the menu at any time.

## Usage

1. Hold your shortcut (Right ⌥ by default) and speak.
2. Let go. TinyKoe finishes recognizing and pastes the text into the app you were typing in.

While dictating, a small HUD at the bottom of the screen shows a live waveform and the words as they are recognized.

| Mode | How it works |
|---|---|
| **Hold** | Hold to talk, release to finish. A press shorter than 200 ms is ignored as a misfire. |
| **Tap** | Tap once to start, tap again to finish. |
| **Double-tap** | Tap twice quickly to start, tap once to finish. |

Press **Esc** at any time to cancel; nothing is pasted. If you use a single modifier as the shortcut and press another key while holding it (say ⌥A), TinyKoe treats it as a normal key combination and stays out of the way.

## Speech engines

Pick the engine in **Settings → Provider**, or from the **Engine** submenu in the menu bar.

### Doubao IME (default, free)

The engine behind the Doubao input method. It works immediately, with no sign-up and no key.

### Doubao ASR (your own key, higher accuracy)

Doubao Streaming Speech Recognition 2.0 (resource `volc.seedasr.sauc.duration`) on Volcengine, used with your own API key. Paste the key into **Settings → Provider** and press **Test** to check it end to end.

Both billing plans work, and TinyKoe picks the right endpoint from the key itself:

| Key | Plan |
|---|---|
| Starts with `ark-` | Agent Plan |
| Anything else | Pay-as-you-go |

### OpenAI (your own key)

OpenAI's current transcription models, used with your own [OpenAI API key](https://platform.openai.com/api-keys). Paste the key into **Settings → Provider**, pick a model, and press **Test**.

| Model | How it works |
|---|---|
| `gpt-live-transcribe` (default) | Realtime API. Text appears in the HUD while you speak, like the Doubao engines. |
| `gpt-transcribe` | Transcriptions API. The recording is uploaded when you let go and the result arrives a moment later. OpenAI recommends it for the best accuracy, and it costs less per minute. |

Both models are billed to your OpenAI account; see [OpenAI pricing](https://developers.openai.com/api/docs/pricing).

### Context and hotwords

With Doubao ASR or OpenAI you also get:

- **Window context.** The text before and after your cursor, your selection, the visible window text and the window title are sent with the audio. This is what fixes names and technical terms. OpenAI receives it as the transcription `prompt`.
- **Hotwords.** Your own list of terms, one per line, sent as Doubao hotwords or OpenAI `keywords`. A counter shows how much of the ~100-token budget you are using.
- **Screenshot context** (Doubao ASR only; optional, off by default). Attaches a compressed screenshot of the active window. In our tests it had no visible effect on recognition, so leaving it off is fine.

Nothing is read from a focused password field, ever.

## Output: paste and restore

Before pasting, TinyKoe puts a space where Chinese or Japanese text meets English words or numbers (`在GitHub上` → `在 GitHub 上`), whichever engine you use. It never adds a second space, never pads punctuation, and can be turned off with **Space between Chinese and English** in **Settings → General**.

1. TinyKoe saves your current clipboard.
2. It puts the transcript on the clipboard, marked as transient so clipboard managers skip it, and presses ⌘V for you.
3. Optionally it presses Return afterwards (**Press Return after paste**), handy for chat apps.
4. 1.5 seconds later it puts your original clipboard back.

If you switched apps while speaking, or a password field has secure input on, TinyKoe only copies the text instead of pasting it, and the HUD says **Copied**.

## Permissions

| Permission | Why |
|---|---|
| **Microphone** | To hear you. |
| **Accessibility** | To detect single-modifier shortcuts, paste with ⌘V, and read the text around your cursor. |
| **Screen Recording** | Optional. Only used if you turn on screenshot context. |

Key combinations such as ⌥Space work even before Accessibility is granted.

## Privacy

- Audio is sent to the engine you choose (Doubao IME, Doubao ASR or OpenAI) and nowhere else.
- Window context is only sent with Doubao ASR or OpenAI, screenshots only with Doubao ASR, and only when you enable them.
- Usage statistics are counts per day (sessions, characters, seconds) stored locally in `~/Library/Application Support/tinykoe/usage.json`. No transcript text is ever stored. You can clear the stats in **Settings → Usage**.
- Your API keys stay in the macOS Keychain.

## Goals and scope

TinyKoe has one job: press a key, speak, and get your words where you are typing. The goal is to stay **small, simple and fast**, and that means saying no to most things:

- **Few engines.** A free default plus a small number of engines you bring your own key for. A new provider has to be clearly better than the ones already here, not just different.
- **Few features and settings.** Each one has to earn its place in everyday dictation. Anything that makes the app heavier, slower or harder to understand stays out.
- **Requests that add complexity will usually be declined**, even good ideas. If you want a fuller toolbox (LLM rewriting, custom prompts, more providers), [Koe](https://github.com/missuo/koe) is the full-featured sibling.

Bug reports and fixes that keep TinyKoe small are always welcome.

## Building from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/missuo/tinykoe.git
cd tinykoe
make run        # generate the project, build Release, and launch it
make install    # same, but install into /Applications
```

macOS ties permissions to the app's code signature. To avoid granting them again after every rebuild, create a local signing identity once:

```sh
bash scripts/setup-codesign-identity.sh
```

The Makefile picks it up automatically and falls back to ad-hoc signing when it isn't there.

Releases are built by GitHub Actions: pushing a `vX.Y.Z` tag that matches `MARKETING_VERSION` in `project.yml` builds, signs, notarizes and publishes the DMG, the ZIP and the Sparkle appcast.

## Project layout

```
TinyKoe/
├─ App/        Entry point and app delegate
├─ Session/    One dictation, from key press to paste
├─ Audio/      Recording, system mute, sound effects
├─ ASR/        Doubao IME (protobuf + Opus), Doubao ASR (binary protocol), OpenAI (Realtime + Transcriptions)
├─ Context/    Accessibility text capture and window screenshots
├─ Input/      Shortcuts and the hotkey monitor
├─ Output/     Paste and clipboard restore
├─ Usage/      Daily usage store
├─ UI/         Menu bar, HUD, settings window, heatmap
└─ Support/    Settings, Keychain, permissions, logging, updater
```

See [DESIGN.md](DESIGN.md) for how each part works and why.

## Acknowledgements

- [Koe](https://github.com/missuo/koe), the original app TinyKoe is based on
- [Sparkle](https://sparkle-project.org) for updates
