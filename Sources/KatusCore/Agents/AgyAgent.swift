import Foundation

/// Antigravity CLI in print mode, with stream-json in and out.
public struct AgyAgent: Agent {
    public let destination: Destination = .agy
    let binary: String
    let extraArguments: [String]

    public init(binary: String, extraArguments: [String]) {
        self.binary = binary
        self.extraArguments = extraArguments
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        var args = ["--output-format", "stream-json", "--input-format", "stream-json", "--disable-slash-commands"]
        if let model = request.model { args += ["--model", model] }
        if let session = request.session { args += ["--conversation", session] }
        args += extraArguments
        var prompt = request.prompt
        if let system = request.system, !system.isEmpty {
            prompt = "<context>\n\(system)\n</context>\n\n\(request.prompt)"
        }
        let message: JSONValue = .object(["event": .string("user"), "message": .object(["content": .string(prompt)])])
        let sandbox = request.sandbox
        let command = sandbox?.wrap("agy", arguments: args) ?? (executable: binary, arguments: args)
        let stream = runCLI(executable: command.executable, arguments: command.arguments, cwd: request.cwd,
                            stdin: Data((message.compactText + "\n").utf8), environment: sandbox?.environment ?? [:],
                            lifetime: request.lifetime, parser: AgyParser())
        guard let sandbox else { return stream }
        // A client stopped hard leaves its container running; it goes once the run is over.
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in stream { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                await sandbox.remove()
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await sandbox.remove() }
            }
        }
    }
}

public struct AgyParser: LineParser, Sendable {
    private var announcedSteps: Set<Int> = []
    private var finishedSteps: Set<Int> = []
    private var finished = false
    private static let endedStates: Set<String> = ["DONE", "ERROR", "CANCELED", "INTERRUPTED", "HALTED", "CLEARED"]

    public init() {}

    public mutating func parse(_ line: String) throws -> [AgentEvent] {
        guard let json = JSONValue.parse(line) else { return [] }
        switch json["event"]?.string {
        case "init":
            if let id = json["conversation_id"]?.string { return [.session(id)] }
        case "step_update":
            guard let step = json["step_update"] else { return [] }
            let kind = step["step_type"]?.string ?? ""
            if kind == "agent_response" {
                if let delta = step["text_delta"]?.string, !delta.isEmpty { return [.text(delta)] }
            } else if kind != "user_input", let index = step["step_index"]?.int {
                var events: [AgentEvent] = []
                if announcedSteps.insert(index).inserted {
                    // A checkpoint is agy folding its context into a summary to keep going.
                    let detail = step["title"]?.string ?? step["summary"]?.string ?? step["tool_name"]?.string ?? ""
                    events.append(kind == "checkpoint" ? .tool(name: AgentEvent.compaction, detail: "")
                                                       : .tool(name: kind, detail: String(detail.prefix(160))))
                }
                if let state = step["state"]?.string, Self.endedStates.contains(state), finishedSteps.insert(index).inserted {
                    events.append(.toolDone)
                }
                return events
            }
        case "result":
            finished = true
            let result = json["result"]
            guard result?["status"]?.string == "SUCCESS" else {
                let message = result?["error"]?.string ?? result?["error"]?.compactText ?? "agy returned \(result?["status"]?.string ?? "an error")"
                throw AgentError(message: message, rateLimited: AgentError.looksLikeRateLimit(message))
            }
            let usage = result?["usage"]
            return [
                .usage(input: usage?["input_tokens"]?.int ?? 0, output: usage?["output_tokens"]?.int ?? 0, costUSD: nil),
                .done(reply: (result?["response"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), structured: nil),
            ]
        default: break
        }
        return []
    }

    public mutating func finish() throws -> [AgentEvent] {
        if !finished { throw AgentError(message: "agy ended without a result") }
        return []
    }
}
