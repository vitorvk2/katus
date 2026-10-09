import KatusCore
import SwiftUI

/// The signature element: a track drawn from the request to the agent that got it.
/// It extends once when the decision arrives and stays still afterwards.
struct RouteLine: View {
    let destination: Destination
    let caption: String
    var animate = false

    @State private var progress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .strokeBorder(.secondary, lineWidth: 1.5)
                .frame(width: 7, height: 7)
            Capsule()
                .fill(LinearGradient(colors: [.secondary.opacity(0.35), destination.tint],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 56, height: 2)
                .scaleEffect(x: progress, anchor: .leading)
            DestinationMark(destination: destination)
                .opacity(progress)
            Text(caption)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sent to \(destination.displayName). \(caption)")
        .onAppear(perform: reveal)
    }

    private func reveal() {
        guard animate, !reduceMotion else {
            progress = 1
            return
        }
        withAnimation(.easeOut(duration: 0.45)) { progress = 1 }
    }
}
