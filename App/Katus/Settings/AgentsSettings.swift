import KatusCore
import SwiftUI

/// The on-device models, which cloud agents Katus may use, how code jobs run, and the OpenRouter key.
struct AgentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var agents = AgentSettings()
    @State private var loaded = false

    var body: some View {
        Form {
            OnDeviceSection(agents: $agents)

            Section {
                AgentToggle(destination: .claude, isOn: $agents.claude,
                            note: "Also the conductor for long or mixed requests.", problem: missingCLI("claude"))
                AgentToggle(destination: .codex, isOn: $agents.codex, note: nil, problem: missingCLI("codex"))
                AgentToggle(destination: .agy, isOn: $agents.agy,
                            note: "Also the stand-in when Claude hits its limit.", problem: missingCLI("agy"))
                AgentToggle(destination: .openrouter, isOn: $agents.openrouter, note: nil,
                            problem: model.settings?.openRouterKeyHint == nil ? "Needs an API key below." : nil)
            } header: {
                Text("Cloud agents")
            } footer: {
                Text("When an agent is off, the gatekeeper does not offer it, and requests that name it go to the closest one that is on.")
            }

            Section {
                Toggle(isOn: $agents.worktrees) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Run code jobs in their own worktree")
                        Text("Agents work on a katus/… branch in a separate copy of the repository. You review the changes, then merge them or open a pull request.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Code")
            } footer: {
                Text(agents.worktrees
                     ? "Agents never stop for permission on routine work. The guard asks you before anything irreversible or outside the folder; each folder's rules are in the job's inspector."
                     : "Agents change files in your checkout directly. The guard still asks before anything irreversible or outside the folder.")
            }

            SandboxSection(agents: $agents)

            OpenRouterKeySection()
        }
        .formStyle(.grouped)
        .frame(height: 720)
        .onAppear(perform: load)
        .onChange(of: model.settings) { load() }
        .onChange(of: agents) { _, updated in save(updated) }
    }

    private func missingCLI(_ name: String) -> String? {
        guard let found = model.status?.agents[name], !found else { return nil }
        return "The \(name) command was not found in ~/.local/bin."
    }

    private func load() {
        guard let saved = model.settings?.agents else { return }
        if agents != saved { agents = saved }
        loaded = true
    }

    private func save(_ updated: AgentSettings) {
        guard loaded, updated != model.settings?.agents else { return }
        model.updateAgents(updated)
    }
}
