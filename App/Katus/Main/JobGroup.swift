import Foundation
import KatusCore

/// Sidebar section: jobs waiting for the user first, then running ones, then by day.
struct JobGroup: Identifiable {
    let title: String
    let jobs: [Job]
    var id: String { title }

    static func make(from jobs: [Job], matching query: String, waiting: Set<String> = [],
                     calendar: Calendar = .current) -> [JobGroup] {
        let visible = query.isEmpty ? jobs : jobs.filter { $0.title.localizedStandardContains(query) }
        let finished = visible.filter { $0.status != .running }
        let today = finished.filter { calendar.isDateInToday($0.updatedAt) }
        let yesterday = finished.filter { calendar.isDateInYesterday($0.updatedAt) }
        let earlier = finished.filter { !calendar.isDateInToday($0.updatedAt) && !calendar.isDateInYesterday($0.updatedAt) }
        let running = visible.filter { $0.status == .running }
        return [
            JobGroup(title: "Waiting for you", jobs: running.filter { waiting.contains($0.id) }),
            JobGroup(title: "Running", jobs: running.filter { !waiting.contains($0.id) }),
            JobGroup(title: "Today", jobs: today),
            JobGroup(title: "Yesterday", jobs: yesterday),
            JobGroup(title: "Earlier", jobs: earlier),
        ].filter { !$0.jobs.isEmpty }
    }
}
