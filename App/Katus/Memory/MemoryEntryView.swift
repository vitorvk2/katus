import KatusCore
import SwiftUI

/// The full text behind a search result, with a way to open it where it lives.
struct MemoryEntryView: View {
    let reference: String
    let source: MemorySource
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var text: String?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(source.label, systemImage: source.symbol)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let text {
                    MarkdownView(text: MarkdownChunker.body(of: text))
                } else if let error {
                    Text(error).foregroundStyle(.orange)
                } else {
                    ProgressView()
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar {
            if obsidianURL != nil {
                Button("Open in Obsidian", systemImage: "arrow.up.forward.app", action: openInObsidian)
            }
            if jobID != nil {
                Button("Open job", systemImage: "arrow.right.circle", action: openJob)
            }
        }
        .task(id: reference) { await load() }
    }

    private func openInObsidian() {
        if let obsidianURL { openURL(obsidianURL) }
    }

    private func openJob() {
        if let jobID { model.selection = .job(jobID) }
    }

    private func load() async {
        text = nil
        error = nil
        do {
            text = try await model.readMemory(reference)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var jobID: String? {
        source == .job ? String(reference.dropFirst("job/".count)) : nil
    }

    /// `obsidian://open?vault=Notes&file=memoria/Perfil`
    private var obsidianURL: URL? {
        guard source == .vault, let slash = reference.firstIndex(of: "/") else { return nil }
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "vault", value: String(reference[..<slash])),
            URLQueryItem(name: "file", value: String(reference[reference.index(after: slash)...]).replacing(".md", with: "")),
        ]
        return components.url
    }
}
