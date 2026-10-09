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

/// Holds approval requests until the user answers them in the app or the terminal.
/// A request is opened before anyone hears about it, so an answer that arrives
/// before the agent starts waiting is kept instead of lost.
actor ApprovalBroker {
    private var open: [String: Approval] = [:]
    private var waiters: [String: CheckedContinuation<ApprovalAnswer, Never>] = [:]
    private var early: [String: ApprovalAnswer] = [:]
    /// Jobs where the user chose "allow all".
    private var trusted: Set<String> = []

    func isTrusted(_ jobID: String) -> Bool { trusted.contains(jobID) }

    func open(_ approval: Approval) {
        open[approval.id] = approval
    }

    /// Suspends until the approval is answered or expires.
    func wait(_ id: String) async -> ApprovalAnswer {
        if let answer = early.removeValue(forKey: id) { return answer }
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
        }
    }

    /// Returns the approval it answered, or nil when it was no longer open.
    @discardableResult
    func answer(_ id: String, with answer: ApprovalAnswer) -> Approval? {
        guard let approval = open.removeValue(forKey: id) else { return nil }
        if answer == .allowJob { trusted.insert(approval.jobID) }
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.resume(returning: answer)
        } else {
            early[id] = answer
        }
        return approval
    }

    /// Expires every open request of a job, used when the job stops.
    func expireAll(jobID: String) -> [Approval] {
        let ids = open.values.filter { $0.jobID == jobID }.map(\.id)
        return ids.compactMap { answer($0, with: .expired) }
    }

    var pending: [Approval] {
        open.values.sorted { $0.createdAt < $1.createdAt }
    }
}
