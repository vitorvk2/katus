import KatusCore
import SwiftUI

struct TelegramSettingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var botID = ""
    @State private var accountID = ""
    @State private var token = ""
    @State private var turns = "20"
    @State private var minutes = "360"
    @State private var saving = false
    @State private var loaded = false
    @State private var error: String?

    private var info: TelegramInfo? { model.settings?.telegram }
    private var saved: TelegramSettings? { info?.settings }
    private var dirty: Bool {
        guard let saved else { return false }
        return botID != idText(saved.botID) || accountID != idText(saved.accountID)
            || turns != String(saved.compactEveryTurns) || minutes != String(saved.compactAfterMinutes) || !token.isEmpty
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable Telegram", isOn: Binding(get: { saved?.enabled ?? false }, set: setEnabled))
                LabeledContent("Connection") {
                    HStack(spacing: 6) {
                        if saving || info?.connection == .connecting { ProgressView().controlSize(.mini) }
                        Text(connectionLabel).foregroundStyle(info?.problem == nil ? Color.secondary : Color.orange)
                    }
                }
                if let username = info?.username, let url = URL(string: "https://t.me/\(username)") {
                    LabeledContent("Bot") { Link("@\(username)", destination: url) }
                }
                if let problem = info?.problem {
                    Text(problem).font(.callout).foregroundStyle(.orange)
                }
            } header: { Text("Telegram") } footer: {
                Text("Changes apply without restarting Katus. Turning off pauses sending and receiving; your conversation and queued messages are kept.")
            }

            Section {
                TextField("Bot ID", text: $botID, prompt: Text("123456789"))
                TextField("Your account ID", text: $accountID, prompt: Text("Numeric Telegram user ID"))
                SecureField("Bot token", text: $token,
                            prompt: Text(info?.tokenHint.map { "Saved \($0) — enter to replace" } ?? "Paste token from BotFather"))
                HStack {
                    Button("Import from Hermes", action: importHermes)
                    Spacer()
                    if info?.tokenHint != nil {
                        Button("Remove token", role: .destructive, action: removeToken)
                    }
                }
            } header: { Text("Bot and access") } footer: {
                Text("Only your account can send messages, in a private chat with this bot. All messages stay in one Katus conversation. Leave the token empty to keep the saved one.")
            }

            Section {
                TextField("After replies", text: $turns)
                TextField("After minutes", text: $minutes)
            } header: { Text("Automatic compaction") } footer: {
                Text("Runs /compact when either limit is reached and the conversation is idle. Set a limit to 0 to disable it.")
            }

            Section {
                HStack {
                    Button("Save settings", action: save).disabled(!dirty)
                    Button("Revert") { load() }.disabled(!dirty)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.orange) }
                if info == nil {
                    Text("Connect to an updated Katus engine to configure Telegram.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 650)
        .disabled(saving || info == nil || model.connection != .online)
        .onAppear { load() }
        .onChange(of: info?.settings) { _, _ in if !loaded || !dirty { load() } }
        .task {
            while !Task.isCancelled {
                await model.refreshSettings()
                if !loaded { load() }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private var connectionLabel: String {
        guard model.connection == .online else { return "Engine offline" }
        switch info?.connection {
        case .disabled: return "Disabled"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .retrying: return "Needs attention"
        case nil: return "Unavailable"
        }
    }

    private func idText(_ id: Int64) -> String { id == 0 ? "" : String(id) }

    private func load() {
        guard let saved else { return }
        botID = idText(saved.botID)
        accountID = idText(saved.accountID)
        turns = String(saved.compactEveryTurns)
        minutes = String(saved.compactAfterMinutes)
        token = ""
        loaded = true
    }

    private func draft(enabled: Bool) throws -> TelegramSettings {
        guard let bot = Int64(botID.trimmingCharacters(in: .whitespaces)), bot > 0,
              let account = Int64(accountID.trimmingCharacters(in: .whitespaces)), account > 0,
              let replies = Int(turns), replies >= 0, let interval = Int(minutes), interval >= 0 else {
            throw KatusError("Enter positive numeric IDs and compaction limits of 0 or more.")
        }
        var settings = TelegramSettings()
        settings.enabled = enabled
        settings.botID = bot
        settings.accountID = account
        settings.compactEveryTurns = replies
        settings.compactAfterMinutes = interval
        return settings
    }

    private func setEnabled(_ enabled: Bool) {
        if enabled { save(enabled: true) }
        else if var settings = saved {
            settings.enabled = false
            apply { try await model.updateTelegram(settings) }
        }
    }

    private func save() { save(enabled: saved?.enabled ?? false) }

    private func save(enabled: Bool) {
        do {
            let settings = try draft(enabled: enabled)
            let replacement = token.trimmingCharacters(in: .whitespacesAndNewlines)
            apply { try await model.updateTelegram(settings, token: replacement.isEmpty ? nil : replacement) }
        } catch { self.error = error.localizedDescription }
    }

    private func importHermes() {
        apply { try await model.importTelegramHermes() }
    }

    private func removeToken() {
        guard var settings = saved else { return }
        settings.enabled = false
        apply { try await model.updateTelegram(settings, token: "") }
    }

    private func apply(_ operation: @escaping @MainActor () async throws -> Void) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await operation()
                load()
            } catch { self.error = error.localizedDescription }
        }
    }
}
