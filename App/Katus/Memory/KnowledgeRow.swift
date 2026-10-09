import KatusCore
import SwiftUI

struct KnowledgeRow: View {
    let entry: Knowledge
    @Environment(AppModel.self) private var model
    @State private var confirmingDelete = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title).bold()
                MarkdownView(text: entry.content, font: .callout)
                Text("Updated \(entry.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Delete", systemImage: "trash", action: askToDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Delete this knowledge")
                .confirmationDialog("Delete \"\(entry.title)\"?", isPresented: $confirmingDelete) {
                    Button("Delete", role: .destructive, action: delete)
                } message: {
                    Text("Agents will no longer find it.")
                }
        }
        .padding(.vertical, 6)
    }

    private func askToDelete() {
        confirmingDelete = true
    }

    private func delete() {
        model.forget(entry)
    }
}
