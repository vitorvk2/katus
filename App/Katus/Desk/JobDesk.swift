import KatusCore
import SwiftUI

/// A job as a grid: the agent leading it, the agents it delegated to and its terminals, each in a
/// tile that lays itself out as the orchestration grows.
struct JobDesk: View {
    let job: Job
    @Environment(AppModel.self) private var model
    @State private var focused: String?

    static let spacing: CGFloat = 10
    static let minimumHeight: CGFloat = 240

    var body: some View {
        let terminals = (model.terminals[job.id] ?? []).filter { !model.closedTerminals.contains($0.id) }
        let all = DeskTile.tiles(runs: AgentRun.latestTurn(model.timeline(job.id)), terminals: terminals)
        let shown = all.filter { focused == nil || $0.id == focused }
        GeometryReader { proxy in
            let columns = DeskTile.columns(for: shown.count)
            let rows = max(1, Int((Double(shown.count) / Double(columns)).rounded(.up)))
            let width = (proxy.size.width - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let fitted = (proxy.size.height - Self.spacing * CGFloat(rows - 1)) / CGFloat(rows)
            let height = max(Self.minimumHeight, fitted)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(max(0, width)), spacing: Self.spacing), count: columns),
                          spacing: Self.spacing) {
                    ForEach(shown) { tile in
                        Group {
                            switch tile {
                            case .agent(let run): AgentTile(run: run, job: job, focused: $focused)
                            case .terminal(let info): TerminalTile(info: info, focused: $focused)
                            }
                        }
                        .frame(height: height)
                    }
                }
            }
            .scrollDisabled(height == fitted)
        }
        .padding(Self.spacing)
        .overlay {
            if all.isEmpty {
                ContentUnavailableView("No agent yet", systemImage: "rectangle.3.group",
                                       description: Text("Agents and terminals of this job show up here as they start."))
            }
        }
        .onChange(of: all.map(\.id)) { _, ids in
            if let focused, !ids.contains(focused) { self.focused = nil }
        }
    }
}
