import Foundation
import FoundationModels

/// Runs the local and heavy destinations on Apple Intelligence when the oMLX models are turned off,
/// so short and private work still stays on the Mac.
public struct AppleAgent: Agent {
    public let destination: Destination

    /// The on-device model has a 4k-token window; earlier turns are trimmed to leave room for the answer.
    static let historyCharacters = 3000

    public init(destination: Destination) {
        self.destination = destination
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard AppleGatekeeper.isAvailable else {
                        throw AgentError(message: "Apple Intelligence is not available on this Mac. Turn on local models (oMLX) in Settings.")
                    }
                    var reply = ""
                    // The katus tools, as Apple's tools; each call shows in the timeline like any agent's.
                    let tools = request.toolbox.map { toolbox in
                        AppleKatusTool.all(toolbox) { call in
                            if let call { continuation.yield(.tool(name: call.name, detail: call.detail)) } else { continuation.yield(.toolDone) }
                        }
                    } ?? []
                    func stream(_ model: SystemLanguageModel) async throws {
                        let session = LanguageModelSession(model: model, tools: tools, instructions: request.system ?? "")
                        for try await snapshot in session.streamResponse(to: Self.prompt(request)) {
                            let text = snapshot.content
                            if text.hasPrefix(reply) {
                                let delta = String(text.dropFirst(reply.count))
                                if !delta.isEmpty { continuation.yield(.text(delta)) }
                            }
                            reply = text
                        }
                    }
                    do {
                        try await stream(.default)
                    } catch where AppleModel.isRefusal(error) && reply.isEmpty {
                        try await stream(AppleModel.permissive)
                    }
                    continuation.yield(.done(reply: reply, structured: nil))
                    continuation.finish()
                } catch let error as LanguageModelSession.GenerationError {
                    continuation.finish(throwing: AgentError(message: Self.describe(error)))
                } catch {
                    if #available(macOS 27.0, *), let error = error as? LanguageModelError {
                        continuation.finish(throwing: AgentError(message: Self.describe(error)))
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func prompt(_ request: AgentRequest) -> String {
        guard !request.history.isEmpty else { return request.prompt }
        var earlier = request.history.map { "\($0.role == "user" ? "User" : "Assistant"): \($0.content)" }.joined(separator: "\n\n")
        if earlier.count > historyCharacters { earlier = "…" + earlier.suffix(historyCharacters) }
        return "Earlier in this conversation:\n\(earlier)\n\nNow:\n\(request.prompt)"
    }

    @available(macOS 27.0, *)
    static func describe(_ error: LanguageModelError) -> String {
        switch error {
        case .contextSizeExceeded:
            "This request is too long for Apple Intelligence. Turn on local models (oMLX) or send it to a cloud agent."
        case .guardrailViolation, .refusal:
            "Apple Intelligence declined this request."
        default:
            "Apple Intelligence failed: \(error.localizedDescription)"
        }
    }

    static func describe(_ error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .exceededContextWindowSize:
            "This request is too long for Apple Intelligence. Turn on local models (oMLX) or send it to a cloud agent."
        case .guardrailViolation:
            "Apple Intelligence declined this request."
        default:
            "Apple Intelligence failed: \(error.localizedDescription)"
        }
    }
}
