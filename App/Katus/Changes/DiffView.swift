import SwiftUI

/// A file's diff, line by line: additions and removals tinted, hunk headers dimmed.
/// Long lines scroll sideways instead of wrapping, so columns stay aligned.
struct DiffView: View {
    let file: DiffFile

    var body: some View {
        let lines = file.lines.filter { !Self.isNoise($0) }
        GeometryReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { index in
                        DiffLine(line: lines[index])
                    }
                }
                .padding(.vertical, 10)
                .frame(minWidth: proxy.size.width, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .background(.background)
    }

    /// Git's per-file headers; the file name is already in the list.
    static func isNoise(_ line: Substring) -> Bool {
        line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ")
    }
}

private struct DiffLine: View {
    let line: Substring

    var body: some View {
        Text(line.isEmpty ? " " : String(line))
            .font(Typeface.command)
            .foregroundStyle(foreground)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
    }

    /// `h` marks git's notes about the file (new file, mode change, rename).
    private var kind: Character? {
        if line.first.map({ $0.isLetter }) == true { return "h" }
        return line.first
    }

    private var foreground: Color {
        switch kind {
        case "@", "h": .secondary
        default: .primary
        }
    }

    private var background: Color {
        switch kind {
        case "+": .green.opacity(0.14)
        case "-": .red.opacity(0.14)
        case "@": .blue.opacity(0.07)
        default: .clear
        }
    }
}
