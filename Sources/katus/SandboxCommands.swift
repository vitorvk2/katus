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
            // Each candidate is tried with a one-word request before it is kept.
            var token: String?
            for candidate in Sandbox.claudeTokenCandidates(in: printed) where Self.works(candidate, claude: claude) {
                token = candidate
                break
            }
            if token == nil {
                print("\nCould not read a working token from that. Paste the token claude printed (it stays hidden):")
                var buffer = [CChar](repeating: 0, count: 512)
                if let typed = readpassphrase("Token: ", &buffer, buffer.count, RPP_REQUIRE_TTY).map({ String(cString: $0) }),
                   Self.works(typed.trimmingCharacters(in: .whitespacesAndNewlines), claude: claude) {
                    token = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard let token else { throw ValidationError("No working token, so nothing was saved.") }
            var request = Request(op: .setClaudeToken)
            request.secret = token
            let hint = try await EngineClient().call(request).settings?.claudeTokenHint ?? "saved"
            print("\nSaved Claude's token for the sandbox (\(hint)). Scheduled runs can use Claude now.")
        }

        /// Whether Claude Code answers with this token: a one-word request, with no tools.
        static func works(_ token: String, claude: String) -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: claude)
            process.arguments = ["-p", "Reply with just: ok", "--tools", "", "--strict-mcp-config"]
            var environment = SystemEnv.forChildren()
            environment["CLAUDE_CODE_OAUTH_TOKEN"] = token
            process.environment = environment
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            return ChildProcess.runToEnd(process, timeout: 90) == 0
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
