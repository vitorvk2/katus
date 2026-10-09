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

            Section("Where it runs") {
                if let cwd = job?.cwd {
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

            let sessions = sessionsByAgent(events)
            if !sessions.isEmpty {
                Section("Agents in this job") {
                    ForEach(sessions, id: \.0) { destination, session in
                        LabeledContent {
                            Text(session.prefix(8)).font(Typeface.command).foregroundStyle(.secondary)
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
                Text("katus -t \(jobID) \"...\"").font(Typeface.command).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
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
