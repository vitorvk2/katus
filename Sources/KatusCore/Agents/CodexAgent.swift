import Foundation

/// Codex CLI in exec mode (`codex exec --json`).
public struct CodexAgent: Agent {
    public let destination: Destination = .codex
    let binary: String
    let extraArguments: [String]

    public init(binary: String, extraArguments: [String]) {
        self.binary = binary
        self.extraArguments = extraArguments
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        var args = ["exec"]
        if let session = request.session { args += ["resume", session] }
        args += ["--json", "--skip-git-repo-check"]
        if request.session == nil {
            args += ["-C", request.cwd.path] + extraArguments
        } else {
            args += Self.resumeArguments(extraArguments)
        }
        if let model = request.model { args += ["-m", model] }
        if let memory = request.memory { args += memory.codexOverrides }
        args.append("-")
        // Codex has no system prompt flag; extra context rides on top of the prompt.
        var prompt = request.prompt
        if let system = request.system, !system.isEmpty {
            prompt = "<context>\n\(system)\n</context>\n\n\(request.prompt)"
        }
        return runCLI(executable: binary, arguments: args, cwd: request.cwd,
                      stdin: Data(prompt.utf8), parser: CodexParser())
    }

    /// `exec resume` has no `--sandbox` flag, so the sandbox mode goes in as a config override.
    static func resumeArguments(_ arguments: [String]) -> [String] {
        guard let i = arguments.firstIndex(of: "--sandbox"), i + 1 < arguments.count else { return [] }
        return ["-c", "sandbox_mode=\"\(arguments[i + 1])\""]
    }
}

public struct CodexParser: LineParser, Sendable {
    private var lastMessage = ""
    private var finished = false

    public init() {}

    public mutating func parse(_ line: String) throws -> [AgentEvent] {
        guard let json = JSONValue.parse(line) else { return [] }
        let item = json["item"]
        switch json["type"]?.string {
        case "thread.started":
            if let id = json["thread_id"]?.string { return [.session(id)] }
        case "item.started":
            switch item?["type"]?.string {
            case "command_execution":
                return [.tool(name: "shell", detail: String((item?["command"]?.string ?? "").prefix(160)))]
            case "mcp_tool_call":
                let name = [item?["server"]?.string, item?["tool"]?.string].compactMap { $0 }.joined(separator: ".")
                return [.tool(name: name.isEmpty ? "mcp" : name, detail: "")]
            case "web_search":
                return [.tool(name: "web", detail: item?["query"]?.string ?? "")]
            default: break
            }
        case "item.completed":
            switch item?["type"]?.string {
            case "agent_message":
                let text = item?["text"]?.string ?? ""
                let separator = lastMessage.isEmpty ? "" : "\n\n"
                lastMessage = text
                return [.text(separator + text)]
            case "file_change":
                let paths = item?["changes"]?.array?.compactMap { $0["path"]?.string } ?? []
                return [.tool(name: "edit", detail: paths.joined(separator: ", "))]
            case "error":
                return [.warning(item?["message"]?.string ?? "codex reported an error")]
            default: break
            }
        case "turn.completed":
            finished = true
            let usage = json["usage"]
            return [
                .usage(input: usage?["input_tokens"]?.int ?? 0, output: usage?["output_tokens"]?.int ?? 0, costUSD: nil),
                .done(reply: lastMessage, structured: nil),
            ]
        case "turn.failed":
            let message = json["error"]?["message"]?.string ?? "codex turn failed"
            throw AgentError(message: message, rateLimited: AgentError.looksLikeRateLimit(message))
        case "error":
            // Stream hiccups that codex retries on its own.
            return [.warning(json["message"]?.string ?? "codex error")]
        default: break
        }
        return []
    }

    public mutating func finish() throws -> [AgentEvent] {
        if !finished { throw AgentError(message: "codex ended without completing the turn") }
        return []
    }
}
