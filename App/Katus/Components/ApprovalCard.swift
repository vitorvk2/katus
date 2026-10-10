import KatusCore
import SwiftUI

/// An agent asking permission, with the three answers. The agent waits until one is picked.
struct ApprovalCard: View {
    let approval: Approval
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(approval.question, systemImage: "hand.raised.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(approval.destination.tint)
            Text(approval.detail)
                .font(Typeface.command)
                .textSelection(.enabled)
                .lineLimit(compact ? 3 : 10)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
            if let reason = approval.reason, !reason.isEmpty {
                Text(reason).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("Allow") { model.answer(approval.id, .allow) }
                    .buttonStyle(.borderedProminent)
                    .tint(approval.destination.tint)
                Button(compact ? "Allow all" : "Allow for this job") { model.answer(approval.id, .allowJob) }
                    .help("Allow this and every later request in this job")
                Spacer(minLength: 0)
                Button("Deny", role: .destructive) { model.answer(approval.id, .deny) }
            }
            .controlSize(compact ? .small : .regular)
        }
        .padding(compact ? 10 : 14)
        .background(approval.destination.tint.opacity(0.08), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(approval.destination.tint.opacity(0.45), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(approval.question): \(approval.detail)")
    }
}
