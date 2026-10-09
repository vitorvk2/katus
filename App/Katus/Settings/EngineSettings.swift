import KatusCore
import SwiftUI

struct EngineSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Engine") {
                LabeledContent("Status") {
                    switch model.connection {
                    case .online: Text("Running, version \(model.status?.version ?? "?")")
                    case .connecting: Text("Connecting…")
                    case .offline: Text("Not running").foregroundStyle(.orange)
                    }
                }
                if let status = model.status {
                    LabeledContent("Local models", value: status.localModels == false ? "Off" : (status.omlxOnline ? "oMLX online" : "oMLX offline"))
                    LabeledContent("Gatekeeper", value: status.gatekeeper == .apple ? OnDeviceModel.apple.displayName : status.gatekeeperModel)
                    if let memory = status.memory {
                        LabeledContent("Memory", value: "\(memory.notes) entries, \(memory.embedded) of \(memory.chunks) sections embedded")
                    }
                }
                HStack {
                    Button("Restart engine", action: model.restartEngine)
                    Button("Open config file", action: openConfig)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 320)
    }

    private func openConfig() {
        NSWorkspace.shared.open(Paths.config)
    }
}
