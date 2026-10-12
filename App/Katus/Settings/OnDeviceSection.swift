import KatusCore
import SwiftUI

/// The on-device models: whether the oMLX ones run at all, and which model routes and transcribes.
struct OnDeviceSection: View {
    @Binding var agents: AgentSettings
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Apple Intelligence") {
            Toggle("Block Apple Intelligence in conversations", isOn: Binding(
                get: { !agents.appleConversations },
                set: { agents.appleConversations = !$0 }
            ))
            .accessibilityHint("When on, Apple Intelligence cannot answer or summarize conversations. Routing and transcription remain available.")
            if !agents.appleConversations {
                Label("Blocked for conversations", systemImage: "hand.raised.fill")
                    .font(.callout)
            }
            Text("Apple remains available for the gatekeeper and transcription. Blocking also prevents automatic replies, fallback replies and conversation summaries from using Apple Intelligence.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        Section {
            Toggle(isOn: $agents.localModels) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use local models (oMLX)")
                    Text("Gemma for routing, transcription and quick answers, plus embeddings for memory search.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if agents.localModels {
                OMLXStatusRow()
                Picker("Gatekeeper", selection: $agents.gatekeeper) {
                    Text("Apple Intelligence, faster and lighter").tag(OnDeviceModel.apple)
                    Text("Gemma 4 E2B, more accurate").tag(OnDeviceModel.gemma)
                }
                Picker("Transcription", selection: $agents.transcription) {
                    Text("Apple, fastest").tag(OnDeviceModel.apple)
                    Text("Gemma 4 E2B, better with technical names").tag(OnDeviceModel.gemma)
                }
            } else {
                // Gemma lives on oMLX, so Apple does both jobs; the saved choice comes back when oMLX is on again.
                LabeledContent("Gatekeeper", value: "Apple Intelligence")
                LabeledContent("Transcription", value: "Apple")
            }
            if model.status?.appleIntelligence == false {
                Label("Apple Intelligence is off on this Mac.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("On this Mac")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        agents.localModels
            ? "If the model you pick is unavailable, the other takes over. Gemma picked the right agent in 30 of 30 test requests, Apple in 27."
            : agents.appleConversations
                ? "Katus does not touch oMLX. Apple Intelligence routes, transcribes and answers local and private requests; memory search uses text only."
                : "Apple handles routing and transcription. Conversations use your enabled cloud agents; private conversations need a local agent enabled. Memory search uses text only."
    }
}
