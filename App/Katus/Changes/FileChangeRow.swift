import KatusCore
import SwiftUI

struct FileChangeRow: View {
    let file: FileChange

    var body: some View {
        HStack(spacing: 8) {
            Text(file.path)
                .lineLimit(1)
                .truncationMode(.head)
                .help(file.path)
            Spacer(minLength: 4)
            if let added = file.added, let removed = file.removed {
                Text("+\(added)").foregroundStyle(.green)
                Text("−\(removed)").foregroundStyle(.red)
            } else {
                Text("binary").foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospacedDigit())
    }
}
