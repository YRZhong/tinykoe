import Foundation

/// Puts a space between CJK characters and Latin letters or digits that touch,
/// e.g. `在GitHub上` → `在 GitHub 上`, `第3章` → `第 3 章`.
///
/// Deliberately conservative:
/// - A space is only ever inserted between two characters that touch, so text
///   that already has a space (or any other separator) is left as it is, and
///   running it twice changes nothing.
/// - Punctuation is never padded: `，GitHub`, `“Hi”你好`, `(macOS)版` and
///   `用\`git\`命令` stay as they are.
/// - Symbols that end an English token count as part of it only right after a
///   letter or digit: `C++语言` → `C++ 语言`, `100%的` → `100% 的`, but a
///   hashtag like `#话题#很好` is untouched.
/// - Hangul is not CJK here: Korean already separates words with spaces.
/// - Full-width letters and digits (`ＡＢＣ１２３`) are left alone.
public enum CJKSpacing {
    public static func apply(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        guard s.count > 1, s.contains(where: isCJK) else { return text }

        var out = String.UnicodeScalarView()
        out.reserveCapacity(s.count + 8)
        out.append(s[0])
        for i in 1..<s.count {
            let c = s[i]
            if !isMark(c) {
                let prev = baseIndex(before: i, in: s)
                if let prev {
                    if isCJK(s[prev]) && isWestern(c) {
                        out.append(" ")
                    } else if isCJK(c) && endsWesternToken(at: prev, in: s) {
                        out.append(" ")
                    }
                }
            }
            out.append(c)
        }
        return String(out)
    }

    /// The nearest index before `i` that is not a combining mark or variation
    /// selector, so `é` written as `e` + U+0301 still counts as a letter.
    private static func baseIndex(before i: Int, in s: [Unicode.Scalar]) -> Int? {
        var j = i - 1
        while j >= 0, isMark(s[j]) { j -= 1 }
        return j >= 0 ? j : nil
    }

    private static func endsWesternToken(at j: Int, in s: [Unicode.Scalar]) -> Bool {
        if isWestern(s[j]) { return true }
        guard isTokenSuffix(s[j]) else { return false }
        // Walk back over a run like `++` or `#`; it must follow a letter or digit.
        var k = j
        while k >= 0, isTokenSuffix(s[k]) || isMark(s[k]) { k -= 1 }
        return k >= 0 && isWestern(s[k])
    }

    /// `+` `#` `%`, as in C++, C#, F#, 100%.
    private static func isTokenSuffix(_ c: Unicode.Scalar) -> Bool {
        c == "+" || c == "#" || c == "%"
    }

    /// ASCII letters and digits, accented Latin, Greek and Cyrillic letters.
    static func isWestern(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            return true
        case 0xD7, 0xF7:                // × ÷
            return false
        case 0xC0...0x24F:              // Latin-1 letters, Latin Extended-A/B
            return true
        case 0x370...0x3FF, 0x400...0x4FF:
            return c.properties.isAlphabetic
        default:
            return false
        }
    }

    /// Han ideographs, kana and bopomofo. CJK punctuation (`。`、`「`, the
    /// ideographic space) and the katakana middle dot are excluded.
    static func isCJK(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x2E80...0x2EFF,           // CJK radicals supplement
             0x2F00...0x2FDF,           // Kangxi radicals
             0x3005, 0x3007,            // 々 〇
             0x3041...0x3096,           // hiragana
             0x309D...0x309F,
             0x30A1...0x30FA,           // katakana (without ・)
             0x30FC...0x30FF,
             0x3105...0x312F,           // bopomofo
             0x31A0...0x31BF,
             0x31F0...0x31FF,           // katakana phonetic extensions
             0x3400...0x4DBF,           // extension A
             0x4E00...0x9FFF,           // unified ideographs
             0xF900...0xFAFF,           // compatibility ideographs
             0x20000...0x323AF:         // extensions B–H
            return true
        default:
            return false
        }
    }

    /// Combining marks and variation selectors attach to the character before.
    private static func isMark(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x300...0x36F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF,
             0xFE00...0xFE0F, 0xFE20...0xFE2F, 0xE0100...0xE01EF:
            return true
        default:
            return false
        }
    }
}
