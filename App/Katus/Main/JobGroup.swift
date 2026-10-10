import Foundation
import KatusCore

/// Sidebar section: the day a job was started. A job stays in its section and its place in it whatever
/// it does next: a list row that moves while selected is drawn with a picture of its old self over it.
/// Jobs that run or wait for the user show in the strip above the list instead (`ActiveJobsStrip`).
struct JobGroup: Identifiable {
    let title: String
    let jobs: [Job]
    var id: String { title }

    static func make(from jobs: [Job], matching query: String, calendar: Calendar = .current) -> [JobGroup] {
        let visible = (query.isEmpty ? jobs : jobs.filter { $0.title.localizedStandardContains(query) })
            .sorted { $0.createdAt > $1.createdAt }
        let today = visible.filter { calendar.isDateInToday($0.createdAt) }
        let yesterday = visible.filter { calendar.isDateInYesterday($0.createdAt) }
        let earlier = visible.filter { !calendar.isDateInToday($0.createdAt) && !calendar.isDateInYesterday($0.createdAt) }
        return [
            JobGroup(title: "Today", jobs: today),
            JobGroup(title: "Yesterday", jobs: yesterday),
            JobGroup(title: "Earlier", jobs: earlier),
        ].filter { !$0.jobs.isEmpty }
    }
}
