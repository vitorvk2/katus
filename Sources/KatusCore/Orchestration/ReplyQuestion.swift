import Foundation
import FoundationModels

/// Tells whether a reply ends by waiting on the user, with Apple Intelligence when it is there
/// and a plain question mark at the end otherwise.
enum ReplyQuestion {
    static func asksTheUser(_ tail: String, usingApple: Bool = true) async -> Bool {
        let endsAsking = tail.hasSuffix("?") || tail.hasSuffix("?**") || tail.hasSuffix("?)")
        guard usingApple, AppleGatekeeper.isAvailable else { return endsAsking }
        do {
            let answer = DynamicGenerationSchema(name: "Answer", anyOf: ["yes", "no"])
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Verdict", properties: [
                DynamicGenerationSchema.Property(name: "waits", schema: DynamicGenerationSchema(referenceTo: "Answer")),
            ]), dependencies: [answer])
            let content = try await AppleModel.respond(instructions: """
            Read the end of an AI agent's reply. Answer yes when it asks the user to decide, choose, confirm or provide \
            something before the work can go on. Answer no when the work is done and any question is only an offer of more help.
            """, to: tail, schema: schema, maxTokens: 20, timeout: .seconds(15))
            return try content.value(String.self, forProperty: "waits") == "yes"
        } catch {
            return endsAsking
        }
    }

    /// The last sentence with a question mark, for the notification.
    static func question(in tail: String) -> String {
        let lines = tail.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let asking = lines.last { $0.contains("?") } ?? tail
        return asking.count > 240 ? String(asking.suffix(240)) : asking
    }
}
