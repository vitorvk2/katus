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
                do {
                    return try await LanguageModelSession(instructions: instructions)
                        .respond(to: prompt, schema: schema, options: options).content
                } catch where isRefusal(error) {
                    return try await LanguageModelSession(model: permissive, instructions: instructions)
                        .respond(to: prompt, schema: schema, options: options).content
                }
            }
        } catch is DeadlineExceeded {
            throw KatusError("the on-device model did not answer within \(timeout)")
        }
    }

    /// The default guardrails turn down harmless requests, more so outside English: in Portuguese "prazer"
    /// (pleasure, as in enjoying one's work) or a question about one's photos is refused. A refused request
    /// is put again to the model with the permissive guardrails, which answer it.
    static let permissive = SystemLanguageModel(guardrails: .permissiveContentTransformations)

    static func isRefusal(_ error: Error) -> Bool {
        if let error = error as? LanguageModelSession.GenerationError, case .guardrailViolation = error { return true }
        if #available(macOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal: return true
            default: return false
            }
        }
        return false
    }
}
