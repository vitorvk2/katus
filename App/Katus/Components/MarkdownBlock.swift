import Foundation

/// The block structure of a Markdown reply.
enum MarkdownBlock: Equatable {
    struct ListItem: Equatable {
        /// "•" for bullets, the original number ("3.") for ordered items.
        let marker: String
        var text: String
        /// Nesting depth, from the item's indentation.
        let level: Int
    }

    case heading(Int, String)
    case paragraph(String)
    case list([ListItem])
    case code(String)
    case quote(String)
    case rule

    /// Where the finished part of a streaming reply ends: right after its last blank line outside a
    /// code block. What comes before it no longer changes as more text arrives.
    static func settledEnd(of text: String) -> String.Index {
        var end = text.startIndex
        var inCode = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // The last line may still be half written.
        for line in lines.dropLast() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
            } else if trimmed.isEmpty, !inCode {
                end = text.index(after: line.endIndex)
            }
        }
        return end
    }

    /// The blocks of a text, parsed once: a streaming reply draws its finished part again on every
    /// batch of tokens, and long replies are drawn by several views.
    static func blocks(of text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let parsed = cache.object(forKey: key) { return parsed.blocks }
        let blocks = parse(text)
        cache.setObject(Parsed(blocks), forKey: key, cost: text.utf8.count)
        return blocks
    }

    private final class Parsed {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.totalCostLimit = 8_000_000
        return cache
    }()

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var listItems: [ListItem] = []
        var code: [String]?

        func flush() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
            if !listItems.isEmpty {
                blocks.append(.list(listItems))
                listItems = []
            }
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let open = code {
                    blocks.append(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(raw)
                continue
            }
            if line.isEmpty {
                flush()
            } else if let heading = line.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
                flush()
                blocks.append(.heading(heading.1.count, String(heading.2)))
            } else if line == "---" || line == "***" || line == "___" {
                flush()
                blocks.append(.rule)
            } else if let bullet = line.firstMatch(of: /^[-*+]\s+(.*)$/) {
                if !paragraph.isEmpty { flush() }
                listItems.append(ListItem(marker: "•", text: String(bullet.1), level: indentLevel(raw)))
            } else if let numbered = line.firstMatch(of: /^(\d+)[.)]\s+(.*)$/) {
                if !paragraph.isEmpty { flush() }
                listItems.append(ListItem(marker: "\(numbered.1).", text: String(numbered.2), level: indentLevel(raw)))
            } else if let quote = line.firstMatch(of: /^>\s?(.*)$/) {
                flush()
                blocks.append(.quote(String(quote.1)))
            } else if !listItems.isEmpty && raw.hasPrefix("  ") {
                // Indented continuation of the previous list item.
                listItems[listItems.count - 1].text += " " + line
            } else {
                if !listItems.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// Two spaces (or one tab) per level, as agents usually write nested lists.
    private static func indentLevel(_ line: String) -> Int {
        let spaces = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        return min(spaces / 2, 3)
    }
}
