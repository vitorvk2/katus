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
                .wraps()
                .padding(.top, 4)
        case .paragraph(let content):
            Text(Self.inline(content)).font(font).lineSpacing(3).wraps()
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items.enumerated(), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(for: item)
                            .frame(minWidth: 16, alignment: .trailing)
                        Text(Self.inline(item.text))
                            .font(font)
                            .lineSpacing(3)
                            .strikethrough(item.task == true, color: .secondary)
                            .foregroundStyle(item.task == true ? .secondary : .primary)
                            .wraps()
                    }
                    .padding(.leading, CGFloat(item.level) * 20)
                }
            }
        case .code(let code, let language):
            ScrollView(.horizontal) {
                Text(code)
                    .font(Typeface.command)
                    .textSelection(.enabled)
                    .padding(10)
                    .padding(.top, language == nil ? 0 : 6)
            }
            .scrollIndicators(.hidden)
            // Long lines scroll sideways; every line of the code is always shown.
            .wraps()
            .background(.quaternary, in: .rect(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if let language {
                    Text(language).font(.caption2).foregroundStyle(.tertiary).padding(.horizontal, 8).padding(.top, 5)
                }
            }
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                Rectangle().fill(.tertiary).frame(width: 3)
                // A quote holds blocks of its own; the type erasure keeps the view from containing itself.
                AnyView(MarkdownBlocks(blocks: blocks, font: font))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .table(let table):
            MarkdownTable(table: table, font: font)
        case .math(let latex):
            Text(MathText.readable(latex))
                .font(.system(.title3, design: .serif))
                .italic()
                .multilineTextAlignment(.center)
                .wraps()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        case .rule:
            Divider()
        }
    }

    @ViewBuilder
    private func marker(for item: MarkdownBlock.ListItem) -> some View {
        if let done = item.task {
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(font)
                .foregroundStyle(done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityLabel(done ? "Done" : "To do")
        } else {
            // Nested bullets change shape, as in most editors.
            Text(item.marker == "•" ? ["•", "◦", "▪", "▫"][min(item.level, 3)] : item.marker)
                .font(font)
                .foregroundStyle(.secondary)
        }
    }

    static func inline(_ source: String) -> AttributedString {
        MarkdownInline.attributed(source)
    }
}

extension View {
    /// Text that takes all the lines it needs. In a stack laid out at its ideal height, text next
    /// to other views (a list marker) can otherwise be offered a single line and get cut with an ellipsis.
    func wraps() -> some View {
        fixedSize(horizontal: false, vertical: true)
    }
}
