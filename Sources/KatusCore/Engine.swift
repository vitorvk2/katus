import Foundation

/// What a client asks the engine to run.
public struct Submission: Codable, Sendable {
    public var text: String
    public var jobID: String
    /// New jobs start from zero context; continuing loads the job's sessions or capsule.
    public var isNew: Bool
    public var destination: Destination?
    public var isPrivate: Bool
    public var cwd: String?

    public init(text: String, jobID: String, isNew: Bool, destination: Destination? = nil, isPrivate: Bool = false, cwd: String? = nil) {
        self.text = text
        self.jobID = jobID
        self.isNew = isNew
        self.destination = destination
        self.isPrivate = isPrivate
        self.cwd = cwd
    }
}

public struct EngineStatus: Codable, Sendable {
    public var version: String
    public var startedAt: Date
    public var omlxOnline: Bool
    public var omlxModels: [String]
    public var gatekeeperModel: String
    public var running: [String]
    public var agents: [String: Bool]
    public var openRouter: Bool
    public var memory: MemoryStats?
    public var appleIntelligence: Bool?
    public var localModels: Bool?
    /// The model routing requests right now.
    public var gatekeeper: OnDeviceModel?
}

/// Caps how many CLI agents run at once; each one is a heavy process.
actor Limiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ slots: Int) { available = max(1, slots) }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// The 24/7 core: routes each request, runs the chosen agent, records everything
/// and keeps the job capsule up to date.
public actor Engine {
    public static let version = "0.1.0"

    public nonisolated let config: Config
    public nonisolated let store: Store
    public nonisolated let hub = EventHub()
    private let router: Router
    private let capsules: CapsuleWriter
    public nonisolated let memory: MemoryService
    private var agents: [Destination: any Agent]
    private let limiter: Limiter
    private let omlx: OpenAIClient
    private let openRouterURL: URL
    private var openRouterKey: String?
    private var agentSettings: AgentSettings
    private let startedAt = Date()
    private var runs: [String: Task<Void, Never>] = [:]
    private let worktrees: Worktrees
    private let approvals = Waitlist<Approval, ApprovalAnswer>()
    private let questions = Waitlist<UserQuestion, QuestionAnswers?>()
    /// Jobs where the user chose "allow all": the guard lets everything through.
    private var trustedJobs: Set<String> = []
    private let toolGuard: Guard
    /// The running agent of each job, for messages sent while it works.
    private var inboxes: [String: AgentInbox] = [:]

    public init(config: Config, store: Store) throws {
        guard let omlxURL = URL(string: config.omlx.url), let openRouterURL = URL(string: config.openrouterURL) else {
            throw KatusError("invalid model endpoint URL in config.json")
        }
        let omlx = OpenAIClient(baseURL: omlxURL, apiKey: SystemEnv.omlxKey(config))
        let openRouterKey = SystemEnv.openRouterKey()
        self.config = config
        self.store = store
        self.omlx = omlx
        self.openRouterURL = openRouterURL
        self.openRouterKey = openRouterKey
        self.agentSettings = AgentSettings.load()
        self.agents = [
            .local: HTTPAgent(destination: .local, client: omlx, defaultModel: config.models.local),
            .heavy: HTTPAgent(destination: .heavy, client: omlx, defaultModel: config.models.heavy),
            .openrouter: Self.openRouterAgent(url: openRouterURL, key: openRouterKey, model: config.models.openrouter),
            .claude: ClaudeAgent(binary: config.binaryPath(config.claude), extraArguments: config.claude.arguments),
            .codex: CodexAgent(binary: config.binaryPath(config.codex), extraArguments: config.codex.arguments),
            .agy: AgyAgent(binary: config.binaryPath(config.agy), extraArguments: config.agy.arguments),
        ]
        self.router = Router(routing: config.routing, gatekeeper: Gatekeeper(client: omlx, model: config.models.gatekeeper))
        self.capsules = CapsuleWriter(client: omlx, model: config.models.local)
        self.limiter = Limiter(config.maxConcurrentAgents)
        self.worktrees = Worktrees(root: config.worktreeRoot)
        self.toolGuard = Guard(classifier: GuardClassifier(client: omlx, gemma: config.models.gatekeeper))
        self.memory = try MemoryService(config: config.memory, store: store, indexPath: Paths.base.appending(path: "memory.sqlite"),
                                        client: omlx, embeddingModel: config.models.embedding, writerModel: config.models.local)
    }

    private static func openRouterAgent(url: URL, key: String?, model: String) -> HTTPAgent {
        HTTPAgent(destination: .openrouter, client: OpenAIClient(baseURL: url, apiKey: key, extraHeaders: ["X-Title": "Katus"]),
                  defaultModel: model)
    }

    // MARK: Settings

    /// Destinations a request may go to: turned on by the user and usable (OpenRouter needs a key).
    var available: Set<Destination> {
        Set(Destination.allCases.filter { destination in
            switch destination {
            case .openrouter: agentSettings.openrouter && openRouterKey != nil
            case .local, .heavy: localModelsOn || AppleGatekeeper.isAvailable
            default: agentSettings.isEnabled(destination)
            }
        })
    }

    /// The oMLX models. When off, Katus never calls oMLX; Apple Intelligence covers on-device work.
    var localModelsOn: Bool { agentSettings.localModels }

    public func settings() -> SettingsInfo {
        SettingsInfo(agents: agentSettings, openRouterKeyHint: SecretStore.hint(openRouterKey))
    }

    /// Applies at once; jobs already running keep the agent they started with.
    public func updateAgents(_ settings: AgentSettings) throws {
        let turnedOn = settings.localModels && !agentSettings.localModels
        agentSettings = settings
        try settings.save()
        Task {
            await memory.setLocalModels(settings.localModels)
            if turnedOn { await warmUp() }
        }
    }

    /// Saves the OpenRouter key (nil removes it) and swaps the client without a restart.
    public func setOpenRouterKey(_ key: String?) throws {
        try SecretStore.setOpenRouterKey(key)
        openRouterKey = SystemEnv.openRouterKey()
        agents[.openrouter] = Self.openRouterAgent(url: openRouterURL, key: openRouterKey, model: config.models.openrouter)
    }

    /// Loads the gatekeeper so the first request does not pay the model load, then starts indexing memory.
    public func warmUp() async {
        await memory.setLocalModels(localModelsOn)
        if localModelsOn {
            _ = try? await omlx.complete(model: config.models.gatekeeper,
                                         messages: [ChatMessage(role: "user", content: "ok")], maxTokens: 1, timeout: 120)
        }
        await memory.start()
    }

    static let memoryInstructions = """
    Long-term memory: the katus tools reach the user's notes (their Obsidian vault), what agents learned before, \
    and summaries of earlier jobs. Call memory_search before assuming facts about the user, their projects or earlier work, \
    and memory_read to open a result. When the user asks you to remember something, or states a lasting preference \
    or decision, save it with memory_write (about_user true for facts about them, false for knowledge about tools and projects). \
    job_context returns this job's summary and recent_jobs lists earlier jobs.
    """

    /// The executable that serves the memory tools (`katus mcp`).
    private nonisolated var katusBinary: String? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path
    }

    // MARK: Public API

    public func submit(_ submission: Submission) async throws -> Job {
        guard runs[submission.jobID] == nil else { throw KatusError("job \(submission.jobID) is still running") }
        var job: Job
        if submission.isNew {
            job = Job(id: submission.jobID, title: Job.placeholderTitle(Rules.analyze(submission.text).text),
                      isPrivate: submission.isPrivate, cwd: submission.cwd)
        } else {
            guard let existing = try store.job(submission.jobID) else { throw KatusError("job \(submission.jobID) not found") }
            job = existing
            job.status = .running
            job.isPrivate = job.isPrivate || submission.isPrivate
            if let cwd = submission.cwd { job.cwd = cwd }
            job.updatedAt = .now
        }
        try store.save(job)
        await record(Event(jobID: job.id, kind: .status, text: JobStatus.running.rawValue))
        let snapshot = job
        runs[job.id] = Task { await self.runTurn(snapshot, submission) }
        return job
    }

    /// Transcribes speech on this Mac with the model chosen in Settings, falling back to the other one.
    public func transcribe(wav: Data) async throws -> String {
        var order: [OnDeviceModel] = agentSettings.activeTranscription == .apple ? [.apple, .gemma] : [.gemma, .apple]
        if !localModelsOn { order.removeAll { $0 == .gemma } }
        var failure: Error = KatusError("no transcriber is available")
        for model in order {
            do {
                switch model {
                case .apple:
                    return try await AppleTranscriber(vocabulary: config.vocabulary).transcribe(wav: wav)
                case .gemma:
                    return try await transcribeWithGemma(wav: wav)
                }
            } catch {
                Log.warn("\(model.rawValue) transcription failed: \(error.localizedDescription)")
                failure = error
            }
        }
        throw failure
    }

    /// Gemma 4 E2B takes audio directly and follows the vocabulary hint.
    private func transcribeWithGemma(wav: Data) async throws -> String {
        let instructions = """
        Transcribe exactly what is spoken. The speaker usually talks in Brazilian Portuguese and may mix in English terms. \
        Reply with the transcription only. Words that may appear: \(config.vocabulary.joined(separator: ", ")).
        """
        return try await omlx.transcribe(model: config.models.transcriber, wav: wav, instructions: instructions)
    }

    @discardableResult
    public func cancel(_ jobID: String) async -> Bool {
        guard let run = runs[jobID] else { return false }
        run.cancel()
        for approval in await approvals.expireAll(jobID: jobID, with: .expired) {
            await recordApproval(approval, state: ApprovalAnswer.expired.rawValue)
        }
        for question in await questions.expireAll(jobID: jobID, with: nil) {
            await recordQuestion(question, answers: nil)
        }
        return true
    }

    public func status() async -> EngineStatus {
        // With local models off, oMLX is not even checked.
        let models = localModelsOn ? try? await omlx.models() : nil
        let fm = FileManager.default
        return EngineStatus(
            version: Self.version,
            startedAt: startedAt,
            omlxOnline: models != nil,
            omlxModels: models ?? [],
            gatekeeperModel: config.models.gatekeeper,
            running: Array(runs.keys),
            agents: [
                "claude": fm.isExecutableFile(atPath: config.binaryPath(config.claude)),
                "codex": fm.isExecutableFile(atPath: config.binaryPath(config.codex)),
                "agy": fm.isExecutableFile(atPath: config.binaryPath(config.agy)),
            ],
            openRouter: openRouterKey != nil,
            memory: await memory.stats(),
            appleIntelligence: AppleGatekeeper.isAvailable,
            localModels: localModelsOn,
            gatekeeper: agentSettings.activeGatekeeper
        )
    }

    // MARK: Turn

    private func runTurn(_ start: Job, _ submission: Submission) async {
        var analysis = Rules.analyze(submission.text)
        if let forced = submission.destination { analysis.forced = forced }
        let jobID = start.id
        let isPrivate = start.isPrivate || analysis.isPrivate
        if isPrivate != start.isPrivate { update(jobID) { $0.isPrivate = true } }
        await record(Event(jobID: jobID, kind: .input, text: analysis.text,
                           data: .object(["tokens": .number(Double(analysis.tokens))])))

        let continuing = submission.isNew ? nil : start
        let corrections = (try? store.corrections()) ?? []
        let route = await router.route(analysis, privateJob: isPrivate, continuing: continuing, corrections: corrections,
                                       available: available,
                                       gatekeeperModel: agentSettings.activeGatekeeper,
                                       gemmaAllowed: localModelsOn)
        if submission.isNew, let title = route.title, !title.isEmpty { update(jobID) { $0.title = title } }
        await recordDecision(jobID: jobID, input: analysis.text, route: route)

        var status = JobStatus.done
        var reply = ""
        var handledBy = route.destination
        do {
            if route.destination.isCLI { try await prepareWorktree(jobID) }
            if route.destination == .conductor {
                (reply, handledBy) = try await conduct(jobID: jobID, text: analysis.text)
            } else {
                (reply, handledBy) = try await runAgent(route.destination, jobID: jobID, prompt: analysis.text,
                                                        continuing: !submission.isNew)
            }
        } catch {
            if Task.isCancelled || error is CancellationError {
                status = .cancelled
                await record(Event(jobID: jobID, kind: .warning, text: "cancelled"))
            } else {
                status = .failed
                await record(Event(jobID: jobID, kind: .error, text: error.localizedDescription))
            }
        }
        // A stopped turn still reports what it changed; git runs outside the cancelled task.
        await Task { await self.settleWorktree(jobID) }.value
        update(jobID) {
            $0.status = status
            if status == .done { $0.lastDestination = handledBy }
        }
        runs[jobID] = nil
        await record(Event(jobID: jobID, kind: .status, text: status.rawValue))
        let request = analysis.text
        Task {
            if status == .done {
                await self.refreshCapsule(jobID: jobID, request: request, reply: reply, destination: handledBy)
            }
            await self.archive(jobID)
        }
    }

    /// Makes the job's capsule searchable and lets the local model propose memories.
    private func archive(_ jobID: String) async {
        await memory.refreshJobs()
        guard let job = try? store.job(jobID), job.status == .done, let events = try? store.events(of: jobID) else { return }
        let queued = await memory.proposeMemories(after: job, events: events)
        if queued > 0 { await record(Event(jobID: jobID, kind: .proposal, text: String(queued))) }
    }

    // MARK: Agents

    /// Local work runs on oMLX, or on Apple Intelligence when local models are off.
    private func agent(for destination: Destination) -> (any Agent)? {
        guard destination == .local || destination == .heavy, !localModelsOn else { return agents[destination] }
        return AppleAgent(destination: destination)
    }

    /// Where a rate-limited run is retried, skipping agents that are turned off.
    private func fallback(for destination: Destination) -> (Destination, String?)? {
        let next: (Destination, String?)? = switch destination {
        case .claude: (.agy, config.models.claudeViaAgy)
        case .codex: (.claude, nil)
        case .agy: (.claude, nil)
        case .openrouter: (.local, nil)
        default: nil
        }
        guard let next, available.contains(next.0) else { return nil }
        return next
    }

    private func runAgent(
        _ destination: Destination,
        jobID: String,
        prompt: String,
        continuing: Bool,
        resume: String? = nil,
        model: String? = nil,
        allowFallback: Bool = true,
        parent: String? = nil,
        role: RunRole = .agent
    ) async throws -> (String, Destination) {
        guard let agent = agent(for: destination), let job = try store.job(jobID) else {
            throw KatusError("no agent for \(destination.rawValue)")
        }
        let session = resume ?? (continuing ? (try? store.session(jobID: jobID, destination: destination)) ?? nil : nil)
        var system = config.profile
        var history: [ChatMessage] = []
        if continuing && session == nil {
            // Another agent had this job: hand over the capsule (and recent turns for chat models).
            if let capsule = job.capsule { system += "\n\nContext of this job so far:\n" + capsule }
            if !destination.isCLI {
                for turn in ((try? store.turns(of: jobID)) ?? []).suffix(3) {
                    history.append(ChatMessage(role: "user", content: CapsuleWriter.clip(turn.input, 6000)))
                    history.append(ChatMessage(role: "assistant", content: CapsuleWriter.clip(turn.reply, 6000)))
                }
            }
        }
        // Claude and Codex get the memory tools per run; agy only takes MCP servers globally.
        // Claude's permission requests come back through the same server.
        var tools: KatusTools?
        if destination == .claude || destination == .codex, let binary = katusBinary {
            tools = KatusTools(binary: binary, jobID: jobID)
            system += "\n\n" + Self.memoryInstructions
        }
        if let worktree = job.worktree, destination.isCLI {
            system += "\n\n" + Self.worktreeInstructions(worktree)
        }
        let resolvedModel = model ?? config.model(for: destination)
        let review: ToolReviewer = { call in await self.review(call, jobID: jobID, destination: destination) }
        let ask: QuestionAsker = { items in await self.askUser(jobID: jobID, destination: destination, items: items) }
        let inbox = AgentInbox()
        inboxes[jobID] = inbox
        defer { if inboxes[jobID] === inbox { inboxes[jobID] = nil } }
        let request = AgentRequest(prompt: prompt, system: system, cwd: try workingDirectory(job), session: session,
                                   model: resolvedModel, history: history, tools: tools,
                                   review: review, ask: ask, inbox: inbox)
        let run = Job.newID()
        do {
            let result = try await tracked(run, jobID: jobID, destination: destination, role: role, parent: parent,
                                           model: resolvedModel) {
                try await gated(destination) {
                    try await self.consume(agent.run(request), jobID: jobID, destination: destination)
                }
            }
            return (result.reply, destination)
        } catch let error as AgentError where error.rateLimited && allowFallback {
            guard let (next, nextModel) = fallback(for: destination) else { throw error }
            await record(Event(jobID: jobID, kind: .warning, destination: destination,
                               text: "\(destination.rawValue) hit a rate limit, retrying on \(next.rawValue)"))
            return try await runAgent(next, jobID: jobID, prompt: prompt, continuing: continuing,
                                      model: nextModel, allowFallback: false, parent: run, role: .retry)
        }
    }

    /// Records when an agent run starts and ends, so the Desk can draw it.
    private func tracked<T: Sendable>(
        _ run: String,
        jobID: String,
        destination: Destination,
        role: RunRole,
        parent: String?,
        model: String?,
        _ body: () async throws -> T
    ) async throws -> T {
        var data: [String: JSONValue] = ["run": .string(run), "role": .string(role.rawValue)]
        if let parent { data["parent"] = .string(parent) }
        if let model { data["model"] = .string(model) }
        func mark(_ state: String) async {
            data["state"] = .string(state)
            await record(Event(jobID: jobID, kind: .run, destination: destination, data: .object(data)))
        }
        await mark("started")
        do {
            let value = try await body()
            await mark("done")
            return value
        } catch {
            await mark(Task.isCancelled || error is CancellationError ? "cancelled" : "failed")
            throw error
        }
    }

    private func gated<T: Sendable>(_ destination: Destination, _ body: () async throws -> T) async throws -> T {
        guard destination.isCLI else { return try await body() }
        await limiter.acquire()
        do {
            let value = try await body()
            await limiter.release()
            return value
        } catch {
            await limiter.release()
            throw error
        }
    }

    private struct AgentResult: Sendable {
        var reply: String
        var structured: JSONValue?
    }

    private func consume(
        _ stream: AsyncThrowingStream<AgentEvent, Error>,
        jobID: String,
        destination: Destination,
        recordReply: Bool = true
    ) async throws -> AgentResult {
        var result: AgentResult?
        for try await event in stream {
            switch event {
            case .session(let id):
                try? store.saveSession(jobID: jobID, destination: destination, session: id)
                await record(Event(jobID: jobID, kind: .session, destination: destination, text: id))
            case .text(let text):
                // Streamed deltas are live-only; the final reply is what gets stored.
                await hub.publish(Event(jobID: jobID, kind: .text, destination: destination, text: text))
            case .tool(let name, let detail):
                await record(Event(jobID: jobID, kind: .tool, destination: destination, text: name,
                                   data: .object(["detail": .string(detail)])))
            case .usage(let input, let output, let cost):
                var data: [String: JSONValue] = ["input": .number(Double(input)), "output": .number(Double(output))]
                if let cost { data["costUSD"] = .number(cost) }
                await record(Event(jobID: jobID, kind: .usage, destination: destination, data: .object(data)))
            case .warning(let text):
                await record(Event(jobID: jobID, kind: .warning, destination: destination, text: text))
            case .done(let reply, let structured):
                result = AgentResult(reply: reply, structured: structured)
            }
        }
        try Task.checkCancellation()
        guard let result else { throw AgentError(message: "\(destination.rawValue) ended without a reply") }
        if recordReply {
            await record(Event(jobID: jobID, kind: .reply, destination: destination, text: result.reply))
        }
        return result
    }

    // MARK: Conductor

    static let conductorInstructions = """
    You are the conductor of Katus, a personal agent orchestrator. Before doing anything, decide who should handle the user's request. Do not use tools in this step.
    You may delegate to:
    - local: small local model, simple text work.
    - heavy: larger local model, for private content.
    - codex: coding work inside a repository.
    - agy: web research, news, long documents, images.
    - openrouter: general knowledge with no personal data.
    Choose "execute" when you are the best fit (writing, analysis, planning, Notion or Obsidian, multi-step work). Then "brief" is a one-line plan, never the answer itself.
    Choose "delegate" otherwise. Then "brief" must be a complete, self-contained instruction for that agent that keeps every important detail of the request.
    "title" has up to 6 words in the request's language.
    """

    /// The conductor can only delegate to agents that are available right now.
    static func conductorSchema(available: Set<Destination>) -> String {
        let delegates: [JSONValue] = [Destination.local, .heavy, .codex, .agy, .openrouter]
            .filter { available.contains($0) }
            .map { .string($0.rawValue) }
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object(["type": .string("string"), "enum": .array([.string("execute"), .string("delegate")])]),
                "destination": .object(["type": .string("string"), "enum": .array(delegates)]),
                "brief": .object(["type": .string("string")]),
                "title": .object(["type": .string("string")]),
                "reason": .object(["type": .string("string")]),
            ]),
            "required": .array(["action", "destination", "brief", "title", "reason"].map { .string($0) }),
            "additionalProperties": .bool(false),
        ])
        return schema.compactText
    }

    /// Stage 2: Claude reads the whole request, then either keeps it (resuming the
    /// same session, so the large input is already in context) or writes a brief
    /// for another agent.
    private func conduct(jobID: String, text: String) async throws -> (String, Destination) {
        let folder = Paths.jobFolder(jobID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let inputFile = folder.appending(path: "input-\(Int(Date().timeIntervalSince1970)).md")
        try text.write(to: inputFile, atomically: true, encoding: .utf8)

        guard let job = try store.job(jobID), let claude = agents[.claude] else { throw KatusError("job \(jobID) vanished") }
        let request = AgentRequest(prompt: text, system: config.profile + "\n\n" + Self.conductorInstructions,
                                   cwd: try workingDirectory(job), model: config.models.conductor,
                                   jsonSchema: Self.conductorSchema(available: available), noTools: true)
        let clock = ContinuousClock()
        let start = clock.now
        let conductorRun = Job.newID()
        let planned = try await tracked(conductorRun, jobID: jobID, destination: .claude, role: .conductor, parent: nil,
                                        model: config.models.conductor) {
            try await gated(.claude) {
                try await self.consume(claude.run(request), jobID: jobID, destination: .claude, recordReply: false)
            }
        }
        let latency = (clock.now - start).milliseconds
        guard let plan = planned.structured, let action = plan["action"]?.string else {
            throw KatusError("the conductor returned no plan")
        }
        if let title = plan["title"]?.string, !title.isEmpty {
            update(jobID) { if $0.title == Job.placeholderTitle(text) { $0.title = title } }
        }
        let reason = plan["reason"]?.string ?? ""
        let target = plan["destination"]?.string.flatMap(Destination.init(rawValue:))

        if action == "delegate", let target, target != .claude, target != .conductor {
            await recordDecision(jobID: jobID, input: text, route: Route(
                destination: target, stage: .conductor, confidence: nil, reason: reason, latencyMs: latency))
            var prompt = plan["brief"]?.string ?? text
            if target.isCLI {
                prompt += "\n\nThe full original request is saved at: \(inputFile.path)"
            } else if Rules.estimateTokens(text) < 24_000 {
                prompt += "\n\nOriginal request:\n\(text)"
            }
            return try await runAgent(target, jobID: jobID, prompt: prompt, continuing: false,
                                      parent: conductorRun, role: .delegate)
        }

        await recordDecision(jobID: jobID, input: text, route: Route(
            destination: .claude, stage: .conductor, confidence: nil, reason: reason, latencyMs: latency))
        let session = try? store.session(jobID: jobID, destination: .claude)
        return try await runAgent(.claude, jobID: jobID, prompt: "Decision: you handle this yourself. Go ahead with the request.",
                                  continuing: true, resume: session ?? nil, parent: conductorRun, role: .delegate)
    }

    // MARK: Guard

    /// Every tool call that changes something comes here first. Routine work passes at once;
    /// what the guard finds worth asking waits for the user.
    func review(_ call: ToolCall, jobID: String, destination: Destination) async -> ToolVerdict {
        if trustedJobs.contains(jobID) { return .allowed }
        guard let job = try? store.job(jobID) else { return .allowed }
        let verdict = await toolGuard.review(call, context: guardContext(job), preferred: agentSettings.activeGatekeeper,
                                             gemmaAllowed: localModelsOn)
        switch verdict.decision {
        case .allow:
            if verdict.source == .classifier { await recordGuard(call, verdict, jobID: jobID, destination: destination) }
            return .allowed
        case .ask:
            let answer = await askApproval(jobID: jobID, destination: destination, tool: call.tool, detail: call.detail,
                                           reason: verdict.reason)
            if answer.allows { return .allowed }
            return .denied(answer == .expired ? "Nobody answered in time, so this did not run." : "The user said no to this.")
        }
    }

    func guardContext(_ job: Job) -> GuardContext {
        let request = (try? store.events(of: job.id))?.last { $0.kind == .input }?.text ?? ""
        let workdir = (try? workingDirectory(job))?.path ?? job.cwd ?? Paths.jobFolder(job.id).path
        let policy = FolderPolicy.resolve((try? store.folderRules()) ?? [], folder: job.cwd)
        return GuardContext(request: request, folder: job.worktree != nil ? job.cwd : nil, workdir: workdir, policy: policy)
    }

    private func recordGuard(_ call: ToolCall, _ verdict: GuardVerdict, jobID: String, destination: Destination) async {
        await record(Event(jobID: jobID, kind: .guarded, destination: destination, text: call.detail, data: .object([
            "tool": .string(call.tool),
            "decision": .string(verdict.decision.rawValue),
            "source": .string(verdict.source.rawValue),
            "reason": .string(verdict.reason),
        ])))
    }

    /// What the guard would decide for a shell command run in a folder, as if the user had asked for `request`.
    public func check(command: String, in folder: String, request: String) async -> GuardVerdict {
        let policy = FolderPolicy.resolve((try? store.folderRules()) ?? [], folder: folder)
        let context = GuardContext(request: request, folder: folder, workdir: FolderPolicy.normalize(folder), policy: policy)
        let call = ToolCall(tool: "shell", detail: command, input: .object(["command": .string(command)]))
        return await toolGuard.review(call, context: context, preferred: agentSettings.activeGatekeeper, gemmaAllowed: localModelsOn)
    }

    public func folderRules() throws -> [FolderRule] {
        try store.folderRules()
    }

    public func save(_ rule: FolderRule) throws {
        try store.save(rule)
    }

    /// The rules in force for a folder, as the guard would see them.
    public func folderPolicy(_ folder: String) throws -> FolderPolicy {
        FolderPolicy.resolve(try store.folderRules(), folder: folder)
    }

    // MARK: Approvals

    /// Asks the user whether an agent may go ahead, and waits for the answer.
    public func askApproval(jobID: String, destination: Destination, tool: String, detail: String,
                            reason: String?) async -> ApprovalAnswer {
        if trustedJobs.contains(jobID) { return .allow }
        let approval = Approval(jobID: jobID, destination: destination, tool: tool, detail: detail, reason: reason)
        await approvals.open(approval)
        await recordApproval(approval, state: "pending")
        let timer = expire(after: config.approvalMinutes) { await $0.answerApproval(approval.id, with: .expired) }
        let answer = await approvals.wait(approval.id)
        timer.cancel()
        return answer
    }

    /// Returns false when the request was already answered or has expired.
    @discardableResult
    public func answerApproval(_ id: String, with answer: ApprovalAnswer) async -> Bool {
        guard let approval = await approvals.answer(id, with: answer) else { return false }
        if answer == .allowJob { trustedJobs.insert(approval.jobID) }
        await recordApproval(approval, state: answer.rawValue)
        return true
    }

    public func pendingApprovals() async -> [Approval] {
        await approvals.pending
    }

    private func expire(after minutes: Int, _ action: @escaping @Sendable (Engine) async -> Void) -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(minutes * 60))
            await action(self)
        }
    }

    // MARK: Questions

    /// Puts an agent's questions to the user and waits for the answers; nil when nobody answered.
    public func askUser(jobID: String, destination: Destination, items: [QuestionItem]) async -> QuestionAnswers? {
        guard !items.isEmpty else { return [:] }
        let question = UserQuestion(jobID: jobID, destination: destination, items: items)
        await questions.open(question)
        await recordQuestion(question, answers: nil, pending: true)
        let timer = expire(after: config.approvalMinutes) { await $0.answerQuestion(question.id, answers: nil) }
        let answers = await questions.wait(question.id)
        timer.cancel()
        return answers
    }

    /// Nil answers expire the question. Returns false when it was no longer waiting.
    @discardableResult
    public func answerQuestion(_ id: String, answers: QuestionAnswers?) async -> Bool {
        guard let question = await questions.answer(id, with: answers) else { return false }
        await recordQuestion(question, answers: answers)
        return true
    }

    public func pendingQuestions() async -> [UserQuestion] {
        await questions.pending
    }

    private func recordQuestion(_ question: UserQuestion, answers: QuestionAnswers?, pending: Bool = false) async {
        var data: [String: JSONValue] = [
            "question": .string(question.id),
            "state": .string(pending ? "pending" : answers == nil ? "expired" : "answered"),
        ]
        if let items = try? JSONEncoder().encode(question.items), let json = JSONValue.parse(items) { data["items"] = json }
        if let answers { data["answers"] = .object(answers.mapValues { .string($0) }) }
        await record(Event(jobID: question.jobID, kind: .question, destination: question.destination,
                           text: question.items.first?.question, data: .object(data)))
    }

    // MARK: Steering

    /// Sends a message to the agent working on the job right now. False when none is running.
    public func steer(_ jobID: String, text: String) async -> Bool {
        guard let inbox = inboxes[jobID], inbox.post(text) else { return false }
        await record(Event(jobID: jobID, kind: .steer, text: text))
        return true
    }

    private func recordApproval(_ approval: Approval, state: String) async {
        var data: [String: JSONValue] = [
            "approval": .string(approval.id),
            "tool": .string(approval.tool),
            "state": .string(state),
        ]
        if let reason = approval.reason { data["reason"] = .string(reason) }
        await record(Event(jobID: approval.jobID, kind: .approval, destination: approval.destination,
                           text: approval.detail, data: .object(data)))
    }

    // MARK: Worktrees

    static func worktreeInstructions(_ worktree: Worktree) -> String {
        """
        You are working in a git worktree made for this job: \(worktree.path), on branch \(worktree.branch), \
        created from \(worktree.base ?? "a detached HEAD") at commit \(worktree.baseCommit.prefix(8)). The user's own checkout \
        is \(worktree.repo); changes they have not committed there are not in this worktree, so read them there when the \
        task needs them. Change files only in this worktree. Do not push, merge or switch branches: the user reviews \
        the changes in Katus and merges them or opens a pull request from there.
        """
    }

    /// Gives a code job its own worktree, so agents never touch the user's checkout.
    private func prepareWorktree(_ jobID: String) async throws {
        guard agentSettings.worktrees, let job = try store.job(jobID), let cwd = job.cwd else { return }
        do {
            let worktree = try await worktrees.prepare(jobID: jobID, title: job.title,
                                                       folder: URL(fileURLWithPath: cwd, isDirectory: true),
                                                       existing: job.worktree)
            if worktree != job.worktree { update(jobID) { $0.worktree = worktree } }
        } catch {
            throw KatusError("Could not create a worktree for this job: \(error.localizedDescription). "
                + "Turn off worktrees in Settings to let agents work in your checkout.")
        }
    }

    /// Removes a worktree the agents left untouched; otherwise records what changed.
    private func settleWorktree(_ jobID: String) async {
        guard let worktree = try? store.job(jobID)?.worktree else { return }
        if worktree.pullRequest == nil, await worktrees.isUntouched(worktree) {
            do {
                try await worktrees.remove(worktree)
                update(jobID) { $0.worktree = nil }
            } catch {
                Log.warn("could not remove the untouched worktree of \(jobID): \(error.localizedDescription)")
            }
            return
        }
        guard let changes = try? await worktrees.changes(worktree), !changes.isEmpty else { return }
        // A turn that changed nothing new does not repeat the same summary.
        let last = (try? store.events(of: jobID))?.last { $0.kind == .changes }
        if last?.data?["action"]?.string == "changed", last?.text == changes.summary { return }
        await recordChanges(jobID, worktree: worktree, action: "changed", text: changes.summary, extra: [
            "files": .number(Double(changes.files.count)),
            "added": .number(Double(changes.added)),
            "removed": .number(Double(changes.removed)),
        ])
    }

    public func changes(_ jobID: String) async throws -> Changes {
        guard let worktree = try store.job(jobID)?.worktree else { throw KatusError("This job has no worktree.") }
        return try await worktrees.changes(worktree)
    }

    /// Merges the job's branch into the branch the user's checkout is on and removes the worktree.
    public func merge(_ jobID: String, message: String?) async throws {
        let (job, worktree) = try landable(jobID)
        try await worktrees.merge(worktree, message: Self.commitMessage(message, job))
        update(jobID) { $0.worktree = nil }
        await recordChanges(jobID, worktree: worktree, action: "merged",
                            text: "Merged \(worktree.branch) into \(worktree.base ?? "the checkout")")
    }

    /// Pushes the branch and opens a pull request, or updates the open one. Returns its URL.
    public func pullRequest(_ jobID: String, title: String?, body: String?) async throws -> String {
        let (job, current) = try landable(jobID)
        var worktree = current
        let updating = worktree.pullRequest != nil
        let url = try await worktrees.pullRequest(worktree, title: Self.commitMessage(title, job), body: body ?? "")
        worktree.pullRequest = url
        update(jobID) { $0.worktree = worktree }
        await recordChanges(jobID, worktree: worktree, action: "pullRequest",
                            text: updating ? "Updated the pull request" : "Opened a pull request",
                            extra: ["url": .string(url)])
        return url
    }

    /// Deletes the worktree and its branch, dropping whatever the agents changed.
    public func discard(_ jobID: String) async throws {
        let (_, worktree) = try landable(jobID)
        try await worktrees.remove(worktree)
        update(jobID) { $0.worktree = nil }
        await recordChanges(jobID, worktree: worktree, action: "discarded", text: "Discarded \(worktree.branch)")
    }

    private func landable(_ jobID: String) throws -> (Job, Worktree) {
        guard runs[jobID] == nil else { throw KatusError("The job is still running. Wait for it to finish, or stop it first.") }
        guard let job = try store.job(jobID), let worktree = job.worktree else { throw KatusError("This job has no worktree.") }
        return (job, worktree)
    }

    private static func commitMessage(_ message: String?, _ job: Job) -> String {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? job.title : trimmed
    }

    private func recordChanges(_ jobID: String, worktree: Worktree, action: String, text: String,
                               extra: [String: JSONValue] = [:]) async {
        var data: [String: JSONValue] = ["action": .string(action), "branch": .string(worktree.branch)]
        if let base = worktree.base { data["base"] = .string(base) }
        data.merge(extra) { $1 }
        await record(Event(jobID: jobID, kind: .changes, text: text, data: .object(data)))
    }

    // MARK: Capsule

    private func refreshCapsule(jobID: String, request: String, reply: String, destination: Destination) async {
        guard let job = try? store.job(jobID) else { return }
        do {
            guard localModelsOn || AppleGatekeeper.isAvailable else { return }
            let (title, capsule) = try await capsules.update(previous: job.capsule, request: request,
                                                             reply: reply, destination: destination, onApple: !localModelsOn)
            update(jobID) {
                $0.capsule = capsule
                if $0.title == Job.placeholderTitle(request), !title.isEmpty { $0.title = title }
            }
            await record(Event(jobID: jobID, kind: .capsule, text: capsule))
        } catch {
            Log.warn("capsule for \(jobID) not updated: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private func workingDirectory(_ job: Job) throws -> URL {
        if let worktree = job.worktree { return worktree.directory }
        if let cwd = job.cwd { return URL(fileURLWithPath: cwd, isDirectory: true) }
        let folder = Paths.jobFolder(job.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Reloads the job before changing it, so concurrent writers never clobber each other.
    private func update(_ jobID: String, _ change: (inout Job) -> Void) {
        guard var job = try? store.job(jobID) else { return }
        change(&job)
        job.updatedAt = .now
        do { try store.save(job) } catch { Log.error("could not save job \(jobID): \(error.localizedDescription)") }
    }

    @discardableResult
    private func record(_ event: Event) async -> Event {
        let saved: Event
        do {
            saved = try store.insert(event)
        } catch {
            Log.error("could not store event: \(error.localizedDescription)")
            saved = event
        }
        await hub.publish(saved)
        return saved
    }

    private func recordDecision(jobID: String, input: String, route: Route) async {
        let decision = (try? store.insert(Decision(jobID: jobID, input: input, stage: route.stage, destination: route.destination,
                                                   confidence: route.confidence, reason: route.reason, latencyMs: route.latencyMs)))
        var data: [String: JSONValue] = [
            "stage": .string(route.stage.rawValue),
            "latencyMs": .number(Double(route.latencyMs)),
        ]
        if let confidence = route.confidence { data["confidence"] = .number(confidence) }
        if let model = route.model { data["model"] = .string(model.rawValue) }
        if let id = decision?.id { data["decisionID"] = .number(Double(id)) }
        await record(Event(jobID: jobID, kind: .decision, destination: route.destination, text: route.reason, data: .object(data)))
    }
}
