import Foundation

/// A command typed in a job's composer, like `/compact`. Only known commands are taken as commands:
/// a message that starts with a path (`/Users/…`) is still a message.
enum SlashCommand: Equatable {
    case compact(focus: String?)

    /// What the composer suggests while a command is typed.
    static let suggestions: [(command: String, summary: String)] = [
        ("/compact", "Summarize this conversation; the next message starts from the summary. Add what to focus on after it."),
    ]

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 1)
        switch parts.first.map(String.init)?.lowercased() {
        case "/compact":
            let focus = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            self = .compact(focus: focus.isEmpty ? nil : focus)
        default:
            return nil
        }
    }

    /// The suggestions that match what is typed so far ("/co").
    static func matching(_ text: String) -> [(command: String, summary: String)] {
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return [] }
        return suggestions.filter { $0.command.hasPrefix(text.lowercased()) }
    }
}
