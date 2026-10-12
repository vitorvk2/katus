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
    /// The project a new job goes in; a continued job keeps its own.
    public var projectID: String?
    public var attachments: [String]?
    /// A new job's name, which the gatekeeper then keeps; a schedule names its jobs after itself.
    public var title: String?
    public var scheduleID: String?
    /// The job's agents work in the sandbox (a new job only; a job keeps how it started).
    public var sandboxed = false
    /// When set, nil destination explicitly restores automatic routing.
    public var setsDestination: Bool?
    /// Accepting a Telegram input and saving the job is atomic.
    var telegramInputs: [TelegramInput]?
    /// When set, the job's effort becomes `effort` (nil goes back to the agents' own).
    public var setsEffort = false
    public var effort: ReasoningEffort?

    public init(text: String, jobID: String, isNew: Bool, destination: Destination? = nil, isPrivate: Bool = false,
                cwd: String? = nil, projectID: String? = nil, attachments: [String]? = nil) {
        self.text = text
        self.jobID = jobID
        self.isNew = isNew
        self.destination = destination
        self.isPrivate = isPrivate
        self.cwd = cwd
        self.projectID = projectID
        self.attachments = attachments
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

/// Caps how many CLI agents run at once; each one is a heavy process. A run stopped while it
/// waits for a slot leaves the queue at once instead of starting late.
actor Limiter {
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(_ slots: Int) { available = max(1, slots) }

    func acquire() async throws {
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await queue(id)
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func queue(_ id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                waiters.append((id, continuation))
            }
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func leave(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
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
    /// Slots for the agents answering the user, and apart from them for delegated agents: a conductor
    /// holds its slot while it waits for its subtasks, which would never start if they shared it.
    private let limiter: Limiter
    private let delegateLimiter: Limiter
    private let omlx: OpenAIClient
    private let openRouterURL: URL
    private var openRouterKey: String?
    /// Where agents in the sandbox reach Katus's tools.
    let bridge: SandboxBridge
    private var bridgeProblem: String?
    private var agentSettings: AgentSettings
    var telegramInfo: TelegramInfo
    var telegramTask: Task<Void, Never>?
    var telegramGeneration = UUID()
    var telegramUpdating = false
    private let startedAt = Date()
    private var runs: [String: Task<Void, Never>] = [:]
    private let worktrees: Worktrees
    private let approvals = Waitlist<Approval, ApprovalAnswer>()
    private let questions = Waitlist<UserQuestion, QuestionAnswers?>()
    /// Jobs where the user chose "allow all": the guard lets everything through.
    private var trustedJobs: Set<String> = []
    private let toolGuard: Guard
    /// Inboxes of the agents at work, by run, for messages sent while they work.
    private var inboxes: [String: AgentInbox] = [:]
    /// The run answering the user in each job (not a delegated one).
    private var mainRuns: [String: String] = [:]
    /// The agent of each run at work, so a message to it says who it went to.
    private var runAgents: [String: Destination] = [:]
    private var delegations: [String: Delegation] = [:]
    /// Jobs whose conductor is waiting on its subtasks (`wait_for`), which is not being stuck.
    private var waitingConductors: [String: Int] = [:]
    private var delegationTasks: [String: Task<Void, Never>] = [:]
    private var delegationSessions: [String: String] = [:]
    private var delegationWorktrees: [String: Worktree] = [:]
    private var terminals: [String: TerminalSession] = [:]
    /// Terminals the user closed that are still exiting; they are forgotten once they do.
    private var dismissedTerminals: Set<String> = []
    /// Finished terminals kept for their output, oldest dropped first.
    static let keptTerminals = 24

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
        self.telegramInfo = TelegramInfo(settings: config.telegram, tokenHint: SecretStore.hint(SecretStore.telegramToken()))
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
        self.delegateLimiter = Limiter(config.maxConcurrentAgents)
        self.worktrees = Worktrees(root: config.worktreeRoot)
        self.toolGuard = Guard(classifier: GuardClassifier(client: omlx, gemma: config.models.gatekeeper))
        self.memory = try MemoryService(config: config.memory, store: store, indexPath: Paths.base.appending(path: "memory.sqlite"),
                                        client: omlx, embeddingModel: config.models.embedding, writerModel: config.models.local)
        // The bridge serves each run with `katus mcp`, as the engine hands it to agents on the Mac.
        let katus = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? "katus"
        self.bridge = SandboxBridge { job, run, orchestrator in
            var environment = SystemEnv.forChildren().merging(["KATUS_JOB_ID": job, "KATUS_RUN_ID": run]) { $1 }
            if orchestrator { environment["KATUS_ORCHESTRATOR"] = "1" }
            return (katus, ["mcp"], environment)
        }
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
            case .local, .heavy: localModelsOn || (agentSettings.appleConversations && AppleGatekeeper.isAvailable)
            default: agentSettings.isEnabled(destination)
            }
        })
    }

    /// The oMLX models. When off, Katus never calls oMLX; Apple Intelligence covers on-device work.
    var localModelsOn: Bool { agentSettings.localModels }

    public func settings() -> SettingsInfo {
        SettingsInfo(agents: agentSettings, openRouterKeyHint: SecretStore.hint(openRouterKey),
                     claudeTokenHint: SecretStore.hint(SecretStore.claudeToken()), bridgeProblem: bridgeProblem,
                     availableDestinations: Destination.allCases.filter { available.contains($0) }, telegram: telegramInfo)
    }

    /// Applies at once; jobs already running keep the agent they started with.
    public func updateAgents(_ settings: AgentSettings) throws {
        let turnedOn = settings.localModels && !agentSettings.localModels
        let bridgeChanged = settings.bridge != agentSettings.bridge || settings.bridgePort != agentSettings.bridgePort
        agentSettings = settings
        try settings.save()
        if bridgeChanged { startBridge() }
        Task {
            await memory.setLocalModels(settings.localModels)
            if turnedOn { await warmUp() }
        }
    }

    /// Saves the token Claude logs in with in the sandbox (nil removes it).
    public func setClaudeToken(_ token: String?) throws {
        try SecretStore.setClaudeToken(token)
    }

    public func sandboxStatus() async -> SandboxStatus {
        await Sandbox.status(claudeToken: SecretStore.claudeToken() != nil, bridgePort: bridge.port, bridgeProblem: bridgeProblem)
    }

    /// Opens the bridge on the port in Settings, or closes it when it is turned off.
    public func startBridge() {
        bridgeProblem = nil
        guard agentSettings.bridge else { return bridge.stop() }
        do {
            try bridge.start(port: agentSettings.bridgePort)
            Log.info("sandbox bridge listening on 127.0.0.1:\(agentSettings.bridgePort)")
        } catch {
            bridgeProblem = error.localizedDescription
            Log.warn(error.localizedDescription)
        }
    }

    /// The agents a sandboxed job can use: every one. The CLIs run in the container, the models that run
    /// no commands stay as they are; Claude (and the conductor, which is Claude) needs its own token there.
    var sandboxAgents: Set<Destination> {
        var agents: Set<Destination> = [.codex, .agy, .local, .heavy, .openrouter]
        if SecretStore.claudeToken() != nil { agents.formUnion([.claude, .conductor]) }
        return agents
    }

    static func sandboxRefusal(_ destination: Destination) -> String {
        switch destination {
        case .claude, .conductor:
            "This job runs in Docker, where Claude needs a login of its own: run `claude setup-token` in Terminal "
                + "and paste the token in Settings, under Sandbox."
        default:
            "\(destination.rawValue) cannot run in Docker, where this job runs."
        }
    }

    static func sandboxInstructions(_ folders: [String]) -> String {
        "You run inside a Linux container (Docker) on the user's Mac, for safety. You see "
            + folders.joined(separator: " and ")
            + " and nothing else of the Mac: no other folders, apps or Keychain. Work within them. "
            + "Terminals (open_terminal) would run on the Mac, so they are not available here: run commands yourself."
    }

    /// The container for one run: the job's folders read and write, pasted files read only, and the
    /// agents' own homes so sessions resume.
    private func sandboxRun(job: Job, workdir: URL, run: String) throws -> SandboxRun {
        // Git needs the whole repository, not only the folder inside it.
        let folder = Paths.gitRoot(of: workdir)?.path ?? workdir.path
        var mounts = [SandboxRun.Mount(folder)]
        let own = Paths.jobFolder(job.id)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        if !own.path.hasPrefix(folder + "/"), own.path != folder { mounts.append(SandboxRun.Mount(own.path)) }
        let pasted = Paths.base.appending(path: "attachments").path
        if FileManager.default.fileExists(atPath: pasted) { mounts.append(SandboxRun.Mount(pasted, readOnly: true)) }
        mounts += try Sandbox.agentHomes()
        var environment: [String: String] = [:]
        if let token = SecretStore.claudeToken() { environment["CLAUDE_CODE_OAUTH_TOKEN"] = token }
        return SandboxRun(name: "katus-\(run)", image: Sandbox.image, workdir: workdir.path, mounts: mounts,
                          environment: environment)
    }

    /// Saves the OpenRouter key (nil removes it) and swaps the client without a restart.
    public func setOpenRouterKey(_ key: String?) throws {
        try SecretStore.setOpenRouterKey(key)
        openRouterKey = SystemEnv.openRouterKey()
        agents[.openrouter] = Self.openRouterAgent(url: openRouterURL, key: openRouterKey, model: config.models.openrouter)
    }

    /// Loads the gatekeeper so the first request does not pay the model load, then starts indexing memory.
    public func warmUp() async {
        if available.contains(.agy), let katus = katusBinary {
            await AgyAgent.registerKatus(agy: config.binaryPath(config.agy), katus: katus)
        }
        await memory.setLocalModels(localModelsOn)
        if localModelsOn {
            _ = try? await omlx.complete(model: config.models.gatekeeper,
                                         messages: [ChatMessage(role: "user", content: "ok")], maxTokens: 1, timeout: 120)
        }
        await memory.start()
    }

    /// Tidies up after an engine that stopped mid-turn: the jobs it left running say so in their
    /// timeline, and worktrees of delegated agents that never finished are removed.
    public func recover(interrupted: [String]) async {
        for jobID in interrupted {
            await record(Event(jobID: jobID, kind: .warning, text: "The engine restarted while this job was running, so it stopped."))
            await record(Event(jobID: jobID, kind: .status, text: JobStatus.failed.rawValue))
        }
        let parents = ((try? store.jobsWithWorktree()) ?? []).compactMap(\.worktree)
        let swept = await worktrees.sweepChildren(of: parents)
        if swept > 0 { Log.info("removed \(swept) worktree(s) delegated agents left behind") }
    }

    /// Stops the work in progress before the engine exits (launchd sends SIGTERM on logout and when
    /// the engine is reinstalled): the turns end as cancelled, and the agents and terminals stop with
    /// everything they started, so nothing keeps working without its guard.
    public func shutdown(grace: Duration = .seconds(3)) async {
        telegramTask?.cancel()
        for task in runs.values { task.cancel() }
        for task in delegationTasks.values { task.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now + grace
        while !runs.isEmpty, clock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        ProcessTree.stopAll(grace: 2)
    }

    static let memoryInstructions = """
    Long-term memory: the katus tools reach the user's notes (their Obsidian vault), what agents learned before, \
    and summaries of earlier jobs. Call memory_search before assuming facts about the user, their projects or earlier work, \
    and memory_read to open a result. When the user asks you to remember something, or states a lasting preference \
    or decision, save it with memory_write (about_user true for facts about them, false for knowledge about tools and projects). \
    job_context returns this job's summary and recent_jobs lists earlier jobs. When the user asks for something \
    to happen on its own at set times (every morning, every few hours), set it up with schedule_create; \
    schedule_list and schedule_delete manage what is set up.
    """

    /// For OpenRouter's free models, which the user's personal notes never reach.
    static let impersonalMemoryInstructions = """
    Long-term memory: the katus tools reach what agents learned before and summaries of earlier jobs; the user's \
    personal notes are not open to you. Call memory_search before assuming facts about earlier work, and memory_read \
    to open a result. job_context returns this job's summary and recent_jobs lists earlier jobs. When the user asks \
    for something to happen on its own at set times, set it up with schedule_create; schedule_list and \
    schedule_delete manage what is set up.
    """

    static let isolatedMemoryInstructions = """
    This job runs in an isolated folder (work). Long-term memory is off here, both ways: memory_search, memory_read \
    and memory_write return nothing or refuse, recent_jobs only lists jobs from isolated folders, and nothing from \
    this job is remembered. Do not look for facts about the user elsewhere. job_context returns this job's summary. \
    schedule_create, schedule_list and schedule_delete work as usual.
    """

    /// The executable that serves the memory tools (`katus mcp`).
    private nonisolated var katusBinary: String? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path
    }

    private nonisolated func memoryInstructions(for job: Job) -> String {
        memory.isolates(job) ? Self.isolatedMemoryInstructions : Self.memoryInstructions
    }

    // MARK: Public API

    public func submit(_ submission: Submission) async throws -> Job {
        try submitNow(submission)
    }

    private func submitNow(_ submission: Submission) throws -> Job {
        guard runs[submission.jobID] == nil else { throw KatusError("job \(submission.jobID) is still running") }
        var job: Job
        if submission.isNew {
            let project = try submission.projectID.flatMap { try store.project($0) }
            job = Job(id: submission.jobID, title: submission.title ?? Job.placeholderTitle(Rules.analyze(submission.text).text),
                      isPrivate: submission.isPrivate, cwd: submission.cwd, projectID: project?.id)
            job.scheduleID = submission.scheduleID
            if submission.sandboxed { job.sandboxed = true }
            if submission.setsEffort { job.effort = submission.effort }
        } else {
            guard let existing = try store.job(submission.jobID) else { throw KatusError("job \(submission.jobID) not found") }
            job = existing
            job.status = .running
            job.isPrivate = job.isPrivate || submission.isPrivate
            // A job keeps the folder it started in: its sessions and worktree belong to it.
            if job.cwd == nil, let cwd = submission.cwd { job.cwd = cwd }
            if submission.setsEffort { job.effort = submission.effort }
            job.updatedAt = .now
        }
        job.applyAgentChoice(destination: submission.destination, setsDestination: submission.setsDestination == true,
                             text: submission.text)
        let inputEvent = try store.saveSubmission(job, telegram: submission.telegramInputs, text: submission.text,
                                                  attachments: submission.attachments)
        // The run is taken before anything suspends, so a second submit for the job is refused.
        let snapshot = job
        runs[job.id] = Task {
            await self.record(Event(jobID: snapshot.id, kind: .status, text: JobStatus.running.rawValue))
            if let inputEvent { await self.hub.publish(inputEvent) }
            await self.runTurn(snapshot, submission)
        }
        return job
    }

    public func isRunning(_ jobID: String) -> Bool { runs[jobID] != nil }

    /// The main agent can send an explicitly exported file only to this channel's configured owner.
    public func sendTelegramFile(path: String, caption: String, jobID: String, run: String) throws -> String {
        guard telegramInfo.settings.enabled, let channel = try store.telegramChannel(for: jobID),
              channel.botID == telegramInfo.settings.botID, channel.accountID == telegramInfo.settings.accountID,
              mainRuns[jobID] == run, try store.job(jobID)?.deletedAt == nil else {
            throw KatusError("File delivery is available only to the active main agent of the enabled Telegram conversation.")
        }
        let staged = try TelegramFiles.stage(URL(fileURLWithPath: path), exports: TelegramFiles.exports(jobID: jobID),
                                            outbox: Paths.base.appending(path: "telegram-outbox"))
        do { try store.enqueueTelegramFile(staged, caption: caption, botID: channel.botID) }
        catch { TelegramFiles.removeStaged(staged); throw error }
        return "File queued for delivery to the owner of this Telegram conversation: \(staged.lastPathComponent)."
    }

    @discardableResult
    public func setDestination(_ destination: Destination?, jobID: String) throws -> Job {
        guard var job = try store.job(jobID) else { throw KatusError("job not found") }
        job.preferredDestination = destination
        try store.save(job)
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
        for delegation in delegations.values where delegation.jobID == jobID { delegationTasks[delegation.id]?.cancel() }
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
        var text = submission.text
        if let attachments = submission.attachments, !attachments.isEmpty {
            text += "\n\n" + attachments.map { "Attached: \($0)" }.joined(separator: "\n")
        }
        var analysis = Rules.analyze(text)
        if let forced = analysis.forced ?? submission.destination ?? start.preferredDestination { analysis.forced = forced }
        let jobID = start.id
        let isPrivate = start.isPrivate || analysis.isPrivate
        if isPrivate != start.isPrivate { update(jobID) { $0.isPrivate = true } }
        if submission.telegramInputs == nil {
            await record(Event(jobID: jobID, kind: .input, text: analysis.text,
                               data: .object(["tokens": .number(Double(analysis.tokens))])))
        }

        let continuing = submission.isNew ? nil : start
        let corrections = (try? store.corrections()) ?? []
        // Attached files are opened by the agent itself, which only the CLI agents can do.
        let attached = submission.attachments?.isEmpty == false
        let pool = start.isSandboxed ? available.intersection(sandboxAgents) : available
        let openers = pool.filter(\.isCLI)
        let route = await router.route(analysis, privateJob: isPrivate, continuing: continuing, corrections: corrections,
                                       available: attached && !isPrivate && !openers.isEmpty ? openers : pool,
                                       gatekeeperModel: agentSettings.activeGatekeeper,
                                       gemmaAllowed: localModelsOn)
        if attached, !route.destination.isCLI {
            await record(Event(jobID: jobID, kind: .warning, destination: route.destination,
                               text: "\(route.destination.rawValue) cannot open attached files; it only gets their paths"))
        }
        if submission.isNew, submission.title == nil, let title = route.title, !title.isEmpty { update(jobID) { $0.title = title } }
        await recordDecision(jobID: jobID, input: analysis.text, route: route)

        var status = JobStatus.done
        var reply = ""
        var handledBy = route.destination
        do {
            guard !isPrivate || !route.destination.isCloud else {
                throw KatusError("This conversation is private. Enable a local conversation agent in Settings to continue.")
            }
            guard pool.contains(route.destination) else {
                throw KatusError("No enabled agent can answer this request. Enable a conversation agent in Settings.")
            }
            if route.destination.isCLI { try await prepareWorktree(jobID) }
            // A job the conductor led keeps its conductor when Claude would take the next turn anyway.
            let orchestrated = route.destination == .conductor
                || (route.destination == .claude && analysis.forced == nil && continuing != nil && wasOrchestrated(jobID))
            var spec = RunSpec(destination: orchestrated ? .claude : route.destination, prompt: analysis.text,
                               continuing: !submission.isNew)
            if orchestrated {
                spec.role = .conductor
                spec.model = config.models.conductor
            }
            spec.reasoning = start.effort
            let outcome = try await runAgent(spec, jobID: jobID)
            reply = outcome.reply
            handledBy = outcome.destination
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
        await Task {
            await self.finishDelegations(jobID)
            await self.settleWorktree(jobID)
        }.value
        update(jobID) {
            $0.status = status
            if status == .done { $0.lastDestination = handledBy }
        }
        runs[jobID] = nil
        await record(Event(jobID: jobID, kind: .status, text: status.rawValue))
        let request = analysis.text
        Task {
            if status == .done {
                await self.noteQuestion(in: reply, jobID: jobID, destination: handledBy)
                await self.refreshCapsule(jobID: jobID, request: request, reply: reply, destination: handledBy)
            }
            await self.archive(jobID)
        }
    }

    private func wasOrchestrated(_ jobID: String) -> Bool {
        ((try? store.events(of: jobID, kind: .run)) ?? []).contains { $0.data?["role"]?.string == RunRole.conductor.rawValue }
    }

    /// A reply that ends by asking the user something (skills often do) waits on them like a question:
    /// the app flags the job and the user can answer from a notification.
    private func noteQuestion(in reply: String, jobID: String, destination: Destination) async {
        let tail = String(reply.trimmingCharacters(in: .whitespacesAndNewlines).suffix(700))
        guard tail.contains("?"), await ReplyQuestion.asksTheUser(tail, usingApple: agentSettings.appleConversations) else { return }
        await record(Event(jobID: jobID, kind: .question, destination: destination, text: ReplyQuestion.question(in: tail),
                           data: .object(["state": .string("reply")])))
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
        guard agentSettings.appleConversations else { return nil }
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

    /// How one agent run is set up.
    struct RunSpec: Sendable {
        var destination: Destination
        var prompt: String
        var continuing = false
        var resume: String?
        var model: String?
        var effort: Effort?
        /// The job's effort, set by the user; the delegated runs' `effort` is the conductor's choice.
        var reasoning: ReasoningEffort?
        var allowFallback = true
        /// A run whose conversation outgrows the agent's context is compacted and tried again, once.
        var compactsOnOverflow = true
        var parent: String?
        var role: RunRole = .agent
        var id = Job.newID()
        var title: String?
        /// Delegated runs work in their own folder and keep their session off the job's.
        var workdir: URL?
        var delegated = false
        /// The run's processes, to wait for them once it is over (a retry adds its own).
        var lifetime = AgentLifetime()
    }

    struct RunOutcome: Sendable {
        var reply: String
        var destination: Destination
        var session: String?
    }

    private func runAgent(_ spec: RunSpec, jobID: String) async throws -> RunOutcome {
        var spec = spec
        if spec.destination == .local, spec.effort == .high { spec.destination = .heavy }
        let destination = spec.destination
        guard let agent = agent(for: destination), let job = try store.job(jobID) else {
            throw KatusError("no agent for \(destination.rawValue)")
        }
        let session = spec.resume ?? (spec.continuing && !spec.delegated ? (try? store.session(jobID: jobID, destination: destination)) ?? nil : nil)
        let lightweight = !destination.isCLI && Rules.isSmallTalk(spec.prompt)
        var system = config.profile
        if try store.telegramChannel(for: jobID) != nil {
            let exports = TelegramFiles.exports(jobID: jobID)
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
            system += "\n\nThis conversation is on Telegram. Incoming files are listed as Attached paths; open them to inspect their contents. "
                + "Voice/audio messages may include a transcript. To send a file back, save it inside \(exports.path) "
                + "and call telegram_send_file with its absolute path and optional caption. Do not merely print a local path. "
                + "Only the main agent can send files. Delivery goes only to the configured owner. Maximum upload: 50 MB per file."
        }
        var history: [ChatMessage] = []
        if spec.continuing && session == nil && !spec.delegated && !lightweight {
            // Another agent had this job, or it was compacted: hand over the summary and the capsule
            // (and recent turns for chat models).
            if let summary = (try? store.lastEvent(of: jobID, kind: .compact))??.text {
                system += "\n\nSummary of this job's conversation so far (it was compacted):\n" + summary
            }
            if let capsule = job.capsule { system += "\n\nContext of this job so far:\n" + capsule }
            if !destination.isCLI {
                for turn in ((try? store.turns(of: jobID)) ?? []).suffix(3) {
                    history.append(ChatMessage(role: "user", content: CapsuleWriter.clip(turn.input, 6000)))
                    history.append(ChatMessage(role: "assistant", content: CapsuleWriter.clip(turn.reply, 6000)))
                }
            }
        }
        let sandboxed = job.isSandboxed && destination.isCLI
        if sandboxed {
            guard sandboxAgents.contains(destination) else { throw KatusError(Self.sandboxRefusal(destination)) }
            let run = spec.id
            try await Sandbox.prepare {
                await self.record(Event(jobID: jobID, kind: .warning, destination: destination,
                                        text: "Building the sandbox image; the first time takes a few minutes",
                                        data: .object(["run": .string(run)])))
            }
        }
        // Every agent gets the katus tools. The CLIs reach them through `katus mcp`: Claude and Codex per run,
        // agy through its own MCP config, with the run in its environment. In the sandbox they come over
        // the bridge, and only while this run lasts. The models that call functions themselves (oMLX,
        // OpenRouter, Apple Intelligence) get them run in the engine; OpenRouter without the personal notes.
        // The conductor also gets the tools to delegate and open terminals.
        var tools: KatusTools?
        var toolbox: KatusToolbox?
        var bridgeToken: String?
        if !lightweight, let binary = katusBinary {
            if destination == .claude || destination == .codex || destination == .agy {
                if !sandboxed {
                    tools = KatusTools(binary: binary, jobID: jobID, run: spec.id, orchestrator: spec.role == .conductor)
                    system += "\n\n" + memoryInstructions(for: job)
                } else if agentSettings.bridge, bridge.port > 0 {
                    let token = bridge.register(job: jobID, run: spec.id, orchestrator: spec.role == .conductor)
                    bridgeToken = token
                    tools = KatusTools(binary: binary, jobID: jobID, run: spec.id, orchestrator: spec.role == .conductor,
                                       bridge: .init(endpoint: "host.docker.internal:\(bridge.port)", token: token))
                    system += "\n\n" + memoryInstructions(for: job)
                }
            } else {
                toolbox = KatusToolbox(jobID: jobID, run: spec.id, personal: destination != .openrouter)
                system += "\n\n" + (destination == .openrouter && !memory.isolates(job)
                                       ? Self.impersonalMemoryInstructions : memoryInstructions(for: job))
            }
        }
        defer { if let bridgeToken { bridge.withdraw(bridgeToken) } }
        if spec.role == .conductor { system += "\n\n" + Self.orchestratorInstructions(available: available) }
        if destination.isCLI, let worktree = spec.delegated ? delegationWorktrees[spec.id] : job.worktree {
            system += "\n\n" + Self.worktreeInstructions(worktree, delegated: spec.delegated)
        }
        let model = spec.model ?? Self.model(for: destination, effort: spec.effort) ?? config.model(for: destination)
        let run = spec.id
        let review: ToolReviewer = { call in await self.review(call, jobID: jobID, destination: destination, run: run) }
        let ask: QuestionAsker = { items in await self.askUser(jobID: jobID, destination: destination, items: items, run: run) }
        let inbox = AgentInbox()
        inboxes[run] = inbox
        runAgents[run] = destination
        if !spec.delegated { mainRuns[jobID] = run }
        defer {
            inboxes[run] = nil
            runAgents[run] = nil
            if mainRuns[jobID] == run { mainRuns[jobID] = nil }
        }
        let workdir = try spec.workdir ?? workingDirectory(job)
        var request = AgentRequest(prompt: spec.prompt, system: system, cwd: workdir,
                                   session: session, model: model, history: history, tools: tools,
                                   review: review, ask: ask, inbox: inbox,
                                   effort: spec.reasoning ?? spec.effort.flatMap { ReasoningEffort(rawValue: $0.rawValue) },
                                   lifetime: spec.lifetime)
        request.toolbox = toolbox
        if sandboxed {
            let container = try sandboxRun(job: job, workdir: workdir, run: spec.id)
            request.sandbox = container
            request.system = (request.system ?? "") + "\n\n" + Self.sandboxInstructions(container.mounts.filter { !$0.readOnly && !$0.target.hasPrefix(Sandbox.home) }.map(\.path))
        }
        let prepared = request
        let ended: Result<AgentResult, Error>
        let current = spec
        do {
            ended = .success(try await tracked(current, model: model, jobID: jobID) {
                try await gated(destination, delegated: current.delegated, lifetime: current.lifetime) {
                    try await self.watched(current, jobID: jobID) {
                        try await self.consume(agent.run(prepared), jobID: jobID, destination: destination, run: run,
                                               delegated: current.delegated)
                    }
                }
            })
        } catch {
            ended = .failure(error)
        }
        // Whatever the run still asked the user is moot once it is over.
        await closeRequests(of: run)
        switch ended {
        case .success(let result):
            return RunOutcome(reply: result.reply, destination: destination, session: result.session)
        case .failure(let error as AgentError) where error.rateLimited && spec.allowFallback && !Task.isCancelled:
            guard let (next, nextModel) = fallback(for: destination), !job.isSandboxed || sandboxAgents.contains(next) else {
                throw error
            }
            await record(Event(jobID: jobID, kind: .warning, destination: destination,
                               text: "\(destination.rawValue) hit a rate limit, retrying on \(next.rawValue)",
                               data: .object(["run": .string(run)])))
            var retry = spec
            retry.destination = next
            retry.model = nextModel
            retry.allowFallback = false
            retry.parent = run
            retry.role = .retry
            retry.id = Job.newID()
            retry.resume = nil
            return try await runAgent(retry, jobID: jobID)
        case .failure(let error as AgentError)
            where error.contextOverflow && spec.compactsOnOverflow && !spec.delegated && !Task.isCancelled:
            await record(Event(jobID: jobID, kind: .warning, destination: destination,
                               text: "\(destination.rawValue) ran out of context; compacting the conversation and trying again",
                               data: .object(["run": .string(run)])))
            do {
                _ = try await fold(job, focus: nil, automatic: true)
            } catch {
                Log.warn("compacting job \(jobID) after a context overflow failed: \(error.localizedDescription)")
                throw error
            }
            var retry = spec
            retry.prompt = Self.afterOverflow(spec.prompt)
            retry.continuing = true
            retry.compactsOnOverflow = false
            retry.parent = run
            retry.id = Job.newID()
            retry.resume = nil
            return try await runAgent(retry, jobID: jobID)
        case .failure(let error):
            throw error
        }
    }

    /// The request again, for a fresh session that starts from the summary of what was done so far.
    static func afterOverflow(_ prompt: String) -> String {
        """
        Your previous attempt at this request ran out of context, so the conversation was compacted: its summary, \
        including the work already done on this request, is in your instructions. Carry on from where it stopped \
        without redoing finished work.

        \(prompt)
        """
    }

    /// Runs a CLI agent's turn next to a watchdog. An agent that prints nothing for `agentIdleMinutes`,
    /// while it waits neither on the user nor on its subtasks, is stuck: it would hold its slot and its
    /// job until someone noticed. The watchdog stops it, and the turn fails saying why.
    private func watched<T: Sendable>(_ spec: RunSpec, jobID: String,
                                      _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        guard spec.destination.isCLI, config.agentIdleMinutes > 0 else { return try await body() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await self.watch(spec, jobID: jobID)
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    private func watch(_ spec: RunSpec, jobID: String) async throws {
        let minutes = config.agentIdleMinutes
        let lifetime = spec.lifetime
        lifetime.touch()
        while true {
            try await Task.sleep(for: .seconds(15))
            // Waiting counts as alive, and the agent gets a whole window again once the wait is over.
            if await isWaiting(run: spec.id, role: spec.role, jobID: jobID) {
                lifetime.touch()
                continue
            }
            if lifetime.silence > .seconds(minutes * 60) {
                let span = minutes == 1 ? "1 minute" : "\(minutes) minutes"
                Log.warn("\(spec.destination.rawValue) run \(spec.id) of job \(jobID) was silent for \(span); stopping it")
                throw AgentError(message: "\(spec.destination.rawValue) printed nothing for \(span) while it waited on nothing, "
                    + "so Katus stopped it.")
            }
        }
    }

    private func isWaiting(run: String, role: RunRole, jobID: String) async -> Bool {
        if await approvals.isWaiting(run: run) { return true }
        if await questions.isWaiting(run: run) { return true }
        return role == .conductor && (waitingConductors[jobID] ?? 0) > 0
    }

    /// Expires the approvals and questions an agent run left open, so no card waits on a run that ended.
    private func closeRequests(of run: String) async {
        for approval in await approvals.expireAll(run: run, with: .expired) {
            await recordApproval(approval, state: ApprovalAnswer.expired.rawValue)
        }
        for question in await questions.expireAll(run: run, with: nil) {
            await recordQuestion(question, answers: nil)
        }
    }

    /// The model inside an agent that fits the effort; nil keeps the configured one.
    static func model(for destination: Destination, effort: Effort?) -> String? {
        guard destination == .claude, let effort else { return nil }
        return switch effort {
        case .low: "haiku"
        case .medium: "sonnet"
        case .high: "opus"
        }
    }

    /// Records when an agent run starts and ends, so the Desk can draw it.
    private func tracked<T: Sendable>(_ spec: RunSpec, model: String?, jobID: String,
                                      _ body: () async throws -> T) async throws -> T {
        var data: [String: JSONValue] = ["run": .string(spec.id), "role": .string(spec.role.rawValue)]
        if let parent = spec.parent { data["parent"] = .string(parent) }
        if let model { data["model"] = .string(model) }
        if let title = spec.title { data["title"] = .string(title) }
        if let effort = spec.effort { data["effort"] = .string(effort.rawValue) }
        func mark(_ state: String) async {
            data["state"] = .string(state)
            await record(Event(jobID: jobID, kind: .run, destination: spec.destination, data: .object(data)))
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

    /// Runs a CLI agent in one of the limited slots. The slot is freed once the agent's processes are
    /// gone, not when the run returns: a stopped CLI winds down for a few seconds after that.
    private func gated<T: Sendable>(_ destination: Destination, delegated: Bool, lifetime: AgentLifetime,
                                    _ body: () async throws -> T) async throws -> T {
        guard destination.isCLI else { return try await body() }
        let slots = delegated ? delegateLimiter : limiter
        try await slots.acquire()
        defer {
            Task {
                await lifetime.ended()
                await slots.release()
            }
        }
        return try await body()
    }

    private struct AgentResult: Sendable {
        var reply: String
        var structured: JSONValue?
        var session: String?
    }

    /// Every event carries its run, so the app can tell apart agents working on one job in parallel.
    private func consume(
        _ stream: AsyncThrowingStream<AgentEvent, Error>,
        jobID: String,
        destination: Destination,
        run: String,
        delegated: Bool
    ) async throws -> AgentResult {
        var result: AgentResult?
        var session: String?
        func tagged(_ extra: [String: JSONValue] = [:]) -> JSONValue {
            .object(extra.merging(["run": .string(run)]) { $1 })
        }
        for try await event in stream {
            switch event {
            case .session(let id):
                session = id
                // A delegated agent's session stays with its run, so it never replaces the job's own.
                if !delegated { try? store.saveSession(jobID: jobID, destination: destination, session: id) }
                await record(Event(jobID: jobID, kind: .session, destination: destination, text: id, data: tagged()))
            case .text(let text):
                // Streamed deltas are live-only; the final reply is what gets stored.
                await hub.publish(Event(jobID: jobID, kind: .text, destination: destination, text: text, data: tagged()))
            case .tool(let name, let detail):
                await record(Event(jobID: jobID, kind: .tool, destination: destination, text: name,
                                   data: tagged(["detail": .string(detail)])))
            case .toolDone:
                await hub.publish(Event(jobID: jobID, kind: .progress, destination: destination, text: "toolDone", data: tagged()))
            case .usage(let input, let output, let cost):
                var data: [String: JSONValue] = ["input": .number(Double(input)), "output": .number(Double(output))]
                if let cost { data["costUSD"] = .number(cost) }
                await record(Event(jobID: jobID, kind: .usage, destination: destination, data: tagged(data)))
            case .warning(let text):
                await record(Event(jobID: jobID, kind: .warning, destination: destination, text: text, data: tagged()))
            case .done(let reply, let structured):
                result = AgentResult(reply: reply, structured: structured)
                // Kept as soon as it comes: a run steered afterwards answers again, and a process slow
                // to exit (or stopped then) must not keep the answer out of the timeline.
                await record(Event(jobID: jobID, kind: .reply, destination: destination, text: reply,
                                   data: tagged(delegated ? ["delegated": .bool(true)] : [:])))
            }
        }
        try Task.checkCancellation()
        guard var result else { throw AgentError(message: "\(destination.rawValue) ended without a reply") }
        result.session = session
        return result
    }

    // MARK: Orchestration

    static func orchestratorInstructions(available: Set<Destination>) -> String {
        let guide: [(Destination, String)] = [
            (.codex, "code changes, bug fixes, refactors and tests in the repository"),
            (.claude, "writing, analysis, planning, documentation, Notion and Obsidian"),
            (.agy, "web research, current information, long documents, images"),
            (.local, "quick text work on this Mac (summaries, extraction); effort high uses the larger local model"),
            (.openrouter, "general knowledge with no personal data"),
        ]
        let agents = guide.filter { available.contains($0.0) }.map { "- \($0.0.rawValue): \($0.1)" }.joined(separator: "\n")
        return """
        You lead this job and can hand parts of it to other agents with the katus tools. Do quick work and anything \
        that needs judgment across the whole job yourself. Delegate well-defined subtasks to the agent that fits best, \
        several at once when they do not depend on each other:
        \(agents)
        Leave agent out of delegate to let Katus choose. Effort picks the model: low for simple, mechanical work; \
        high for hard problems. A delegated agent does not see this conversation, so each task must be complete and \
        self-contained. Code agents work in their own copy of the repository, branched from your last commit: commit \
        what they need first, and when one finishes merge its branch into your worktree (git merge <branch>), \
        resolving conflicts. Use wait_for to collect results and message_agent to correct an agent while it works. \
        Long-running commands (dev servers, watchers) go in open_terminal; check them with read_terminal. When the \
        work is done, reply to the user with the outcome.
        """
    }

    /// Routes a subtask the conductor did not assign: same gatekeeper, minus the conductor itself.
    private func pickAgent(for task: String, job: Job) async -> Destination {
        let pool = job.isSandboxed ? available.intersection(sandboxAgents) : available
        let route = await router.route(Rules.analyze(task), privateJob: job.isPrivate, continuing: nil,
                                       corrections: (try? store.corrections()) ?? [],
                                       available: pool.subtracting([.conductor]),
                                       gatekeeperModel: agentSettings.activeGatekeeper, gemmaAllowed: localModelsOn)
        return route.destination == .conductor ? .claude : route.destination
    }

    /// Starts a subtask on another agent and returns at once; `waitForDelegations` collects it.
    public func delegate(jobID: String, task: String, agent: Destination?, effort: Effort?, title: String?,
                         parent: String?) async throws -> Delegation {
        guard runs[jobID] != nil, let job = try store.job(jobID) else { throw KatusError("The job is not running.") }
        var destination: Destination
        if let agent { destination = agent } else { destination = await pickAgent(for: task, job: job) }
        if destination == .conductor { destination = .claude }
        guard available.contains(destination) else { throw KatusError("\(destination.rawValue) is turned off in Katus.") }
        if job.isPrivate && destination.isCloud {
            throw KatusError("This job is private: only local and heavy may take its subtasks.")
        }
        let id = Job.newID()
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? Job.placeholderTitle(task)
        var delegation = Delegation(id: id, jobID: jobID, title: name, task: task, destination: destination,
                                    model: Self.model(for: destination, effort: effort) ?? config.model(for: destination),
                                    effort: effort, state: .running, startedAt: .now)
        var workdir: URL?
        if destination.isCLI {
            if let parentTree = job.worktree {
                let child = try await worktrees.prepareChild(of: parentTree, runID: id, title: name)
                // The turn may have ended while git worked; a subtask started now would outlive it.
                guard runs[jobID] != nil else {
                    await worktrees.removeChild(child)
                    throw KatusError("The job is not running.")
                }
                delegationWorktrees[id] = child
                delegation.branch = child.branch
                workdir = child.directory
            } else {
                workdir = try workingDirectory(job)
            }
        }
        guard runs[jobID] != nil else { throw KatusError("The job is not running.") }
        delegations[id] = delegation
        let spec = RunSpec(destination: destination, prompt: task, effort: effort, parent: parent ?? mainRuns[jobID],
                           role: .delegate, id: id, title: name, workdir: workdir, delegated: true)
        delegationTasks[id] = Task { await self.runDelegation(spec, jobID: jobID) }
        return delegation
    }

    private func runDelegation(_ spec: RunSpec, jobID: String) async {
        var state = Delegation.State.done
        var reply: String?
        var failure: String?
        do {
            let outcome = try await runAgent(spec, jobID: jobID)
            reply = outcome.reply
            if let session = outcome.session { delegationSessions[spec.id] = session }
        } catch {
            state = Task.isCancelled || error is CancellationError ? .cancelled : .failed
            failure = error.localizedDescription
        }
        // Commit what it changed, so the conductor can merge the branch, once the agent is gone (so
        // nothing lands after the commit) and outside this task: a stopped subtask keeps its work too.
        if let child = delegationWorktrees[spec.id] {
            await spec.lifetime.ended()
            let worktrees = worktrees
            let summary = await Task {
                _ = try? await worktrees.commitAll(child, message: spec.title ?? "Katus subtask")
                return (try? await worktrees.changes(child)).flatMap { $0.isEmpty ? nil : $0.summary }
            }.value
            if let summary { delegations[spec.id]?.changes = summary }
        }
        delegations[spec.id]?.state = state
        delegations[spec.id]?.reply = reply
        delegations[spec.id]?.error = failure
        delegations[spec.id]?.endedAt = .now
        delegationTasks[spec.id] = nil
    }

    /// Waits until the given delegations (all of the job's, when empty) finish or the time runs out.
    public func waitForDelegations(jobID: String, ids: [String], timeout: Int) async -> [Delegation] {
        waitingConductors[jobID, default: 0] += 1
        defer {
            waitingConductors[jobID, default: 1] -= 1
            if waitingConductors[jobID] == 0 { waitingConductors[jobID] = nil }
        }
        let deadline = Date.now.addingTimeInterval(TimeInterval(max(1, timeout)))
        func selected() -> [Delegation] {
            let mine = delegations.values.filter { $0.jobID == jobID }
            return (ids.isEmpty ? mine : mine.filter { ids.contains($0.id) }).sorted { $0.startedAt < $1.startedAt }
        }
        while Date.now < deadline, selected().contains(where: { $0.state == .running }) {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { break }
        }
        return selected()
    }

    public func delegations(of jobID: String) -> [Delegation] {
        delegations.values.filter { $0.jobID == jobID }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Steers a delegated agent at work, or gives a finished one a follow-up in the same session.
    public func message(delegation id: String, text: String, attachments: [String]? = nil) async throws {
        var final = text
        if let attachments = attachments, !attachments.isEmpty {
            final += "\n\n" + attachments.map { "Attached: \($0)" }.joined(separator: "\n")
        }
        guard let delegation = delegations[id] else { throw KatusError("No agent \(id) in this job.") }
        if delegation.state == .running {
            guard await inboxes[id]?.post(final) == true else { throw KatusError("Agent \(id) cannot take messages right now.") }
            await record(Event(jobID: delegation.jobID, kind: .steer, destination: delegation.destination, text: final,
                               data: .object(["run": .string(id)])))
            return
        }
        guard runs[delegation.jobID] != nil else { throw KatusError("The job is not running.") }
        delegations[id]?.state = .running
        delegations[id]?.reply = nil
        delegations[id]?.error = nil
        let spec = RunSpec(destination: delegation.destination, prompt: final, resume: delegationSessions[id],
                           effort: delegation.effort, parent: mainRuns[delegation.jobID], role: .delegate, id: id,
                           title: delegation.title, workdir: delegationWorktrees[id]?.directory ?? jobFolder(delegation.jobID),
                           delegated: true)
        delegationTasks[id] = Task { await self.runDelegation(spec, jobID: delegation.jobID) }
        // A follow-up is a message to the agent too, shown like one (once the run is taken, so a second
        // message meanwhile steers it instead of starting another).
        await record(Event(jobID: delegation.jobID, kind: .steer, destination: delegation.destination, text: final,
                           data: .object(["run": .string(id)])))
    }

    public func stop(delegation id: String) {
        delegationTasks[id]?.cancel()
    }

    /// Ends the job's delegations when its turn is over: stops those still running and removes
    /// their worktrees (a branch nobody merged is kept).
    private func finishDelegations(_ jobID: String) async {
        let mine = delegations.values.filter { $0.jobID == jobID }.map(\.id)
        for id in mine {
            if let task = delegationTasks[id] {
                task.cancel()
                await task.value
            }
            if let child = delegationWorktrees.removeValue(forKey: id) { await worktrees.removeChild(child) }
        }
    }

    // MARK: Terminals

    /// Opens a pseudo terminal in the job's folder. Its output streams to the app live; opening and
    /// exiting are stored, so the job shows its terminals after a restart of the app.
    /// An empty command opens an interactive shell; `size` starts it at its tile's size.
    public func openTerminal(jobID: String, command: String, title: String?, kind: TerminalKind = .shell,
                             destination: Destination? = nil, cwd: URL? = nil,
                             size: (cols: Int, rows: Int)? = nil, byAgent: Bool = false) async throws -> TerminalInfo {
        guard let job = try store.job(jobID) else { throw KatusError("job \(jobID) not found") }
        // A terminal runs on the Mac: an agent in the sandbox would reach out of it.
        if byAgent, job.isSandboxed {
            throw KatusError("This job runs in Docker, and terminals run on the Mac, so agents here cannot open them. Run the command yourself.")
        }
        let folder = try cwd ?? workingDirectory(job)
        let fallbackTitle = command.isEmpty ? "Shell" : command
        let info = TerminalInfo(id: Job.newID(), jobID: jobID, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle,
                                command: command, cwd: folder.path, kind: kind, destination: destination,
                                running: true, exitCode: nil, startedAt: .now)
        // Output events go out in order through one stream per terminal.
        let (stream, sink) = AsyncStream<Event>.makeStream()
        let hub = self.hub
        Task { for await event in stream { await hub.publish(event) } }
        let session = TerminalSession(info: info, size: size, onOutput: { _, data, sequence in
            sink.yield(Event(jobID: jobID, kind: .terminal, destination: destination, data: .object([
                "terminal": .string(info.id), "output": .string(data.base64EncodedString()), "seq": .number(Double(sequence)),
            ])))
        }, onExit: { finished in
            sink.finish()
            Task { await self.terminalExited(finished) }
        })
        terminals[info.id] = session
        session.start(environment: SystemEnv.forChildren())
        await recordTerminal(info, state: "opened")
        return info
    }

    private func terminalExited(_ info: TerminalInfo) async {
        await recordTerminal(info, state: "exited")
        if dismissedTerminals.remove(info.id) != nil { terminals[info.id] = nil }
        // Finished terminals keep their output for the app and the conductor, up to a point.
        let finished = terminals.values.map(\.snapshot).filter { !$0.running }.sorted { $0.startedAt < $1.startedAt }
        for old in finished.dropLast(Self.keptTerminals) { terminals[old.id] = nil }
    }

    private func recordTerminal(_ info: TerminalInfo, state: String) async {
        var data: [String: JSONValue] = ["terminal": .string(info.id), "state": .string(state)]
        if let encoded = try? JSONEncoder().encode(info), let json = JSONValue.parse(encoded) { data["info"] = json }
        await record(Event(jobID: info.jobID, kind: .terminal, destination: info.destination, text: info.title, data: .object(data)))
    }

    private func terminal(_ id: String) throws -> TerminalSession {
        guard let session = terminals[id] else { throw KatusError("No terminal \(id).") }
        return session
    }

    public func terminals(of jobID: String) -> [TerminalInfo] {
        terminals.values.map(\.snapshot).filter { $0.jobID == jobID }.sorted { $0.startedAt < $1.startedAt }
    }

    public func writeTerminal(_ id: String, data: Data) throws {
        try terminal(id).write(data)
    }

    public func resizeTerminal(_ id: String, cols: Int, rows: Int) throws {
        try terminal(id).resize(cols: cols, rows: rows)
    }

    /// Everything the terminal printed so far, for a view that attaches late, with the number
    /// of its last chunk so live chunks already included can be skipped.
    public func replayTerminal(_ id: String) throws -> (Data, Int) {
        try terminal(id).replay()
    }

    public func terminalText(_ id: String, lines: Int) throws -> (TerminalInfo, String) {
        let session = try terminal(id)
        return (session.snapshot, session.text(lines: lines))
    }

    /// Stops the terminal. Dismissing also forgets it, as closing its tile does.
    public func closeTerminal(_ id: String, dismiss: Bool = false) throws {
        let session = try terminal(id)
        guard dismiss else { return session.terminate() }
        if session.snapshot.running {
            dismissedTerminals.insert(id)
            session.terminate()
        } else {
            terminals[id] = nil
        }
    }

    /// Continues an agent's session by hand: its interactive CLI, resumed in a terminal of the job.
    public func takeOver(jobID: String, run: String?) async throws -> TerminalInfo {
        guard let job = try store.job(jobID) else { throw KatusError("job \(jobID) not found") }
        let destination: Destination
        let session: String
        var folder: URL?
        if let run, let delegation = delegations[run] {
            guard delegation.state != .running else { throw KatusError("That agent is still working. Stop it first.") }
            guard let id = delegationSessions[run] else { throw KatusError("That agent has no session to continue.") }
            destination = delegation.destination
            session = id
            folder = delegationWorktrees[run]?.directory
        } else {
            guard runs[jobID] == nil else { throw KatusError("The job is still running. Wait for it, or stop it first.") }
            guard let last = job.lastDestination, let id = try store.session(jobID: jobID, destination: last) else {
                throw KatusError("This job has no agent session to continue.")
            }
            destination = last
            session = id
        }
        let command: String
        switch destination {
        case .claude: command = "\(Self.quoted(config.binaryPath(config.claude))) --resume \(session)"
        case .codex: command = "\(Self.quoted(config.binaryPath(config.codex))) resume \(session)"
        case .agy: command = "\(Self.quoted(config.binaryPath(config.agy))) --conversation \(session)"
        default: throw KatusError("\(destination.rawValue) has no interactive session.")
        }
        return try await openTerminal(jobID: jobID, command: command, title: "\(destination.rawValue) session",
                                      kind: .takeOver, destination: destination, cwd: folder)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Guard

    /// Every tool call that changes something comes here first. Routine work passes at once;
    /// what the guard finds worth asking waits for the user.
    func review(_ call: ToolCall, jobID: String, destination: Destination, run: String? = nil) async -> ToolVerdict {
        if trustedJobs.contains(jobID) { return .allowed }
        guard let job = try? store.job(jobID) else { return .allowed }
        var context = guardContext(job)
        // A delegated agent works for its task, not for the request the conductor got.
        if let run, let delegation = delegations[run] {
            context.request = delegation.task
            if let child = delegationWorktrees[run] { context.workdir = child.directory.path }
        }
        let verdict = await toolGuard.review(call, context: context, preferred: agentSettings.activeGatekeeper,
                                             gemmaAllowed: localModelsOn)
        switch verdict.decision {
        case .allow:
            if verdict.source == .classifier { await recordGuard(call, verdict, jobID: jobID, destination: destination, run: run) }
            return .allowed
        case .ask:
            let answer = await askApproval(jobID: jobID, destination: destination, tool: call.tool, detail: call.detail,
                                           reason: verdict.reason, run: run)
            if answer.allows { return .allowed }
            return .denied(answer == .expired ? "Nobody answered in time, so this did not run." : "The user said no to this.")
        }
    }

    func guardContext(_ job: Job) -> GuardContext {
        let request = (try? store.lastEvent(of: job.id, kind: .input))??.text ?? ""
        let workdir = (try? workingDirectory(job))?.path ?? job.cwd ?? Paths.jobFolder(job.id).path
        let policy = FolderPolicy.resolve((try? store.folderRules()) ?? [], folder: job.cwd)
        // The user's own folder, not the worktree: `settings.local.json` is rarely committed.
        return GuardContext(request: request, folder: job.worktree != nil ? job.cwd : nil, workdir: workdir, policy: policy,
                            permissions: ClaudePermissions.load(folder: job.cwd ?? workdir))
    }

    private func recordGuard(_ call: ToolCall, _ verdict: GuardVerdict, jobID: String, destination: Destination, run: String?) async {
        var data: [String: JSONValue] = [
            "tool": .string(call.tool),
            "decision": .string(verdict.decision.rawValue),
            "source": .string(verdict.source.rawValue),
            "reason": .string(verdict.reason),
        ]
        if let run { data["run"] = .string(run) }
        await record(Event(jobID: jobID, kind: .guarded, destination: destination, text: call.detail, data: .object(data)))
    }

    /// What the guard would decide for a shell command run in a folder, as if the user had asked for `request`.
    public func check(command: String, in folder: String, request: String) async -> GuardVerdict {
        let policy = FolderPolicy.resolve((try? store.folderRules()) ?? [], folder: folder)
        let context = GuardContext(request: request, folder: folder, workdir: FolderPolicy.normalize(folder), policy: policy,
                                   permissions: ClaudePermissions.load(folder: FolderPolicy.normalize(folder)))
        let call = ToolCall(tool: "shell", detail: command, input: .object(["command": .string(command)]))
        return await toolGuard.review(call, context: context, preferred: agentSettings.activeGatekeeper, gemmaAllowed: localModelsOn)
    }

    // MARK: Deleting

    /// Moves the job to Recently Deleted: it can be restored for a week, then it goes for good.
    /// Its terminals stop; a running job must be stopped first.
    public func delete(job jobID: String) async throws -> Job? {
        guard runs[jobID] == nil else { throw KatusError("The job is running. Stop it first, then delete it.") }
        guard try store.job(jobID) != nil else { throw KatusError("job \(jobID) not found") }
        for session in terminals.values where session.snapshot.jobID == jobID {
            try? closeTerminal(session.id, dismiss: true)
        }
        update(jobID) { $0.deletedAt = .now }
        await memory.refreshJobs()
        return try store.job(jobID)
    }

    public func restore(job jobID: String) async throws -> Job? {
        update(jobID) { $0.deletedAt = nil }
        await memory.refreshJobs()
        return try store.job(jobID)
    }

    /// Removes a deleted job for good: its records, its folder, and its worktree's folder (the branch
    /// stays, so work nobody merged is not lost with it).
    public func purge(job jobID: String) async throws {
        guard let job = try store.job(jobID) else { return }
        guard job.deletedAt != nil else { throw KatusError("Only a job in Recently Deleted can be removed for good.") }
        if let worktree = job.worktree { await worktrees.retire(worktree) }
        try? FileManager.default.removeItem(at: Paths.jobFolder(jobID))
        try store.purge(job: jobID)
        await memory.refreshJobs()
    }

    /// Removes the deleted jobs whose week is over. The engine runs it at start and then every hour.
    public func purgeExpired() async {
        let expired = (try? store.expiredJobs()) ?? []
        for job in expired {
            do {
                try await purge(job: job.id)
            } catch {
                Log.warn("could not remove deleted job \(job.id): \(error.localizedDescription)")
            }
        }
        if !expired.isEmpty { Log.info("removed \(expired.count) job(s) deleted over \(Job.deletionDays) days ago") }
    }

    // MARK: Renaming and folders

    public func rename(job jobID: String, to title: String) throws -> Job? {
        update(jobID) { $0.title = title }
        return try store.job(jobID)
    }

    /// Where the job's agents work from now on. Their sessions belong to the old folder (Claude keeps
    /// them per folder), so they are dropped: the next turn starts fresh from the job's capsule.
    public func setFolder(job jobID: String, to path: String?) throws -> Job? {
        guard runs[jobID] == nil else { throw KatusError("The job is running. Wait for it to finish, or stop it first.") }
        guard let job = try store.job(jobID) else { throw KatusError("job \(jobID) not found") }
        guard job.worktree == nil else {
            throw KatusError("This job has a worktree of \(job.cwd ?? "its folder"). Merge or discard its changes first.")
        }
        let folder = path.map { FolderPolicy.normalize($0) }
        if let folder {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
                throw KatusError("No folder at \(folder).")
            }
        }
        guard folder != job.cwd else { return job }
        update(jobID) { $0.cwd = folder }
        try store.deleteSessions(jobID: jobID)
        return try store.job(jobID)
    }

    // MARK: Compaction

    /// Folds the job's conversation into a summary (`/compact`): the agents' own sessions are dropped
    /// and the next turn starts a fresh one from the summary. `focus` says what to keep closest.
    public func compact(_ jobID: String, focus: String?) async throws -> String {
        guard runs[jobID] == nil else { throw KatusError("The job is running. Wait for it to finish, or stop it first.") }
        guard let job = try store.job(jobID) else { throw KatusError("job \(jobID) not found") }
        guard try store.events(of: jobID).contains(where: { $0.kind == .reply }) else {
            throw KatusError("There is nothing to compact yet.")
        }
        let work = Task { try await self.fold(job, focus: focus, automatic: false) }
        // Held as the job's run while it works, so a new turn waits for it and stopping the job stops it.
        runs[jobID] = Task {
            await withTaskCancellationHandler { _ = try? await work.value } onCancel: { work.cancel() }
        }
        defer { runs[jobID] = nil }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Summarizes the conversation, drops the agents' sessions and records the summary for the next run
    /// to start from. `automatic` when a run ran out of context and is tried again from it.
    private func fold(_ job: Job, focus: String?, automatic: Bool) async throws -> String {
        let events = try store.events(of: job.id)
        let summary = try await summarize(job, events: events, focus: focus)
        try store.deleteSessions(jobID: job.id)
        var data: [String: JSONValue] = ["events": .number(Double(events.count))]
        if let focus, !focus.isEmpty { data["focus"] = .string(focus) }
        if automatic { data["automatic"] = .bool(true) }
        await record(Event(jobID: job.id, kind: .compact, text: summary, data: .object(data)))
        update(job.id) { _ in }
        return summary
    }

    /// Use an enabled summarizer; private jobs stay on this Mac.
    private func summarize(_ job: Job, events: [Event], focus: String?) async throws -> String {
        guard let destination = Compaction.destination(privateJob: job.isPrivate, available: available),
              let agent = agent(for: destination) else {
            throw KatusError(job.isPrivate ? "Compacting a private job needs a model on this Mac."
                                           : "Compacting needs Claude, Codex or an on-device model enabled.")
        }
        let limit = destination.isCloud ? Compaction.limit : (localModelsOn ? 60_000 : 14_000)
        let lifetime = AgentLifetime()
        let request = AgentRequest(
            prompt: Compaction.instructions(focus: focus) + "\n\n<conversation>\n"
                + Compaction.transcript(events, limit: limit) + "\n</conversation>",
            cwd: try workingDirectory(job), model: destination == .claude ? "sonnet" : config.model(for: destination),
            noTools: true, review: { _ in .denied("Summarization only; do not use tools.") }, lifetime: lifetime)
        return try await gated(destination, delegated: false, lifetime: lifetime) {
            var summary = ""
            for try await event in agent.run(request) {
                if case .done(let reply, _) = event { summary = reply }
            }
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw KatusError("The summary came back empty.") }
            return trimmed
        }
    }

    // MARK: Schedules

    public func schedules() throws -> [Schedule] {
        try store.schedules()
    }

    /// Creates or updates a schedule. Its next run is worked out again from now whenever it is saved.
    public func saveSchedule(_ input: Schedule) throws -> Schedule {
        var schedule = input
        schedule.name = schedule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        schedule.prompt = schedule.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !schedule.name.isEmpty else { throw KatusError("A schedule needs a name.") }
        guard !schedule.prompt.isEmpty else { throw KatusError("A schedule needs a request to send.") }
        guard schedule.rule.isValid else { throw KatusError("A schedule needs a time of day or an interval.") }
        if let projectID = schedule.projectID, try store.project(projectID) == nil { schedule.projectID = nil }
        if let existing = try store.schedule(schedule.id) {
            schedule.createdAt = existing.createdAt
            schedule.lastRunAt = existing.lastRunAt
            schedule.lastJobID = existing.lastJobID
        }
        schedule.nextRunAt = schedule.enabled ? schedule.rule.next(after: .now) : nil
        schedule.updatedAt = .now
        try store.save(schedule)
        return schedule
    }

    public func deleteSchedule(_ id: String) throws {
        try store.deleteSchedule(id)
    }

    /// Runs a schedule now, out of turn; its next run stays as it was.
    public func runSchedule(_ id: String) async throws -> Job {
        guard var schedule = try store.schedule(id) else { throw KatusError("No schedule \(id).") }
        let job = try start(schedule)
        schedule.lastRunAt = .now
        schedule.lastJobID = job.id
        try store.save(schedule)
        return job
    }

    /// Starts the schedules that are due. A run missed while the Mac slept or the engine was off happens
    /// once, as soon as it can, and the schedule goes on from there.
    public func runDueSchedules(now: Date = .now) {
        guard let due = try? store.schedules().filter({ $0.enabled && ($0.nextRunAt ?? .distantFuture) <= now }) else { return }
        for var schedule in due {
            do {
                let job = try start(schedule)
                schedule.lastJobID = job.id
                Log.info("schedule \(schedule.id) (\(schedule.name)) started job \(job.id)")
            } catch {
                Log.warn("schedule \(schedule.id) (\(schedule.name)) did not run: \(error.localizedDescription)")
            }
            schedule.lastRunAt = now
            schedule.nextRunAt = Self.nextRun(of: schedule.rule, due: schedule.nextRunAt ?? now, now: now)
            try? store.save(schedule)
        }
    }

    /// The run after one that was due: an interval counts from when the run was due, not from when the
    /// engine got to it, so runs keep their pace; runs missed meanwhile are skipped.
    static func nextRun(of rule: ScheduleRule, due: Date, now: Date) -> Date? {
        var next = rule.next(after: rule.interval == nil ? now : due)
        while let candidate = next, candidate <= now { next = rule.next(after: candidate) }
        return next
    }

    /// One run: a job of its own, or the next turn of the job the last run left.
    private func start(_ schedule: Schedule) throws -> Job {
        if schedule.continues, let last = schedule.lastJobID, let job = try store.job(last), job.deletedAt == nil {
            guard runs[last] == nil else { throw KatusError("its job \(last) is still running") }
            var next = Submission(text: schedule.prompt, jobID: last, isNew: false, destination: schedule.destination,
                                  isPrivate: schedule.isPrivate, cwd: schedule.cwd)
            next.setsEffort = schedule.effort != nil
            next.effort = schedule.effort
            return try submitNow(next)
        }
        var submission = Submission(text: schedule.prompt, jobID: Job.newID(), isNew: true, destination: schedule.destination,
                                    isPrivate: schedule.isPrivate, cwd: schedule.cwd, projectID: schedule.projectID)
        submission.title = schedule.name
        submission.scheduleID = schedule.id
        submission.sandboxed = agentSettings.sandboxSchedules
        submission.setsEffort = schedule.effort != nil
        submission.effort = schedule.effort
        return try submitNow(submission)
    }

    // MARK: Projects

    /// Creates a project, or renames the one with `id`.
    public func saveProject(id: String?, name: String) throws -> Project {
        var project = try id.flatMap { try store.project($0) } ?? Project(name: name)
        project.name = name
        project.updatedAt = .now
        try store.save(project)
        return project
    }

    /// Through the engine, like every change to a job, so it never races a running turn's updates.
    public func deleteProject(_ id: String) throws {
        try store.deleteProject(id)
    }

    public func move(job jobID: String, to projectID: String?) throws -> Job? {
        if let projectID, try store.project(projectID) == nil { throw KatusError("No project \(projectID).") }
        update(jobID) { $0.projectID = projectID }
        return try store.job(jobID)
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
                            reason: String?, run: String? = nil) async -> ApprovalAnswer {
        if trustedJobs.contains(jobID) { return .allow }
        var request = Approval(jobID: jobID, destination: destination, tool: tool, detail: detail, reason: reason)
        request.run = run
        let approval = request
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
    public func askUser(jobID: String, destination: Destination, items: [QuestionItem], run: String? = nil) async -> QuestionAnswers? {
        guard !items.isEmpty else { return [:] }
        var request = UserQuestion(jobID: jobID, destination: destination, items: items)
        request.run = run
        let question = request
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
        if let run = question.run { data["run"] = .string(run) }
        await record(Event(jobID: question.jobID, kind: .question, destination: question.destination,
                           text: question.items.first?.question, data: .object(data)))
    }

    // MARK: Steering

    /// Sends a message to the agent working on the job right now. False when none is running.
    public func steer(_ jobID: String, text: String, attachments: [String]? = nil) async -> Bool {
        var final = text
        if let attachments = attachments, !attachments.isEmpty {
            final += "\n\n" + attachments.map { "Attached: \($0)" }.joined(separator: "\n")
        }
        guard let run = mainRuns[jobID], let inbox = inboxes[run], await inbox.post(final) else { return false }
        await record(Event(jobID: jobID, kind: .steer, destination: runAgents[run], text: final,
                           data: .object(["run": .string(run)])))
        return true
    }

    private func recordApproval(_ approval: Approval, state: String) async {
        var data: [String: JSONValue] = [
            "approval": .string(approval.id),
            "tool": .string(approval.tool),
            "state": .string(state),
        ]
        if let reason = approval.reason { data["reason"] = .string(reason) }
        if let run = approval.run { data["run"] = .string(run) }
        await record(Event(jobID: approval.jobID, kind: .approval, destination: approval.destination,
                           text: approval.detail, data: .object(data)))
    }

    // MARK: Worktrees

    static func worktreeInstructions(_ worktree: Worktree, delegated: Bool = false) -> String {
        if delegated {
            return """
            You are working in your own git worktree: \(worktree.path), on branch \(worktree.branch), branched from \
            \(worktree.base ?? "the job's branch") at commit \(worktree.baseCommit.prefix(8)). Other agents work in parallel \
            in their own copies. Change files only here and commit your work when you finish, with no Co-Authored-By \
            or other AI attribution in the message; the agent that gave you this task merges your branch. Do not push.
            """
        }
        return """
        You are working in a git worktree made for this job: \(worktree.path), on branch \(worktree.branch), \
        created from \(worktree.base ?? "a detached HEAD") at commit \(worktree.baseCommit.prefix(8)). The user's own checkout \
        is \(worktree.repo); changes they have not committed there are not in this worktree, so read them there when the \
        task needs them. Change files only in this worktree. Commit messages carry no Co-Authored-By or other AI \
        attribution. Do not push, merge or switch branches: the user reviews the changes in Katus and merges them or \
        opens a pull request from there.
        """
    }

    /// Gives a code job its own worktree, so agents never touch the user's checkout.
    private func prepareWorktree(_ jobID: String) async throws {
        // A sandboxed job works in its folder, which is all its container sees.
        guard agentSettings.worktrees, let job = try store.job(jobID), !job.isSandboxed, let cwd = job.cwd else { return }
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
        let last = (try? store.lastEvent(of: jobID, kind: .changes)) ?? nil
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
            guard localModelsOn || (agentSettings.appleConversations && AppleGatekeeper.isAvailable) else { return }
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

    private func jobFolder(_ jobID: String) -> URL? {
        guard let job = try? store.job(jobID) else { return nil }
        return try? workingDirectory(job)
    }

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
