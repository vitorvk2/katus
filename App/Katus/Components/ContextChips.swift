import SwiftUI

/// Context attached to a request, each removable before sending.
struct ContextChips: View {
    @Binding var items: [ContextItem]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    ContextChip(item: item) { remove(item) }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func remove(_ item: ContextItem) {
        items.removeAll { $0.id == item.id }
    }
}
