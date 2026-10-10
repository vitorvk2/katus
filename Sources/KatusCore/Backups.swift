import Foundation
import GRDB

/// Daily copies of the database in a folder (iCloud Drive by default), the latest few kept.
public struct Backups: Sendable {
    public let folder: URL
    public let keep: Int

    public init(folder: URL, keep: Int) {
        self.folder = folder
        self.keep = max(1, keep)
    }

    public init(_ settings: Config.Backup) {
        self.init(folder: URL(fileURLWithPath: Paths.expand(settings.folder), isDirectory: true), keep: settings.keep)
    }

    /// Copies the database while the engine keeps using it: SQLite's backup takes a consistent
    /// snapshot, including what is still in the write-ahead log. The copy is written under a hidden
    /// name and moved into place, so a sync never picks up half a file. One copy per day: a second
    /// run the same day replaces it. Returns the copy.
    @discardableResult
    public func run(database: URL = Paths.database, now: Date = .now) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "katus-\(Self.day(now)).sqlite"
        let target = folder.appending(path: name)
        let partial = folder.appending(path: ".\(name).partial")
        try? fm.removeItem(at: partial)

        // The engine may be writing right then (a turn, its own start): wait for it instead of failing.
        var readOnly = Configuration()
        readOnly.readonly = true
        readOnly.busyMode = .timeout(10)
        var writable = Configuration()
        writable.busyMode = .timeout(10)
        let source = try DatabaseQueue(path: database.path, configuration: readOnly)
        let copy = try DatabaseQueue(path: partial.path, configuration: writable)
        try source.backup(to: copy)
        // A single self-contained file, with no write-ahead log next to it.
        try copy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
        let check = try copy.read { try String.fetchOne($0, sql: "PRAGMA quick_check") }
        try copy.close()
        try source.close()
        // SQLite can leave its shared-memory file behind once the copy leaves WAL mode.
        for suffix in ["-shm", "-wal"] { try? fm.removeItem(at: folder.appending(path: partial.lastPathComponent + suffix)) }
        guard check == "ok" else {
            try? fm.removeItem(at: partial)
            throw KatusError("the copy failed its integrity check: \(check ?? "no answer")")
        }

        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: partial)
        } else {
            try fm.moveItem(at: partial, to: target)
        }
        try prune()
        return target
    }

    /// The copies in the folder, newest first.
    public func copies() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { Self.isCopy($0.lastPathComponent) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// `katus-2026-10-10.sqlite`, and nothing else the folder may hold.
    static func isCopy(_ name: String) -> Bool {
        guard name.hasPrefix("katus-"), name.hasSuffix(".sqlite") else { return false }
        let day = name.dropFirst(6).dropLast(7)
        return day.count == 10 && day.enumerated().allSatisfy { index, character in
            index == 4 || index == 7 ? character == "-" : character.isASCII && character.isNumber
        }
    }

    /// Deletes all but the `keep` newest copies.
    public func prune() throws {
        for old in try copies().dropFirst(keep) {
            try FileManager.default.removeItem(at: old)
        }
    }

    /// `2026-10-10`, in local time: the day the copy is for.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
