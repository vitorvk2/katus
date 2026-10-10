import Foundation

/// Something an agent is about to do, as the guard sees it.
public struct ToolCall: Sendable, Equatable {
    /// The agent's tool: Bash, shell, Edit, edit, WebFetch, mcp__notion__create_page.
    public var tool: String
    /// The command, files or address, for people to read.
    public var detail: String
    /// The tool's input, for the rules: `command`, `file_path` or `paths`.
    public var input: JSONValue

    public init(tool: String, detail: String, input: JSONValue = .object([:])) {
        self.tool = tool
        self.detail = detail
        self.input = input
    }
}

/// What the agent is told.
public struct ToolVerdict: Sendable, Equatable {
    public var allow: Bool
    public var reason: String?

    public static let allowed = ToolVerdict(allow: true, reason: nil)
    public static func denied(_ reason: String) -> ToolVerdict { ToolVerdict(allow: false, reason: reason) }
}

/// Lets the engine look at each tool call before it runs; suspends while the user decides.
public typealias ToolReviewer = @Sendable (ToolCall) async -> ToolVerdict

/// The guard lets a call run or puts it to the user; refusing is always the user's call.
public enum GuardDecision: String, Codable, Sendable {
    case allow
    case ask
}

/// Who made the call, shown next to it so the user knows what to correct.
public enum GuardSource: String, Codable, Sendable {
    /// Routine work recognized without a model: reads, builds, edits inside the job's folder.
    case rule
    /// The folder's trust level.
    case folder
    /// The project's Claude Code settings (`.claude/settings.json`), which allow or ask about it.
    case settings
    /// The on-device model, reading the folder's rules and the user's request.
    case classifier
    /// No model was available, so the guard asked.
    case fallback
}

public struct GuardVerdict: Sendable, Equatable {
    public var decision: GuardDecision
    public var reason: String
    public var source: GuardSource
}

/// Everything the guard knows about the job when it judges a call.
public struct GuardContext: Sendable {
    /// What the user asked for in this turn.
    public var request: String
    /// The folder the user picked, where the folder rules come from.
    public var folder: String?
    /// Where the agent runs (the worktree, or the folder itself). Writes inside it are routine.
    public var workdir: String
    public var policy: FolderPolicy
    /// What Claude Code's settings for the folder already allow, ask about or deny.
    public var permissions: ClaudePermissions

    public init(request: String, folder: String?, workdir: String, policy: FolderPolicy,
                permissions: ClaudePermissions = ClaudePermissions()) {
        self.request = request
        self.folder = folder
        self.workdir = workdir
        self.policy = policy
        self.permissions = permissions
    }
}

/// Agents run without their own permission prompts; the guard decides which of their actions
/// the user should see first. Routine work passes on rules alone, the folder's trust level
/// can open or close everything, and the on-device model judges the rest against the
/// folder's rules and what the user asked for.
public struct Guard: Sendable {
    let classifier: GuardClassifier

    public init(classifier: GuardClassifier) {
        self.classifier = classifier
    }

    public func review(_ call: ToolCall, context: GuardContext, preferred: OnDeviceModel, gemmaAllowed: Bool) async -> GuardVerdict {
        if context.policy.level == .free {
            return GuardVerdict(decision: .allow, reason: "This folder lets agents work freely.", source: .folder)
        }
        // What the user's Claude settings deny or ask about is asked, even reading (`Read(~/.ssh/**)`).
        if let rule = context.permissions.asking(call, workdir: context.workdir) {
            return GuardVerdict(decision: .ask, reason: "Claude's settings ask before this (\(rule.text)).", source: .settings)
        }
        if InstantRules.isReadOnly(call) || InstantRules.isEditInside(call, workdir: context.workdir) {
            return GuardVerdict(decision: .allow, reason: "Reading, or editing inside the job's folder.", source: .rule)
        }
        if context.policy.level == .careful {
            return GuardVerdict(decision: .ask, reason: "This folder asks before anything beyond reading and editing.", source: .folder)
        }
        // What the user already approved for this project is not asked again, even what Katus would ask about.
        if context.permissions.allows(call, workdir: context.workdir) {
            return GuardVerdict(decision: .allow, reason: "Claude's settings for this project allow it.", source: .settings)
        }
        if let reason = InstantRules.alwaysAsk(call, workdir: context.workdir) {
            return GuardVerdict(decision: .ask, reason: reason, source: .rule)
        }
        // Folder rules can be about any command, so with rules in place commands go to the model.
        if context.policy.notes.isEmpty, InstantRules.isRoutineCommand(call, workdir: context.workdir) {
            return GuardVerdict(decision: .allow, reason: "Routine work inside the job's folder.", source: .rule)
        }
        if let verdict = await classifier.classify(call, context: context, preferred: preferred, gemmaAllowed: gemmaAllowed) {
            return verdict
        }
        return GuardVerdict(decision: .ask, reason: "No on-device model could judge this.", source: .fallback)
    }
}
