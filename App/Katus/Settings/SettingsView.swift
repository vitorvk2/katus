import SwiftUI

enum SettingsTab: String {
    case general
    case agents
    case telegram
    case safety
    case engine
}

struct SettingsView: View {
    /// Reopens on the tab used last.
    @AppStorage("settingsTab") private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: .general) {
                GeneralSettings()
            }
            Tab("Agents", systemImage: "point.3.connected.trianglepath.dotted", value: .agents) {
                AgentsSettings()
            }
            Tab("Safety", systemImage: "lock.shield", value: .safety) {
                SafetySettings()
            }
            Tab("Telegram", systemImage: "paperplane", value: .telegram) {
                TelegramSettingsPane()
            }
            Tab("Engine", systemImage: "cpu", value: .engine) {
                EngineSettings()
            }
        }
        .frame(width: 560)
    }
}
