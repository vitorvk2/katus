import KatusCore
import SwiftUI

struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let waiting = model.waitingJobIDs
        let groups = JobGroup.make(from: model.jobs, matching: query, waiting: waiting)
        List(selection: $selection) {
            Section {
                Label("New job", systemImage: "square.and.pencil")
                    .tag(SidebarItem.newJob)
                Label("Desk", systemImage: "rectangle.3.group")
                    .badge(model.runningJobs.count)
                    .tag(SidebarItem.desk)
                Label("Memory", systemImage: "brain")
                    .badge(model.proposals.count)
                    .tag(SidebarItem.memory)
                Label("Routing log", systemImage: "arrow.triangle.branch")
                    .tag(SidebarItem.routing)
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.jobs) { job in
                        JobRow(job: job, waiting: waiting.contains(job.id)).tag(SidebarItem.job(job.id))
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search jobs")
        .overlay {
            if !query.isEmpty && groups.isEmpty {
                ContentUnavailableView.search
            } else if model.jobs.isEmpty && model.connection == .online {
                ContentUnavailableView("No jobs yet", systemImage: "tray",
                                       description: Text("Your requests show up here."))
            }
        }
        .toolbar {
            Button("New job", systemImage: "square.and.pencil", action: newJob)
                .help("Start a new job (⌘N)")
        }
    }

    private func newJob() {
        selection = .newJob
    }
}
