import KatusCore
import SwiftUI

/// The jobs waiting for the user and the ones running, above the sidebar's list. They show here instead
/// of moving rows in the list, where a selected row that changes section is drawn wrong.
struct ActiveJobsStrip: View {
    let waiting: [Job]
    let running: [Job]
    let waitingIDs: Set<String>
    @Binding var selection: SidebarItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                if !waiting.isEmpty {
                    header("Waiting for you")
                    ForEach(waiting) { row($0) }
                }
                if !running.isEmpty {
                    header("Running")
                    ForEach(running) { row($0) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 210)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func row(_ job: Job) -> some View {
        Button {
            selection = .job(job.id)
        } label: {
            HStack(spacing: 8) {
                StatusGlyph(job: job, waiting: waitingIDs.contains(job.id))
                Text(job.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if let agent = job.lastDestination {
                    Text(agent.displayName).font(.caption).foregroundStyle(agent.tint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(.rect)
            .background(selection == .job(job.id) ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(job.title), \(waitingIDs.contains(job.id) ? "waiting for you" : "running")")
    }
}
