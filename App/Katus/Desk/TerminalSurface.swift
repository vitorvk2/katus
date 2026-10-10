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
        return view
    }
}
