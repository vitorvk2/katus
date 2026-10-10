import KatusCore
import SwiftUI

/// One agent at work on the Desk: its transcript in a terminal, what it waits on, and a line to talk to it.
struct AgentTile: View {
    let run: AgentRun
    let job: Job
    @Binding var focused: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        let approvals = model.approvals(of: job.id).filter { $0.run == run.id || ($0.run == nil && !run.isDelegated) }
        let questions = model.questions(of: job.id).filter { $0.run == run.id || ($0.run == nil && !run.isDelegated) }
        TileFrame(tint: run.destination.tint, active: run.state == .running,
                  waiting: !approvals.isEmpty || !questions.isEmpty) {
            DestinationMark(destination: run.destination)
                .fixedSize()
            VStack(alignment: .leading, spacing: 0) {
                Text(run.title ?? (run.role == .conductor ? "Leading the job" : job.title))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if !run.subtitle.isEmpty {
                    Text(run.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .layoutPriority(-1)
            Spacer(minLength: 4)
            RunClock(run: run).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            controls
        } content: {
            RunTranscriptView(transcript: model.transcript(run.id))
                .padding(.leading, 8)
                .padding(.vertical, 4)
                .frame(minHeight: 90)
                .layoutPriority(1)
            if !approvals.isEmpty || !questions.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(approvals) { ApprovalCard(approval: $0, compact: true) }
                        ForEach(questions) { QuestionCard(question: $0, compact: true) }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
            }
            if run.state == .running {
                TurnActivityLine(jobID: job.id, run: run.id)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
            }
            if job.status == .running && (run.state == .running || run.isDelegated) {
                Divider()
                TileMessageField(prompt: run.state == .running ? "Message \(run.destination.displayName)…" : "Follow up…") { text in
                    try await model.message(text, jobID: job.id, run: run.id, delegated: run.isDelegated)
                }
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        if run.isDelegated && run.state == .running {
            Button("Stop", systemImage: "stop.fill") { model.stop(delegation: run.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Stop this agent")
        }
        if run.state != .running, [.claude, .codex, .agy].contains(run.destination),
           run.isDelegated || job.status != .running {
            Button("Take Over", systemImage: "terminal") { model.takeOver(jobID: job.id, run: run.isDelegated ? run.id : nil) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Continue this session yourself in a terminal")
        }
        FocusButton(id: DeskTile.agent(run).id, focused: $focused)
    }
}

/// The run's transcript. Only this view reads it, so what the agent prints redraws its terminal alone.
private struct RunTranscriptView: View {
    let transcript: LiveText

    var body: some View {
        TranscriptTerminal(transcript: transcript.value)
    }
}

/// Fills the Desk with one tile, or brings the others back.
struct FocusButton: View {
    let id: String
    @Binding var focused: String?

    var body: some View {
        Button(focused == id ? "Show All" : "Focus", systemImage: focused == id ? "rectangle.grid.2x2" : "arrow.up.left.and.arrow.down.right") {
            focused = focused == id ? nil : id
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(focused == id ? "Show every tile" : "Fill the Desk with this tile")
    }
}
