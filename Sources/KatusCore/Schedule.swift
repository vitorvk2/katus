import Foundation

/// A request Katus sends on its own at set times: a morning digest, a monitor every few hours.
public struct Schedule: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var prompt: String
    public var rule: ScheduleRule
    /// Nil lets the gatekeeper choose, as for any request.
    public var destination: Destination?
    /// For an agent that takes one; nil leaves the agent's own.
    public var effort: ReasoningEffort?
    public var cwd: String?
    public var projectID: String?
    public var isPrivate: Bool
    /// Each run continues the job of the run before, so the agent remembers what it found then.
    /// Otherwise every run is a job of its own.
    public var continues: Bool
    public var enabled: Bool
    public var nextRunAt: Date?
    public var lastRunAt: Date?
    public var lastJobID: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = Job.newID(), name: String, prompt: String, rule: ScheduleRule,
                destination: Destination? = nil, cwd: String? = nil, projectID: String? = nil,
                isPrivate: Bool = false, continues: Bool = false, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.rule = rule
        self.destination = destination
        self.cwd = cwd
        self.projectID = projectID
        self.isPrivate = isPrivate
        self.continues = continues
        self.enabled = enabled
        self.createdAt = .now
        self.updatedAt = .now
    }
}

/// When a schedule runs: at times of day, on some weekdays or all of them, or every so many minutes.
public struct ScheduleRule: Codable, Sendable, Equatable, Hashable {
    /// Minutes after midnight of each run in a day. Empty when the schedule repeats by interval.
    public var times: [Int]
    /// The days it runs, 1 for Sunday to 7 for Saturday, as `Calendar` counts. Empty for every day.
    public var weekdays: [Int]
    /// Minutes between runs, for a schedule that repeats by interval.
    public var interval: Int?

    public init(times: [Int] = [], weekdays: [Int] = [], interval: Int? = nil) {
        self.times = Array(Set(times.filter { (0..<1440).contains($0) })).sorted()
        self.weekdays = Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        self.interval = interval.map { max(1, $0) }
    }

    public static func daily(at times: [Int], on weekdays: [Int] = []) -> ScheduleRule {
        ScheduleRule(times: times, weekdays: weekdays)
    }

    public static func every(minutes: Int) -> ScheduleRule {
        ScheduleRule(interval: minutes)
    }

    public var isValid: Bool { interval != nil || !times.isEmpty }

    /// The first run after `date`. Times of day follow the calendar's clock, so a run set for 08:00
    /// stays at 08:00 across daylight saving changes.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        if let interval { return date.addingTimeInterval(TimeInterval(interval * 60)) }
        guard !times.isEmpty else { return nil }
        let today = calendar.startOfDay(for: date)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            if !weekdays.isEmpty, !weekdays.contains(calendar.component(.weekday, from: day)) { continue }
            for minutes in times {
                guard let run = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) else { continue }
                if run > date { return run }
            }
        }
        return nil
    }

    /// "Every day at 08:00", "Mon, Wed at 09:00 and 18:00", "Every 2 hours".
    public var summary: String {
        if let interval {
            if interval % 60 == 0 { return interval == 60 ? "Every hour" : "Every \(interval / 60) hours" }
            return interval == 1 ? "Every minute" : "Every \(interval) minutes"
        }
        let clock = times.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }
        let at = clock.count <= 1 ? clock.joined() : clock.dropLast().joined(separator: ", ") + " and " + clock.last!
        let days: String = switch weekdays {
        case [], [1, 2, 3, 4, 5, 6, 7]: "Every day"
        case [2, 3, 4, 5, 6]: "Weekdays"
        case [1, 7]: "Weekends"
        default: weekdays.map { Self.weekdayNames[$0 - 1] }.joined(separator: ", ")
        }
        return "\(days) at \(at)"
    }

    public static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    /// "08:30" as minutes after midnight.
    public static func minutes(of clock: String) throws -> Int {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else {
            throw KatusError("\(clock) is not a time of day; use HH:MM")
        }
        return parts[0] * 60 + parts[1]
    }
}
