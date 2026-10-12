import Foundation

extension Engine {
    /// Called at startup and after settings change. Await the old poller before starting another.
    public func startTelegram() async {
        telegramGeneration = UUID()
        let generation = telegramGeneration
        let previous = telegramTask
        telegramTask = nil
        previous?.cancel()
        await previous?.value
        telegramInfo.connection = .disabled
        telegramInfo.problem = nil
        telegramInfo.username = nil
        guard telegramInfo.settings.enabled else { return }
        do {
            let token = SecretStore.telegramToken()
            try telegramInfo.settings.validate(token: token)
            _ = try store.telegramChannel(telegramInfo.settings)
            telegramInfo.connection = .connecting
            let service = TelegramService(settings: telegramInfo.settings, token: token!, engine: self) {
                [weak self] state, username, problem in
                await self?.telegramChanged(generation: generation, state: state, username: username, problem: problem)
            }
            telegramTask = Task { await service.run() }
        } catch {
            telegramInfo.connection = .retrying
            telegramInfo.problem = error.localizedDescription
            Log.error("Telegram: \(error.localizedDescription)")
        }
    }

    private func telegramChanged(generation: UUID, state: TelegramConnection, username: String?, problem: String?) {
        guard generation == telegramGeneration else { return }
        telegramInfo.connection = state
        if let username { telegramInfo.username = username }
        telegramInfo.problem = problem
    }

    /// Validate before changing a working configuration; nil keeps the token, empty removes it.
    public func updateTelegram(_ settings: TelegramSettings, token replacement: String?) async throws {
        guard !telegramUpdating else { throw KatusError("Telegram settings are already being saved. Try again shortly.") }
        telegramUpdating = true
        defer { telegramUpdating = false }
        let previousToken = SecretStore.telegramToken()
        let trimmed = replacement?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token: String? = if let trimmed { trimmed.isEmpty ? nil : trimmed } else { previousToken }
        guard settings.compactEveryTurns >= 0, settings.compactAfterMinutes >= 0,
              settings.botID >= 0, settings.accountID >= 0 else {
            throw KatusError("IDs and compaction intervals cannot be negative.")
        }
        let credentialsChanged = replacement != nil || settings.botID != telegramInfo.settings.botID
            || settings.accountID != telegramInfo.settings.accountID
        if settings.enabled || (credentialsChanged && token != nil) {
            try settings.validate(token: token)
            if settings.enabled && (!telegramInfo.settings.enabled || settings.botID != telegramInfo.settings.botID || token != previousToken) {
                _ = try await TelegramClient(token: token!).validate(botID: settings.botID)
            }
        }
        // Never redirect the existing conversation or pending replies to a different account.
        try store.validateTelegramOwner(settings)
        if replacement != nil { try SecretStore.setTelegramToken(token) }
        do { try settings.save() }
        catch {
            if replacement != nil { try? SecretStore.setTelegramToken(previousToken) }
            throw error
        }
        telegramInfo.settings = settings
        telegramInfo.tokenHint = SecretStore.hint(token)
        await startTelegram()
    }

    public func importTelegramHermes() async throws {
        var imported = try HermesTelegram.credentials(from: Paths.home.appending(path: ".hermes/.env"))
        imported.settings.enabled = telegramInfo.settings.enabled
        imported.settings.compactEveryTurns = telegramInfo.settings.compactEveryTurns
        imported.settings.compactAfterMinutes = telegramInfo.settings.compactAfterMinutes
        _ = try await TelegramClient(token: imported.token).validate(botID: imported.settings.botID)
        try await updateTelegram(imported.settings, token: imported.token)
    }
}
