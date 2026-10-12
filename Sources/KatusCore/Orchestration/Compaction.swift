import Foundation

/// A conversation folded into a summary (`/compact`): the agents' own sessions are dropped, and the
/// next turn starts a fresh one from the summary instead of carrying the whole history.
enum Compaction {
    static func destination(privateJob: Bool, available: Set<Destination>) -> Destination? {
        let order: [Destination] = privateJob ? [.heavy, .local] : [.claude, .codex, .heavy, .local]
        return order.first(where: available.contains)
    }

    /// Characters of history a cloud model reads at most; the head and the tail are kept.
    static let limit = 400_000

    static func instructions(focus: String?) -> String {
        var text = """
        Summarize the conversation inside the <conversation> tags so that a new agent, who will not see it, can \
        carry on from where it stopped. Use only what is in the conversation: nothing about yourself, your tools, \
        your settings, the account or the machine. Write in the conversation's language, in Markdown, with these \
        sections, their names translated into that language too (skip empty ones): Goal; What was done; \
        Decisions and agreements; Current state; Open items and next steps; Key facts (names, numbers, dates, \
        paths, links, commands). Keep every \
        fact the user would expect to be remembered, and drop small talk and repetition. Reply with the summary only.
        """
        if let focus, !focus.trimmingCharacters(in: .whitespaces).isEmpty {
            text += "\nPay special attention to: \(focus)"
        }
        return text
    }

    /// The conversation as text: requests, messages sent mid-turn, replies and the tools used. An earlier
    /// compaction stands in for everything before it, so compacting again only reads what is new.
    static func transcript(_ events: [Event], limit: Int) -> String {
        var parts: [String] = []
        for event in events {
            let text = event.text ?? ""
            switch event.kind {
            case .compact:
                parts = ["Summary of the conversation before this point:\n" + text]
            case .input:
                parts.append("User: " + text)
            case .steer:
                parts.append("User, while the agent worked: " + text)
            case .reply where event.data?["delegated"]?.bool == true:
                parts.append("Subagent (\(event.destination?.rawValue ?? "agent")): " + CapsuleWriter.clip(text, 4000))
            case .reply:
                parts.append("Assistant (\(event.destination?.rawValue ?? "agent")): " + text)
            case .tool where text == AgentEvent.compaction:
                break
            case .tool:
                let detail = event.data?["detail"]?.string ?? ""
                parts.append("[\(text)\(detail.isEmpty ? "" : ": " + String(detail.prefix(160)))]")
            default:
                break
            }
        }
        return CapsuleWriter.clip(parts.joined(separator: "\n\n"), limit)
    }
}
