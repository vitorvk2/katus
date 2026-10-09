import SwiftUI

/// Type roles. All of them follow Dynamic Type.
enum Typeface {
    /// Agent replies are reading material, so they are set in New York.
    static let prose = Font.system(.body, design: .serif)
    /// Only real commands and paths are monospaced.
    static let command = Font.system(.callout, design: .monospaced)
    static let panelInput = Font.title2
    /// Destination names are the one place with a custom weight: they are the app's identity marks.
    static let mark = Font.system(.callout, design: .rounded).weight(.semibold)
}
