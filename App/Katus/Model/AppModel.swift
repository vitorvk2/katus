import KatusCore
import SwiftUI

/// Everything the app shows, kept in sync with the engine's event stream.
@Observable
final class AppModel {
    enum Connection {
        case connecting
        case online
        case offline
    }

    private(set) var connection: Connection = .connecting
    private(set) var status: EngineStatus?
    private(set) var jobs: [Job] = []
    /// Jobs in Recently Deleted, most recently deleted first.
    private(set) var deletedJobs: [Job] = []
    /// Folders of jobs the user keeps together, by name.
    private(set) var projects: [Project] = []
    private(set) var schedules: [Schedule] = []
    /// Docker, the image and the logins in the sandbox; read when Settings shows them.
    private(set) var sandboxStatus: SandboxStatus?
    /// The project the next job started from the main window goes in ("New Job in Project").
    var newJobProject: String?
    private(set) var decisions: [Decision] = []
    /// Memories the local model proposed, waiting for a decision.
    private(set) var proposals: [Proposal] = []
    /// What agents learned, kept by Katus.
    private(set) var knowledge: [Knowledge] = []
    /// Agent switches and whether an OpenRouter key is saved.
    private(set) var settings: SettingsInfo?
    var availableDestinations: [Destination] {
        settings?.availableDestinations ?? Destination.allCases.filter { settings?.agents.isEnabled($0) == true }
    }
    /// Stored events per job. Streamed text is not stored; it lives in `liveReply` until the reply lands.
    private(set) var timelines: [String: [Event]] = [:]
    /// Agents waiting for the user's permission, oldest first.
    private(set) var approvals: [Approval] = []
    /// What each code job changed in its worktree, loaded when the job is shown.
    private(set) var changes: [String: Changes] = [:]
    /// Questions agents are waiting on, oldest first.
    private(set) var questions: [UserQuestion] = []
    /// What the user picked for requests whose answer the engine has not confirmed yet.
    private(set) var chosenAnswers: [String: ApprovalAnswer] = [:]
    /// Jobs whose last reply asks the user something, with that question.
    private(set) var replyQuestions: [String: Event] = [:]
    /// Terminals of each job, from their open and exit events.
    private(set) var terminals: [String: [TerminalInfo]] = [:]
    /// Jobs shown as a Desk instead of a timeline, by the user's choice.
    var deskJobs: [String: Bool] = [:]
    /// Terminals the user closed; they leave the Desk.
    var closedTerminals: Set<String> = []
    /// The Desk's size the last time it was laid out, to start new terminals at their tile's size.
    var deskSize: CGSize = .zero
    /// Called for each new permission request, so it can be announced outside the app.
    var onApproval: ((Approval) -> Void)?
    /// Called when a request is answered or expires, so its announcement can be withdrawn.
    var onApprovalClosed: ((String) -> Void)?
    var onQuestion: ((UserQuestion) -> Void)?
    var onReplyQuestion: ((Event) -> Void)?
    var onQuestionClosed: ((String) -> Void)?
    var selection: SidebarItem?
    /// The job whose worktree changes are being reviewed, shown as a sheet.
    var review: ChangesReview?
    /// Failure of something the user asked for (stop, correct, restart), shown as an alert.
    var actionError: String?
    /// Last failed refresh; refreshes retry on their own, so this is only for diagnostics.
    private(set) var refreshError: String?

    private let link = EngineLink()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var connectedBefore = false
    /// Parts to fetch in the next refresh; bursts of events share one.
    @ObservationIgnored private var refreshParts: Refresh = []
    /// Only the latest refresh writes, so an older one finishing late never undoes a newer one.
    @ObservationIgnored private var refreshGeneration = 0
    /// Counts approval and question events, to tell whether one arrived while a refresh was out.
    @ObservationIgnored private var requestEpoch = 0
    /// Runs the conductor delegated; their text belongs to their tile, not to the job's reply.
    @ObservationIgnored private var delegatedRuns: Set<String> = []
    /// Runs whose reply already streamed into their transcript.
    @ObservationIgnored private var streamedRuns: Set<String> = []
    /// Ids of the stored events each loaded timeline holds, so one that comes twice is skipped at once.
    @ObservationIgnored private var seenEvents: [String: Set<Int64>] = [:]
    /// Streamed reply of each job until the stored reply lands, and what each agent run printed (ANSI)
    /// for the Desk. Kept out of observation: each one is observed on its own.
    @ObservationIgnored private var replies: [String: LiveText] = [:]
    @ObservationIgnored private var transcripts: [String: LiveText] = [:]
    /// The job of each run with a transcript, to let it go with its job.
    @ObservationIgnored private var runJobs: [String: String] = [:]
    /// Streamed text not drawn yet: tokens arrive many times a second and are drawn in batches.
    @ObservationIgnored private var pendingReplies: [String: String] = [:]
    @ObservationIgnored private var pendingTranscripts: [String: String] = [:]
    @ObservationIgnored private var flushScheduled = false
    /// Jobs whose timeline was loaded or touched, most recent last; old finished ones are let go.
    @ObservationIgnored private var recentJobs: [String] = []
    static let keptTimelines = 20
    /// Jobs a conductor led, which open as a Desk.
    @ObservationIgnored private var conductedJobs: Set<String> = []
    /// When each run's last tool finished and when it last wrote, for the line saying what it does now.
    /// Read by a view that redraws every second, so they need no observation.
    @ObservationIgnored private var toolFinishedAt: [String: Date] = [:]
    @ObservationIgnored private var wroteAt: [String: Date] = [:]

    /// What a refresh fetches.
    nonisolated struct Refresh: OptionSet, Sendable {
        let rawValue: Int
        static let jobs = Refresh(rawValue: 1 << 0)
        static let decisions = Refresh(rawValue: 1 << 1)
        static let status = Refresh(rawValue: 1 << 2)
        static let memory = Refresh(rawValue: 1 << 3)
        static let settings = Refresh(rawValue: 1 << 4)
        static let requests = Refresh(rawValue: 1 << 5)
        static let projects = Refresh(rawValue: 1 << 6)
        static let schedules = Refresh(rawValue: 1 << 7)
        static let all: Refresh = [.jobs, .decisions, .status, .memory, .settings, .requests, .projects, .schedules]
    }

    func start() {
        guard !started else { return }
        started = true
        Task { await listen() }
    }

    private func listen() async {
        for await update in link.updates() {
            switch update {
            case .connected:
                connection = .online
                // Events sent while the app was away are gone: what was streaming is reloaded.
                if connectedBefore { resync() }
                connectedBefore = true
                await refresh()
            case .disconnected:
                connection = .offline
            case .event(let event):
                apply(event)
            }
        }
    }

    private func apply(_ event: Event) {
        let run = event.data?["run"]?.string
        switch event.kind {
        case .text:
            stream(event.text ?? "", jobID: event.jobID, run: run)
            return
        case .progress:
            if let run { toolFinishedAt[run] = .now }
            return
        case .terminal where event.data?["output"] != nil:
            applyTerminal(event)
            return
        default:
            break
        }
        // A stored event can arrive twice: live, and in a timeline loaded meanwhile.
        if let id = event.id, !seenEvents[event.jobID, default: []].insert(id).inserted { return }
        switch event.kind {
        case .terminal:
            applyTerminal(event)
        case .run:
            if event.data?["role"]?.string == RunRole.delegate.rawValue, let run { delegatedRuns.insert(run) }
            if event.data?["role"]?.string == RunRole.conductor.rawValue { conductedJobs.insert(event.jobID) }
            // A run that ended without its reply (a failure before a retry) leaves nothing to keep streaming.
            if event.data?["state"]?.string != "started", let run, !delegatedRuns.contains(run) { endReply(event.jobID) }
        case .question where event.data?["state"]?.string == "reply":
            replyQuestions[event.jobID] = event
            onReplyQuestion?(event)
        case .question:
            requestEpoch += 1
            applyQuestion(event)
        case .input:
            if replyQuestions.removeValue(forKey: event.jobID) != nil { onQuestionClosed?("reply-" + event.jobID) }
        case .reply:
            if run.map({ !delegatedRuns.contains($0) }) ?? true { endReply(event.jobID) }
        case .status:
            if JobStatus(rawValue: event.text ?? "")?.isFinal == true { endReply(event.jobID) }
        case .approval:
            requestEpoch += 1
            applyApproval(event)
        case .changes:
            Task { await loadChanges(event.jobID) }
        default:
            break
        }
        timelines[event.jobID, default: []].append(event)
        touch(event.jobID)
        if let run, let line = RunTranscript.line(for: event, streamed: streamedRuns.contains(run)) {
            flushTranscript(run)
            transcript(run, jobID: event.jobID).append(line)
        }
        switch event.kind {
        case .status:
            scheduleRefresh([.jobs, .status])
            if JobStatus(rawValue: event.text ?? "")?.isFinal == true { trimMemory() }
        case .decision: scheduleRefresh([.jobs, .decisions])
        case .capsule, .changes: scheduleRefresh(.jobs)
        case .proposal: scheduleRefresh(.memory)
        default: break
        }
    }

    // MARK: Streaming

    /// The streamed reply of a job, drawn by the view that shows it.
    func liveReply(_ jobID: String) -> LiveText {
        if let live = replies[jobID] { return live }
        let live = LiveText()
        replies[jobID] = live
        return live
    }

    /// What an agent run printed so far, as terminal text.
    func transcript(_ run: String) -> LiveText {
        if let live = transcripts[run] { return live }
        let live = LiveText()
        transcripts[run] = live
        return live
    }

    private func transcript(_ run: String, jobID: String) -> LiveText {
        runJobs[run] = jobID
        return transcript(run)
    }

    private func stream(_ text: String, jobID: String, run: String?) {
        wroteAt[run ?? jobID] = .now
        if let run {
            runJobs[run] = jobID
            pendingTranscripts[run, default: ""] += RunTranscript.terminalText(text)
            streamedRuns.insert(run)
        }
        if run.map({ !delegatedRuns.contains($0) }) ?? true { pendingReplies[jobID, default: ""] += text }
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            flushStreams()
        }
    }

    /// Draws the streamed text that piled up since the last batch.
    private func flushStreams() {
        flushScheduled = false
        for (jobID, text) in pendingReplies { liveReply(jobID).append(text) }
        for (run, text) in pendingTranscripts { transcript(run).append(text) }
        pendingReplies.removeAll()
        pendingTranscripts.removeAll()
    }

    /// A line from a stored event goes after the text the run streamed before it.
    private func flushTranscript(_ run: String) {
        if let text = pendingTranscripts.removeValue(forKey: run) { transcript(run).append(text) }
    }

    private func endReply(_ jobID: String) {
        pendingReplies[jobID] = nil
        replies[jobID]?.clear()
    }

    /// After a reconnect: streams cut off midway are dropped, and the timelines, terminals and
    /// requests shown are loaded again from the engine.
    private func resync() {
        pendingReplies.removeAll()
        for live in replies.values { live.clear() }
        TerminalStreams.shared.resetAll()
        let loaded = recentJobs
        Task {
            for jobID in loaded { await loadTimeline(jobID) }
        }
    }

    /// Lets go of the timelines of finished jobs nobody looked at for a while; opening one loads it again.
    private func trimMemory() {
        guard recentJobs.count > Self.keptTimelines else { return }
        let keep = Set(recentJobs.suffix(Self.keptTimelines)).union(jobs.filter { $0.status == .running }.map(\.id))
        let selected: String? = if case .job(let id) = selection { id } else { nil }
        for jobID in recentJobs where !keep.contains(jobID) && jobID != selected {
            timelines[jobID] = nil
            seenEvents[jobID] = nil
            replies[jobID] = nil
            changes[jobID] = nil
        }
        let dropped = Set(recentJobs).subtracting(timelines.keys)
        for (run, jobID) in runJobs where dropped.contains(jobID) {
            transcripts[run] = nil
            runJobs[run] = nil
            streamedRuns.remove(run)
        }
        recentJobs.removeAll { dropped.contains($0) }
    }

    private func touch(_ jobID: String) {
        if recentJobs.last == jobID { return }
        recentJobs.removeAll { $0 == jobID }
        recentJobs.append(jobID)
    }

    private func applyApproval(_ event: Event) {
        if let approval = Approval(event: event) {
            guard !approvals.contains(where: { $0.id == approval.id }) else { return }
            approvals.append(approval)
            onApproval?(approval)
        } else if let id = event.data?["approval"]?.string {
            approvals.removeAll { $0.id == id }
            chosenAnswers[id] = nil
            onApprovalClosed?(id)
        }
    }

    private func applyQuestion(_ event: Event) {
        if let question = UserQuestion(event: event) {
            guard !questions.contains(where: { $0.id == question.id }) else { return }
            questions.append(question)
            onQuestion?(question)
        } else if let id = event.data?["question"]?.string {
            questions.removeAll { $0.id == id }
            onQuestionClosed?(id)
        }
    }

    private func applyTerminal(_ event: Event) {
        guard let id = event.data?["terminal"]?.string else { return }
        if let output = event.data?["output"]?.string, let bytes = Data(base64Encoded: output) {
            TerminalStreams.shared.deliver(id, sequence: event.data?["seq"]?.int ?? 0, bytes: [UInt8](bytes))
            return
        }
        guard let raw = event.data?["info"]?.compactText,
              let info = try? JSONDecoder().decode(TerminalInfo.self, from: Data(raw.utf8)) else { return }
        var list = terminals[event.jobID, default: []]
        if let index = list.firstIndex(where: { $0.id == id }) { list[index] = info } else { list.append(info) }
        terminals[event.jobID] = list
    }

    /// Bursts of events (a decision, then a status) cause a single refresh of what they touched.
    private func scheduleRefresh(_ parts: Refresh) {
        let idle = refreshParts.isEmpty
        refreshParts.formUnion(parts)
        guard idle else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            let parts = refreshParts
            refreshParts = []
            await refresh(parts)
        }
    }

    func refresh(_ parts: Refresh = .all) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let epoch = requestEpoch
        var jobsRequest = Request(op: .jobs)
        jobsRequest.limit = 200
        var decisionsRequest = Request(op: .decisions)
        decisionsRequest.limit = 200
        do {
            async let jobs = parts.contains(.jobs) ? link.call(jobsRequest).jobs : nil
            async let decisions = parts.contains(.decisions) ? link.call(decisionsRequest).decisions : nil
            async let status = parts.contains(.status) ? link.call(Request(op: .status)).status : nil
            async let proposals = parts.contains(.memory) ? link.call(Request(op: .proposals)).proposals : nil
            async let knowledge = parts.contains(.memory) ? link.call(Request(op: .knowledge)).knowledge : nil
            async let settings = parts.contains(.settings) ? link.call(Request(op: .settings)).settings : nil
            async let approvals = parts.contains(.requests) ? link.call(Request(op: .approvals)).approvals : nil
            async let questions = parts.contains(.requests) ? link.call(Request(op: .questions)).questions : nil
            async let projects = parts.contains(.projects) ? link.call(Request(op: .projects)).projects : nil
            async let deleted = parts.contains(.jobs) ? link.call(Request(op: .deletedJobs)).jobs : nil
            async let schedules = parts.contains(.schedules) ? link.call(Request(op: .schedules)).schedules : nil
            let fetched = try await (jobs: jobs, decisions: decisions, status: status, proposals: proposals,
                                     knowledge: knowledge, settings: settings, approvals: approvals, questions: questions,
                                     projects: projects, deleted: deleted, schedules: schedules)
            // A newer refresh is out and writes what it fetched; what only this one fetched comes again.
            guard generation == refreshGeneration else {
                scheduleRefresh(parts)
                return
            }
            if parts.contains(.jobs) {
                self.jobs = fetched.jobs ?? []
                self.deletedJobs = fetched.deleted ?? []
            }
            if parts.contains(.decisions) { self.decisions = fetched.decisions ?? [] }
            if parts.contains(.status) { self.status = fetched.status }
            if parts.contains(.memory) {
                self.proposals = fetched.proposals ?? []
                self.knowledge = fetched.knowledge ?? []
            }
            if parts.contains(.settings) { self.settings = fetched.settings }
            if parts.contains(.projects) { self.projects = fetched.projects ?? [] }
            if parts.contains(.schedules) { self.schedules = fetched.schedules ?? [] }
            if parts.contains(.requests) {
                // A request that opened or closed while the lists were out is newer than they are.
                if epoch == requestEpoch {
                    reconcile(approvals: fetched.approvals ?? [], questions: fetched.questions ?? [])
                } else {
                    scheduleRefresh(.requests)
                }
            }
            refreshError = nil
        } catch {
            refreshError = error.localizedDescription
        }
    }

    /// Takes a request off the screen as soon as the user answers it, so a second click has nothing to
    /// answer; the engine's event confirms it, and a failed answer brings it back with a refresh.
    func settle(request id: String, answer: ApprovalAnswer? = nil) {
        if let answer { chosenAnswers[id] = answer }
        approvals.removeAll { $0.id == id }
        questions.removeAll { $0.id == id }
    }

    /// Takes the engine's lists of waiting requests, withdrawing the announcements of those gone.
    private func reconcile(approvals fetched: [Approval], questions asked: [UserQuestion]) {
        let closedApprovals = Set(approvals.map(\.id)).subtracting(fetched.map(\.id))
        let closedQuestions = Set(questions.map(\.id)).subtracting(asked.map(\.id))
        approvals = fetched
        questions = asked
        closedApprovals.forEach { onApprovalClosed?($0) }
        closedQuestions.forEach { onQuestionClosed?($0) }
    }

    // MARK: Queries

    func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    func timeline(_ id: String) -> [Event] { timelines[id] ?? [] }

    var runningJobs: [Job] { jobs.filter { $0.status == .running } }

    /// Jobs with an agent waiting for the user's answer.
    var waitingJobIDs: Set<String> { Set(approvals.map(\.jobID) + questions.map(\.jobID) + replyQuestions.keys) }

    func approvals(of jobID: String) -> [Approval] { approvals.filter { $0.jobID == jobID } }

    func questions(of jobID: String) -> [UserQuestion] { questions.filter { $0.jobID == jobID } }

    /// The agent answering the user in a running job, which messages from the composer go to.
    func workingAgent(of jobID: String) -> Destination? {
        guard job(jobID)?.status == .running else { return nil }
        return AgentRun.latestTurn(timeline(jobID)).last { !$0.isDelegated && $0.state == .running }?.destination
    }

    /// What a running job's agent (or one given run of it) is doing right now.
    func activity(of jobID: String, run: String? = nil) -> TurnActivity? {
        guard job(jobID)?.status == .running else { return nil }
        let waiting = approvals.contains { $0.jobID == jobID && (run == nil || $0.run == run) }
            || questions.contains { $0.jobID == jobID && (run == nil || $0.run == run) }
        return TurnActivity.current(events: timeline(jobID), run: run, waitingOnUser: waiting,
                                    toolFinished: { self.toolFinishedAt[$0] }, wrote: { self.wroteAt[$0] })
    }

    /// Whether the job opens as a Desk: the user's choice, or when agents worked on it in parallel.
    func showsDesk(_ jobID: String) -> Bool {
        if let choice = deskJobs[jobID] { return choice }
        return !(terminals[jobID] ?? []).isEmpty || conductedJobs.contains(jobID)
    }

    /// Folders of recent jobs, newest first, used to guess the project from a window title.
    var recentFolders: [String] {
        var seen = Set<String>()
        return jobs.compactMap(\.cwd).filter { seen.insert($0).inserted }
    }

    // MARK: Actions

    func loadTimeline(_ id: String) async {
        var request = Request(op: .job)
        request.jobID = id
        guard let response = try? await link.call(request), let stored = response.events else { return }
        // Keep live events that arrived while the stored ones were loading.
        let storedIDs = Set(stored.compactMap(\.id))
        let pending = timeline(id).filter { $0.id.map { !storedIDs.contains($0) } ?? true }
        timelines[id] = stored + pending
        seenEvents[id] = storedIDs.union(pending.compactMap(\.id))
        if stored.contains(where: { $0.kind == .run && $0.data?["role"]?.string == RunRole.conductor.rawValue }) {
            conductedJobs.insert(id)
        }
        touch(id)
        if let job = response.job { upsert(job) }
        rebuildTranscripts(stored)
        await loadTerminals(id)
    }

    @discardableResult
    func submit(_ text: String, continuing jobID: String? = nil, destination: Destination? = nil,
                isPrivate: Bool = false, cwd: String? = nil, projectID: String? = nil, attachments: [String]? = nil,
                setsEffort: Bool = false, effort: ReasoningEffort? = nil, setsDestination: Bool = false) async throws -> Job {
        var request = Request(op: .submit)
        request.projectID = projectID
        request.text = text
        request.jobID = jobID
        request.destination = destination
        request.setsDestination = setsDestination
        request.isPrivate = isPrivate
        request.cwd = cwd
        request.follow = false
        request.attachments = attachments
        if setsEffort {
            request.setsEffort = true
            request.jobEffort = effort
        }
        guard let job = try await link.call(request).job else { throw KatusError("the engine did not start a job") }
        upsert(job)
        return job
    }

    func setDestination(_ destination: Destination?, jobID: String) async throws {
        var request = Request(op: .setDestination)
        request.jobID = jobID
        request.destination = destination
        if let job = try await link.call(request).job { upsert(job) }
    }

    func cancel(_ id: String) {
        Task {
            var request = Request(op: .cancel)
            request.jobID = id
            do {
                _ = try await link.call(request)
            } catch {
                actionError = "Could not stop the job: \(error.localizedDescription)"
            }
        }
    }

    func correct(_ decision: Decision, to destination: Destination) {
        guard let id = decision.id else { return }
        Task {
            var request = Request(op: .correct)
            request.decisionID = id
            request.destination = destination
            do {
                _ = try await link.call(request)
                await refresh(.decisions)
            } catch {
                actionError = "Could not save the correction: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Memory

    func searchMemory(_ query: String, scope: MemoryScope) async throws -> [MemoryHit] {
        var request = Request(op: .memorySearch)
        request.query = query
        request.scope = scope
        request.limit = 20
        return try await link.call(request).hits ?? []
    }

    func readMemory(_ reference: String) async throws -> String {
        var request = Request(op: .memoryRead)
        request.path = reference
        return try await link.call(request).text ?? ""
    }

    func resolve(_ proposal: Proposal, approve: Bool) {
        guard let id = proposal.id else { return }
        proposals.removeAll { $0.id == id }
        Task {
            var request = Request(op: .resolveProposal)
            request.itemID = id
            request.approve = approve
            do {
                _ = try await link.call(request)
            } catch {
                actionError = "Could not \(approve ? "save" : "discard") the memory: \(error.localizedDescription)"
            }
            await refresh(.memory)
        }
    }

    func forget(_ entry: Knowledge) {
        guard let id = entry.id else { return }
        knowledge.removeAll { $0.id == id }
        Task {
            var request = Request(op: .forgetKnowledge)
            request.itemID = id
            do {
                _ = try await link.call(request)
            } catch {
                actionError = "Could not delete it: \(error.localizedDescription)"
            }
            await refresh(.memory)
        }
    }

    // MARK: Settings

    func refreshSettings() async {
        await refresh(.settings)
    }

    func updateTelegram(_ telegram: TelegramSettings, token: String? = nil) async throws {
        var request = Request(op: .updateTelegram)
        request.telegram = telegram
        request.secret = token
        settings = try await link.call(request).settings
    }

    func importTelegramHermes() async throws {
        settings = try await link.call(Request(op: .importTelegramHermes)).settings
    }

    func updateAgents(_ agents: AgentSettings) {
        Task {
            var request = Request(op: .updateAgents)
            request.agents = agents
            do {
                settings = try await link.call(request).settings
            } catch {
                actionError = "Could not save the agent settings: \(error.localizedDescription)"
            }
        }
    }

    /// Opens the oMLX app, which starts its server, then checks again once it had time to come up.
    func openOMLX() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.omlx") else {
            actionError = "oMLX is not installed. Get it at omlx.app or turn off local models."
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        Task {
            for delay in [3, 8, 15] {
                try? await Task.sleep(for: .seconds(delay))
                await refresh(.status)
                if status?.omlxOnline == true { return }
            }
        }
    }

    /// Saves the key in the engine; an empty key removes it.
    func loadSandboxStatus() async {
        sandboxStatus = try? await link.call(Request(op: .sandboxStatus)).sandbox
    }

    func setClaudeToken(_ token: String) async throws {
        var request = Request(op: .setClaudeToken)
        request.secret = token
        settings = try await link.call(request).settings
    }

    func setOpenRouterKey(_ key: String) async throws {
        var request = Request(op: .setOpenRouterKey)
        request.secret = key
        settings = try await link.call(request).settings
        await refresh([.settings, .status])
    }

    func transcribe(_ wav: Data) async throws -> String {
        var request = Request(op: .transcribe)
        request.audio = wav.base64EncodedString()
        return try await link.call(request).text ?? ""
    }

    /// Restarts the LaunchAgent installed by `katus install`.
    func restartEngine() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(getuid())/dev.katus.engine"]
        do {
            try process.run()
            connection = .connecting
        } catch {
            actionError = "Could not start the engine. Run `katus install` in a terminal. (\(error.localizedDescription))"
        }
    }

    /// Transcripts of runs that finished before the app saw them, from their stored events.
    /// Runs already streaming keep their live text, which the stored events do not have.
    /// Events from before runs were tagged belong to the run that was open when they happened.
    private func rebuildTranscripts(_ events: [Event]) {
        var rebuilt: [String: String] = [:]
        var open: String?
        for event in events {
            if event.kind == .run, let run = event.data?["run"]?.string {
                if event.data?["state"]?.string == "started" { open = run } else if open == run { open = nil }
                if event.data?["role"]?.string == RunRole.delegate.rawValue { delegatedRuns.insert(run) }
            }
            guard let run = event.data?["run"]?.string ?? open, transcripts[run] == nil else { continue }
            if let line = RunTranscript.line(for: event, streamed: false) {
                rebuilt[run, default: ""] += line
                runJobs[run] = event.jobID
            }
        }
        for (run, text) in rebuilt { transcript(run).append(text) }
    }

    func setTerminals(_ list: [TerminalInfo], for jobID: String) {
        terminals[jobID] = list
    }

    /// One request to the engine, for the extensions in other files.
    func call(_ request: Request) async throws -> Response {
        try await link.call(request)
    }

    func setChanges(_ value: Changes?, for jobID: String) {
        changes[jobID] = value
    }

    func upsert(_ job: Job) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }
}
