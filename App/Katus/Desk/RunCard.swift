import KatusCore
import SwiftUI

/// One agent at work: who, why, for how long, what it is doing, and anything it is waiting on.
struct RunCard: View {
    let run: AgentRun
    let jobID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let waiting = run.state == .running ? model.approvals(of: jobID) : []
        HStack(alignment: .top, spacing: 12) {
            Rail(destination: run.state == .failed ? nil : run.destination)
                .opacity(run.state == .running ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    DestinationMark(destination: run.destination)
                    Spacer(minLength: 8)
                    RunClock(run: run)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let caption = run.role.caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                if let name = run.model {
                    Text(name).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                if !run.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(run.steps.suffix(3), id: \.id) { ToolLine(event: $0) }
                    }
                }
                if let said = run.state == .running ? model.liveText[jobID] : run.reply, !said.isEmpty {
                    Text(Self.tail(said))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                ForEach(waiting) { ApprovalCard(approval: $0, compact: true) }
                Spacer(minLength: 0)
                status
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .topLeading)
        .frame(minHeight: 170, alignment: .top)
        .background(.background, in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(waiting.isEmpty ? Color.secondary.opacity(0.25) : run.destination.tint, lineWidth: waiting.isEmpty ? 1 : 1.5)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch run.state {
        case .running where !model.approvals(of: jobID).isEmpty:
            Label("Waiting for you", systemImage: "hand.raised.fill").foregroundStyle(.orange)
        case .running:
            Label { Text("Working").foregroundStyle(.secondary) } icon: { ProgressView().controlSize(.mini) }
        case .done:
            Label("Done", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .failed:
            Label("Failed", systemImage: "xmark.octagon").foregroundStyle(.red)
        case .cancelled:
            Label("Stopped", systemImage: "stop.circle").foregroundStyle(.secondary)
        }
    }

    /// The end of the streamed reply: what the agent is saying right now.
    static func tail(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 280 ? "…" + trimmed.suffix(280) : trimmed
    }
}
