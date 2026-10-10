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

    @Test func aRunStoppedWhileQueuedLeavesTheQueue() async throws {
        let limiter = Limiter(1)
        try await limiter.acquire()
        let queued = Task { try await limiter.acquire() }
        try await Task.sleep(for: .milliseconds(20))
        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        // The slot the stopped run never took is still there for the next one.
        await limiter.release()
        try await limiter.acquire()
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

@Suite struct ProcessTreeTests {
    @Test func programsInTerminalsStopOnSIGTERM() async throws {
        let done = AsyncStream<TerminalInfo>.makeStream()
        let info = TerminalInfo(id: "t2", jobID: "j1", title: "sleep", command: "sleep 30",
                                cwd: FileManager.default.temporaryDirectory.path, kind: .shell, destination: nil,
                                running: true, exitCode: nil, startedAt: .now)
        let session = TerminalSession(info: info, onOutput: { _, _, _ in }, onExit: { done.continuation.yield($0) })
        // Started from the pool, as the engine does, where signals are blocked.
        await Task.detached { session.start(environment: ProcessInfo.processInfo.environment) }.value
        try await Task.sleep(for: .milliseconds(300))
        kill(session.pid, SIGTERM)
        let exited = await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await _ in done.stream { return true }; return false }
            group.addTask { try? await Task.sleep(for: .seconds(2)); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        if !exited { kill(session.pid, SIGKILL) }
        #expect(exited)
    }

    @Test func stoppingAProcessStopsWhatItStarted() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Like an agent's tool starting a server: the grandchildren outlive a plain SIGTERM to the shell.
        process.arguments = ["-c", "trap '' TERM; sleep 30 & sleep 30 & wait"]
        try process.run()
        try await Task.sleep(for: .milliseconds(200))
        let tree = ProcessTree.descendants(of: process.processIdentifier)
        #expect(tree.count == 2)

        ProcessTree.stop(process.processIdentifier, grace: 0.3)
        try await Task.sleep(for: .milliseconds(800))
        #expect(!process.isRunning)
        #expect(tree.allSatisfy { kill($0, 0) != 0 })
    }
}

@Suite struct ClaudeChannelTests {
    private func channel() throws -> (ClaudeChannel, DuplexProcess) {
        let process = try DuplexProcess(executable: "/bin/cat", arguments: [], cwd: FileManager.default.temporaryDirectory,
                                        environment: ProcessInfo.processInfo.environment)
        let channel = ClaudeChannel(process)
        try channel.start(guarded: false, prompt: "first")
        return (channel, process)
    }

    @Test func aMessageTakenInMidTurnIsAnsweredByThatTurn() async throws {
        let (channel, process) = try channel()
        channel.noteEcho()
        #expect(channel.post("also this"))
        channel.noteEcho()
        // One result for both messages, as Claude does when a message joins the running turn.
        channel.turnEnded()
        #expect(!channel.post("too late"))
        try await withDeadline(.seconds(10)) { await process.exited() }
    }

    @Test func aMessageNotTakenInYetKeepsTheRunOpen() throws {
        let (channel, process) = try channel()
        channel.noteEcho()
        #expect(channel.post("next turn"))
        channel.turnEnded()
        #expect(channel.post("still open"))
        process.shutdown(grace: 0)
    }

    @Test func echoesAreToldApartFromToolResults() throws {
        let echo = try #require(JSONValue.parse(#"{"type":"user","message":{"role":"user","content":"oi"}}"#))
        let result = try #require(JSONValue.parse(#"{"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}"#))
        #expect(ClaudeChannel.isEcho(echo))
        #expect(!ClaudeChannel.isEcho(result))
    }

    @Test func theSummaryOfACompactionIsNotAnEcho() throws {
        // What Claude Code 2.1 sends when it compacts: the summary as a synthetic user message.
        let summary = try #require(JSONValue.parse(#"{"type":"user","isReplay":false,"isSynthetic":true,"message":{"role":"user","content":"This session is being continued from a previous conversation"}}"#))
        let echo = try #require(JSONValue.parse(#"{"type":"user","isReplay":true,"message":{"role":"user","content":"oi"}}"#))
        #expect(!ClaudeChannel.isEcho(summary))
        #expect(ClaudeChannel.isEcho(echo))
    }
}

@Suite struct CompactionTests {
    @Test func anEarlierCompactionStandsInForWhatCameBefore() {
        let events = [
            Event(jobID: "j", kind: .input, text: "old request"),
            Event(jobID: "j", kind: .reply, destination: .claude, text: "old answer"),
            Event(jobID: "j", kind: .compact, text: "- **Goal:** the summary"),
            Event(jobID: "j", kind: .input, text: "new request"),
            Event(jobID: "j", kind: .steer, text: "also this"),
            Event(jobID: "j", kind: .tool, destination: .claude, text: "Bash", data: .object(["detail": .string("ls")])),
            Event(jobID: "j", kind: .reply, destination: .claude, text: "new answer"),
        ]
        let text = Compaction.transcript(events, limit: 100_000)
        #expect(!text.contains("old request"))
        #expect(text.hasPrefix("Summary of the conversation before this point:\n- **Goal:** the summary"))
        #expect(text.contains("User: new request") && text.contains("User, while the agent worked: also this"))
        #expect(text.contains("[Bash: ls]") && text.contains("Assistant (claude): new answer"))
        #expect(Compaction.instructions(focus: "aluguel").hasSuffix("Pay special attention to: aluguel"))
    }

    @Test func turnsStartAfterTheLastCompaction() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appending(path: "katus-c-\(UUID().uuidString).sqlite"))
        try store.save(Job(id: "jc", title: "t", isPrivate: false, cwd: nil))
        for (kind, text) in [(EventKind.input, "a"), (.reply, "b"), (.compact, "summary"), (.input, "c"), (.reply, "d")] {
            try store.insert(Event(jobID: "jc", kind: kind, text: text))
        }
        #expect(try store.turns(of: "jc").map(\.input) == ["c"])
        try store.saveSession(jobID: "jc", destination: .claude, session: "s1")
        try store.deleteSessions(jobID: "jc")
        #expect(try store.session(jobID: "jc", destination: .claude) == nil)
    }
}
