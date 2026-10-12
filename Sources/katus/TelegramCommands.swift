import ArgumentParser
import Foundation
import KatusCore

struct TelegramCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "telegram", abstract: "Configure the owner's Telegram channel.",
        subcommands: [TelegramImportHermes.self, TelegramStatus.self], defaultSubcommand: TelegramStatus.self)
}

struct TelegramImportHermes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "import-hermes",
        abstract: "Import and verify Hermes's bot token and sole allowed account. Restart the engine to apply.")

    @Option(help: "Hermes .env file (read as data, never executed).")
    var file = "~/.hermes/.env"

    func run() async throws {
        var imported = try HermesTelegram.credentials(from: URL(fileURLWithPath: Paths.expand(file)))
        let username = try await TelegramClient(token: imported.token).validate(botID: imported.settings.botID)
        try Paths.ensure()
        let existing = try Config.load()
        imported.settings.compactEveryTurns = existing.telegram.compactEveryTurns
        imported.settings.compactAfterMinutes = existing.telegram.compactAfterMinutes
        guard var config = JSONValue.parse(try Data(contentsOf: Paths.config))?.object else {
            throw KatusError("Invalid config.json; Telegram settings were not changed.")
        }
        guard let telegram = JSONValue.parse(try JSONEncoder().encode(imported.settings)) else {
            throw KatusError("Could not encode Telegram settings.")
        }
        config["telegram"] = telegram
        try SecretStore.setTelegramToken(imported.token)
        try Data(JSONValue.object(config).compactText.utf8).write(to: Paths.config, options: .atomic)
        print("Telegram @\(username) configured for the single account allowed in Hermes.")
        print("Token stored in secrets.json (0600). Stop Hermes's gateway before restarting Katus; one poller per bot.")
        print("Restart with: katus install")
    }
}

struct TelegramStatus: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show Telegram configuration (never the token).")

    func run() throws {
        let settings = try Config.load().telegram
        print("Telegram: \(settings.enabled ? "enabled" : "disabled") (configuration; restart after changes)")
        guard settings.enabled else { return }
        try settings.validate(token: SecretStore.telegramToken())
        print("Bot: \(settings.botID); owner: \(settings.accountID)")
        print("Compact after \(settings.compactEveryTurns) replies or \(settings.compactAfterMinutes) minutes (0 disables a limit).")
    }
}
