import Foundation

/// The katus MCP server, handed to CLI agents so they can reach the long-term memory
/// and, for Claude, ask the user before doing what its permissions do not cover.
public struct KatusTools: Sendable, Equatable {
    /// The katus executable (`katus mcp` serves the tools).
    public var binary: String
    public var jobID: String
    /// Serves the permission prompt tool, so Claude's permission requests reach the app.
    public var askPermission: Bool

    /// Name Claude Code is given in `--permission-prompt-tool`.
    public static let permissionTool = "mcp__katus__permission_prompt"

    public init(binary: String, jobID: String, askPermission: Bool = false) {
        self.binary = binary
        self.jobID = jobID
        self.askPermission = askPermission
    }

    var environment: [String: String] {
        var env = ["KATUS_JOB_ID": jobID]
        if askPermission { env["KATUS_PERMISSION_TOOL"] = "1" }
        return env
    }

    /// MCP config in the format Claude Code reads from `--mcp-config`.
    public var claudeConfig: String {
        let server: JSONValue = .object([
            "command": .string(binary),
            "args": .array([.string("mcp")]),
            "env": .object(environment.mapValues { .string($0) }),
        ])
        return JSONValue.object(["mcpServers": .object(["katus": server])]).compactText
    }

    /// The server as Codex's `mcp_servers.katus` config table. Its tools are pre-approved (`approve`):
    /// they only reach the memory, and asking each time would interrupt every lookup.
    public var codexConfig: JSONValue {
        .object([
            "command": .string(binary),
            "args": .array([.string("mcp")]),
            "env": .object(environment.mapValues { .string($0) }),
            "default_tools_approval_mode": .string("approve"),
        ])
    }
}

/// Asks the user whether an agent may do something; suspends until they answer.
public typealias Approver = @Sendable (_ tool: String, _ detail: String, _ reason: String?) async -> ApprovalAnswer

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
    public var tools: KatusTools?
    /// Answers permission requests from agents that ask over their own protocol (Codex).
    public var approve: Approver?

    public init(prompt: String, system: String? = nil, cwd: URL, session: String? = nil, model: String? = nil,
                history: [ChatMessage] = [], jsonSchema: String? = nil, noTools: Bool = false, tools: KatusTools? = nil,
                approve: Approver? = nil) {
        self.prompt = prompt
        self.system = system
        self.cwd = cwd
        self.session = session
        self.model = model
        self.history = history
        self.jsonSchema = jsonSchema
        self.noTools = noTools
        self.tools = tools
        self.approve = approve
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
    environment: [String: String] = [:],
    parser: P
) -> AsyncThrowingStream<AgentEvent, Error> {
    AsyncThrowingStream { continuation in
        let lines = ChildProcess.lines(executable: executable, arguments: arguments, cwd: cwd,
                                       stdin: stdin, environment: SystemEnv.forChildren().merging(environment) { $1 })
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

/// What an agent wants to do, in full, for the user to approve: the whole command, the file or the address.
func describeRequest(_ input: JSONValue?) -> String {
    guard let input else { return "" }
    for key in ["command", "file_path", "notebook_path", "path", "url", "query"] {
        if let value = input[key]?.string { return String(value.prefix(4000)) }
    }
    return String(input.compactText.prefix(2000))
}
