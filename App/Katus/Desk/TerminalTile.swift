import KatusCore
import SwiftUI

/// A terminal of the job: a command the conductor keeps running, a shell, or an agent's session taken over.
struct TerminalTile: View {
    let info: TerminalInfo
    @Binding var focused: String?
    @Environment(AppModel.self) private var model

    /// What runs there: the command, or the folder for a plain shell and a session taken over.
    private var subtitle: String {
        info.command.contains("exec zsh") || info.kind == .takeOver
            ? (info.cwd as NSString).abbreviatingWithTildeInPath
            : info.command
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
            if info.running {
                Button("Stop", systemImage: "stop.fill") { model.stop(terminal: info.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop this terminal's command")
            } else {
                Button("Close", systemImage: "xmark") { model.closedTerminals.insert(info.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove this finished terminal from the Desk")
            }
            FocusButton(id: DeskTile.terminal(info).id, focused: $focused)
        } content: {
            LiveTerminal(terminalID: info.id)
                .padding(.leading, 8)
                .padding(.vertical, 4)
        }
    }
}
