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
        if let effort = request.effort { args += ["--effort", effort.rawValue] }
        if let session = request.session { args += ["--conversation", session] }
        args += extraArguments
        var prompt = request.prompt
        if let system = request.system, !system.isEmpty {
            prompt = "<context>\n\(system)\n</context>\n\n\(request.prompt)"
        }
        let message: JSONValue = .object(["event": .string("user"), "message": .object(["content": .string(prompt)])])
        // agy starts the katus MCP server from its own config; the run's job (or, in the sandbox, the
        // bridge's token) reaches it through agy's environment, which it passes on.
        let toolEnvironment = request.tools?.environment ?? [:]
        var sandbox = request.sandbox
        sandbox?.environment.merge(toolEnvironment) { $1 }
        let command = sandbox?.wrap("agy", arguments: args) ?? (executable: binary, arguments: args)
        let stream = runCLI(executable: command.executable, arguments: command.arguments, cwd: request.cwd,
                            stdin: Data((message.compactText + "\n").utf8), environment: sandbox?.environment ?? toolEnvironment,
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

extension AgyAgent {
    /// agy only reads MCP servers from its config, so katus is added there once, next to the user's own;
    /// each run then tells it the job through its environment.
    static func registerKatus(agy: String, katus: String) async {
        let config = Paths.home.appending(path: ".gemini/config/mcp_config.json")
        let current = (try? Data(contentsOf: config)).flatMap(JSONValue.parse)?["mcpServers"]?["katus"]
        guard current?["command"]?.string != katus || current?["args"]?.array?.first?.string != "mcp" else { return }
        let result = try? await ChildProcess.output(executable: agy, arguments: ["mcp", "add", "katus", katus, "mcp"],
                                                    cwd: Paths.home, environment: SystemEnv.forChildren(), timeout: .seconds(30))
        if result?.status == 0 {
            Log.info("agy: added the katus MCP server to its config")
        } else {
            Log.warn("agy: could not add the katus MCP server: \(result?.stderr.suffix(200) ?? "did not run")")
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
            } else if kind == "tool" || kind == "checkpoint", let index = step["step_index"]?.int {
                var events: [AgentEvent] = []
                if announcedSteps.insert(index).inserted {
                    // A checkpoint is agy folding its context into a summary to keep going.
                    events.append(kind == "checkpoint" ? .tool(name: AgentEvent.compaction, detail: "") : Self.tool(step))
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

    /// agy's tools by the names the other agents' steps go by, with what each one works on.
    static let toolNames = [
        "run_command": "shell", "view_file": "read", "view_file_outline": "read", "list_dir": "ls",
        "grep_search": "grep", "find_by_name": "find", "write_to_file": "edit", "replace_file_content": "edit",
        "multi_replace_file_content": "edit", "search_web": "web", "read_url_content": "fetch",
    ]
    static let detailKeys = ["CommandLine", "Command", "AbsolutePath", "TargetFile", "DirectoryPath", "SearchPath",
                             "Query", "Url", "Pattern", "SearchDirectory"]

    static func tool(_ step: JSONValue) -> AgentEvent {
        let raw = step["tool_name"]?.string ?? step["tool_info"]?["name"]?.string ?? "tool"
        let parameters = step["tool_info"]?["parameters"]
        // An MCP call goes by the server and tool it calls, as the other agents' do.
        if raw == "call_mcp_tool", let server = parameters?["ServerName"]?.string, let tool = parameters?["ToolName"]?.string {
            return .tool(name: "\(server).\(tool)", detail: String(summarize(parameters?["Arguments"]).prefix(160)))
        }
        let detail = detailKeys.lazy.compactMap { parameters?[$0]?.string }.first ?? summarize(parameters)
        return .tool(name: toolNames[raw] ?? raw, detail: String(detail.prefix(160)))
    }

    public mutating func finish() throws -> [AgentEvent] {
        if !finished { throw AgentError(message: "agy ended without a result") }
        return []
    }
}
