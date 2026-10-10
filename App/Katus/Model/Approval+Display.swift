import KatusCore

extension Approval {
    /// "Codex asks to run a command"
    var question: String {
        "\(destination.displayName) asks to \(Self.action(for: tool))"
    }

    static func action(for tool: String) -> String {
        switch tool.lowercased() {
        case "shell", "bash": "run a command"
        case "edit", "write", "multiedit", "notebookedit": "change files"
        case "webfetch", "websearch", "network": "reach the network"
        case "permissions": "widen its permissions"
        default: "use \(tool)"
        }
    }
}

extension ApprovalAnswer {
    /// How a past request ended, for the timeline.
    var outcome: String {
        switch self {
        case .allow: "Allowed"
        case .allowJob: "Allowed for the rest of this job"
        case .deny: "Denied"
        case .expired: "Nobody answered in time"
        }
    }

    var symbol: String {
        switch self {
        case .allow, .allowJob: "checkmark.shield"
        case .deny: "xmark.shield"
        case .expired: "clock.badge.xmark"
        }
    }
}
