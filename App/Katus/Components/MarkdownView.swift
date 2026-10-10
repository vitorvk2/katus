import SwiftUI

/// Block-level Markdown for agent replies: SwiftUI's own Markdown support is inline only.
struct MarkdownView: View {
    let text: String
    var font: Font = Typeface.prose

    var body: some View {
        MarkdownBlocks(blocks: MarkdownBlock.blocks(of: text), font: font)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Blocks one under another, as a reply or the inside of a quote.
struct MarkdownBlocks: View {
    let blocks: [MarkdownBlock]
    let font: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Blocks are rebuilt from the text on every change, so their position is their identity.
            ForEach(blocks.enumerated(), id: \.offset) { _, block in
                MarkdownBlockView(block: block, font: font)
            }
        }
    }
}
