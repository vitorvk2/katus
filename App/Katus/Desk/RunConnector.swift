import KatusCore
import SwiftUI

/// The track from one agent to the next, in the same colors as the route line.
struct RunConnector: View {
    let from: Destination
    let to: Destination

    var body: some View {
        HStack(spacing: 0) {
            Capsule()
                .fill(LinearGradient(colors: [from.tint, to.tint], startPoint: .leading, endPoint: .trailing))
                .frame(width: 34, height: 2)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(to.tint)
        }
        .padding(.horizontal, 6)
        .padding(.top, 22)
        .accessibilityHidden(true)
    }
}
