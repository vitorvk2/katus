import Foundation

/// One file's part of a unified diff.
struct DiffFile: Identifiable, Equatable {
    let path: String
    let lines: [Substring]

    var id: String { path }

    /// Splits `git diff` output at each `diff --git` header.
    static func split(_ diff: String) -> [DiffFile] {
        var files: [DiffFile] = []
        var path: String?
        var lines: [Substring] = []
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if let path { files.append(DiffFile(path: path, lines: lines)) }
                path = line.components(separatedBy: " b/").last ?? String(line)
                lines = []
            } else if path != nil {
                lines.append(line)
            }
        }
        if let path { files.append(DiffFile(path: path, lines: lines)) }
        return files
    }
}
