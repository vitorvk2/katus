import Foundation

/// The block structure of a Markdown reply: what agents write (CommonMark with GitHub's tables and
/// task lists, plus the LaTeX math local models like to use).
enum MarkdownBlock: Equatable {
    struct ListItem: Equatable {
        /// "•" for bullets, the original number ("3.") for ordered items.
        let marker: String
        var text: String
        /// Nesting depth, from the item's indentation.
        let level: Int
        /// A task list item: checked or not. Nil for a plain item.
        var task: Bool?
    }

    enum Alignment: Equatable {
        case leading, center, trailing
    }

    struct Table: Equatable {
        var header: [String]
        var alignments: [Alignment]
        var rows: [[String]]
    }

    case heading(Int, String)
    case paragraph(String)
    case list([ListItem])
    case code(String, language: String?)
    case quote([MarkdownBlock])
    case table(Table)
    /// Display math (`$$ ... $$`), as LaTeX.
    case math(String)
    case rule

    /// Where the finished part of a streaming reply ends: right after its last blank line outside a
    /// code block. What comes before it no longer changes as more text arrives.
    static func settledEnd(of text: String) -> String.Index {
        var end = text.startIndex
        var fence: Fence?
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // The last line may still be half written.
        for line in lines.dropLast() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if open.closes(trimmed) { fence = nil }
            } else if let opening = Fence(trimmed) {
                fence = opening
            } else if trimmed.isEmpty {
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

    // MARK: Parsing

    static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var items: [ListItem] = []
        /// A blank line came after a list item: a next item keeps the list, anything else ends it.
        var blankInList = false

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }
        func flushList() {
            guard !items.isEmpty else { return }
            blocks.append(.list(items))
            items = []
            blankInList = false
        }
        func flush() {
            flushParagraph()
            flushList()
        }

        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if let fence = Fence(line) {
                flush()
                let indent = raw.prefix { $0 == " " }.count
                var body: [String] = []
                index += 1
                while index < lines.count, !fence.closes(lines[index].trimmingCharacters(in: .whitespaces)) {
                    body.append(Self.dropIndent(lines[index], upTo: indent))
                    index += 1
                }
                blocks.append(.code(body.joined(separator: "\n"), language: fence.language))
                index += 1
                continue
            }

            if line.hasPrefix("$$") {
                flush()
                var body = String(line.dropFirst(2))
                if body.hasSuffix("$$") {
                    body = String(body.dropLast(2))
                } else {
                    index += 1
                    while index < lines.count {
                        let next = lines[index].trimmingCharacters(in: .whitespaces)
                        if next.hasSuffix("$$") {
                            body += "\n" + next.dropLast(2)
                            break
                        }
                        body += "\n" + next
                        index += 1
                    }
                }
                blocks.append(.math(body.trimmingCharacters(in: .whitespacesAndNewlines)))
                index += 1
                continue
            }

            if line.isEmpty {
                flushParagraph()
                if !items.isEmpty { blankInList = true }
                index += 1
                continue
            }

            if line.contains("|"), index + 1 < lines.count, let alignments = Self.delimiterRow(lines[index + 1]),
               Self.cells(line).count == alignments.count {
                flush()
                let header = Self.cells(line)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    var cells = Self.cells(row)
                    cells = Array(cells.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - cells.count))
                    rows.append(cells)
                    index += 1
                }
                blocks.append(.table(Table(header: header, alignments: alignments, rows: rows)))
                continue
            }

            // A line of = or - under a paragraph makes it a heading.
            if !paragraph.isEmpty, items.isEmpty, line.firstMatch(of: /^(=+|-+)$/) != nil {
                let level = line.hasPrefix("=") ? 1 : 2
                blocks.append(.heading(level, paragraph.joined(separator: " ")))
                paragraph = []
                index += 1
                continue
            }

            if let heading = line.firstMatch(of: /^(#{1,6})(?:\s+(.*?))?(?:\s+#+)?\s*$/) {
                flush()
                blocks.append(.heading(heading.1.count, String(heading.2 ?? "")))
            } else if line.firstMatch(of: /^([-*_])(?:\s*\1){2,}$/) != nil {
                flush()
                blocks.append(.rule)
            } else if line.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    guard next.hasPrefix(">") else { break }
                    var content = next.dropFirst()
                    if content.first == " " { content = content.dropFirst() }
                    quoted.append(String(content))
                    index += 1
                }
                blocks.append(.quote(parse(quoted.joined(separator: "\n"))))
                continue
            } else if let item = raw.firstMatch(of: /^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$/) {
                flushParagraph()
                let marker = String(item.2)
                let level = Self.indentLevel(String(item.1))
                // Bullets after numbers (or the other way round) start a list of their own.
                if level == 0, let top = items.last(where: { $0.level == 0 }), (top.marker == "•") != (marker.first?.isNumber == false) {
                    flushList()
                }
                blankInList = false
                var content = String(item.3)
                var task: Bool?
                if let box = content.firstMatch(of: /^\[([ xX])\]\s+(.*)$/) {
                    task = box.1 != " "
                    content = String(box.2)
                }
                items.append(ListItem(marker: marker.first?.isNumber == true ? marker : "•", text: content, level: level, task: task))
            } else if !items.isEmpty, raw.hasPrefix("  ") || !blankInList {
                // A continuation of the last item: indented, or right under it.
                let separator = blankInList ? "\n" : " "
                items[items.count - 1].text += separator + line
                blankInList = false
            } else {
                flushList()
                paragraph.append(line)
            }
            index += 1
        }
        flush()
        return blocks
    }

    /// Two spaces (or one tab) per level, as agents usually write nested lists.
    private static func indentLevel(_ indent: String) -> Int {
        let spaces = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        return min(spaces / 2, 3)
    }

    private static func dropIndent(_ line: String, upTo count: Int) -> String {
        let spaces = min(count, line.prefix { $0 == " " }.count)
        return String(line.dropFirst(spaces))
    }

    /// The cells of a table row, split at pipes that are not escaped; the outer pipes are optional.
    static func cells(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row.trimmingCharacters(in: .whitespaces) {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current)
        let trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { cells.removeFirst() }
        if trimmed.hasSuffix("|"), trimmed.count > 1, !cells.isEmpty { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// `|---|:--:|--:|`: the line under a table's header, with each column's alignment.
    static func delimiterRow(_ row: String) -> [Alignment]? {
        let line = row.trimmingCharacters(in: .whitespaces)
        guard line.contains("-"), line.contains("|") || line.contains(":") else { return nil }
        var alignments: [Alignment] = []
        for cell in cells(line) {
            guard cell.firstMatch(of: /^:?-+:?$/) != nil else { return nil }
            let alignment: Alignment = switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): .center
            case (false, true): .trailing
            default: .leading
            }
            alignments.append(alignment)
        }
        return alignments.isEmpty ? nil : alignments
    }
}

/// A code fence: three or more backticks or tildes, closed by the same character at least as many times.
struct Fence {
    let character: Character
    let length: Int
    let language: String?

    init?(_ line: String) {
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        let length = line.prefix { $0 == first }.count
        guard length >= 3 else { return nil }
        let info = line.dropFirst(length).trimmingCharacters(in: .whitespaces)
        // A backtick fence's info string has no backticks; otherwise it is inline code.
        if first == "`", info.contains("`") { return nil }
        character = first
        self.length = length
        language = info.split(separator: " ").first.map(String.init)
    }

    func closes(_ line: String) -> Bool {
        let run = line.prefix { $0 == character }.count
        return run >= length && line.dropFirst(run).trimmingCharacters(in: .whitespaces).isEmpty
    }
}
