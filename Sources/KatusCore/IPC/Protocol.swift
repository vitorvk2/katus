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
    case setDestination
    case settings
    case updateAgents
    case updateTelegram
    case importTelegramHermes
    case sendTelegramFile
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
    case projects
    /// Creates a project named `title`, or renames the one in `projectID`.
    case saveProject
    case deleteProject
    /// Puts the job in `projectID`, or takes it out of its project when there is none.
    case moveJob
    /// Folds the job's conversation into a summary; `text` says what to focus on.
    case compact
    /// Gives the job the name in `title`.
    case renameJob
    /// Moves the job to the folder in `path`, or to its own folder when there is none.
    case setJobFolder
    /// Moves the job to Recently Deleted; it goes for good after a week.
    case deleteJob
    case restoreJob
    case schedules
    /// Creates or updates the schedule in `schedule`.
    case saveSchedule
    case deleteSchedule
    /// Runs the schedule in `scheduleID` now, out of turn.
    case runSchedule
    /// Saves the token in `secret` that Claude logs in with in the sandbox; empty removes it.
    case setClaudeToken
    /// Docker, the image and the logins in the sandbox, for Settings.
    case sandboxStatus
    /// Removes a job in Recently Deleted for good, now.
    case purgeJob
    case deletedJobs
    /// The rules in force for `path`, as the guard sees them.
    case folderPolicy
    /// What the guard would do with a command (`text`) run in `path`, without running it.
    case guardCheck
    // Orchestration, called by the conductor's katus tools.
    case delegate
    case waitDelegations
    case delegations
    case messageDelegation
    case stopDelegation
    // Terminals.
    case openTerminal
    case terminals
    case terminalInput
    case terminalResize
    case terminalReplay
    case terminalText
    case closeTerminal
    case takeOver
}

public struct Request: Codable, Sendable {
    public var op: Operation
    public var text: String?
    public var jobID: String?
    /// Continue the most recently updated job.
    public var continueLatest: Bool?
    public var destination: Destination?
    public var setsDestination: Bool?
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
    public var attachments: [String]?
    public var schedule: Schedule?
    public var scheduleID: String?
    /// With `setsEffort`, the effort the job runs with from now on (none goes back to the agents' own).
    public var jobEffort: ReasoningEffort?
    public var setsEffort: Bool?
    public var content: String?
    public var aboutUser: Bool?
    public var approve: Bool?
    /// Proposal or knowledge id.
    public var itemID: Int64?
    public var agents: AgentSettings?
    public var telegram: TelegramSettings?
    /// OpenRouter key for `setOpenRouterKey`; empty removes it.
    public var secret: String?
    public var approvalID: String?
    public var answer: ApprovalAnswer?
    public var questionID: String?
    /// Answers by question text; nil leaves the question unanswered.
    public var answers: QuestionAnswers?
    public var rule: FolderRule?
    public var projectID: String?
    /// A run: the conductor's (`delegate`), a delegation's, or one to take over.
    public var runID: String?
    public var runIDs: [String]?
    public var effort: Effort?
    /// Seconds to wait.
    public var timeout: Int?
    public var terminalID: String?
    /// Base64 bytes for `terminalInput`.
    public var bytes: String?
    public var cols: Int?
    public var rows: Int?
    /// `closeTerminal` also forgets the terminal, as closing its tile does; otherwise it only stops.
    public var dismiss: Bool?

    public init(op: Operation) { self.op = op }
}

public enum ResponseKind: String, Codable, Sendable {
    case ok
    case error
    case event
    case end
    /// Sent on quiet subscriptions, so both sides notice when the other is gone.
    case ping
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
    public var projects: [Project]?
    public var project: Project?
    public var schedules: [Schedule]?
    public var schedule: Schedule?
    public var sandbox: SandboxStatus?
    public var policy: FolderPolicyInfo?
    public var verdict: GuardCheck?
    public var delegation: Delegation?
    public var delegations: [Delegation]?
    public var terminal: TerminalInfo?
    public var terminals: [TerminalInfo]?
    /// Base64 bytes from `terminalReplay`, with the number of the last chunk in `sequence`.
    public var bytes: String?
    public var sequence: Int?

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
