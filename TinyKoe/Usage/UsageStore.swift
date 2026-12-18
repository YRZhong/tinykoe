import Foundation

/// Daily aggregated usage metrics only — no recognized text is ever stored.
final class UsageStore {
    static let shared = UsageStore()
    static let didChange = Notification.Name("TinyKoeUsageDidChange")

    struct DayEntry: Codable {
        var sessions: Int = 0
        var chars: Int = 0
        var seconds: Int = 0
    }

    struct Stats {
        var todayChars: Int
        var totalChars: Int
        var totalSeconds: Int
        var streakDays: Int
        var todaySessions: Int
    }

    private let fileURL: URL
    private var days: [String: DayEntry] = [:]
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("tinykoe", isDirectory: true)
        self.fileURL = dir.appendingPathComponent("usage.json")
        load()
    }

    func dayKey(for date: Date) -> String {
        formatter.string(from: date)
    }

    func entry(for key: String) -> DayEntry {
        days[key] ?? DayEntry()
    }

    func record(chars: Int, seconds: TimeInterval) {
        let key = dayKey(for: Date())
        var entry = days[key] ?? DayEntry()
        entry.sessions += 1
        entry.chars += max(0, chars)
        entry.seconds += max(0, Int(seconds.rounded()))
        days[key] = entry
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func stats() -> Stats {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())
        let todayKey = dayKey(for: today)
        let todayEntry = days[todayKey] ?? DayEntry()

        var totalChars = 0
        var totalSeconds = 0
        for entry in days.values {
            totalChars += entry.chars
            totalSeconds += entry.seconds
        }

        // Streak: consecutive days ending today (or yesterday if today has no usage yet).
        var cursor = today
        if (days[dayKey(for: cursor)]?.chars ?? 0) == 0 {
            if let yesterday = cal.date(byAdding: .day, value: -1, to: cursor) {
                cursor = yesterday
            }
        }
        var streak = 0
        while (days[dayKey(for: cursor)]?.chars ?? 0) > 0 {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }

        return Stats(
            todayChars: todayEntry.chars,
            totalChars: totalChars,
            totalSeconds: totalSeconds,
            streakDays: streak,
            todaySessions: todayEntry.sessions
        )
    }

    func clearAll() {
        days.removeAll()
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Returns quartile cutoffs [q1, q2, q3] of non-zero daily char counts for 5-level heatmap coloring (0..4).
    func quartileThresholds() -> (Int, Int, Int) {
        let nonZero = days.values.map(\.chars).filter { $0 > 0 }.sorted()
        guard !nonZero.isEmpty else { return (1, 2, 3) }
        func pct(_ p: Double) -> Int {
            let idx = Int((Double(nonZero.count - 1) * p).rounded())
            return nonZero[min(max(idx, 0), nonZero.count - 1)]
        }
        return (pct(0.25), pct(0.50), pct(0.75))
    }

    func level(for chars: Int, thresholds: (Int, Int, Int)) -> Int {
        guard chars > 0 else { return 0 }
        // When all active days share the same value (e.g. only 1 active day), show peak intensity.
        if thresholds.0 == thresholds.2 { return 4 }
        if chars < thresholds.0 { return 1 }
        if chars < thresholds.1 { return 2 }
        if chars < thresholds.2 { return 3 }
        return 4
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: DayEntry].self, from: data)
        else { return }
        days = decoded
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(days)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Log.app.error("Failed to save usage.json: \(error.localizedDescription)")
        }
    }
}
