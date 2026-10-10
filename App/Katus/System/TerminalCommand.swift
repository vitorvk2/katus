import AppKit
import KatusCore

/// Runs a katus command in Terminal, for the ones that need the user there: logging in opens the
/// browser and asks for a code. A .command file opens in Terminal without asking for control of it.
enum TerminalCommand {
    static func run(_ command: String, named name: String) {
        let folder = Paths.base.appending(path: "sandbox", directoryHint: .isDirectory)
        let file = folder.appending(path: "\(name).command")
        let katus = Paths.home.appending(path: ".local/bin/katus").path
        let line = command.hasPrefix("katus ") ? "\"\(katus)\" " + command.dropFirst(6) : command
        let script = "#!/bin/zsh\nclear\n\(line)\necho\nread -k1 \"?Press any key to close.\"\n"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(script.utf8).write(to: file, options: .atomic)
            chmod(file.path, 0o700)
            NSWorkspace.shared.open(file)
        } catch {
            NSSound.beep()
        }
    }
}
