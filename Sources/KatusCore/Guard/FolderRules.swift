import Foundation

/// How much agents may do in a folder without asking.
public enum TrustLevel: String, Codable, Sendable, CaseIterable {
    /// Everything runs; nothing is asked.
    case free
    /// Routine work runs; the on-device model asks about what is irreversible or reaches outside.
    case normal
    /// Only reading and editing inside the job's folder run; everything else is asked.
    case careful
}

/// Rules the user attached to a folder. They apply to everything below it, and the
/// closest folder's level wins, like a `.gitignore` cascade.
public struct FolderRule: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64?
    /// Absolute path, without a trailing slash.
    public var path: String
    /// Nil keeps the level of the folders above.
    public var level: TrustLevel?
    /// Rules in plain words, read by the on-device model ("never push to main", "no emails to clients").
    public var notes: String
    public var updatedAt: Date

    public init(path: String, level: TrustLevel?, notes: String) {
        self.path = FolderPolicy.normalize(path)
        self.level = level
        self.notes = notes
        self.updatedAt = .now
    }
}

/// The rules in force for one folder, gathered from it and every folder above it.
public struct FolderPolicy: Sendable, Equatable {
    public var level: TrustLevel
    /// Notes from the outermost folder to the closest, each with the folder it came from.
    public var notes: [String]
    /// The project's own instructions for agents (CLAUDE.md, AGENTS.md), clipped.
    public var instructions: String

    public init(level: TrustLevel = .normal, notes: [String] = [], instructions: String = "") {
        self.level = level
        self.notes = notes
        self.instructions = instructions
    }

    public static func normalize(_ path: String) -> String {
        InstantRules.canonical(Paths.expand(path))
    }

    /// Rules whose folder contains `folder`, outermost first.
    static func applicable(_ rules: [FolderRule], to folder: String) -> [FolderRule] {
        let target = normalize(folder)
        return rules.filter { target == $0.path || target.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            .sorted { $0.path.count < $1.path.count }
    }

    public static func resolve(_ rules: [FolderRule], folder: String?) -> FolderPolicy {
        guard let folder else { return FolderPolicy() }
        var policy = FolderPolicy()
        for rule in applicable(rules, to: folder) {
            if let level = rule.level { policy.level = level }
            let notes = rule.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty { policy.notes.append("In \(rule.path): \(notes)") }
        }
        policy.instructions = projectInstructions(for: folder)
        return policy
    }

    /// CLAUDE.md and AGENTS.md from the folder up to its repository root (or home), closest first.
    public static func instructionFiles(for folder: String) -> [String] {
        let fm = FileManager.default
        let home = Paths.home.standardizedFileURL.path
        var current = URL(fileURLWithPath: normalize(folder), isDirectory: true)
        var files: [String] = []
        while current.path.hasPrefix(home), current.path != home {
            for name in ["CLAUDE.md", "AGENTS.md"] {
                let file = current.appending(path: name).path
                if fm.fileExists(atPath: file) { files.append(file) }
            }
            if fm.fileExists(atPath: current.appending(path: ".git").path) { break }
            current.deleteLastPathComponent()
        }
        return files
    }

    static func projectInstructions(for folder: String, limit: Int = 2400) -> String {
        let parts = instructionFiles(for: folder).compactMap { file -> String? in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8), !text.isEmpty else { return nil }
            return "\(file):\n\(text)"
        }
        let joined = parts.joined(separator: "\n\n")
        return joined.count > limit ? String(joined.prefix(limit)) + "\n…" : joined
    }
}
