import KatusCore
import SwiftUI

/// Where a request went, with the gatekeeper's reasoning and a way to correct it.
struct DecisionRow: View {
    let event: Event
    let rail: Destination?

    var body: some View {
        if let destination = event.destination {
            HStack {
                RouteLine(destination: destination, caption: event.decisionCaption, animate: event.isFresh)
                Spacer(minLength: 12)
                CorrectionMenu(event: event)
            }
            .padding(.vertical, 6)
            if let reason = event.text, !reason.isEmpty {
                RailRow(rail: rail) {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
