import Foundation
import Testing
@testable import KatusCore

@Suite struct WorktreeTests {
    /// A repository with one commit on `main`, plus a root for worktrees, both in a fresh temp folder.
    private func makeRepo() async throws -> (repo: URL, worktrees: Worktrees) {
        let base = FileManager.default.temporaryDirectory.appending(path: "katus-git-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        let repo = base.appending(path: "app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: "src"), withIntermediateDirectories: true)
        try "one\ntwo\n".write(to: repo.appending(path: "src/list.txt"), atomically: true, encoding: .utf8)
        for arguments in [
            ["init", "--quiet", "--initial-branch", "main"],
            ["config", "user.email", "test@example.com"],
            ["config", "user.name", "Test"],
            ["add", "-A"],
            ["commit", "--quiet", "-m", "first"],
        ] {
            try await Git.run(arguments, in: repo)
        }
        return (repo, Worktrees(root: base.appending(path: "worktrees", directoryHint: .isDirectory)))
    }

    @Test func branchNamesAreReadableAndUnique() {
        #expect(Worktrees.branchName(title: "Corrigir paginação da API", jobID: "3fa2b1c0") == "katus/corrigir-paginacao-da-api-3fa2b1c0")
        #expect(Worktrees.branchName(title: "!!!", jobID: "3fa2b1c0") == "katus/3fa2b1c0")
    }

    @Test func numstatKeepsBinaryFilesWithoutCounts() {
        let files = Worktrees.parseNumstat("3\t1\tsrc/a.swift\n-\t-\tlogo.png\n")
        #expect(files == [FileChange(path: "src/a.swift", added: 3, removed: 1), FileChange(path: "logo.png", added: nil, removed: nil)])
    }

    @Test func untouchedWorktreeIsRemovedWithItsBranch() async throws {
        let (repo, worktrees) = try await makeRepo()
        let worktree = try #require(try await worktrees.prepare(jobID: "j1", title: "Read only", folder: repo.appending(path: "src"),
                                                                existing: nil))
        #expect(worktree.base == "main")
        #expect(worktree.subpath == "src")
        #expect(FileManager.default.fileExists(atPath: worktree.directory.appending(path: "list.txt").path))
        #expect(await worktrees.isUntouched(worktree))

        try await worktrees.remove(worktree)
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
        #expect(!(await Git.succeeds(["show-ref", "--verify", "--quiet", "refs/heads/\(worktree.branch)"], in: repo)))
    }

    @Test func changesIncludeUncommittedAndNewFiles() async throws {
        let (repo, worktrees) = try await makeRepo()
        let worktree = try #require(try await worktrees.prepare(jobID: "j2", title: "Edit", folder: repo, existing: nil))
        try "one\ntwo\nthree\n".write(to: worktree.directory.appending(path: "src/list.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: worktree.directory.appending(path: "notes.md"), atomically: true, encoding: .utf8)

        #expect(!(await worktrees.isUntouched(worktree)))
        let changes = try await worktrees.changes(worktree)
        #expect(changes.files.map(\.path).sorted() == ["notes.md", "src/list.txt"])
        #expect(changes.added == 2 && changes.removed == 0)
        #expect(changes.diff.contains("+three"))
        // Reading the changes never stages anything in the worktree itself.
        #expect(try await Git.run(["diff", "--cached", "--name-only"], in: worktree.directory).isEmpty)
    }

    @Test func mergeLandsTheBranchAndRetiresTheWorktree() async throws {
        let (repo, worktrees) = try await makeRepo()
        let worktree = try #require(try await worktrees.prepare(jobID: "j3", title: "Add three", folder: repo, existing: nil))
        try "one\ntwo\nthree\n".write(to: worktree.directory.appending(path: "src/list.txt"), atomically: true, encoding: .utf8)

        try await worktrees.merge(worktree, message: "Add three")
        let content = try String(contentsOf: repo.appending(path: "src/list.txt"), encoding: .utf8)
        #expect(content.contains("three"))
        #expect(try await Git.line(["log", "-1", "--format=%s"], in: repo) == "Add three")
        #expect(!FileManager.default.fileExists(atPath: worktree.path))
    }

    @Test func mergeRefusesADirtyCheckout() async throws {
        let (repo, worktrees) = try await makeRepo()
        let worktree = try #require(try await worktrees.prepare(jobID: "j4", title: "Edit", folder: repo, existing: nil))
        try "changed\n".write(to: worktree.directory.appending(path: "src/list.txt"), atomically: true, encoding: .utf8)
        try "mine\n".write(to: repo.appending(path: "src/list.txt"), atomically: true, encoding: .utf8)

        await #expect(throws: KatusError.self) { try await worktrees.merge(worktree, message: "Edit") }
        #expect(try String(contentsOf: repo.appending(path: "src/list.txt"), encoding: .utf8) == "mine\n")
        #expect(FileManager.default.fileExists(atPath: worktree.path))
    }

    @Test func worktreesOfDelegatedAgentsLeftByARestartAreSwept() async throws {
        let (repo, worktrees) = try await makeRepo()
        let parent = try #require(try await worktrees.prepare(jobID: "j6", title: "Parent", folder: repo, existing: nil))
        let idle = try await worktrees.prepareChild(of: parent, runID: "r1", title: "Idle")
        let busy = try await worktrees.prepareChild(of: parent, runID: "r2", title: "Busy")
        try "three\n".write(to: busy.directory.appending(path: "src/new.txt"), atomically: true, encoding: .utf8)
        try await worktrees.commitAll(busy, message: "work")

        #expect(await worktrees.sweepChildren(of: [parent]) == 2)
        #expect(!FileManager.default.fileExists(atPath: idle.path) && !FileManager.default.fileExists(atPath: busy.path))
        #expect(FileManager.default.fileExists(atPath: parent.path))
        // The branch with work stays for the user; the empty one goes.
        #expect(await Git.succeeds(["show-ref", "--verify", "--quiet", "refs/heads/\(busy.branch)"], in: repo))
        #expect(!(await Git.succeeds(["show-ref", "--verify", "--quiet", "refs/heads/\(idle.branch)"], in: repo)))
    }

    @Test func foldersOutsideARepositoryRunInPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "katus-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let worktrees = Worktrees(root: folder.appending(path: "worktrees"))
        #expect(try await worktrees.prepare(jobID: "j5", title: "x", folder: folder, existing: nil) == nil)
    }
}

@Suite struct ApprovalTests {
    @Test func anAnswerBeforeTheWaitIsKept() async {
        let list = Waitlist<Approval, ApprovalAnswer>()
        let approval = Approval(jobID: "j1", destination: .codex, tool: "shell", detail: "npm test")
        await list.open(approval)
        #expect(await list.answer(approval.id, with: .allow) != nil)
        #expect(await list.wait(approval.id) == .allow)
        #expect(await list.pending.isEmpty)
    }

    @Test func aWaitingAgentGetsTheAnswer() async {
        let list = Waitlist<UserQuestion, QuestionAnswers?>()
        let question = UserQuestion(jobID: "j2", destination: .claude, items: [QuestionItem(question: "Cor?", options: [.init(label: "Azul")])])
        await list.open(question)
        async let answer = list.wait(question.id)
        try? await Task.sleep(for: .milliseconds(20))
        await list.answer(question.id, with: ["Cor?": "Azul"])
        #expect(await answer == ["Cor?": "Azul"])
    }

    @Test func stoppingAJobExpiresItsRequests() async {
        let list = Waitlist<Approval, ApprovalAnswer>()
        let mine = Approval(jobID: "j4", destination: .claude, tool: "Bash", detail: "rm -rf build")
        let other = Approval(jobID: "j5", destination: .claude, tool: "Bash", detail: "ls")
        await list.open(mine)
        await list.open(other)
        #expect(await list.expireAll(jobID: "j4", with: .expired).map(\.id) == [mine.id])
        #expect(await list.wait(mine.id) == .expired)
        #expect(await list.pending.map(\.id) == [other.id])
    }

    @Test func aRunThatEndsExpiresOnlyItsOwnRequests() async {
        let list = Waitlist<Approval, ApprovalAnswer>()
        var mine = Approval(jobID: "j7", destination: .codex, tool: "shell", detail: "git push")
        mine.run = "r1"
        var sibling = Approval(jobID: "j7", destination: .claude, tool: "Bash", detail: "npm publish")
        sibling.run = "r2"
        await list.open(mine)
        await list.open(sibling)
        async let waiting = list.wait(mine.id)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await list.expireAll(run: "r1", with: .expired).map(\.id) == [mine.id])
        #expect(await waiting == .expired)
        #expect(await list.pending.map(\.id) == [sibling.id])
    }

    @Test func aRunWaitingOnTheUserIsNotIdle() async {
        let list = Waitlist<UserQuestion, QuestionAnswers?>()
        var question = UserQuestion(jobID: "j8", destination: .claude, items: [QuestionItem(question: "Cor?", options: [])])
        question.run = "r3"
        await list.open(question)
        #expect(await list.isWaiting(run: "r3"))
        #expect(!(await list.isWaiting(run: "r4")))
        await list.answer(question.id, with: ["Cor?": "Azul"])
        #expect(!(await list.isWaiting(run: "r3")))
    }

    @Test func anInboxWithNoAgentTakesNothing() async {
        let inbox = AgentInbox()
        #expect(!(await inbox.post("oi")))
        inbox.attach { _ in true }
        #expect(await inbox.post("oi"))
        inbox.detach()
        #expect(!(await inbox.post("oi")))
    }

    @Test func questionsRoundTripThroughTheirEvent() throws {
        let items = [QuestionItem(question: "Qual cor?", header: "Cor", options: [.init(label: "Azul", description: "frio")])]
        let raw = try JSONEncoder().encode(items)
        let event = Event(jobID: "j6", kind: .question, destination: .claude, text: "Qual cor?", data: .object([
            "question": .string("q1"), "state": .string("pending"), "items": try #require(JSONValue.parse(raw)),
        ]))
        let question = try #require(UserQuestion(event: event))
        #expect(question.items == items && question.id == "q1")
    }

    @Test func askUserQuestionInputIsRead() throws {
        let input = try #require(JSONValue.parse(#"{"questions":[{"question":"Which color?","header":"Color","options":[{"label":"Red","description":"warm"},{"label":"Blue"}],"multiSelect":false}]}"#))
        let items = QuestionItem.parse(input)
        #expect(items.count == 1 && items[0].options.map(\.label) == ["Red", "Blue"])
    }
}
