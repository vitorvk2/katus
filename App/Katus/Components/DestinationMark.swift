import KatusCore
import SwiftUI

/// The destination's name and symbol, in its own color.
struct DestinationMark: View {
    let destination: Destination

    var body: some View {
        Label(destination.displayName, systemImage: destination.symbol)
            .font(Typeface.mark)
            .foregroundStyle(destination.tint)
    }
}
