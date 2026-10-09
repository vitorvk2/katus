import AppIntents

/// Lets Shortcuts and Siri send a request and get the answer back.
struct AskKatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Katus"
    static let description = IntentDescription("Sends a request to Katus, which picks the right agent, and returns the answer.")

    @Parameter(title: "Request", requestValueDialog: "What should Katus do?")
    var request: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply = try await EngineLink().ask(request)
        let spoken = reply.count > 600 ? String(reply.prefix(600)) + "…" : reply
        return .result(value: reply, dialog: IntentDialog(stringLiteral: spoken))
    }
}
