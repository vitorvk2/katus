import AppKit
import SwiftTerm

/// SwiftTerm's view set up the same way for every tile.
enum TerminalSurface {
    static func make() -> TerminalView {
        let view = TerminalView(frame: .zero, font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .controlAccentColor
        view.optionAsMetaKey = true
        // SwiftTerm draws a legacy scroller whose track never hides; tiles scroll with the trackpad instead.
        for case let scroller as NSScroller in view.subviews { scroller.isHidden = true }
        return view
    }
}
