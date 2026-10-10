import Foundation

/// Claude Code driven the way its SDKs drive it: JSON messages both ways over stdio.
/// It skips its own permission prompts; tool calls that change something go to the Katus
/// guard as a PreToolUse hook, AskUserQuestion reaches the user, and messages posted to the
/// run's inbox steer it while it works.
public struct ClaudeAgent: Agent {
    public let destination: Destination = .claude
    let binary: String
    let extraArguments: [String]

    /// Milliseconds a katus tool call may take: `wait` for delegated agents can run long.
    static let toolTimeout = 2 * 60 * 60 * 1000
    /// Seconds Claude waits on the guard; an unanswered approval expires well before this.
    static let hookTimeout = 2 * 60 * 60
    /// Tools the guard sees. Reading tools never change anything and are left out.
    static let guardedTools = "Bash|Write|Edit|MultiEdit|NotebookEdit|WebFetch|mcp__.*"

    public init(binary: String, extraArguments: [String]) {
        self.binary = binary
        self.extraArguments = Self.withoutPermissionFlags(extraArguments)
    }

    /// Permissions are the guard's job now, so permission flags from older configs are dropped.
    static func withoutPermissionFlags(_ arguments: [String]) -> [String] {
        var kept: [String] = []
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--permission-mode", "--permission-prompt-tool": index += 2
            case "--dangerously-skip-permissions", "--allow-dangerously-skip-permissions": index += 1
            default:
                kept.append(arguments[index])
                index += 1
            }
        }
        return kept
    }

    func arguments(for request: AgentRequest) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", "--replay-user-messages", "--permission-prompt-tool", "stdio"]
        if let model = request.model { args += ["--model", model] }
        if let effort = request.effort { args += ["--effort", effort.rawValue] }
        if let session = request.session { args += ["--resume", session] }
        if let system = request.system, !system.isEmpty { args += ["--append-system-prompt", system] }
        if let schema = request.jsonSchema { args += ["--json-schema", schema] }
        if request.noTools {
            // No tools and no MCP servers: a run that only writes text needs none of them.
            args += ["--tools", "", "--strict-mcp-config"]
        } else {
            args += ["--dangerously-skip-permissions"] + extraArguments
            if let tools = request.tools { args += ["--mcp-config", tools.claudeConfig] }
        }
        return args
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let process: DuplexProcess
            do {
                var env = SystemEnv.forChildren()
                env["MCP_TOOL_TIMEOUT"] = String(Self.toolTimeout)
                var command = (executable: binary, arguments: arguments(for: request))
                if var sandbox = request.sandbox {
                    sandbox.environment["MCP_TOOL_TIMEOUT"] = String(Self.toolTimeout)
                    command = sandbox.wrap("claude", arguments: command.arguments)
                    env = sandbox.clientEnvironment(env)
                }
                process = try DuplexProcess(executable: command.executable, arguments: command.arguments, cwd: request.cwd,
                                            environment: env)
            } catch {
                continuation.finish(throwing: error)
                return
            }
            let sandbox = request.sandbox
            request.lifetime?.attach {
                await process.exited()
                await sandbox?.remove()
            }
            let channel = ClaudeChannel(process)
            let task = Task {
                do {
                    try channel.start(guarded: request.review != nil, prompt: request.prompt)
                    request.inbox?.attach { channel.post($0) }
                    defer { request.inbox?.detach() }
                    var parser = ClaudeParser()
                    for try await line in process.lines {
                        request.lifetime?.touch()
                        guard let json = JSONValue.parse(line) else { continue }
                        switch json["type"]?.string {
                        case "control_request":
                            Task { await Self.answer(json, channel: channel, request: request) }
                        case "control_response", "control_cancel_request":
                            continue
                        default:
                            if ClaudeChannel.isEcho(json) { channel.noteEcho() }
                            for event in try parser.parse(line) { continuation.yield(event) }
                            if json["type"]?.string == "result" { channel.turnEnded() }
                        }
                    }
                    for event in try parser.finish() { continuation.yield(event) }
                    continuation.finish()
                } catch let failure as ProcessFailure {
                    continuation.finish(throwing: AgentError(message: failure.localizedDescription,
                                                             rateLimited: AgentError.looksLikeRateLimit(failure.stderr)))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                channel.stop()
            }
        }
    }

    /// Answers what Claude asks the host: the guard's verdict on a tool call, or the user's
    /// answers to AskUserQuestion. Each runs on its own, so a pending answer never blocks the stream.
    static func answer(_ message: JSONValue, channel: ClaudeChannel, request: AgentRequest) async {
        guard let id = message["request_id"]?.string, let body = message["request"] else { return }
        let response: JSONValue
        switch body["subtype"]?.string {
        case "can_use_tool":
            let tool = body["tool_name"]?.string ?? "tool"
            let input = body["input"] ?? .object([:])
            if tool == "AskUserQuestion" {
                let items = QuestionItem.parse(input)
                if let answers = await request.ask?(items) {
                    var updated = input.object ?? [:]
                    updated["answers"] = .object(answers.mapValues { .string($0) })
                    response = .object(["behavior": .string("allow"), "updatedInput": .object(updated)])
                } else {
                    response = .object(["behavior": .string("deny"), "message": .string("The user did not answer the question.")])
                }
            } else {
                let verdict = await request.review?(ToolCall(tool: tool, detail: describeRequest(input), input: input)) ?? .allowed
                response = verdict.allow
                    ? .object(["behavior": .string("allow"), "updatedInput": input])
                    : .object(["behavior": .string("deny"), "message": .string(verdict.reason ?? "The user refused this.")])
            }
        case "hook_callback":
            let input = body["input"]
            let tool = input?["tool_name"]?.string ?? "tool"
            let toolInput = input?["tool_input"] ?? .object([:])
            let verdict = await request.review?(ToolCall(tool: tool, detail: describeRequest(toolInput), input: toolInput)) ?? .allowed
            var output: [String: JSONValue] = [
                "hookEventName": .string("PreToolUse"),
                "permissionDecision": .string(verdict.allow ? "allow" : "deny"),
            ]
            if let reason = verdict.reason { output["permissionDecisionReason"] = .string(reason) }
            response = .object(["hookSpecificOutput": .object(output)])
        default:
            response = .object([:])
        }
        channel.respond(id, response)
    }
}

/// The host side of Claude Code's stdio control protocol. Claude echoes each message it takes in
/// (`--replay-user-messages`), and one sent while a turn runs joins that turn, so a single result
/// answers both. The input is closed (and the process ends) at a result once every message sent has
/// been taken in; counting results instead would wait forever for one that never comes.
final class ClaudeChannel: @unchecked Sendable {
    private let process: DuplexProcess
    private let lock = NSLock()
    private var sent = 0
    private var echoed = 0
    private var answered = 0
    private var closed = false

    /// A user message coming back from Claude, as opposed to the tool results it also sends as user messages
    /// and the summary it adds when it compacts the conversation on its own. Counting that summary would
    /// close the input before a message sent mid-turn was taken in.
    static func isEcho(_ json: JSONValue) -> Bool {
        guard json["type"]?.string == "user" else { return false }
        if let replay = json["isReplay"]?.bool { return replay }
        guard json["isSynthetic"]?.bool != true else { return false }
        let content = json["message"]?["content"]
        return !(content?.array ?? []).contains { $0["type"]?.string == "tool_result" }
    }

    func noteEcho() {
        lock.withLock { echoed += 1 }
    }

    init(_ process: DuplexProcess) {
        self.process = process
    }

    func start(guarded: Bool, prompt: String) throws {
        var initialize: [String: JSONValue] = ["subtype": .string("initialize")]
        if guarded {
            initialize["hooks"] = .object(["PreToolUse": .array([.object([
                "matcher": .string(ClaudeAgent.guardedTools),
                "hookCallbackIds": .array([.string("katus-guard")]),
                "timeout": .number(Double(ClaudeAgent.hookTimeout)),
            ])])])
        }
        try send(["type": .string("control_request"), "request_id": .string("initialize"), "request": .object(initialize)])
        try lock.withLock {
            sent += 1
            try sendUser(prompt)
        }
    }

    /// A message for the running agent. False once the run has ended.
    func post(_ text: String) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            guard (try? sendUser(text)) != nil else { return false }
            sent += 1
            return true
        }
    }

    func turnEnded() {
        let finished = lock.withLock { () -> Bool in
            answered += 1
            // A CLI that sends no echoes is taken to answer each message with a turn of its own.
            let takenIn = echoed > 0 ? echoed >= sent : answered >= sent
            guard takenIn, !closed else { return false }
            closed = true
            return true
        }
        if finished { process.shutdown() }
    }

    func respond(_ id: String, _ response: JSONValue) {
        try? send(["type": .string("control_response"), "response": .object([
            "subtype": .string("success"), "request_id": .string(id), "response": response,
        ])])
    }

    /// Interrupts a turn still running, then lets the process go.
    func stop() {
        let running = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        guard running else { return }
        try? send(["type": .string("control_request"), "request_id": .string("interrupt"),
                   "request": .object(["subtype": .string("interrupt")])])
        // A stopped run winds down fast: its slot and its folder wait for it to be gone.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in process.shutdown(grace: 2) }
    }

    private func sendUser(_ text: String) throws {
        try send(["type": .string("user"), "message": .object(["role": .string("user"), "content": .string(text)])])
    }

    private func send(_ message: [String: JSONValue]) throws {
        try process.send(JSONValue.object(message).compactText)
    }
}

public struct ClaudeParser: LineParser, Sendable {
    private var sawDelta = false
    private var assistantText = ""
    private var finished = false
    /// Claude says "compacting" when it starts folding its context, and draws a boundary once it is done.
    private var compaction = CompactionState.idle

    private enum CompactionState: Sendable {
        case idle, running, ended
    }

    public init() {}

    public mutating func parse(_ line: String) throws -> [AgentEvent] {
        guard let json = JSONValue.parse(line) else { return [] }
        switch json["type"]?.string {
        case "system":
            switch json["subtype"]?.string {
            case "init":
                if let id = json["session_id"]?.string { return [.session(id)] }
            case "status":
                if json["status"]?.string == "compacting" {
                    guard compaction != .running else { return [] }
                    compaction = .running
                    return [.tool(name: AgentEvent.compaction, detail: "")]
                }
                if compaction == .running {
                    compaction = .ended
                    return [.toolDone]
                }
            case "compact_boundary":
                defer { compaction = .idle }
                switch compaction {
                case .running: return [.toolDone]
                case .ended: return []
                case .idle: return [.tool(name: AgentEvent.compaction, detail: ""), .toolDone]
                }
            default: break
            }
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
        case "user":
            // Claude hands tool results back as user messages: the tool is done.
            let content = json["message"]?["content"]?.array ?? []
            if content.contains(where: { $0["type"]?.string == "tool_result" }) { return [.toolDone] }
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
