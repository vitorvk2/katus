import KatusCore
import SwiftUI

/// Color only carries meaning in Katus: each destination has its own hue, used for
/// its mark, its route line and the rail along the work it does. Everything else is system.
extension Destination {
    var displayName: String {
        switch self {
        case .local: "Local"
        case .heavy: "Local heavy"
        case .openrouter: "OpenRouter"
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Antigravity"
        case .conductor: "Conductor"
        }
    }

    var symbol: String {
        switch self {
        case .local: "cpu"
        case .heavy: "memorychip"
        case .openrouter: "network"
        case .claude: "text.word.spacing"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .agy: "magnifyingglass"
        case .conductor: "arrow.triangle.branch"
        }
    }

    var tint: Color {
        switch self {
        case .local: .adaptive(light: 0x3F7D5A, dark: 0x72C195)      // moss
        case .heavy: .adaptive(light: 0x2E6E73, dark: 0x62B6BC)      // petrol
        case .openrouter: .adaptive(light: 0x6A5FA8, dark: 0x9F95DB) // violet
        case .claude: .adaptive(light: 0xA8741A, dark: 0xE2AE52)     // ochre
        case .codex: .adaptive(light: 0x2D5FA6, dark: 0x70A0EA)      // ink blue
        case .agy: .adaptive(light: 0xA3426F, dark: 0xDE7EA9)        // rose
        case .conductor: .adaptive(light: 0x585D66, dark: 0xA9AEB7)  // graphite
        }
    }

    /// Short plain description for menus.
    var purpose: String {
        switch self {
        case .local: "Quick text work on this Mac"
        case .heavy: "Private work that needs more thought, on this Mac"
        case .openrouter: "General knowledge, free models"
        case .claude: "Writing, planning, Notion and Obsidian"
        case .codex: "Code in a repository"
        case .agy: "Web research, long documents, images"
        case .conductor: "Let Claude split the work"
        }
    }
}
