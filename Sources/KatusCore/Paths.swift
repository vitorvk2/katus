import Foundation

/// Where Katus keeps its data. `KATUS_HOME` overrides the root (useful in tests).
public enum Paths {
    public static var base: URL {
        if let root = ProcessInfo.processInfo.environment["KATUS_HOME"], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true)
        }
        return home.appending(path: "Library/Application Support/Katus", directoryHint: .isDirectory)
    }

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    public static var database: URL { base.appending(path: "katus.sqlite") }
    public static var socket: URL { base.appending(path: "engine.sock") }
    public static var config: URL { base.appending(path: "config.json") }
    public static var jobs: URL { base.appending(path: "jobs", directoryHint: .isDirectory) }
    public static var logs: URL { home.appending(path: "Library/Logs/Katus", directoryHint: .isDirectory) }

    public static func jobFolder(_ id: String) -> URL {
        jobs.appending(path: id, directoryHint: .isDirectory)
    }

    public static func ensure() throws {
        let fm = FileManager.default
        for folder in [base, jobs, logs] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    public static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// Walks up from `folder` looking for a `.git` entry.
    public static func gitRoot(of folder: URL) -> URL? {
        var current = folder.standardizedFileURL
        while current.path != "/" {
            if FileManager.default.fileExists(atPath: current.appending(path: ".git").path) { return current }
            current.deleteLastPathComponent()
        }
        return nil
    }
}
