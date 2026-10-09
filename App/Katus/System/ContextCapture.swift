import AppKit

/// Reads what the user is looking at when they summon Katus.
enum ContextCapture {
    nonisolated static let browsers: [String: String] = [
        "com.apple.Safari": "return URL of front document",
        "com.google.Chrome": "return URL of active tab of front window",
        "com.brave.Browser": "return URL of active tab of front window",
        "com.microsoft.edgemac": "return URL of active tab of front window",
        "company.thebrowser.Browser": "return URL of active tab of front window",
    ]

    /// Fast part, done synchronously before the panel takes focus.
    static func immediate(recentFolders: [String]) -> (items: [ContextItem], app: NSRunningApplication?) {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return ([], nil) }
        var items: [ContextItem] = []
        let name = app.localizedName ?? app.bundleIdentifier ?? "App"
        let title = AX.focusedWindowTitle(pid: app.processIdentifier)
        items.append(ContextItem(kind: .app, label: name, value: title.map { "\(name), window \"\($0)\"" } ?? name))
        if let selected = AX.selectedText(pid: app.processIdentifier) {
            let lines = selected.split(whereSeparator: \.isNewline).count
            let label = lines > 1 ? "\(lines) selected lines" : String(selected.prefix(40))
            items.append(ContextItem(kind: .selection, label: label, value: selected))
        }
        // IDEs and terminals show the project name in the window title.
        if let title, let folder = recentFolders.first(where: { title.contains(URL(fileURLWithPath: $0).lastPathComponent) }) {
            items.append(ContextItem(kind: .folder, label: URL(fileURLWithPath: folder).lastPathComponent, value: folder))
        }
        return (items, app)
    }

    /// Slow part (Apple Events), done after the panel is already on screen.
    @concurrent nonisolated static func deferred(bundleID: String?) async -> [ContextItem] {
        guard let bundleID else { return [] }
        if let script = browsers[bundleID] {
            guard let url = runAppleScript("tell application id \"\(bundleID)\" to \(script)"),
                  !url.isEmpty, url != "missing value" else { return [] }
            let host = URL(string: url)?.host() ?? url
            return [ContextItem(kind: .url, label: host, value: url)]
        }
        if bundleID == "com.apple.finder" {
            let script = """
            tell application "Finder"
                set picked to selection as alias list
                if picked is {} then return POSIX path of (insertion location as alias)
                set out to ""
                repeat with f in picked
                    set out to out & POSIX path of f & linefeed
                end repeat
                return out
            end tell
            """
            guard let output = runAppleScript(script) else { return [] }
            let paths = output.split(whereSeparator: \.isNewline).map(String.init)
            if paths.count == 1, paths[0].hasSuffix("/") {
                return [ContextItem(kind: .folder, label: URL(fileURLWithPath: paths[0]).lastPathComponent, value: paths[0])]
            }
            guard !paths.isEmpty else { return [] }
            let label = paths.count == 1 ? URL(fileURLWithPath: paths[0]).lastPathComponent : "\(paths.count) files"
            var items = [ContextItem(kind: .files, label: label, value: paths.joined(separator: "\n"))]
            let parent = URL(fileURLWithPath: paths[0]).deletingLastPathComponent().path
            items.append(ContextItem(kind: .folder, label: URL(fileURLWithPath: parent).lastPathComponent, value: parent))
            return items
        }
        return []
    }

    nonisolated private static func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}
