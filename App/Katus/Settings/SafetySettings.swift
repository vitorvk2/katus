import KatusCore
import SwiftUI

/// How agents are kept in bounds: code in its own worktree, scheduled runs in Docker, the logins agents
/// use there, and the bridge to Katus's tools.
struct SafetySettings: View {
    @Environment(AppModel.self) private var model
    @State private var agents = AgentSettings()
    @State private var loaded = false
    @State private var port = ""
    @State private var portError: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $agents.worktrees) {
                    SettingLabel("Run code jobs in their own worktree",
                                 "Agents work on a katus/… branch in a separate copy of the repository. You review the changes, then merge them or open a pull request.")
                }
            } header: {
                Text("Code")
            } footer: {
                Text("Agents never stop for permission on routine work. The guard asks you before anything irreversible or outside the folder; each folder's rules are in the job's inspector.")
            }

            Section {
                Toggle(isOn: $agents.sandboxSchedules) {
                    SettingLabel("Run schedules in Docker",
                                 "Each scheduled run works in a container that sees only its folder, not the rest of the Mac. Every agent works there.")
                }
                DockerStatusRows(status: model.sandboxStatus)
            } header: {
                Text("Docker")
            }

            Section {
                SandboxLoginRow(agent: .claude, loggedIn: model.sandboxStatus?.claude,
                                detail: model.settings?.claudeTokenHint.map { "Your subscription, token \($0)" },
                                login: "katus sandbox login claude", remove: removeClaudeToken)
                SandboxLoginRow(agent: .codex, loggedIn: model.sandboxStatus?.codex,
                                detail: "Your login on this Mac, copied in once", login: nil, remove: nil)
                SandboxLoginRow(agent: .agy, loggedIn: model.sandboxStatus?.agy, detail: nil,
                                login: "katus sandbox login agy", remove: nil)
            } header: {
                Text("Logins in Docker")
            } footer: {
                Text("The container cannot read the logins kept in the Mac's Keychain, so Claude and Antigravity log in there once. Log In opens Terminal to do it.")
            }

            Section {
                Toggle(isOn: $agents.bridge) {
                    SettingLabel("Let agents in Docker use Katus's tools",
                                 "Memory, earlier jobs and schedules, through a port that only this Mac and its containers can reach.")
                }
                if agents.bridge {
                    LabeledContent("Port") {
                        TextField("Port", text: $port)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .onSubmit(applyPort)
                    }
                    if let problem = portError ?? model.settings?.bridgeProblem {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Katus tools in Docker")
            }
        }
        .formStyle(.grouped)
        .frame(height: 720)
        .onAppear(perform: load)
        .onChange(of: model.settings) { load() }
        .onChange(of: agents) { _, updated in save(updated) }
        .onChange(of: agents.bridgePort) { port = String(agents.bridgePort) }
        // Logging in happens in Terminal: the status is read again on coming back.
        .task { await model.loadSandboxStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.loadSandboxStatus() }
        }
    }

    private func load() {
        guard let saved = model.settings?.agents else { return }
        if agents != saved { agents = saved }
        port = String(saved.bridgePort)
        loaded = true
    }

    private func save(_ updated: AgentSettings) {
        guard loaded, updated != model.settings?.agents else { return }
        model.updateAgents(updated)
    }

    private func applyPort() {
        guard let value = Int(port.trimmingCharacters(in: .whitespaces)), (1024...65_535).contains(value) else {
            portError = "The port is a number from 1024 to 65535."
            port = String(agents.bridgePort)
            return
        }
        portError = nil
        agents.bridgePort = value
    }

    private func removeClaudeToken() {
        Task {
            do {
                try await model.setClaudeToken("")
                await model.loadSandboxStatus()
            } catch {
                model.actionError = "Could not remove the token: \(error.localizedDescription)"
            }
        }
    }
}

/// A setting's title with a line under it saying what it does.
struct SettingLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
    }
}
