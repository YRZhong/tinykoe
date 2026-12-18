import Carbon
import CoreGraphics
import Foundation

/// Represents either a single modifier key (e.g. Right Option, Fn) or a
/// Carbon-registered key combination (e.g. ⌥Space).
struct Shortcut: Codable, Equatable {
    enum Kind: String, Codable {
        case modifier
        case combo
    }

    var kind: Kind
    /// Virtual key code (e.g. kVK_RightOption = 61, kVK_Function = 63, kVK_Space = 49).
    var keyCode: UInt16
    /// Carbon modifier flags (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`) for `.combo`.
    var carbonModifiers: UInt32

    static let defaultShortcut = Shortcut(
        kind: .modifier,
        keyCode: UInt16(kVK_RightOption),
        carbonModifiers: 0
    )

    static let modifierKeyCodes: Set<UInt16> = [
        UInt16(kVK_Function),
        UInt16(kVK_Option),
        UInt16(kVK_RightOption),
        UInt16(kVK_Command),
        UInt16(kVK_RightCommand),
        UInt16(kVK_Control),
        UInt16(kVK_RightControl),
        UInt16(kVK_Shift),
        UInt16(kVK_RightShift),
    ]

    /// Whether the modifier `keyCode` is held, given an event's raw modifier
    /// flags (`CGEventFlags.rawValue` or `NSEvent.ModifierFlags.rawValue`).
    ///
    /// The generic flag (e.g. Option) stays set while *either* side is held,
    /// so with Right ⌥ as the trigger, releasing it while Left ⌥ is down
    /// would look like it is still pressed. The device-dependent bits tell
    /// the sides apart; if a keyboard reports none of them, fall back to the
    /// generic flag.
    static func isModifierDown(keyCode: UInt16, rawFlags: UInt64) -> Bool {
        guard let generic = genericMask(for: keyCode) else { return false }
        guard rawFlags & generic != 0 else { return false }
        guard let (own, other) = deviceMasks(for: keyCode) else { return true }
        if rawFlags & (own | other) == 0 { return true }
        return rawFlags & own != 0
    }

    private static func genericMask(for keyCode: UInt16) -> UInt64? {
        switch Int(keyCode) {
        case kVK_Function: return CGEventFlags.maskSecondaryFn.rawValue
        case kVK_Option, kVK_RightOption: return CGEventFlags.maskAlternate.rawValue
        case kVK_Command, kVK_RightCommand: return CGEventFlags.maskCommand.rawValue
        case kVK_Control, kVK_RightControl: return CGEventFlags.maskControl.rawValue
        case kVK_Shift, kVK_RightShift: return CGEventFlags.maskShift.rawValue
        default: return nil
        }
    }

    /// (this key's device bit, the opposite side's device bit), from IOKit's
    /// NX_DEVICE*KEYMASK values.
    private static func deviceMasks(for keyCode: UInt16) -> (UInt64, UInt64)? {
        switch Int(keyCode) {
        case kVK_Control: return (0x0000_0001, 0x0000_2000)
        case kVK_RightControl: return (0x0000_2000, 0x0000_0001)
        case kVK_Shift: return (0x0000_0002, 0x0000_0004)
        case kVK_RightShift: return (0x0000_0004, 0x0000_0002)
        case kVK_Command: return (0x0000_0008, 0x0000_0010)
        case kVK_RightCommand: return (0x0000_0010, 0x0000_0008)
        case kVK_Option: return (0x0000_0020, 0x0000_0040)
        case kVK_RightOption: return (0x0000_0040, 0x0000_0020)
        default: return nil // Fn has no sides
        }
    }

    var displayTitle: String {
        switch kind {
        case .modifier:
            return Self.modifierName(for: keyCode)
        case .combo:
            var parts = ""
            if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
            if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
            if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
            if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
            parts += Self.keyName(for: keyCode)
            return parts
        }
    }

    static func modifierName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Function: return "Fn"
        case kVK_Option: return "Left ⌥"
        case kVK_RightOption: return "Right ⌥"
        case kVK_Command: return "Left ⌘"
        case kVK_RightCommand: return "Right ⌘"
        case kVK_Control: return "Left ⌃"
        case kVK_RightControl: return "Right ⌃"
        case kVK_Shift: return "Left ⇧"
        case kVK_RightShift: return "Right ⇧"
        default: return "Key \(keyCode)"
        }
    }

    static func keyName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_Escape: return "Esc"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        default: return "Key\(keyCode)"
        }
    }
}
