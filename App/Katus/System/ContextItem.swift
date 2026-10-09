import Foundation

/// A piece of context attached to a request. Shown as a removable chip before sending.
nonisolated struct ContextItem: Identifiable, Hashable, Sendable {
    enum Kind: Sendable {
        case app
        case selection
        case url
        case files
        case folder
    }

    let id = UUID()
    let kind: Kind
    let label: String
    let value: String

    var symbol: String {
        switch kind {
        case .app: "macwindow"
        case .selection: "text.cursor"
        case .url: "link"
        case .files: "doc"
        case .folder: "folder"
        }
    }

    /// Appends the context as a tagged block the agents can tell apart from the request.
    static func compose(_ text: String, with context: [ContextItem]) -> String {
        let lines = context.compactMap { item -> String? in
            switch item.kind {
            case .app: "Frontmost app: \(item.value)"
            case .url: "Open page: \(item.value)"
            case .files: "Selected files:\n\(item.value)"
            case .folder: "Working folder: \(item.value)"
            case .selection: "Selected text:\n\(item.value)"
            }
        }
        guard !lines.isEmpty else { return text }
        return text + "\n\n<context>\n" + lines.joined(separator: "\n") + "\n</context>"
    }
}
