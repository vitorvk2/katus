import Darwin
import Foundation
import Testing
@testable import KatusCore

@Suite struct SandboxTests {
    @Test func theContainerSeesOnlyItsMountsAndGetsSecretsByName() {
        let run = SandboxRun(name: "katus-r1", image: "katus-agent:1", workdir: "/Users/v/proj",
                             mounts: [.init("/Users/v/proj"), .init("/Users/v/att", readOnly: true), .init("/k/claude", target: "/home/katus/.claude")],
                             environment: ["CLAUDE_CODE_OAUTH_TOKEN": "secret"])
        let command = run.wrap("claude", arguments: ["-p"])
        #expect(command.executable == "/usr/bin/env")
        #expect(command.arguments.prefix(3) == ["docker", "run", "--interactive"])
        #expect(command.arguments.contains("type=bind,source=/Users/v/proj,target=/Users/v/proj"))
        #expect(command.arguments.contains("type=bind,source=/Users/v/att,target=/Users/v/att,readonly"))
        #expect(command.arguments.contains("type=bind,source=/k/claude,target=/home/katus/.claude"))
        // The token goes by name only: its value never shows on the command line.
        #expect(command.arguments.contains("CLAUDE_CODE_OAUTH_TOKEN") && !command.arguments.joined().contains("secret"))
        #expect(command.arguments.suffix(3) == ["katus-agent:1", "claude", "-p"])
        #expect(run.clientEnvironment(["PATH": "/bin"])["CLAUDE_CODE_OAUTH_TOKEN"] == "secret")
    }

    @Test func tokenCandidatesComeOutOfWhatSetupTokenPrinted() {
        let token = "sk-ant-oat01-" + String(repeating: "Ab3_x-", count: 15) + "QAA"
        // Spaces drawn as cursor moves, a link, and the token wrapped over two lines.
        let printed = "\u{1B}[32mYour\u{1B}[1COAuth\u{1B}[1Ctoken:\u{1B}[0m\r\n\u{1B}]8;;https://x\u{07}\r\n  \(token.prefix(60))\r\n  \(token.dropFirst(60))\r\n\r\nStore\u{1B}[1Cthis\u{1B}[1Ctoken.\r\n"
        #expect(Sandbox.claudeTokenCandidates(in: printed).first == token)
        // Letters drawn after it on the same line: the cut after "AA" is offered too.
        let glued = "Token: \(token)Store\n"
        #expect(Sandbox.claudeTokenCandidates(in: glued) == [token + "Store", token])
        #expect(Sandbox.claudeTokenCandidates(in: "Login cancelled.").isEmpty)
    }

    @Test func toolsInTheSandboxGoOverTheBridge() throws {
        let tools = KatusTools(binary: "/usr/local/bin/katus", jobID: "j1", run: "r1",
                               bridge: .init(endpoint: "host.docker.internal:47821", token: "t0k"))
        let config = try #require(JSONValue.parse(tools.claudeConfig))
        let server = config["mcpServers"]?["katus"]
        #expect(server?["command"]?.string == "katus-bridge")
        #expect(server?["args"]?.array?.isEmpty == true)
        #expect(server?["env"]?["KATUS_BRIDGE"]?.string == "host.docker.internal:47821")
        #expect(server?["env"]?["KATUS_JOB_ID"] == nil)
        let codex = CodexAgent.overrides(tools)
        #expect(codex.contains("mcp_servers.katus.command=\"katus-bridge\"") && codex.contains("mcp_servers.katus.args=[]"))
    }

    @Test func theBridgeServesOnlyTheTokensOfItsRuns() async throws {
        // `cat` stands in for `katus mcp`: what goes in comes back.
        let bridge = SandboxBridge { _, _, _ in ("/bin/cat", [], [:]) }
        let port = Int.random(in: 49_200...49_900)
        try bridge.start(port: port)
        defer { bridge.stop() }
        let token = bridge.register(job: "j1", run: "r1")
        #expect(try Self.exchange(port: port, first: token + "\n", then: "{\"ping\":1}\n") == "{\"ping\":1}\n")
        #expect(try Self.exchange(port: port, first: "wrong\n", then: "{\"ping\":1}\n").isEmpty)
        bridge.withdraw(token)
        #expect(try Self.exchange(port: port, first: token + "\n", then: "{\"ping\":1}\n").isEmpty)
    }

    /// Connects, sends two lines and returns what came back before the bridge closed or went quiet.
    static func exchange(port: Int, first: String, then second: String) throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw KatusError("could not connect") }
        var wait = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var off: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &off, socklen_t(MemoryLayout<Int32>.size))
        for text in [first, second] { _ = Array(text.utf8).withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) } }
        var received = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while !received.contains(10) {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            received += buffer.prefix(count)
        }
        return String(decoding: received, as: UTF8.self)
    }
}
