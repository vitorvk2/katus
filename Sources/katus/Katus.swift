import ArgumentParser
import Foundation
import KatusCore

@main
struct Katus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "katus",
        abstract: "Routes each request to the right agent: local models, Claude, Codex, agy or OpenRouter.",
        version: Engine.version,
        subcommands: [
            Ask.self, Jobs.self, Show.self, Cancel.self, Status.self, Decisions.self, Correct.self,
            Approve.self, Deny.self, Answer.self, Tell.self, Rules.self, GuardCommand.self, Changes.self, Merge.self, PullRequest.self, Discard.self,
            Memory.self, MCP.self, Daemon.self, Install.self, Uninstall.self, BackupCommand.self, Compact.self, Delete.self, Restore.self, ScheduleCommand.self, SandboxCommand.self, TelegramCommand.self,
        ],
        defaultSubcommand: Ask.self
    )
}

struct Ask: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ask",
        abstract: "Send a request (the default command).",
        discussion: """
        Start the text with @claude, @codex, @agy, @local, @heavy, @openrouter or @conductor to force a destination. \
        Add #private to keep the job on local models. Piped stdin is appended to the request.
        """
    )

    @Option(name: [.customShort("t"), .customLong("job")], help: "Continue this job (id or unique prefix).")
    var job: String?

    @Flag(name: [.short, .customLong("continue")], help: "Continue the most recent job.")
    var continueLatest = false

    @Option(name: [.short, .customLong("agent")], help: "Force a destination.")
    var agent: String?

    @Option(help: "How hard the agent thinks on this job: low, medium, high, xhigh or max (Claude, Codex, agy).")
    var effort: String?

    @Flag(name: .customLong("private"), help: "Keep this job on local models.")
    var isPrivate = false

    @Option(name: .customShort("C"), help: "Working directory for the agent (defaults to the current git repo).")
    var directory: String?

    @Flag(name: .customLong("detach"), help: "Return right away; the job keeps running in the engine.")
    var detach = false

    @Argument(parsing: .remaining, help: "The request.")
    var words: [String] = []

    func run() async throws {
        var text = words.joined(separator: " ")
        if let piped = Self.pipedInput(waitForever: text.isEmpty) {
            text = text.isEmpty ? piped : text + "\n\n" + piped
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError("Nothing to send. Usage: katus \"your request\"")
        }
        var request = Request(op: .submit)
        request.text = text
        request.jobID = job
        request.continueLatest = continueLatest ? true : nil
        request.isPrivate = isPrivate
        request.follow = !detach
        // A continued job keeps its own folder unless -C names one.
        if (job == nil && !continueLatest) || directory != nil { request.cwd = workingDirectory() }
        if let agent {
            if agent.lowercased() == "automatic" {
                request.setsDestination = true
            } else {
                guard let destination = Destination(alias: agent) else { throw ValidationError("Unknown agent: \(agent)") }
                request.destination = destination
            }
        }
        if let effort {
            guard let level = ReasoningEffort(rawValue: effort.lowercased()) else {
                throw ValidationError("Effort is low, medium, high, xhigh or max.")
            }
            request.jobEffort = level
            request.setsEffort = true
        }

        let client = try EngineClient()
        try client.send(request)
        var renderer = LiveRenderer()
        var started: String?
        for try await response in client.responses() {
            switch response.kind {
            case .error:
                throw KatusError(response.error ?? "engine error")
            case .ping:
                continue
            case .ok:
                started = response.job?.id
                if detach, let id = response.job?.id {
                    Terminal.err("job \(id) started. Follow it with `katus show \(id)`.\n")
                    return
                }
            case .event:
                if let event = response.event { renderer.render(event) }
            case .end:
                guard let job = response.job else { return }
                let destination = job.lastDestination?.rawValue ?? "-"
                let summary = "job \(job.id) · \(job.status.rawValue) · \(destination) · continue with: katus -t \(job.id) \"...\""
                Terminal.err(Terminal.dim(summary) + "\n")
                if job.status == .failed { throw ExitCode(1) }
                return
            }
        }
        // The stream ended before the job did: the engine restarted, or this terminal fell behind.
        Terminal.err(Terminal.dim("lost the engine's stream" + (started.map { "; see the rest with `katus show \($0)`" } ?? "")) + "\n")
        throw ExitCode(1)
    }

    /// Reads piped stdin. With text already on the command line it only reads when data
    /// shows up quickly, so an idle inherited pipe (editors, agent shells) never blocks.
    static func pipedInput(waitForever: Bool) -> String? {
        guard isatty(STDIN_FILENO) == 0 else { return nil }
        var info = stat()
        guard fstat(STDIN_FILENO, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        guard type == S_IFIFO || type == S_IFREG || type == S_IFSOCK else { return nil }
        if !waitForever && type != S_IFREG {
            var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&fds, 1, 500) > 0 else { return nil }
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    private func workingDirectory() -> String? {
        let fm = FileManager.default
        if let directory {
            let expanded = Paths.expand(directory)
            let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded)
                : URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: expanded)
            return url.standardizedFileURL.path
        }
        let current = URL(fileURLWithPath: fm.currentDirectoryPath)
        return Paths.gitRoot(of: current) != nil ? current.path : nil
    }
}

struct Jobs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List recent jobs.")

    @Option(name: .shortAndLong, help: "How many jobs to list.")
    var limit = 20

    func run() async throws {
        var request = Request(op: .jobs)
        request.limit = limit
        let jobs = try await EngineClient().call(request).jobs ?? []
        if jobs.isEmpty { return print("No jobs yet.") }
        for job in jobs {
            let status = job.status.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
            let destination = (job.lastDestination?.rawValue ?? "-").padding(toLength: 10, withPad: " ", startingAt: 0)
            let time = Terminal.time(job.updatedAt).padding(toLength: 11, withPad: " ", startingAt: 0)
            print("\(job.id)  \(status) \(destination) \(time) \(job.title)\(job.isPrivate ? "  [private]" : "")")
        }
    }
}

struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show a job: capsule and timeline.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    @Flag(help: "Print replies in full.")
    var full = false

    func run() async throws {
        var request = Request(op: .job)
        request.jobID = id
        let response = try await EngineClient().call(request)
        guard let job = response.job else { throw KatusError("job \(id) not found") }
        print(Terminal.bold("\(job.title)") + "  \(job.id) · \(job.status.rawValue)\(job.cwd.map { " · \($0)" } ?? "")")
        if let worktree = job.worktree {
            print("worktree: \(worktree.path) on \(worktree.branch)" + (worktree.pullRequest.map { " · \($0)" } ?? ""))
        }
        if let capsule = job.capsule {
            print("\n" + Terminal.bold("Capsule") + "\n" + capsule)
        }
        print("\n" + Terminal.bold("Timeline"))
        for event in response.events ?? [] {
            let time = Terminal.time(event.ts)
            switch event.kind {
            case .input:
                print("\(time) you: \(clip(event.text ?? ""))")
            case .decision:
                print("\(time) " + Terminal.decisionLine(event))
            case .tool:
                let detail = event.data?["detail"]?.string ?? ""
                print("\(time)   · \(event.text ?? "tool")\(detail.isEmpty ? "" : ": \(detail)")")
            case .reply:
                print("\(time) \(event.destination?.rawValue ?? "agent"): \(full ? (event.text ?? "") : clip(event.text ?? ""))")
            case .warning:
                print("\(time) ! \(event.text ?? "")")
            case .error:
                print("\(time) ✗ \(event.text ?? "")")
            case .proposal:
                print("\(time) memories proposed for review")
            case .approval:
                let state = event.data?["state"]?.string ?? ""
                let tool = event.data?["tool"]?.string ?? "tool"
                print("\(time) ? \(tool): \(clip(event.text ?? "")) (\(state))")
            case .changes:
                print("\(time)   · " + Terminal.changesLine(event))
            case .question:
                print("\(time) ? \(clip(event.text ?? "")) (\(event.data?["state"]?.string ?? ""))")
            case .guarded:
                print("\(time)   · guard \(event.data?["decision"]?.string ?? ""): \(clip(event.text ?? ""))")
            case .steer:
                print("\(time)   > \(clip(event.text ?? ""))")
            case .terminal:
                if let state = event.data?["state"]?.string { print("\(time)   · terminal \(state): \(event.text ?? "")") }
            case .compact:
                let note = event.data?["automatic"]?.bool == true
                    ? "the context ran out: compacted, the request was tried again from this summary"
                    : "compacted: the next turn starts from this summary"
                print("\(time)   ── \(note) ──")
                print(event.text ?? "")
            case .usage, .session, .text, .status, .capsule, .run, .progress:
                continue
            }
        }
    }

    private func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 300 ? String(flat.prefix(297)) + "..." : flat
    }
}

struct Cancel: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Cancel a running job.")

    @Argument(help: "Job id or unique prefix.")
    var id: String

    func run() async throws {
        var request = Request(op: .cancel)
        request.jobID = id
        _ = try await EngineClient().call(request)
        print("Cancelled \(id).")
    }
}

struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the engine status.")

    func run() async throws {
        guard let status = try await EngineClient().call(Request(op: .status)).status else { return }
        let ok = { (flag: Bool) in flag ? "ok" : "missing" }
        print("katus engine \(status.version), up since \(Terminal.time(status.startedAt))")
        if status.localModels == false {
            print("local models: off (oMLX is not checked; Apple Intelligence works on this Mac)")
        } else {
            print("oMLX: \(status.omlxOnline ? "online" : "offline")" + (status.omlxOnline ? " (\(status.omlxModels.count) models)" : ""))
        }
        if status.gatekeeper == .apple {
            print("gatekeeper: Apple Intelligence")
        } else {
            let gatekeeperFound = status.omlxModels.contains(status.gatekeeperModel)
            print("gatekeeper: \(status.gatekeeperModel) \(gatekeeperFound ? "" : "(not found in oMLX)")")
        }
        for name in ["claude", "codex", "agy"] { print("\(name): \(ok(status.agents[name] ?? false))") }
        print("openrouter: \(status.openRouter ? "key found" : "no key (requests fall back to agy)")")
        print("running: \(status.running.isEmpty ? "nothing" : status.running.joined(separator: ", "))")
        if let memory = status.memory {
            print("memory: \(memory.notes) notes, \(memory.chunks) sections, \(memory.embedded) embedded")
        }
    }
}

struct Decisions: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List recent routing decisions.")

    @Option(name: .shortAndLong, help: "How many decisions to list.")
    var limit = 20

    func run() async throws {
        var request = Request(op: .decisions)
        request.limit = limit
        for d in try await EngineClient().call(request).decisions ?? [] {
            let fixed = d.correctedTo.map { " → corrected to \($0.rawValue)" } ?? ""
            let confidence = d.confidence.map { String(format: "%.2f", $0) } ?? "-"
            let input = d.input.replacingOccurrences(of: "\n", with: " ").prefix(70)
            print("#\(d.id ?? 0)  \(d.destination.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) \(d.stage.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) \(confidence)  \(input)\(fixed)")
        }
    }
}

struct Correct: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Tell the gatekeeper where a past request should have gone.")

    @Argument(help: "Decision number (see `katus decisions`).")
    var decision: Int64

    @Argument(help: "The right destination.")
    var destination: String

    func run() async throws {
        guard let target = Destination(alias: destination) else { throw ValidationError("Unknown destination: \(destination)") }
        var request = Request(op: .correct)
        request.decisionID = decision
        request.destination = target
        _ = try await EngineClient().call(request)
        print("Noted: decision #\(decision) should have gone to \(target.rawValue). The gatekeeper will use it as an example.")
    }
}
