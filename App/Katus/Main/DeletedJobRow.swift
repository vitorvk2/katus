import KatusCore
import SwiftUI

/// A job in Recently Deleted: how long it can still be restored, and the button that does it.
struct DeletedJobRow: View {
    let job: Job
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).lineLimit(1).foregroundStyle(.secondary)
                Text(remaining).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Button("Restore", systemImage: "arrow.uturn.backward") { model.restore(job: job.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Restore this job")
        }
        .padding(.vertical, 2)
    }

    private var remaining: String {
        guard let date = job.purgeDate else { return "" }
        let left = date.timeIntervalSinceNow
        guard left > 86_400 else { return "Deleted for good within a day" }
        return "Deleted for good in \(Int((left / 86_400).rounded(.up))) days"
    }
}
