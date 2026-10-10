import KatusCore
import SwiftUI

/// Review what a code job changed, then decide where it goes: merged into the checkout's
/// branch, sent as a pull request, or discarded.
struct ChangesSheet: View {
    let jobID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var selection: String?
    @State private var message = ""
    @State private var working: String?
    @State private var failure: String?
    @State private var confirmingDiscard = false

    var body: some View {
        let job = model.job(jobID)
        let changes = model.changes[jobID]
        let files = DiffFile.split(changes?.diff ?? "")
        VStack(spacing: 0) {
            ChangesHeader(job: job, changes: changes)
            Divider()
            HSplitView {
                List(changes?.files ?? [], selection: $selection) { file in
                    FileChangeRow(file: file).tag(file.path)
                }
                .frame(minWidth: 220, idealWidth: 270, maxWidth: 420)
                Group {
                    if let file = files.first(where: { $0.path == selection }) ?? files.first {
                        DiffView(file: file)
                    } else if changes == nil {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("No changes", systemImage: "checkmark.circle",
                                               description: Text("The agents have not changed any file in this worktree."))
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
            if changes?.clipped == true {
                Text("The diff is long, so only its first part is shown. Open the worktree to see all of it.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            }
            Divider()
            footer(job: job, changes: changes)
        }
        .frame(minWidth: 900, idealWidth: 1040, minHeight: 600, idealHeight: 720)
        .task {
            if message.isEmpty { message = job?.title ?? "" }
            await model.loadChanges(jobID)
        }
        .confirmationDialog("Discard these changes?", isPresented: $confirmingDiscard) {
            Button("Discard Changes", role: .destructive) { perform("Discarding…") { try await model.discard(jobID) } }
        } message: {
            Text("The worktree and its branch are deleted. This cannot be undone.")
        }
    }

    private func footer(job: Job?, changes: Changes?) -> some View {
        let base = job?.worktree?.base
        let hasPullRequest = job?.worktree?.pullRequest != nil
        let blocked = working != nil || job?.status == .running || job?.worktree == nil
        return VStack(alignment: .leading, spacing: 10) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if job?.status == .running {
                Text("The job is still running. Its changes can be merged once it finishes.").foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Discard…", role: .destructive) { confirmingDiscard = true }
                    .disabled(blocked)
                TextField("Commit message", text: $message)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .help("Used for changes the agents left uncommitted, and as the pull request title")
                if let working {
                    ProgressView().controlSize(.small)
                    Text(working).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(hasPullRequest ? "Update Pull Request" : "Open Pull Request") {
                    perform("Pushing…") {
                        let url = try await model.openPullRequest(jobID, title: message)
                        if let link = URL(string: url) { openURL(link) }
                    }
                }
                .disabled(blocked || changes?.isEmpty == true)
                Button("Merge into \(base ?? "branch")") {
                    perform("Merging…") { try await model.merge(jobID, message: message) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(blocked || base == nil || changes?.isEmpty == true)
                .help(base == nil ? "The job started from a detached HEAD; open a pull request instead." : "")
            }
        }
        .padding(16)
    }

    /// Runs a landing action; the sheet closes when it succeeds and shows why when it does not.
    private func perform(_ label: String, _ action: @escaping () async throws -> Void) {
        working = label
        failure = nil
        Task {
            do {
                try await action()
                working = nil
                dismiss()
            } catch {
                working = nil
                failure = error.localizedDescription
            }
        }
    }
}
