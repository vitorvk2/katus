import Foundation

/// Calls the guard can let through without asking a model: reading, editing inside the job's
/// folder, and the commands of everyday coding (builds, tests, local git). Anything it does not
/// recognize is left to the model, so these lists only ever need to say what is safe.
enum InstantRules {
    // MARK: Tools

    static let readOnlyTools: Set<String> = [
        "Read", "Grep", "Glob", "LS", "WebSearch", "WebFetch", "TodoWrite", "Task", "Skill", "ToolSearch",
        "NotebookRead", "BashOutput", "web",
    ]
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit"]
    static let shellTools: Set<String> = ["Bash", "shell"]

    /// Verbs that only read, at the start of an MCP tool's name (`notion-search`, `get_issue`).
    static let readVerbs = ["get", "list", "search", "read", "query", "retrieve", "fetch", "find", "view", "describe", "show", "lookup"]

    static func isReadOnly(_ call: ToolCall) -> Bool {
        if readOnlyTools.contains(call.tool) || call.tool.hasPrefix("mcp__katus__") { return true }
        if call.tool.hasPrefix("mcp__") {
            let name = (call.tool.components(separatedBy: "__").last ?? "").lowercased()
            return readVerbs.contains { name.hasPrefix($0) || name.contains("-" + $0) || name.contains("_" + $0) }
        }
        guard shellTools.contains(call.tool), let command = call.input["command"]?.string else { return false }
        guard let segments = Shell.segments(command) else { return false }
        return segments.allSatisfy { isReadOnlySegment($0) && $0.redirects.allSatisfy { $0 == "/dev/null" } }
    }

    static func isEditInside(_ call: ToolCall, workdir: String) -> Bool {
        guard editTools.contains(call.tool) else { return false }
        var paths = call.input["paths"]?.array?.compactMap(\.string) ?? []
        for key in ["file_path", "notebook_path", "path"] {
            if let path = call.input[key]?.string { paths.append(path) }
        }
        return !paths.isEmpty && paths.allSatisfy { isInside($0, workdir: workdir) }
    }

    static func isRoutineCommand(_ call: ToolCall, workdir: String) -> Bool {
        guard shellTools.contains(call.tool), let command = call.input["command"]?.string,
              let segments = Shell.segments(command) else { return false }
        return segments.allSatisfy { segment in
            (isReadOnlySegment(segment) || isRoutineSegment(segment, workdir: workdir))
                && segment.redirects.allSatisfy { $0 == "/dev/null" || isInside($0, workdir: workdir) }
        }
    }

    // MARK: Commands

    static let readOnlyPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "less", "more", "grep", "egrep", "rg", "ag", "fd", "wc", "echo", "printf", "pwd",
        "which", "whereis", "type", "file", "stat", "du", "df", "tree", "diff", "cmp", "sort", "uniq", "cut", "tr",
        "jq", "yq", "date", "uname", "whoami", "id", "realpath", "dirname", "basename", "true", "false", "test", "[",
        "cd", "nl", "column", "xxd", "hexdump", "md5", "shasum", "sha256sum", "otool", "nm", "plutil", "sw_vers", "env",
    ]
    static let readOnlyGit: Set<String> = [
        "status", "diff", "log", "show", "rev-parse", "ls-files", "blame", "describe", "shortlog", "grep", "reflog",
        "rev-list", "cat-file", "ls-tree", "merge-base", "name-rev", "whatchanged",
    ]

    static func isReadOnlySegment(_ segment: Shell.Segment) -> Bool {
        guard let program = segment.program else { return true }
        let args = segment.arguments
        switch program {
        case "find":
            return !args.contains { ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint"].contains($0) }
        case "sed":
            return !args.contains { $0 == "-i" || $0.hasPrefix("-i") || $0 == "--in-place" }
        case "git":
            guard let sub = args.first(where: { !$0.hasPrefix("-") }) else { return true }
            if readOnlyGit.contains(sub) { return true }
            if sub == "branch" || sub == "tag" || sub == "remote" || sub == "stash" || sub == "config" || sub == "worktree" {
                let rest = Array(args.drop { $0 != sub }.dropFirst())
                switch sub {
                case "config": return rest.contains { $0 == "--get" || $0 == "--list" || $0 == "-l" || $0 == "--get-all" }
                case "stash", "worktree": return rest.first == "list"
                case "remote": return rest.isEmpty || rest == ["-v"]
                default: return rest.isEmpty || rest.allSatisfy { ["-a", "-r", "-l", "--list", "-v", "-vv", "--all"].contains($0) }
                }
            }
            return false
        case "gh":
            return args.contains { ["view", "list", "status", "diff", "checks", "search"].contains($0) }
        case "curl", "wget":
            // Plain downloads to stdout only read; anything that sends data or writes files does not.
            return !args.contains { ["-d", "--data", "--data-raw", "--data-binary", "-F", "--form", "-T", "--upload-file",
                                     "-X", "--request", "-o", "--output", "-O", "--remote-name"].contains($0) || $0.hasPrefix("-X") }
        default:
            return readOnlyPrograms.contains(program)
        }
    }

    /// Build and test tools, minus the subcommands that publish or reach accounts.
    static let buildPrograms: Set<String> = [
        "swift", "xcodebuild", "xcrun", "make", "cmake", "ninja", "go", "cargo", "npm", "pnpm", "yarn", "bun",
        "pip", "pip3", "uv", "poetry", "pytest", "ruff", "black", "mypy", "tsc", "eslint", "prettier",
        "jest", "vitest", "gradle", "./gradlew", "mvn", "dotnet", "bundle", "rake", "rspec", "composer",
        "xcodegen", "swiftlint", "swiftformat", "golangci-lint", "gofmt", "rustfmt", "clippy-driver",
    ]
    /// Interpreters run whatever script they are given, so only their tool modules count as routine.
    static let interpreters: Set<String> = ["python", "python3", "node", "ruby", "php", "deno", "perl"]
    static let toolModules: Set<String> = ["pytest", "unittest", "pip", "venv", "mypy", "ruff", "black", "compileall", "doctest"]
    /// Words that turn an otherwise routine command into something to look at (`npm run deploy`, `make release`).
    static let sensitiveWords = ["deploy", "release", "publish", "prod", "upload", "send", "email", "mail", "notify",
                                 "invoice", "payment", "charge", "migrate", "drop", "secret", "token"]
    static let publishingSubcommands: Set<String> = [
        "publish", "unpublish", "deploy", "login", "logout", "adduser", "owner", "yank", "push", "release", "upload", "token",
    ]
    static let localGit: Set<String> = [
        "add", "commit", "checkout", "switch", "restore", "reset", "stash", "merge", "rebase", "cherry-pick", "branch", "tag",
        "clean", "fetch", "pull", "init", "mv", "rm", "apply", "am", "revert", "worktree", "submodule", "bisect", "notes",
    ]
    static let fileCommands: Set<String> = ["mkdir", "touch", "cp", "mv", "rm", "ln", "chmod", "rmdir", "unzip", "tar"]

    static func isRoutineSegment(_ segment: Shell.Segment, workdir: String) -> Bool {
        guard let program = segment.program else { return true }
        let args = segment.arguments
        let lowered = args.map { $0.lowercased() }
        if lowered.contains(where: { arg in sensitiveWords.contains { arg.contains($0) } }) { return false }
        if buildPrograms.contains(program) {
            return !args.contains { publishingSubcommands.contains($0) }
        }
        if interpreters.contains(program) {
            guard let first = args.first else { return true }
            if first == "--version" || first == "-V" { return true }
            return first == "-m" && args.count > 1 && toolModules.contains(args[1])
        }
        if program == "git" {
            guard let sub = args.first(where: { !$0.hasPrefix("-") }) else { return true }
            return localGit.contains(sub)
        }
        if fileCommands.contains(program) {
            let operands = args.filter { !$0.hasPrefix("-") }
            return !operands.isEmpty && operands.allSatisfy { isInside($0, workdir: workdir) }
        }
        return ["export", "set", "unset", "source", ".", "sleep", "wait"].contains(program)
    }

    // MARK: Always asked

    /// Programs whose every use reaches outside: deploys, infrastructure, other machines, system settings.
    static let outwardPrograms: [String: String] = [
        "kubectl": "Changes a cluster.", "helm": "Changes a cluster.", "terraform": "Changes infrastructure.",
        "pulumi": "Changes infrastructure.", "ansible-playbook": "Changes remote machines.", "aws": "Uses an AWS account.",
        "gcloud": "Uses a Google Cloud account.", "az": "Uses an Azure account.", "fly": "Deploys.", "flyctl": "Deploys.",
        "vercel": "Deploys.", "netlify": "Deploys.", "heroku": "Deploys.", "firebase": "Uses a Firebase project.",
        "ssh": "Runs on another machine.", "scp": "Copies to or from another machine.", "rsync": "Copies files, possibly to another machine.",
        "sudo": "Runs as administrator.", "launchctl": "Changes background services.", "security": "Touches the keychain.",
        "osascript": "Controls other apps.", "open": "Opens other apps.", "mail": "Sends email.", "sendmail": "Sends email.",
        "brew": "Installs software for the whole system.", "psql": "Runs on a database.",
        "mysql": "Runs on a database.", "mongosh": "Runs on a database.", "redis-cli": "Runs on a database.",
        "shutdown": "Shuts the Mac down.", "reboot": "Restarts the Mac.", "kill": "Stops other processes.",
        "pkill": "Stops other processes.", "killall": "Stops other processes.", "crontab": "Schedules commands.",
    ]

    /// Why a call must always go to the user, or nil. Checked before the model, so these never depend on it.
    static func alwaysAsk(_ call: ToolCall, workdir: String) -> String? {
        guard shellTools.contains(call.tool), let command = call.input["command"]?.string else { return nil }
        guard let segments = Shell.segments(command) else { return nil }
        for segment in segments {
            guard let program = segment.program else { continue }
            let args = segment.arguments
            if let reason = outwardPrograms[program] { return reason }
            if program == "git", let sub = args.first(where: { !$0.hasPrefix("-") }) {
                if sub == "push" { return "Pushes to a remote." }
                if sub == "remote", args.contains(where: { ["add", "set-url", "remove", "rm"].contains($0) }) { return "Changes the remotes." }
            }
            if program == "docker", args.contains(where: { ["push", "login"].contains($0) }) { return "Publishes an image." }
            if program == "gh", !args.contains(where: { ["view", "list", "status", "diff", "checks", "search", "browse"].contains($0) }) {
                return "Acts on GitHub."
            }
            if buildPrograms.contains(program), args.contains(where: { publishingSubcommands.contains($0) }) {
                return "Publishes or deploys."
            }
            if ["curl", "wget"].contains(program), !isReadOnlySegment(segment) { return "Sends data over the network." }
            if ["rm", "mv", "chmod", "rmdir"].contains(program) {
                let operands = args.filter { !$0.hasPrefix("-") }
                if operands.contains(where: { !isInside($0, workdir: workdir) }) { return "Changes files outside the job's folder." }
            }
            if segment.redirects.contains(where: { $0 != "/dev/null" && !isInside($0, workdir: workdir) }) {
                return "Writes outside the job's folder."
            }
        }
        return nil
    }

    // MARK: Paths

    static func isInside(_ path: String, workdir: String) -> Bool {
        if path == "/dev/null" { return true }
        let expanded = (path as NSString).expandingTildeInPath
        let target = canonical(expanded.hasPrefix("/") ? expanded : workdir + "/" + expanded)
        return [workdir, "/tmp", NSTemporaryDirectory()].map(canonical).contains { root in
            target == root || target.hasPrefix(root == "/" ? "/" : root + "/")
        }
    }

    /// Resolves `.` and `..` by hand and drops the `/private` of `/private/tmp` and `/private/var`.
    /// Foundation's standardizing only drops it for paths that exist, and a file about to be
    /// created does not exist yet.
    static func canonical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        if parts.first == "private", parts.count > 1, ["tmp", "var", "etc"].contains(parts[1]) { parts.removeFirst() }
        return "/" + parts.joined(separator: "/")
    }
}

/// Just enough of a shell parser to see which programs a command line runs and where it writes.
enum Shell {
    struct Segment: Equatable {
        /// Words after variable assignments; the first is the program.
        var words: [String] = []
        /// Targets of `>`, `>>` and `2>` redirections.
        var redirects: [String] = []

        var program: String? { words.first }
        var arguments: [String] { Array(words.dropFirst()) }
    }

    /// Splits at `&&`, `||`, `;`, `|`, `&` and newlines. Returns nil for what it cannot read with
    /// confidence (command substitution, unbalanced quotes), so the caller treats it as unknown.
    static func segments(_ command: String) -> [Segment]? {
        var segments: [Segment] = []
        var current = Segment()
        var word = ""
        var inWord = false
        var quote: Character?
        var redirecting = false
        /// Heredoc delimiters waiting for the end of the current line; their bodies are data, not commands.
        var heredocs: [String] = []
        var chars = Array(command)
        chars.append("\n")
        var index = 0

        func endWord() {
            guard inWord else { return }
            if redirecting {
                current.redirects.append(word)
                redirecting = false
            } else if current.words.isEmpty, word.contains("="), !word.hasPrefix("="),
                      word.prefix(while: { $0 != "=" }).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                // A leading NAME=value is an assignment, not the program.
            } else {
                current.words.append(word)
            }
            word = ""
            inWord = false
        }
        func endSegment() {
            endWord()
            if !current.words.isEmpty || !current.redirects.isEmpty { segments.append(current) }
            current = Segment()
        }

        while index < chars.count {
            let c = chars[index]
            if let q = quote {
                if c == q {
                    quote = nil
                } else if c == "\\" && q == "\"" && index + 1 < chars.count {
                    index += 1
                    word.append(chars[index])
                } else {
                    if q == "\"" && (c == "`" || (c == "$" && index + 1 < chars.count && chars[index + 1] == "(")) { return nil }
                    word.append(c)
                }
                index += 1
                continue
            }
            switch c {
            case "'", "\"":
                quote = c
                inWord = true
            case "\\":
                if index + 1 < chars.count {
                    index += 1
                    word.append(chars[index])
                    inWord = true
                }
            case "`":
                return nil
            case "$" where index + 1 < chars.count && chars[index + 1] == "(":
                return nil
            case " ", "\t":
                endWord()
            case "\n":
                endSegment()
                // Skip each pending heredoc body, up to the line holding only its delimiter.
                for delimiter in heredocs {
                    var line = ""
                    index += 1
                    while index < chars.count {
                        if chars[index] == "\n" {
                            if line.trimmingCharacters(in: .whitespaces) == delimiter { break }
                            line = ""
                        } else {
                            line.append(chars[index])
                        }
                        index += 1
                    }
                }
                heredocs.removeAll()
            case ";":
                endSegment()
            case "&", "|":
                if c == "&", index + 1 < chars.count, chars[index + 1] == ">" {
                    endWord()
                    redirecting = true
                    index += 1
                } else {
                    endSegment()
                    if index + 1 < chars.count, chars[index + 1] == c { index += 1 }
                }
            case "<" where index + 1 < chars.count && chars[index + 1] == "<":
                // `<<EOF`, `<<'EOF'`, `<<-EOF`: remember the delimiter, keep reading the command line.
                endWord()
                index += 2
                if index < chars.count, chars[index] == "-" { index += 1 }
                while index < chars.count, chars[index] == " " { index += 1 }
                var delimiter = ""
                while index < chars.count, !" \t\n;|&".contains(chars[index]) {
                    if chars[index] != "'" && chars[index] != "\"" { delimiter.append(chars[index]) }
                    index += 1
                }
                if !delimiter.isEmpty { heredocs.append(delimiter) }
                continue
            case ">", "<":
                // `2>&1` and `>&2` only join streams; `<` reads a file.
                if word == "2" || word == "1" { word = ""; inWord = false } else { endWord() }
                if index + 1 < chars.count, chars[index + 1] == ">" { index += 1 }
                if index + 1 < chars.count, chars[index + 1] == "&" {
                    index += 1
                    while index + 1 < chars.count, chars[index + 1].isNumber { index += 1 }
                } else if c == ">" {
                    redirecting = true
                } else {
                    // Input redirection: the next word is a file to read, not an argument.
                    redirecting = false
                    var skip = index + 1
                    while skip < chars.count, chars[skip] == " " { skip += 1 }
                    while skip < chars.count, !" \t\n;|&".contains(chars[skip]) { skip += 1 }
                    index = skip - 1
                }
            case "(", ")", "{", "}":
                endWord()
            default:
                word.append(c)
                inWord = true
            }
            index += 1
        }
        if quote != nil { return nil }
        return segments
    }
}
