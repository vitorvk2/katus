import Foundation

/// What a memory search covers.
public enum MemoryScope: String, Codable, Sendable, CaseIterable {
    case all
    /// Only the user's vault.
    case personal
    /// Only what Katus keeps: agent knowledge and earlier jobs.
    case agent
}

/// Where a search hit comes from.
public enum MemorySource: String, Codable, Sendable {
    /// A note in the user's vault.
    case vault
    /// Something an agent learned.
    case knowledge
    /// The capsule of an earlier job.
    case job
}

/// One search result: a section of a note, a knowledge entry or a job capsule.
public struct MemoryHit: Codable, Sendable, Equatable, Identifiable {
    public var source: MemorySource
    /// Reference accepted by `memory_read`: `Notes/memoria/Perfil.md`, `knowledge/12` or `job/abc12345`.
    public var reference: String
    public var title: String
    public var heading: String
    public var snippet: String
    public var score: Double

    public var id: String { "\(reference)#\(heading)" }
}

public struct MemoryStats: Codable, Sendable, Equatable {
    public var notes: Int
    public var chunks: Int
    public var embedded: Int
}
