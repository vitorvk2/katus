import KatusCore
import SwiftUI

/// One job as a timeline: each request, where it went, what the agent did and said.
struct JobDetail: View {
    let jobID: String
    @Environment(AppModel.self) private var model
    @State private var showInspector = true

    var body: some View {
        let job = model.job(jobID)
        let items = TimelineItem.build(model.timeline(jobID))
        let live = model.liveText[jobID] ?? ""

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    TimelineRow(item: item)
                }
                if !live.isEmpty {
                    RailRow(rail: items.last { $0.event.kind == .decision }?.rail) {
                        MarkdownView(text: live)
                    }
                }
            }
            .padding(.horizontal, Metrics.timelineInset)
            .padding(.vertical, 22)
            .frame(maxWidth: Metrics.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            JobComposer(jobID: jobID, isRunning: job?.status == .running)
        }
        .navigationTitle(job?.title ?? "Job")
        .navigationSubtitle(job.map(Self.subtitle) ?? "")
        .toolbar {
            if job?.status == .running {
                Button("Stop", systemImage: "stop.fill", action: stop)
            }
            Button("Inspector", systemImage: "sidebar.right", action: toggleInspector)
        }
        .inspector(isPresented: $showInspector) {
            Inspector(jobID: jobID)
                .inspectorColumnWidth(min: 240, ideal: 290, max: 380)
        }
        .task(id: jobID) { await model.loadTimeline(jobID) }
    }

    private static func subtitle(_ job: Job) -> String {
        var text = job.status.label
        if let destination = job.lastDestination { text += " with \(destination.displayName)" }
        if job.isPrivate { text += ", private" }
        return text
    }

    private func stop() {
        model.cancel(jobID)
    }

    private func toggleInspector() {
        showInspector.toggle()
    }
}
