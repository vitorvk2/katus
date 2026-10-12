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

    @Test func appleConversationsCanBeDisabledWithoutChangingRoutingOrTranscription() throws {
        var settings = AgentSettings()
        settings.localModels = false
        settings.appleConversations = false
        #expect(!settings.isEnabled(.local) && !settings.isEnabled(.heavy))
        #expect(settings.activeGatekeeper == .apple && settings.activeTranscription == .apple)
        let restored = try JSONDecoder().decode(AgentSettings.self, from: JSONEncoder().encode(settings))
        #expect(!restored.appleConversations)
        #expect(try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8)).appleConversations)
        settings.localModels = true
        #expect(settings.isEnabled(.local) && settings.isEnabled(.heavy))
    }

    @Test func routingWithLocalConversationsOffUsesEnabledAgentsAndKeepsPrivateWorkLocal() async {
        let router = Router(routing: Config.defaults.routing,
                            gatekeeper: Gatekeeper(client: OpenAIClient(baseURL: URL(string: "http://127.0.0.1:1")!, apiKey: nil), model: "none"))
        let onlyCodex: Set<Destination> = [.codex]
        #expect(Router.substitute(.local, available: onlyCodex) == .codex)
        let pinned = await router.route(Rules.analyze("@local oi"), privateJob: false, continuing: nil,
                                        corrections: [], available: onlyCodex)
        #expect(pinned.destination == .codex)
        let secret = await router.route(Rules.analyze("@codex segredo #privado"), privateJob: false, continuing: nil,
                                        corrections: [], available: onlyCodex)
        #expect(!secret.destination.isCloud)
        #expect(Compaction.destination(privateJob: false, available: onlyCodex) == .codex)
        #expect(Compaction.destination(privateJob: true, available: onlyCodex) == nil)
        #expect(await ReplyQuestion.asksTheUser("Qual opção?", usingApple: false))
    }
}

@Suite struct ConversationAgentTests {
    @Test func explicitChoiceSurvivesContinuationFallbackAndStorage() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appending(path: "agent-choice-\(UUID().uuidString).sqlite"))
        var job = Job(id: "choice", title: "t", isPrivate: false, cwd: nil)
        job.applyAgentChoice(destination: .codex, setsDestination: false, text: "first")
        try store.save(job)
        job = try #require(try store.job(job.id))
        job.lastDestination = .claude // A quota fallback must not overwrite the user's choice.
        job.applyAgentChoice(destination: nil, setsDestination: false, text: "continue")
        #expect(job.preferredDestination == .codex)
        job.applyAgentChoice(destination: .codex, setsDestination: false, text: "@agy pesquisa")
        #expect(job.preferredDestination == .agy)
        job.applyAgentChoice(destination: nil, setsDestination: true, text: "automatic now")
        #expect(job.preferredDestination == nil)
    }

    @Test func oldJobsAndRequestsDecodeWithoutNewFields() throws {
        let job = Job(id: "old", title: "old", isPrivate: false, cwd: nil)
        let data = try JSONEncoder().encode(job)
        #expect(!String(decoding: data, as: UTF8.self).contains("preferredDestination"))
        #expect(try JSONDecoder().decode(Job.self, from: data).preferredDestination == nil)
        #expect(try JSONDecoder().decode(Request.self, from: Data(#"{"op":"submit","text":"hi"}"#.utf8)).setsDestination == nil)
    }

    @Test func compactionRespectsEnabledAgentsAndPrivacy() {
        #expect(Compaction.destination(privateJob: false, available: [.codex, .agy]) == .codex)
        #expect(Compaction.destination(privateJob: false, available: [.claude, .codex]) == .claude)
        #expect(Compaction.destination(privateJob: true, available: [.codex]) == nil)
        #expect(Compaction.destination(privateJob: true, available: [.heavy, .codex]) == .heavy)
    }
}

@Suite struct SummaryAgentTests {
    @Test func codexSummaryDisablesConfiguredIntegrations() {
        let config = CodexAgent.summaryConfig(.object(["mcp_servers": .object(["notion": .object([:]), "katus": .object([:])])]))
        #expect(config["mcp_servers.notion.enabled"]?.bool == false)
        #expect(config["mcp_servers.katus.enabled"]?.bool == false)
        #expect(config["features.apps"]?.bool == false)
        #expect(config["features.shell_tool"]?.bool == false)
        #expect(config["web_search"]?.string == "disabled")
    }
}
