import KatusCore
import SwiftUI

/// A line saying what a running job's agent does right now, with how long it has been at it.
/// Redrawn every second: the clock moves, and the facts it reads change without observation.
struct TurnActivityLine: View {
    let jobID: String
    var run: String?

    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let activity = model.activity(of: jobID, run: run) {
                HStack(spacing: 8) {
                    if activity.kind == .waitingForYou {
                        Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    Text(activity.title).foregroundStyle(.secondary).fixedSize()
                    if let detail = activity.detail {
                        Text(detail)
                            .font(Typeface.command)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text(RunClock.format(context.date.timeIntervalSince(activity.since)))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
