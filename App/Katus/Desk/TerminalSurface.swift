import AppKit
import SwiftTerm

/// SwiftTerm's view set up the same way for every tile.
enum TerminalSurface {
    static func make() -> TerminalView {
        // Menlo, not SF Mono: SwiftTerm puts each glyph in its own cell, and SF Mono draws accented
        // letters as a base glyph plus a mark, so "á" would show as "a".
        let font = NSFont(name: "Menlo", size: 12) ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let view = TerminalView(frame: .zero, font: font)
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .controlAccentColor
        view.optionAsMetaKey = true
        // SwiftTerm draws a legacy scroller whose track never hides; tiles scroll with the trackpad instead.
        for case let scroller as NSScroller in view.subviews { scroller.isHidden = true }
        return view
    }
}
