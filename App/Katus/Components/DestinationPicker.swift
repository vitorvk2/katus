import KatusCore
import SwiftUI

/// Automatic (the gatekeeper decides) or a specific agent.
struct DestinationPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Destination?

    var body: some View {
        Menu {
            Button("Automatic", systemImage: "point.3.connected.trianglepath.dotted", action: chooseAutomatic)
            Divider()
            ForEach(model.availableDestinations, id: \.self) { destination in
                Button {
                    selection = destination
                } label: {
                    Label(destination.displayName, systemImage: destination.symbol)
                    Text(destination.purpose)
                }
            }
        } label: {
            if let selection {
                Label(selection.displayName, systemImage: selection.symbol).foregroundStyle(selection.tint)
            } else {
                Text("Automatic")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Who handles this request")
    }

    private func chooseAutomatic() {
        selection = nil
    }
}
