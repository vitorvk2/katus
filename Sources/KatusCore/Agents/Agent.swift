import Foundation

/// The katus MCP server, handed to CLI agents so they can reach the long-term memory.
public struct KatusTools: Sendable, Equatable {
    /// The katus executable (`katus mcp` serves the tools).
    public var binary: String
    public var jobID: String
    /// The run these tools serve; delegations made through them hang from it.
    public var run: String?
    /// Adds the tools to delegate work and open terminals (the conductor's).
    public var orchestrator: Bool
    /// For an agent in the sandbox: the tools are reached over the bridge (`SandboxBridge`), which
    /// knows the job and run by the token.
    public var bridge: Bridge?

    public struct Bridge: Sendable, Equatable {
        /// host:port as the container sees the Mac.
        public var endpoint: String
        public var token: String

        public init(endpoint: String, token: String) {
            self.endpoint = endpoint
            self.token = token
        }
    }

    public init(binary: String, jobID: String, run: String? = nil, orchestrator: Bool = false, bridge: Bridge? = nil) {
        self.binary = binary
        self.jobID = jobID
        self.run = run
        self.orchestrator = orchestrator
        self.bridge = bridge
    }

    var environment: [String: String] {
        if let bridge { return ["KATUS_BRIDGE": bridge.endpoint, "KATUS_BRIDGE_TOKEN": bridge.token] }
        var env = ["KATUS_JOB_ID": jobID]
        if let run { env["KATUS_RUN_ID"] = run }
        if orchestrator { env["KATUS_ORCHESTRATOR"] = "1" }
        return env
    }

    /// What starts the server: `katus mcp`, or in the sandbox the bridge's client in the image.
    var command: (executable: String, arguments: [String]) {
        bridge == nil ? (binary, ["mcp"]) : ("katus-bridge", [])
    }

    /// MCP config in the format Claude Code reads from `--mcp-config`.
    public var claudeConfig: String {
        let server: JSONValue = .object([
            "command": .string(command.executable),
            "args": .array(command.arguments.map { .string($0) }),
            "env": .object(environment.mapValues { .string($0) }),
        ])
        return JSONValue.object(["mcpServers": .object(["katus": server])]).compactText
    }

    /// The server as Codex's `mcp_servers.katus` config table. Its tools are pre-approved (`approve`):
    /// they only reach the memory, and asking each time would interrupt every lookup.
    public var codexConfig: JSONValue {
        .object([
            "command": .string(command.executable),
            "args": .array(command.arguments.map { .string($0) }),
            "env": .object(environment.mapValues { .string($0) }),
            "default_tools_approval_mode": .string("approve"),
        ])
    }
}

/// Takes messages for an agent while it runs, so the user (or the conductor) can steer it
/// mid-turn. `post` returns false once the run can no longer take them.
public final class AgentInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String) async -> Bool)?

    public init() {}

    /// True once the agent took the message (Codex confirms it; Claude reads it from its input).
    public func post(_ text: String) async -> Bool {
        guard let handler = lock.withLock({ self.handler }) else { return false }
        return await handler(text)
    }

    /// Called by the agent adapter while it can take messages.
    func attach(_ handler: @escaping @Sendable (String) async -> Bool) {
        lock.withLock { self.handler = handler }
    }

    func detach() {
        lock.withLock { handler = nil }
    }
}

/// Thrown by `withDeadline` when the time ran out.
struct DeadlineExceeded: Error {}

/// Runs `operation`, and gives up with `DeadlineExceeded` once `timeout` has passed; the operation is cancelled.
func withDeadline<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw CancellationError() }
        return first
    }
}

/// The processes behind an agent run. A stopped run's CLI takes a few seconds to wind down
/// (interrupt, then stdin closed, then signals); its slot and its folder wait for that.
public final class AgentLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [@Sendable () async -> Void] = []
    private var lastSign = ContinuousClock.now

    public init() {}

    /// The agent printed something: it is alive.
    func touch() {
        lock.withLock { lastSign = .now }
    }

    /// How long since the agent last printed anything.
    var silence: Duration {
        lock.withLock { ContinuousClock.now - lastSign }
    }

    func attach(_ wait: @escaping @Sendable () async -> Void) {
        lock.withLock { waits.append(wait) }
    }

    /// Returns once every process the run started has exited, or after `limit`.
    public func ended(limit: Duration = .seconds(15)) async {
        let pending = lock.withLock { waits }
        _ = try? await withDeadline(limit) {
            for wait in pending { await wait() }
        }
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
    /// Claude disables tools; Codex uses a read-only ephemeral thread and denies tool approval requests.
    public var noTools: Bool
    /// Long-term memory tools (Claude and Codex).
    public var tools: KatusTools?
    /// Sees each tool call that changes something before it runs (Claude and Codex).
    public var review: ToolReviewer?
    /// Puts the agent's questions to the user (Claude's AskUserQuestion, Codex's user input requests).
    public var ask: QuestionAsker?
    /// Messages for the agent while it runs.
    public var inbox: AgentInbox?
    /// How hard the agent thinks: Claude and agy take it as --effort, Codex per turn.
    public var effort: ReasoningEffort?
    /// Told about each process the agent starts, so the engine can wait for it to be gone.
    public var lifetime: AgentLifetime?
    /// Runs the agent in a container instead of on the Mac (Claude and Codex).
    public var sandbox: SandboxRun?
    /// The katus tools for agents that call functions themselves (the HTTP models, Apple Intelligence).
    public var toolbox: KatusToolbox?

    public init(prompt: String, system: String? = nil, cwd: URL, session: String? = nil, model: String? = nil,
                history: [ChatMessage] = [], jsonSchema: String? = nil, noTools: Bool = false, tools: KatusTools? = nil,
                review: ToolReviewer? = nil, ask: QuestionAsker? = nil, inbox: AgentInbox? = nil, effort: ReasoningEffort? = nil,
                lifetime: AgentLifetime? = nil) {
        self.prompt = prompt
        self.system = system
        self.cwd = cwd
        self.session = session
        self.model = model
        self.history = history
        self.jsonSchema = jsonSchema
        self.noTools = noTools
        self.tools = tools
        self.review = review
        self.ask = ask
        self.inbox = inbox
        self.effort = effort
        self.lifetime = lifetime
    }
}

/// Normalized event every agent adapter emits.
public enum AgentEvent: Sendable, Equatable {
    case session(String)
    case text(String)
    case tool(name: String, detail: String)
    /// The tool called last finished; the agent is thinking again.
    case toolDone
    case usage(input: Int, output: Int, costUSD: Double?)
    case warning(String)
    case done(reply: String, structured: JSONValue?)

    /// The step an agent reports, as a tool, while it compacts its own context to keep going.
    public static let compaction = "compaction"
}

public struct AgentError: Error, LocalizedError, Sendable {
    public var message: String
    /// Quota or rate limit: the engine may retry on a fallback agent.
    public var rateLimited: Bool
    /// The conversation outgrew the model's context: the engine may compact it and try again.
    public var contextOverflow: Bool

    public init(message: String, rateLimited: Bool = false, contextOverflow: Bool? = nil) {
        self.message = message
        self.rateLimited = rateLimited
        self.contextOverflow = contextOverflow ?? Self.looksLikeContextOverflow(message)
    }

    public var errorDescription: String? { message }

    public static func looksLikeRateLimit(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["rate limit", "rate_limit", "usage limit", "quota", "429", "too many requests"].contains { t.contains($0) }
    }

    /// "Prompt is too long" from Claude, and the ways other models say the same.
    public static func looksLikeContextOverflow(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["prompt is too long", "context window", "context_length_exceeded", "maximum context length",
                "input is too long"].contains { t.contains($0) }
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
    lifetime: AgentLifetime? = nil,
    parser: P
) -> AsyncThrowingStream<AgentEvent, Error> {
    AsyncThrowingStream { continuation in
        let lines = ChildProcess.lines(executable: executable, arguments: arguments, cwd: cwd,
                                       stdin: stdin, environment: SystemEnv.forChildren().merging(environment) { $1 })
        let task = Task {
            var parser = parser
            do {
                for try await line in lines {
                    lifetime?.touch()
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
