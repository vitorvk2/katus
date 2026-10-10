import KatusCore
import SwiftUI

/// A project in the sidebar: a folder that opens on its jobs. Jobs dragged onto it move in.
/// Each row keeps its own menu: the project's menu is on the folder's label only, or it would take
/// the place of the jobs' menus inside it.
struct ProjectFolder<JobMenu: View, ProjectMenu: View>: View {
    let project: Project
    let jobs: [Job]
    let waiting: Set<String>
    @Binding var isExpanded: Bool
    @ViewBuilder let jobMenu: (Job) -> JobMenu
    @ViewBuilder let projectMenu: () -> ProjectMenu
    let onDrop: ([String]) -> Void

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if jobs.isEmpty {
                Text("Empty. Drag jobs here.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(jobs) { job in
                JobRow(job: job, waiting: waiting.contains(job.id))
                    .tag(SidebarItem.job(job.id))
                    .draggable(job.id)
                    .contextMenu { jobMenu(job) }
            }
        } label: {
            ProjectLabel(project: project, jobs: jobs, waiting: waiting)
                .contextMenu { projectMenu() }
                .dropDestination(for: String.self) { ids, _ in
                    onDrop(ids)
                    return !ids.isEmpty
                }
        }
    }
}

/// The folder's name, and whether something in it runs or waits for the user, so a closed folder still tells.
private struct ProjectLabel: View {
    let project: Project
    let jobs: [Job]
    let waiting: Set<String>

    var body: some View {
        let asking = jobs.filter { waiting.contains($0.id) }.count
        HStack(spacing: 6) {
            Label(project.name, systemImage: "folder")
            Spacer(minLength: 4)
            if asking > 0 {
                Text("\(asking)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .background(.orange, in: .capsule)
                    .help(asking == 1 ? "A job waits for you" : "\(asking) jobs wait for you")
            } else if jobs.contains(where: { $0.status == .running }) {
                ProgressView().controlSize(.mini).help("A job is running")
            } else {
                Text("\(jobs.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
    }
}
