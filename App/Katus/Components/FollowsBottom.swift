import SwiftUI

/// Keeps a scroll view at its bottom while its content grows, the way a chat follows a reply being
/// written. Someone who scrolls up to read is left there; scrolling back to the bottom picks it up again.
///
/// The content must have exact heights (a plain stack, not a lazy one): a lazy stack estimates the
/// rows it has not drawn, and holding it at the bottom makes it measure, move and measure again.
struct FollowsBottom: ViewModifier {
    /// How close to the bottom still counts as being there.
    static let slack: CGFloat = 60

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var tracker = Tracker()

    /// What the modifier knows between layout passes. A class, so changing it never redraws anything.
    private final class Tracker {
        var following = true
        var jumpScheduled = false
    }

    private struct Extent: Equatable {
        var contentHeight: CGFloat
        var offset: CGFloat
        var distanceToBottom: CGFloat
    }

    /// The visible rect includes the insets (the composer over the bottom), and so does the bottom.
    private static func extent(_ geometry: ScrollGeometry) -> Extent {
        Extent(contentHeight: geometry.contentSize.height, offset: geometry.contentOffset.y,
               distanceToBottom: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY)
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self, of: Self.extent) { old, new in
                // Growing content never moves the view up, and neither does a jump to the bottom: a move up
                // is the user's. Any other move decides by where it left the view.
                if new.offset < old.offset - 0.5 || new.contentHeight == old.contentHeight {
                    tracker.following = new.distanceToBottom <= Self.slack
                }
                if tracker.following, new.contentHeight > old.contentHeight, new.distanceToBottom > 1 { scheduleJump() }
            }
    }

    /// Jumps on the next turn of the main loop, once however many changes asked for it: never from
    /// inside the layout pass that reported the change.
    private func scheduleJump() {
        guard !tracker.jumpScheduled else { return }
        tracker.jumpScheduled = true
        Task { @MainActor in
            tracker.jumpScheduled = false
            guard tracker.following else { return }
            position.scrollTo(edge: .bottom)
        }
    }
}

extension View {
    func followsBottom() -> some View {
        modifier(FollowsBottom())
    }
}
