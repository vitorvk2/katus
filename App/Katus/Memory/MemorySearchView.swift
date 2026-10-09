import KatusCore
import SwiftUI

/// Searches the same memory the agents use, so you can see what they would find.
struct MemorySearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var scope: MemoryScope = .all
    @State private var hits: [MemoryHit] = []
    @State private var selection: MemoryHit.ID?
    @State private var searching = false
    @State private var error: String?
    @State private var showDetail = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search your vault, agent knowledge and earlier jobs", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Picker("Scope", selection: $scope) {
                    ForEach(MemoryScope.allCases, id: \.self) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: scope) { search() }
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(12)

            Divider()

            List(hits, selection: $selection) { hit in
                MemoryHitRow(hit: hit)
            }
            .overlay {
                if let error {
                    ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if hits.isEmpty && !query.isEmpty && !searching {
                    ContentUnavailableView.search(text: query)
                } else if hits.isEmpty {
                    ContentUnavailableView("Search the memory", systemImage: "brain",
                                           description: Text("The same search the agents run before they answer."))
                }
            }
        }
        .onChange(of: selection) { showDetail = selection != nil }
        .inspector(isPresented: $showDetail) {
            Group {
                if let hit = selectedHit {
                    MemoryEntryView(reference: hit.reference, source: hit.source)
                } else {
                    ContentUnavailableView("No result selected", systemImage: "doc.text.magnifyingglass")
                }
            }
            .inspectorColumnWidth(min: 320, ideal: 420, max: 600)
        }
    }

    private var selectedHit: MemoryHit? {
        hits.first { $0.id == selection }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searching = true
        error = nil
        Task {
            defer { searching = false }
            do {
                hits = try await model.searchMemory(text, scope: scope)
                selection = hits.first?.id
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
