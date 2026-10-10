import KatusCore
import SwiftUI

/// The job sent from the panel: only its latest turn, compact.
struct PanelJobView: View {
    let jobID: String
    let controller: QuickPanelController
    @Environment(AppModel.self) private var model

    var body: some View {
        let turn = TurnSummary(events: model.timeline(jobID))
        let job = model.job(jobID)

        VStack(alignment: .leading, spacing: 12) {
            if let decision = turn.decision, let destination = decision.destination {
                RouteLine(destination: destination, caption: decision.decisionCaption, animate: decision.isFresh)
            } else if job?.status == .running {
                Label {
                    Text("Choosing the agent…").foregroundStyle(.secondary)
                } icon: {
                    ProgressView().controlSize(.small)
                }
            }

            if !turn.tools.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if turn.tools.count > 3 {
                        Text("\(turn.tools.count - 3) earlier steps").font(.caption).foregroundStyle(.tertiary)
                    }
                    ForEach(turn.tools.suffix(3), id: \.id) { ToolLine(event: $0) }
                }
            }

            ForEach(model.approvals(of: jobID)) { ApprovalCard(approval: $0, compact: true) }
            ForEach(model.questions(of: jobID)) { QuestionCard(question: $0, compact: true) }

            PanelReply(live: model.liveReply(jobID), stored: turn.reply)

            if let problem = turn.problem, let message = problem.text {
                Label(message, systemImage: problem.kind == .error ? "xmark.octagon" : "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(problem.kind == .error ? .red : .orange)
                    .lineLimit(3)
            }

            PanelJobFooter(jobID: jobID, status: job?.status, controller: controller)
        }
    }
}

/// The reply as it streams, then as stored. Only this view reads the streamed text.
private struct PanelReply: View {
    let live: LiveText
    let stored: String?

    var body: some View {
        let text = live.value.isEmpty ? stored ?? "" : live.value
        if !text.isEmpty {
            ScrollView {
                StreamingMarkdown(text: text)
                    .padding(.trailing, 6)
            }
            .followsBottom()
            .frame(maxHeight: Metrics.panelReplyHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
