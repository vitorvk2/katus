import KatusCore
import SwiftUI

/// A message the user sent an agent while it worked, from the composer or a Desk tile: their own
/// words, set apart like a request and addressed to the agent that took them.
struct SteerRow: View {
    let event: Event
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(recipient, systemImage: "arrowshape.turn.up.right.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
            let message = MessageAttachments.split(event.text ?? "")
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !message.files.isEmpty { AttachmentPreviews(files: message.files) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    /// "You → Claude", or "You → Codex · Fix the pagination" for a subtask.
    private var recipient: String {
        var text = "You → \(event.destination?.displayName ?? "the agent")"
        if let run = event.data?["run"]?.string,
           let subtask = AgentRun.latestTurn(model.timeline(event.jobID)).first(where: { $0.id == run && $0.isDelegated }),
           let title = subtask.title {
            text += " · \(title)"
        }
        return text
    }
}
