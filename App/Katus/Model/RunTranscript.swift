import KatusCore

/// How an agent run reads in its Desk tile: a terminal transcript, with steps dimmed,
/// questions and requests highlighted and the outcome at the end.
enum RunTranscript {
    static let dim = "\u{1B}[2m"
    static let bold = "\u{1B}[1m"
    static let reset = "\u{1B}[0m"
    static let magenta = "\u{1B}[35m"
    static let green = "\u{1B}[32m"
    static let red = "\u{1B}[31m"
    static let yellow = "\u{1B}[33m"

    /// Terminals need carriage returns to start each line at the left edge.
    static func terminalText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// The transcript lines an event adds to its run; nil for events that add nothing.
    /// `streamed` tells whether the reply already arrived as live text.
    static func line(for event: Event, streamed: Bool) -> String? {
        switch event.kind {
        case .run:
            switch event.data?["state"]?.string {
            case "started":
                let role = event.data?["role"]?.string.flatMap(RunRole.init(rawValue:))
                let task = event.data?["title"]?.string ?? (role == .conductor ? "leading the job" : "")
                return "\(bold)▸ \(event.destination?.displayName ?? "Agent")\(reset)\(dim) \(task)\(reset)\r\n\r\n"
            case "done": return "\r\n\(green)✓ done\(reset)\r\n"
            case "failed": return "\r\n\(red)✗ failed\(reset)\r\n"
            case "cancelled": return "\r\n\(dim)■ stopped\(reset)\r\n"
            default: return nil
            }
        case .tool:
            let name = event.text ?? "tool"
            let detail = event.data?["detail"]?.string ?? ""
            let mark = ["shell", "Bash"].contains(name) ? "$" : ["edit", "Edit", "Write"].contains(name) ? "✎" : "·"
            let shown = ["shell", "Bash"].contains(name) ? detail : "\(name) \(detail)"
            return "\r\n\(dim)\(mark) \(terminalText(shown))\(reset)\r\n"
        case .reply:
            guard !streamed, let text = event.text, !text.isEmpty else { return nil }
            return terminalText(text) + "\r\n"
        case .warning:
            return "\r\n\(yellow)! \(terminalText(event.text ?? ""))\(reset)\r\n"
        case .error:
            return "\r\n\(red)✗ \(terminalText(event.text ?? ""))\(reset)\r\n"
        case .approval:
            guard event.data?["state"]?.string == "pending" else { return nil }
            return "\r\n\(magenta)? asks to \(Approval.action(for: event.data?["tool"]?.string ?? "tool")): \(terminalText(event.text ?? ""))\(reset)\r\n"
        case .question:
            guard event.data?["state"]?.string == "pending" else { return nil }
            return "\r\n\(magenta)? \(terminalText(event.text ?? ""))\(reset)\r\n"
        case .guarded:
            return "\(dim)  allowed by the guard: \(event.data?["reason"]?.string ?? "")\(reset)\r\n"
        case .steer:
            return "\r\n\(bold)› \(terminalText(event.text ?? ""))\(reset)\r\n"
        default:
            return nil
        }
    }
}
