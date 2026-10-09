import KatusCore
import SwiftUI

struct MemoryHitRow: View {
    let hit: MemoryHit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: hit.source.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(hit.source.label)
                Text(hit.title).bold().lineLimit(1)
                if !hit.heading.isEmpty && hit.heading != hit.title {
                    Text(hit.heading).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Text(hit.snippet.replacing("\n", with: " "))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 3)
    }
}
