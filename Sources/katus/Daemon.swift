import ArgumentParser
import Foundation
import KatusCore

struct Daemon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Run the engine in the foreground (launchd runs this).")

    func run() async throws {
        if (try? EngineClient()) != nil {
            throw KatusError("the engine is already running")
        }
        try Paths.ensure()
        let config = try Config.load()
        let store = try Store()
        let interrupted = try store.failInterruptedJobs()
        let engine = try Engine(config: config, store: store)
        try EngineServer(engine: engine).start()
        Log.info("katus engine \(Engine.version) listening on \(Paths.socket.path)")
        if interrupted > 0 { Log.warn("\(interrupted) job(s) were interrupted by the previous shutdown") }
        Task {
            await engine.warmUp()
            Log.info("gatekeeper ready (\(config.models.gatekeeper))")
        }
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
}

enum LaunchAgent {
    static let label = "dev.katus.engine"
    static var plist: URL { Paths.home.appending(path: "Library/LaunchAgents/\(label).plist") }
    static var installedBinary: URL { Paths.home.appending(path: ".local/bin/katus") }
    static var domain: String { "gui/\(getuid())" }

    static var isLoaded: Bool {
        launchctl(["print", "\(domain)/\(label)"]) == 0
    }

    @discardableResult
    static func launchctl(_ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return ChildProcess.runToEnd(p, timeout: 30) ?? -1
    }
}

struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install katus in ~/.local/bin and start the engine at login (LaunchAgent)."
    )

    func run() throws {
        let fm = FileManager.default
        guard let source = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw KatusError("could not locate the running binary")
        }
        let target = LaunchAgent.installedBinary
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if source.standardizedFileURL != target.standardizedFileURL {
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        }
        try Paths.ensure()
        let config = try Config.load()
        sign(target, identity: config.signingIdentity)

        let log = Paths.logs.appending(path: "engine.log").path
        let plist: [String: Any] = [
            "Label": LaunchAgent.label,
            "ProgramArguments": [target.path, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        try fm.createDirectory(at: LaunchAgent.plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: LaunchAgent.plist)

        LaunchAgent.launchctl(["bootout", "\(LaunchAgent.domain)/\(LaunchAgent.label)"])
        // bootout returns before the old job is gone; bootstrapping too early fails with EIO (5).
        var code: Int32 = -1
        for _ in 0..<20 {
            if LaunchAgent.isLoaded {
                usleep(250_000)
                continue
            }
            code = LaunchAgent.launchctl(["bootstrap", LaunchAgent.domain, LaunchAgent.plist.path])
            if code == 0 { break }
            usleep(250_000)
        }
        guard code == 0 else { throw KatusError("launchctl bootstrap failed with code \(code)") }
        print("Installed \(target.path) and started \(LaunchAgent.label).")
        print("Config: \(Paths.config.path)")
        print("Logs:   \(log)")
    }
}

extension Install {
    /// The engine launches the agents, so macOS attributes their file access to it. An ad hoc
    /// signature changes with every build and loses those grants; a developer identity keeps them.
    private func sign(_ binary: URL, identity: String) {
        guard !identity.isEmpty else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", identity, "--identifier", LaunchAgent.label, binary.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if ChildProcess.runToEnd(process, timeout: 60) == 0 {
            print("Signed with \"\(identity)\".")
        } else {
            print("Could not sign with \"\(identity)\"; macOS may ask again for folder access after updates.")
        }
    }
}

struct Uninstall: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Stop the engine and remove the LaunchAgent (data is kept).")

    func run() throws {
        LaunchAgent.launchctl(["bootout", "\(LaunchAgent.domain)/\(LaunchAgent.label)"])
        if FileManager.default.fileExists(atPath: LaunchAgent.plist.path) {
            try FileManager.default.removeItem(at: LaunchAgent.plist)
        }
        print("Engine stopped and LaunchAgent removed. Data stays in \(Paths.base.path).")
    }
}
