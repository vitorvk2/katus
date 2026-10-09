import Foundation

/// Engine configuration. The user's file is merged on top of the defaults,
/// so it only needs to contain what changes.
public struct Config: Codable, Sendable {
    public struct OMLX: Codable, Sendable {
        public var url: String
        /// When empty, `auth.api_key` is read from `~/.omlx/settings.json`.
        public var key: String?
    }

    public struct Models: Codable, Sendable {
        public var gatekeeper: String
        /// Speech to text; Gemma 4 E2B takes audio natively, so it doubles as the transcriber.
        public var transcriber: String
        public var local: String
        public var heavy: String
        public var openrouter: String
        public var claude: String?
        public var conductor: String?
        public var codex: String?
        public var agy: String?
        /// Claude model served through Antigravity, used when the Claude quota runs out.
        public var claudeViaAgy: String
    }

    public struct Routing: Codable, Sendable {
        /// Above this the gatekeeper does not even read the input: it goes straight
        /// to the conductor (or to the heavy local model when private).
        public var gatekeeperTokenLimit: Int
        public var minConfidence: Double
    }

    public struct CLI: Codable, Sendable {
        public var binary: String
        public var arguments: [String]
    }

    public var omlx: OMLX
    public var openrouterURL: String
    public var models: Models
    public var routing: Routing
    public var claude: CLI
    public var codex: CLI
    public var agy: CLI
    public var maxConcurrentAgents: Int
    public var profile: String
    public var vocabulary: [String]

    public static let defaults = Config(
        omlx: OMLX(url: "http://127.0.0.1:19595/v1", key: nil),
        openrouterURL: "https://openrouter.ai/api/v1",
        models: Models(
            gatekeeper: "mlx-community--gemma-4-e2b-it-4bit",
            transcriber: "mlx-community--gemma-4-e2b-it-4bit",
            local: "mlx-community--gemma-4-e2b-it-4bit",
            heavy: "mlx-community--gemma-4-e4b-it-4bit",
            openrouter: "openrouter/free",
            claude: nil,
            conductor: nil,
            codex: nil,
            agy: nil,
            claudeViaAgy: "claude-opus-5-5-high"
        ),
        routing: Routing(gatekeeperTokenLimit: 4000, minConfidence: 0.55),
        claude: CLI(binary: "~/.local/bin/claude", arguments: ["--permission-mode", "acceptEdits"]),
        codex: CLI(binary: "~/.local/bin/codex", arguments: ["--sandbox", "workspace-write"]),
        agy: CLI(binary: "~/.local/bin/agy", arguments: ["--sandbox", "--dangerously-skip-permissions"]),
        maxConcurrentAgents: 3,
        profile: "The user is a software developer. Always answer in Brazilian Portuguese, direct and technical.",
        vocabulary: ["Katus", "Codex", "Claude", "agy", "Gemini", "Notion", "Obsidian", "oMLX"]
    )

    /// Reads the user's file, creating it with the defaults when missing.
    public static func load(from url: URL = Paths.config) throws -> Config {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let defaultsJSON = try encoder.encode(defaults)
        guard let data = try? Data(contentsOf: url) else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try defaultsJSON.write(to: url)
            return defaults
        }
        guard let user = JSONValue.parse(data), let base = JSONValue.parse(defaultsJSON) else {
            throw KatusError("invalid config.json at \(url.path)")
        }
        let merged = try JSONEncoder().encode(base.merging(user))
        return try JSONDecoder().decode(Config.self, from: merged)
    }

    public func binaryPath(_ cli: CLI) -> String { Paths.expand(cli.binary) }

    public func model(for destination: Destination) -> String? {
        switch destination {
        case .local: models.local
        case .heavy: models.heavy
        case .openrouter: models.openrouter
        case .claude: models.claude
        case .conductor: models.conductor
        case .codex: models.codex
        case .agy: models.agy
        }
    }
}
