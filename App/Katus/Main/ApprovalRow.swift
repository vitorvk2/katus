import KatusCore
import SwiftUI

/// A permission request in the timeline: the card while it waits, a single line once answered.
struct ApprovalRow: View {
    let event: Event
    let answer: ApprovalAnswer?
    @Environment(AppModel.self) private var model

    var body: some View {
        let id = event.data?["approval"]?.string
        if answer == nil, let pending = model.approvals.first(where: { $0.id == id }) {
            ApprovalCard(approval: pending)
                .frame(maxWidth: 560, alignment: .leading)
        } else {
            let outcome = answer ?? id.flatMap { model.chosenAnswers[$0] } ?? .expired
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: outcome.symbol)
                    .foregroundStyle(outcome.allows ? Color.secondary : Color.orange)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(outcome.outcome).font(.callout).foregroundStyle(.secondary)
                Text(event.text ?? "").font(Typeface.command).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}
