import KatusCore
import SwiftUI

/// What a turn changed in the job's worktree, or what became of its branch.
struct ChangesLine: View {
    let event: Event
    @Environment(AppModel.self) private var model

    var body: some View {
        let action = event.data?["action"]?.string
        let branch = event.data?["branch"]?.string ?? ""
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: Self.symbol(action))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            if action == "pullRequest", let url = event.data?["url"]?.string.flatMap(URL.init(string:)) {
                Link(event.text ?? "Pull request", destination: url).font(.callout)
            } else {
                Text(event.text ?? "").font(.callout).foregroundStyle(.secondary)
            }
            if action == "changed" {
                Text(branch).font(Typeface.command).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                if model.job(event.jobID)?.worktree != nil {
                    Button("Review", action: review)
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
        }
    }

    private func review() {
        model.review = ChangesReview(jobID: event.jobID)
    }

    static func symbol(_ action: String?) -> String {
        switch action {
        case "merged": "arrow.triangle.merge"
        case "pullRequest": "arrow.up.forward.square"
        case "discarded": "trash"
        default: "plusminus"
        }
    }
}
