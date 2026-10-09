import SwiftUI

/// Whether the oMLX server answers, with a way to start it.
struct OMLXStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let online = model.status?.omlxOnline == true
        LabeledContent("oMLX") {
            HStack(spacing: 10) {
                Label(online ? "Running" : "Not running", systemImage: online ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(online ? .green : .orange)
                if !online {
                    Button("Open oMLX", action: model.openOMLX)
                }
            }
        }
    }
}
