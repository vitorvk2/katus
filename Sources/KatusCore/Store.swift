import Foundation
import GRDB

/// Stored as JSON text. Without this GRDB hands the raw column string to
/// `JSONValue.init(from:)`, which would decode it as `.string`.
extension JSONValue: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { compactText.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> JSONValue? {
        String.fromDatabaseValue(dbValue).flatMap { JSONValue.parse($0) }
    }
}

extension Job: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "job"
}

extension Event: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "event"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension Decision: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "decision"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension AgentSession: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "agentSession"
}

/// One past exchange of a job, rebuilt from its events.
public struct Turn: Sendable, Equatable {
    public var input: String
    public var reply: String
    public var destination: Destination?
}

/// SQLite storage for jobs, events, routing decisions and native agent sessions.
public final class Store: Sendable {
    private let db: DatabasePool

    public init(path: URL = Paths.database) throws {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        db = try DatabasePool(path: path.path, configuration: config)
        try migrate()
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "job") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("status", .text).notNull()
                t.column("isPrivate", .boolean).notNull().defaults(to: false)
                t.column("cwd", .text)
                t.column("lastDestination", .text)
                t.column("capsule", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull().indexed()
            }
            try db.create(table: "event") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("jobID", .text).notNull().indexed().references("job", onDelete: .cascade)
                t.column("ts", .datetime).notNull()
                t.column("kind", .text).notNull()
                t.column("destination", .text)
                t.column("text", .text)
                t.column("data", .text)
            }
            try db.create(table: "decision") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("jobID", .text).notNull().indexed().references("job", onDelete: .cascade)
                t.column("input", .text).notNull()
                t.column("stage", .text).notNull()
                t.column("destination", .text).notNull()
                t.column("confidence", .double)
                t.column("reason", .text).notNull()
                t.column("latencyMs", .integer).notNull()
                t.column("correctedTo", .text)
                t.column("ts", .datetime).notNull()
            }
            try db.create(table: "agentSession") { t in
                t.column("jobID", .text).notNull().references("job", onDelete: .cascade)
                t.column("destination", .text).notNull()
                t.column("session", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.primaryKey(["jobID", "destination"])
            }
        }
        try migrator.migrate(db)
    }

    // MARK: Jobs

    public func save(_ job: Job) throws {
        try db.write { try job.save($0) }
    }

    public func job(_ id: String) throws -> Job? {
        try db.read { try Job.fetchOne($0, key: id) }
    }

    /// Accepts a unique id prefix, so the CLI can take short ids.
    public func resolveJobID(_ prefix: String) throws -> String? {
        try db.read { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM job WHERE id LIKE ? LIMIT 2", arguments: [prefix + "%"])
            return ids.count == 1 ? ids[0] : nil
        }
    }

    public func jobs(limit: Int = 30) throws -> [Job] {
        try db.read { try Job.order(Column("updatedAt").desc).limit(limit).fetchAll($0) }
    }

    public func latestJob() throws -> Job? {
        try jobs(limit: 1).first
    }

    /// Jobs left running by a previous engine process can never finish.
    public func failInterruptedJobs() throws -> Int {
        try db.write { db in
            try db.execute(sql: "UPDATE job SET status = ?, updatedAt = ? WHERE status = ?",
                           arguments: [JobStatus.failed.rawValue, Date(), JobStatus.running.rawValue])
            return db.changesCount
        }
    }

    // MARK: Events

    @discardableResult
    public func insert(_ event: Event) throws -> Event {
        var e = event
        try db.write { try e.insert($0) }
        return e
    }

    public func events(of jobID: String) throws -> [Event] {
        try db.read { try Event.filter(Column("jobID") == jobID).order(Column("id")).fetchAll($0) }
    }

    /// Pairs each input with the reply that followed it.
    public func turns(of jobID: String) throws -> [Turn] {
        var turns: [Turn] = []
        var pending: String?
        for e in try events(of: jobID) {
            switch e.kind {
            case .input: pending = e.text
            case .reply:
                if let input = pending {
                    turns.append(Turn(input: input, reply: e.text ?? "", destination: e.destination))
                    pending = nil
                }
            default: break
            }
        }
        return turns
    }

    // MARK: Agent sessions

    public func saveSession(jobID: String, destination: Destination, session: String) throws {
        try db.write { try AgentSession(jobID: jobID, destination: destination, session: session, updatedAt: .now).save($0) }
    }

    public func session(jobID: String, destination: Destination) throws -> String? {
        try db.read { db in
            try AgentSession.filter(Column("jobID") == jobID && Column("destination") == destination.rawValue)
                .fetchOne(db)?.session
        }
    }

    // MARK: Decisions

    @discardableResult
    public func insert(_ decision: Decision) throws -> Decision {
        var d = decision
        try db.write { try d.insert($0) }
        return d
    }

    public func decisions(limit: Int = 30) throws -> [Decision] {
        try db.read { try Decision.order(Column("id").desc).limit(limit).fetchAll($0) }
    }

    public func correct(decisionID: Int64, to destination: Destination) throws -> Bool {
        try db.write { db in
            try db.execute(sql: "UPDATE decision SET correctedTo = ? WHERE id = ?", arguments: [destination.rawValue, decisionID])
            return db.changesCount > 0
        }
    }

    /// User corrections, fed back to the gatekeeper as examples.
    public func corrections(limit: Int = 12) throws -> [Decision] {
        try db.read { db in
            try Decision.filter(Column("correctedTo") != nil).order(Column("id").desc).limit(limit).fetchAll(db)
        }
    }
}
