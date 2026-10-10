import Foundation
import Testing
@testable import KatusCore

@Suite struct ScheduleTests {
    private func calendar(_ zone: String = "America/Sao_Paulo") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String, _ calendar: Calendar) -> Date {
        let parts = text.split(whereSeparator: { "- :".contains($0) }).map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
    }

    @Test func timesOfDayRunLaterTodayThenTomorrow() {
        let cal = calendar()
        let rule = ScheduleRule.daily(at: [18 * 60, 8 * 60])
        #expect(rule.times == [480, 1080])
        #expect(rule.next(after: date("2026-10-12 07:00", cal), calendar: cal) == date("2026-10-12 08:00", cal))
        #expect(rule.next(after: date("2026-10-12 08:00", cal), calendar: cal) == date("2026-10-12 18:00", cal))
        #expect(rule.next(after: date("2026-10-12 18:30", cal), calendar: cal) == date("2026-10-13 08:00", cal))
    }

    @Test func weekdaysSkipTheOtherDays() {
        let cal = calendar()
        // Friday 16 Oct 2026, after the run: the next weekday is Monday.
        let rule = ScheduleRule.daily(at: [9 * 60], on: [2, 3, 4, 5, 6])
        #expect(rule.next(after: date("2026-10-16 10:00", cal), calendar: cal) == date("2026-10-19 09:00", cal))
        #expect(rule.summary == "Weekdays at 09:00")
        #expect(ScheduleRule.daily(at: [9 * 60, 18 * 60], on: [2, 4]).summary == "Mon, Wed at 09:00 and 18:00")
    }

    @Test func aTimeOfDayKeepsItsHourAcrossDaylightSaving() {
        let cal = calendar("America/New_York")
        // Clocks go forward on 8 Mar 2026.
        let next = ScheduleRule.daily(at: [8 * 60]).next(after: date("2026-03-07 09:00", cal), calendar: cal)!
        #expect(cal.component(.day, from: next) == 8 && cal.component(.hour, from: next) == 8)
    }

    @Test func intervalsAndSummaries() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(ScheduleRule.every(minutes: 120).next(after: start) == start.addingTimeInterval(7200))
        #expect(ScheduleRule.every(minutes: 120).summary == "Every 2 hours")
        #expect(ScheduleRule.every(minutes: 45).summary == "Every 45 minutes")
        #expect(ScheduleRule.daily(at: [8 * 60]).summary == "Every day at 08:00")
        #expect(!ScheduleRule().isValid)
        #expect(try ScheduleRule.minutes(of: "07:45") == 465)
        #expect(throws: KatusError.self) { _ = try ScheduleRule.minutes(of: "25:00") }
    }

    @Test func intervalsKeepTheirPaceAndSkipMissedRuns() {
        let due = Date(timeIntervalSince1970: 1_000_000)
        let rule = ScheduleRule.every(minutes: 60)
        // Picked up 20 seconds late: the next run is an hour after it was due.
        #expect(Engine.nextRun(of: rule, due: due, now: due.addingTimeInterval(20)) == due.addingTimeInterval(3600))
        // Five hours asleep: one run now, then on the hour again, after now.
        #expect(Engine.nextRun(of: rule, due: due, now: due.addingTimeInterval(5 * 3600 + 60)) == due.addingTimeInterval(6 * 3600))
    }

    @Test func schedulesAndTheirJobsAreStored() throws {
        let store = try Store(path: FileManager.default.temporaryDirectory.appending(path: "katus-\(UUID().uuidString).sqlite"))
        var schedule = Schedule(name: "Resumo", prompt: "Resuma meus emails", rule: .daily(at: [480], on: [2, 6]),
                                destination: .claude, continues: true)
        schedule.effort = .max
        schedule.nextRunAt = Date(timeIntervalSince1970: 2_000_000_000)
        try store.save(schedule)
        let stored = try #require(try store.schedule(schedule.id))
        #expect(stored.name == "Resumo" && stored.rule == schedule.rule && stored.destination == .claude && stored.continues)
        #expect(stored.effort == .max)
        #expect(stored.nextRunAt == schedule.nextRunAt)
        var job = Job(id: "s1", title: "Resumo", isPrivate: false, cwd: nil)
        job.scheduleID = schedule.id
        job.effort = .high
        try store.save(job)
        #expect(try store.job("s1")?.scheduleID == schedule.id)
        #expect(try store.job("s1")?.effort == .high)
        try store.deleteSchedule(schedule.id)
        #expect(try store.schedules().isEmpty)
        #expect(try store.job("s1") != nil)
    }
}
