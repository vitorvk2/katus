import Foundation

public struct GatekeeperVerdict: Sendable, Equatable {
    public var destination: Destination
    public var confidence: Double
    public var sensitive: Bool
    public var title: String

    /// Only the destination is mandatory. Grammar-constrained decoding still lets a small
    /// model pad with whitespace until it runs out of tokens, so a cut-off object is
    /// salvaged field by field instead of being thrown away.
    public static func parse(_ raw: String) -> GatekeeperVerdict? {
        if let json = JSONValue.parse(raw),
           let destination = json["destination"]?.string.flatMap(Destination.init(rawValue:)) {
            return GatekeeperVerdict(destination: destination,
                                     confidence: json["confidence"]?.double ?? 0.5,
                                     sensitive: json["sensitive"]?.bool ?? false,
                                     title: json["title"]?.string ?? "")
        }
        func field(_ name: String, _ pattern: String) -> String? {
            let regex = try? NSRegularExpression(pattern: "\"\(name)\"\\s*:\\s*\(pattern)")
            let range = NSRange(raw.startIndex..., in: raw)
            guard let match = regex?.firstMatch(in: raw, range: range), let r = Range(match.range(at: 1), in: raw) else { return nil }
            return String(raw[r])
        }
        guard let destination = field("destination", "\"(\\w+)\"").flatMap(Destination.init(rawValue:)) else { return nil }
        return GatekeeperVerdict(destination: destination,
                                 confidence: field("confidence", "([0-9.]+)").flatMap(Double.init) ?? 0.5,
                                 sensitive: field("sensitive", "(true|false)") == "true",
                                 title: field("title", "\"([^\"]*)\"") ?? "")
    }
}

/// Stage 1: the small always-loaded local model that picks a destination.
public struct Gatekeeper: Sendable {
    let client: OpenAIClient
    let model: String

    public init(client: OpenAIClient, model: String) {
        self.client = client
        self.model = model
    }

    static let guide: [(Destination, String)] = [
        (.local, "short, simple language work: understand, summarize or translate a short text, classify, extract data, simple math, short answers."),
        (.heavy, "same kind of work as local but needing more reasoning, about personal or private content (finances, health, journal, personal email)."),
        (.openrouter, "general knowledge questions or idea generation, with no personal data, that deserve a fuller answer."),
        (.claude, "writing or reviewing texts that matter (formal emails, messages to recruiters or clients, documents, resumes), organizing or querying Notion and Obsidian, planning, analysis, architecture decisions, multi-step work that is not code."),
        (.codex, "any coding work: implement, fix bugs, refactor, run tests, review diffs, commands inside a repository."),
        (.agy, "web research, news, current prices, long documents or PDFs, images."),
        (.conductor, "the request mixes several areas (for example research + implement + document) or must be split across agents."),
    ]

    /// The prompt lists only the destinations the user has turned on.
    static func instructions(available: Set<Destination>) -> String {
        let destinations = guide.filter { available.contains($0.0) }.map { "- \($0.0.rawValue): \($0.1)" }
        return """
        You are the gatekeeper of Katus, a personal agent orchestrator. Your only job is to choose where the user's request goes. Never answer or execute the request.

        Destinations:
        \(destinations.joined(separator: "\n"))

        The request may be in Portuguese. Reply only with compact JSON on a single line. "confidence" goes from 0 to 1. "title" has up to 6 words in the request's language. "sensitive" is true when the request contains personal data.
        """
    }

    static func schema(available: Set<Destination>) -> JSONValue {
        let names = Destination.allCases.filter { available.contains($0) }.map { JSONValue.string($0.rawValue) }
        return .object([
            "type": .string("object"),
            "properties": .object([
                "destination": .object(["type": .string("string"), "enum": .array(names)]),
                "confidence": .object(["type": .string("number")]),
                "sensitive": .object(["type": .string("boolean")]),
                "title": .object(["type": .string("string")]),
            ]),
            "required": .array(["destination", "confidence", "sensitive", "title"].map { .string($0) }),
            "additionalProperties": .bool(false),
        ])
    }

    static func systemPrompt(continuing: Job?, corrections: [Decision], available: Set<Destination> = Set(Destination.allCases)) -> String {
        var prompt = instructions(available: available)
        if let job = continuing {
            let last = job.lastDestination?.rawValue ?? "unknown"
            prompt += "\n\nThis request continues the job \"\(job.title)\", last handled by \(last). Keep that destination unless the request clearly asks for a different kind of work."
        }
        if !corrections.isEmpty {
            prompt += "\n\nPast corrections from the user. Follow the same criteria:"
            for c in corrections {
                if let fixed = c.correctedTo { prompt += "\n- \"\(c.input.prefix(160))\" -> \(fixed.rawValue)" }
            }
        }
        return prompt
    }

    public func decide(_ text: String, continuing: Job?, corrections: [Decision],
                       available: Set<Destination> = Set(Destination.allCases)) async throws -> GatekeeperVerdict {
        let messages = [
            ChatMessage(role: "system", content: Self.systemPrompt(continuing: continuing, corrections: corrections, available: available)),
            ChatMessage(role: "user", content: text),
        ]
        let raw = try await client.complete(model: model, messages: messages, schema: Self.schema(available: available), maxTokens: 200, timeout: 30)
        guard let verdict = GatekeeperVerdict.parse(raw) else {
            throw KatusError("gatekeeper returned no destination: \(raw.prefix(200))")
        }
        return verdict
    }
}
