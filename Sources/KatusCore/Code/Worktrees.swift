import Foundation

/// Creates, inspects and retires the worktrees code jobs run in.
public struct Worktrees: Sendable {
    /// Folder that holds every worktree, one subfolder per repository.
    public let root: URL

    /// Largest diff sent to the app; past this it is cut.
    static let diffLimit = 400_000

    public init(root: URL) {
        self.root = root
    }

    // MARK: Lifecycle

    /// The job's worktree, created from the commit the user's checkout is on. Returns nil when
    /// `folder` is not inside a git repository with at least one commit, or already is a worktree of Katus.
    public func prepare(jobID: String, title: String, folder: URL, existing: Worktree?) async throws -> Worktree? {
        if let existing, FileManager.default.fileExists(atPath: existing.path) { return existing }
        guard let lines = try? await Git.run(["rev-parse", "--show-toplevel", "--show-prefix"], in: folder) else { return nil }
        let parts = lines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let top = parts.first, !top.isEmpty, !top.hasPrefix(root.resolvingSymlinksInPath().path) else { return nil }
        let repo = URL(fileURLWithPath: top, isDirectory: true)
        guard let commit = try? await Git.line(["rev-parse", "HEAD"], in: repo) else { return nil }
        let subpath = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "/")) : ""

        let base = try? await Git.line(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo)
        let path = root.appending(path: repo.lastPathComponent).appending(path: jobID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A worktree whose folder was deleted by hand is still registered until pruned.
        _ = try? await Git.run(["worktree", "prune"], in: repo)

        var worktree = existing ?? Worktree(repo: repo.path, path: path.path, branch: Self.branchName(title: title, jobID: jobID),
                                            base: base, baseCommit: commit, subpath: subpath)
        if await Git.succeeds(["show-ref", "--verify", "--quiet", "refs/heads/\(worktree.branch)"], in: repo) {
            try await Git.run(["worktree", "add", path.path, worktree.branch], in: repo)
        } else {
            try await Git.run(["worktree", "add", "-b", worktree.branch, path.path, worktree.baseCommit], in: repo)
        }
        worktree.path = path.path
        return worktree
    }

    /// A worktree for one delegated agent, branched from the job's worktree at its last commit,
    /// so agents working in parallel never edit the same files under each other.
    public func prepareChild(of parent: Worktree, runID: String, title: String) async throws -> Worktree {
        let parentFolder = URL(fileURLWithPath: parent.path)
        let commit = try await Git.line(["rev-parse", "HEAD"], in: parentFolder)
        let path = URL(fileURLWithPath: parent.path + "-" + runID, isDirectory: true)
        let branch = Self.branchName(title: title, jobID: runID)
        try await Git.run(["worktree", "add", "-b", branch, path.path, commit], in: parentFolder)
        return Worktree(repo: parent.repo, path: path.path, branch: branch, base: parent.branch, baseCommit: commit,
                        subpath: parent.subpath)
    }

    /// Removes a delegated agent's worktree. Its branch goes too once merged into the job's branch;
    /// work nobody merged is kept on its branch.
    public func removeChild(_ child: Worktree) async {
        let repo = URL(fileURLWithPath: child.repo)
        if FileManager.default.fileExists(atPath: child.path) {
            _ = try? await Git.run(["worktree", "remove", "--force", child.path], in: repo)
        }
        _ = try? await Git.run(["worktree", "prune"], in: repo)
        let ahead = try? await Git.line(["rev-list", "--count", "\(child.base ?? child.baseCommit)..\(child.branch)"], in: repo)
        if ahead == "0" { _ = try? await Git.run(["branch", "-D", child.branch], in: repo) }
    }

    /// Delegated agents' worktrees live only while their job's turn runs, so any found at start were
    /// left by an engine that stopped mid-turn. They are removed; branches holding work stay.
    public func sweepChildren(of parents: [Worktree]) async -> Int {
        var removed = 0
        for parent in parents {
            let parentFolder = URL(fileURLWithPath: parent.path)
            let prefix = parentFolder.lastPathComponent + "-"
            let folder = parentFolder.deletingLastPathComponent()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(prefix) {
                let path = folder.appending(path: name, directoryHint: .isDirectory)
                guard let branch = try? await Git.line(["symbolic-ref", "--quiet", "--short", "HEAD"], in: path) else { continue }
                await removeChild(Worktree(repo: parent.repo, path: path.path, branch: branch, base: parent.branch,
                                           baseCommit: parent.baseCommit, subpath: parent.subpath))
                removed += 1
            }
        }
        return removed
    }

    /// True when the agents left nothing behind: no edits and no commits.
    public func isUntouched(_ worktree: Worktree) async -> Bool {
        let folder = URL(fileURLWithPath: worktree.path)
        guard let status = try? await Git.run(["status", "--porcelain"], in: folder),
              let ahead = try? await Git.line(["rev-list", "--count", "\(worktree.baseCommit)..HEAD"], in: folder) else { return false }
        return status.isEmpty && ahead == "0"
    }

    /// Deletes the worktree folder and, unless it was pushed for a pull request, its branch.
    public func remove(_ worktree: Worktree) async throws {
        let repo = URL(fileURLWithPath: worktree.repo)
        if FileManager.default.fileExists(atPath: worktree.path) {
            try await Git.run(["worktree", "remove", "--force", worktree.path], in: repo)
        }
        _ = try? await Git.run(["worktree", "prune"], in: repo)
        if worktree.pullRequest == nil {
            _ = try? await Git.run(["branch", "-D", worktree.branch], in: repo)
        }
    }

    /// Removes the worktree's folder and keeps its branch, so work nobody merged is not lost with it.
    public func retire(_ worktree: Worktree) async {
        let repo = URL(fileURLWithPath: worktree.repo)
        if FileManager.default.fileExists(atPath: worktree.path) {
            _ = try? await Git.run(["worktree", "remove", "--force", worktree.path], in: repo)
        }
        _ = try? await Git.run(["worktree", "prune"], in: repo)
    }

    // MARK: Review

    /// Everything the job changed since its base commit, including files the agents did not commit.
    /// A copy of the index is used, so agents working in the same folder never hit a locked index.
    public func changes(_ worktree: Worktree) async throws -> Changes {
        let folder = URL(fileURLWithPath: worktree.path)
        let index = FileManager.default.temporaryDirectory.appending(path: "katus-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let realIndex = try await Git.line(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: folder)
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: realIndex), to: index)
        let env = ["GIT_INDEX_FILE": index.path]
        try await Git.run(["add", "-A"], in: folder, environment: env)
        let numstat = try await Git.run(["diff", "--cached", "--numstat", worktree.baseCommit], in: folder, environment: env)
        var diff = try await Git.run(["diff", "--cached", "--no-color", worktree.baseCommit], in: folder, environment: env)
        let commits = Int(try await Git.line(["rev-list", "--count", "\(worktree.baseCommit)..HEAD"], in: folder)) ?? 0
        let clipped = diff.count > Self.diffLimit
        if clipped { diff = String(diff.prefix(Self.diffLimit)) }
        return Changes(branch: worktree.branch, base: worktree.base, files: Self.parseNumstat(numstat),
                       commits: commits, diff: diff, clipped: clipped)
    }

    static func parseNumstat(_ text: String) -> [FileChange] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard fields.count == 3 else { return nil }
            return FileChange(path: fields[2], added: Int(fields[0]), removed: Int(fields[1]))
        }
    }

    // MARK: Landing

    /// Commits whatever the agents left uncommitted. Returns false when there was nothing to commit.
    @discardableResult
    public func commitAll(_ worktree: Worktree, message: String) async throws -> Bool {
        let folder = URL(fileURLWithPath: worktree.path)
        try await Git.run(["add", "-A"], in: folder)
        guard !(await Git.succeeds(["diff", "--cached", "--quiet"], in: folder)) else { return false }
        try await Git.run(["commit", "--quiet", "-m", message], in: folder)
        return true
    }

    /// Merges the branch into the branch the user's checkout is on, then retires the worktree.
    public func merge(_ worktree: Worktree, message: String) async throws {
        guard let base = worktree.base else {
            throw KatusError("The job started from a detached HEAD, so there is no branch to merge into. Open a pull request instead.")
        }
        let repo = URL(fileURLWithPath: worktree.repo)
        let current = try? await Git.line(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo)
        guard current == base else {
            throw KatusError("Your checkout is on \(current ?? "a detached HEAD"), not \(base). Switch it to \(base) first, or open a pull request.")
        }
        let dirty = try await Git.run(["status", "--porcelain", "--untracked-files=no"], in: repo)
        guard dirty.isEmpty else {
            throw KatusError("Your checkout of \(worktree.repoName) has uncommitted changes. Commit or stash them first, or open a pull request.")
        }
        try await commitAll(worktree, message: message)
        do {
            try await Git.run(["merge", "--no-edit", worktree.branch], in: repo)
        } catch {
            _ = try? await Git.run(["merge", "--abort"], in: repo)
            throw KatusError("\(worktree.branch) does not merge cleanly into \(base): \(error.localizedDescription). Open a pull request, or merge it by hand.")
        }
        try await remove(worktree)
    }

    /// Pushes the branch and opens a pull request, or updates the one already open. Returns its URL.
    public func pullRequest(_ worktree: Worktree, title: String, body: String) async throws -> String {
        let folder = URL(fileURLWithPath: worktree.path)
        try await commitAll(worktree, message: title)
        try await Git.run(["push", "--quiet", "-u", "origin", worktree.branch], in: folder)
        if let url = try? await Git.gh(["pr", "view", worktree.branch, "--json", "url", "-q", ".url"], in: folder), !url.isEmpty {
            return url
        }
        var arguments = ["pr", "create", "--head", worktree.branch, "--title", title, "--body", body]
        if let base = worktree.base { arguments += ["--base", base] }
        let output = try await Git.gh(arguments, in: folder)
        return output.split(separator: "\n").last.map(String.init) ?? output
    }

    // MARK: Naming

    /// `katus/fix-pagination-3fa2b1c0`: readable in a pull request, unique per job.
    static func branchName(title: String, jobID: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        var slug = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty && !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        slug = String(slug.prefix(36)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "katus/\(jobID)" : "katus/\(slug)-\(jobID)"
    }
}
