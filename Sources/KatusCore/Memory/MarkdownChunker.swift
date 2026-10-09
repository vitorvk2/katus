import Foundation

public struct NoteChunk: Sendable, Equatable {
    public let heading: String
    public let text: String
}

/// Turns Obsidian notes into searchable sections.
public enum MarkdownChunker {
    /// Splits a note by heading; long sections are cut on paragraph boundaries.
    public static func chunks(_ markdown: String, maxCharacters: Int = 1400) -> [NoteChunk] {
        var chunks: [NoteChunk] = []
        var heading = ""
        var lines: [String] = []
        var inCode = false

        func flushSection() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            lines = []
            guard !text.isEmpty else { return }
            for piece in split(text, maxCharacters: maxCharacters) {
                chunks.append(NoteChunk(heading: heading, text: piece))
            }
        }

        for line in body(of: markdown).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inCode.toggle() }
            if !inCode, let match = line.firstMatch(of: #/^#{1,6}\s+(.*)$/#) {
                flushSection()
                heading = String(match.1).trimmingCharacters(in: .whitespaces)
                continue
            }
            lines.append(String(line))
        }
        flushSection()
        return chunks
    }

    static func split(_ text: String, maxCharacters: Int) -> [String] {
        guard text.count > maxCharacters else { return [text] }
        var pieces: [String] = []
        var current = ""
        for paragraph in text.components(separatedBy: "\n\n") {
            if !current.isEmpty && current.count + paragraph.count + 2 > maxCharacters {
                pieces.append(current)
                current = ""
            }
            if paragraph.count > maxCharacters {
                var rest = Substring(paragraph)
                while rest.count > maxCharacters {
                    pieces.append(String(rest.prefix(maxCharacters)))
                    rest = rest.dropFirst(maxCharacters)
                }
                current = String(rest)
            } else {
                current += (current.isEmpty ? "" : "\n\n") + paragraph
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// The note without its YAML frontmatter.
    public static func body(of markdown: String) -> String {
        guard markdown.hasPrefix("---\n"),
              let close = markdown.range(of: "\n---", range: markdown.index(markdown.startIndex, offsetBy: 3)..<markdown.endIndex)
        else { return markdown }
        let rest = markdown[close.upperBound...]
        return String(rest.drop { $0 != "\n" }.dropFirst())
    }

    /// Flat `key: value` pairs of the frontmatter (lists are kept as their raw text).
    public static func frontmatter(of markdown: String) -> [String: String] {
        guard markdown.hasPrefix("---\n"),
              let close = markdown.range(of: "\n---", range: markdown.index(markdown.startIndex, offsetBy: 3)..<markdown.endIndex)
        else { return [:] }
        var values: [String: String] = [:]
        for line in markdown[markdown.index(markdown.startIndex, offsetBy: 4)..<close.lowerBound].split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            values[key] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return values
    }

    private static let stopWords: Set<String> = [
        "de", "da", "do", "das", "dos", "que", "os", "as", "em", "um", "uma", "para", "pra", "com", "no", "na",
        "nos", "nas", "por", "se", "eu", "meu", "minha", "me", "ao", "ou", "mais", "como", "qual", "quais",
        "the", "of", "and", "to", "in", "is", "it", "on", "for", "what", "how",
    ]

    /// FTS5 query from free text: significant words, prefix matched, any of them.
    public static func ftsQuery(_ query: String) -> String? {
        let tokens = query.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        guard !tokens.isEmpty else { return nil }
        return tokens.prefix(12).map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
}
