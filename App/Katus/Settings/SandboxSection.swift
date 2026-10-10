import KatusCore
import SwiftUI

/// Scheduled runs in Docker, the bridge their agents reach Katus's tools by, and Claude's login there.
/// The token goes to the engine, which keeps it in a file only you can read; the app shows only its end.
struct SandboxSection: View {
    @Binding var agents: AgentSettings
    @Environment(AppModel.self) private var model
    @State private var port = ""
    @State private var token = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Section {
            Toggle(isOn: $agents.sandboxSchedules) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run schedules in Docker")
                    Text("Each scheduled run works in a container that sees only its folder, not the rest of the Mac. Docker Desktop opens on its own when it is closed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $agents.bridge) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let agents in Docker use Katus's tools")
                    Text("Memory, earlier jobs and schedules, through a port that only this Mac and its containers can reach.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if agents.bridge {
                LabeledContent("Port") {
                    TextField("Port", text: $port)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .onSubmit(applyPort)
                }
                if let problem = model.settings?.bridgeProblem {
                    Text(problem).font(.callout).foregroundStyle(.orange)
                }
            }
            if let hint = model.settings?.claudeTokenHint {
                LabeledContent("Claude token", value: hint)
            }
            SecureField("Claude token", text: $token, prompt: Text("From claude setup-token"))
                .onSubmit(saveToken)
            HStack {
                Button("Save token", action: saveToken)
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                if model.settings?.claudeTokenHint != nil {
                    Button("Remove token", role: .destructive) { apply("") }
                        .disabled(saving)
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Sandbox")
        } footer: {
            Text("In Docker, Claude needs a login of its own: run claude setup-token in Terminal and paste the token here. Codex uses your current login, copied once. agy cannot run there.")
        }
        .onAppear { port = String(agents.bridgePort) }
        .onChange(of: agents.bridgePort) { port = String(agents.bridgePort) }
    }

    private func applyPort() {
        guard let value = Int(port.trimmingCharacters(in: .whitespaces)), (1024...65_535).contains(value) else {
            error = "The port is a number from 1024 to 65535."
            port = String(agents.bridgePort)
            return
        }
        error = nil
        agents.bridgePort = value
    }

    private func saveToken() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        apply(value)
    }

    private func apply(_ value: String) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.setClaudeToken(value)
                token = ""
            } catch {
                self.error = "Could not save the token: \(error.localizedDescription)"
            }
        }
    }
}
