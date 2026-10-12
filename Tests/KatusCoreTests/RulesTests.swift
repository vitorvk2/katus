import Foundation
import Testing
@testable import KatusCore

@Suite struct RulesTests {
    @Test func forcedDestinationIsStripped() {
        let a = Rules.analyze("@codex corrige o bug da paginação")
        #expect(a.forced == .codex)
        #expect(a.text == "corrige o bug da paginação")
    }

    @Test func portugueseAliasesWork() {
        #expect(Rules.analyze("@regente planeja a migração").forced == .conductor)
        #expect(Rules.analyze("@pesado analisa o extrato").forced == .heavy)
        #expect(Rules.analyze("@gemini pesquisa isso").forced == .agy)
    }

    @Test func unknownAliasIsKeptAsText() {
        let a = Rules.analyze("@fulano tudo bem?")
        #expect(a.forced == nil)
        #expect(a.text == "@fulano tudo bem?")
    }

    @Test func privateMarkerIsRemoved() {
        let a = Rules.analyze("resume meu extrato #privado")
        #expect(a.isPrivate)
        #expect(a.text == "resume meu extrato")
        #expect(Rules.analyze("#PRIVATE check this").isPrivate)
    }

    @Test func tokenEstimate() {
        #expect(Rules.estimateTokens("") == 0)
        #expect(Rules.estimateTokens(String(repeating: "a", count: 3500)) == 1000)
    }

    @Test func placeholderTitleUsesFirstLine() {
        #expect(Job.placeholderTitle("linha um\nlinha dois") == "linha um")
        #expect(Job.placeholderTitle(String(repeating: "x", count: 100)).count == 60)
    }

    @Test func codexSettingsKeepTheExecFlags() {
        let settings = CodexSettings(["--sandbox", "read-only", "-a", "untrusted", "-c", "model_reasoning_effort=\"low\"", "--skip-git-repo-check"])
        #expect(settings.sandbox == "read-only" && settings.approvalPolicy == "untrusted")
        #expect(settings.overrides == ["-c", "model_reasoning_effort=\"low\""])
        #expect(CodexSettings([]).approvalPolicy == "untrusted" && CodexSettings([]).sandbox == "danger-full-access")
    }

    @Test func configMergesUserValuesOverDefaults() throws {
        let base = JSONValue.object(["a": .number(1), "nested": .object(["x": .number(1), "y": .number(2)])])
        let user = JSONValue.object(["nested": .object(["y": .number(3)])])
        let merged = base.merging(user)
        #expect(merged["a"]?.int == 1)
        #expect(merged["nested"]?["x"]?.int == 1)
        #expect(merged["nested"]?["y"]?.int == 3)
    }
}

@Suite struct CapsuleTests {
    @Test func shortPortugueseIsReadAsPortuguese() {
        #expect(CapsuleWriter.language(of: "diga oi\nOi, Ana.") == "Portuguese")
        #expect(CapsuleWriter.language(of: "Fix the pagination bug in the API and add a test for it.") == "English")
    }

    @Test func aCutOffCapsuleKeepsThePreviousOne() throws {
        #expect(throws: KatusError.self) { try CapsuleWriter.checked(title: "x", capsule: "- **Goal:** Ma") }
        let long = "- **Goal:** " + String(repeating: "a", count: 5000)
        let (_, capsule) = try CapsuleWriter.checked(title: "Corrigir paginação", capsule: long)
        #expect(capsule.count <= CapsuleWriter.capsuleLimit + 10)
    }
}

@Suite struct SmallTalkRoutingTests {
    @Test func greetingsAreExactMatches() {
        for text in ["Oi!", "Olá", "Oie", "TESTE", "Ping?", "Oi\n\nTeste", "Obrigado."] {
            #expect(Rules.isSmallTalk(text))
        }
        for text in ["teste a API", "Oi, preciso corrigir um bug", "teste\nexecute npm test", "", "tete"] {
            #expect(!Rules.isSmallTalk(text))
        }
    }

    @Test func greetingsBypassTheGatekeeperWithoutOverridingAnExplicitAgent() async {
        let router = Router(routing: Config.defaults.routing,
                            gatekeeper: Gatekeeper(client: OpenAIClient(baseURL: URL(string: "http://127.0.0.1:1")!, apiKey: nil), model: "none"))
        let route = await router.route(Rules.analyze("Teste"), privateJob: false, continuing: nil,
                                       corrections: [], available: [.local, .agy])
        #expect(route.destination == .local && route.stage == .rule)
        let forced = await router.route(Rules.analyze("@agy Teste"), privateJob: false, continuing: nil,
                                        corrections: [], available: [.local, .agy])
        #expect(forced.destination == .agy)
    }
}
