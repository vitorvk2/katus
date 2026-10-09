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
