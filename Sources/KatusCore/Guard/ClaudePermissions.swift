import Darwin
import Foundation

/// A permission rule as Claude Code writes it in its settings: `Bash(npm run test:*)`, `Edit(src/**)`,
/// `Read(~/.ssh/**)`, `WebFetch(domain:example.com)`, `mcp__notion`.
struct PermissionRule: Sendable, Equatable {
    let text: String
    let tool: String
    let pattern: String?
    /// The folder the rule's relative paths start from: the project its settings file belongs to.
    let base: String

    init?(_ text: String, base: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        self.text = trimmed
        self.base = base
        if let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") {
            tool = String(trimmed[..<open])
            pattern = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
        } else {
            tool = trimmed
            pattern = nil
        }
    }

    /// A rule for a whole tool (`Bash`, `Edit`), which says nothing about what in particular is allowed.
    var isBlanket: Bool {
        pattern == nil && !tool.hasPrefix("mcp__")
    }

    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit"]

    /// Whether the rule speaks about this one part of a call: a command for shells, a path for files.
    func matches(tool callTool: String, command: String? = nil, path: String? = nil, url: String? = nil) -> Bool {
        switch tool {
        case "Bash":
            guard InstantRules.shellTools.contains(callTool), let command else { return false }
            guard let pattern else { return true }
            return Self.commandMatches(pattern, command)
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            // An edit rule covers every tool that changes files.
            guard Self.editTools.contains(callTool), let path else { return false }
            guard let pattern else { return true }
            return Self.pathMatches(pattern, path, base: base)
        case "Read":
            guard ["Read", "Grep", "Glob", "LS", "NotebookRead"].contains(callTool), let path else { return false }
            guard let pattern else { return true }
            return Self.pathMatches(pattern, path, base: base)
        case "WebFetch":
            guard callTool == "WebFetch" else { return false }
            guard let pattern else { return true }
            guard pattern.hasPrefix("domain:"), let host = url.flatMap({ URL(string: $0)?.host() }) else { return false }
            let domain = String(pattern.dropFirst(7))
            return host == domain || host.hasSuffix("." + domain)
        default:
            // MCP: `mcp__server` covers its tools, `mcp__server__tool` one of them, `*` a glob.
            guard tool.hasPrefix("mcp__") else { return tool == callTool && pattern == nil }
            if tool.contains("*") { return fnmatch(tool, callTool, 0) == 0 }
            return callTool == tool || callTool.hasPrefix(tool + "__")
        }
    }

    /// `npm run test:*` is a prefix, `git *` a glob, anything else the whole command.
    static func commandMatches(_ pattern: String, _ command: String) -> Bool {
        let command = command.trimmingCharacters(in: .whitespaces)
        if pattern.hasSuffix(":*") {
            // A plain prefix, as Claude Code reads it: `curl -s http://localhost:*` covers any port.
            return command.hasPrefix(String(pattern.dropLast(2)))
        }
        if pattern.contains("*") { return fnmatch(pattern, command, 0) == 0 }
        return command == pattern
    }

    /// `//abs/**` is absolute, `~/x/**` from home, anything else from the project's folder.
    /// `**` and `*` both cross folders here.
    static func pathMatches(_ pattern: String, _ path: String, base: String) -> Bool {
        let rooted: String = if pattern.hasPrefix("//") {
            String(pattern.dropFirst())
        } else if pattern.hasPrefix("~/") {
            Paths.home.path + pattern.dropFirst()
        } else {
            base + "/" + pattern.drop { $0 == "/" }
        }
        let glob = rooted.replacingOccurrences(of: "**", with: "*")
        let expanded = (path as NSString).expandingTildeInPath
        let target = InstantRules.canonical(expanded.hasPrefix("/") ? expanded : base + "/" + expanded)
        return fnmatch(InstantRules.canonical(glob), target, 0) == 0 || target == InstantRules.canonical(rooted.replacingOccurrences(of: "/**", with: ""))
    }
}

/// What Claude Code's settings already say about a folder (`.claude/settings.json` and
/// `settings.local.json`). Agents run without their own permission prompts, so Katus applies the
/// rules itself: what they allow is not asked again, and what they deny or ask about is asked.
/// The user's global settings count only for their specific rules and their denials: a global
/// "allow Bash" would leave nothing for the guard to look at.
public struct ClaudePermissions: Sendable, Equatable {
    var allow: [PermissionRule] = []
    /// `ask` and `deny` rules: Katus never refuses on its own, so both mean asking the user.
    var ask: [PermissionRule] = []

    public init() {}

    /// The project's settings (the folder and its repository root) and the user's global ones.
    public static func load(folder: String?, global: URL = Paths.home.appending(path: ".claude/settings.json")) -> ClaudePermissions {
        var permissions = ClaudePermissions()
        if let folder {
            var roots = [folder]
            if let repo = Paths.gitRoot(of: URL(fileURLWithPath: folder))?.path, repo != folder { roots.append(repo) }
            for root in roots {
                for name in ["settings.json", "settings.local.json"] {
                    permissions.read(URL(fileURLWithPath: root).appending(path: ".claude/\(name)"), base: root, global: false)
                }
            }
        }
        permissions.read(global, base: Paths.home.path, global: true)
        return permissions
    }

    private mutating func read(_ file: URL, base: String, global: Bool) {
        guard let data = try? Data(contentsOf: file), let json = JSONValue.parse(data),
              let rules = json["permissions"] else { return }
        func list(_ key: String) -> [PermissionRule] {
            (rules[key]?.array ?? []).compactMap { $0.string.flatMap { PermissionRule($0, base: base) } }
        }
        allow += list("allow").filter { !global || !$0.isBlanket }
        ask += list("ask") + list("deny")
    }

    var isEmpty: Bool { allow.isEmpty && ask.isEmpty }

    /// The rule that says to ask before this call, if any.
    func asking(_ call: ToolCall, workdir: String) -> PermissionRule? {
        let parts = Self.parts(of: call)
        return ask.first { rule in parts.contains { rule.matches(tool: call.tool, command: $0.command, path: $0.path, url: $0.url) } }
    }

    /// Whether the rules allow every part of the call. A command line is covered when each command in it
    /// is allowed by a rule or only reads, and it writes nowhere outside the job's folder.
    func allows(_ call: ToolCall, workdir: String) -> Bool {
        guard !allow.isEmpty else { return false }
        if InstantRules.shellTools.contains(call.tool), let command = call.input["command"]?.string {
            guard let segments = InstantRules.commands(command) else {
                return allow.contains { $0.matches(tool: call.tool, command: command) }
            }
            return segments.allSatisfy { segment in
                let text = segment.words.joined(separator: " ")
                let covered = InstantRules.isReadOnlySegment(segment) || allow.contains { $0.matches(tool: call.tool, command: text) }
                return covered && segment.redirects.allSatisfy { $0 == "/dev/null" || InstantRules.isInside($0, workdir: workdir) }
            }
        }
        let parts = Self.parts(of: call)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { part in allow.contains { $0.matches(tool: call.tool, command: part.command, path: part.path, url: part.url) } }
    }

    /// The pieces of a call the rules look at: each command, each path, the address.
    private static func parts(of call: ToolCall) -> [(command: String?, path: String?, url: String?)] {
        if InstantRules.shellTools.contains(call.tool), let command = call.input["command"]?.string {
            let segments = InstantRules.commands(command)?.map { $0.words.joined(separator: " ") } ?? [command]
            return segments.map { ($0, nil, nil) }
        }
        var paths = call.input["paths"]?.array?.compactMap(\.string) ?? []
        for key in ["file_path", "notebook_path", "path"] {
            if let path = call.input[key]?.string { paths.append(path) }
        }
        if let url = call.input["url"]?.string { return [(nil, nil, url)] }
        if paths.isEmpty { return [(nil, nil, nil)] }
        return paths.map { (nil, $0, nil) }
    }
}
