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
    private(set) var decisions: [Decision] = []
    /// Memories the local model proposed, waiting for a decision.
    private(set) var proposals: [Proposal] = []
    /// What agents learned, kept by Katus.
    private(set) var knowledge: [Knowledge] = []
    /// Agent switches and whether an OpenRouter key is saved.
    private(set) var settings: SettingsInfo?
    /// Stored events per job. Streamed text is not stored; it lives in `liveText` until the reply lands.
    private(set) var timelines: [String: [Event]] = [:]
    private(set) var liveText: [String: String] = [:]
    /// Agents waiting for the user's permission, oldest first.
    private(set) var approvals: [Approval] = []
    /// What each code job changed in its worktree, loaded when the job is shown.
    private(set) var changes: [String: Changes] = [:]
    /// Called for each new permission request, so it can be announced outside the app.
    var onApproval: ((Approval) -> Void)?
    /// Called when a request is answered or expires, so its announcement can be withdrawn.
    var onApprovalClosed: ((String) -> Void)?
    var selection: SidebarItem?
    /// The job whose worktree changes are being reviewed, shown as a sheet.
    var review: ChangesReview?
    /// Failure of something the user asked for (stop, correct, restart), shown as an alert.
    var actionError: String?
    /// Last failed refresh; refreshes retry on their own, so this is only for diagnostics.
    private(set) var refreshError: String?

    private let link = EngineLink()
    private var started = false
    private var refreshScheduled = false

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
                await refresh()
            case .disconnected:
                connection = .offline
            case .event(let event):
                apply(event)
            }
        }
    }

    private func apply(_ event: Event) {
        switch event.kind {
        case .text:
            liveText[event.jobID, default: ""] += event.text ?? ""
            return
        case .reply:
            liveText[event.jobID] = nil
        case .status:
            if JobStatus(rawValue: event.text ?? "")?.isFinal == true { liveText[event.jobID] = nil }
        case .approval:
            applyApproval(event)
        case .changes:
            Task { await loadChanges(event.jobID) }
        default:
            break
        }
        var events = timelines[event.jobID, default: []]
        if let id = event.id, events.contains(where: { $0.id == id }) { return }
        events.append(event)
        timelines[event.jobID] = events
        if [.status, .decision, .capsule, .proposal, .changes].contains(event.kind) { scheduleRefresh() }
    }

    private func applyApproval(_ event: Event) {
        if let approval = Approval(event: event) {
            guard !approvals.contains(where: { $0.id == approval.id }) else { return }
            approvals.append(approval)
            onApproval?(approval)
        } else if let id = event.data?["approval"]?.string {
            approvals.removeAll { $0.id == id }
            onApprovalClosed?(id)
        }
    }

    /// Bursts of events (a decision, then a status) cause a single refresh.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            refreshScheduled = false
            await refresh()
        }
    }

    func refresh() async {
        var jobsRequest = Request(op: .jobs)
        jobsRequest.limit = 200
        var decisionsRequest = Request(op: .decisions)
        decisionsRequest.limit = 200
        do {
            async let jobs = link.call(jobsRequest).jobs
            async let decisions = link.call(decisionsRequest).decisions
            async let status = link.call(Request(op: .status)).status
            async let proposals = link.call(Request(op: .proposals)).proposals
            async let knowledge = link.call(Request(op: .knowledge)).knowledge
            async let settings = link.call(Request(op: .settings)).settings
            async let approvals = link.call(Request(op: .approvals)).approvals
            self.jobs = try await jobs ?? []
            self.decisions = try await decisions ?? []
            self.status = try await status
            self.proposals = try await proposals ?? []
            self.knowledge = try await knowledge ?? []
            self.settings = try await settings
            self.approvals = try await approvals ?? []
            refreshError = nil
        } catch {
            refreshError = error.localizedDescription
        }
    }

    // MARK: Queries

    func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    func timeline(_ id: String) -> [Event] { timelines[id] ?? [] }

    var runningJobs: [Job] { jobs.filter { $0.status == .running } }

    /// Jobs with an agent waiting for the user's answer.
    var waitingJobIDs: Set<String> { Set(approvals.map(\.jobID)) }

    func approvals(of jobID: String) -> [Approval] { approvals.filter { $0.jobID == jobID } }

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
        if let job = response.job { upsert(job) }
    }

    @discardableResult
    func submit(_ text: String, continuing jobID: String? = nil, destination: Destination? = nil,
                isPrivate: Bool = false, cwd: String? = nil) async throws -> Job {
        var request = Request(op: .submit)
        request.text = text
        request.jobID = jobID
        request.destination = destination
        request.isPrivate = isPrivate
        request.cwd = cwd
        request.follow = false
        guard let job = try await link.call(request).job else { throw KatusError("the engine did not start a job") }
        upsert(job)
        return job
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
                await refresh()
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
            await refresh()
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
            await refresh()
        }
    }

    // MARK: Settings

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
                await refresh()
                if status?.omlxOnline == true { return }
            }
        }
    }

    /// Saves the key in the engine; an empty key removes it.
    func setOpenRouterKey(_ key: String) async throws {
        var request = Request(op: .setOpenRouterKey)
        request.secret = key
        settings = try await link.call(request).settings
        await refresh()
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

    /// One request to the engine, for the extensions in other files.
    func call(_ request: Request) async throws -> Response {
        try await link.call(request)
    }

    func setChanges(_ value: Changes?, for jobID: String) {
        changes[jobID] = value
    }

    private func upsert(_ job: Job) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }
}
