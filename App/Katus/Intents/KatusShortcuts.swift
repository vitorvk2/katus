import AppIntents

/// "Ask Katus" in Shortcuts, Spotlight and Siri.
struct KatusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskKatusIntent(),
            phrases: ["Ask \(.applicationName)", "Pergunta pro \(.applicationName)"],
            shortTitle: "Ask Katus",
            systemImageName: "point.3.connected.trianglepath.dotted"
        )
    }
}
