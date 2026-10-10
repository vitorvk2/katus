import AppKit
import KatusCore

/// Opens an agent's session in Terminal, so the user can carry on by hand where the agent stopped.
enum TakeOver {
    static func command(for destination: Destination, session: String) -> String? {
        switch destination {
        case .claude: "claude --resume \(session)"
        case .codex: "codex resume \(session)"
        case .agy: "agy --conversation \(session)"
        default: nil
        }
    }

    /// The folder the engine ran the job in; sessions are tied to it.
    static func directory(of job: Job) -> String {
        job.worktree?.directory.path ?? job.cwd ?? Paths.jobFolder(job.id).path
    }

    /// Runs the command in a new Terminal window through a login shell, so the CLIs are on PATH.
    static func open(_ command: String, in directory: String) throws {
        let script = FileManager.default.temporaryDirectory.appending(path: "katus-\(UUID().uuidString.prefix(8)).command")
        let quoted = "'" + directory.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try "#!/bin/zsh -l\ncd \(quoted) || exit 1\nexec \(command)\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw KatusError("Terminal was not found.")
        }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}
