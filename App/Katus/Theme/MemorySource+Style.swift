import KatusCore

extension MemorySource {
    var label: String {
        switch self {
        case .vault: "Your vault"
        case .knowledge: "Agent knowledge"
        case .job: "Earlier job"
        }
    }

    var symbol: String {
        switch self {
        case .vault: "book.closed"
        case .knowledge: "lightbulb"
        case .job: "clock.arrow.circlepath"
        }
    }
}

extension MemoryScope {
    var label: String {
        switch self {
        case .all: "Everything"
        case .personal: "Your vault"
        case .agent: "Agents"
        }
    }
}
