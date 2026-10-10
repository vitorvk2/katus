import SwiftUI

/// Block-level Markdown for agent replies: SwiftUI's own Markdown support is inline only.
struct MarkdownView: View {
    let text: String
    var font: Font = Typeface.prose

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Blocks are rebuilt from the text on every change, so their position is their identity.
            ForEach(MarkdownBlock.blocks(of: text).enumerated(), id: \.offset) { _, block in
                MarkdownBlockView(block: block, font: font)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
