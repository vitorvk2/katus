import SwiftUI

/// A reply as it streams. The paragraphs already finished no longer change, so their parse is kept;
/// only the one being written is parsed again as tokens arrive.
struct StreamingMarkdown: View {
    let text: String
    var font: Font = Typeface.prose

    var body: some View {
        let cut = MarkdownBlock.settledEnd(of: text)
        VStack(alignment: .leading, spacing: 10) {
            if cut > text.startIndex {
                MarkdownView(text: String(text[..<cut]), font: font)
            }
            if cut < text.endIndex {
                MarkdownView(text: String(text[cut...]), font: font)
            }
        }
    }
}
