import KatusCore
import SwiftUI

struct ChangesHeader: View {
    let job: Job?
    let changes: Changes?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job?.title ?? "Changes").font(.title3.weight(.semibold))
            if let worktree = job?.worktree {
                HStack(spacing: 8) {
                    Label(worktree.branch, systemImage: "arrow.triangle.branch")
                        .font(Typeface.command)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("from \(worktree.base ?? "a detached HEAD") in \(worktree.repoName)").foregroundStyle(.secondary)
                    Spacer()
                    if let changes {
                        Text(changes.summary).foregroundStyle(.secondary)
                        if changes.commits > 0 {
                            Text(changes.commits == 1 ? "1 commit" : "\(changes.commits) commits").foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
