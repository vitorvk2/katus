import KatusCore
import SwiftUI

/// A job as a grid: the agent leading it, the agents it delegated to and its terminals, each in a
/// tile that lays itself out as the orchestration grows.
struct JobDesk: View {
    let job: Job
    @Environment(AppModel.self) private var model
    @State private var focused: String?

    var body: some View {
        let terminals = (model.terminals[job.id] ?? []).filter { !model.closedTerminals.contains($0.id) }
        let runs = AgentRun.latestTurn(model.timeline(job.id), jobRunning: job.status == .running)
        let all = DeskTile.tiles(runs: runs, terminals: terminals)
        let shown = all.filter { focused == nil || $0.id == focused }
        GeometryReader { proxy in
            let columns = DeskTile.columns(for: shown.count)
            let size = DeskTile.tileSize(count: shown.count, in: proxy.size)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(size.width), spacing: DeskTile.spacing), count: columns),
                          spacing: DeskTile.spacing) {
                    ForEach(shown) { tile in
                        Group {
                            switch tile {
                            case .agent(let run): AgentTile(run: run, job: job, focused: $focused)
                            case .terminal(let info): TerminalTile(info: info, focused: $focused)
                            }
                        }
                        .frame(height: size.height)
                    }
                }
            }
            .scrollDisabled(size.height > DeskTile.minimumHeight)
            .onChange(of: proxy.size, initial: true) { _, size in model.deskSize = size }
        }
        .padding(DeskTile.spacing)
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
