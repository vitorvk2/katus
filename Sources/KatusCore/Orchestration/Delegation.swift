import Foundation

/// How hard a delegated task is, which picks the model inside each agent.
public enum Effort: String, Codable, Sendable, CaseIterable {
    case low
    case medium
    case high
}

/// A subtask the conductor handed to another agent, as the conductor and the app see it.
public struct Delegation: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        case running
        case done
        case failed
        case cancelled
    }

    /// The run id, shared with the run events of the agent doing it.
    public var id: String
    public var jobID: String
    public var title: String
    public var task: String
    public var destination: Destination
    public var model: String?
    public var effort: Effort?
    public var state: State
    public var reply: String?
    public var error: String?
    /// The branch of its own worktree, when it got one.
    public var branch: String?
    /// What it changed there, e.g. "3 files, +40 −2".
    public var changes: String?
    public var startedAt: Date
    public var endedAt: Date?

    /// What the conductor reads back from `wait_for` and `list_agents`.
    public var report: String {
        var head = "\(id) · \(destination.rawValue)"
        if let model { head += " (\(model))" }
        head += " · \(state.rawValue) · \(title)"
        var lines = [head]
        if let branch { lines.append("Branch: \(branch)" + (changes.map { ", \($0)" } ?? ", no changes")) }
        if let error { lines.append("Error: \(error)") }
        if let reply, !reply.isEmpty {
            lines.append("Reply:\n" + (reply.count > 6000 ? String(reply.prefix(6000)) + "\n…" : reply))
        }
        return lines.joined(separator: "\n")
    }
}
