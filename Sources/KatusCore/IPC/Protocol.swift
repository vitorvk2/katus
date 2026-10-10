import Foundation

/// Newline-delimited JSON over the engine's Unix socket.
public enum Operation: String, Codable, Sendable {
    case submit
    case jobs
    case job
    case cancel
    case subscribe
    case status
    case decisions
    case correct
    case transcribe
    case memorySearch
    case memoryRead
    case memoryWrite
    case memorySync
    case proposals
    case resolveProposal
    case knowledge
    case forgetKnowledge
    case settings
    case updateAgents
    case setOpenRouterKey
    case approvals
    case answerApproval
    case changes
    case merge
    case pullRequest
    case discard
    case questions
    case answerQuestion
    /// A message for the agent working on a job right now.
    case steer
    case folderRules
    case saveFolderRule
    /// The rules in force for `path`, as the guard sees them.
    case folderPolicy
    /// What the guard would do with a command (`text`) run in `path`, without running it.
    case guardCheck
}

public struct Request: Codable, Sendable {
    public var op: Operation
    public var text: String?
    public var jobID: String?
    /// Continue the most recently updated job.
    public var continueLatest: Bool?
    public var destination: Destination?
    public var isPrivate: Bool?
    public var cwd: String?
    /// Stream the job's events until it finishes.
    public var follow: Bool?
    public var limit: Int?
    public var decisionID: Int64?
    /// Base64 WAV for `transcribe`.
    public var audio: String?
    // Memory
    public var query: String?
    public var scope: MemoryScope?
    /// Vault-qualified note, e.g. `Notes/memoria/Perfil.md`.
    public var path: String?
    public var title: String?
    public var content: String?
    public var aboutUser: Bool?
    public var approve: Bool?
    /// Proposal or knowledge id.
    public var itemID: Int64?
    public var agents: AgentSettings?
    /// OpenRouter key for `setOpenRouterKey`; empty removes it.
    public var secret: String?
    public var approvalID: String?
    public var answer: ApprovalAnswer?
    public var questionID: String?
    /// Answers by question text; nil leaves the question unanswered.
    public var answers: QuestionAnswers?
    public var rule: FolderRule?

    public init(op: Operation) { self.op = op }
}

public enum ResponseKind: String, Codable, Sendable {
    case ok
    case error
    case event
    case end
}

public struct Response: Codable, Sendable {
    public var kind: ResponseKind
    public var error: String?
    public var event: Event?
    public var job: Job?
    public var jobs: [Job]?
    public var events: [Event]?
    public var decisions: [Decision]?
    public var status: EngineStatus?
    public var text: String?
    public var hits: [MemoryHit]?
    public var proposals: [Proposal]?
    public var knowledge: [Knowledge]?
    public var memory: MemoryStats?
    public var settings: SettingsInfo?
    public var approvals: [Approval]?
    public var answer: ApprovalAnswer?
    public var changes: Changes?
    public var questions: [UserQuestion]?
    public var rules: [FolderRule]?
    public var policy: FolderPolicyInfo?
    public var verdict: GuardCheck?

    public init(kind: ResponseKind) { self.kind = kind }

    public static func failure(_ message: String) -> Response {
        var r = Response(kind: .error)
        r.error = message
        return r
    }
}

public enum Wire {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
}

/// A folder's rules in force, for the app and the terminal.
public struct FolderPolicyInfo: Codable, Sendable, Equatable {
    public var level: TrustLevel
    public var notes: [String]
    /// Which project instruction files the guard reads there.
    public var instructionFiles: [String]
}

/// A dry run of the guard, for `katus guard`.
public struct GuardCheck: Codable, Sendable, Equatable {
    public var decision: GuardDecision
    public var reason: String
    public var source: GuardSource
}
