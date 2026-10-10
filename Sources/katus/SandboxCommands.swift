import ArgumentParser
import Foundation
import KatusCore

struct SandboxCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sandbox",
        abstract: "The Docker sandbox scheduled runs work in.",
        subcommands: [Login.self, Build.self])

    struct Login: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Log Claude in for the sandbox with your Claude subscription (claude setup-token).",
            discussion: "Runs claude setup-token here, takes the token it prints and hands it to the engine, which keeps it in secrets.json. Run it in your own terminal: it opens the browser to authorize.")

        func run() async throws {
            let claude = (try? Config.load()).map { $0.binaryPath($0.claude) } ?? Paths.home.appending(path: ".local/bin/claude").path
            // `script` gives claude a terminal of its own and keeps a copy of what it printed, to read the token from.
            let transcript = FileManager.default.temporaryDirectory.appending(path: "katus-setup-token-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: transcript.path, contents: nil, attributes: [.posixPermissions: 0o600])
            defer { try? FileManager.default.removeItem(at: transcript) }
            // Spawned in this process group: Foundation's Process puts a child in a group of its own, which
            // the terminal stops as soon as it reads the keyboard.
            let arguments = ["/usr/bin/script", "-q", transcript.path, claude, "setup-token"]
            var argv = arguments.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, arguments[0], nil, nil, &argv, environ) == 0 else {
                throw ValidationError("Could not start claude setup-token.")
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            let printed = (try? String(contentsOf: transcript, encoding: .utf8)) ?? ""
            guard let token = Sandbox.claudeToken(in: printed) else {
                throw ValidationError("No token came out of claude setup-token, so nothing was saved.")
            }
            var request = Request(op: .setClaudeToken)
            request.secret = token
            let hint = try await EngineClient().call(request).settings?.claudeTokenHint ?? "saved"
            print("\nSaved Claude's token for the sandbox (\(hint)). Scheduled runs can use Claude now.")
        }
    }

    struct Build: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Build the sandbox image again, with the latest Claude Code and Codex.")

        func run() async throws {
            Terminal.err(Terminal.dim("building \(Sandbox.image)…") + "\n")
            try await Sandbox.buildImage(fresh: true)
            print("Built \(Sandbox.image).")
        }
    }
}
