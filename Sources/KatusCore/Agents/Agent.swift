import Foundation

/// The katus MCP server, handed to CLI agents so they can reach the long-term memory.
public struct MemoryTools: Sendable, Equatable {
    /// The katus executable (`katus mcp` serves the tools).
    public var binary: String
    public var jobID: String

    public init(binary: String, jobID: String) {
        self.binary = binary
        self.jobID = jobID
    }

    /// MCP config in the format Claude Code reads from `--mcp-config`.
    public var claudeConfig: String {
        let server: JSONValue = .object([
            "command": .string(binary),
            "args": .array([.string("mcp")]),
            "env": .object(["KATUS_JOB_ID": .string(jobID)]),
        ])
        return JSONValue.object(["mcpServers": .object(["katus": server])]).compactText
    }

    /// Config overrides in the format Codex reads from `-c`. `exec` cannot ask for approval,
    /// so the server is marked as pre-approved (`approve`); otherwise every call is refused.
    public var codexOverrides: [String] {
        ["-c", "mcp_servers.katus.command=\"\(binary)\"",
         "-c", "mcp_servers.katus.args=[\"mcp\"]",
         "-c", "mcp_servers.katus.env={ KATUS_JOB_ID = \"\(jobID)\" }",
         "-c", "mcp_servers.katus.default_tools_approval_mode=\"approve\""]
    }
}

public struct AgentRequest: Sendable {
    public var prompt: String
    /// Appended to the agent's own system prompt.
    public var system: String?
    public var cwd: URL
    /// Native session to resume (same agent continuing the same job).
    public var session: String?
    public var model: String?
    /// Prior turns, only used by the HTTP agents (CLIs keep their own history).
    public var history: [ChatMessage]
    /// JSON schema for structured output (Claude only).
    public var jsonSchema: String?
    /// Disables every tool for this run (Claude only).
    public var noTools: Bool
    /// Long-term memory tools (Claude and Codex).
    public var memory: MemoryTools?

    public init(prompt: String, system: String? = nil, cwd: URL, session: String? = nil, model: String? = nil,
                history: [ChatMessage] = [], jsonSchema: String? = nil, noTools: Bool = false, memory: MemoryTools? = nil) {
        self.prompt = prompt
        self.system = system
        self.cwd = cwd
        self.session = session
        self.model = model
        self.history = history
        self.jsonSchema = jsonSchema
        self.noTools = noTools
        self.memory = memory
    }
}

/// Normalized event every agent adapter emits.
public enum AgentEvent: Sendable, Equatable {
    case session(String)
    case text(String)
    case tool(name: String, detail: String)
    case usage(input: Int, output: Int, costUSD: Double?)
    case warning(String)
    case done(reply: String, structured: JSONValue?)
}

public struct AgentError: Error, LocalizedError, Sendable {
    public var message: String
    /// Quota or rate limit: the engine may retry on a fallback agent.
    public var rateLimited: Bool

    public init(message: String, rateLimited: Bool = false) {
        self.message = message
        self.rateLimited = rateLimited
    }

    public var errorDescription: String? { message }

    public static func looksLikeRateLimit(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["rate limit", "rate_limit", "usage limit", "quota", "429", "too many requests"].contains { t.contains($0) }
    }
}

public protocol Agent: Sendable {
    var destination: Destination { get }
    func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error>
}

/// Turns one line of a CLI's JSON stream into agent events.
public protocol LineParser {
    mutating func parse(_ line: String) throws -> [AgentEvent]
    /// Called at EOF; throws when the stream ended without a result.
    mutating func finish() throws -> [AgentEvent]
}

/// Runs a CLI and feeds its stdout through `parser`.
func runCLI<P: LineParser & Sendable>(
    executable: String,
    arguments: [String],
    cwd: URL,
    stdin: Data?,
    parser: P
) -> AsyncThrowingStream<AgentEvent, Error> {
    AsyncThrowingStream { continuation in
        let lines = ChildProcess.lines(executable: executable, arguments: arguments, cwd: cwd,
                                       stdin: stdin, environment: SystemEnv.forChildren())
        let task = Task {
            var parser = parser
            do {
                for try await line in lines {
                    for event in try parser.parse(line) { continuation.yield(event) }
                }
                for event in try parser.finish() { continuation.yield(event) }
                continuation.finish()
            } catch let failure as ProcessFailure {
                continuation.finish(throwing: AgentError(
                    message: failure.localizedDescription,
                    rateLimited: AgentError.looksLikeRateLimit(failure.stderr)))
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

/// Short human summary of a tool call's input.
func summarize(_ input: JSONValue?) -> String {
    guard let input else { return "" }
    for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt"] {
        if let value = input[key]?.string { return String(value.prefix(160)) }
    }
    return String(input.compactText.prefix(160))
}
