import KatusCore
import SwiftUI

struct TimelineRow: View {
    let item: TimelineItem

    var body: some View {
        let event = item.event
        VStack(alignment: .leading, spacing: 0) {
            switch event.kind {
            case .input:
                let message = MessageAttachments.split(event.requestText)
                VStack(alignment: .leading, spacing: 10) {
                    if !message.text.isEmpty {
                        Text(message.text)
                            .font(.title3)
                            .textSelection(.enabled)
                    }
                    if !message.files.isEmpty { AttachmentPreviews(files: message.files) }
                }
                .padding(.top, item.index == 0 ? 0 : 26)
                .padding(.bottom, 10)
            case .decision:
                DecisionRow(event: event, rail: item.rail)
            case .tool:
                RailRow(rail: item.rail) { ToolLine(event: event) }
            case .reply:
                RailRow(rail: item.rail) { MarkdownView(text: event.text ?? "") }
            case .warning:
                RailRow(rail: item.rail) {
                    Label(event.text ?? "", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            case .error:
                RailRow(rail: item.rail) {
                    Label(event.text ?? "", systemImage: "xmark.octagon").foregroundStyle(.red).textSelection(.enabled)
                }
            case .status:
                RailRow(rail: item.rail) {
                    Label("Stopped", systemImage: "stop.circle").foregroundStyle(.secondary)
                }
            case .approval:
                RailRow(rail: item.rail) { ApprovalRow(event: event, answer: item.answer) }
            case .changes:
                RailRow(rail: item.rail) { ChangesLine(event: event) }
            case .question:
                RailRow(rail: item.rail) { QuestionRow(event: event) }
            case .guarded:
                RailRow(rail: item.rail) { GuardLine(event: event) }
            case .steer:
                RailRow(rail: item.rail) { SteerRow(event: event) }
            case .terminal:
                RailRow(rail: item.rail) {
                    Label("Opened a terminal: \(event.text ?? "")", systemImage: "terminal").font(.callout).foregroundStyle(.secondary)
                }
            case .compact:
                CompactRow(event: event)
            case .session, .usage, .text, .capsule, .proposal, .run, .progress:
                EmptyView()
            }
        }
    }
}
