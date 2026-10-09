import Foundation

/// Chat model behind an OpenAI-compatible endpoint: the local oMLX models and OpenRouter.
public struct HTTPAgent: Agent {
    public let destination: Destination
    let client: OpenAIClient
    let defaultModel: String

    public init(destination: Destination, client: OpenAIClient, defaultModel: String) {
        self.destination = destination
        self.client = client
        self.defaultModel = defaultModel
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var messages: [ChatMessage] = []
                if let system = request.system, !system.isEmpty { messages.append(ChatMessage(role: "system", content: system)) }
                messages += request.history
                messages.append(ChatMessage(role: "user", content: request.prompt))
                do {
                    var reply = ""
                    for try await event in client.stream(model: request.model ?? defaultModel, messages: messages) {
                        switch event {
                        case .delta(let text):
                            reply += text
                            continuation.yield(.text(text))
                        case .usage(let input, let output):
                            continuation.yield(.usage(input: input, output: output, costUSD: nil))
                        }
                    }
                    continuation.yield(.done(reply: reply, structured: nil))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
