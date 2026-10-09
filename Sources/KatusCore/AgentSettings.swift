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
    /// Code jobs in a git repository run in their own worktree instead of the user's checkout.
    public var worktrees = true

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
        worktrees = try c.decodeIfPresent(Bool.self, forKey: .worktrees) ?? true
    }

    /// The conductor is Claude, so it follows Claude's switch.
    public func isEnabled(_ destination: Destination) -> Bool {
        switch destination {
        case .claude, .conductor: claude
        case .codex: codex
        case .agy: agy
        case .openrouter: openrouter
        case .local, .heavy: true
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
    /// Last characters of the saved OpenRouter key, e.g. "…a1b2"; nil when there is none.
    public var openRouterKeyHint: String?
}

/// Secrets the engine keeps for itself, in a file only the user can read.
/// The Keychain is avoided on purpose: the engine binary changes with every update,
/// and each change would make macOS ask again for access to the item.
public enum SecretStore {
    static var url: URL { Paths.base.appending(path: "secrets.json") }

    public static func openRouterKey() -> String? {
        guard let data = try? Data(contentsOf: url), let json = JSONValue.parse(data) else { return nil }
        return json["openrouterKey"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Saves the key, or removes it when `key` is nil or empty.
    public static func setOpenRouterKey(_ key: String?) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let json: JSONValue = trimmed.isEmpty ? .object([:]) : .object(["openrouterKey": .string(trimmed)])
        try Paths.ensure()
        try Data(json.compactText.utf8).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    public static func hint(_ key: String?) -> String? {
        guard let key, key.count > 4 else { return key == nil ? nil : "set" }
        return "…" + key.suffix(4)
    }
}
