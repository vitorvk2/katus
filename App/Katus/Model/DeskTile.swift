import KatusCore

/// One tile of a job's Desk: an agent at work, or a terminal.
enum DeskTile: Identifiable, Equatable {
    case agent(AgentRun)
    case terminal(TerminalInfo)

    var id: String {
        switch self {
        case .agent(let run): "run-" + run.id
        case .terminal(let info): "terminal-" + info.id
        }
    }

    /// The conductor (or the agent that took the request) first, then the agents it delegated to,
    /// then terminals, with finished take overs last.
    static func tiles(runs: [AgentRun], terminals: [TerminalInfo]) -> [DeskTile] {
        let agents = runs.filter { !$0.isDelegated } + runs.filter(\.isDelegated)
        let shells = terminals.sorted { ($0.running ? 0 : 1, $0.startedAt) < ($1.running ? 0 : 1, $1.startedAt) }
        return agents.map(DeskTile.agent) + shells.map(DeskTile.terminal)
    }

    /// Columns that keep tiles readable: one alone fills the Desk, four make a 2×2.
    static func columns(for count: Int) -> Int {
        switch count {
        case ...1: 1
        case 2...4: 2
        default: 3
        }
    }
}
