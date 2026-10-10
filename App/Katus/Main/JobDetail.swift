import KatusCore
import SwiftUI

/// One job as a timeline (each request, where it went, what the agent did and said) or as a Desk
/// (a grid of its agents and terminals).
struct JobDetail: View {
    let jobID: String
    @Environment(AppModel.self) private var model
    @State private var showInspector = true

    var body: some View {
        let job = model.job(jobID)
        let items = TimelineItem.build(model.timeline(jobID))
        let live = model.liveText[jobID] ?? ""

        let desk = model.showsDesk(jobID)
        Group {
            if desk, let job {
                JobDesk(job: job)
            } else {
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
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            JobComposer(jobID: jobID, isRunning: job?.status == .running)
        }
        .navigationTitle(job?.title ?? "Job")
        .navigationSubtitle(job.map(Self.subtitle) ?? "")
        .toolbar {
            // The view switch sits in the middle, like other macOS view modes; actions stay on the job's
            // side, and the inspector's toggle moves into the inspector while it is open.
            ToolbarItem(placement: .principal) {
                Picker("View", selection: Binding(get: { model.showsDesk(jobID) }, set: { model.deskJobs[jobID] = $0 })) {
                    Text("Timeline").tag(false)
                    Text("Desk").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Show the job as a timeline, or as a grid of its agents and terminals")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if desk {
                    Button("New Terminal", systemImage: "plus.rectangle.on.rectangle", action: openShell)
                        .help("Open a shell in this job's folder")
                }
                if job?.status == .running {
                    Button("Stop", systemImage: "stop.fill", action: stop)
                }
                if !showInspector {
                    Button("Inspector", systemImage: "sidebar.right", action: toggleInspector)
                }
            }
        }
        .inspector(isPresented: $showInspector) {
            Inspector(jobID: jobID)
                .inspectorColumnWidth(min: 240, ideal: 290, max: 380)
                .toolbar {
                    Spacer()
                    Button("Inspector", systemImage: "sidebar.right", action: toggleInspector)
                        .help("Hide the inspector")
                }
        }
        .task(id: jobID) { await model.loadTimeline(jobID) }
    }

    private static func subtitle(_ job: Job) -> String {
        var text = job.status.label
        if let destination = job.lastDestination { text += " with \(destination.displayName)" }
        if job.isPrivate { text += ", private" }
        return text
    }

    private func openShell() {
        model.openShell(jobID: jobID)
    }

    private func stop() {
        model.cancel(jobID)
    }

    private func toggleInspector() {
        showInspector.toggle()
    }
}
