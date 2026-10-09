import KatusCore
import SwiftUI

/// Which on-device model routes requests and transcribes speech. Each falls back to the other.
struct OnDeviceSection: View {
    @Binding var agents: AgentSettings
    let appleAvailable: Bool

    var body: some View {
        Section {
            Picker("Gatekeeper", selection: $agents.gatekeeper) {
                Text("Apple Intelligence, faster and lighter").tag(OnDeviceModel.apple)
                Text("Gemma 4 E2B, more accurate").tag(OnDeviceModel.gemma)
            }
            Picker("Transcription", selection: $agents.transcription) {
                Text("Apple, fastest").tag(OnDeviceModel.apple)
                Text("Gemma 4 E2B, better with technical names").tag(OnDeviceModel.gemma)
            }
            if !appleAvailable {
                Label("Apple Intelligence is off on this Mac, so Gemma does both jobs.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("On this Mac")
        } footer: {
            Text("Both run on your Mac. If the one you pick is unavailable, the other takes over. Gemma picked the right agent in 30 of 30 test requests, Apple in 27.")
        }
    }
}
