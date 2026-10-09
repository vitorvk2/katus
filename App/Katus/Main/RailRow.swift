import KatusCore
import SwiftUI

/// A timeline row that sits on a destination's rail when it belongs to that agent's work.
struct RailRow<Content: View>: View {
    let rail: Destination?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.railGap) {
            Rail(destination: rail)
            content
                .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
