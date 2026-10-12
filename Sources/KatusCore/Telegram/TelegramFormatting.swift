import Foundation
import JavaScriptCore

struct TelegramFormattedText: Sendable {
    var text: String
    var html: String?
}

enum TelegramFormatting {
    private static let scripts: [String]? = try? ["marked", "telegram-format"].map {
        guard let url = Bundle.module.url(forResource: $0, withExtension: "js", subdirectory: "Scripts") else {
            throw KatusError("Telegram formatting script is missing.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Each call gets an isolated JS VM with no filesystem, network or shell bindings. Markdown is
    /// passed as data, never evaluated. No Node/Python installation or model call is needed.
    static func chunks(_ markdown: String, limit: Int = 4000) -> [TelegramFormattedText] {
        let limit = max(2, min(4000, limit))
        if let scripts, let context = JSContext() {
            for script in scripts { context.evaluateScript(script) }
            if context.exception == nil,
               let result = context.objectForKeyedSubscript("telegramFormat")?.call(withArguments: [markdown, limit]),
               context.exception == nil, let rows = result.toArray() as? [[String: String]],
               rows.allSatisfy({ $0["text"] != nil && $0["html"] != nil && $0["text"]!.utf16.count <= limit }) {
                return rows.map { TelegramFormattedText(text: $0["text"]!, html: $0["html"]!) }
            }
        }
        Log.warn("Telegram formatter unavailable; delivering plain text.")
        return TelegramText.chunks(markdown, limit: limit).map { TelegramFormattedText(text: $0, html: nil) }
    }
}

public enum RuntimeResources {
    /// SwiftPM resources must travel with the standalone CLI, as they already do with the app.
    public static func install(beside executable: URL) throws {
        let source = Bundle.module.bundleURL.resolvingSymlinksInPath()
        let target = executable.deletingLastPathComponent().appending(path: source.lastPathComponent)
        guard source != target.resolvingSymlinksInPath() else { return }
        let fm = FileManager.default
        let temporary = target.deletingLastPathComponent().appending(path: ".katus-resources-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: source, to: temporary)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: target)
        }
    }
}
