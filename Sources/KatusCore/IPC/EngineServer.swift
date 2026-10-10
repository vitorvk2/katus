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
        signal(SIGPIPE, SIG_IGN)
        let listener = try UnixSocket.listen(at: path)
        Thread.detachNewThread { [self] in
            while let fd = UnixSocket.accept(listener) {
                let connection = LineConnection(fd: fd)
                Task { await self.serve(connection) }
            }
            Log.error("accept loop ended: \(String(cString: strerror(errno)))")
        }
    }

    private func serve(_ connection: LineConnection) async {
        defer { connection.close() }
        do {
            for try await line in connection.lines() {
                guard let request = try? Wire.decoder.decode(Request.self, from: Data(line.utf8)) else {
                    try connection.send(Response.failure("invalid request"))
                    continue
                }
                do {
                    try await handle(request, on: connection)
                } catch {
                    // A failed write here means the client left, and the outer catch ends the loop.
                    try connection.send(Response.failure((error as? KatusError)?.message ?? error.localizedDescription))
                }
            }
        } catch {
            // Client went away mid-stream; nothing to clean up beyond the socket.
        }
    }

    private func handle(_ request: Request, on connection: LineConnection) async throws {
        let store = engine.store
        switch request.op {
        case .submit:
            try await submit(request, on: connection)

        case .jobs:
            var r = Response(kind: .ok)
            r.jobs = try store.jobs(limit: request.limit ?? 30)
            try connection.send(r)

        case .job:
            let id = try resolve(request.jobID)
            var r = Response(kind: .ok)
            r.job = try store.job(id)
            r.events = try store.events(of: id)
            try connection.send(r)

        case .cancel:
            let id = try resolve(request.jobID)
            Log.info("job \(id) stopped at a client's request")
            guard await engine.cancel(id) else { throw KatusError("job \(id) is not running") }
            try connection.send(Response(kind: .ok))

        case .status:
            var r = Response(kind: .ok)
            r.status = await engine.status()
            try connection.send(r)

        case .decisions:
            var r = Response(kind: .ok)
            r.decisions = try store.decisions(limit: request.limit ?? 30)
            try connection.send(r)

        case .correct:
            guard let id = request.decisionID, let destination = request.destination else {
                throw KatusError("correct needs decisionID and destination")
            }
            guard try store.correct(decisionID: id, to: destination) else { throw KatusError("decision \(id) not found") }
            try connection.send(Response(kind: .ok))

        case .memorySearch:
            guard let query = request.query, !query.isEmpty else { throw KatusError("memorySearch needs a query") }
            var r = Response(kind: .ok)
            r.hits = await engine.memory.search(query, scope: request.scope ?? .all, limit: request.limit ?? 8)
            try connection.send(r)

        case .memoryRead:
            guard let path = request.path else { throw KatusError("memoryRead needs a path") }
            var r = Response(kind: .ok)
            r.text = try await engine.memory.read(path)
            try connection.send(r)

        case .memoryWrite:
            guard let title = request.title, let content = request.content else {
                throw KatusError("memoryWrite needs a title and content")
            }
            var r = Response(kind: .ok)
            r.text = try await engine.memory.write(title: title, content: content, aboutUser: request.aboutUser ?? false,
                                                   jobID: request.jobID)
            try connection.send(r)

        case .memorySync:
            await engine.memory.sync()
            var r = Response(kind: .ok)
            r.memory = await engine.memory.stats()
            try connection.send(r)

        case .proposals:
            var r = Response(kind: .ok)
            r.proposals = await engine.memory.proposals()
            try connection.send(r)

        case .resolveProposal:
            guard let id = request.itemID, let approve = request.approve else {
                throw KatusError("resolveProposal needs itemID and approve")
            }
            try await engine.memory.resolve(proposal: id, approve: approve)
            try connection.send(Response(kind: .ok))

        case .knowledge:
            var r = Response(kind: .ok)
            r.knowledge = await engine.memory.knowledge()
            try connection.send(r)

        case .forgetKnowledge:
            guard let id = request.itemID else { throw KatusError("forgetKnowledge needs itemID") }
            try await engine.memory.forget(knowledge: id)
            try connection.send(Response(kind: .ok))

        case .settings:
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try connection.send(r)

        case .updateAgents:
            guard let agents = request.agents else { throw KatusError("updateAgents needs agents") }
            try await engine.updateAgents(agents)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try connection.send(r)

        case .setOpenRouterKey:
            try await engine.setOpenRouterKey(request.secret)
            var r = Response(kind: .ok)
            r.settings = await engine.settings()
            try connection.send(r)

        case .transcribe:
            guard let audio = request.audio, let wav = Data(base64Encoded: audio) else {
                throw KatusError("transcribe needs base64 WAV audio")
            }
            var r = Response(kind: .ok)
            r.text = try await engine.transcribe(wav: wav)
            try connection.send(r)

        case .approvals:
            var r = Response(kind: .ok)
            r.approvals = await engine.pendingApprovals()
            try connection.send(r)

        case .answerApproval:
            guard let id = request.approvalID, let answer = request.answer else {
                throw KatusError("answerApproval needs approvalID and answer")
            }
            guard await engine.answerApproval(id, with: answer) else { throw KatusError("That request was already answered.") }
            try connection.send(Response(kind: .ok))

        case .changes:
            var r = Response(kind: .ok)
            r.changes = try await engine.changes(try resolve(request.jobID))
            try connection.send(r)

        case .merge:
            try await engine.merge(try resolve(request.jobID), message: request.text)
            try connection.send(Response(kind: .ok))

        case .pullRequest:
            var r = Response(kind: .ok)
            r.text = try await engine.pullRequest(try resolve(request.jobID), title: request.title, body: request.content)
            try connection.send(r)

        case .discard:
            try await engine.discard(try resolve(request.jobID))
            try connection.send(Response(kind: .ok))

        case .questions:
            var r = Response(kind: .ok)
            r.questions = await engine.pendingQuestions()
            try connection.send(r)

        case .answerQuestion:
            guard let id = request.questionID else { throw KatusError("answerQuestion needs questionID") }
            guard await engine.answerQuestion(id, answers: request.answers) else {
                throw KatusError("That question was already answered.")
            }
            try connection.send(Response(kind: .ok))

        case .steer:
            guard let text = request.text, !text.isEmpty else { throw KatusError("steer needs text") }
            guard await engine.steer(try resolve(request.jobID), text: text) else {
                throw KatusError("No agent is working on that job right now. Send it as a new message instead.")
            }
            try connection.send(Response(kind: .ok))

        case .folderRules:
            var r = Response(kind: .ok)
            r.rules = try await engine.folderRules()
            try connection.send(r)

        case .saveFolderRule:
            guard let rule = request.rule else { throw KatusError("saveFolderRule needs rule") }
            try await engine.save(rule)
            var r = Response(kind: .ok)
            r.rules = try await engine.folderRules()
            try connection.send(r)

        case .folderPolicy:
            guard let path = request.path else { throw KatusError("folderPolicy needs path") }
            let policy = try await engine.folderPolicy(path)
            var r = Response(kind: .ok)
            r.policy = FolderPolicyInfo(level: policy.level, notes: policy.notes,
                                        instructionFiles: FolderPolicy.instructionFiles(for: path))
            try connection.send(r)

        case .guardCheck:
            guard let path = request.path, let command = request.text else { throw KatusError("guardCheck needs path and text") }
            let verdict = await engine.check(command: command, in: path, request: request.content ?? "")
            var r = Response(kind: .ok)
            r.verdict = GuardCheck(decision: verdict.decision, reason: verdict.reason, source: verdict.source)
            try connection.send(r)

        case .delegate:
            guard let jobID = request.jobID, let task = request.text, !task.isEmpty else { throw KatusError("delegate needs jobID and text") }
            var r = Response(kind: .ok)
            r.delegation = try await engine.delegate(jobID: jobID, task: task, agent: request.destination, effort: request.effort,
                                                     title: request.title, parent: request.runID)
            try connection.send(r)

        case .waitDelegations:
            guard let jobID = request.jobID else { throw KatusError("waitDelegations needs jobID") }
            var r = Response(kind: .ok)
            r.delegations = await engine.waitForDelegations(jobID: jobID, ids: request.runIDs ?? [], timeout: request.timeout ?? 600)
            try connection.send(r)

        case .delegations:
            var r = Response(kind: .ok)
            r.delegations = await engine.delegations(of: try resolve(request.jobID))
            try connection.send(r)

        case .messageDelegation:
            guard let id = request.runID, let text = request.text else { throw KatusError("messageDelegation needs runID and text") }
            try await engine.message(delegation: id, text: text)
            try connection.send(Response(kind: .ok))

        case .stopDelegation:
            guard let id = request.runID else { throw KatusError("stopDelegation needs runID") }
            await engine.stop(delegation: id)
            try connection.send(Response(kind: .ok))

        case .openTerminal:
            // No text opens an interactive shell.
            let size = request.cols.flatMap { cols in request.rows.map { (cols: cols, rows: $0) } }
            var r = Response(kind: .ok)
            r.terminal = try await engine.openTerminal(jobID: try resolve(request.jobID), command: request.text ?? "",
                                                       title: request.title, size: size)
            try connection.send(r)

        case .terminals:
            var r = Response(kind: .ok)
            r.terminals = await engine.terminals(of: try resolve(request.jobID))
            try connection.send(r)

        case .terminalInput:
            guard let id = request.terminalID, let bytes = request.bytes.flatMap({ Data(base64Encoded: $0) }) else {
                throw KatusError("terminalInput needs terminalID and bytes")
            }
            try await engine.writeTerminal(id, data: bytes)
            try connection.send(Response(kind: .ok))

        case .terminalResize:
            guard let id = request.terminalID, let cols = request.cols, let rows = request.rows else {
                throw KatusError("terminalResize needs terminalID, cols and rows")
            }
            try await engine.resizeTerminal(id, cols: cols, rows: rows)
            try connection.send(Response(kind: .ok))

        case .terminalReplay:
            guard let id = request.terminalID else { throw KatusError("terminalReplay needs terminalID") }
            let (data, sequence) = try await engine.replayTerminal(id)
            var r = Response(kind: .ok)
            r.bytes = data.base64EncodedString()
            r.sequence = sequence
            try connection.send(r)

        case .terminalText:
            guard let id = request.terminalID else { throw KatusError("terminalText needs terminalID") }
            let (info, text) = try await engine.terminalText(id, lines: request.limit ?? 60)
            var r = Response(kind: .ok)
            r.terminal = info
            r.text = text
            try connection.send(r)

        case .closeTerminal:
            guard let id = request.terminalID else { throw KatusError("closeTerminal needs terminalID") }
            try await engine.closeTerminal(id)
            try connection.send(Response(kind: .ok))

        case .takeOver:
            var r = Response(kind: .ok)
            r.terminal = try await engine.takeOver(jobID: try resolve(request.jobID), run: request.runID)
            try connection.send(r)

        case .subscribe:
            let (token, stream) = await engine.hub.subscribe(jobID: request.jobID)
            defer { Task { await engine.hub.unsubscribe(token) } }
            try connection.send(Response(kind: .ok))
            for await event in stream {
                var r = Response(kind: .event)
                r.event = event
                try connection.send(r)
            }
        }
    }

    private func resolve(_ prefix: String?) throws -> String {
        guard let prefix, !prefix.isEmpty else { throw KatusError("missing job id") }
        guard let id = try engine.store.resolveJobID(prefix) else { throw KatusError("no unique job matches \(prefix)") }
        return id
    }

    private func submit(_ request: Request, on connection: LineConnection) async throws {
        guard let text = request.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KatusError("empty request")
        }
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
            job = try await engine.submit(Submission(text: text, jobID: jobID, isNew: isNew, destination: request.destination,
                                                     isPrivate: request.isPrivate ?? false, cwd: request.cwd))
        } catch {
            if let (token, _) = subscription { await engine.hub.unsubscribe(token) }
            throw KatusError(error.localizedDescription)
        }
        var accepted = Response(kind: .ok)
        accepted.job = job
        try connection.send(accepted)
        guard let (token, stream) = subscription else { return }
        defer { Task { await engine.hub.unsubscribe(token) } }
        for await event in stream {
            var r = Response(kind: .event)
            r.event = event
            try connection.send(r)
            if event.kind == .status, let status = event.text.flatMap(JobStatus.init(rawValue:)), status.isFinal { break }
        }
        var end = Response(kind: .end)
        end.job = try engine.store.job(jobID)
        try connection.send(end)
    }
}
