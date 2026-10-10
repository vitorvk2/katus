import Foundation

/// The text inside a block: emphasis, code, links and strikethrough from Markdown, plus what agents
/// add around it: inline math (`$x^2$`), `<br>` and bare addresses, which become links.
enum MarkdownInline {
    static func attributed(_ source: String) -> AttributedString {
        let key = source as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        let value = build(source)
        cache.setObject(Box(value), forKey: key, cost: source.utf8.count)
        return value
    }

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 4_000_000
        return cache
    }()

    private static func build(_ source: String) -> AttributedString {
        var text = source
        for tag in ["<br>", "<br/>", "<br />"] { text = text.replacingOccurrences(of: tag, with: "\n") }
        for tag in ["sub", "sup", "kbd", "u", "small", "mark"] {
            text = text.replacingOccurrences(of: "<\(tag)>", with: "").replacingOccurrences(of: "</\(tag)>", with: "")
        }
        // Math is set aside before the Markdown parser sees it: its `_` and `*` are not emphasis.
        let (marked, formulas) = setAsideMath(text)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: marked, options: options)) ?? AttributedString(marked)
        for (index, latex) in formulas.enumerated() {
            guard let range = result.range(of: placeholder(index)) else { continue }
            var formula = AttributedString(MathText.readable(latex))
            formula.inlinePresentationIntent = .emphasized
            result.replaceSubrange(range, with: formula)
        }
        linkAddresses(in: &result)
        return result
    }

    private static func placeholder(_ index: Int) -> String {
        "\u{E000}\(index)\u{E001}"
    }

    /// `$…$` with no space just inside the dollars, no letter or digit right before the opening one
    /// and no digit right after the closing one, so prices (`R$10`, `R$ 10`, `$5 and $10`) stay as
    /// they are. Inline code is left alone.
    static func setAsideMath(_ text: String) -> (String, [String]) {
        var output = ""
        var formulas: [String] = []
        var characters = Array(text)[...]
        var inCode = false
        var previous: Character?
        while let character = characters.first {
            characters = characters.dropFirst()
            defer { previous = character }
            if character == "`" { inCode.toggle() }
            guard character == "$", !inCode, previous.map({ !$0.isLetter && !$0.isNumber }) ?? true,
                  let next = characters.first, !next.isWhitespace, next != "$",
                  let close = characters.firstIndex(of: "$") else {
                output.append(character)
                continue
            }
            let body = characters[characters.startIndex..<close]
            let after = characters.index(after: close) < characters.endIndex ? characters[characters.index(after: close)] : nil
            guard let last = body.last, !last.isWhitespace, after?.isNumber != true, !body.contains("\n") else {
                output.append(character)
                continue
            }
            output += placeholder(formulas.count)
            formulas.append(String(body))
            characters = characters[characters.index(after: close)...]
        }
        return (output, formulas)
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Bare addresses become links, outside code and existing links.
    private static func linkAddresses(in text: inout AttributedString) {
        let plain = String(text.characters)
        guard plain.contains("://") || plain.contains("www."), let detector else { return }
        for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let url = match.url, let found = Range(match.range, in: plain) else { continue }
            let start = text.characters.index(text.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: found.lowerBound))
            let end = text.characters.index(start, offsetBy: plain.distance(from: found.lowerBound, to: found.upperBound))
            let range = start..<end
            let taken = text[range].runs.contains { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true }
            if !taken { text[range].link = url }
        }
    }
}
