import KatusCore
import SwiftUI

/// Which cloud agents Katus may use, and the OpenRouter key.
/// The local models (gatekeeper, local and heavy) are always on.
struct AgentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var agents = AgentSettings()
    @State private var loaded = false

    var body: some View {
        Form {
            OnDeviceSection(agents: $agents, appleAvailable: model.status?.appleIntelligence ?? true)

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
                Text("When an agent is off, the gatekeeper does not offer it, and requests that name it go to the closest one that is on. Local models always stay available.")
            }

            OpenRouterKeySection()
        }
        .formStyle(.grouped)
        .frame(minHeight: 760)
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
