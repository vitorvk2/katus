import Foundation

/// Where a request can be sent.
public enum Destination: String, Codable, CaseIterable, Sendable {
    case local
    case heavy
    case openrouter
    case claude
    case codex
    case agy
    case conductor

    /// Accepts the English names plus the Portuguese aliases used when typing or speaking.
    public init?(alias: String) {
        switch alias.lowercased() {
        case "local", "leve", "light": self = .local
        case "heavy", "pesado": self = .heavy
        case "openrouter", "or", "free": self = .openrouter
        case "claude": self = .claude
        case "codex": self = .codex
        case "agy", "gemini", "antigravity": self = .agy
        case "conductor", "regente": self = .conductor
        default: return nil
        }
    }

    /// Leaves the Mac.
    public var isCloud: Bool { self != .local && self != .heavy }

    /// Runs as a CLI process (heavier on memory and quota).
    public var isCLI: Bool { self == .claude || self == .codex || self == .agy || self == .conductor }
}

public enum JobStatus: String, Codable, Sendable {
    case running
    case done
    case failed
    case cancelled

    public var isFinal: Bool { self != .running }
}

/// A folder of jobs the user keeps together, like the conversations of one piece of work.
public struct Project: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = Job.newID(), name: String) {
        self.id = id
        self.name = name
        self.createdAt = .now
        self.updatedAt = .now
    }
}

/// One unit of work. A new invocation always starts a new job with empty context.
public struct Job: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var status: JobStatus
    public var isPrivate: Bool
    public var cwd: String?
    public var lastDestination: Destination?
    /// Explicit choice for this conversation; nil keeps automatic routing.
    public var preferredDestination: Destination?
    public var capsule: String?
    /// Set while a code job runs in its own git worktree.
    public var worktree: Worktree?
    /// The project the job belongs to, if the user put it in one.
    public var projectID: String?
    /// The schedule that started the job, for a job Katus ran on its own.
    public var scheduleID: String?
    /// Its agents work in a Docker container that sees only the job's folders (`Sandbox`).
    public var sandboxed: Bool?
    /// The effort the user set for the job; its turns run with it until it is changed.
    public var effort: ReasoningEffort?

    public var isSandboxed: Bool { sandboxed == true }
    /// Set when the user deleted the job: it waits in Recently Deleted and is removed for good after
    /// `Job.deletionDays`.
    public var deletedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String, title: String, isPrivate: Bool, cwd: String?, projectID: String? = nil) {
        self.id = id
        self.title = title
        self.status = .running
        self.isPrivate = isPrivate
        self.cwd = cwd
        self.projectID = projectID
        self.createdAt = .now
        self.updatedAt = .now
    }

    /// How long a deleted job can still be restored.
    public static let deletionDays = 7

    /// When a deleted job goes for good.
    public var purgeDate: Date? {
        deletedAt.map { $0.addingTimeInterval(TimeInterval(Self.deletionDays * 86_400)) }
    }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    }

    /// Placeholder title until the gatekeeper or the capsule provide a better one.
    public static func placeholderTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 60 ? String(line.prefix(57)) + "..." : line
    }
}

public enum EventKind: String, Codable, Sendable {
    case input
    case decision
    case session
    case text
    case tool
    case usage
    case reply
    case warning
    /// Live only, never stored: an agent's tool finished.
    case progress
    /// The conversation was folded into a summary (`/compact`); its text is the summary.
    case compact
    case error
    case status
    case capsule
    /// The local model proposed memories after this job (text is how many).
    case proposal
    /// An agent run started or ended (data: run, parent, role, state, model). The Desk draws these.
    case run
    /// An agent asked for permission (data.state pending), or the request was answered.
    case approval
    /// What the job changed in its worktree, or what happened to the branch (merged, pull request, discarded).
    case changes
    /// An agent asked the user something (data.state pending), the question was answered or expired,
    /// or a finished reply ends asking the user (state reply).
    case question
    /// A message the user sent to an agent while it was working.
    case steer
    /// A terminal opened or exited (stored), or its output (live only; data: terminal, output in base64, seq).
    case terminal
    /// The on-device model let a tool call through (data: tool, decision, source, reason), kept so the user can check it.
    case guarded
}

public struct Event: Codable, Sendable, Equatable {
    public var id: Int64?
    public var jobID: String
    public var ts: Date
    public var kind: EventKind
    public var destination: Destination?
    public var text: String?
    public var data: JSONValue?

    public init(jobID: String, kind: EventKind, destination: Destination? = nil, text: String? = nil, data: JSONValue? = nil) {
        self.jobID = jobID
        self.ts = .now
        self.kind = kind
        self.destination = destination
        self.text = text
        self.data = data
    }
}

/// Why an agent run happened, for the Desk's tree.
public enum RunRole: String, Codable, Sendable {
    /// Claude deciding who handles a long or mixed request.
    case conductor
    /// The agent the request was routed to.
    case agent
    /// The agent the conductor handed the request to.
    case delegate
    /// Another agent retrying after a rate limit.
    case retry
}

/// Which routing stage made the call.
public enum Stage: String, Codable, Sendable {
    case rule
    case gatekeeper
    case conductor
    case fallback
}

/// Persisted routing decision, kept so the user can correct it later.
public struct Decision: Codable, Sendable, Equatable {
    public var id: Int64?
    public var jobID: String
    public var input: String
    public var stage: Stage
    public var destination: Destination
    public var confidence: Double?
    public var reason: String
    public var latencyMs: Int
    public var correctedTo: Destination?
    public var ts: Date

    public init(jobID: String, input: String, stage: Stage, destination: Destination, confidence: Double?, reason: String, latencyMs: Int) {
        self.jobID = jobID
        self.input = String(input.prefix(500))
        self.stage = stage
        self.destination = destination
        self.confidence = confidence
        self.reason = reason
        self.latencyMs = latencyMs
        self.ts = .now
    }
}

/// Something an agent learned that helps future jobs (how to run a repo's tests, a convention).
/// Kept by Katus; facts about the user live in their vault instead.
public struct Knowledge: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64?
    public var title: String
    public var content: String
    public var jobID: String?
    public var createdAt: Date
    public var updatedAt: Date
}

public enum ProposalStatus: String, Codable, Sendable {
    case pending
    case approved
    case discarded
}

/// A memory the local model proposed after a job, waiting for the user's decision.
public struct Proposal: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64?
    public var title: String
    public var content: String
    /// Approved facts about the user go to their vault; the rest becomes knowledge.
    public var aboutUser: Bool
    public var jobID: String?
    public var createdAt: Date
    public var status: ProposalStatus

    public init(title: String, content: String, aboutUser: Bool, jobID: String?) {
        self.title = title
        self.content = content
        self.aboutUser = aboutUser
        self.jobID = jobID
        self.createdAt = .now
        self.status = .pending
    }
}

/// Native session id of an agent inside a job, so the same agent can resume it.
public struct AgentSession: Codable, Sendable {
    public var jobID: String
    public var destination: Destination
    public var session: String
    public var updatedAt: Date
}

public struct ChatMessage: Codable, Sendable, Equatable {
    public var role: String
    public var content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

extension Duration {
    public var milliseconds: Int {
        Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}

public struct KatusError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    public var description: String { message }
}

/// How hard an agent thinks on a job. Claude Code (and the conductor) and agy take it as `--effort`,
/// Codex per turn; the models that only write text have none.
public enum ReasoningEffort: String, Codable, Sendable, CaseIterable {
    case low, medium, high, xhigh, max

    public var label: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Max"
        }
    }

    /// Codex's models go up to xhigh.
    var codex: String { self == .max ? "xhigh" : rawValue }
}

extension Destination {
    /// Whether a job sent to it can be given an effort.
    public var takesEffort: Bool { self == .claude || self == .conductor || self == .codex || self == .agy }
}

extension Job {
    mutating func applyAgentChoice(destination: Destination?, setsDestination: Bool, text: String) {
        if let choice = Rules.analyze(text).forced ?? destination {
            preferredDestination = choice
        } else if setsDestination {
            preferredDestination = nil
        }
    }
}
