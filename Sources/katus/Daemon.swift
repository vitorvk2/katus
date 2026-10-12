import ArgumentParser
import Foundation
import KatusCore

struct Daemon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Run the engine in the foreground (launchd runs this).")

    func run() async throws {
        try Paths.ensure()
        // One engine at a time: two would share the database while only one is reachable.
        guard EngineLock.take() else { throw KatusError("the engine is already running") }
        if (try? EngineClient()) != nil {
            throw KatusError("the engine is already running")
        }
        Self.raiseDescriptorLimit()
        let config = try Config.load()
        let store = try Store()
        let interrupted = try store.failInterruptedJobs()
        let ledger = Paths.base.appending(path: "children")
        let leftovers = ProcessTree.stopLeftovers(in: ledger)
        if leftovers > 0 { Log.warn("stopped \(leftovers) agent or terminal process(es) a previous engine left running") }
        ProcessTree.keepLedger(at: ledger)
        let engine = try Engine(config: config, store: store)
        try EngineServer(engine: engine).start()
        Log.info("katus engine \(Engine.version) listening on \(Paths.socket.path)")
        if !interrupted.isEmpty { Log.warn("\(interrupted.count) job(s) were interrupted by the previous shutdown") }
        Task {
            await engine.recover(interrupted: interrupted)
            await engine.startBridge()
            await Sandbox.removeLeftovers()
            await engine.purgeExpired()
            await engine.warmUp()
            Log.info("gatekeeper ready (\(config.models.gatekeeper))")
        }
        await engine.startTelegram()
        // A handler, not SIG_IGN: an ignored signal stays ignored in what the terminals start.
        signal(SIGTERM) { _ in }
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        termination.setEventHandler {
            Task {
                Log.info("stopping: finishing the running jobs")
                await engine.shutdown()
                Darwin.exit(0)
            }
        }
        termination.resume()
        // Schedules are checked twice a minute, so a run starts within half a minute of its time.
        Task {
            while true {
                await engine.runDueSchedules()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        while true {
            try await Task.sleep(for: .seconds(3600))
            await engine.purgeExpired()
        }
    }
}

extension Daemon {
    /// launchd starts the engine with room for 256 descriptors; agents' pipes, terminals and clients add up.
    static func raiseDescriptorLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit.rlim_cur = min(limit.rlim_max, rlim_t(OPEN_MAX))
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}

/// An exclusive lock on a file next to the socket, held for the engine's whole life.
enum EngineLock {
    nonisolated(unsafe) private static var descriptor: Int32 = -1

    static func take() -> Bool {
        let fd = open(Paths.base.appending(path: "engine.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        descriptor = fd
        return true
    }
}

enum LaunchAgent {
    static let label = "dev.katus.engine"
    static var plist: URL { Paths.home.appending(path: "Library/LaunchAgents/\(label).plist") }
    static var installedBinary: URL { Paths.home.appending(path: ".local/bin/katus") }
    static var domain: String { "gui/\(getuid())" }

    static var isLoaded: Bool {
        isLoaded(label)
    }

    static func isLoaded(_ label: String) -> Bool {
        launchctl(["print", "\(domain)/\(label)"]) == 0
    }

    /// Writes the job's plist and (re)loads it.
    static func load(_ plist: [String: Any], label: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
        launchctl(["bootout", "\(domain)/\(label)"])
        // bootout returns before the old job is gone; bootstrapping too early fails with EIO (5).
        var code: Int32 = -1
        for _ in 0..<20 {
            if isLoaded(label) {
                usleep(250_000)
                continue
            }
            code = launchctl(["bootstrap", domain, url.path])
            if code == 0 { break }
            usleep(250_000)
        }
        guard code == 0 else { throw KatusError("launchctl bootstrap of \(label) failed with code \(code)") }
    }

    static func unload(label: String, at url: URL) throws {
        launchctl(["bootout", "\(domain)/\(label)"])
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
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
        try RuntimeResources.install(beside: target)
        if source.standardizedFileURL != target.standardizedFileURL {
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        }
        try Paths.ensure()
        let config = try Config.load()
        sign(target, identity: config.signingIdentity)

        let log = Paths.logs.appending(path: "engine.log").path
        try LaunchAgent.load([
            "Label": LaunchAgent.label,
            "ProgramArguments": [target.path, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ], label: LaunchAgent.label, at: LaunchAgent.plist)
        print("Installed \(target.path) and started \(LaunchAgent.label).")
        print(try BackupAgent.install(binary: target, settings: config.backup))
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
        try LaunchAgent.unload(label: LaunchAgent.label, at: LaunchAgent.plist)
        try LaunchAgent.unload(label: BackupAgent.label, at: BackupAgent.plist)
        print("Engine stopped and LaunchAgents removed. Data stays in \(Paths.base.path).")
    }
}

/// The daily copy of the database: `katus backup`, run by a LaunchAgent of its own at the configured
/// hour. launchd runs a time it missed while the Mac slept as soon as it wakes.
enum BackupAgent {
    static let label = "dev.katus.backup"
    static var plist: URL { Paths.home.appending(path: "Library/LaunchAgents/\(label).plist") }

    /// Returns what it set up, for the install summary.
    static func install(binary: URL, settings: Config.Backup) throws -> String {
        guard !settings.folder.isEmpty else {
            try LaunchAgent.unload(label: label, at: plist)
            return "Daily backups are off (backup.folder is empty)."
        }
        let hour = min(23, max(0, settings.hour))
        let log = Paths.logs.appending(path: "backup.log").path
        try LaunchAgent.load([
            "Label": label,
            "ProgramArguments": [binary.path, "backup"],
            "StartCalendarInterval": ["Hour": hour, "Minute": 0],
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ], label: label, at: plist)
        return "Daily backup at \(hour):00 to \(Paths.expand(settings.folder)), keeping \(max(1, settings.keep)) days."
    }
}

struct BackupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Copy the database to the backup folder now (a LaunchAgent does it every day)."
    )

    func run() throws {
        let config = try Config.load()
        guard !config.backup.folder.isEmpty else { throw KatusError("backups are off: backup.folder is empty in config.json") }
        let backups = Backups(config.backup)
        do {
            let copy = try backups.run()
            Log.info("copied the database to \(copy.path); \(try backups.copies().count) kept")
        } catch {
            Log.error("backup failed: \(error.localizedDescription)")
            throw ExitCode.failure
        }
    }
}
