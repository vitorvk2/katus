import SwiftUI

/// The chrome every Desk tile shares: a header line, the content, and a border that lights up
/// in the agent's color while it works or waits for the user.
struct TileFrame<Header: View, Content: View>: View {
    let tint: Color
    let active: Bool
    let waiting: Bool
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) { header }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            content
        }
        .background(.background, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(waiting ? Color.orange : (active ? tint : Color.secondary.opacity(0.25)),
                              lineWidth: waiting || active ? 1.5 : 1)
        }
    }
}
