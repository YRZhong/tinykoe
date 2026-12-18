import AppKit
import Carbon
import CoreGraphics
import Foundation

enum Paster {
    enum Outcome {
        case pasted
        case copiedOnly
    }

    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let restoreDelay: TimeInterval = 1.5
    /// Electron and web apps insert pasted text asynchronously; Return sent
    /// too soon submits before the text lands.
    private static let returnDelay: TimeInterval = 0.15

    /// Pastes `text` into the frontmost app if it matches `expectedPID` and
    /// Accessibility permission is granted. Otherwise copies to the pasteboard only.
    static func paste(
        _ text: String,
        expectedPID: pid_t?,
        pressReturn: Bool
    ) -> Outcome {
        let pasteboard = NSPasteboard.general
        let currentPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // With Secure Event Input on (a focused password field, or Terminal's
        // Secure Keyboard Entry) the system drops synthetic key events, so ⌘V
        // would silently do nothing and the clipboard restore would then
        // throw the text away. Leave it on the clipboard instead.
        let secureInput = IsSecureEventInputEnabled()
        if secureInput {
            Log.app.info("Secure Event Input is on; copying instead of pasting")
        }
        let canPaste = Permissions.accessibilityGranted
            && !secureInput
            && (expectedPID == nil || currentPID == expectedPID)

        if !canPaste {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return .copiedOnly
        }

        let backup = snapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: transientType)
        let writtenChangeCount = pasteboard.changeCount

        postKey(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        if pressReturn {
            DispatchQueue.main.asyncAfter(deadline: .now() + returnDelay) {
                // Submitting into a different app (e.g. a terminal) is the
                // worst outcome here, so re-check the target first.
                let pidNow = NSWorkspace.shared.frontmostApplication?.processIdentifier
                guard expectedPID == nil || pidNow == expectedPID, !IsSecureEventInputEnabled() else {
                    Log.app.info("Skipping Return: target app changed")
                    return
                }
                postKey(keyCode: CGKeyCode(kVK_Return), flags: [])
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            guard pasteboard.changeCount == writtenChangeCount else { return }
            restore(backup, to: pasteboard)
        }

        return .pasted
    }

    private static func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        // Private event source avoids combining with modifiers the user might still hold.
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict.isEmpty ? nil : dict
        }
    }

    private static func restore(_ backup: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !backup.isEmpty else { return }
        let items: [NSPasteboardItem] = backup.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
