import CoreGraphics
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

    static let spacing: CGFloat = 10
    static let minimumHeight: CGFloat = 240
    /// Header and padding around a tile's terminal.
    static let chrome = CGSize(width: 12, height: 50)

    /// One tile's size when the Desk holds `count` of them.
    static func tileSize(count: Int, in desk: CGSize) -> CGSize {
        let columns = Self.columns(for: count)
        let rows = max(1, Int((Double(count) / Double(columns)).rounded(.up)))
        let width = (desk.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let fitted = (desk.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
        return CGSize(width: max(0, width), height: max(minimumHeight, fitted))
    }

    /// Columns and rows of a terminal in a tile, so a new one starts at the size it will be shown at.
    static func terminalSize(tiles count: Int, in desk: CGSize) -> (cols: Int, rows: Int)? {
        guard desk.width > 0, desk.height > 0 else { return nil }
        let tile = tileSize(count: count, in: desk)
        let cell = TerminalSurface.cellSize
        return (Int((tile.width - chrome.width) / cell.width), Int((tile.height - chrome.height) / cell.height))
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
