import Foundation
import Testing
@testable import KatusCore

@Suite struct OrchestrationTests {
    @Test func effortPicksClaudesModel() {
        #expect(Engine.model(for: .claude, effort: .low) == "haiku")
        #expect(Engine.model(for: .claude, effort: .high) == "opus")
        #expect(Engine.model(for: .codex, effort: .high) == nil)
        #expect(Engine.model(for: .claude, effort: nil) == nil)
    }

    @Test func reportsCarryWhatTheConductorNeeds() {
        var delegation = Delegation(id: "d1", jobID: "j1", title: "Fix pagination", task: "…", destination: .codex,
                                    model: nil, effort: .high, state: .done, startedAt: .now)
        delegation.branch = "katus/fix-pagination-d1"
        delegation.changes = "2 files, +10 −3"
        delegation.reply = "Fixed the off-by-one."
        #expect(delegation.report.contains("Branch: katus/fix-pagination-d1, 2 files, +10 −3"))
        #expect(delegation.report.contains("Fixed the off-by-one."))
    }

    @Test func terminalsRunCommandsAndReadAsText() async throws {
        let done = AsyncStream<TerminalInfo>.makeStream()
        let info = TerminalInfo(id: "t1", jobID: "j1", title: "echo", command: "printf '\\033[31mred\\033[0m and plain\\n'",
                                cwd: FileManager.default.temporaryDirectory.path, kind: .shell, destination: nil,
                                running: true, exitCode: nil, startedAt: .now)
        let session = TerminalSession(info: info, onOutput: { _, _, _ in }, onExit: { done.continuation.yield($0) })
        session.start(environment: ProcessInfo.processInfo.environment)
        var finished: TerminalInfo?
        for await exited in done.stream {
            finished = exited
            break
        }
        #expect(finished?.running == false)
        #expect(session.text(lines: 5).contains("red and plain"))
        let (raw, sequence) = session.replay()
        #expect(sequence > 0 && String(decoding: raw, as: UTF8.self).contains("\u{1B}[31m"))
    }
}

@Suite struct ReplyQuestionTests {
    @Test func theLastAskingLineIsTheQuestion() {
        let tail = "Pronto, criei o rascunho.\n\nPrefere que eu envie agora ou revisa antes?"
        #expect(ReplyQuestion.question(in: tail) == "Prefere que eu envie agora ou revisa antes?")
    }
}
