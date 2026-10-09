import KatusCore
import SwiftUI

/// Vertical rail in the destination's color, drawn along the work an agent did.
struct Rail: View {
    let destination: Destination?

    var body: some View {
        Rectangle()
            .fill(destination?.tint.opacity(0.55) ?? .clear)
            .frame(width: 2)
            .accessibilityHidden(true)
    }
}
