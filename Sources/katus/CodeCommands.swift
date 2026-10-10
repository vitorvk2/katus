import ArgumentParser
import Foundation
import KatusCore

struct Approve: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Let an agent go ahead with what it asked. Without an id, lists the open requests.")

    @Argument(help: "Request id, shown when the agent asks.")
    var id: String?

    @Flag(name: .customLong("all"), help: "Also allow every later request of the same job.")
    var allowJob = false

    func run() async throws {
        guard let id else {
            let pending = try await EngineClient().call(Request(op: .approvals)).approvals ?? []
            if pending.isEmpty { print("No agent is waiting for you.") }
            for approval in pending {
                print("\(approval.id)  job \(approval.jobID) · \(approval.destination.rawValue) · \(approval.tool): \(approval.detail)")
            }
            return
        }
        try await answer(id, allowJob ? .allowJob : .allow)
        print(allowJob ? "Allowed, and the rest of this job too." : "Allowed.")
    }
}

struct Deny: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Refuse what an agent asked; it is told and carries on without it.")

    @Argument(help: "Request id.")
    var id: String

    func run() async throws {
        try await answer(id, .deny)
        print("Denied.")
    }
}

private func answer(_ id: String, _ answer: ApprovalAnswer) async throws {
    var request = Request(op: .answerApproval)
    request.approvalID = id
    request.answer = answer
    _ = try await EngineClient().call(request)
}

struct Answer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Answer an agent's question. Without arguments, lists the open questions.")

    @Argument(help: "Question id, shown when the agent asks.")
    var id: String?

    @Argument(help: "One answer per question, in order: an option's label or your own words.")
    var answers: [String] = []

    func run() async throws {
        let open = try await EngineClient().call(Request(op: .questions)).questions ?? []
        guard let id else {
            if open.isEmpty { print("No agent is waiting for an answer.") }
            for question in open {
                for item in question.items {
                    let options = item.options.map(\.label).joined(separator: " / ")
                    print("\(question.id)  job \(question.jobID) · \(item.question)" + (options.isEmpty ? "" : "  [\(options)]"))
                }
            }
            return
        }
        guard let question = open.first(where: { $0.id == id }) else { throw ValidationError("No open question \(id).") }
        guard answers.count == question.items.count else {
            throw ValidationError("This request has \(question.items.count) question(s); give one answer for each.")
        }
        var request = Request(op: .answerQuestion)
        request.questionID = id
        request.answers = Dictionary(uniqueKeysWithValues: zip(question.items.map(\.question), answers))
        _ = try await EngineClient().call(request)
        print("Answered.")
    }
}

struct Tell: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Send a message to the agent working on a job right now.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Argument(parsing: .remaining, help: "The message.")
    var words: [String]

    func run() async throws {
        var request = Request(op: .steer)
        request.jobID = id
        request.text = words.joined(separator: " ")
        _ = try await EngineClient().call(request)
        print("Sent.")
    }
}

struct Delete: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move a job to Recently Deleted; it can be restored for \(Job.deletionDays) days, then it goes for good.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    func run() async throws {
        var request = Request(op: .deleteJob)
        request.jobID = id
        let job = try await EngineClient().call(request).job
        print("Deleted \(job?.title ?? id). Restore it with `katus restore \(job?.id ?? id)` until \(job?.purgeDate?.formatted(date: .abbreviated, time: .shortened) ?? "next week").")
    }
}

struct Restore: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Bring a job back from Recently Deleted.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    func run() async throws {
        var request = Request(op: .restoreJob)
        request.jobID = id
        print("Restored \(try await EngineClient().call(request).job?.title ?? id).")
    }
}

struct Compact: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Fold a job's conversation into a summary; its next turn starts fresh from it (like /compact).")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Argument(parsing: .remaining, help: "What the summary should pay special attention to.")
    var focus: [String] = []

    func run() async throws {
        var request = Request(op: .compact)
        request.jobID = id
        request.text = focus.isEmpty ? nil : focus.joined(separator: " ")
        Terminal.err(Terminal.dim("compacting…") + "\n")
        print(try await EngineClient().call(request).text ?? "")
    }
}

struct Rules: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show or set what agents may do in a folder without asking.",
        discussion: "Levels: free (nothing is asked), normal (only what is irreversible or reaches outside), careful (everything beyond reading and editing). Rules apply to the folder and everything below it.")

    @Argument(help: "Folder (defaults to the current one).")
    var folder: String?

    @Option(help: "free, normal or careful; \"inherit\" removes the folder's own level.")
    var level: String?

    @Option(help: "Rules in plain words, read by the on-device model. An empty string removes them.")
    var notes: String?

    func run() async throws {
        let path = FolderPolicy.normalize(folder ?? FileManager.default.currentDirectoryPath)
        if level != nil || notes != nil {
            let existing = (try await EngineClient().call(Request(op: .folderRules)).rules ?? []).first { $0.path == path }
            var trust = existing?.level
            if let level {
                if level == "inherit" { trust = nil } else {
                    guard let parsed = TrustLevel(rawValue: level) else { throw ValidationError("Unknown level \(level).") }
                    trust = parsed
                }
            }
            var request = Request(op: .saveFolderRule)
            request.rule = FolderRule(path: path, level: trust, notes: notes ?? existing?.notes ?? "")
            _ = try await EngineClient().call(request)
        }
        var request = Request(op: .folderPolicy)
        request.path = path
        guard let policy = try await EngineClient().call(request).policy else { return }
        print("\(path): \(policy.level.rawValue)")
        for note in policy.notes { print("  \(note)") }
        for file in policy.instructionFiles { print("  reads \(file)") }
    }
}

struct GuardCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "guard", abstract: "Show what the guard would do with a command in a folder, without running it.")

    @Argument(help: "The shell command.")
    var command: String

    @Option(name: .customShort("C"), help: "Folder (defaults to the current one).")
    var folder: String?

    @Option(help: "What the user asked for, as context.")
    var request: String?

    func run() async throws {
        var call = Request(op: .guardCheck)
        call.path = FolderPolicy.normalize(folder ?? FileManager.default.currentDirectoryPath)
        call.text = command
        call.content = request
        guard let verdict = try await EngineClient().call(call).verdict else { return }
        print("\(verdict.decision.rawValue) (\(verdict.source.rawValue)): \(verdict.reason)")
    }
}

struct Changes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what a code job changed in its worktree.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Flag(help: "Print the full diff.")
    var diff = false

    func run() async throws {
        var request = Request(op: .changes)
        request.jobID = id
        guard let changes = try await EngineClient().call(request).changes else { return }
        print("\(changes.branch) · \(changes.summary)" + (changes.commits > 0 ? " · \(changes.commits) commits" : ""))
        for file in changes.files {
            let counts = file.added.map { "+\($0) −\(file.removed ?? 0)" } ?? "binary"
            print("  \(counts.padding(toLength: 12, withPad: " ", startingAt: 0)) \(file.path)")
        }
        if diff { print("\n" + changes.diff) }
    }
}

struct Merge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Merge a code job's branch into the branch your checkout is on, then remove its worktree.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Option(name: .shortAndLong, help: "Commit message for changes the agents left uncommitted (defaults to the job title).")
    var message: String?

    func run() async throws {
        var request = Request(op: .merge)
        request.jobID = id
        request.text = message
        _ = try await EngineClient().call(request)
        print("Merged.")
    }
}

struct PullRequest: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pr", abstract: "Push a code job's branch and open a pull request with gh.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Option(help: "Title, also the commit message for uncommitted changes (defaults to the job title).")
    var title: String?

    @Option(help: "Pull request description.")
    var body: String?

    func run() async throws {
        var request = Request(op: .pullRequest)
        request.jobID = id
        request.title = title
        request.content = body
        print(try await EngineClient().call(request).text ?? "")
    }
}

struct Discard: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Delete a code job's worktree and branch, dropping its changes.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    func run() async throws {
        var request = Request(op: .discard)
        request.jobID = id
        _ = try await EngineClient().call(request)
        print("Discarded.")
    }
}
