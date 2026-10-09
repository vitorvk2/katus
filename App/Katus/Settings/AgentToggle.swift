import KatusCore
import SwiftUI

struct AgentToggle: View {
    let destination: Destination
    @Binding var isOn: Bool
    let note: String?
    /// Why the agent cannot work even when on (missing CLI, missing key).
    let problem: String?

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                DestinationMark(destination: destination)
                Text(destination.purpose).font(.callout).foregroundStyle(.secondary)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let problem, isOn {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}
