import KatusCore
import SwiftUI

/// A terminal of the job: a command the conductor keeps running, a shell, or an agent's session taken over.
struct TerminalTile: View {
    let info: TerminalInfo
    @Binding var focused: String?
    @Environment(AppModel.self) private var model
    @State private var stopping = false

    /// What runs there: the command, or the folder for a plain shell and a session taken over.
    private var subtitle: String {
        info.command.isEmpty || info.command.contains("exec zsh") || info.kind == .takeOver
            ? (info.cwd as NSString).abbreviatingWithTildeInPath
            : info.command
    }

    private func stop() {
        stopping = true
        model.stop(terminal: info.id)
    }

    var body: some View {
        let tint = info.destination?.tint ?? .secondary
        TileFrame(tint: tint, active: info.running, waiting: false) {
            Image(systemName: info.kind == .takeOver ? "person.crop.square" : "terminal")
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(info.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(info.running ? subtitle : "Exited\(info.exitCode.map { " with \($0)" } ?? "")")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if info.running && stopping {
                ProgressView().controlSize(.small).help("Stopping")
            } else if info.running {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop the command and keep its output here")
            }
            Button("Close", systemImage: "xmark") { model.close(terminal: info.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(info.running ? "Stop the command and remove this terminal" : "Remove this terminal from the Desk")
            FocusButton(id: DeskTile.terminal(info).id, focused: $focused)
        } content: {
            LiveTerminal(terminalID: info.id)
                .padding(.leading, 8)
                .padding(.vertical, 4)
        }
        // A stop that never landed (the engine was away) gives the button back.
        .task(id: stopping) {
            guard stopping else { return }
            try? await Task.sleep(for: .seconds(5))
            stopping = false
        }
    }
}
