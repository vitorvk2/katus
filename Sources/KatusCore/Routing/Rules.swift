import Foundation

/// Stage 0: deterministic checks that run before any model.
public struct RuleAnalysis: Sendable, Equatable {
    /// Input with the routing markers removed.
    public var text: String
    public var forced: Destination?
    public var isPrivate: Bool
    public var tokens: Int
}

public enum Rules {
    static let privateMarkers = ["#privado", "#private"]

    /// `@codex corrige...` forces a destination; `#privado` keeps the job on local models.
    public static func analyze(_ input: String) -> RuleAnalysis {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var forced: Destination?
        if text.hasPrefix("@") {
            let end = text.firstIndex(where: \.isWhitespace) ?? text.endIndex
            let alias = String(text[text.index(after: text.startIndex)..<end])
            if let destination = Destination(alias: alias) {
                forced = destination
                text = String(text[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        var isPrivate = false
        for marker in privateMarkers {
            while let range = text.range(of: marker, options: .caseInsensitive) {
                isPrivate = true
                text.removeSubrange(range)
            }
        }
        if isPrivate { text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return RuleAnalysis(text: text, forced: forced, isPrivate: isPrivate, tokens: estimateTokens(text))
    }

    /// Exact greetings and connectivity checks should not boot a CLI or load its integrations.
    /// Full-line matches keep real requests such as "teste a API" on the normal router.
    static func isSmallTalk(_ text: String) -> Bool {
        let phrases: Set<String> = ["oi", "oie", "ola", "alo", "e ai", "opa", "bom dia", "boa tarde", "boa noite",
                                    "hello", "hi", "hey", "ping", "teste", "test", "obrigado", "obrigada", "valeu", "thanks"]
        let lines = text.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { line in
            let normalized = line.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return phrases.contains(normalized)
        }
    }

    /// Rough token count (about 3.5 characters per token for Portuguese and code).
    public static func estimateTokens(_ text: String) -> Int {
        Int((Double(text.unicodeScalars.count) / 3.5).rounded(.up))
    }
}
