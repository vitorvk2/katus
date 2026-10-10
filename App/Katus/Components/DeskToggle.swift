import KatusCore
import SwiftUI

/// Starts the job with the conductor, which splits it across agents, and shows it as a Desk.
struct DeskToggle: View {
    @Binding var destination: Destination?

    var body: some View {
        let on = destination == .conductor
        Button(action: toggle) {
            Label("Desk", systemImage: on ? "rectangle.3.group.fill" : "rectangle.3.group")
                .foregroundStyle(on ? AnyShapeStyle(Destination.conductor.tint) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.borderless)
        .help(on ? "Claude leads this job and splits it across agents, shown as a grid"
                 : "Let Claude lead the job, split it across agents and show it as a grid")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func toggle() {
        destination = destination == .conductor ? nil : .conductor
    }
}
