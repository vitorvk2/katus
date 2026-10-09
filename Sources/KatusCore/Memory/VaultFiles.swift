import Foundation

/// File access to the vaults, confined to their folders, with git history.
public struct VaultFiles: Sendable {
    public let vaults: [Config.Vault]

    public init(vaults: [Config.Vault]) {
        self.vaults = vaults
    }

    public func vault(named name: String) -> Config.Vault? {
        vaults.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Resolves `Notes/memoria/X.md` to a file inside that vault, refusing anything that escapes it.
    public func resolve(_ reference: String) throws -> (vault: Config.Vault, relative: String, url: URL) {
        let parts = reference.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let vault = vault(named: parts[0]) else {
            throw KatusError("unknown note \(reference); use a path like \(vaults.first?.name ?? "Notes")/folder/Note.md")
        }
        let root = vault.url.standardizedFileURL.path
        let url = vault.url.appending(path: parts[1]).standardizedFileURL
        guard url.path.hasPrefix(root + "/") else { throw KatusError("\(reference) is outside the vault") }
        return (vault, String(url.path.dropFirst(root.count + 1)), url)
    }

    public func canWrite(_ vault: Config.Vault, relative: String) -> Bool {
        if vault.writable.contains("*") { return true }
        guard let top = relative.split(separator: "/").first else { return false }
        return vault.writable.contains(String(top))
    }

    public func read(_ reference: String) throws -> String {
        let (_, _, url) = try resolve(reference)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Writes a whole note. Refuses folders the vault does not open to agents.
    public func write(_ reference: String, content: String) throws {
        let (vault, relative, url) = try resolve(reference)
        guard canWrite(vault, relative: relative) else {
            throw KatusError("agents may only write to \(vault.writable.joined(separator: ", ")) in \(vault.name)")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Vault notes cannot contain path separators or the characters Obsidian rejects in titles.
    public static func fileName(_ title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|#^[]"))
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(cleaned.prefix(90)).trimmingCharacters(in: .whitespaces)
    }

    /// The user's vault forbids dashes used as punctuation.
    public static func plain(_ text: String) -> String {
        text.replacing(" — ", with: ", ").replacing("—", with: ", ").replacing(" – ", with: ", ").replacing("–", with: "-")
    }

    // MARK: Git

    /// Commits only `paths`, so the user's own uncommitted edits are never swept in.
    public func commit(_ vault: Config.Vault, paths: [String], message: String) {
        guard FileManager.default.fileExists(atPath: vault.url.appending(path: ".git").path), !paths.isEmpty else { return }
        _ = Self.git(vault.url, ["add", "-A", "--"] + paths)
        _ = Self.git(vault.url, ["commit", "-q", "-m", message, "--"] + paths)
    }

    @discardableResult
    static func git(_ directory: URL, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return ChildProcess.runToEnd(process, timeout: 30) ?? -1
    }
}
