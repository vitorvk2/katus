import SwiftUI

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let font: Font

    var body: some View {
        switch block {
        case .heading(let level, let content):
            Text(Self.inline(content))
                .font(.system(level <= 1 ? .title2 : (level == 2 ? .title3 : .headline), design: .serif))
                .bold()
                .padding(.top, 4)
        case .paragraph(let content):
            Text(Self.inline(content)).font(font).lineSpacing(3)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items.enumerated(), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(font)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 16, alignment: .trailing)
                        Text(Self.inline(item.text)).font(font).lineSpacing(3)
                    }
                    .padding(.leading, CGFloat(item.level) * 20)
                }
            }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(Typeface.command)
                    .padding(10)
            }
            .scrollIndicators(.hidden)
            .background(.quaternary, in: .rect(cornerRadius: 8))
        case .quote(let content):
            HStack(spacing: 10) {
                Rectangle().fill(.tertiary).frame(width: 3)
                Text(Self.inline(content)).font(font).foregroundStyle(.secondary)
            }
        case .rule:
            Divider()
        }
    }

    static func inline(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }
}
