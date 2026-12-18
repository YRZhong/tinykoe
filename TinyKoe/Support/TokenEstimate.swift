import Foundation

/// Rough token counting for the Doubao ASR context limits. Conservative:
/// CJK (and other wide) characters ~1 token each, ASCII ~4 characters a token.
enum TokenEstimate {
    /// Directly passed hotwords are limited to ~100 tokens on the
    /// bidirectional streaming endpoint.
    static let hotwordBudget = 100

    static func count(_ text: String) -> Int {
        var wide = 0
        var narrow = 0
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x2E80 {
                wide += 1
            } else {
                narrow += 1
            }
        }
        return wide + (narrow + 3) / 4
    }

    /// Keeps hotwords in order until the budget is used up.
    static func fitHotwords(_ words: [String]) -> (kept: [String], tokens: Int, dropped: Int) {
        var kept: [String] = []
        var used = 0
        for word in words {
            let cost = max(1, count(word))
            guard used + cost <= hotwordBudget else { break }
            kept.append(word)
            used += cost
        }
        return (kept, used, words.count - kept.count)
    }
}
