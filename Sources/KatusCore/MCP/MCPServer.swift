import Foundation

/// `katus mcp`: a stdio MCP server that gives CLI agents the long-term memory.
/// Every tool call is forwarded to the running engine, which owns the vaults.
public final class MCPServer: @unchecked Sendable {
    /// Set by the engine when it launches an agent, so tools know which job they serve.
    private let jobID: String?
    /// The run these tools serve; delegations hang from it.
    private let runID: String?
    /// Set for the conductor, which also gets the tools to delegate and open terminals.
    private let orchestrates: Bool
    /// False for an agent the user's personal notes must not reach (OpenRouter's free models): its
    /// searches cover what agents learned and earlier jobs, and the vault's notes stay closed to it.
    private let personal: Bool
    private let output = FileHandle.standardOutput
    private let writeLock = NSLock()

    /// `katus mcp`: the job and run come from the environment the engine started it with.
    public init() {
        let environment = ProcessInfo.processInfo.environment
        jobID = environment["KATUS_JOB_ID"].flatMap { $0.isEmpty ? nil : $0 }
        runID = environment["KATUS_RUN_ID"].flatMap { $0.isEmpty ? nil : $0 }
        orchestrates = environment["KATUS_ORCHESTRATOR"] == "1"
        personal = true
    }

    /// The same tools inside the engine, for the agents that call functions themselves.
    public init(jobID: String, runID: String?, personal: Bool) {
        self.jobID = jobID
        self.runID = runID
        orchestrates = false
        self.personal = personal
    }

    /// One tool call: the text it answers with, and whether it failed.
    public func callTool(_ name: String, arguments: JSONValue) async -> (text: String, failed: Bool) {
        do {
            return (try await call(name, arguments), false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    public func run() async {
        let input = DescriptorLines(fd: STDIN_FILENO)
        do {
            for try await line in input.stream {
                guard let message = JSONValue.parse(line) else { continue }
                // Some calls wait on other agents; the rest must not queue behind them.
                Task { if let response = await self.handle(message) { self.send(response) } }
            }
        } catch {
            Log.error("mcp input closed: \(error.localizedDescription)")
        }
    }

    private func send(_ message: JSONValue) {
        writeLock.withLock { output.write(Data((message.compactText + "\n").utf8)) }
    }

    /// Handles one JSON-RPC message; notifications get no response.
    func handle(_ message: JSONValue) async -> JSONValue? {
        guard let method = message["method"]?.string else { return nil }
        let id = message["id"]
        func reply(_ result: JSONValue) -> JSONValue? {
            guard let id else { return nil }
            return .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
        }
        switch method {
        case "initialize":
            let version = message["params"]?["protocolVersion"]?.string ?? "2025-06-18"
            return reply(.object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("katus"), "version": .string(Engine.version)]),
                "instructions": .string("Long-term memory: the user's notes, what agents learned, earlier jobs. Search before assuming; save what should last."),
            ]))
        case "ping":
            return reply(.object([:]))
        case "tools/list":
            return reply(.object(["tools": .array(Self.tools(for: jobID) + (orchestrates ? Self.orchestratorTools : []))]))
        case "tools/call":
            let name = message["params"]?["name"]?.string ?? ""
            let arguments = message["params"]?["arguments"] ?? .object([:])
            do {
                let text = try await call(name, arguments)
                return reply(.object(["content": .array([.object(["type": .string("text"), "text": .string(text)])])]))
            } catch {
                return reply(.object([
                    "content": .array([.object(["type": .string("text"), "text": .string(error.localizedDescription)])]),
                    "isError": .bool(true),
                ]))
            }
        default:
            guard let id else { return nil }
            return .object(["jsonrpc": .string("2.0"), "id": id,
                            "error": .object(["code": .number(-32601), "message": .string("method not found: \(method)")])])
        }
    }

    // MARK: Tools

    /// The export location is in the tool itself too, including for sessions resumed after an update.
    static func tools(for jobID: String?) -> [JSONValue] {
        tools.map { tool in
            guard let jobID, tool["name"]?.string == "telegram_send_file", var definition = tool.object else { return tool }
            definition["description"] = .string((tool["description"]?.string ?? "")
                + " This job's exports directory: " + TelegramFiles.exports(jobID: jobID).path)
            return .object(definition)
        }
    }

    static func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map { .string($0) })])
    }

    static let tools: [JSONValue] = [
        .object([
            "name": .string("telegram_send_file"),
            "description": .string("Send an exported photo, video, audio or document to the owner of the current Telegram conversation. Only its active main agent can use this. Save the file in the Telegram exports folder provided in your instructions first. Maximum 50 MB. The engine chooses the media type and retries delivery."),
            "inputSchema": schema([
                "path": .object(["type": .string("string"), "description": .string("Absolute path to the file inside this conversation's Telegram exports folder.")]),
                "caption": .object(["type": .string("string"), "description": .string("Optional Markdown caption, at most 1024 UTF-16 units after formatting.")]),
            ], required: ["path"]),
        ]),
        .object([
            "name": .string("memory_search"),
            "description": .string("Search the user's notes (their Obsidian vault), what agents learned before, and summaries of earlier jobs. Returns matching sections with a reference to open."),
            "inputSchema": schema([
                "query": .object(["type": .string("string"), "description": .string("What to look for, in any language.")]),
                "scope": .object(["type": .string("string"), "enum": .array(["all", "personal", "agent"].map { .string($0) }),
                                  "description": .string("personal = only the user's vault; agent = only agent knowledge and earlier jobs. Default all.")]),
                "limit": .object(["type": .string("integer"), "description": .string("Default 8.")]),
            ], required: ["query"]),
        ]),
        .object([
            "name": .string("memory_read"),
            "description": .string("Read a whole result, using its reference from memory_search exactly as given: a vault note (<vault>/memoria/Perfil.md), knowledge (knowledge/12) or a job (job/abc12345)."),
            "inputSchema": schema(["reference": .object(["type": .string("string")])], required: ["reference"]),
        ]),
        .object([
            "name": .string("memory_write"),
            "description": .string("Save something that should last beyond this job. Facts about the user go to their vault (about_user true); knowledge about tools, projects and procedures is kept by Katus (about_user false). Writing to an existing title appends to it."),
            "inputSchema": schema([
                "title": .object(["type": .string("string"), "description": .string("Short note title in Portuguese.")]),
                "content": .object(["type": .string("string"), "description": .string("Markdown, in Portuguese, with no dashes as punctuation.")]),
                "about_user": .object(["type": .string("boolean")]),
            ], required: ["title", "content", "about_user"]),
        ]),
        .object([
            "name": .string("job_context"),
            "description": .string("This job's capsule (a living summary) and its recent turns."),
            "inputSchema": schema([:], required: []),
        ]),
        .object([
            "name": .string("recent_jobs"),
            "description": .string("Earlier jobs with their ids, titles and status, newest first."),
            "inputSchema": schema([
                "query": .object(["type": .string("string"), "description": .string("Optional words to filter titles.")]),
            ], required: []),
        ]),
        .object([
            "name": .string("schedule_create"),
            "description": .string("Set up a request Katus sends on its own at set times, such as a morning digest or a monitor every few hours. Give either times (with optional weekdays) or every_minutes. Each run starts a new job named after the schedule, unless continue is true."),
            "inputSchema": schema([
                "name": .object(["type": .string("string"), "description": .string("Short name in the user's language; it names the jobs it runs.")]),
                "request": .object(["type": .string("string"), "description": .string("What to send each time. The agent that runs it does not see this conversation: make it complete and self-contained.")]),
                "times": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                  "description": .string("Times of day, 24-hour HH:MM, in the Mac's time zone.")]),
                "weekdays": .object(["type": .string("array"),
                                     "items": .object(["type": .string("string"), "enum": .array(ScheduleRule.weekdayNames.map { .string($0.lowercased()) })]),
                                     "description": .string("Days it runs; leave out for every day.")]),
                "every_minutes": .object(["type": .string("integer"), "description": .string("Minutes between runs, instead of times.")]),
                "agent": .object(["type": .string("string"), "enum": agentNames, "description": .string("Leave out to let Katus pick.")]),
                "effort": .object(["type": .string("string"), "enum": .array(ReasoningEffort.allCases.map { .string($0.rawValue) }),
                                   "description": .string("How hard the agent thinks, for claude, codex and agy. Leave out for its own.")]),
                "folder": .object(["type": .string("string"), "description": .string("Folder the runs work in, if any.")]),
                "continue": .object(["type": .string("boolean"), "description": .string("Each run continues the job of the run before, so it remembers what it found then.")]),
            ], required: ["name", "request"]),
        ]),
        .object([
            "name": .string("schedule_list"),
            "description": .string("The schedules Katus runs on its own, with their ids, times and next run."),
            "inputSchema": schema([:], required: []),
        ]),
        .object([
            "name": .string("schedule_delete"),
            "description": .string("Delete a schedule by its id. The jobs it ran stay."),
            "inputSchema": schema(["id": .object(["type": .string("string")])], required: ["id"]),
        ]),
    ]

    static let agentNames: JSONValue = .array(["codex", "claude", "agy", "local", "heavy", "openrouter"].map { .string($0) })

    static let orchestratorTools: [JSONValue] = [
        .object([
            "name": .string("delegate"),
            "description": .string("Start a subtask on another agent and return at once with its id. Leave agent out to let Katus pick the best one. The agent does not see this conversation: the task must be complete and self-contained. Code agents get their own copy of the repository on a new branch."),
            "inputSchema": schema([
                "task": .object(["type": .string("string"), "description": .string("Complete instructions for the agent.")]),
                "agent": .object(["type": .string("string"), "enum": agentNames]),
                "effort": .object(["type": .string("string"), "enum": .array(["low", "medium", "high"].map { .string($0) }),
                                   "description": .string("Picks the model: low for simple work, high for hard problems.")]),
                "title": .object(["type": .string("string"), "description": .string("A few words naming the subtask.")]),
                "wait": .object(["type": .string("boolean"), "description": .string("Wait for the result before returning.")]),
            ], required: ["task"]),
        ]),
        .object([
            "name": .string("wait_for"),
            "description": .string("Wait until delegated agents finish and get their replies, branches and changes. Without ids, waits for every agent of this job."),
            "inputSchema": schema([
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "timeout_seconds": .object(["type": .string("integer"), "description": .string("Default 600.")]),
            ], required: []),
        ]),
        .object([
            "name": .string("list_agents"),
            "description": .string("The agents this job delegated to, with their state, and its terminals."),
            "inputSchema": schema([:], required: []),
        ]),
        .object([
            "name": .string("message_agent"),
            "description": .string("Send a message to a delegated agent: a correction while it works, or a follow-up once it finished (it continues in the same session)."),
            "inputSchema": schema(["id": .object(["type": .string("string")]), "text": .object(["type": .string("string")])],
                                  required: ["id", "text"]),
        ]),
        .object([
            "name": .string("stop_agent"),
            "description": .string("Stop a delegated agent."),
            "inputSchema": schema(["id": .object(["type": .string("string")])], required: ["id"]),
        ]),
        .object([
            "name": .string("open_terminal"),
            "description": .string("Run a long-lived command (dev server, watcher, tail) in a terminal the user can see. Returns its id."),
            "inputSchema": schema(["command": .object(["type": .string("string")]), "title": .object(["type": .string("string")])],
                                  required: ["command"]),
        ]),
        .object([
            "name": .string("read_terminal"),
            "description": .string("The last lines a terminal shows, and whether its command is still running."),
            "inputSchema": schema(["id": .object(["type": .string("string")]),
                                   "lines": .object(["type": .string("integer"), "description": .string("Default 60.")])],
                                  required: ["id"]),
        ]),
        .object([
            "name": .string("write_terminal"),
            "description": .string("Type into a terminal; a newline is added unless enter is false."),
            "inputSchema": schema(["id": .object(["type": .string("string")]), "text": .object(["type": .string("string")]),
                                   "enter": .object(["type": .string("boolean")])],
                                  required: ["id", "text"]),
        ]),
        .object([
            "name": .string("stop_terminal"),
            "description": .string("Stop a terminal's command."),
            "inputSchema": schema(["id": .object(["type": .string("string")])], required: ["id"]),
        ]),
    ]

    private func call(_ name: String, _ arguments: JSONValue) async throws -> String {
        if orchestrates, let text = try await orchestrate(name, arguments) { return text }
        switch name {
        case "memory_search":
            guard let query = arguments["query"]?.string, !query.isEmpty else { throw KatusError("query is required") }
            var request = Request(op: .memorySearch)
            request.query = query
            request.scope = personal ? arguments["scope"]?.string.flatMap(MemoryScope.init(rawValue:)) : .agent
            request.limit = arguments["limit"]?.int
            request.jobID = jobID
            let hits = try await engine(request).hits ?? []
            guard !hits.isEmpty else { return "Nothing found for \"\(query)\"." }
            return hits.map { hit in
                let section = hit.heading.isEmpty ? "" : " > \(hit.heading)"
                return "\(hit.reference)\(section)\n\(hit.snippet)"
            }.joined(separator: "\n\n---\n\n")

        case "memory_read":
            guard let reference = arguments["reference"]?.string else { throw KatusError("reference is required") }
            if !personal, !reference.hasPrefix("knowledge/"), !reference.hasPrefix("job/") {
                throw KatusError("The user's personal notes are not open to this agent.")
            }
            var request = Request(op: .memoryRead)
            request.path = reference
            request.jobID = jobID
            return try await engine(request).text ?? ""

        case "telegram_send_file":
            guard let jobID, let runID, let path = arguments["path"]?.string else {
                throw KatusError("A current Telegram job, main run and file path are required.")
            }
            var request = Request(op: .sendTelegramFile)
            request.jobID = jobID
            request.runID = runID
            request.path = path
            request.text = arguments["caption"]?.string
            return try await engine(request).text ?? "File queued."

        case "memory_write":
            guard let title = arguments["title"]?.string, let content = arguments["content"]?.string else {
                throw KatusError("title and content are required")
            }
            var request = Request(op: .memoryWrite)
            request.title = title
            request.content = content
            request.aboutUser = arguments["about_user"]?.bool ?? false
            request.jobID = jobID
            let reference = try await engine(request).text ?? title
            return "Saved to \(reference)."

        case "job_context":
            guard let jobID else { return "This agent is not running inside a Katus job." }
            var request = Request(op: .job)
            request.jobID = jobID
            let response = try await engine(request)
            guard let job = response.job else { return "Job \(jobID) not found." }
            var text = "Job \(job.id): \(job.title)\n\nCapsule:\n\(job.capsule ?? "(none yet)")"
            let turns = Self.turns(response.events ?? []).suffix(3)
            if !turns.isEmpty {
                text += "\n\nRecent turns:"
                for turn in turns { text += "\n\nRequest: \(turn.input.prefix(600))\nReply: \(turn.reply.prefix(1200))" }
            }
            return text

        case "recent_jobs":
            var request = Request(op: .jobs)
            request.limit = 40
            request.jobID = jobID
            var jobs = try await engine(request).jobs ?? []
            if let query = arguments["query"]?.string, !query.isEmpty {
                jobs = jobs.filter { $0.title.localizedStandardContains(query) }
            }
            guard !jobs.isEmpty else { return "No jobs found." }
            return jobs.prefix(15).map { job in
                "\(job.id) \(job.title) (\(job.status.rawValue), \(job.lastDestination?.rawValue ?? "-"), \(job.updatedAt.formatted(date: .abbreviated, time: .shortened)))"
            }.joined(separator: "\n")

        case "schedule_create":
            guard let name = arguments["name"]?.string, let prompt = arguments["request"]?.string else {
                throw KatusError("name and request are required")
            }
            let times = try (arguments["times"]?.array ?? []).map { try ScheduleRule.minutes(of: $0.string ?? "") }
            let weekdays = (arguments["weekdays"]?.array ?? []).compactMap { value in
                value.string.flatMap { day in ScheduleRule.weekdayNames.firstIndex { $0.lowercased() == day.lowercased() } }.map { $0 + 1 }
            }
            let rule = arguments["every_minutes"]?.int.map(ScheduleRule.every(minutes:)) ?? .daily(at: times, on: weekdays)
            // A schedule set up in a private job keeps its runs on this Mac too.
            var isPrivate = false
            if let jobID {
                var lookup = Request(op: .job)
                lookup.jobID = jobID
                isPrivate = (try? await engine(lookup).job?.isPrivate) ?? false
            }
            var schedule = Schedule(name: name, prompt: prompt, rule: rule,
                                    destination: arguments["agent"]?.string.flatMap(Destination.init(alias:)),
                                    cwd: arguments["folder"]?.string, isPrivate: isPrivate,
                                    continues: arguments["continue"]?.bool ?? false)
            schedule.effort = arguments["effort"]?.string.flatMap(ReasoningEffort.init(rawValue:))
            var request = Request(op: .saveSchedule)
            request.schedule = schedule
            guard let saved = try await engine(request).schedule else { throw KatusError("the engine did not save it") }
            let next = saved.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "none"
            return "Scheduled \"\(saved.name)\" (\(saved.id)): \(saved.rule.summary). Next run: \(next)."

        case "schedule_list":
            let schedules = try await engine(Request(op: .schedules)).schedules ?? []
            guard !schedules.isEmpty else { return "No schedules." }
            return schedules.map { schedule in
                let next = schedule.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "none"
                return "\(schedule.id) \(schedule.name): \(schedule.rule.summary)\(schedule.enabled ? "" : " (paused)"), next \(next). Sends: \(schedule.prompt.prefix(200))"
            }.joined(separator: "\n")

        case "schedule_delete":
            guard let id = arguments["id"]?.string else { throw KatusError("id is required") }
            var request = Request(op: .deleteSchedule)
            request.scheduleID = id
            _ = try await engine(request)
            return "Deleted schedule \(id)."

        default:
            throw KatusError("unknown tool \(name)")
        }
    }

    /// The conductor's tools; nil for any other name.
    private func orchestrate(_ name: String, _ arguments: JSONValue) async throws -> String? {
        guard let jobID else { throw KatusError("This agent is not running inside a Katus job.") }
        switch name {
        case "delegate":
            guard let task = arguments["task"]?.string, !task.isEmpty else { throw KatusError("task is required") }
            var request = Request(op: .delegate)
            request.jobID = jobID
            request.runID = runID
            request.text = task
            request.title = arguments["title"]?.string
            request.destination = arguments["agent"]?.string.flatMap(Destination.init(alias:))
            request.effort = arguments["effort"]?.string.flatMap(Effort.init(rawValue:))
            guard let delegation = try await engine(request).delegation else { throw KatusError("the delegation did not start") }
            guard arguments["wait"]?.bool == true else {
                return "Started \(delegation.id) on \(delegation.destination.rawValue)" + (delegation.branch.map { ", branch \($0)" } ?? "")
                    + ". Use wait_for to get its result."
            }
            return try await waitFor(jobID, ids: [delegation.id], timeout: 1800)

        case "wait_for":
            let ids = arguments["ids"]?.array?.compactMap(\.string) ?? []
            return try await waitFor(jobID, ids: ids, timeout: arguments["timeout_seconds"]?.int ?? 600)

        case "list_agents":
            var request = Request(op: .delegations)
            request.jobID = jobID
            let delegations = try await engine(request).delegations ?? []
            var terminals = Request(op: .terminals)
            terminals.jobID = jobID
            let open = try await engine(terminals).terminals ?? []
            var lines = delegations.map { "\($0.id) · \($0.destination.rawValue) · \($0.state.rawValue) · \($0.title)" }
            lines += open.map { "terminal \($0.id) · \($0.running ? "running" : "exited \($0.exitCode ?? 0)") · \($0.command)" }
            return lines.isEmpty ? "No agents or terminals yet." : lines.joined(separator: "\n")

        case "message_agent":
            guard let id = arguments["id"]?.string, let text = arguments["text"]?.string else { throw KatusError("id and text are required") }
            var request = Request(op: .messageDelegation)
            request.runID = id
            request.text = text
            _ = try await engine(request)
            return "Sent to \(id)."

        case "stop_agent":
            guard let id = arguments["id"]?.string else { throw KatusError("id is required") }
            var request = Request(op: .stopDelegation)
            request.runID = id
            _ = try await engine(request)
            return "Stopping \(id)."

        case "open_terminal":
            guard let command = arguments["command"]?.string, !command.isEmpty else { throw KatusError("command is required") }
            var request = Request(op: .openTerminal)
            request.jobID = jobID
            request.runID = runID
            request.text = command
            request.title = arguments["title"]?.string
            guard let terminal = try await engine(request).terminal else { throw KatusError("the terminal did not open") }
            return "Opened terminal \(terminal.id) in \(terminal.cwd)."

        case "read_terminal":
            guard let id = arguments["id"]?.string else { throw KatusError("id is required") }
            var request = Request(op: .terminalText)
            request.terminalID = id
            request.limit = arguments["lines"]?.int ?? 60
            let response = try await engine(request)
            let state = response.terminal.map { $0.running ? "running" : "exited with \($0.exitCode ?? 0)" } ?? "unknown"
            return "Terminal \(id) is \(state).\n\n" + (response.text ?? "")

        case "write_terminal":
            guard let id = arguments["id"]?.string, let text = arguments["text"]?.string else { throw KatusError("id and text are required") }
            var request = Request(op: .terminalInput)
            request.terminalID = id
            request.bytes = Data((text + (arguments["enter"]?.bool == false ? "" : "\r")).utf8).base64EncodedString()
            _ = try await engine(request)
            return "Typed into \(id)."

        case "stop_terminal":
            guard let id = arguments["id"]?.string else { throw KatusError("id is required") }
            var request = Request(op: .closeTerminal)
            request.terminalID = id
            _ = try await engine(request)
            return "Stopping terminal \(id)."

        default:
            return nil
        }
    }

    private func waitFor(_ jobID: String, ids: [String], timeout: Int) async throws -> String {
        var request = Request(op: .waitDelegations)
        request.jobID = jobID
        request.runIDs = ids
        request.timeout = timeout
        let delegations = try await engine(request).delegations ?? []
        guard !delegations.isEmpty else { return "No delegated agents." }
        let running = delegations.filter { $0.state == .running }.count
        let summary = running > 0 ? "\(running) still running after \(timeout) s.\n\n" : ""
        return summary + delegations.map(\.report).joined(separator: "\n\n---\n\n")
    }

    private func engine(_ request: Request) async throws -> Response {
        let client = try EngineClient()
        defer { client.close() }
        return try await client.call(request)
    }

    static func turns(_ events: [Event]) -> [Turn] {
        var turns: [Turn] = []
        var pending: String?
        for event in events {
            if event.kind == .input { pending = event.text }
            if event.kind == .reply, event.data?["delegated"]?.bool != true, let input = pending {
                turns.append(Turn(input: input, reply: event.text ?? "", destination: event.destination))
                pending = nil
            }
        }
        return turns
    }
}
