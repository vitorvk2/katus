import Foundation

/// An agent asking to do something its permissions do not cover, like running a command.
public struct Approval: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var jobID: String
    public var destination: Destination
    /// The agent's tool: Bash, shell, edit, WebFetch.
    public var tool: String
    /// The command, files or address in question.
    public var detail: String
    public var reason: String?
    public var createdAt: Date
    /// The run that asked, when several agents work on the job.
    public var run: String?

    public init(jobID: String, destination: Destination, tool: String, detail: String, reason: String? = nil) {
        self.id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        self.jobID = jobID
        self.destination = destination
        self.tool = tool
        self.detail = detail
        self.reason = reason
        self.createdAt = .now
    }
}

extension Approval {
    /// Rebuilds a pending request from the event that announced it.
    public init?(event: Event) {
        guard event.kind == .approval, event.data?["state"]?.string == "pending",
              let id = event.data?["approval"]?.string, let destination = event.destination else { return nil }
        self.id = id
        self.jobID = event.jobID
        self.destination = destination
        self.tool = event.data?["tool"]?.string ?? "tool"
        self.detail = event.text ?? ""
        self.reason = event.data?["reason"]?.string
        self.createdAt = event.ts
        self.run = event.data?["run"]?.string
    }
}

public enum ApprovalAnswer: String, Codable, Sendable, CaseIterable {
    case allow
    /// Allows this request and every later one in the same job.
    case allowJob
    case deny
    /// Nobody answered in time, or the job stopped; treated as a denial.
    case expired

    public var allows: Bool { self == .allow || self == .allowJob }
}

/// Something an agent waits on until the user answers it.
protocol Awaitable: Sendable {
    var id: String { get }
    var jobID: String { get }
    var createdAt: Date { get }
    var run: String? { get }
}

extension Approval: Awaitable {}

/// Holds requests until the user answers them in the app, a notification or the terminal.
/// A request is opened before anyone hears about it, so an answer that arrives before
/// the agent starts waiting is kept instead of lost.
actor Waitlist<Item: Awaitable, Answer: Sendable> {
    private var open: [String: Item] = [:]
    private var waiters: [String: CheckedContinuation<Answer, Never>] = [:]
    private var early: [String: Answer] = [:]

    func open(_ item: Item) {
        open[item.id] = item
    }

    /// Suspends until the request is answered or expires.
    func wait(_ id: String) async -> Answer {
        if let answer = early.removeValue(forKey: id) { return answer }
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
        }
    }

    /// Returns the request it answered, or nil when it was no longer open.
    @discardableResult
    func answer(_ id: String, with answer: Answer) -> Item? {
        guard let item = open.removeValue(forKey: id) else { return nil }
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.resume(returning: answer)
        } else {
            early[id] = answer
        }
        return item
    }

    /// Ends every open request of a job, used when the job stops.
    func expireAll(jobID: String, with answer: Answer) -> [Item] {
        let ids = open.values.filter { $0.jobID == jobID }.map(\.id)
        return ids.compactMap { self.answer($0, with: answer) }
    }

    /// Ends the open requests of one agent run, used when the run is over: nobody waits for them anymore.
    func expireAll(run: String, with answer: Answer) -> [Item] {
        let ids = open.values.filter { $0.run == run }.map(\.id)
        let expired = ids.compactMap { self.answer($0, with: answer) }
        for id in ids { early[id] = nil }
        return expired
    }

    var pending: [Item] {
        open.values.sorted { $0.createdAt < $1.createdAt }
    }

    /// Whether a run is waiting on the user right now.
    func isWaiting(run: String) -> Bool {
        open.values.contains { $0.run == run }
    }
}
