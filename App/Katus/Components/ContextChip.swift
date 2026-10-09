import SwiftUI

struct ContextChip: View {
    let item: ContextItem
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Label(item.label, systemImage: item.symbol)
                .lineLimit(1)
            Button("Don't send this", systemImage: "xmark", action: onRemove)
                .labelStyle(.iconOnly)
                .font(.caption)
                .buttonStyle(.borderless)
                .help("Don't send this")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.quaternary, in: .capsule)
        .help(item.value)
    }
}
