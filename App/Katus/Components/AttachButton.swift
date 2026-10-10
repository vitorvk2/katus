import SwiftUI

/// Opens the file picker; the files chosen join the message's attachments.
struct AttachButton: View {
    @Binding var attachments: [URL]
    @State private var choosing = false

    var body: some View {
        Button("Attach Files", systemImage: "plus.circle.fill") { choosing = true }
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
            .help("Attach files (or drop them here, or paste with ⌘V)")
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard let urls = try? result.get() else { return }
                attachments.append(contentsOf: urls.filter { !attachments.contains($0) })
            }
    }
}
