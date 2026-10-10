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
            abstract: "Log an agent in for the sandbox: claude (your subscription, through claude setup-token) or agy.",
            discussion: "claude: runs claude setup-token here and hands the token to the engine, which keeps it in secrets.json. agy: opens agy in the sandbox's container to log in once; its login stays in the sandbox's home folder. Run it in your own terminal: it opens the browser to authorize.")

        @Argument(help: "claude or agy.")
        var agent = "claude"

        func run() async throws {
            switch Destination(alias: agent) {
            case .claude: try await logInClaude()
            case .agy: try await logInAgy()
            default: throw ValidationError("Only claude and agy log in for the sandbox; Codex uses your current login.")
            }
        }

        private func logInClaude() async throws {
            let claude = (try? Config.load()).map { $0.binaryPath($0.claude) } ?? Paths.home.appending(path: ".local/bin/claude").path
            // `script` gives claude a terminal of its own and keeps a copy of what it printed, to read the token from.
            let transcript = FileManager.default.temporaryDirectory.appending(path: "katus-setup-token-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: transcript.path, contents: nil, attributes: [.posixPermissions: 0o600])
            defer { try? FileManager.default.removeItem(at: transcript) }
            try Self.runHere(["/usr/bin/script", "-q", transcript.path, claude, "setup-token"])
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

        /// agy logs in through its own screen, in the container, and keeps the login in the sandbox's home.
        private func logInAgy() async throws {
            Terminal.err(Terminal.dim("getting the sandbox ready…") + "\n")
            try await Sandbox.prepare()
            try FileManager.default.createDirectory(at: Sandbox.homeFolder, withIntermediateDirectories: true)
            print("agy opens in the sandbox. Log in, then leave it with Ctrl-C twice.\n")
            let home = "type=bind,source=\(Sandbox.homeFolder.path),target=/home/katus"
            try Self.runHere(["/usr/bin/env", "docker", "run", "--interactive", "--tty", "--rm", "--mount", home, Sandbox.image, "agy"])
            let check = try await ChildProcess.output(
                executable: "/usr/bin/env",
                arguments: ["docker", "run", "--rm", "--mount", home, Sandbox.image, "agy", "--print", "Reply with just: ok"],
                cwd: Paths.home, environment: SystemEnv.forChildren(), timeout: .seconds(120))
            guard check.status == 0 else {
                throw ValidationError("agy is not logged in for the sandbox yet: \(check.stderr.suffix(300))")
            }
            print("\nagy is logged in for the sandbox. Scheduled runs can use it now.")
        }

        /// Runs a program on this terminal, in its foreground process group: Foundation's Process puts a
        /// child in a group of its own, which the terminal stops as soon as it reads the keyboard.
        static func runHere(_ arguments: [String]) throws {
            var argv = arguments.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, arguments[0], nil, nil, &argv, environ) == 0 else {
                throw ValidationError("Could not start \(arguments.dropFirst().first ?? arguments[0]).")
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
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
