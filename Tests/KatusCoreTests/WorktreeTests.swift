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

    @Test func foldersOutsideARepositoryRunInPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "katus-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let worktrees = Worktrees(root: folder.appending(path: "worktrees"))
        #expect(try await worktrees.prepare(jobID: "j5", title: "x", folder: folder, existing: nil) == nil)
    }
}

@Suite struct ApprovalTests {
    @Test func anAnswerBeforeTheWaitIsKept() async {
        let broker = ApprovalBroker()
        let approval = Approval(jobID: "j1", destination: .codex, tool: "shell", detail: "npm test")
        await broker.open(approval)
        #expect(await broker.answer(approval.id, with: .allow) != nil)
        #expect(await broker.wait(approval.id) == .allow)
        #expect(await broker.pending.isEmpty)
    }

    @Test func allowingTheJobTrustsItsLaterRequests() async {
        let broker = ApprovalBroker()
        let approval = Approval(jobID: "j2", destination: .claude, tool: "Bash", detail: "go test ./...")
        await broker.open(approval)
        async let answer = broker.wait(approval.id)
        try? await Task.sleep(for: .milliseconds(20))
        await broker.answer(approval.id, with: .allowJob)
        #expect(await answer == .allowJob)
        #expect(await broker.isTrusted("j2"))
        #expect(!(await broker.isTrusted("j3")))
    }

    @Test func stoppingAJobExpiresItsRequests() async {
        let broker = ApprovalBroker()
        let mine = Approval(jobID: "j4", destination: .claude, tool: "Bash", detail: "rm -rf build")
        let other = Approval(jobID: "j5", destination: .claude, tool: "Bash", detail: "ls")
        await broker.open(mine)
        await broker.open(other)
        #expect(await broker.expireAll(jobID: "j4").map(\.id) == [mine.id])
        #expect(await broker.wait(mine.id) == .expired)
        #expect(await broker.pending.map(\.id) == [other.id])
    }

    @Test func permissionRepliesFollowClaudeCodesFormat() {
        let input: JSONValue = .object(["command": .string("ls")])
        let allow = JSONValue.parse(MCPServer.permissionReply(allow: true, input: input, message: ""))
        #expect(allow?["behavior"]?.string == "allow")
        #expect(allow?["updatedInput"]?["command"]?.string == "ls")
        let deny = JSONValue.parse(MCPServer.permissionReply(allow: false, input: input, message: "no"))
        #expect(deny?["behavior"]?.string == "deny")
        #expect(deny?["message"]?.string == "no")
    }

    @Test func claudeAsksThroughKatusOnlyWhenToldTo() {
        let tools = KatusTools(binary: "/bin/katus", jobID: "j6", askPermission: true)
        let config = JSONValue.parse(tools.claudeConfig)
        #expect(config?["mcpServers"]?["katus"]?["env"]?["KATUS_PERMISSION_TOOL"]?.string == "1")
        #expect(KatusTools(binary: "/bin/katus", jobID: "j6").environment["KATUS_PERMISSION_TOOL"] == nil)
    }
}
