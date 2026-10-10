import KatusCore
import SwiftUI

/// What the agents can remember: your vault, what they learned, earlier jobs,
/// and the memories waiting for your decision.
struct MemoryView: View {
    @Environment(AppModel.self) private var model
    @State private var section: MemorySection = .search

    var body: some View {
        VStack(spacing: 0) {
            switch section {
            case .search: MemorySearchView()
            case .review: ProposalList()
            case .knowledge: KnowledgeList()
            }
        }
        .navigationTitle("Memory")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Section", selection: $section) {
                    ForEach(MemorySection.allCases, id: \.self) { section in
                        Text(section.title).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        .task { await model.refresh(.memory) }
    }

    private var subtitle: String {
        let pending = model.proposals.count
        return pending == 0 ? "Nothing to review" : "\(pending) to review"
    }
}
