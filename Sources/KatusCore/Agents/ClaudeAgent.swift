import Foundation

/// Claude Code in print mode (`claude -p`), streaming JSON events.
public struct ClaudeAgent: Agent {
    public let destination: Destination = .claude
    let binary: String
    let extraArguments: [String]

    /// Milliseconds a katus tool call may take; the engine expires approvals well before this.
    static let toolTimeout = 2 * 60 * 60 * 1000

    public init(binary: String, extraArguments: [String]) {
        self.binary = binary
        self.extraArguments = extraArguments
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        if let model = request.model { args += ["--model", model] }
        if let session = request.session { args += ["--resume", session] }
        if let system = request.system, !system.isEmpty { args += ["--append-system-prompt", system] }
        if let schema = request.jsonSchema { args += ["--json-schema", schema] }
        if request.noTools {
            args += ["--tools", ""]
        } else {
            args += extraArguments
            if let tools = request.tools {
                // The memory tools are allowed up front; anything else that needs permission
                // goes through the katus permission tool, which waits for the user's answer.
                args += ["--mcp-config", tools.claudeConfig, "--allowedTools", "mcp__katus"]
                if tools.askPermission { args += ["--permission-prompt-tool", KatusTools.permissionTool] }
            }
        }
        // The prompt goes through stdin so large inputs never hit the argv limit.
        // An unanswered permission request keeps the tool call open, so its timeout is raised.
        return runCLI(executable: binary, arguments: args, cwd: request.cwd, stdin: Data(request.prompt.utf8),
                      environment: ["MCP_TOOL_TIMEOUT": String(Self.toolTimeout)], parser: ClaudeParser())
    }
}

public struct ClaudeParser: LineParser, Sendable {
    private var sawDelta = false
    private var assistantText = ""
    private var finished = false

    public init() {}

    public mutating func parse(_ line: String) throws -> [AgentEvent] {
        guard let json = JSONValue.parse(line) else { return [] }
        switch json["type"]?.string {
        case "system":
            if json["subtype"]?.string == "init", let id = json["session_id"]?.string { return [.session(id)] }
        case "stream_event":
            let event = json["event"]
            if event?["type"]?.string == "message_start", sawDelta { return [.text("\n\n")] }
            if event?["type"]?.string == "content_block_delta",
               event?["delta"]?["type"]?.string == "text_delta",
               let text = event?["delta"]?["text"]?.string {
                sawDelta = true
                return [.text(text)]
            }
        case "assistant":
            var out: [AgentEvent] = []
            for block in json["message"]?["content"]?.array ?? [] {
                switch block["type"]?.string {
                case "tool_use":
                    // Structured output is delivered through a synthetic tool; it is not real work.
                    let name = block["name"]?.string ?? "tool"
                    if name != "StructuredOutput" { out.append(.tool(name: name, detail: summarize(block["input"]))) }
                case "text":
                    if let text = block["text"]?.string {
                        assistantText += text
                        if !sawDelta { out.append(.text(text)) }
                    }
                default: break
                }
            }
            return out
        case "result":
            finished = true
            if json["is_error"]?.bool == true {
                let message = json["result"]?.string ?? json["subtype"]?.string ?? "claude returned an error"
                throw AgentError(message: message,
                                 rateLimited: json["api_error_status"]?.int == 429 || AgentError.looksLikeRateLimit(message))
            }
            let usage = json["usage"]
            let input = (usage?["input_tokens"]?.int ?? 0)
                + (usage?["cache_read_input_tokens"]?.int ?? 0)
                + (usage?["cache_creation_input_tokens"]?.int ?? 0)
            return [
                .usage(input: input, output: usage?["output_tokens"]?.int ?? 0, costUSD: json["total_cost_usd"]?.double),
                .done(reply: json["result"]?.string ?? assistantText, structured: json["structured_output"]),
            ]
        default: break
        }
        return []
    }

    public mutating func finish() throws -> [AgentEvent] {
        if !finished { throw AgentError(message: "claude ended without a result") }
        return []
    }
}
