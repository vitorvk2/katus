import KatusCore
import SwiftUI

struct Inspector: View {
    let jobID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let job = model.job(jobID)
        let events = model.timeline(jobID)
        Form {
            Section("Capsule") {
                if let capsule = job?.capsule {
                    MarkdownView(text: capsule, font: .system(.callout, design: .serif))
                } else {
                    Text("Written by the local model after the first reply. Other agents read it when they pick up this job.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let job, let worktree = job.worktree {
                Section("Changes") {
                    LabeledContent("Branch") {
                        Text(worktree.branch).font(Typeface.command).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    if let changes = model.changes[jobID] {
                        LabeledContent("Changed", value: changes.isEmpty ? "Nothing yet" : changes.summary)
                    }
                    if let link = worktree.pullRequest.flatMap(URL.init(string:)) {
                        Link("Open the pull request", destination: link)
                    }
                    Button("Review Changes…", action: review)
                }
                .task(id: job.updatedAt) { await model.loadChanges(jobID) }
            }

            Section("Where it runs") {
                if let worktree = job?.worktree {
                    Text(worktree.directory.path).font(Typeface.command).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                    Text("A worktree of \(worktree.repoName). Your checkout at \(worktree.repo) stays as it is.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Show in Finder") { showInFinder(worktree.directory.path) }
                        Button("Open in Terminal") { openTerminal(worktree.directory.path) }
                    }
                } else if let cwd = job?.cwd {
                    Text(cwd).font(Typeface.command).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                    HStack {
                        Button("Show in Finder") { showInFinder(cwd) }
                        Button("Open in Terminal") { openTerminal(cwd) }
                    }
                } else {
                    Text("Its own folder, outside any repository.").foregroundStyle(.secondary)
                }
                if job?.isPrivate == true {
                    Label("Private: only models on this Mac", systemImage: "lock.fill")
                }
            }

            if let folder = job?.cwd {
                FolderRulesSection(folder: folder)
            }

            let sessions = sessionsByAgent(events)
            if !sessions.isEmpty {
                Section("Agents in this job") {
                    ForEach(sessions, id: \.0) { destination, session in
                        LabeledContent {
                            HStack(spacing: 8) {
                                Text(session.prefix(8)).font(Typeface.command).foregroundStyle(.secondary)
                                if let job, let command = TakeOver.command(for: destination, session: session) {
                                    Button("Take Over", systemImage: "terminal") { takeOver(command, job) }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(.borderless)
                                        .disabled(job.status == .running)
                                        .help("Continue this session yourself in Terminal")
                                }
                            }
                        } label: {
                            DestinationMark(destination: destination)
                        }
                        .help("Continuing with \(destination.displayName) resumes this session")
                    }
                }
            }

            let usage = UsageTotal.sum(events)
            if !usage.isEmpty {
                Section("Usage") {
                    ForEach(usage) { total in
                        LabeledContent(total.destination.displayName) {
                            Text(total.summary).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("From the terminal") {
                Text("katus -t \(jobID)").font(Typeface.command).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }

    private func review() {
        model.review = ChangesReview(jobID: jobID)
    }

    private func takeOver(_ command: String, _ job: Job) {
        do {
            try TakeOver.open(command, in: TakeOver.directory(of: job))
        } catch {
            model.actionError = "Could not open Terminal: \(error.localizedDescription)"
        }
    }

    private func sessionsByAgent(_ events: [Event]) -> [(Destination, String)] {
        var latest: [Destination: String] = [:]
        for event in events where event.kind == .session {
            if let destination = event.destination, let id = event.text { latest[destination] = id }
        }
        return latest.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
    }

    private func showInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    private func openTerminal(_ path: String) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
