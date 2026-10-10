import Foundation
import Testing
@testable import KatusCore

@Suite struct GuardTests {
    private let workdir = "/Users/me/.katus/worktrees/app/j1"

    private func shell(_ command: String) -> ToolCall {
        ToolCall(tool: "Bash", detail: command, input: .object(["command": .string(command)]))
    }

    @Test func shellSegmentsFollowOperatorsAndQuotes() throws {
        let segments = try #require(Shell.segments(#"FOO=1 git log --oneline | head -5 && echo "a && b" > out.txt 2>&1; ls"#))
        #expect(segments.map(\.words) == [["git", "log", "--oneline"], ["head", "-5"], ["echo", "a && b"], ["ls"]])
        #expect(segments[2].redirects == ["out.txt"])
        #expect(Shell.segments("echo $(rm -rf /)") == nil)
        let heredoc = try #require(Shell.segments("cat > main.go <<'EOF'\npackage main\nfunc main() {}\nEOF\ngo vet main.go"))
        #expect(heredoc.map(\.words) == [["cat"], ["go", "vet", "main.go"]])
        #expect(heredoc[0].redirects == ["main.go"])
        #expect(Shell.segments("echo 'unterminated") == nil)
    }

    @Test func readingNeedsNoModel() {
        #expect(InstantRules.isReadOnly(shell("git status && git diff --stat | tail -3")))
        #expect(InstantRules.isReadOnly(shell("rg -n TODO Sources | wc -l")))
        #expect(InstantRules.isReadOnly(ToolCall(tool: "mcp__notion__notion-search", detail: "")))
        #expect(!InstantRules.isReadOnly(shell("git push origin main")))
        #expect(!InstantRules.isReadOnly(shell("sed -i '' s/a/b/ file")))
        #expect(!InstantRules.isReadOnly(shell("curl -X POST https://api.example.com")))
        #expect(!InstantRules.isReadOnly(ToolCall(tool: "mcp__gmail__send_email", detail: "")))
    }

    @Test func routineWorkStaysInsideTheFolder() {
        #expect(InstantRules.isRoutineCommand(shell("swift build && swift test 2>&1 | tail -20"), workdir: workdir))
        #expect(InstantRules.isRoutineCommand(shell("git add -A && git commit -m 'fix'"), workdir: workdir))
        #expect(InstantRules.isRoutineCommand(shell("rm -rf build && mkdir -p out"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("rm -rf ~/Documents"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("npm publish"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("echo hi > /etc/hosts"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("git push --force"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("python3 scripts/send_invoice.py"), workdir: workdir))
        #expect(!InstantRules.isRoutineCommand(shell("npm run deploy"), workdir: workdir))
        #expect(InstantRules.isRoutineCommand(shell("python3 -m pytest -q && npm run build"), workdir: workdir))
        #expect(InstantRules.isReadOnly(shell("gh pr view 12 --json title")))
        #expect(InstantRules.isEditInside(ToolCall(tool: "Edit", detail: "", input: .object(["file_path": .string(workdir + "/a.swift")])), workdir: workdir))
        #expect(!InstantRules.isEditInside(ToolCall(tool: "Write", detail: "", input: .object(["file_path": .string("/Users/me/.zshrc")])), workdir: workdir))
    }

    @Test func filesAboutToBeCreatedInTmpAreInside() {
        let tmp = "/private/tmp/katus/worktrees/app/j2"
        #expect(InstantRules.isRoutineCommand(shell("touch beta.txt && echo hi > notes.txt"), workdir: tmp))
        #expect(InstantRules.canonical("/private/tmp/a/../b/./c") == "/tmp/b/c")
    }

    @Test func closestFolderWinsAndNotesAddUp() {
        let rules = [
            FolderRule(path: "/Users/me/work", level: .careful, notes: "Never email clients."),
            FolderRule(path: "/Users/me/work/sandbox", level: .free, notes: ""),
            FolderRule(path: "/Users/me/work/api", level: nil, notes: "Never push to main."),
        ]
        #expect(FolderPolicy.resolve(rules, folder: "/Users/me/work/sandbox/x").level == .free)
        let api = FolderPolicy.resolve(rules, folder: "/Users/me/work/api/src")
        #expect(api.level == .careful)
        #expect(api.notes == ["In /Users/me/work: Never email clients.", "In /Users/me/work/api: Never push to main."])
        #expect(FolderPolicy.resolve(rules, folder: "/Users/me/workshop").level == .normal)
    }

    @Test func outwardActionsAlwaysAsk() {
        #expect(InstantRules.alwaysAsk(shell("git push -u origin feature"), workdir: workdir) == "Pushes to a remote.")
        #expect(InstantRules.alwaysAsk(shell("kubectl apply -f deploy.yaml"), workdir: workdir) != nil)
        #expect(InstantRules.alwaysAsk(shell("rm -rf ~/Documents/old"), workdir: workdir) != nil)
        #expect(InstantRules.alwaysAsk(shell("curl -X POST https://hooks.slack.com/x -d hi"), workdir: workdir) != nil)
        #expect(InstantRules.alwaysAsk(shell("npm publish --access public"), workdir: workdir) != nil)
        #expect(InstantRules.alwaysAsk(shell("rm -rf build && swift test"), workdir: workdir) == nil)
        #expect(InstantRules.alwaysAsk(shell("python3 scripts/report.py"), workdir: workdir) == nil)
    }

    @Test func folderLevelsDecideBeforeTheModel() async {
        let guardian = Guard(classifier: GuardClassifier(client: OpenAIClient(baseURL: URL(string: "http://127.0.0.1:9")!, apiKey: nil),
                                                         gemma: "none"))
        let push = shell("git push origin main")
        let free = GuardContext(request: "", folder: nil, workdir: workdir, policy: FolderPolicy(level: .free))
        #expect(await guardian.review(push, context: free, preferred: .gemma, gemmaAllowed: false).decision == .allow)
        let careful = GuardContext(request: "", folder: nil, workdir: workdir, policy: FolderPolicy(level: .careful))
        #expect(await guardian.review(push, context: careful, preferred: .gemma, gemmaAllowed: false).decision == .ask)
        #expect(await guardian.review(shell("ls"), context: careful, preferred: .gemma, gemmaAllowed: false).decision == .allow)
        let normal = GuardContext(request: "", folder: nil, workdir: workdir, policy: FolderPolicy(level: .normal))
        #expect(await guardian.review(shell("swift test"), context: normal, preferred: .gemma, gemmaAllowed: false).source == .rule)
    }
}
