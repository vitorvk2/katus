import KatusCore
import SwiftUI

/// Schedules: requests the engine sends on its own at set times.
extension AppModel {
    func jobs(of schedule: Schedule) -> [Job] {
        jobs.filter { $0.scheduleID == schedule.id }
    }

    @discardableResult
    func save(_ schedule: Schedule) async throws -> Schedule {
        var request = Request(op: .saveSchedule)
        request.schedule = schedule
        guard let saved = try await call(request).schedule else { throw KatusError("the engine did not save the schedule") }
        await refresh(.schedules)
        return saved
    }

    func setEnabled(_ schedule: Schedule, _ enabled: Bool) async throws {
        var changed = schedule
        changed.enabled = enabled
        try await save(changed)
    }

    /// The jobs it ran stay.
    func delete(_ schedule: Schedule) async throws {
        var request = Request(op: .deleteSchedule)
        request.scheduleID = schedule.id
        _ = try await call(request)
        await refresh(.schedules)
    }

    /// Runs it now, out of turn, and opens the job it starts.
    func runNow(_ schedule: Schedule) async throws {
        var request = Request(op: .runSchedule)
        request.scheduleID = schedule.id
        let job = try await call(request).job
        await refresh([.schedules, .jobs])
        if let job {
            // The row goes in first: one created already selected can be drawn with a white highlight.
            try? await Task.sleep(for: .milliseconds(80))
            selection = .job(job.id)
        }
    }
}
