import AppKit

/// Clean 53×7 daily activity heatmap matching the reference macOS Settings card:
/// - Pure white card (adaptive in dark mode) with whisper-thin hairline border
/// - Month labels along top (Dec..Dec), M / W / F along left
/// - Crisp light gray empty squares and 4-step blue intensity ramp
/// - Bottom-left privacy note (updates to hovered day breakdown) + bottom-right `Less [][][][][] More`
final class HeatmapView: NSView {
    private static let weeks = 53
    private static let rows = 7
    private static let maxCellSize: CGFloat = 10.5
    private static let cellGap: CGFloat = 3.0
    private static let padX: CGFloat = 20
    private static let padTop: CGFloat = 18
    private static let monthRowHeight: CGFloat = 16
    private static let monthToGridGap: CGFloat = 6
    private static let weekdayColWidth: CGFloat = 20
    private static let gridToFooterGap: CGFloat = 14
    private static let footerHeight: CGFloat = 18
    private static let padBottom: CGFloat = 16

    private struct Cell {
        let rect: NSRect
        let dateKey: String
        let entry: UsageStore.DayEntry
    }

    private struct MonthMarker {
        let label: String
        let x: CGFloat
    }

    private var cells: [Cell] = []
    private var monthMarkers: [MonthMarker] = []
    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?
    private let footerLabel = NSTextField(labelWithString: "")

    private let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM"
        return f
    }()

    static var preferredHeight: CGFloat {
        let gridH = CGFloat(rows) * maxCellSize + CGFloat(rows - 1) * cellGap
        return ceil(padTop + monthRowHeight + monthToGridGap + gridH + gridToFooterGap + footerHeight + padBottom)
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 732, height: Self.preferredHeight))

        footerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        footerLabel.textColor = Self.mutedTextColor
        footerLabel.lineBreakMode = .byTruncatingTail
        addSubview(footerLabel)

        rebuildData()
        updateFooter()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(usageDidChange),
            name: UsageStore.didChange,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.preferredHeight)
    }

    override func layout() {
        super.layout()
        footerLabel.frame = NSRect(
            x: Self.padX,
            y: Self.padBottom,
            width: max(0, bounds.width - Self.padX * 2 - 140),
            height: Self.footerHeight
        )
        rebuildData()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = cells.firstIndex(where: { $0.rect.insetBy(dx: -1.5, dy: -1.5).contains(pt) })
        if idx != hoveredIndex {
            hoveredIndex = idx
            updateFooter()
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            updateFooter()
            needsDisplay = true
        }
    }

    func refresh() {
        rebuildData()
        updateFooter()
        needsDisplay = true
    }

    @objc private func usageDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.refresh()
        }
    }

    private func gridMetrics() -> (originX: CGFloat, gridTop: CGFloat, cellSize: CGFloat, gap: CGFloat) {
        let availableW = max(200, bounds.width - Self.padX * 2 - Self.weekdayColWidth)
        let gap = Self.cellGap
        let cell = min(Self.maxCellSize, max(6.5, (availableW - CGFloat(Self.weeks - 1) * gap) / CGFloat(Self.weeks)))
        let gridW = CGFloat(Self.weeks) * cell + CGFloat(Self.weeks - 1) * gap
        let originX = Self.padX + Self.weekdayColWidth + max(0, (availableW - gridW) / 2)
        let gridTop = bounds.height - Self.padTop - Self.monthRowHeight - Self.monthToGridGap
        return (originX, gridTop, cell, gap)
    }

    private func rebuildData() {
        cells.removeAll(keepingCapacity: true)
        cells.reserveCapacity(Self.weeks * Self.rows)
        monthMarkers.removeAll(keepingCapacity: true)

        let store = UsageStore.shared
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1=Sun, 7=Sat
        guard let endSunday = cal.date(byAdding: .day, value: -(weekday - 1), to: today),
              let startDate = cal.date(byAdding: .day, value: -(Self.weeks - 1) * 7, to: endSunday)
        else { return }

        let (originX, gridTop, cell, gap) = gridMetrics()
        var lastMonth = -1

        for week in 0..<Self.weeks {
            let x = originX + CGFloat(week) * (cell + gap)
            if let weekDate = cal.date(byAdding: .day, value: week * 7, to: startDate) {
                let m = cal.component(.month, from: weekDate)
                if m != lastMonth {
                    lastMonth = m
                    monthMarkers.append(MonthMarker(label: monthFormatter.string(from: weekDate), x: x))
                }
            }

            for row in 0..<Self.rows {
                guard let date = cal.date(byAdding: .day, value: week * 7 + row, to: startDate) else { continue }
                if date > today { continue }
                let key = store.dayKey(for: date)
                let entry = store.entry(for: key)
                let y = gridTop - CGFloat(row + 1) * cell - CGFloat(row) * gap
                let rect = NSRect(x: x, y: y, width: cell, height: cell)
                cells.append(Cell(rect: rect, dateKey: key, entry: entry))
            }
        }
    }

    private func updateFooter() {
        if let idx = hoveredIndex, idx < cells.count {
            let item = cells[idx]
            let durationText = Self.formatDuration(seconds: item.entry.seconds)
            let sessionWord = item.entry.sessions == 1 ? "session" : "sessions"
            footerLabel.stringValue = "\(item.dateKey)  ·  \(item.entry.chars) chars  ·  \(item.entry.sessions) \(sessionWord)  ·  \(durationText)"
            return
        }
        footerLabel.stringValue = "Only daily totals are stored locally on your Mac. No transcripts are saved."
    }

    private static func formatDuration(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        if mins < 60 {
            let rem = seconds % 60
            return rem == 0 ? "\(mins)m" : "\(mins)m \(rem)s"
        }
        return String(format: "%.1fh", Double(seconds) / 3600.0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // Card fill + crisp whisper-thin border (translucent glass-friendly fill)
        let cardRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 12, yRadius: 12)
        (isDark ? NSColor(white: 0.17, alpha: 0.72) : NSColor.white.withAlphaComponent(0.88)).setFill()
        cardPath.fill()
        (isDark ? NSColor(white: 1.0, alpha: 0.13) : NSColor(white: 0.0, alpha: 0.09)).setStroke()
        cardPath.lineWidth = 0.75
        cardPath.stroke()

        let store = UsageStore.shared
        let thresholds = store.quartileThresholds()
        let (_, gridTop, cell, gap) = gridMetrics()
        let muted = isDark ? NSColor(white: 0.62, alpha: 1.0) : NSColor(white: 0.48, alpha: 1.0)

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: muted,
        ]

        // Month labels along top (Dec, Jan, Feb, ..., Dec)
        let monthY = gridTop + Self.monthToGridGap
        var prevLabelMaxX: CGFloat = -100
        for marker in monthMarkers {
            if marker.x - prevLabelMaxX < 10 { continue }
            let str = marker.label as NSString
            let size = str.size(withAttributes: labelAttrs)
            str.draw(at: NSPoint(x: marker.x, y: monthY), withAttributes: labelAttrs)
            prevLabelMaxX = marker.x + size.width
        }

        // Weekday labels (M, W, F) along left
        let weekdayAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: muted,
        ]
        let weekdayRows: [(Int, String)] = [(1, "M"), (3, "W"), (5, "F")]
        for (row, text) in weekdayRows {
            let y = gridTop - CGFloat(row + 1) * cell - CGFloat(row) * gap
            let str = text as NSString
            let size = str.size(withAttributes: weekdayAttrs)
            str.draw(at: NSPoint(x: Self.padX, y: y + (cell - size.height) / 2), withAttributes: weekdayAttrs)
        }

        // Heatmap cells
        for (index, item) in cells.enumerated() {
            let level = store.level(for: item.entry.chars, thresholds: thresholds)
            let path = NSBezierPath(roundedRect: item.rect, xRadius: 2.5, yRadius: 2.5)
            Self.cellColor(for: level, isDark: isDark).setFill()
            path.fill()

            if index == hoveredIndex {
                (isDark ? NSColor.white.withAlphaComponent(0.75) : NSColor(white: 0.15, alpha: 0.6)).setStroke()
                path.lineWidth = 1.0
                path.stroke()
            }
        }

        // Legend: Less [][][][][] More
        let legendAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: muted,
        ]
        let moreStr = "More" as NSString
        let lessStr = "Less" as NSString
        let moreSize = moreStr.size(withAttributes: legendAttrs)
        let lessSize = lessStr.size(withAttributes: legendAttrs)
        let legendBox: CGFloat = 10
        let legendGap: CGFloat = 3.5
        let legendCenterY = Self.padBottom + Self.footerHeight / 2

        var cursorX = bounds.width - Self.padX - moreSize.width
        moreStr.draw(at: NSPoint(x: cursorX, y: legendCenterY - moreSize.height / 2), withAttributes: legendAttrs)
        cursorX -= 7

        for level in stride(from: 4, through: 0, by: -1) {
            cursorX -= legendBox
            let rect = NSRect(x: cursorX, y: legendCenterY - legendBox / 2, width: legendBox, height: legendBox)
            let path = NSBezierPath(roundedRect: rect, xRadius: 2.3, yRadius: 2.3)
            Self.cellColor(for: level, isDark: isDark).setFill()
            path.fill()
            cursorX -= legendGap
        }

        cursorX -= (lessSize.width + 3.5)
        lessStr.draw(at: NSPoint(x: cursorX, y: legendCenterY - lessSize.height / 2), withAttributes: legendAttrs)
    }

    private static var mutedTextColor: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.62, alpha: 1.0)
                : NSColor(white: 0.48, alpha: 1.0)
        }
    }

    private static func cellColor(for level: Int, isDark: Bool) -> NSColor {
        switch level {
        case 0:
            return isDark ? NSColor(white: 1.0, alpha: 0.09) : NSColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1.0)
        case 1:
            return NSColor(red: 0.78, green: 0.85, blue: 0.99, alpha: 1.0)
        case 2:
            return NSColor(red: 0.56, green: 0.71, blue: 0.98, alpha: 1.0)
        case 3:
            return NSColor(red: 0.34, green: 0.56, blue: 0.97, alpha: 1.0)
        default:
            return NSColor(red: 0.16, green: 0.42, blue: 0.95, alpha: 1.0)
        }
    }
}
