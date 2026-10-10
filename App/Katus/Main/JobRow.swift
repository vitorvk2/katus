import KatusCore
import SwiftUI

struct JobRow: View {
    let job: Job
    var waiting = false

    var body: some View {
        HStack(spacing: 10) {
            StatusGlyph(job: job, waiting: waiting)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).lineLimit(1)
                HStack(spacing: 6) {
                    if let destination = job.lastDestination {
                        Text(destination.displayName).foregroundStyle(destination.tint)
                    }
                    Text(job.updatedAt, format: .dateTime.hour().minute())
                        .foregroundStyle(.secondary)
                    if let worktree = job.worktree {
                        Image(systemName: "arrow.triangle.branch")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Worktree")
                            .help(worktree.branch)
                    }
                    if job.isPrivate {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Private")
                            .help("Stays on this Mac")
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}
