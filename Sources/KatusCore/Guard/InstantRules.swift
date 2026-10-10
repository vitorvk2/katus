import Foundation

/// Calls the guard can let through without asking a model: reading, editing inside the job's
/// folder, and the commands of everyday coding (builds, tests, local git). Anything it does not
/// recognize is left to the model, so these lists only ever need to say what is safe.
/// Programs that run other commands (`env`, `xargs`, `bash -c`, `git submodule foreach`) are
/// judged by what they run.
enum InstantRules {
    // MARK: Tools

    static let readOnlyTools: Set<String> = [
        "Read", "Grep", "Glob", "LS", "WebSearch", "WebFetch", "TodoWrite", "Task", "Skill", "ToolSearch",
        "NotebookRead", "BashOutput", "web",
    ]
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit"]
    static let shellTools: Set<String> = ["Bash", "shell"]

    /// Verbs that only read, as the first word of an MCP tool's name (`notion-search`, `get_issue`).
    static let readVerbs: Set<String> = ["get", "list", "search", "read", "query", "retrieve", "fetch", "find", "view",
                                         "describe", "show", "lookup"]

    static func isReadOnly(_ call: ToolCall) -> Bool {
        if readOnlyTools.contains(call.tool) || call.tool.hasPrefix("mcp__katus__") { return true }
        if call.tool.hasPrefix("mcp__") { return isReadOnlyMCP(call.tool) }
        guard shellTools.contains(call.tool), let command = call.input["command"]?.string,
              let segments = commands(command) else { return false }
        return segments.allSatisfy { isReadOnlySegment($0) && $0.redirects.allSatisfy { $0 == "/dev/null" } }
    }

    /// `mcp__<server>__<tool>`: the tool reads when its first word, past the server's name, is a reading verb.
    /// Only the first word counts: `delete_list` deletes.
    static func isReadOnlyMCP(_ tool: String) -> Bool {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3 else { return false }
        let server = parts[1].lowercased()
        let words = parts[2...].joined(separator: "_").lowercased().split { $0 == "_" || $0 == "-" }.map(String.init)
        let verb = words.first { $0 != "api" && !server.contains($0) }
        return verb.map(readVerbs.contains) ?? false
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
              let segments = commands(command) else { return false }
        var places = Places(workdir: workdir)
        for segment in segments {
            guard (isReadOnlySegment(segment) || isRoutineSegment(segment, places: places)),
                  segment.redirects.allSatisfy({ $0 == "/dev/null" || places.contains($0) }) else { return false }
            places.follow(segment)
        }
        return true
    }

    // MARK: Wrappers

    /// The segments of a command line, with every program that runs another command replaced by
    /// what it runs (and, for git and find, kept next to it). Nil when any part cannot be read with
    /// confidence, so callers treat the command as unknown.
    static func commands(_ command: String, depth: Int = 0) -> [Shell.Segment]? {
        guard depth < 4, let segments = Shell.segments(command) else { return nil }
        var all: [Shell.Segment] = []
        for segment in segments {
            guard let inner = unwrap(segment, depth: depth) else { return nil }
            all += inner
        }
        return all
    }

    /// Where a program comes from when it is called by its full path; anything else (`./ls`) is not the system's.
    static let systemFolders: Set<String> = ["/bin", "/usr/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin"]

    static func programName(_ word: String) -> String {
        guard word.hasPrefix("/") else { return word }
        let url = URL(fileURLWithPath: word)
        return systemFolders.contains(url.deletingLastPathComponent().path) ? url.lastPathComponent : word
    }

    /// Operand that stands for arguments only known when the command runs (what `xargs` reads).
    static let unknownOperand = "\u{0}stdin"

    private static func unwrap(_ segment: Shell.Segment, depth: Int) -> [Shell.Segment]? {
        guard let first = segment.program else { return [segment] }
        var segment = segment
        segment.words[0] = programName(first)
        let program = segment.words[0]
        var args = segment.arguments
        /// Runs what is left in `args` as its own segment, keeping this one's assignments and redirects.
        func inner(_ extra: [String] = []) -> [Shell.Segment]? {
            guard !args.isEmpty else { return [] }
            let wrapped = Shell.Segment(words: args + extra, redirects: segment.redirects, assignments: segment.assignments)
            return unwrap(wrapped, depth: depth + 1)
        }
        func dropFlags(withValue: Set<String> = []) {
            while let flag = args.first, flag.hasPrefix("-"), flag != "-" {
                args.removeFirst()
                if flag == "--" { break }
                if withValue.contains(flag), !args.isEmpty { args.removeFirst() }
            }
        }
        switch program {
        case "env":
            while let word = args.first, word.hasPrefix("-") || Shell.isAssignment(word) {
                args.removeFirst()
                // `-S` splits a string into a command line, which is not followed here.
                if word == "-S" || word.hasPrefix("--split-string") { return nil }
                if ["-u", "-P", "-C", "--unset", "--chdir"].contains(word), !args.isEmpty { args.removeFirst() }
            }
            return args.isEmpty ? [Shell.Segment(words: ["env"], redirects: segment.redirects)] : inner()
        case "command", "builtin":
            // `command -v git` only looks the program up.
            if args.contains(where: { $0 == "-v" || $0 == "-V" }) { return [Shell.Segment(words: ["which"], redirects: segment.redirects)] }
            dropFlags()
            return inner()
        case "exec", "nohup", "time":
            dropFlags()
            return inner()
        case "nice":
            dropFlags(withValue: ["-n"])
            return inner()
        case "timeout", "gtimeout":
            dropFlags(withValue: ["-s", "-k", "--signal", "--kill-after"])
            if !args.isEmpty { args.removeFirst() }
            return inner()
        case "caffeinate":
            dropFlags(withValue: ["-t", "-w"])
            return inner()
        case "stdbuf":
            dropFlags(withValue: ["-i", "-o", "-e"])
            return inner()
        case "xargs":
            dropFlags(withValue: ["-n", "-I", "-J", "-L", "-P", "-R", "-S", "-s", "-E", "-d", "-a"])
            return args.isEmpty ? [Shell.Segment(words: ["echo"], redirects: segment.redirects)] : inner([unknownOperand])
        case "sh", "bash", "zsh", "dash", "ksh":
            // `bash -c 'a && b'` runs that string; a script or stdin is not looked into.
            guard let flag = args.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }) else {
                return [segment]
            }
            guard let script = args[(flag + 1)...].first(where: { !$0.hasPrefix("-") }) else { return nil }
            return commands(script, depth: depth + 1)
        case "eval":
            return commands(args.joined(separator: " "), depth: depth + 1)
        case "git":
            let (sub, rest) = gitSubcommand(args)
            if sub == "submodule", let foreach = rest.firstIndex(of: "foreach") {
                args = Array(rest[(foreach + 1)...])
                dropFlags()
                let script = args.count == 1 ? commands(args[0], depth: depth + 1) : inner()
                return script.map { [segment] + $0 }
            }
            if sub == "bisect", rest.first == "run" {
                args = Array(rest.dropFirst())
                return inner().map { [segment] + $0 }
            }
            if sub == "rebase" {
                var scripts: [Shell.Segment] = []
                for (index, word) in rest.enumerated() {
                    let script: String? = if word == "-x" || word == "--exec" {
                        index + 1 < rest.count ? rest[index + 1] : nil
                    } else if word.hasPrefix("--exec=") {
                        String(word.dropFirst(7))
                    } else { nil }
                    if let script {
                        guard let parsed = commands(script, depth: depth + 1) else { return nil }
                        scripts += parsed
                    }
                }
                return [segment] + scripts
            }
            return [segment]
        case "find":
            // `-exec rm -rf {} ;`: the command between `-exec` and `;` or `+` runs for each file.
            var all = [segment]
            var index = 0
            while index < args.count {
                if ["-exec", "-execdir", "-ok", "-okdir"].contains(args[index]) {
                    let end = args[(index + 1)...].firstIndex { $0 == ";" || $0 == "+" } ?? args.count
                    let words = Array(args[(index + 1)..<end])
                    if !words.isEmpty {
                        guard let run = unwrap(Shell.Segment(words: words), depth: depth + 1) else { return nil }
                        all += run
                    }
                    index = end
                }
                index += 1
            }
            return all
        default:
            return [segment]
        }
    }

    // MARK: Commands

    static let readOnlyPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "less", "more", "grep", "egrep", "rg", "ag", "fd", "wc", "echo", "printf", "pwd",
        "which", "whereis", "type", "file", "stat", "du", "df", "tree", "diff", "cmp", "uniq", "cut", "tr",
        "jq", "date", "uname", "whoami", "id", "realpath", "dirname", "basename", "true", "false", "test", "[",
        "cd", "pushd", "popd", "nl", "column", "xxd", "hexdump", "md5", "shasum", "sha256sum", "otool", "nm", "sw_vers",
    ]
    static let readOnlyGit: Set<String> = [
        "status", "diff", "log", "show", "rev-parse", "ls-files", "blame", "describe", "shortlog", "grep", "reflog",
        "rev-list", "cat-file", "ls-tree", "merge-base", "name-rev", "whatchanged",
    ]
    /// Variables that make an ordinary program run something else: pagers, editors, loaders, git's hooks.
    static func isRiskyAssignment(_ name: String) -> Bool {
        name.hasPrefix("GIT_") || name.hasPrefix("DYLD_") || name.hasPrefix("LD_") || name.hasSuffix("PAGER")
            || ["EDITOR", "VISUAL", "LESSOPEN", "LESSCLOSE", "PATH", "BASH_ENV", "ENV", "ZDOTDIR", "PROMPT_COMMAND",
                "NODE_OPTIONS", "RUBYOPT", "PERL5OPT"].contains(name)
    }

    static func isReadOnlySegment(_ segment: Shell.Segment) -> Bool {
        guard let program = segment.program else { return true }
        if segment.assignments.contains(where: isRiskyAssignment) { return false }
        let args = segment.arguments
        switch program {
        case "find":
            return !args.contains { ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprintf", "-fls"].contains($0) }
        case "sed":
            // `-i`, `-Ei ''`, `-I`, `--in-place`: any flag cluster with an i edits the file.
            return !args.contains { isShortCluster($0, containing: "iI") || $0.hasPrefix("--in-place") }
        case "yq":
            return !args.contains { isShortCluster($0, containing: "i") || $0.hasPrefix("--inplace") }
        case "sort":
            return !args.contains { isShortCluster($0, containing: "o") || $0.hasPrefix("--output") }
        case "plutil":
            let writers: Set<String> = ["-convert", "-insert", "-replace", "-remove", "-create", "-o"]
            return args.contains { $0 == "-p" || $0 == "-lint" } && !args.contains(where: writers.contains)
        case "git":
            // `-c` sets config for the call, and config can name a program to run (core.pager).
            guard !args.contains(where: { $0 == "-c" || $0.hasPrefix("--config-env") }) else { return false }
            let (sub, rest) = gitSubcommand(args)
            guard let sub else { return true }
            if readOnlyGit.contains(sub) { return true }
            switch sub {
            case "config": return rest.contains { $0 == "--get" || $0 == "--list" || $0 == "-l" || $0 == "--get-all" }
            case "stash", "worktree": return rest.first == "list"
            case "remote": return rest.isEmpty || rest == ["-v"]
            case "branch", "tag":
                return rest.isEmpty || rest.allSatisfy { ["-a", "-r", "-l", "--list", "-v", "-vv", "--all"].contains($0) }
            default: return false
            }
        case "gh":
            return isReadOnlyGitHub(args)
        case "env":
            // Left alone only when it runs nothing and prints the environment.
            return args.isEmpty
        case "curl":
            let request = curl(args)
            return !request.sends && request.writes.isEmpty
        default:
            return readOnlyPrograms.contains(program)
        }
    }

    /// `-Ei` and `-i` are flag clusters; `--in-place` and plain words are not.
    static func isShortCluster(_ word: String, containing letters: String) -> Bool {
        word.hasPrefix("-") && !word.hasPrefix("--") && word.count > 1 && word.dropFirst().contains { letters.contains($0) }
    }

    /// `gh pr view 12`, `gh run list`, `gh api repos/o/r` (a GET): the command's own words, not its values.
    static func isReadOnlyGitHub(_ args: [String]) -> Bool {
        let words = args.filter { !$0.hasPrefix("-") }
        guard let group = words.first else { return true }
        if ["status", "search", "browse"].contains(group) { return true }
        if group == "api" {
            let writes: Set<String> = ["-f", "-F", "--field", "--raw-field", "--input"]
            let method = args.firstIndex { $0 == "-X" || $0 == "--method" }.flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            return !args.contains(where: writes.contains) && (method.map { $0.uppercased() == "GET" } ?? true)
                && !args.contains { $0.hasPrefix("--method=") && $0.uppercased() != "--METHOD=GET" }
        }
        guard words.count > 1 else { return false }
        return ["view", "list", "status", "diff", "checks"].contains(words[1])
    }

    /// What a curl call does: send data (or a method other than GET), and which files it writes.
    struct Download {
        var sends = false
        var writes: [String] = []
    }

    static func curl(_ args: [String]) -> Download {
        var request = Download()
        /// Short options that take a value, attached (`-ofile`) or next (`-o file`).
        let valued = Set("AbcCdDeEFHKmoPQrTuUwxXyYz")
        var index = 0
        func value(_ rest: Substring) -> String? {
            if !rest.isEmpty { return String(rest) }
            index += 1
            return index < args.count ? args[index] : nil
        }
        func take(_ option: Character, _ value: String?) {
            switch option {
            case "d", "F", "T", "K": request.sends = true
            case "X": if let method = value?.uppercased(), method != "GET", method != "HEAD" { request.sends = true }
            case "o", "D", "c": if let value, value != "-" { request.writes.append(value) }
            case "O": request.writes.append(".")
            default: break
            }
        }
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let parts = arg.split(separator: "=", maxSplits: 1)
                let name = String(parts[0])
                let inline = parts.count > 1 ? String(parts[1]) : nil
                let short: Character? = switch name {
                case "--data", "--data-raw", "--data-binary", "--data-urlencode", "--data-ascii", "--form", "--form-string",
                     "--json", "--upload-file", "--config": "d"
                case "--request": "X"
                case "--output", "--dump-header", "--cookie-jar", "--trace", "--trace-ascii", "--stderr": "o"
                case "--remote-name", "--remote-name-all": "O"
                default: nil
                }
                if let short {
                    let needsValue = short != "O"
                    let taken = inline ?? (needsValue ? value("") : nil)
                    take(short, taken)
                }
            } else if arg.hasPrefix("-"), arg.count > 1 {
                var letters = arg.dropFirst()
                while let letter = letters.first {
                    letters = letters.dropFirst()
                    if valued.contains(letter) {
                        take(letter, value(letters))
                        break
                    }
                    take(letter, nil)
                }
            }
            index += 1
        }
        return request
    }

    /// The git subcommand and what follows it. `-C <dir>` and `-c <key=value>` take a value, so it is skipped.
    static func gitSubcommand(_ args: [String]) -> (String?, [String]) {
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "-C" || arg == "-c" {
                index += 2
            } else if arg.hasPrefix("-") {
                index += 1
            } else {
                return (arg, Array(args[(index + 1)...]))
            }
        }
        return (nil, [])
    }

    /// Folders git is pointed at with `-C`, `--git-dir` or `--work-tree`.
    static func gitFolders(_ args: [String]) -> [String] {
        var folders: [String] = []
        for (index, arg) in args.enumerated() {
            if arg == "-C", index + 1 < args.count { folders.append(args[index + 1]) }
            for option in ["--git-dir=", "--work-tree="] where arg.hasPrefix(option) { folders.append(String(arg.dropFirst(option.count))) }
        }
        return folders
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

    static func isRoutineSegment(_ segment: Shell.Segment, places: Places) -> Bool {
        guard let program = segment.program else { return true }
        if segment.assignments.contains(where: isRiskyAssignment) { return false }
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
            guard !args.contains(where: { $0 == "-c" || $0.hasPrefix("--config-env") }),
                  gitFolders(args).allSatisfy(places.contains) else { return false }
            guard let sub = gitSubcommand(args).0 else { return true }
            return localGit.contains(sub)
        }
        if program == "curl" {
            let request = curl(args)
            return !request.sends && request.writes.allSatisfy(places.contains)
        }
        if fileCommands.contains(program) {
            let operands = args.filter { !$0.hasPrefix("-") }
            // Copies only need to land inside; what they read may be anywhere.
            if program == "cp", let destination = operands.last, operands.count > 1 { return places.contains(destination) }
            return !operands.isEmpty && operands.allSatisfy(places.contains)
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
        "diskutil": "Changes disks.", "networksetup": "Changes network settings.", "systemsetup": "Changes system settings.",
        "pmset": "Changes power settings.", "tccutil": "Changes privacy permissions.", "nvram": "Changes firmware settings.",
        "dscl": "Changes users and groups.", "csrutil": "Changes system protection.", "spctl": "Changes app security.",
    ]
    /// Programs whose file operands must stay inside the job's folder.
    static let fileChangers: Set<String> = ["rm", "mv", "chmod", "chown", "rmdir", "touch", "mkdir", "ln", "cp"]

    /// Why a call must always go to the user, or nil. Checked before the model, so these never depend on it.
    static func alwaysAsk(_ call: ToolCall, workdir: String) -> String? {
        guard shellTools.contains(call.tool), let command = call.input["command"]?.string else { return nil }
        // What the parser cannot read is still scanned for what must never run unseen.
        guard let segments = commands(command) else { return roughScan(command) }
        var places = Places(workdir: workdir)
        for segment in segments {
            if let reason = alwaysAsk(segment, places: places) { return reason }
            places.follow(segment)
        }
        return nil
    }

    private static func alwaysAsk(_ segment: Shell.Segment, places: Places) -> String? {
        guard let first = segment.program else { return nil }
        let program = URL(fileURLWithPath: first).lastPathComponent
        let args = segment.arguments
        if let reason = outwardPrograms[program] { return reason }
        if program == "git", let sub = gitSubcommand(args).0 {
            let rest = gitSubcommand(args).1
            if sub == "push" { return "Pushes to a remote." }
            if sub == "remote", rest.contains(where: { ["add", "set-url", "remove", "rm"].contains($0) }) { return "Changes the remotes." }
        }
        if program == "docker", args.contains(where: { ["push", "login"].contains($0) }) { return "Publishes an image." }
        if program == "gh", !isReadOnlyGitHub(args) { return "Acts on GitHub." }
        if program == "defaults", args.contains(where: { ["write", "delete", "import", "rename"].contains($0) }) {
            return "Changes system or app settings."
        }
        if buildPrograms.contains(program), args.contains(where: { publishingSubcommands.contains($0) }) {
            return "Publishes or deploys."
        }
        if program == "curl" {
            let request = curl(args)
            if request.sends { return "Sends data over the network." }
            if request.writes.contains(where: { !places.contains($0) }) { return "Writes outside the job's folder." }
        }
        if fileChangers.contains(program) {
            var operands = args.filter { !$0.hasPrefix("-") && $0 != unknownOperand }
            // A copy changes only where it lands.
            if program == "cp" || program == "ln", operands.count > 1 { operands = [operands.last!] }
            if operands.contains(where: { !places.contains($0) }) { return "Changes files outside the job's folder." }
        }
        if segment.redirects.contains(where: { $0 != "/dev/null" && !places.contains($0) }) {
            return "Writes outside the job's folder."
        }
        return nil
    }

    /// For a command line the parser gave up on (`$(…)`, backticks): its words, cut at every shell
    /// symbol, looked up in the lists that always ask. It may ask when it need not; it never stays quiet.
    static func roughScan(_ command: String) -> String? {
        var cleaned = command
        for symbol in [";", "&", "|", "(", ")", "`", "$", "{", "}", "<", ">", "\"", "'", "\n", "\\"] {
            cleaned = cleaned.replacingOccurrences(of: symbol, with: " ")
        }
        let words = cleaned.split(whereSeparator: \.isWhitespace).map { URL(fileURLWithPath: String($0)).lastPathComponent }
        if let reason = words.lazy.compactMap({ outwardPrograms[$0] }).first { return reason }
        let set = Set(words)
        if set.contains("git") && set.contains("push") { return "Pushes to a remote." }
        if set.contains("docker") && (set.contains("push") || set.contains("login")) { return "Publishes an image." }
        if !set.isDisjoint(with: buildPrograms) && !set.isDisjoint(with: publishingSubcommands) { return "Publishes or deploys." }
        if set.contains("gh") { return "Acts on GitHub." }
        if set.contains("curl") && words.contains(where: { $0.hasPrefix("-d") || $0.hasPrefix("--data") || $0 == "-F" || $0 == "-X" }) {
            return "Sends data over the network."
        }
        return nil
    }

    // MARK: Paths

    /// Where a command line may be when each part runs. A `cd` adds where it goes; where it was before
    /// still counts, because a `cd` in a subshell does not last. Relative paths must be inside from every
    /// one of them, and from none once a `cd` went somewhere that cannot be known.
    struct Places {
        let workdir: String
        private(set) var folders: [String]?

        init(workdir: String) {
            self.workdir = workdir
            folders = [workdir]
        }

        func contains(_ path: String) -> Bool {
            if path == "/dev/null" { return true }
            if path.hasPrefix("/") || path.hasPrefix("~") { return InstantRules.isInside(path, workdir: workdir) }
            guard let folders else { return false }
            return folders.allSatisfy { InstantRules.isInside($0 + "/" + path, workdir: workdir) }
        }

        mutating func follow(_ segment: Shell.Segment) {
            guard let program = segment.program, ["cd", "pushd", "popd"].contains(program) else { return }
            guard program != "popd", let current = folders else { return }
            let target = segment.arguments.first { !$0.hasPrefix("-") } ?? "~"
            guard target != "-", !target.contains("$") else {
                folders = nil
                return
            }
            let expanded = (target as NSString).expandingTildeInPath
            let next = expanded.hasPrefix("/") ? [expanded] : current.map { $0 + "/" + expanded }
            folders = current + next
        }
    }

    static func isInside(_ path: String, workdir: String) -> Bool {
        if path == "/dev/null" { return true }
        // A variable or an operand only known later could be anywhere.
        if path.contains("$") || path.contains("\u{0}") { return false }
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
        /// Names of the variables set for this command (`CI=1 npm test`).
        var assignments: [String] = []

        var program: String? { words.first }
        var arguments: [String] { Array(words.dropFirst()) }
    }

    /// `NAME=value`, as a variable assignment before a command.
    static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Splits at `&&`, `||`, `;`, `|`, `&` and newlines. Returns nil for what it cannot read with
    /// confidence (command or process substitution, unbalanced quotes), so the caller treats it as unknown.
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
            } else if current.words.isEmpty, isAssignment(word) {
                // A leading NAME=value is an assignment, not the program.
                current.assignments.append(String(word.prefix { $0 != "=" }))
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
            case "<" where index + 1 < chars.count && chars[index + 1] == "(",
                 ">" where index + 1 < chars.count && chars[index + 1] == "(":
                // Process substitution runs a command of its own.
                return nil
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
