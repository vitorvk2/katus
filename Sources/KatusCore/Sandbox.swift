import Foundation

/// Runs an agent CLI inside a Docker container that sees only the folders it is given, so a run
/// nobody watches (a schedule's) cannot reach the rest of the Mac. The conversation with the agent
/// still goes over stdin and stdout, so the guard and the user's answers work as they do outside.
public struct SandboxRun: Sendable, Equatable {
    public struct Mount: Sendable, Equatable {
        public var path: String
        public var readOnly: Bool
        /// Where it appears in the container; the same path by default, so paths read the same on both sides.
        public var target: String

        public init(_ path: String, readOnly: Bool = false, target: String? = nil) {
            self.path = path
            self.readOnly = readOnly
            self.target = target ?? path
        }
    }

    public var name: String
    public var image: String
    public var workdir: String
    public var mounts: [Mount]
    /// Passed to the container by name; the values travel in the docker client's environment, not on
    /// its command line, so tokens never show in a process list.
    public var environment: [String: String]

    /// The docker command that runs `command` in the container.
    public func wrap(_ command: String, arguments: [String]) -> (executable: String, arguments: [String]) {
        var args = ["docker", "run", "--interactive", "--rm", "--init", "--name", name,
                    "--label", Sandbox.label, "--workdir", workdir]
        for mount in mounts {
            args += ["--mount", "type=bind,source=\(mount.path),target=\(mount.target)" + (mount.readOnly ? ",readonly" : "")]
        }
        for key in environment.keys.sorted() { args += ["--env", key] }
        return ("/usr/bin/env", args + [image, command] + arguments)
    }

    /// The docker client's own environment, with the values the container takes by name.
    public func clientEnvironment(_ base: [String: String]) -> [String: String] {
        base.merging(environment) { $1 }
    }

    /// Removes the container if it is still there: a client stopped hard leaves it running.
    public func remove() async {
        _ = try? await Sandbox.docker(["rm", "--force", name], timeout: .seconds(20))
    }
}

public enum Sandbox {
    /// Bumped whenever the image below changes, so the next sandboxed run builds the new one.
    public static let image = "katus-agent:2"
    static let label = "dev.katus.sandbox=1"
    /// The user the image runs agents as: Claude Code refuses to skip its permission prompts as root.
    static let home = "/home/katus"

    /// Folders the sandbox keeps between runs: the agents' own homes, with their sessions and logins.
    public static var homes: URL { Paths.base.appending(path: "sandbox", directoryHint: .isDirectory) }

    static let dockerfile = """
    FROM node:22-bookworm-slim
    RUN apt-get update \\
     && apt-get install -y --no-install-recommends git ca-certificates curl python3 ripgrep jq procps \\
     && rm -rf /var/lib/apt/lists/*
    RUN npm install -g @anthropic-ai/claude-code @openai/codex && npm cache clean --force
    RUN curl -fsSL https://antigravity.google/cli/install.sh | bash -s -- --dir /usr/local/bin
    COPY katus-bridge /usr/local/bin/katus-bridge
    RUN chmod 755 /usr/local/bin/katus-bridge && useradd --create-home --uid 1001 --shell /bin/bash katus
    USER katus
    WORKDIR /home/katus
    """

    /// Connects an MCP client in the container to Katus's tools on the Mac (`SandboxBridge`).
    static let bridgeScript = """
    #!/usr/bin/env python3
    \"\"\"Connects an agent's MCP client in the sandbox to Katus on the Mac: its stdin and stdout go over TCP.\"\"\"
    import os, socket, threading

    host, _, port = os.environ.get("KATUS_BRIDGE", "host.docker.internal:47821").rpartition(":")
    sock = socket.create_connection((host, int(port)))
    sock.sendall((os.environ.get("KATUS_BRIDGE_TOKEN", "") + "\\n").encode())

    def forward_input():
        try:
            for chunk in iter(lambda: os.read(0, 65536), b""):
                sock.sendall(chunk)
        finally:
            try:
                sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass

    threading.Thread(target=forward_input, daemon=True).start()
    while True:
        data = sock.recv(65536)
        if not data:
            break
        os.write(1, data)
    """

    @discardableResult
    static func docker(_ arguments: [String], timeout: Duration = .seconds(30)) async throws -> String {
        let result = try await ChildProcess.output(executable: "/usr/bin/env", arguments: ["docker"] + arguments,
                                                   cwd: Paths.home, environment: SystemEnv.forChildren(), timeout: timeout)
        guard result.status == 0 else {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw KatusError(message.isEmpty ? "docker \(arguments.first ?? "") failed" : message)
        }
        return result.stdout
    }

    static func isInstalled() async -> Bool {
        (try? await docker(["--version"], timeout: .seconds(10))) != nil
    }

    static func isRunning() async -> Bool {
        (try? await docker(["info", "--format", "{{.ServerVersion}}"], timeout: .seconds(15))) != nil
    }

    /// Docker running and the image built. Docker Desktop is opened when it is closed, and given two
    /// minutes to come up; the first sandboxed run builds the image, which takes a few minutes.
    public static func prepare(building: @Sendable () async -> Void = {}) async throws {
        if !(await isRunning()) {
            Log.info("sandbox: opening Docker")
            _ = try? await ChildProcess.output(executable: "/usr/bin/open", arguments: ["-a", "Docker"], cwd: Paths.home,
                                               environment: SystemEnv.forChildren(), timeout: .seconds(20))
            var up = false
            for _ in 0..<40 where !up {
                try await Task.sleep(for: .seconds(3))
                up = await isRunning()
            }
            guard up else { throw KatusError("Docker did not start within 2 minutes, so this run did not happen.") }
        }
        if (try? await docker(["image", "inspect", image], timeout: .seconds(20))) == nil {
            await building()
            try await buildImage()
        }
    }

    /// `fresh` builds without the cache, to pick up new releases of the agent CLIs.
    public static func buildImage(fresh: Bool = false) async throws {
        let context = homes.appending(path: "image", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        try Data((dockerfile + "\n").utf8).write(to: context.appending(path: "Dockerfile"), options: .atomic)
        try Data(bridgeScript.utf8).write(to: context.appending(path: "katus-bridge"), options: .atomic)
        Log.info("sandbox: building \(image)")
        try await docker(["build", "--tag", image] + (fresh ? ["--no-cache"] : []) + [context.path], timeout: .seconds(1200))
    }

    /// What may be the long-lived token `claude setup-token` printed, most likely first. The terminal
    /// recording draws spaces as cursor moves and redraws lines, so the token can come out with letters
    /// of what followed it: each candidate is also offered cut after its last "AA", where these tokens end.
    public static func claudeTokenCandidates(in output: String) -> [String] {
        var text = output
        // Cursor moves forward stand for spaces; other terminal codes and links come out.
        while let move = text.range(of: "\u{1B}\\[([0-9]*)C", options: .regularExpression) {
            let count = Int(text[move].dropFirst(2).dropLast()) ?? 1
            text.replaceSubrange(move, with: String(repeating: " ", count: max(1, count)))
        }
        for pattern in ["\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", "\u{1B}\\[[0-9;?>=]*[A-Za-z]", "\u{1B}."] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        func isTokenCharacter(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") }
        var candidates: [String] = []
        for (index, line) in lines.enumerated() {
            var rest = line[...]
            while let begin = rest.range(of: "sk-ant-oat")?.lowerBound {
                let tail = rest[begin...]
                var token = String(tail.prefix(while: isTokenCharacter))
                // A token wrapped at the terminal's width goes on in the lines right under it.
                if token.count == tail.count {
                    var next = index + 1
                    while next < lines.count, !lines[next].isEmpty, lines[next].allSatisfy(isTokenCharacter) {
                        token += lines[next]
                        next += 1
                    }
                }
                if token.count >= 40 {
                    candidates.append(token)
                    if let end = token.range(of: "AA", options: .backwards), end.upperBound != token.endIndex {
                        candidates.append(String(token[..<end.upperBound]))
                    }
                }
                rest = tail.dropFirst(10)
            }
        }
        var seen = Set<String>()
        return candidates.sorted { $0.count > $1.count }.filter { seen.insert($0).inserted }
    }

    /// What Settings shows about the sandbox: Docker, the image, and who can log in inside it.
    public static func status(claudeToken: Bool, bridgePort: Int, bridgeProblem: String?) async -> SandboxStatus {
        let docker: SandboxStatus.Docker
        if await isRunning() {
            docker = .running
        } else {
            docker = await isInstalled() ? .stopped : .missing
        }
        var image = false
        if docker == .running { image = (try? await Sandbox.docker(["image", "inspect", Sandbox.image], timeout: .seconds(15))) != nil }
        let files = FileManager.default
        return SandboxStatus(
            docker: docker, imageReady: image, image: Sandbox.image, claude: claudeToken,
            codex: files.fileExists(atPath: homeFolder.appending(path: ".codex/auth.json").path)
                || files.fileExists(atPath: Paths.home.appending(path: ".codex/auth.json").path),
            agy: files.fileExists(atPath: homeFolder.appending(path: ".gemini/antigravity-cli/antigravity-oauth-token").path),
            bridgePort: bridgePort, bridgeProblem: bridgeProblem)
    }

    /// Containers a previous engine left behind, stopped hard before it could remove them.
    public static func removeLeftovers() async {
        guard await isRunning(),
              let ids = try? await docker(["ps", "--all", "--quiet", "--filter", "label=\(label)"], timeout: .seconds(15)) else { return }
        let list = ids.split(whereSeparator: \.isNewline).map(String.init)
        guard !list.isEmpty else { return }
        _ = try? await docker(["rm", "--force"] + list, timeout: .seconds(30))
        Log.warn("sandbox: removed \(list.count) container(s) a previous engine left running")
    }

    /// The container's home folder, kept between runs: sessions resume and logins stay (agy keeps its
    /// login in ~/.config there). Codex's login is copied from the user's on first use; Claude's comes
    /// from its token; agy logs in once with `katus sandbox login agy`.
    public static var homeFolder: URL { homes.appending(path: "home", directoryHint: .isDirectory) }

    static func agentHomes() throws -> [SandboxRun.Mount] {
        try FileManager.default.createDirectory(at: homeFolder.appending(path: ".codex"), withIntermediateDirectories: true)
        try seed(homeFolder.appending(path: ".codex"), from: Paths.home.appending(path: ".codex"), files: ["auth.json"])
        try registerBridgeForAgy()
        return [SandboxRun.Mount(homeFolder.path, target: home)]
    }

    /// agy in the container finds the katus tools in its MCP config: the bridge's client, which reads the
    /// run's token from the environment agy passes on.
    static func registerBridgeForAgy() throws {
        let folder = homeFolder.appending(path: ".gemini/config", directoryHint: .isDirectory)
        let file = folder.appending(path: "mcp_config.json")
        var config = (try? Data(contentsOf: file)).flatMap(JSONValue.parse)?.object ?? [:]
        var servers = config["mcpServers"]?.object ?? [:]
        guard servers["katus"]?["command"]?.string != "katus-bridge" else { return }
        servers["katus"] = .object(["type": .string("stdio"), "command": .string("katus-bridge"), "args": .array([]),
                                    "env": .object([:])])
        config["mcpServers"] = .object(servers)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(JSONValue.object(config).compactText.utf8).write(to: file, options: .atomic)
    }

    /// Copies the user's files the sandbox has none of yet, readable only by the user.
    static func seed(_ folder: URL, from source: URL, files: [String]) throws {
        for name in files {
            let copy = folder.appending(path: name), original = source.appending(path: name)
            guard !FileManager.default.fileExists(atPath: copy.path), FileManager.default.fileExists(atPath: original.path) else { continue }
            try FileManager.default.copyItem(at: original, to: copy)
            chmod(copy.path, 0o600)
        }
    }
}

/// The sandbox as Settings shows it.
public struct SandboxStatus: Codable, Sendable, Equatable {
    public enum Docker: String, Codable, Sendable {
        case running, stopped, missing
    }

    public var docker: Docker
    public var imageReady: Bool
    public var image: String
    /// Who has a login in the container: Claude a token of its own, Codex the user's copied login,
    /// agy one made inside it.
    public var claude: Bool
    public var codex: Bool
    public var agy: Bool
    /// 0 while the bridge is off.
    public var bridgePort: Int
    public var bridgeProblem: String?
}
