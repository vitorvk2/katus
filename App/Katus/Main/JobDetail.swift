import KatusCore
import SwiftUI

/// One job as a timeline (each request, where it went, what the agent did and said) or as a Desk
/// (a grid of its agents and terminals).
struct JobDetail: View {
    let jobID: String
    @Environment(AppModel.self) private var model
    /// Kept across jobs: each job gets a view of its own, which would otherwise open it again.
    @AppStorage("showsInspector") private var showInspector = false
    /// How many chunks of a long timeline are drawn; "Show earlier" adds one.
    @State private var chunks = 1

    var body: some View {
        let job = model.job(jobID)
        let items = TimelineItem.build(model.timeline(jobID))

        let desk = model.showsDesk(jobID)
        Group {
            if desk, let job {
                JobDesk(job: job)
            } else {
                ScrollView {
                    // A plain stack: following the bottom needs exact heights, which a lazy one only estimates.
                    VStack(alignment: .leading, spacing: 0) {
                        let start = TimelineItem.windowStart(items, chunks: chunks)
                        if start > 0 {
                            EarlierButton(requests: items[..<start].count { $0.event.kind == .input }) { chunks += 1 }
                        }
                        ForEach(items[start...]) { item in
                            TimelineRow(item: item)
                        }
                        let rail = items.last { $0.event.kind == .decision }?.rail
                        LiveReplyRow(live: model.liveReply(jobID), rail: rail)
                        if job?.status == .running {
                            RailRow(rail: rail) { TurnActivityLine(jobID: jobID) }
                        }
                    }
                    .padding(.horizontal, Metrics.timelineInset)
                    .padding(.vertical, 22)
                    .frame(maxWidth: Metrics.readableWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .followsBottom()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            JobComposer(jobID: jobID, isRunning: job?.status == .running)
        }
        .navigationTitle(job?.title ?? "Job")
        .navigationSubtitle(job.map(subtitle) ?? "")
        .toolbar {
            // The view switch sits in the middle, like other macOS view modes; actions stay on the job's
            // side. The inspector's toggle belongs to the inspector, which keeps it at the trailing edge
            // when it is closed too, so it is not repeated here.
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
                } else if job != nil {
                    Button("Delete", systemImage: "trash", action: delete)
                        .help("Move this job to Recently Deleted (⌘⌫); it can be restored for \(Job.deletionDays) days")
                }
            }
        }
        .inspector(isPresented: $showInspector) {
            Inspector(jobID: jobID)
                .inspectorColumnWidth(min: 240, ideal: 290, max: 380)
                .toolbar {
                    Spacer()
                    Button("Inspector", systemImage: "sidebar.right", action: toggleInspector)
                        .help(showInspector ? "Hide the inspector" : "Show the inspector")
                }
        }
        .task(id: jobID) { await model.loadTimeline(jobID) }
        .onChange(of: jobID) { chunks = 1 }
    }

    private func subtitle(_ job: Job) -> String {
        var text = job.status.label
        if let destination = job.lastDestination { text += " with \(destination.displayName)" }
        if job.isPrivate { text += ", private" }
        if let project = model.projects.first(where: { $0.id == job.projectID }) { text += ", in \(project.name)" }
        return text
    }

    private func openShell() {
        model.openShell(jobID: jobID)
    }

    private func stop() {
        model.cancel(jobID)
    }

    private func delete() {
        model.delete(job: jobID)
    }

    private func toggleInspector() {
        showInspector.toggle()
    }
}

/// The reply streaming at the end of the timeline, drawn on its own as tokens arrive.
private struct LiveReplyRow: View {
    let live: LiveText
    let rail: Destination?

    var body: some View {
        if !live.value.isEmpty {
            RailRow(rail: rail) {
                StreamingMarkdown(text: live.value)
            }
        }
    }
}

/// Draws more of a long timeline, above what is shown.
private struct EarlierButton: View {
    let requests: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "arrow.up.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.bottom, 18)
    }

    private var title: String {
        switch requests {
        case 0: "Show earlier messages"
        case 1: "Show earlier messages (1 more request)"
        default: "Show earlier messages (\(requests) more requests)"
        }
    }
}
