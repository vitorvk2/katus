import KatusCore
import SwiftUI

/// Where a conversation was compacted: what came before lives on in the summary, which the next turn
/// starts from.
struct CompactRow: View {
    let event: Event
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                line
                Label("Compacted", systemImage: "rectangle.compress.vertical")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                line
            }
            DisclosureGroup(isExpanded: $expanded) {
                MarkdownView(text: event.text ?? "", font: .callout)
                    .padding(.top, 6)
            } label: {
                Text(caption).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 18)
    }

    private var line: some View {
        Rectangle().fill(.quaternary).frame(height: 1)
    }

    private var caption: String {
        if event.data?["automatic"]?.bool == true {
            return "The context ran out, so the request was tried again from this summary."
        }
        if let focus = event.data?["focus"]?.string { return "The next message starts from this summary, focused on \(focus)." }
        return "The next message starts from this summary."
    }
}
