import Foundation

/// `katus mcp`: a stdio MCP server that gives CLI agents the long-term memory.
/// Every tool call is forwarded to the running engine, which owns the vaults.
public final class MCPServer: @unchecked Sendable {
    /// Set by the engine when it launches an agent, so tools know which job they serve.
    private let jobID = ProcessInfo.processInfo.environment["KATUS_JOB_ID"].flatMap { $0.isEmpty ? nil : $0 }
    /// Set for Claude, which sends its permission requests to `permission_prompt`.
    private let servesPermissions = ProcessInfo.processInfo.environment["KATUS_PERMISSION_TOOL"] == "1"
    private let output = FileHandle.standardOutput
    private let writeLock = NSLock()

    public init() {}

    public func run() async {
        let input = DescriptorLines(fd: STDIN_FILENO)
        do {
            for try await line in input.stream {
                guard let message = JSONValue.parse(line) else { continue }
                // A permission request can wait minutes for the user; other calls must not queue behind it.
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
            return reply(.object(["tools": .array(Self.tools + (servesPermissions ? [Self.permissionTool] : []))]))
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

    static func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map { .string($0) })])
    }

    static let tools: [JSONValue] = [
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
            "description": .string("Read a whole result, using its reference from memory_search: a vault note (Notes/memoria/Perfil.md), knowledge (knowledge/12) or a job (job/abc12345)."),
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
    ]

    /// Claude Code calls this (via `--permission-prompt-tool`) when a tool needs permission.
    static let permissionTool: JSONValue = .object([
        "name": .string("permission_prompt"),
        "description": .string("Used by Katus to ask the user for permission. Do not call it yourself."),
        "inputSchema": schema([
            "tool_name": .object(["type": .string("string")]),
            "input": .object(["type": .string("object")]),
            "tool_use_id": .object(["type": .string("string")]),
        ], required: ["tool_name", "input"]),
    ])

    private func call(_ name: String, _ arguments: JSONValue) async throws -> String {
        switch name {
        case "permission_prompt":
            let input = arguments["input"] ?? .object([:])
            guard let jobID else {
                return Self.permissionReply(allow: false, input: input, message: "Not running inside a Katus job.")
            }
            var request = Request(op: .askApproval)
            request.jobID = jobID
            request.destination = .claude
            request.title = arguments["tool_name"]?.string ?? "tool"
            request.content = describeRequest(input)
            let answer = try await engine(request).answer ?? .deny
            let message = answer == .expired ? "Nobody answered the permission request in time." : "The user denied this."
            return Self.permissionReply(allow: answer.allows, input: input, message: message)

        case "memory_search":
            guard let query = arguments["query"]?.string, !query.isEmpty else { throw KatusError("query is required") }
            var request = Request(op: .memorySearch)
            request.query = query
            request.scope = arguments["scope"]?.string.flatMap(MemoryScope.init(rawValue:))
            request.limit = arguments["limit"]?.int
            let hits = try await engine(request).hits ?? []
            guard !hits.isEmpty else { return "Nothing found for \"\(query)\"." }
            return hits.map { hit in
                let section = hit.heading.isEmpty ? "" : " > \(hit.heading)"
                return "\(hit.reference)\(section)\n\(hit.snippet)"
            }.joined(separator: "\n\n---\n\n")

        case "memory_read":
            guard let reference = arguments["reference"]?.string else { throw KatusError("reference is required") }
            var request = Request(op: .memoryRead)
            request.path = reference
            return try await engine(request).text ?? ""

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
            var jobs = try await engine(request).jobs ?? []
            if let query = arguments["query"]?.string, !query.isEmpty {
                jobs = jobs.filter { $0.title.localizedStandardContains(query) }
            }
            guard !jobs.isEmpty else { return "No jobs found." }
            return jobs.prefix(15).map { job in
                "\(job.id) \(job.title) (\(job.status.rawValue), \(job.lastDestination?.rawValue ?? "-"), \(job.updatedAt.formatted(date: .abbreviated, time: .shortened)))"
            }.joined(separator: "\n")

        default:
            throw KatusError("unknown tool \(name)")
        }
    }

    /// The answer format Claude Code expects from a permission prompt tool.
    static func permissionReply(allow: Bool, input: JSONValue, message: String) -> String {
        let reply: JSONValue = allow
            ? .object(["behavior": .string("allow"), "updatedInput": input])
            : .object(["behavior": .string("deny"), "message": .string(message)])
        return reply.compactText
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
            if event.kind == .reply, let input = pending {
                turns.append(Turn(input: input, reply: event.text ?? "", destination: event.destination))
                pending = nil
            }
        }
        return turns
    }
}
