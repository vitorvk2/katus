import Testing
@testable import KatusCore

@Suite struct GatekeeperTests {
    @Test func parsesCompleteJSON() {
        let v = GatekeeperVerdict.parse(#"{"destination":"codex","confidence":0.9,"sensitive":false,"title":"Corrigir paginação"}"#)
        #expect(v == GatekeeperVerdict(destination: .codex, confidence: 0.9, sensitive: false, title: "Corrigir paginação"))
    }

    @Test func salvagesTruncatedJSON() {
        let raw = "{\n  \"title\": \"Email agradecimento entrevista\",\n  \"confidence\": 0.9,\n  \"continues\": \"\",\n  \"destination\": \"claude\"\n        "
        let v = GatekeeperVerdict.parse(raw)
        #expect(v?.destination == .claude)
        #expect(v?.confidence == 0.9)
        #expect(v?.title == "Email agradecimento entrevista")
        #expect(v?.sensitive == false)
    }

    @Test func missingDestinationFails() {
        #expect(GatekeeperVerdict.parse(#"{"confidence":0.9}"#) == nil)
        #expect(GatekeeperVerdict.parse(#"{"destination":"nowhere"}"#) == nil)
    }

    @Test func promptCarriesContinuationAndCorrections() {
        var job = Job(id: "abc", title: "Resumo do email", isPrivate: false, cwd: nil)
        job.lastDestination = .local
        var correction = Decision(jobID: "x", input: "revisa meu currículo", stage: .gatekeeper, destination: .local,
                                  confidence: 0.8, reason: "", latencyMs: 1)
        correction.correctedTo = .claude
        let prompt = Gatekeeper.systemPrompt(continuing: job, corrections: [correction])
        #expect(prompt.contains("continues the job \"Resumo do email\", last handled by local"))
        #expect(prompt.contains("\"revisa meu currículo\" -> claude"))
    }
}
