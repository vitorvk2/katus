import Foundation

/// Codex through its app server (`codex app-server`), the protocol its IDE extensions use:
/// streamed items, resumable threads, and permission requests the user answers in Katus.
public struct CodexAgent: Agent {
    public let destination: Destination = .codex
    let binary: String
    let settings: CodexSettings

    public init(binary: String, extraArguments: [String]) {
        self.binary = binary
        self.settings = CodexSettings(extraArguments)
    }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let arguments = ["app-server"] + settings.overrides + (request.tools.map(Self.overrides) ?? [])
            let client: CodexClient
            do {
                client = CodexClient(try DuplexProcess(executable: binary, arguments: arguments, cwd: request.cwd,
                                                       environment: SystemEnv.forChildren()))
            } catch {
                continuation.finish(throwing: error)
                return
            }
            let settings = settings
            let task = Task {
                do {
                    try await Self.drive(client, request: request, settings: settings) { continuation.yield($0) }
                    continuation.finish()
                } catch let failure as ProcessFailure {
                    continuation.finish(throwing: AgentError(message: failure.localizedDescription,
                                                             rateLimited: AgentError.looksLikeRateLimit(failure.stderr)))
                } catch {
                    continuation.finish(throwing: error)
                }
                client.shutdown(interrupting: false)
            }
            continuation.onTermination = { _ in
                task.cancel()
                client.shutdown(interrupting: true)
            }
        }
    }

    /// One turn: handshake, start or resume the thread, send the prompt, then translate
    /// notifications and answer permission requests until the turn completes.
    static func drive(_ client: CodexClient, request: AgentRequest, settings: CodexSettings,
                      emit: (AgentEvent) -> Void) async throws {
        _ = try await client.request("initialize", .object([
            "clientInfo": .object(["name": .string("katus"), "title": .string("Katus"), "version": .string(Engine.version)]),
        ]))
        try client.notify("initialized")

        // Sandbox, policy and folder go again on every resume; otherwise a thread comes back read-only.
        var thread: [String: JSONValue] = [
            "cwd": .string(request.cwd.path),
            "sandbox": .string(settings.sandbox),
            "approvalPolicy": .string(settings.approvalPolicy),
        ]
        if let model = request.model { thread["model"] = .string(model) }
        let threadID: String
        if let session = request.session {
            thread["threadId"] = .string(session)
            thread["excludeTurns"] = .bool(true)
            _ = try await client.request("thread/resume", .object(thread))
            threadID = session
        } else {
            // Kept in the thread's history, so a resumed thread already has it.
            if let system = request.system, !system.isEmpty { thread["developerInstructions"] = .string(system) }
            let started = try await client.request("thread/start", .object(thread))
            guard let id = started["thread"]?["id"]?.string else { throw AgentError(message: "codex started no thread") }
            threadID = id
        }
        emit(.session(threadID))

        let turn = try await client.request("turn/start", .object([
            "threadId": .string(threadID),
            "input": .array([.object(["type": .string("text"), "text": .string(request.prompt)])]),
        ]))
        let turnID = turn["turn"]?["id"]?.string
        client.activeTurn = turnID.map { (threadID, $0) }

        var translator = CodexTranslator(turnID: turnID, cwd: request.cwd.path)
        for try await message in client.incoming {
            if let id = message["id"], let method = message["method"]?.string {
                let params = message["params"] ?? .object([:])
                guard let ask = translator.approvalRequest(method, params) else {
                    try client.respond(id, error: "unsupported request: \(method)")
                    continue
                }
                let answer = await request.approve?(ask.tool, ask.detail, ask.reason) ?? .deny
                try client.respond(id, result: CodexTranslator.reply(to: method, params: params, answer: answer))
                continue
            }
            for event in try translator.translate(message) { emit(event) }
            if translator.finished {
                client.activeTurn = nil
                return
            }
        }
        try Task.checkCancellation()
        throw AgentError(message: "codex closed before the turn ended")
    }

    /// The katus MCP server as `-c` overrides. Its tools only reach the memory, so they are
    /// pre-approved (`approve`) instead of interrupting every lookup.
    static func overrides(_ tools: KatusTools) -> [String] {
        let env = tools.environment.sorted { $0.key < $1.key }.map { "\($0.key) = \"\($0.value)\"" }.joined(separator: ", ")
        return ["-c", "mcp_servers.katus.command=\"\(tools.binary)\"",
                "-c", "mcp_servers.katus.args=[\"mcp\"]",
                "-c", "mcp_servers.katus.env={ \(env) }",
                "-c", "mcp_servers.katus.default_tools_approval_mode=\"approve\""]
    }
}

/// What `codex.arguments` in config.json asks for, in the app server's terms.
/// The flags keep their `codex exec` spelling so older configs still apply.
struct CodexSettings: Sendable, Equatable {
    var sandbox = "workspace-write"
    /// `on-request`: Codex works inside the sandbox and asks before going beyond it (network, other folders).
    var approvalPolicy = "on-request"
    /// `-c`, `--enable` and `--disable` pairs, passed to the app server as they are.
    var overrides: [String] = []

    init(_ arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            let value = index + 1 < arguments.count ? arguments[index + 1] : nil
            switch flag {
            case "--sandbox", "-s":
                if let value { sandbox = value }
                index += 2
            case "--ask-for-approval", "-a":
                if let value { approvalPolicy = value }
                index += 2
            case "-c", "--config", "--enable", "--disable":
                if let value { overrides += [flag, value] }
                index += 2
            default:
                index += 1
            }
        }
    }
}

/// JSON-RPC over the app server's stdio. The server numbers its own requests from 0 too,
/// so messages are told apart by shape, never by id alone.
final class CodexClient: @unchecked Sendable {
    /// Notifications and server requests, in arrival order.
    let incoming: AsyncThrowingStream<JSONValue, Error>

    private let process: DuplexProcess
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var turn: (thread: String, turn: String)?
    private var reader: Task<Void, Never>?

    init(_ process: DuplexProcess) {
        self.process = process
        let (incoming, sink) = AsyncThrowingStream<JSONValue, Error>.makeStream()
        self.incoming = incoming
        reader = Task { [weak self] in
            do {
                for try await line in process.lines {
                    guard let message = JSONValue.parse(line) else { continue }
                    if message["method"] != nil {
                        sink.yield(message)
                    } else if let id = message["id"]?.int {
                        self?.resolve(id, message)
                    }
                }
                sink.finish()
                self?.failPending(KatusError("codex exited"))
            } catch {
                sink.finish(throwing: error)
                self?.failPending(error)
            }
        }
    }

    /// The running turn, interrupted when the job stops.
    var activeTurn: (thread: String, turn: String)? {
        get { lock.withLock { turn } }
        set { lock.withLock { turn = newValue } }
    }

    func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let id = takeID()
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pending[id] = continuation }
            do {
                try send(["id": .number(Double(id)), "method": .string(method), "params": params])
            } catch {
                if let waiting = lock.withLock({ pending.removeValue(forKey: id) }) { waiting.resume(throwing: error) }
            }
        }
    }

    func notify(_ method: String) throws {
        try send(["method": .string(method)])
    }

    func respond(_ id: JSONValue, result: JSONValue) throws {
        try send(["id": id, "result": result])
    }

    func respond(_ id: JSONValue, error message: String) throws {
        try send(["id": id, "error": .object(["code": .number(-32601), "message": .string(message)])])
    }

    /// Ends the session. A turn still running is interrupted first, so Codex stops its commands
    /// and saves the thread before the process goes away.
    func shutdown(interrupting: Bool) {
        guard interrupting, let (thread, turn) = activeTurn else {
            process.shutdown()
            return
        }
        activeTurn = nil
        try? send(["id": .number(Double(takeID())), "method": .string("turn/interrupt"),
                   "params": .object(["threadId": .string(thread), "turnId": .string(turn)])])
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in process.shutdown() }
    }

    private func send(_ message: [String: JSONValue]) throws {
        try process.send(JSONValue.object(message).compactText)
    }

    private func takeID() -> Int {
        lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
    }

    private func resolve(_ id: Int, _ message: JSONValue) {
        guard let continuation = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
        if let error = message["error"] {
            continuation.resume(throwing: AgentError(message: "codex: \(error["message"]?.string ?? error.compactText)"))
        } else {
            continuation.resume(returning: message["result"] ?? .null)
        }
    }

    private func failPending(_ error: Error) {
        let waiting = lock.withLock { () -> [CheckedContinuation<JSONValue, Error>] in
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        for continuation in waiting { continuation.resume(throwing: error) }
    }
}

/// Turns app server notifications into agent events, and its permission requests into
/// questions for the user. Pure, so it is tested on recorded messages.
struct CodexTranslator {
    let turnID: String?
    let cwd: String
    private(set) var finished = false
    private var messages: [(text: String, phase: String?)] = []
    private var streamed: Set<String> = []
    private var wroteText = false
    private var separatorPending = false
    /// File change approvals carry no paths; they come from the item that precedes them.
    private var fileChanges: [String: [String]] = [:]
    private var baseline: JSONValue?
    private var latest: JSONValue?
    private var failure: JSONValue?

    init(turnID: String?, cwd: String) {
        self.turnID = turnID
        self.cwd = cwd
    }

    mutating func translate(_ message: JSONValue) throws -> [AgentEvent] {
        let params = message["params"]
        let item = params?["item"]
        switch message["method"]?.string {
        case "item/started":
            switch item?["type"]?.string {
            case "commandExecution":
                return [.tool(name: "shell", detail: String(Self.command(item?["command"]?.string ?? "").prefix(160)))]
            case "mcpToolCall":
                let name = [item?["server"]?.string, item?["tool"]?.string].compactMap { $0 }.joined(separator: ".")
                return [.tool(name: name.isEmpty ? "mcp" : name, detail: summarize(item?["arguments"]))]
            case "webSearch":
                return [.tool(name: "web", detail: item?["query"]?.string ?? "")]
            case "fileChange":
                if let id = item?["id"]?.string { fileChanges[id] = paths(item) }
            case "agentMessage":
                if wroteText { separatorPending = true }
            default: break
            }

        case "item/agentMessage/delta":
            guard let delta = params?["delta"]?.string, !delta.isEmpty else { return [] }
            if let id = params?["itemId"]?.string { streamed.insert(id) }
            return [.text(take(delta))]

        case "item/completed":
            switch item?["type"]?.string {
            case "agentMessage":
                let text = item?["text"]?.string ?? ""
                messages.append((text, item?["phase"]?.string))
                // Text that was not streamed (no deltas) is shown when the message completes.
                if let id = item?["id"]?.string, !streamed.contains(id), !text.isEmpty { return [.text(take(text))] }
            case "fileChange":
                guard item?["status"]?.string == "completed" else { return [] }
                return [.tool(name: "edit", detail: paths(item).joined(separator: ", "))]
            default: break
            }

        case "thread/tokenUsage/updated":
            // `total` covers the whole thread; the turn's share is the growth since it started.
            let total = params?["tokenUsage"]?["total"]
            if let turnID, params?["turnId"]?.string == turnID {
                latest = total
            } else if latest == nil {
                baseline = total
            }

        case "error":
            let error = params?["error"]
            if params?["willRetry"]?.bool == true { return [.warning(Self.message(error))] }
            failure = error

        case "warning":
            if let text = params?["message"]?.string { return [.warning(text)] }

        case "turn/completed":
            let turn = params?["turn"]
            guard turnID == nil || turn?["id"]?.string == turnID else { return [] }
            finished = true
            switch turn?["status"]?.string {
            case "completed":
                return [usage(), .done(reply: reply, structured: nil)]
            case "interrupted":
                throw CancellationError()
            default:
                let error = turn?["error"] ?? failure
                throw AgentError(message: Self.message(error), rateLimited: Self.isRateLimit(error))
            }

        default: break
        }
        return []
    }

    /// The final answer; Codex may send commentary messages before it.
    var reply: String {
        messages.last { $0.phase == "final_answer" }?.text ?? messages.last?.text ?? ""
    }

    private mutating func take(_ text: String) -> String {
        defer {
            wroteText = true
            separatorPending = false
        }
        return separatorPending ? "\n\n" + text : text
    }

    private func usage() -> AgentEvent {
        func count(_ usage: JSONValue?, _ key: String) -> Int { usage?[key]?.int ?? 0 }
        return .usage(input: max(0, count(latest, "inputTokens") - count(baseline, "inputTokens")),
                      output: max(0, count(latest, "outputTokens") - count(baseline, "outputTokens")),
                      costUSD: nil)
    }

    private func paths(_ item: JSONValue?) -> [String] {
        let prefix = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return (item?["changes"]?.array ?? []).compactMap { $0["path"]?.string }.map {
            $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0
        }
    }

    // MARK: Permission requests

    struct Ask: Equatable {
        var tool: String
        var detail: String
        var reason: String?
    }

    /// The question to put to the user, or nil for requests Katus does not handle.
    func approvalRequest(_ method: String, _ params: JSONValue) -> Ask? {
        let reason = params["reason"]?.string
        switch method {
        case "item/commandExecution/requestApproval":
            if let command = params["command"]?.string {
                return Ask(tool: "shell", detail: Self.command(command), reason: reason)
            }
            let host = params["networkApprovalContext"]?["host"]?.string ?? "the network"
            return Ask(tool: "network", detail: host, reason: reason)
        case "item/fileChange/requestApproval":
            let files = params["itemId"]?.string.flatMap { fileChanges[$0] } ?? []
            let detail = files.isEmpty ? (params["grantRoot"]?.string ?? "files") : files.joined(separator: ", ")
            return Ask(tool: "edit", detail: detail, reason: reason)
        case "item/permissions/requestApproval":
            return Ask(tool: "permissions", detail: reason ?? params["permissions"]?.compactText ?? "", reason: nil)
        case "mcpServer/elicitation/request":
            return Ask(tool: params["serverName"]?.string ?? "mcp", detail: params["message"]?.string ?? "", reason: nil)
        default:
            return nil
        }
    }

    static func reply(to method: String, params: JSONValue, answer: ApprovalAnswer) -> JSONValue {
        switch method {
        case "item/permissions/requestApproval":
            return .object(["permissions": answer.allows ? (params["permissions"] ?? .object([:])) : .object([:]),
                            "scope": .string("turn")])
        case "mcpServer/elicitation/request":
            return answer.allows ? .object(["action": .string("accept"), "content": .object([:])])
                : .object(["action": .string("decline")])
        default:
            let decision = switch answer {
            case .allow: "accept"
            case .allowJob: "acceptForSession"
            case .deny, .expired: "decline"
            }
            return .object(["decision": .string(decision)])
        }
    }

    // MARK: Helpers

    /// `/bin/zsh -lc "printf 'hi' > a.txt"` → `printf 'hi' > a.txt`.
    static func command(_ wrapped: String) -> String {
        for shell in ["/bin/zsh -lc ", "/bin/bash -lc ", "/bin/sh -c ", "bash -lc ", "zsh -lc "] where wrapped.hasPrefix(shell) {
            var inner = String(wrapped.dropFirst(shell.count))
            if inner.count >= 2, inner.hasPrefix("\""), inner.hasSuffix("\"") {
                inner = unescapeDoubleQuoted(String(inner.dropFirst().dropLast()))
            } else if inner.count >= 2, inner.hasPrefix("'"), inner.hasSuffix("'") {
                inner = String(inner.dropFirst().dropLast())
            }
            return inner
        }
        return wrapped
    }

    /// Inside double quotes the shell only treats `\` before `$`, a backtick, `"` and `\` as an escape.
    static func unescapeDoubleQuoted(_ text: String) -> String {
        var result = ""
        var escaping = false
        for character in text {
            if escaping {
                if !"$`\"\\".contains(character) { result.append("\\") }
                result.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    /// Backend errors often arrive as raw JSON; the human message is inside.
    static func message(_ error: JSONValue?) -> String {
        guard let text = error?["message"]?.string else { return "codex turn failed" }
        if let json = JSONValue.parse(text), let inner = json["error"]?["message"]?.string ?? json["message"]?.string {
            return inner
        }
        return text
    }

    static func isRateLimit(_ error: JSONValue?) -> Bool {
        let info = error?["codexErrorInfo"]
        if let kind = info?.string, ["usageLimitExceeded", "rateLimitExceeded"].contains(kind) { return true }
        if info?["responseTooManyFailedAttempts"] != nil { return true }
        return AgentError.looksLikeRateLimit(message(error))
    }
}
