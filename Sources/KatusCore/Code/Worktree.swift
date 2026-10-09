import Foundation

/// A job's own git worktree. Agents change files there, never in the user's checkout,
/// and the user merges the branch or opens a pull request from Katus.
public struct Worktree: Codable, Sendable, Equatable {
    /// Root of the user's checkout.
    public var repo: String
    /// The worktree folder.
    public var path: String
    public var branch: String
    /// Branch the user had checked out when the job started; nil when HEAD was detached.
    public var base: String?
    public var baseCommit: String
    /// The job's folder relative to the repository root ("" for the root).
    public var subpath: String
    public var pullRequest: String?

    /// Where agents run: the same folder inside the worktree that the user picked in the checkout.
    public var directory: URL {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        return subpath.isEmpty ? root : root.appending(path: subpath, directoryHint: .isDirectory)
    }

    public var repoName: String { URL(fileURLWithPath: repo).lastPathComponent }
}

public struct FileChange: Codable, Sendable, Equatable, Identifiable {
    public var path: String
    /// Nil for binary files.
    public var added: Int?
    public var removed: Int?

    public var id: String { path }
}

/// What a job changed in its worktree, compared with the commit it started from.
public struct Changes: Codable, Sendable, Equatable {
    public var branch: String
    public var base: String?
    public var files: [FileChange]
    /// Commits the agents made on the branch.
    public var commits: Int
    public var diff: String
    /// The diff was cut to keep the response small.
    public var clipped: Bool

    public var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    public var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }
    public var isEmpty: Bool { files.isEmpty && commits == 0 }

    /// "3 files, +42 −7".
    public var summary: String {
        let count = files.count == 1 ? "1 file" : "\(files.count) files"
        return "\(count), +\(added) −\(removed)"
    }
}
