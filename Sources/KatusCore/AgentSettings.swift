import Foundation

/// Which on-device model does a job: Apple's (fast, built into macOS) or Gemma on oMLX (more accurate).
public enum OnDeviceModel: String, Codable, CaseIterable, Sendable {
    case apple
    case gemma
}

/// Which cloud agents the user allows, whether the oMLX models run, and which on-device model
/// routes and transcribes.
public struct AgentSettings: Codable, Sendable, Equatable {
    public var claude = true
    public var codex = true
    public var agy = true
    public var openrouter = true
    public var gatekeeper: OnDeviceModel = .apple
    public var transcription: OnDeviceModel = .apple
    /// The oMLX models (Gemma, embeddings). Off means Katus never calls oMLX, not even to check it.
    public var localModels = true
    /// Apple may answer and summarize conversations, independently of routing and transcription.
    public var appleConversations = true
    /// Code jobs in a git repository run in their own worktree instead of the user's checkout.
    public var worktrees = true
    /// Scheduled runs work inside a Docker container that sees only their folder, not the rest of the Mac.
    public var sandboxSchedules = true
    /// Agents in the sandbox reach Katus's tools (memory, earlier jobs, schedules) over the bridge.
    public var bridge = true
    /// The port of the bridge, on the Mac's loopback; containers reach it at host.docker.internal.
    public var bridgePort = 47821

    public init() {}

    /// The model that routes right now: Apple whenever the oMLX models are off, whatever was picked.
    public var activeGatekeeper: OnDeviceModel { localModels ? gatekeeper : .apple }
    public var activeTranscription: OnDeviceModel { localModels ? transcription : .apple }

    /// Keys missing from an older settings file keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claude = try c.decodeIfPresent(Bool.self, forKey: .claude) ?? true
        codex = try c.decodeIfPresent(Bool.self, forKey: .codex) ?? true
        agy = try c.decodeIfPresent(Bool.self, forKey: .agy) ?? true
        openrouter = try c.decodeIfPresent(Bool.self, forKey: .openrouter) ?? true
        gatekeeper = try c.decodeIfPresent(OnDeviceModel.self, forKey: .gatekeeper) ?? .apple
        transcription = try c.decodeIfPresent(OnDeviceModel.self, forKey: .transcription) ?? .apple
        localModels = try c.decodeIfPresent(Bool.self, forKey: .localModels) ?? true
        appleConversations = try c.decodeIfPresent(Bool.self, forKey: .appleConversations) ?? true
        worktrees = try c.decodeIfPresent(Bool.self, forKey: .worktrees) ?? true
        sandboxSchedules = try c.decodeIfPresent(Bool.self, forKey: .sandboxSchedules) ?? true
        bridge = try c.decodeIfPresent(Bool.self, forKey: .bridge) ?? true
        bridgePort = try c.decodeIfPresent(Int.self, forKey: .bridgePort) ?? 47821
    }

    /// The conductor is Claude, so it follows Claude's switch.
    public func isEnabled(_ destination: Destination) -> Bool {
        switch destination {
        case .claude, .conductor: claude
        case .codex: codex
        case .agy: agy
        case .openrouter: openrouter
        case .local, .heavy: localModels || appleConversations
        }
    }

    public mutating func set(_ destination: Destination, enabled: Bool) {
        switch destination {
        case .claude, .conductor: claude = enabled
        case .codex: codex = enabled
        case .agy: agy = enabled
        case .openrouter: openrouter = enabled
        case .local, .heavy: break
        }
    }

    public static func load(from url: URL = Paths.base.appending(path: "settings.json")) -> AgentSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(AgentSettings.self, from: data) else { return AgentSettings() }
        return settings
    }

    public func save(to url: URL = Paths.base.appending(path: "settings.json")) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// What the app shows in Settings. The key itself never leaves the engine.
public struct SettingsInfo: Codable, Sendable, Equatable {
    public var agents: AgentSettings
    public var availableDestinations: [Destination]?
    /// Last characters of the saved OpenRouter key, e.g. "…a1b2"; nil when there is none.
    public var openRouterKeyHint: String?
    /// The same for the token Claude uses in the sandbox (`claude setup-token`).
    public var claudeTokenHint: String?
    /// Why the sandbox bridge is not listening, when it should be.
    public var bridgeProblem: String?
    public var telegram: TelegramInfo?

    public init(agents: AgentSettings, openRouterKeyHint: String? = nil, claudeTokenHint: String? = nil,
                bridgeProblem: String? = nil, availableDestinations: [Destination]? = nil, telegram: TelegramInfo? = nil) {
        self.agents = agents
        self.availableDestinations = availableDestinations
        self.openRouterKeyHint = openRouterKeyHint
        self.claudeTokenHint = claudeTokenHint
        self.bridgeProblem = bridgeProblem
        self.telegram = telegram
    }
}

/// Secrets the engine keeps for itself, in a file only the user can read.
/// The Keychain is avoided on purpose: the engine binary changes with every update,
/// and each change would make macOS ask again for access to the item.
public enum SecretStore {
    static var url: URL { Paths.base.appending(path: "secrets.json") }

    public static func telegramToken() -> String? { secret("telegramToken") }

    public static func setTelegramToken(_ token: String?) throws { try setSecret("telegramToken", token) }

    public static func openRouterKey() -> String? { secret("openrouterKey") }

    /// Saves the key, or removes it when `key` is nil or empty.
    public static func setOpenRouterKey(_ key: String?) throws { try setSecret("openrouterKey", key) }

    /// Claude's long-lived token from `claude setup-token`: in the sandbox there is no Keychain to log in from.
    public static func claudeToken() -> String? { secret("claudeToken") }

    public static func setClaudeToken(_ token: String?) throws { try setSecret("claudeToken", token) }

    static func secret(_ name: String) -> String? {
        guard let data = try? Data(contentsOf: url), let json = JSONValue.parse(data) else { return nil }
        return json[name]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Changes one secret and keeps the others.
    static func setSecret(_ name: String, _ value: String?) throws {
        var secrets = (try? Data(contentsOf: url)).flatMap(JSONValue.parse)?.object ?? [:]
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        secrets[name] = trimmed.isEmpty ? nil : .string(trimmed)
        try Paths.ensure()
        try Data(JSONValue.object(secrets).compactText.utf8).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    public static func hint(_ key: String?) -> String? {
        guard let key, key.count > 4 else { return key == nil ? nil : "set" }
        return "…" + key.suffix(4)
    }
}
