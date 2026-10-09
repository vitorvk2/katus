import KatusCore
import SwiftUI

/// Memories the local model noticed after a job. Nothing is saved until you decide.
struct ProposalList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.proposals) { proposal in
            ProposalRow(proposal: proposal)
        }
        .overlay {
            if model.proposals.isEmpty {
                ContentUnavailableView("Nothing to review", systemImage: "checkmark.circle",
                                       description: Text("After a job, the local model may suggest something worth remembering. It shows up here."))
            }
        }
    }
}
