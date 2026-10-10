import KatusCore
import SwiftUI

/// Whether Docker runs and the image is built, with what to do when they are not.
struct DockerStatusRows: View {
    let status: SandboxStatus?

    var body: some View {
        LabeledContent("Docker") {
            switch status?.docker {
            case .running:
                Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .stopped:
                HStack {
                    Text("Closed; it opens on its own for a run").foregroundStyle(.secondary)
                    Button("Open Docker") { openDocker() }
                }
            case .missing:
                HStack {
                    Label("Not installed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Link("Get Docker Desktop", destination: URL(string: "https://www.docker.com/products/docker-desktop/")!)
                }
            case nil:
                ProgressView().controlSize(.small)
            }
        }
        if status?.docker == .running {
            LabeledContent("Image") {
                HStack {
                    Text(status?.imageReady == true ? "\(status?.image ?? "") ready" : "Built on the first run")
                        .foregroundStyle(.secondary)
                    Button("Rebuild") { TerminalCommand.run("katus sandbox build", named: "sandbox-build") }
                        .help("Builds the image again with the latest Claude Code, Codex and agy, in Terminal")
                }
            }
        }
    }

    private func openDocker() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.docker.docker") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
