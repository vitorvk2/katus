import Foundation
import Testing
@testable import KatusCore

@Suite struct AgentSettingsTests {
    @Test func conductorFollowsClaude() {
        var settings = AgentSettings()
        settings.set(.claude, enabled: false)
        #expect(!settings.isEnabled(.conductor))
        #expect(settings.isEnabled(.local) && settings.isEnabled(.heavy))
        settings.set(.local, enabled: false)
        #expect(settings.isEnabled(.local))
    }

    @Test func turnedOffAgentsHaveStandIns() {
        let onlyLocal: Set<Destination> = [.local, .heavy]
        #expect(Router.substitute(.claude, available: [.local, .heavy, .agy]) == .agy)
        #expect(Router.substitute(.codex, available: [.local, .heavy, .agy]) == .agy)
        #expect(Router.substitute(.codex, available: [.local, .heavy, .claude]) == .claude)
        #expect(Router.substitute(.openrouter, available: [.local, .heavy, .agy]) == .agy)
        #expect(Router.substitute(.openrouter, available: onlyLocal) == .local)
        #expect(Router.substitute(.conductor, available: onlyLocal) == .heavy)
    }

    @Test func forcedAgentThatIsOffIsReplaced() async {
        let router = Router(routing: Config.defaults.routing,
                            gatekeeper: Gatekeeper(client: OpenAIClient(baseURL: URL(string: "http://127.0.0.1:1")!, apiKey: nil), model: "none"))
        let route = await router.route(Rules.analyze("@claude escreve um email"), privateJob: false, continuing: nil,
                                       corrections: [], available: [.local, .heavy, .agy])
        #expect(route.destination == .agy)
        #expect(route.reason.contains("turned off"))
    }

    @Test func gatekeeperOnlyOffersAvailableDestinations() {
        let prompt = Gatekeeper.instructions(available: [.local, .heavy, .codex])
        #expect(prompt.contains("- codex:"))
        #expect(!prompt.contains("- claude:"))
        #expect(!prompt.contains("- openrouter:"))
        let names = Gatekeeper.schema(available: [.local, .codex])["properties"]?["destination"]?["enum"]?.array?.compactMap(\.string)
        #expect(names == ["local", "codex"])
    }

    @Test func olderSettingsFilesKeepTheirSwitches() throws {
        let old = Data(#"{"claude": false, "codex": true, "agy": true, "openrouter": false}"#.utf8)
        let settings = try JSONDecoder().decode(AgentSettings.self, from: old)
        #expect(!settings.claude && !settings.openrouter)
        #expect(settings.gatekeeper == .apple && settings.transcription == .apple)
    }

    @Test func localWorkFallsBackToCloudOnlyWhenNothingRunsOnTheMac() {
        let cloud: Set<Destination> = [.claude, .agy, .openrouter]
        #expect(Router.substitute(.local, available: cloud) == .openrouter)
        #expect(Router.substitute(.heavy, available: cloud) == .claude)
        let settings = try? JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(settings?.localModels == true)
    }

    @Test func appleDoesTheWorkWhileLocalModelsAreOff() {
        var settings = AgentSettings()
        settings.gatekeeper = .gemma
        settings.transcription = .gemma
        settings.localModels = false
        #expect(settings.activeGatekeeper == .apple && settings.activeTranscription == .apple)
        settings.localModels = true
        #expect(settings.activeGatekeeper == .gemma && settings.activeTranscription == .gemma)
    }
}
