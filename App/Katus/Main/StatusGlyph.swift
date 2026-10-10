import KatusCore
import SwiftUI

/// Job status at a glance; finished jobs show the color of the agent that handled them.
struct StatusGlyph: View {
    let job: Job
    var waiting = false

    var body: some View {
        ZStack {
            switch job.status {
            case .running where waiting:
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange).font(.caption)
            case .done where waiting:
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange).font(.caption)
            case .running:
                ProgressView().controlSize(.mini)
            case .done:
                Circle().fill(job.lastDestination?.tint ?? .secondary).frame(width: 8, height: 8)
            case .failed:
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.caption)
            case .cancelled:
                Image(systemName: "stop.circle").foregroundStyle(.secondary).font(.caption)
            }
        }
        .frame(width: 12)
        .accessibilityElement()
        .accessibilityLabel(waiting ? "Waiting for you" : job.status.label)
    }
}
