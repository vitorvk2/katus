import KatusCore
import SwiftUI

/// Every agent at work, laid out by the orchestration itself: one lane per job,
/// one card per agent, connected in the order they handed the work along.
struct DeskView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("deskShowsFinished") private var showsFinished = true

    var body: some View {
        let jobs = lanes.filter { $0.status == .running || hasRuns($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(jobs) { DeskLane(job: $0) }
            }
            .padding(24)
        }
        .overlay {
            if jobs.isEmpty {
                ContentUnavailableView("Nothing running", systemImage: "rectangle.3.group",
                                       description: Text("Agents show up here while they work, one card each."))
            }
        }
        .navigationTitle("Desk")
        .navigationSubtitle(subtitle)
        .toolbar {
            Toggle("Show Finished", systemImage: "clock.arrow.circlepath", isOn: $showsFinished)
                .help("Also show jobs that finished in the last hour")
        }
        .task(id: lanes.map(\.id)) {
            for job in lanes where model.timeline(job.id).isEmpty { await model.loadTimeline(job.id) }
            for job in jobs where job.worktree != nil && model.changes[job.id] == nil { await model.loadChanges(job.id) }
        }
    }

    /// Jobs waiting for the user first, then running ones, then (optionally) the last hour's finished ones.
    private var lanes: [Job] {
        let waiting = model.waitingJobIDs
        let running = model.jobs.filter { $0.status == .running }
        let active = running.filter { waiting.contains($0.id) } + running.filter { !waiting.contains($0.id) }
        guard showsFinished else { return active }
        let hourAgo = Date.now.addingTimeInterval(-3600)
        return active + model.jobs.filter { $0.status != .running && $0.updatedAt > hourAgo }.prefix(8)
    }

    /// Jobs from before Katus recorded runs have nothing to draw.
    private func hasRuns(_ job: Job) -> Bool {
        model.timeline(job.id).contains { $0.kind == .run }
    }

    private var subtitle: String {
        let running = model.runningJobs.count
        let waiting = model.waitingJobIDs.count
        switch (running, waiting) {
        case (0, _): return "Idle"
        case (_, 0): return "\(running) running"
        default: return "\(running) running, \(waiting) waiting for you"
        }
    }
}
