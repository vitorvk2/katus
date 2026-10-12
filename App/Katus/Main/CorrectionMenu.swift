import KatusCore
import SwiftUI

/// Teaches the gatekeeper where a request should have gone.
struct CorrectionMenu: View {
    let event: Event
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = event.decisionID, let decision = model.decisions.first(where: { $0.id == id }) {
            Menu {
                Section("This request should have gone to") {
                    ForEach(model.availableDestinations.filter { $0 != decision.destination }, id: \.self) { destination in
                        Button(destination.displayName) { model.correct(decision, to: destination) }
                    }
                }
            } label: {
                if let fixed = decision.correctedTo {
                    Label("Corrected to \(fixed.displayName)", systemImage: "checkmark")
                } else {
                    Text("Wrong agent?")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Teach the gatekeeper where this kind of request belongs")
        }
    }
}
