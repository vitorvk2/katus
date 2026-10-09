import KatusCore
import SwiftUI

struct ProposalRow: View {
    let proposal: Proposal
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(proposal.title).bold()
                Text(proposal.content).foregroundStyle(.secondary)
                Label(proposal.aboutUser ? "Saves to memoria in your vault" : "Becomes agent knowledge",
                      systemImage: proposal.aboutUser ? "book.closed" : "lightbulb")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Discard", action: discard)
            Button("Keep", action: keep)
                .buttonStyle(.borderedProminent)
        }
        .padding(.vertical, 6)
    }

    private func keep() {
        model.resolve(proposal, approve: true)
    }

    private func discard() {
        model.resolve(proposal, approve: false)
    }
}
