import Foundation

/// Serves the engine over a Unix socket to the CLI and, later, the app.
public final class EngineServer: @unchecked Sendable {
    private let engine: Engine
    private let path: String

    public init(engine: Engine, path: String = Paths.socket.path) {
        self.engine = engine
        self.path = path
    }

    public func start() throws {
        // A handler, not SIG_IGN: an ignored SIGPIPE would stay ignored in what the terminals start,
        // and `cmd | head` there would end in "Broken pipe" errors.
        signal(SIGPIPE) { _ in }
        let listener = try UnixSocket.listen(at: path)
        Thread.detachNewThread { [self] in
            while let fd = UnixSocket.accept(listener) {
                let connection = LineConnection(fd: fd)
                Task { await self.serve(connection) }
            }
            Log.error("accept loop ended: \(String(cString: strerror(errno)))")
        }
    }

    /// Requests that only wait or stream: when their client leaves they stop, instead of polling or
    /// holding a subscription for a reader that is gone. Others finish what they started (a merge).
    static let endWithTheirClient: Set<Operation> = [.subscribe, .waitDelegations, .submit]

    private func serve(_ connection: LineConnection) async {
        var waiting: [Task<Void, Never>] = []
        do {
            for try await line in connection.lines() {
                guard let request = try? Wire.decoder.decode(Request.self, from: Data(line.utf8)) else {
                    try await connection.write(Response.failure("invalid request"))
                    continue
                }
                let work = Task { await self.respond(to: request, on: connection) }
                if Self.endWithTheirClient.contains(request.op) {
                    // Reading goes on, so the end of the connection is seen while it waits.
                    waiting.append(work)
                } else {
                    await work.value
                }
            }
        } catch {
            // Client went away mid-stream.
        }
        for work in waiting { work.cancel() }
        for work in waiting { await work.value }
        connection.close()
    }

    private func respond(to request: Request, on connection: LineConnection) async {
        do {
            try await handle(request, on: connection)
        } catch {
            // A failed write here means the client left.
            try? await connection.write(Response.failure((error as? KatusError)?.message ?? error.localizedDescription))
        }
    }

    /// Pings a quiet stream every 15 seconds; a ping that cannot be written ends the subscription.
    private func keepAlive(_ connection: LineConnection, token: UUID) -> Task<Void, Never> {
        let hub = engine.hub
        return Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                do {
                    try await connection.write(Response(kind: .ping))
                } catch {
                    await hub.unsubscribe(token)
                    return
                }
            }
        }
    }

    private func handle(_ request: Request, on connection: LineConnection) async throws {
        let store = engine.store
        switch request.op {
        case .submit:
            try await submit(request, on: connection)

        case .jobs:
            var r = Response(kind: .ok)
            var jobs = try store.jobs(limit: request.limit ?? 30)
            // An agent asking from inside a job only sees jobs on its own side of the isolation.
            if let caller = try isolationOf(request.jobID) {
                jobs = jobs.filter { engine.memory.isolates($0) == caller }
            }
            r.jobs = jobs
            try await connection.write(r)

        case .job:
            let id = try resolve(request.jobID)
            var r = Response(kind: .ok)
            r.job = try store.job(id)
            r.events = try store.events(of: id)
            try await connection.write(r)

        case .cancel:
            let id = try resolve(request.jobID)
            guard await engine.cancel(id) else { throw KatusError("job \(id) is not running") }
            Log.info("job \(id) stopped at a client's request")
            try await connection.write(Response(kind: .ok))

        case .status:
            var r = Response(kind: .ok)
            r.status = await engine.status()
            try await connection.write(r)

        case .decisions:
            var r = Response(kind: .ok)
            r.decisions = try store.decisions(limit: request.limit ?? 30)
            try await connection.write(r)

        case .correct:
            guard let id = request.decisionID, let destination = request.destination else {
                throw KatusError("correct needs decisionID and destination")
            }
            guard try store.correct(decisionID: id, to: destination) else { throw KatusError("decision \(id) not found") }
            try await connection.write(Response(kind: .ok))

        case .memorySearch:
            guard let query = request.query, !query.isEmpty else { throw KatusError("memorySearch needs a query") }
            var r = Response(kind: .ok)
            r.hits = try isolationOf(request.jobID) == true
                ? [] : await engine.memory.search(query, scope: request.scope ?? .all, limit: request.limit ?? 8)
            try await connection.write(r)

        case .memoryRead:
            guard let path = request.path else { throw KatusError("memoryRead needs a path") }
            if try isolationOf(request.jobID) == true { throw KatusError(Self.isolatedRefusal) }
            var r = Response(kind: .ok)
            r.text = try await engine.memory.read(path)
            try await connection.write(r)

        case .memoryWrite:
            guard let title = request.title, let content = request.content else {
                throw KatusError("memoryWrite needs a title and content")
            }
            if try isolationOf(request.jobID) == true { throw KatusError(Self.isolatedRefusal) }
            var r = Response(kind: .ok)
            r.text = try await engine.memory.write(title: title, content: content, aboutUser: request.aboutUser ?? false,
                                                   jobID: request.jobID)
            try await connection.write(r)

        case .memorySync:
            await engine.memory.sync()
            var r = Response(kind: .ok)
            r.memory = await engine.memory.stats()
            try await connection.write(r)

        case .proposals:
            var r = Response(kind: .ok)
            r.proposals = await engine.memory.proposals()
            try await connection.write(r)

        case .resolveProposal:
            guard let id = request.itemID, let approve = request.approve else {
                throw KatusError("resolveProposal needs itemID and approve")
            }
            try await engine.memory.resolve(proposal: id, approve: approve)
            try await connection.write(Response(kind: .ok))

        case .knowledge:
            var r = Response(kind: .ok)
            r.knowledge = await engine.memory.knowledge()
            try await connection.write(r)

        case .forgetKnowledge:
            guard let id = request.itemID else { throw KatusError("forgetKnowledge needs itemID") }
            try await engine.memory.forget(knowledge: id)
            try await connection.write(Response(kind: .ok))

        case .setDestination:
            var r = Response(kind: .ok)
            r.job = try await engine.setDestination(request.destination, jobID: resolve(request.jobID))
            try await connection.write(r)

        case .settings:
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .updateAgents:
            guard let agents = request.agents else { throw KatusError("updateAgents needs agents") }
            try await engine.updateAgents(agents)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .updateTelegram:
            guard let telegram = request.telegram else { throw KatusError("updateTelegram needs telegram") }
            try await engine.updateTelegram(telegram, token: request.secret)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .sendTelegramFile:
            guard let path = request.path, let jobID = request.jobID, let run = request.runID else {
                throw KatusError("sendTelegramFile needs path, jobID and runID")
            }
            var r = Response(kind: .ok)
            r.text = try await engine.sendTelegramFile(path: path, caption: request.text ?? "", jobID: jobID, run: run)
            try await connection.write(r)

        case .importTelegramHermes:
            try await engine.importTelegramHermes()
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .sandboxStatus:
            var r = Response(kind: .ok)
            r.sandbox = await engine.sandboxStatus()
            try await connection.write(r)

        case .setClaudeToken:
            try await engine.setClaudeToken(request.secret)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .setOpenRouterKey:
            try await engine.setOpenRouterKey(request.secret)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try await connection.write(r)

        case .transcribe:
            guard let audio = request.audio, let wav = Data(base64Encoded: audio) else {
                throw KatusError("transcribe needs base64 WAV audio")
            }
            var r = Response(kind: .ok)
            r.text = try await engine.transcribe(wav: wav)
            try await connection.write(r)

        case .approvals:
            var r = Response(kind: .ok)
            r.approvals = await engine.pendingApprovals()
            try await connection.write(r)

        case .answerApproval:
            guard let id = request.approvalID, let answer = request.answer else {
                throw KatusError("answerApproval needs approvalID and answer")
            }
            guard await engine.answerApproval(id, with: answer) else { throw KatusError("That request was already answered.") }
            try await connection.write(Response(kind: .ok))

        case .changes:
            var r = Response(kind: .ok)
            r.changes = try await engine.changes(try resolve(request.jobID))
            try await connection.write(r)

        case .merge:
            try await engine.merge(try resolve(request.jobID), message: request.text)
            try await connection.write(Response(kind: .ok))

        case .pullRequest:
            var r = Response(kind: .ok)
            r.text = try await engine.pullRequest(try resolve(request.jobID), title: request.title, body: request.content)
            try await connection.write(r)

        case .discard:
            try await engine.discard(try resolve(request.jobID))
            try await connection.write(Response(kind: .ok))

        case .questions:
            var r = Response(kind: .ok)
            r.questions = await engine.pendingQuestions()
            try await connection.write(r)

        case .answerQuestion:
            guard let id = request.questionID else { throw KatusError("answerQuestion needs questionID") }
            guard await engine.answerQuestion(id, answers: request.answers) else {
                throw KatusError("That question was already answered.")
            }
            try await connection.write(Response(kind: .ok))

        case .steer:
            let hasText = request.text?.isEmpty == false
            let hasAttachments = request.attachments?.isEmpty == false
            guard hasText || hasAttachments else { throw KatusError("steer needs text or attachments") }
            let text = request.text ?? ""
            guard await engine.steer(try resolve(request.jobID), text: text, attachments: request.attachments) else {
                throw KatusError("No agent is working on that job right now. Send it as a new message instead.")
            }
            try await connection.write(Response(kind: .ok))

        case .folderRules:
            var r = Response(kind: .ok)
            r.rules = try await engine.folderRules()
            try await connection.write(r)

        case .projects:
            var r = Response(kind: .ok)
            r.projects = try store.projects()
            try await connection.write(r)

        case .saveProject:
            guard let name = request.title?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                throw KatusError("saveProject needs a name (title)")
            }
            var r = Response(kind: .ok)
            r.project = try await engine.saveProject(id: request.projectID, name: name)
            try await connection.write(r)

        case .deleteProject:
            guard let id = request.projectID else { throw KatusError("deleteProject needs projectID") }
            try await engine.deleteProject(id)
            try await connection.write(Response(kind: .ok))

        case .schedules:
            var r = Response(kind: .ok)
            r.schedules = try await engine.schedules()
            try await connection.write(r)

        case .saveSchedule:
            guard let schedule = request.schedule else { throw KatusError("saveSchedule needs a schedule") }
            var r = Response(kind: .ok)
            r.schedule = try await engine.saveSchedule(schedule)
            try await connection.write(r)

        case .deleteSchedule:
            guard let id = request.scheduleID else { throw KatusError("deleteSchedule needs scheduleID") }
            try await engine.deleteSchedule(id)
            try await connection.write(Response(kind: .ok))

        case .runSchedule:
            guard let id = request.scheduleID else { throw KatusError("runSchedule needs scheduleID") }
            var r = Response(kind: .ok)
            r.job = try await engine.runSchedule(id)
            try await connection.write(r)

        case .deleteJob:
            var r = Response(kind: .ok)
            r.job = try await engine.delete(job: try resolve(request.jobID))
            try await connection.write(r)

        case .restoreJob:
            var r = Response(kind: .ok)
            r.job = try await engine.restore(job: try resolve(request.jobID))
            try await connection.write(r)

        case .purgeJob:
            try await engine.purge(job: try resolve(request.jobID))
            try await connection.write(Response(kind: .ok))

        case .deletedJobs:
            var r = Response(kind: .ok)
            r.jobs = try store.deletedJobs()
            try await connection.write(r)

        case .renameJob:
            guard let title = request.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                throw KatusError("renameJob needs a title")
            }
            var r = Response(kind: .ok)
            r.job = try await engine.rename(job: try resolve(request.jobID), to: title)
            try await connection.write(r)

        case .setJobFolder:
            var r = Response(kind: .ok)
            r.job = try await engine.setFolder(job: try resolve(request.jobID), to: request.path)
            try await connection.write(r)

        case .compact:
            var r = Response(kind: .ok)
            r.text = try await engine.compact(try resolve(request.jobID), focus: request.text)
            try await connection.write(r)

        case .moveJob:
            let id = try resolve(request.jobID)
            var r = Response(kind: .ok)
            r.job = try await engine.move(job: id, to: request.projectID)
            try await connection.write(r)

        case .saveFolderRule:
            guard let rule = request.rule else { throw KatusError("saveFolderRule needs rule") }
            try await engine.save(rule)
            var r = Response(kind: .ok)
            r.rules = try await engine.folderRules()
            try await connection.write(r)

        case .folderPolicy:
            guard let path = request.path else { throw KatusError("folderPolicy needs path") }
            let policy = try await engine.folderPolicy(path)
            var r = Response(kind: .ok)
            r.policy = FolderPolicyInfo(level: policy.level, notes: policy.notes,
                                        instructionFiles: FolderPolicy.instructionFiles(for: path))
            try await connection.write(r)

        case .guardCheck:
            guard let path = request.path, let command = request.text else { throw KatusError("guardCheck needs path and text") }
            let verdict = await engine.check(command: command, in: path, request: request.content ?? "")
            var r = Response(kind: .ok)
            r.verdict = GuardCheck(decision: verdict.decision, reason: verdict.reason, source: verdict.source)
            try await connection.write(r)

        case .delegate:
            guard let jobID = request.jobID, let task = request.text, !task.isEmpty else { throw KatusError("delegate needs jobID and text") }
            var r = Response(kind: .ok)
            r.delegation = try await engine.delegate(jobID: jobID, task: task, agent: request.destination, effort: request.effort,
                                                     title: request.title, parent: request.runID)
            try await connection.write(r)

        case .waitDelegations:
            guard let jobID = request.jobID else { throw KatusError("waitDelegations needs jobID") }
            var r = Response(kind: .ok)
            r.delegations = await engine.waitForDelegations(jobID: jobID, ids: request.runIDs ?? [], timeout: request.timeout ?? 600)
            try await connection.write(r)

        case .delegations:
            var r = Response(kind: .ok)
            r.delegations = await engine.delegations(of: try resolve(request.jobID))
            try await connection.write(r)

        case .messageDelegation:
            let hasText = request.text?.isEmpty == false
            let hasAttachments = request.attachments?.isEmpty == false
            guard let id = request.runID, (hasText || hasAttachments) else { throw KatusError("messageDelegation needs runID and text or attachments") }
            let text = request.text ?? ""
            try await engine.message(delegation: id, text: text, attachments: request.attachments)
            try await connection.write(Response(kind: .ok))

        case .stopDelegation:
            guard let id = request.runID else { throw KatusError("stopDelegation needs runID") }
            await engine.stop(delegation: id)
            try await connection.write(Response(kind: .ok))

        case .openTerminal:
            // No text opens an interactive shell.
            let size = request.cols.flatMap { cols in request.rows.map { (cols: cols, rows: $0) } }
            var r = Response(kind: .ok)
            r.terminal = try await engine.openTerminal(jobID: try resolve(request.jobID), command: request.text ?? "",
                                                       title: request.title, size: size, byAgent: request.runID != nil)
            try await connection.write(r)

        case .terminals:
            var r = Response(kind: .ok)
            r.terminals = await engine.terminals(of: try resolve(request.jobID))
            try await connection.write(r)

        case .terminalInput:
            guard let id = request.terminalID, let bytes = request.bytes.flatMap({ Data(base64Encoded: $0) }) else {
                throw KatusError("terminalInput needs terminalID and bytes")
            }
            try await engine.writeTerminal(id, data: bytes)
            try await connection.write(Response(kind: .ok))

        case .terminalResize:
            guard let id = request.terminalID, let cols = request.cols, let rows = request.rows else {
                throw KatusError("terminalResize needs terminalID, cols and rows")
            }
            try await engine.resizeTerminal(id, cols: cols, rows: rows)
            try await connection.write(Response(kind: .ok))

        case .terminalReplay:
            guard let id = request.terminalID else { throw KatusError("terminalReplay needs terminalID") }
            let (data, sequence) = try await engine.replayTerminal(id)
            var r = Response(kind: .ok)
            r.bytes = data.base64EncodedString()
            r.sequence = sequence
            try await connection.write(r)

        case .terminalText:
            guard let id = request.terminalID else { throw KatusError("terminalText needs terminalID") }
            let (info, text) = try await engine.terminalText(id, lines: request.limit ?? 60)
            var r = Response(kind: .ok)
            r.terminal = info
            r.text = text
            try await connection.write(r)

        case .closeTerminal:
            guard let id = request.terminalID else { throw KatusError("closeTerminal needs terminalID") }
            try await engine.closeTerminal(id, dismiss: request.dismiss == true)
            try await connection.write(Response(kind: .ok))

        case .takeOver:
            var r = Response(kind: .ok)
            r.terminal = try await engine.takeOver(jobID: try resolve(request.jobID), run: request.runID)
            try await connection.write(r)

        case .subscribe:
            let (token, stream) = await engine.hub.subscribe(jobID: request.jobID)
            let pings = keepAlive(connection, token: token)
            defer {
                pings.cancel()
                Task { await engine.hub.unsubscribe(token) }
            }
            try await connection.write(Response(kind: .ok))
            for await event in stream {
                var r = Response(kind: .event)
                r.event = event
                try await connection.write(r)
            }
        }
    }

    static let isolatedRefusal = "Long-term memory is off for jobs in isolated folders: nothing to read or save from here."

    /// Whether the job an agent runs in is isolated from memory; nil when the request is not from a job.
    /// A job that cannot be found counts as isolated: refusing is the safe side.
    private func isolationOf(_ jobID: String?) throws -> Bool? {
        guard let jobID, !jobID.isEmpty else { return nil }
        guard let job = try engine.store.job(jobID) else { return true }
        return engine.memory.isolates(job)
    }

    private func resolve(_ prefix: String?) throws -> String {
        guard let prefix, !prefix.isEmpty else { throw KatusError("missing job id") }
        guard let id = try engine.store.resolveJobID(prefix) else { throw KatusError("no unique job matches \(prefix)") }
        return id
    }

    private func submit(_ request: Request, on connection: LineConnection) async throws {
        let hasText = request.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasAttachments = request.attachments?.isEmpty == false
        guard hasText || hasAttachments else { throw KatusError("empty request") }
        let text = request.text ?? ""
        var jobID = Job.newID()
        var isNew = true
        if let prefix = request.jobID {
            jobID = try resolve(prefix)
            isNew = false
        } else if request.continueLatest == true {
            guard let latest = try engine.store.latestJob() else { throw KatusError("there is no job to continue") }
            jobID = latest.id
            isNew = false
        }
        let follow = request.follow ?? true
        // Subscribe before submitting so the follower never misses the first events.
        let subscription = follow ? await engine.hub.subscribe(jobID: jobID) : nil
        let job: Job
        do {
            var submission = Submission(text: text, jobID: jobID, isNew: isNew, destination: request.destination,
                                        isPrivate: request.isPrivate ?? false, cwd: request.cwd,
                                        projectID: request.projectID, attachments: request.attachments)
            submission.setsDestination = request.setsDestination
            submission.setsEffort = request.setsEffort ?? false
            submission.effort = request.jobEffort
            job = try await engine.submit(submission)
        } catch {
            if let (token, _) = subscription { await engine.hub.unsubscribe(token) }
            throw KatusError(error.localizedDescription)
        }
        var accepted = Response(kind: .ok)
        accepted.job = job
        try await connection.write(accepted)
        guard let (token, stream) = subscription else { return }
        let pings = keepAlive(connection, token: token)
        defer {
            pings.cancel()
            Task { await engine.hub.unsubscribe(token) }
        }
        for await event in stream {
            var r = Response(kind: .event)
            r.event = event
            try await connection.write(r)
            if event.kind == .status, let status = event.text.flatMap(JobStatus.init(rawValue:)), status.isFinal { break }
        }
        var end = Response(kind: .end)
        end.job = try engine.store.job(jobID)
        try await connection.write(end)
    }
}
