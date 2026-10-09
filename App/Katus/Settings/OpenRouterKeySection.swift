import SwiftUI

/// The OpenRouter key is handed to the engine, which keeps it in a file only you can read.
/// The app never shows it again, only its last characters.
struct OpenRouterKeySection: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Section {
            if let hint = model.settings?.openRouterKeyHint {
                LabeledContent("Saved key", value: hint)
            }
            SecureField("API key", text: $draft, prompt: Text("sk-or-v1-…"))
                .onSubmit(save)
            HStack {
                Button("Save key", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                if model.settings?.openRouterKeyHint != nil {
                    Button("Remove key", role: .destructive, action: remove)
                        .disabled(saving)
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("OpenRouter")
        } footer: {
            HStack(spacing: 4) {
                Text("Used for general questions on free models, never for personal data.")
                Link("Get a key", destination: URL(string: "https://openrouter.ai/settings/keys")!)
            }
        }
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        apply(key)
    }

    private func remove() {
        apply("")
    }

    private func apply(_ key: String) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.setOpenRouterKey(key)
                draft = ""
            } catch {
                self.error = "Could not save the key: \(error.localizedDescription)"
            }
        }
    }
}
