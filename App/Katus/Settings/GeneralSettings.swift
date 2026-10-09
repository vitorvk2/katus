import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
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
                        Button("Allow access", action: requestAccessibility)
                    }
                }
                Text("Katus reads the selection only when you summon it, and shows it before sending.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Open Katus at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.callout).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 420)
        .onAppear { accessibility = AX.isTrusted }
    }

    private func requestAccessibility() {
        AX.requestTrust()
        Task {
            try? await Task.sleep(for: .seconds(3))
            accessibility = AX.isTrusted
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
