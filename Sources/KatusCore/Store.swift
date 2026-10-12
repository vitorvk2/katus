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

extension Schedule: FetchableRecord, PersistableRecord {}

extension Project: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project"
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

extension Knowledge: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "knowledge"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension FolderRule: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "folderRule"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension Proposal: FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "proposal"
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// One past exchange of a job, rebuilt from its events.
public struct Turn: Sendable, Equatable {
    public var input: String
    public var reply: String
    public var destination: Destination?
}

/// SQLite storage for jobs, events, routing decisions and native agent sessions.
public final class Store: Sendable {
    let db: DatabasePool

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
        migrator.registerMigration("v2-memory") { db in
            try db.create(table: "knowledge") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull().unique().collate(.nocase)
                t.column("content", .text).notNull()
                t.column("jobID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "proposal") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("content", .text).notNull()
                t.column("aboutUser", .boolean).notNull()
                t.column("jobID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("status", .text).notNull().indexed()
            }
        }
        migrator.registerMigration("v3-worktree") { db in
            try db.alter(table: "job") { t in
                t.add(column: "worktree", .text)
            }
        }
        migrator.registerMigration("v4-folder-rules") { db in
            try db.create(table: "folderRule") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("path", .text).notNull().unique()
                t.column("level", .text)
                t.column("notes", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v5-event-kind") { db in
            // The engine looks up a job's last input, changes or runs on every guarded tool call.
            try db.create(index: "event_on_jobID_kind", on: "event", columns: ["jobID", "kind"])
        }
        migrator.registerMigration("v6-projects") { db in
            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.alter(table: "job") { t in
                t.add(column: "projectID", .text)
            }
            try db.create(index: "job_on_projectID", on: "job", columns: ["projectID"])
        }
        migrator.registerMigration("v7-deleted-jobs") { db in
            try db.alter(table: "job") { t in
                t.add(column: "deletedAt", .datetime)
            }
        }
        migrator.registerMigration("v8-schedules") { db in
            try db.create(table: "schedule") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("rule", .text).notNull()
                t.column("destination", .text)
                t.column("cwd", .text)
                t.column("projectID", .text)
                t.column("isPrivate", .boolean).notNull()
                t.column("continues", .boolean).notNull()
                t.column("enabled", .boolean).notNull()
                t.column("nextRunAt", .datetime)
                t.column("lastRunAt", .datetime)
                t.column("lastJobID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.alter(table: "job") { t in
                t.add(column: "scheduleID", .text)
            }
        }
        migrator.registerMigration("v9-sandboxed-jobs") { db in
            try db.alter(table: "job") { t in
                t.add(column: "sandboxed", .boolean)
            }
        }
        migrator.registerMigration("v10-effort") { db in
            try db.alter(table: "job") { t in t.add(column: "effort", .text) }
            try db.alter(table: "schedule") { t in t.add(column: "effort", .text) }
        }
        migrator.registerMigration("v11-preferred-agent") { db in
            try db.alter(table: "job") { t in t.add(column: "preferredDestination", .text) }
        }
        migrator.registerMigration("v12-telegram") { db in
            try db.create(table: "telegramChannel") { t in
                t.primaryKey("botID", .integer)
                t.column("accountID", .integer).notNull()
                t.column("jobID", .text).notNull()
                t.column("offset", .integer).notNull().defaults(to: 0)
                t.column("lastEventID", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "telegramInbox") { t in
                t.column("botID", .integer).notNull()
                t.column("updateID", .integer).notNull()
                t.column("text", .text)
                t.primaryKey(["botID", "updateID"])
            }
            try db.create(table: "telegramOutbox") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("botID", .integer).notNull()
                t.column("text", .text).notNull()
            }
        }
        migrator.registerMigration("v13-telegram-media") { db in
            try db.alter(table: "telegramInbox") { t in
                t.add(column: "media", .text)
                t.add(column: "albumID", .text)
                t.add(column: "receivedAt", .datetime)
            }
            try db.alter(table: "telegramOutbox") { t in
                t.add(column: "file", .text)
            }
        }
        migrator.registerMigration("v14-telegram-formatting") { db in
            try db.alter(table: "telegramOutbox") { t in t.add(column: "html", .text) }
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

    /// Jobs not deleted, most recent first.
    public func jobs(limit: Int = 30) throws -> [Job] {
        try db.read { try Job.filter(Column("deletedAt") == nil).order(Column("updatedAt").desc).limit(limit).fetchAll($0) }
    }

    /// Jobs in Recently Deleted, most recently deleted first.
    public func deletedJobs() throws -> [Job] {
        try db.read { try Job.filter(Column("deletedAt") != nil).order(Column("deletedAt").desc).fetchAll($0) }
    }

    /// Deleted jobs whose time to be restored is over.
    public func expiredJobs(now: Date = .now) throws -> [Job] {
        let cutoff = now.addingTimeInterval(-TimeInterval(Job.deletionDays * 86_400))
        return try db.read { try Job.filter(Column("deletedAt") != nil && Column("deletedAt") < cutoff).fetchAll($0) }
    }

    /// Removes the job for good, with its events, routing decisions and sessions.
    public func purge(job id: String) throws {
        try db.write { db in _ = try Job.deleteOne(db, key: id) }
    }

    public func latestJob() throws -> Job? {
        try jobs(limit: 1).first
    }

    /// Jobs left running by a previous engine process can never finish. Returns their ids.
    public func failInterruptedJobs() throws -> [String] {
        try db.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM job WHERE status = ?", arguments: [JobStatus.running.rawValue])
            try db.execute(sql: "UPDATE job SET status = ?, updatedAt = ? WHERE status = ?",
                           arguments: [JobStatus.failed.rawValue, Date(), JobStatus.running.rawValue])
            return ids
        }
    }

    /// Jobs that still have a worktree, whatever their age.
    public func jobsWithWorktree() throws -> [Job] {
        try db.read { try Job.filter(Column("worktree") != nil).fetchAll($0) }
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

    /// The job's events of one kind, oldest first.
    public func events(of jobID: String, kind: EventKind) throws -> [Event] {
        try db.read { try Event.filter(Column("jobID") == jobID && Column("kind") == kind.rawValue).order(Column("id")).fetchAll($0) }
    }

    /// The job's latest event of one kind.
    public func lastEvent(of jobID: String, kind: EventKind) throws -> Event? {
        try db.read {
            try Event.filter(Column("jobID") == jobID && Column("kind") == kind.rawValue).order(Column("id").desc).fetchOne($0)
        }
    }

    /// Pairs each input with the reply that followed it.
    public func turns(of jobID: String) throws -> [Turn] {
        var turns: [Turn] = []
        var pending: String?
        for e in try events(of: jobID) {
            switch e.kind {
            case .compact:
                // What came before a compaction lives on in its summary. One made mid-turn, when the
                // context ran out, leaves that turn's request waiting for its reply.
                turns = []
            case .input: pending = e.text
            case .reply where e.data?["delegated"]?.bool != true:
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

    /// Forgets the agents' own sessions of a job, so the next turn starts a fresh one.
    public func deleteSessions(jobID: String) throws {
        try db.write { db in _ = try AgentSession.filter(Column("jobID") == jobID).deleteAll(db) }
    }

    public func session(jobID: String, destination: Destination) throws -> String? {
        try db.read { db in
            try AgentSession.filter(Column("jobID") == jobID && Column("destination") == destination.rawValue)
                .fetchOne(db)?.session
        }
    }

    // MARK: Knowledge

    public func knowledge() throws -> [Knowledge] {
        try db.read { try Knowledge.order(Column("updatedAt").desc).fetchAll($0) }
    }

    public func knowledge(id: Int64) throws -> Knowledge? {
        try db.read { try Knowledge.fetchOne($0, key: id) }
    }

    /// Adds knowledge, or appends to the entry with the same title.
    @discardableResult
    public func remember(title: String, content: String, jobID: String?) throws -> Knowledge {
        try db.write { db in
            if var existing = try Knowledge.filter(Column("title").collating(.nocase) == title).fetchOne(db) {
                existing.content += "\n\n" + content
                existing.updatedAt = .now
                try existing.update(db)
                return existing
            }
            var entry = Knowledge(id: nil, title: title, content: content, jobID: jobID, createdAt: .now, updatedAt: .now)
            try entry.insert(db)
            return entry
        }
    }

    public func forget(knowledge id: Int64) throws -> Bool {
        try db.write { try Knowledge.deleteOne($0, key: id) }
    }

    // MARK: Proposals

    @discardableResult
    public func insert(_ proposal: Proposal) throws -> Proposal {
        var p = proposal
        try db.write { try p.insert($0) }
        return p
    }

    public func pendingProposals() throws -> [Proposal] {
        try db.read { try Proposal.filter(Column("status") == ProposalStatus.pending.rawValue).order(Column("id")).fetchAll($0) }
    }

    public func proposal(id: Int64) throws -> Proposal? {
        try db.read { try Proposal.fetchOne($0, key: id) }
    }

    public func setStatus(_ status: ProposalStatus, proposal id: Int64) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE proposal SET status = ? WHERE id = ?", arguments: [status.rawValue, id])
        }
    }

    /// Titles already proposed or known, compared case-insensitively.
    public func isKnownTitle(_ title: String) throws -> Bool {
        try db.read { db in
            let proposals = try Proposal.filter(Column("title").collating(.nocase) == title && Column("status") != ProposalStatus.discarded.rawValue).fetchCount(db)
            let knowledge = try Knowledge.filter(Column("title").collating(.nocase) == title).fetchCount(db)
            return proposals + knowledge > 0
        }
    }

    /// Non-private jobs that have a capsule, for the memory index.
    public func jobsWithCapsule() throws -> [Job] {
        try db.read {
            try Job.filter(Column("capsule") != nil && Column("isPrivate") == false && Column("deletedAt") == nil).fetchAll($0)
        }
    }

    // MARK: Projects

    public func projects() throws -> [Project] {
        try db.read { try Project.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll($0) }
    }

    public func project(_ id: String) throws -> Project? {
        try db.read { try Project.fetchOne($0, key: id) }
    }

    public func save(_ project: Project) throws {
        try db.write { try project.save($0) }
    }

    // MARK: Schedules

    public func schedules() throws -> [Schedule] {
        try db.read { try Schedule.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll($0) }
    }

    public func schedule(_ id: String) throws -> Schedule? {
        try db.read { try Schedule.fetchOne($0, key: id) }
    }

    public func save(_ schedule: Schedule) throws {
        try db.write { try schedule.save($0) }
    }

    /// Deletes the schedule; the jobs it ran stay.
    public func deleteSchedule(_ id: String) throws {
        try db.write { db in _ = try Schedule.deleteOne(db, key: id) }
    }

    /// Deletes the project; its jobs stay, outside any project.
    public func deleteProject(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE job SET projectID = NULL WHERE projectID = ?", arguments: [id])
            _ = try Project.deleteOne(db, key: id)
        }
    }

    // MARK: Folder rules

    public func folderRules() throws -> [FolderRule] {
        try db.read { try FolderRule.order(Column("path")).fetchAll($0) }
    }

    /// Saves the rule for its folder, replacing the one already there. A rule with no level
    /// and no notes is removed instead.
    @discardableResult
    public func save(_ rule: FolderRule) throws -> FolderRule? {
        try db.write { db in
            try FolderRule.filter(Column("path") == rule.path).deleteAll(db)
            guard rule.level != nil || !rule.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var saved = rule
            saved.id = nil
            saved.updatedAt = .now
            try saved.insert(db)
            return saved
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
