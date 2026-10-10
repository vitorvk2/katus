import KatusCore
import SwiftUI

/// One step an agent took: a shell command, an edit, a search.
struct ToolLine: View {
    let event: Event

    var body: some View {
        if event.text == AgentEvent.compaction {
            // The agent folded its own context to keep going; what it dropped lives on in its summary.
            Label("\(event.destination?.displayName ?? "The agent") compacted its context", systemImage: "rectangle.compress.vertical")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            step
        }
    }

    private var step: some View {
        let detail = event.data?["detail"]?.string ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: Self.symbol(event.text ?? ""))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(event.text ?? "tool").font(.callout).foregroundStyle(.secondary)
            if !detail.isEmpty {
                Text(detail).font(Typeface.command).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    static func symbol(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("shell") || n.contains("bash") || n.contains("command") { return "terminal" }
        if n.contains("edit") || n.contains("write") { return "pencil" }
        if n.contains("read") || n.contains("view") { return "doc.text" }
        if n.contains("web") || n.contains("fetch") || n.contains("search") { return "globe" }
        if n.contains("grep") || n.contains("glob") || n.contains("find") { return "magnifyingglass" }
        if n.hasPrefix("mcp") || n.contains(".") { return "puzzlepiece.extension" }
        return "gearshape"
    }
}
