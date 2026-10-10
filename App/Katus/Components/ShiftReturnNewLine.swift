import AppKit
import SwiftUI

extension View {
    /// Shift-Return starts a new line where the cursor is, while Return still sends. The field's own
    /// editor inserts it, as it does for Option-Return, so the cursor and undo stay right.
    func newLineOnShiftReturn() -> some View {
        onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.shift) else { return .ignored }
            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
            return .handled
        }
    }
}
