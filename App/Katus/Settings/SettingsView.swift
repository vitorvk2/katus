import KatusCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("autoSendVoice") private var autoSendVoice = true
    @State private var accessibility = AX.isTrusted
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Shortcut") {
                LabeledContent("Ask Katus", value: HotKey.Combo.standard.display)
                Text("Tap to type. Hold to talk, and release to transcribe on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Send right after you stop talking", isOn: $autoSendVoice)
            }

            Section("Context") {
                LabeledContent("Selected text and window titles") {
                    if accessibility {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow access") {
                            AX.requestTrust()
                            Task {
                                try? await Task.sleep(for: .seconds(3))
                                accessibility = AX.isTrusted
                            }
                        }
                    }
                }
                Text("Katus reads the selection only when you summon it, and shows it before sending.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Engine") {
                LabeledContent("Status") {
                    switch model.connection {
                    case .online: Text("Running, version \(model.status?.version ?? "?")")
                    case .connecting: Text("Connecting…")
                    case .offline: Text("Not running").foregroundStyle(.orange)
                    }
                }
                if let status = model.status {
                    LabeledContent("Local models", value: status.omlxOnline ? "oMLX online" : "oMLX offline")
                    LabeledContent("Gatekeeper", value: status.gatekeeperModel)
                    LabeledContent("OpenRouter", value: status.openRouter ? "Key found" : "No key, Antigravity answers instead")
                }
                HStack {
                    Button("Restart engine") { model.restartEngine() }
                    Button("Open config file") { NSWorkspace.shared.open(Paths.config) }
                }
            }

            Section("Startup") {
                Toggle("Open Katus at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.callout).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { accessibility = AX.isTrusted }
    }
}
