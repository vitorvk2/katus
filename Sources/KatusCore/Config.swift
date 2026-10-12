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
        public var embedding: String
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

    /// An Obsidian vault the memory reads and, in the allowed folders, writes.
    public struct Vault: Codable, Sendable {
        public var name: String
        public var path: String
        /// Top-level folders agents may write to; `*` means anywhere.
        public var writable: [String]
        /// Folders left out of the index.
        public var exclude: [String]

        public var url: URL { URL(fileURLWithPath: Paths.expand(path), isDirectory: true) }
    }

    public struct Memory: Codable, Sendable {
        /// The user's own vault, their personal brain. Facts about them go to its `memoria/` folder;
        /// everything about executions (jobs, agent knowledge, proposals) stays in Katus's SQLite.
        public var vault: Vault
        /// Let the local model propose memories after each job (they wait for review).
        public var proposeMemories: Bool
        /// Folders whose jobs are walled off from long-term memory, both ways: their agents cannot
        /// search, read or write it, and nothing from them (capsules, proposals) enters it. Meant for
        /// work folders when the vault is personal.
        public var isolatedFolders: [String]

        /// True when `path` is one of the isolated folders or inside one, symlinks resolved on both sides.
        public func isolates(_ path: String?) -> Bool {
            guard let path, !path.isEmpty, !isolatedFolders.isEmpty else { return false }
            let candidates = Self.forms(of: path)
            return isolatedFolders.contains { folder in
                Self.forms(of: folder).contains { root in
                    candidates.contains { $0 == root || $0.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
                }
            }
        }

        private static func forms(of path: String) -> Set<String> {
            let url = URL(fileURLWithPath: Paths.expand(path)).standardizedFileURL
            return [url.path, url.resolvingSymlinksInPath().path]
        }
    }

    /// Daily copies of the database, made by a LaunchAgent that `katus install` sets up.
    public struct Backup: Codable, Sendable {
        /// Where the copies go; empty turns the daily copy off.
        public var folder: String
        /// How many days of copies are kept.
        public var keep: Int
        /// The hour of the day (0 to 23) the copy is made.
        public var hour: Int
    }

    public var omlx: OMLX
    public var openrouterURL: String
    public var models: Models
    public var routing: Routing
    public var claude: CLI
    public var codex: CLI
    public var agy: CLI
    public var memory: Memory
    public var maxConcurrentAgents: Int
    /// Where code jobs get their git worktrees, one folder per repository. Kept out of
    /// Application Support because build tools often break on the space in that path.
    public var worktrees: String
    /// How long an agent's permission request waits for an answer before it is denied.
    public var approvalMinutes: Int
    /// A CLI agent that prints nothing for this long, while it waits neither on the user nor on its
    /// subtasks, is taken as stuck and stopped. 0 never stops one.
    public var agentIdleMinutes: Int
    /// Code signing identity for the installed engine. A stable signature keeps macOS privacy
    /// grants (Documents, iCloud Drive) across updates; agents inherit them. Empty skips signing.
    public var signingIdentity: String
    public var profile: String
    public var vocabulary: [String]
    public var telegram = TelegramSettings()
    public var backup: Backup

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
            claudeViaAgy: "claude-opus-5-5-high",
            embedding: "mlx-community--embeddinggemma-300m-8bit"
        ),
        routing: Routing(gatekeeperTokenLimit: 4000, minConfidence: 0.55),
        claude: CLI(binary: "~/.local/bin/claude", arguments: []),
        codex: CLI(binary: "~/.local/bin/codex", arguments: []),
        agy: CLI(binary: "~/.local/bin/agy", arguments: ["--sandbox", "--dangerously-skip-permissions"]),
        memory: Memory(
            vault: Vault(name: "Notes", path: "~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Notes",
                         writable: ["memoria"], exclude: [".obsidian", ".trash", ".claude", "assets", "arquivo"]),
            proposeMemories: true,
            isolatedFolders: []
        ),
        maxConcurrentAgents: 3,
        worktrees: "~/.katus/worktrees",
        approvalMinutes: 30,
        agentIdleMinutes: 30,
        signingIdentity: "Apple Development",
        profile: "The user is a software developer. Always answer in Brazilian Portuguese, direct and technical.",
        vocabulary: ["Katus", "Codex", "Claude", "agy", "Gemini", "Notion", "Obsidian", "oMLX"],
        backup: Backup(folder: "~/Library/Mobile Documents/com~apple~CloudDocs/Katus", keep: 4, hour: 9)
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
        var config = try JSONDecoder().decode(Config.self, from: merged)
        // Files written by older versions hold the old defaults; they meant "whatever Katus uses".
        if config.codex.arguments == ["--sandbox", "workspace-write"] { config.codex.arguments = [] }
        if config.claude.arguments == ["--permission-mode", "acceptEdits"] { config.claude.arguments = [] }
        return config
    }

    public func binaryPath(_ cli: CLI) -> String { Paths.expand(cli.binary) }

    public var worktreeRoot: URL { URL(fileURLWithPath: Paths.expand(worktrees), isDirectory: true) }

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
