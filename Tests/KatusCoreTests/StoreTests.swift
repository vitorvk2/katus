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

    @Test func turnsPairInputsWithReplies() throws {
        let store = try makeStore()
        try store.save(Job(id: "j2", title: "t", isPrivate: false, cwd: nil))
        try store.insert(Event(jobID: "j2", kind: .input, text: "pergunta 1"))
        try store.insert(Event(jobID: "j2", kind: .tool, text: "shell"))
        try store.insert(Event(jobID: "j2", kind: .reply, destination: .codex, text: "resposta 1"))
        try store.insert(Event(jobID: "j2", kind: .input, text: "pergunta 2"))
        #expect(try store.turns(of: "j2") == [Turn(input: "pergunta 1", reply: "resposta 1", destination: .codex)])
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
}
