import AppKit

/// Turns Markdown release notes (`release-notes/<version>.md`, embedded in the appcast) into text
/// that reads like a native macOS document: real heading sizes, bulleted and numbered lists with
/// hanging indents, inline code, links, and even paragraph rhythm. Colors are dynamic, so the
/// notes follow light / dark mode. Pure AppKit, no web view.
enum ReleaseNotesRenderer {
    static let bodySize: CGFloat = 13

    static func render(markdown: String) -> NSAttributedString? {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return nil }

        var blocks: [NSMutableAttributedString] = []
        var blockHasMarker = false
        var currentBlock: Int?
        var currentListItem: Int?
        for run in parsed.runs {
            let block = Block(run.presentationIntent)
            if block.identity != currentBlock {
                currentBlock = block.identity
                let paragraph = NSMutableAttributedString()
                blockHasMarker = false
                // The first paragraph of a list item carries its bullet or number.
                if let item = block.listItem, item.identity != currentListItem {
                    blockHasMarker = true
                    currentListItem = item.identity
                    paragraph.append(NSAttributedString(string: item.marker + "\t", attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]))
                }
                blocks.append(paragraph)
            }
            var text = String(parsed[run.range].characters)
            if block.kind == .code { text = text.trimmingCharacters(in: .newlines) }
            blocks[blocks.count - 1].append(NSAttributedString(string: text, attributes: attributes(for: run, in: block)))
            let paragraph = blocks[blocks.count - 1]
            paragraph.addAttribute(
                .paragraphStyle, value: paragraphStyle(for: block, isFirst: blocks.count == 1, hasMarker: blockHasMarker),
                range: NSRange(location: 0, length: paragraph.length)
            )
        }

        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                // The separator belongs to the paragraph it ends, so it shares that paragraph's style.
                let previous = blocks[index - 1]
                let style = previous.length > 0 ? previous.attribute(.paragraphStyle, at: previous.length - 1, effectiveRange: nil) : nil
                result.append(NSAttributedString(string: "\n", attributes: style.map { [.paragraphStyle: $0] } ?? [:]))
            }
            result.append(block)
        }
        return result
    }

    // MARK: Blocks

    private struct Block {
        enum Kind: Equatable { case paragraph, heading(Int), code, quote }
        struct ListItem {
            let identity: Int
            let marker: String
        }

        var identity = -1
        var kind: Kind = .paragraph
        var listDepth = 0
        var listItem: ListItem?

        init(_ intent: PresentationIntent?) {
            guard let components = intent?.components else { return }
            identity = components.first?.identity ?? -1
            var itemOrdinal: Int?
            var itemIdentity: Int?
            var nearestListIsOrdered: Bool?
            // Components run from the innermost block outwards.
            for component in components {
                switch component.kind {
                case let .header(level): kind = .heading(level)
                case .codeBlock: kind = .code
                case .blockQuote: kind = .quote
                case let .listItem(ordinal):
                    if itemIdentity == nil { itemIdentity = component.identity; itemOrdinal = ordinal }
                case .orderedList:
                    listDepth += 1
                    if nearestListIsOrdered == nil { nearestListIsOrdered = true }
                case .unorderedList:
                    listDepth += 1
                    if nearestListIsOrdered == nil { nearestListIsOrdered = false }
                default: break
                }
            }
            if let itemIdentity {
                let marker = nearestListIsOrdered == true ? "\(itemOrdinal ?? 1)." : (listDepth > 1 ? "◦" : "•")
                listItem = ListItem(identity: itemIdentity, marker: marker)
            }
        }
    }

    private static func baseFont(for block: Block) -> NSFont {
        switch block.kind {
        case .heading(1): .systemFont(ofSize: bodySize + 5, weight: .bold)
        case .heading(2): .systemFont(ofSize: bodySize + 2, weight: .semibold)
        case .heading: .systemFont(ofSize: bodySize, weight: .semibold)
        case .code: .monospacedSystemFont(ofSize: bodySize - 1, weight: .regular)
        case .quote: NSFontManager.shared.convert(.systemFont(ofSize: bodySize), toHaveTrait: .italicFontMask)
        case .paragraph: .systemFont(ofSize: bodySize)
        }
    }

    private static func attributes(for run: AttributedString.Runs.Run, in block: Block) -> [NSAttributedString.Key: Any] {
        var font = baseFont(for: block)
        var result: [NSAttributedString.Key: Any] = [:]
        let inline = run.inlinePresentationIntent ?? []
        if inline.contains(.code) {
            font = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
            result[.backgroundColor] = NSColor.quaternaryLabelColor
        }
        if inline.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        if inline.contains(.strikethrough) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        result[.font] = font
        switch block.kind {
        case .code, .quote: result[.foregroundColor] = NSColor.secondaryLabelColor
        default: result[.foregroundColor] = NSColor.labelColor
        }
        if let link = run.link { result[.link] = link }
        return result
    }

    private static func paragraphStyle(for block: Block, isFirst: Bool, hasMarker: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        switch block.kind {
        case let .heading(level):
            style.paragraphSpacingBefore = isFirst ? 0 : (level <= 2 ? 14 : 10)
            style.paragraphSpacing = level <= 2 ? 6 : 3
        case .code, .quote:
            style.headIndent = 12
            style.firstLineHeadIndent = 12
            style.paragraphSpacingBefore = isFirst ? 0 : 4
            style.paragraphSpacing = 8
        case .paragraph:
            style.paragraphSpacing = 8
        }
        if block.listItem != nil || block.listDepth > 0 {
            let indent = 18 * CGFloat(max(block.listDepth, 1))
            style.headIndent = indent
            // The marker hangs in the margin; a list item's later paragraphs line up with its text.
            style.firstLineHeadIndent = hasMarker ? indent - 16 : indent
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            style.defaultTabInterval = indent
            style.paragraphSpacing = 4
        }
        return style
    }
}
