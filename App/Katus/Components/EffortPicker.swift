import KatusCore
import SwiftUI

/// How hard the chosen agent thinks on the job: the agent's own default, or a level. Shown only next to
/// an agent that takes one (Claude, the conductor, Codex, agy).
struct EffortPicker: View {
    @Binding var effort: ReasoningEffort?

    var body: some View {
        Menu {
            Picker("Effort", selection: $effort) {
                Text("Agent's default").tag(ReasoningEffort?.none)
                Divider()
                ForEach(ReasoningEffort.allCases, id: \.self) { level in
                    Text(level.label).tag(Optional(level))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(effort.map { "\($0.label) effort" } ?? "Default effort", systemImage: "gauge.with.dots.needle.67percent")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("How hard the agent thinks on this job; it stays set for the job's next messages")
    }
}
