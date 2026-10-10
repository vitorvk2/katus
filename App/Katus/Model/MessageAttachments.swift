import Foundation

/// The files sent with a message. The engine adds an "Attached: <path>" line for each, which the agent
/// reads and the timeline shows as previews instead.
enum MessageAttachments {
    static let prefix = "Attached: "

    static func split(_ text: String) -> (text: String, files: [URL]) {
        var lines = text.components(separatedBy: "\n")
        var files: [URL] = []
        while let last = lines.last, last.hasPrefix(prefix) {
            files.insert(URL(fileURLWithPath: String(last.dropFirst(prefix.count))), at: 0)
            lines.removeLast()
        }
        guard !files.isEmpty else { return (text, []) }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), files)
    }
}
