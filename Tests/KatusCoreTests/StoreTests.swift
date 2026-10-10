import Foundation
import Testing
@testable import KatusCore

@Suite struct StoreTests {
    private func makeStore() throws -> Store {
        let file = FileManager.default.temporaryDirectory.appending(path: "katus-test-\(UUID().uuidString).sqlite")
        return try Store(path: file)
    }

    @Test func eventDataRoundTrips() throws {
        let store = try makeStore()
        try store.save(Job(id: "j1", title: "t", isPrivate: false, cwd: nil))
        let data: JSONValue = .object(["detail": .string("go test ./..."), "latencyMs": .number(12)])
        try store.insert(Event(jobID: "j1", kind: .tool, text: "shell", data: data))
        let read = try store.events(of: "j1").first
        #expect(read?.data?["detail"]?.string == "go test ./...")
        #expect(read?.data?["latencyMs"]?.int == 12)
    }

    @Test func projectsHoldJobsAndLetThemGoWhenDeleted() throws {
        let store = try makeStore()
        let work = Project(name: "Trabalho")
        try store.save(work)
        try store.save(Project(name: "aprendizado"))
        try store.save(Job(id: "j9", title: "t", isPrivate: false, cwd: nil, projectID: work.id))
        #expect(try store.projects().map(\.name) == ["aprendizado", "Trabalho"])
        #expect(try store.job("j9")?.projectID == work.id)
        try store.deleteProject(work.id)
        #expect(try store.job("j9")?.projectID == nil)
        #expect(try store.projects().map(\.name) == ["aprendizado"])
    }

    @Test func backupsCopyALiveDatabaseAndKeepTheLatestDays() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "katus-live-\(UUID().uuidString).sqlite")
        let store = try Store(path: file)
        try store.save(Job(id: "jb", title: "still in the log", isPrivate: false, cwd: nil))
        let folder = FileManager.default.temporaryDirectory.appending(path: "katus-backups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "notes.txt"))
        let backups = Backups(folder: folder, keep: 2)
        let day: TimeInterval = 86_400
        for offset in 0..<3 { try backups.run(database: file, now: Date(timeIntervalSince1970: 1_791_633_600 + Double(offset) * day)) }

        let kept = try backups.copies().map(\.lastPathComponent)
        #expect(kept == ["katus-2026-10-12.sqlite", "katus-2026-10-11.sqlite"])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "notes.txt").path))
        // The copy stands alone and holds what the live database had not checkpointed yet.
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["katus-2026-10-11.sqlite", "katus-2026-10-12.sqlite", "notes.txt"])
        let copy = try Store(path: folder.appending(path: "katus-2026-10-12.sqlite"))
        #expect(try copy.job("jb")?.title == "still in the log")
    }

    @Test func deletedJobsWaitAWeekThenGoWithEverythingTheyHad() throws {
        let store = try makeStore()
        var job = Job(id: "jd", title: "to delete", isPrivate: false, cwd: nil)
        try store.save(job)
        try store.save(Job(id: "jk", title: "to keep", isPrivate: false, cwd: nil))
        try store.insert(Event(jobID: "jd", kind: .input, text: "hi"))
        try store.saveSession(jobID: "jd", destination: .claude, session: "s")
        job.deletedAt = .now
        try store.save(job)
        #expect(try store.jobs().map(\.id) == ["jk"])
        #expect(try store.deletedJobs().map(\.id) == ["jd"])
        #expect(try store.expiredJobs().isEmpty)
        #expect(try store.expiredJobs(now: .now.addingTimeInterval(8 * 86_400)).map(\.id) == ["jd"])

        try store.purge(job: "jd")
        #expect(try store.job("jd") == nil)
        #expect(try store.events(of: "jd").isEmpty)
        #expect(try store.session(jobID: "jd", destination: .claude) == nil)
    }

    @Test func turnsPairInputsWithReplies() throws {
        let store = try makeStore()
        try store.save(Job(id: "j2", title: "t", isPrivate: false, cwd: nil))
        try store.insert(Event(jobID: "j2", kind: .input, text: "pergunta 1"))
        try store.insert(Event(jobID: "j2", kind: .tool, text: "shell"))
        try store.insert(Event(jobID: "j2", kind: .reply, destination: .codex, text: "resposta 1"))
        try store.insert(Event(jobID: "j2", kind: .input, text: "pergunta 2"))
        #expect(try store.turns(of: "j2") == [Turn(input: "pergunta 1", reply: "resposta 1", destination: .codex)])
    }

    @Test func aCompactionMidTurnKeepsItsRequest() throws {
        let store = try makeStore()
        try store.save(Job(id: "j6", title: "t", isPrivate: false, cwd: nil))
        try store.insert(Event(jobID: "j6", kind: .input, text: "pergunta 1"))
        try store.insert(Event(jobID: "j6", kind: .reply, destination: .claude, text: "resposta 1"))
        try store.insert(Event(jobID: "j6", kind: .input, text: "pergunta 2"))
        try store.insert(Event(jobID: "j6", kind: .compact, text: "resumo", data: .object(["automatic": .bool(true)])))
        try store.insert(Event(jobID: "j6", kind: .reply, destination: .claude, text: "resposta 2"))
        #expect(try store.turns(of: "j6") == [Turn(input: "pergunta 2", reply: "resposta 2", destination: .claude)])
    }

    @Test func sessionsAndCorrections() throws {
        let store = try makeStore()
        try store.save(Job(id: "j3", title: "t", isPrivate: false, cwd: nil))
        try store.save(Job(id: "j4", title: "t", isPrivate: false, cwd: nil))
        try store.saveSession(jobID: "j3", destination: .claude, session: "s1")
        try store.saveSession(jobID: "j3", destination: .claude, session: "s2")
        #expect(try store.session(jobID: "j3", destination: .claude) == "s2")
        #expect(try store.session(jobID: "j3", destination: .codex) == nil)

        let decision = try store.insert(Decision(jobID: "j3", input: "x", stage: .gatekeeper, destination: .local,
                                                 confidence: 0.7, reason: "", latencyMs: 5))
        #expect(try store.correct(decisionID: decision.id!, to: .claude))
        #expect(try store.corrections().first?.correctedTo == .claude)
        #expect(try store.resolveJobID("j") == nil)
        #expect(try store.resolveJobID("j3") == "j3")
    }

    @Test func knowledgeAppendsToTheSameTitle() throws {
        let store = try makeStore()
        let first = try store.remember(title: "Testes do Katus", content: "Rodar fora do sandbox.", jobID: "j1")
        let again = try store.remember(title: "testes do katus", content: "Usar swift test.", jobID: nil)
        #expect(first.id == again.id)
        #expect(again.content == "Rodar fora do sandbox.\n\nUsar swift test.")
        #expect(try store.knowledge().count == 1)
        #expect(try store.forget(knowledge: first.id!))
        #expect(try store.knowledge().isEmpty)
    }

    @Test func proposalsLeaveTheQueueOnceResolved() throws {
        let store = try makeStore()
        let proposal = try store.insert(Proposal(title: "Prefere tópicos", content: "Respostas em tópicos.", aboutUser: true, jobID: "j1"))
        #expect(try store.pendingProposals().map(\.title) == ["Prefere tópicos"])
        #expect(try store.isKnownTitle("prefere tópicos"))
        try store.setStatus(.discarded, proposal: proposal.id!)
        #expect(try store.pendingProposals().isEmpty)
        #expect(try !store.isKnownTitle("Prefere tópicos"))
    }

    @Test func onlyPublicJobsWithCapsulesAreIndexed() throws {
        let store = try makeStore()
        var open = Job(id: "a", title: "aberta", isPrivate: false, cwd: nil)
        open.capsule = "- **Goal:** x"
        var secret = Job(id: "b", title: "privada", isPrivate: true, cwd: nil)
        secret.capsule = "- **Goal:** y"
        try store.save(open)
        try store.save(secret)
        try store.save(Job(id: "c", title: "sem cápsula", isPrivate: false, cwd: nil))
        #expect(try store.jobsWithCapsule().map(\.id) == ["a"])
    }
}
