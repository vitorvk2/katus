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
                    if let folder = job.cwd {
                        Label(URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder")
                            .labelStyle(FolderLabelStyle())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help((folder as NSString).abbreviatingWithTildeInPath)
                    }
                    if job.isSandboxed {
                        Image(systemName: "shippingbox")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Runs in Docker")
                            .help("Its agents work in a Docker container that sees only its folder")
                    }
                    if job.scheduleID != nil {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Scheduled")
                            .help("Started by a schedule")
                    }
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

/// A small folder icon right against the folder's name, to fit the row's caption.
private struct FolderLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
