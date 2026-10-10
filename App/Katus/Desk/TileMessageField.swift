import SwiftUI

/// A line to talk to an agent at work: a correction while it runs, or a follow-up once it is done.
struct TileMessageField: View {
    let prompt: String
    let send: (String) async throws -> Void
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .onSubmit(submit)
                Button("Send", systemImage: "arrow.up.circle.fill", action: submit)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func submit() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        text = ""
        Task {
            do {
                try await send(message)
                failure = nil
            } catch {
                failure = error.localizedDescription
                text = message
            }
        }
    }
}
