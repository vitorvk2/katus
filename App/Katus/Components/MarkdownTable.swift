import SwiftUI

/// A Markdown table: a header in bold, each column aligned as the table asks, a hairline between rows.
/// Long cells wrap instead of widening the reply.
struct MarkdownTable: View {
    let table: MarkdownBlock.Table
    let font: Font

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { column in
                    cell(table.header[column], column: column).bold()
                }
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(table.rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(table.header.indices, id: \.self) { column in
                        cell(table.rows[row][column], column: column)
                    }
                }
                if row < table.rows.count - 1 {
                    Divider().gridCellUnsizedAxes(.horizontal).opacity(0.5)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
        .textSelection(.enabled)
    }

    private func cell(_ text: String, column: Int) -> some View {
        let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .leading
        return Text(MarkdownInline.attributed(text))
            .font(font)
            .multilineTextAlignment(alignment.text)
            .wraps()
            .gridColumnAlignment(alignment.horizontal)
    }
}

private extension MarkdownBlock.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
