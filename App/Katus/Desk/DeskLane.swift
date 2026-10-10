import KatusCore
import SwiftUI

/// One job across the Desk: its title, then its agents left to right in the order they took over.
struct DeskLane: View {
    let job: Job
    @Environment(AppModel.self) private var model

    var body: some View {
        let runs = AgentRun.latestTurn(model.timeline(job.id))
        VStack(alignment: .leading, spacing: 12) {
            Button(action: open) {
                HStack(spacing: 10) {
                    StatusGlyph(job: job, waiting: model.waitingJobIDs.contains(job.id))
                    Text(job.title).font(.headline).lineLimit(1)
                    if let worktree = job.worktree {
                        Label(worktree.branch, systemImage: "arrow.triangle.branch")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let changes = model.changes[job.id], !changes.isEmpty {
                        Text(changes.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(job.updatedAt, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open this job")

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                        if index > 0 { RunConnector(from: runs[index - 1].destination, to: run.destination) }
                        RunCard(run: run, jobID: job.id)
                    }
                    if runs.isEmpty {
                        Label(job.status == .running ? "Choosing the agent…" : "No agent ran for this request",
                              systemImage: "arrow.triangle.branch")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 18))
        .opacity(job.status == .running ? 1 : 0.75)
    }

    private func open() {
        model.selection = .job(job.id)
    }
}
