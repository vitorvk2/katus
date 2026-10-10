import ArgumentParser
import Foundation
import KatusCore

struct ScheduleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "schedule",
        abstract: "Requests Katus sends on its own at set times.",
        subcommands: [List.self, Add.self, RunNow.self, Pause.self, Resume.self, Remove.self],
        defaultSubcommand: List.self)

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the schedules.")

        func run() async throws {
            let schedules = try await EngineClient().call(Request(op: .schedules)).schedules ?? []
            guard !schedules.isEmpty else { return print("No schedules. Add one with `katus schedule add`.") }
            for schedule in schedules {
                let next = schedule.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "paused"
                print("\(schedule.id)  \(schedule.name)  \(schedule.rule.summary)  next: \(next)")
                print(Terminal.dim("          \(schedule.prompt.prefix(100))"))
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a schedule.",
            discussion: "katus schedule add --name \"Resumo\" --at 08:00 --days mon,tue,wed,thu,fri \"Resuma meus emails\"")

        @Option(help: "Its name, which also names the jobs it runs.")
        var name: String

        @Option(help: "Time of day, HH:MM (repeat for more than one).")
        var at: [String] = []

        @Option(help: "Days it runs, such as mon,wed,fri (every day when left out).")
        var days: String?

        @Option(help: "Repeat every so often instead: 30m, 2h.")
        var every: String?

        @Option(help: "Agent to send it to (claude, codex, agy, local, heavy, openrouter).")
        var to: String?

        @Option(help: "How hard the agent thinks: low, medium, high, xhigh or max (Claude, Codex, agy).")
        var effort: String?

        @Option(help: "Folder the runs work in.")
        var cwd: String?

        @Flag(help: "Each run continues the job of the run before.")
        var continues = false

        @Flag(name: .customLong("private"), help: "Keep the runs on this Mac.")
        var isPrivate = false

        @Argument(parsing: .remaining, help: "What to send each time.")
        var request: [String]

        func run() async throws {
            let rule: ScheduleRule
            if let every {
                guard let minutes = Self.minutes(every) else { throw ValidationError("--every takes 30m or 2h") }
                rule = .every(minutes: minutes)
            } else {
                let weekdays = try (days ?? "").split(separator: ",").map { day -> Int in
                    guard let index = ScheduleRule.weekdayNames.firstIndex(where: { $0.lowercased() == day.lowercased() }) else {
                        throw ValidationError("\(day) is not a day; use sun, mon, tue, wed, thu, fri, sat")
                    }
                    return index + 1
                }
                rule = .daily(at: try at.map(ScheduleRule.minutes(of:)), on: weekdays)
            }
            var destination: Destination?
            if let to {
                guard let agent = Destination(alias: to) else { throw ValidationError("unknown agent \(to)") }
                destination = agent
            }
            var level: ReasoningEffort?
            if let effort {
                guard let parsed = ReasoningEffort(rawValue: effort.lowercased()) else {
                    throw ValidationError("Effort is low, medium, high, xhigh or max.")
                }
                level = parsed
            }
            var schedule = Schedule(name: name, prompt: self.request.joined(separator: " "), rule: rule,
                                    destination: destination, cwd: cwd.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                                    isPrivate: isPrivate, continues: continues)
            schedule.effort = level
            var request = Request(op: .saveSchedule)
            request.schedule = schedule
            guard let saved = try await EngineClient().call(request).schedule else { return }
            let next = saved.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "none"
            print("Scheduled \(saved.name) (\(saved.id)): \(saved.rule.summary). Next run: \(next).")
        }

        static func minutes(_ text: String) -> Int? {
            if text.hasSuffix("h"), let hours = Int(text.dropLast()) { return hours * 60 }
            if text.hasSuffix("m"), let minutes = Int(text.dropLast()) { return minutes }
            return Int(text)
        }
    }

    struct RunNow: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "run", abstract: "Run a schedule now.")

        @Argument(help: "Schedule id.")
        var id: String

        func run() async throws {
            var request = Request(op: .runSchedule)
            request.scheduleID = id
            let job = try await EngineClient().call(request).job
            print("Started job \(job?.id ?? "?").")
        }
    }

    struct Pause: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop a schedule from running until it is resumed.")

        @Argument(help: "Schedule id.")
        var id: String

        func run() async throws { try await ScheduleCommand.setEnabled(id, false) }
    }

    struct Resume: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Let a paused schedule run again.")

        @Argument(help: "Schedule id.")
        var id: String

        func run() async throws { try await ScheduleCommand.setEnabled(id, true) }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a schedule; the jobs it ran stay.")

        @Argument(help: "Schedule id.")
        var id: String

        func run() async throws {
            var request = Request(op: .deleteSchedule)
            request.scheduleID = id
            _ = try await EngineClient().call(request)
            print("Deleted schedule \(id).")
        }
    }

    static func setEnabled(_ id: String, _ enabled: Bool) async throws {
        // One client per call: each one is a single connection.
        guard var schedule = try await EngineClient().call(Request(op: .schedules)).schedules?.first(where: { $0.id == id }) else {
            throw ValidationError("no schedule \(id)")
        }
        schedule.enabled = enabled
        var request = Request(op: .saveSchedule)
        request.schedule = schedule
        let saved = try await EngineClient().call(request).schedule
        print(enabled ? "Resumed; next run \(saved?.nextRunAt?.formatted(date: .abbreviated, time: .shortened) ?? "none")." : "Paused.")
    }
}
