import Foundation

/// Chat model behind an OpenAI-compatible endpoint: the local oMLX models and OpenRouter. With the
/// katus tools it calls them as functions: the engine runs each call and hands the result back,
/// until the model answers.
public struct HTTPAgent: Agent {
    public let destination: Destination
    let client: OpenAIClient
    let defaultModel: String

    /// Calls in one turn before the model has to answer with what it has.
    static let toolRounds = 8

    public init(destination: Destination, client: OpenAIClient, defaultModel: String) {
        self.destination = destination
        self.client = client
        self.defaultModel = defaultModel
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var messages: [JSONValue] = []
                if let system = request.system, !system.isEmpty { messages.append(Self.message("system", system)) }
                messages += request.history.map { Self.message($0.role, $0.content) }
                messages.append(Self.message("user", request.prompt))
                let model = request.model ?? defaultModel
                var tools = request.toolbox?.openAI
                do {
                    var reply = ""
                    for round in 0...Self.toolRounds {
                        var calls: [(id: String, name: String, arguments: String)] = []
                        var said = ""
                        do {
                            // The last round goes without tools, so the model answers with what it found.
                            for try await event in client.chat(model: model, messages: messages, tools: round < Self.toolRounds ? tools : nil) {
                                switch event {
                                case .delta(let text):
                                    said += text
                                    continuation.yield(.text(text))
                                case .usage(let input, let output):
                                    continuation.yield(.usage(input: input, output: output, costUSD: nil))
                                case .toolCall(let id, let name, let arguments):
                                    calls.append((id, name, arguments))
                                }
                            }
                        } catch let error as AgentError where round == 0 && tools != nil && !error.rateLimited && error.message.hasPrefix("HTTP 4") {
                            // A model that takes no tools answers without them.
                            tools = nil
                            continue
                        }
                        reply += said
                        guard let toolbox = request.toolbox, !calls.isEmpty else { break }
                        messages.append(.object([
                            "role": .string("assistant"),
                            "content": said.isEmpty ? .null : .string(said),
                            "tool_calls": .array(calls.map { call in
                                .object(["id": .string(call.id), "type": .string("function"),
                                         "function": .object(["name": .string(call.name), "arguments": .string(call.arguments)])])
                            }),
                        ]))
                        for call in calls {
                            let arguments = JSONValue.parse(call.arguments) ?? .object([:])
                            continuation.yield(.tool(name: call.name, detail: summarize(arguments)))
                            let result = await toolbox.call(call.name, arguments)
                            continuation.yield(.toolDone)
                            messages.append(.object(["role": .string("tool"), "tool_call_id": .string(call.id),
                                                     "content": .string(result)]))
                        }
                        if !said.isEmpty {
                            reply += "\n\n"
                            continuation.yield(.text("\n\n"))
                        }
                    }
                    continuation.yield(.done(reply: reply.trimmingCharacters(in: .whitespacesAndNewlines), structured: nil))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func message(_ role: String, _ content: String) -> JSONValue {
        .object(["role": .string(role), "content": .string(content)])
    }
}
