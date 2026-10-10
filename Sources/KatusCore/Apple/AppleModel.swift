import Foundation
import FoundationModels

/// Every call to the on-device model goes through here with a cap on its answer and on its time.
/// Left alone, the model can keep writing a free-text field until its context is full, which
/// takes minutes and still ends in an error.
enum AppleModel {
    static func respond(instructions: String, to prompt: String, schema: GenerationSchema,
                        maxTokens: Int, timeout: Duration) async throws -> GeneratedContent {
        let options = GenerationOptions(temperature: 0, maximumResponseTokens: maxTokens)
        do {
            return try await withDeadline(timeout) {
                let session = LanguageModelSession(instructions: instructions)
                return try await session.respond(to: prompt, schema: schema, options: options).content
            }
        } catch is DeadlineExceeded {
            throw KatusError("the on-device model did not answer within \(timeout)")
        }
    }
}
