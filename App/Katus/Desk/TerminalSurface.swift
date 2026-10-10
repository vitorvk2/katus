import AppKit
import SwiftTerm

/// SwiftTerm's view set up the same way for every tile.
enum TerminalSurface {
    // Menlo, not SF Mono: SwiftTerm puts each glyph in its own cell, and SF Mono draws accented
    // letters as a base glyph plus a mark, so "á" would show as "a".
    static let font = NSFont(name: "Menlo", size: 12) ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    /// One character cell, the way SwiftTerm measures it, for sizing terminals before their view exists.
    static let cellSize: CGSize = {
        let width = ("W" as NSString).size(withAttributes: [.font: font]).width
        let height = ceil(font.ascender - font.descender + font.leading)
        return CGSize(width: max(1, width), height: max(1, height))
    }()

    static func make() -> TerminalView {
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
