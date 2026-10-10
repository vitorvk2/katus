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
        let text = model.liveText[jobID] ?? turn.reply ?? ""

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

            if !text.isEmpty {
                ScrollView {
                    MarkdownView(text: text)
                        .padding(.trailing, 6)
                }
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .frame(maxHeight: Metrics.panelReplyHeight)
                .fixedSize(horizontal: false, vertical: true)
            }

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
