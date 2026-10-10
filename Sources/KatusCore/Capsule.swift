import Foundation
import FoundationModels
import NaturalLanguage

/// Keeps the job capsule: a short living summary handed to whichever agent
/// picks the job up next, so switching agents never means rereading everything.
public struct CapsuleWriter: Sendable {
    let client: OpenAIClient
    let model: String

    public init(client: OpenAIClient, model: String) {
        self.client = client
        self.model = model
    }

    static let instructions = """
    You maintain the capsule of a job: a living summary used to hand context from one AI agent to another. \
    Update the capsule with the latest turn. Format it as Markdown: one bullet per heading, in this order, each starting with the heading in bold \
    (- **Goal:** ..., - **Decisions:** ..., - **Current state:** ..., - **Files and resources:** ..., - **Open items:** ...). Skip headings with nothing to say. \
    At most 200 words. Never invent facts. Write in the same language as the request. \
    Also return a title of up to 6 words for the whole job.
    """

    static let schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "title": .object(["type": .string("string")]),
            "capsule": .object(["type": .string("string")]),
        ]),
        "required": .array([.string("title"), .string("capsule")]),
        "additionalProperties": .bool(false),
    ])

    /// The language the job is in, named in English. Small models drift into English on short
    /// requests ("oi"), so it is named for them; the reply, usually longer, tips the balance.
    static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let code = recognizer.dominantLanguage?.rawValue else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: code)
    }

    /// Keeps the head and the tail of long texts, where the intent and the conclusion usually are.
    static func clip(_ text: String, _ limit: Int = 4000) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit / 2)) + "\n[...]\n" + String(text.suffix(limit / 2))
    }

    /// - Parameter onApple: write it with Apple Intelligence instead of the oMLX model
    ///   (used when local models are off). Its smaller window gets shorter excerpts.
    public func update(previous: String?, request: String, reply: String, destination: Destination,
                       onApple: Bool = false) async throws -> (title: String, capsule: String) {
        let limit = onApple ? 1200 : 4000
        let turn = """
        Current capsule:
        \(previous ?? "(empty, this is the first turn)")

        Latest request:
        \(Self.clip(request, limit))

        Reply from \(destination.rawValue):
        \(Self.clip(reply, limit))
        """ + (Self.language(of: request + "\n" + reply).map {
            "\n\nWrite the whole capsule, headings included, and the title in \($0)."
        } ?? "")
        if onApple { return try await updateOnApple(turn) }
        let raw = try await client.complete(
            model: model,
            messages: [ChatMessage(role: "system", content: Self.instructions), ChatMessage(role: "user", content: turn)],
            schema: Self.schema, maxTokens: 600, timeout: 120)
        guard let json = JSONValue.parse(raw), let capsule = json["capsule"]?.string, let title = json["title"]?.string else {
            throw KatusError("capsule writer returned invalid JSON")
        }
        return (title, capsule)
    }

    private func updateOnApple(_ turn: String) async throws -> (title: String, capsule: String) {
        let root = DynamicGenerationSchema(name: "Capsule", properties: [
            DynamicGenerationSchema.Property(name: "title", schema: DynamicGenerationSchema(type: String.self)),
            DynamicGenerationSchema.Property(name: "capsule", schema: DynamicGenerationSchema(type: String.self)),
        ])
        let session = LanguageModelSession(instructions: Self.instructions)
        let content = try await session.respond(to: turn, schema: GenerationSchema(root: root, dependencies: [])).content
        return (try content.value(String.self, forProperty: "title"), try content.value(String.self, forProperty: "capsule"))
    }
}
