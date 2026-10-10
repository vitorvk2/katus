import Accelerate
import Foundation

/// Long-term memory. The user's vault is their personal brain: agents read all of it and
/// write facts about the user to its `memoria/` folder. Everything about executions stays in
/// Katus's SQLite: agent knowledge, memory proposals, and the job capsules that make earlier
/// work searchable. The engine is the only writer, and vault writes are committed to git.
public actor MemoryService {
    public nonisolated let files: VaultFiles
    private let vault: Config.Vault
    private let proposeEnabled: Bool
    private let isolation: Config.Memory
    private let store: Store
    private let index: MemoryIndex
    private let client: OpenAIClient
    private let embeddingModel: String
    private let writerModel: String
    private var vectors: [(id: Int64, vault: String, vector: [Float])]?
    private var lastSync: Date?
    private var embeddingsPausedUntil: Date?
    private var syncLoop: Task<Void, Never>?
    /// Embeddings and proposals run on oMLX; with local models off, search is by text only.
    private var localModels = true

    /// Index namespaces for what lives in SQLite (the vault uses its own name).
    static let knowledgeSource = "katus.knowledge"
    static let jobSource = "katus.jobs"

    public init(config: Config.Memory, store: Store, indexPath: URL, client: OpenAIClient,
                embeddingModel: String, writerModel: String) throws {
        self.vault = config.vault
        self.proposeEnabled = config.proposeMemories
        self.isolation = config
        self.files = VaultFiles(vaults: [config.vault])
        self.store = store
        self.index = try MemoryIndex(path: indexPath)
        self.client = client
        self.embeddingModel = embeddingModel
        self.writerModel = writerModel
    }

    /// Keeps the index fresh in the background.
    public func start() {
        guard syncLoop == nil else { return }
        syncLoop = Task {
            while !Task.isCancelled {
                await sync()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    public func setLocalModels(_ enabled: Bool) {
        localModels = enabled
    }

    public func stats() -> MemoryStats {
        (try? index.stats()) ?? MemoryStats(notes: 0, chunks: 0, embedded: 0)
    }

    // MARK: Indexing

    public func sync() async {
        if lastSync == nil {
            try? index.keepOnly(vaults: sources(.all))
            vectors = nil
        }
        indexVault()
        indexKnowledge()
        indexJobs()
        await embedPending()
        lastSync = .now
    }

    /// Re-indexes job capsules right after a job changes, instead of waiting for the next sync.
    public func refreshJobs() async {
        indexJobs()
        await embedPending()
    }

    private func indexVault() {
        let root = vault.url.standardizedFileURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        let known = (try? index.knownNotes(vault: vault.name)) ?? [:]
        var seen = Set<String>()
        while let url = walker.nextObject() as? URL {
            let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if vault.exclude.contains(relative) { walker.skipDescendants() }
                continue
            }
            // Large files are attachments or exports, not notes worth searching.
            guard url.pathExtension == "md", (values?.fileSize ?? 0) < 400_000 else { continue }
            seen.insert(relative)
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            if known[relative] == mtime { continue }
            indexVaultFile(relative, mtime: mtime)
        }
        for path in known.keys where !seen.contains(path) {
            try? index.remove(vault: vault.name, path: path)
            vectors = nil
        }
    }

    private func indexVaultFile(_ relative: String, mtime: Double? = nil) {
        let url = vault.url.appending(path: relative)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            try? index.remove(vault: vault.name, path: relative)
            return
        }
        let modified = mtime ?? ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        try? index.replace(vault: vault.name, path: relative, title: url.deletingPathExtension().lastPathComponent,
                           mtime: modified, chunks: MarkdownChunker.chunks(text))
        vectors = nil
    }

    private func indexKnowledge() {
        let entries = (try? store.knowledge()) ?? []
        reconcile(source: Self.knowledgeSource, items: entries.compactMap { entry in
            entry.id.map { (String($0), entry.title, entry.updatedAt, MarkdownChunker.chunks(entry.content)) }
        })
    }

    /// True for a job in an isolated folder: memory is off for it, and it stays out of memory.
    public nonisolated func isolates(_ job: Job?) -> Bool {
        isolation.isolates(job?.cwd)
    }

    private func indexJobs() {
        let jobs = ((try? store.jobsWithCapsule()) ?? []).filter { !isolates($0) }
        reconcile(source: Self.jobSource, items: jobs.compactMap { job in
            job.capsule.map { (job.id, job.title, job.updatedAt, [NoteChunk(heading: "", text: $0)]) }
        })
    }

    /// Brings one SQLite-backed namespace of the index in line with its rows.
    private func reconcile(source: String, items: [(path: String, title: String, updated: Date, chunks: [NoteChunk])]) {
        let known = (try? index.knownNotes(vault: source)) ?? [:]
        for item in items where known[item.path] != item.updated.timeIntervalSince1970 {
            try? index.replace(vault: source, path: item.path, title: item.title,
                               mtime: item.updated.timeIntervalSince1970, chunks: item.chunks)
            vectors = nil
        }
        let current = Set(items.map(\.path))
        for path in known.keys where !current.contains(path) {
            try? index.remove(vault: source, path: path)
            vectors = nil
        }
    }

    private func embedPending() async {
        guard localModels else { return }
        if let paused = embeddingsPausedUntil, paused > .now { return }
        while let batch = try? index.pendingEmbeddings(limit: 32), !batch.isEmpty {
            // Long chunks are cut: the embedding model's window is small and the start says what it is about.
            let inputs = batch.map { chunk in
                CapsuleWriter.clip("title: \(chunk.title) | text: " + (chunk.heading.isEmpty ? "" : chunk.heading + "\n") + chunk.text, 2000)
            }
            do {
                let computed = try await client.embed(model: embeddingModel, inputs: inputs)
                try index.setEmbeddings(zip(batch, computed).map { ($0.id, Self.normalized($1)) })
                vectors = nil
            } catch {
                // One chunk the server rejects must not hold back every chunk after it: one at a time,
                // the ones that fail get an empty vector and are found by text only.
                var done: [(id: Int64, vector: [Float])] = []
                var rejected: [Int64] = []
                for (chunk, input) in zip(batch, inputs) {
                    if let vector = try? await client.embed(model: embeddingModel, inputs: [input]).first {
                        done.append((chunk.id, Self.normalized(vector)))
                    } else {
                        rejected.append(chunk.id)
                    }
                }
                guard !done.isEmpty else {
                    Log.warn("embeddings unavailable, searching by text only for now: \(error.localizedDescription)")
                    embeddingsPausedUntil = Date.now.addingTimeInterval(600)
                    return
                }
                try? index.setEmbeddings(done + rejected.map { ($0, []) })
                vectors = nil
            }
        }
    }

    // MARK: Search and read

    private func sources(_ scope: MemoryScope) -> [String] {
        switch scope {
        case .all: [vault.name, Self.knowledgeSource, Self.jobSource]
        case .personal: [vault.name]
        case .agent: [Self.knowledgeSource, Self.jobSource]
        }
    }

    public func search(_ query: String, scope: MemoryScope = .all, limit: Int = 8) async -> [MemoryHit] {
        if lastSync == nil { await sync() }
        let namespaces = sources(scope)
        // Reciprocal rank fusion of the text ranking and the embedding ranking.
        var scores: [Int64: Double] = [:]
        if let fts = MarkdownChunker.ftsQuery(query), let ids = try? index.textSearch(fts, vaults: namespaces, limit: 40) {
            for (rank, id) in ids.enumerated() { scores[id, default: 0] += 1 / (60 + Double(rank)) }
        }
        if localModels, embeddingsPausedUntil.map({ $0 < .now }) ?? true,
           let raw = try? await client.embed(model: embeddingModel, inputs: ["task: search result | query: \(query)"]).first {
            let probe = Self.normalized(raw)
            let ranked = loadVectors()
                .filter { namespaces.contains($0.vault) }
                .map { ($0.id, Self.dot($0.vector, probe)) }
                .sorted { $0.1 > $1.1 }
                .prefix(40)
            for (rank, item) in ranked.enumerated() { scores[item.0, default: 0] += 1 / (60 + Double(rank)) }
        }
        let top = scores.sorted { $0.value > $1.value }.prefix(limit * 3).map(\.key)
        let chunks = (try? index.chunks(ids: top)) ?? [:]
        var hits: [MemoryHit] = []
        var perEntry: [String: Int] = [:]
        for id in top {
            guard let chunk = chunks[id] else { continue }
            let hit = hitFor(chunk, score: scores[id] ?? 0)
            guard perEntry[hit.reference, default: 0] < 2 else { continue }
            perEntry[hit.reference, default: 0] += 1
            hits.append(hit)
            if hits.count == limit { break }
        }
        return hits
    }

    private func hitFor(_ chunk: MemoryIndex.Chunk, score: Double) -> MemoryHit {
        let (source, reference): (MemorySource, String) = switch chunk.vault {
        case Self.knowledgeSource: (.knowledge, "knowledge/\(chunk.path)")
        case Self.jobSource: (.job, "job/\(chunk.path)")
        default: (.vault, "\(chunk.vault)/\(chunk.path)")
        }
        return MemoryHit(source: source, reference: reference, title: chunk.title, heading: chunk.heading,
                         snippet: String(chunk.text.prefix(400)), score: score)
    }

    /// Reads a vault note (`Notes/...`), a knowledge entry (`knowledge/12`) or a job capsule (`job/abc12345`).
    public func read(_ reference: String) throws -> String {
        if reference.hasPrefix("knowledge/") {
            guard let id = Int64(reference.dropFirst("knowledge/".count)), let entry = try store.knowledge(id: id) else {
                throw KatusError("\(reference) not found")
            }
            return "# \(entry.title)\n\n\(entry.content)"
        }
        if reference.hasPrefix("job/") {
            guard let job = try store.job(String(reference.dropFirst("job/".count))), !job.isPrivate, !isolates(job) else {
                throw KatusError("\(reference) not found")
            }
            return "# \(job.title)\n\n\(job.capsule ?? "No capsule yet.")"
        }
        return try files.read(reference)
    }

    private func loadVectors() -> [(id: Int64, vault: String, vector: [Float])] {
        if let vectors { return vectors }
        let loaded = (try? index.embeddings()) ?? []
        vectors = loaded
        return loaded
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(vector, 1, &norm, vDSP_Length(vector.count))
        let length = norm.squareRoot()
        return length > 0 ? vector.map { $0 / length } : vector
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    // MARK: Writing

    /// Saves a durable memory. Facts about the user go to their vault (`memoria/`, appended when the
    /// note exists, committed to git); anything else becomes agent knowledge in SQLite.
    @discardableResult
    public func write(title: String, content: String, aboutUser: Bool, jobID: String? = nil) throws -> String {
        let name = VaultFiles.fileName(title)
        guard !name.isEmpty else { throw KatusError("a memory needs a title") }
        let body = VaultFiles.plain(content).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw KatusError("a memory needs content") }

        guard aboutUser else {
            let entry = try store.remember(title: name, content: body, jobID: jobID)
            indexKnowledge()
            Task { await embedPending() }
            return "knowledge/\(entry.id ?? 0)"
        }

        let relative = "memoria/\(name).md"
        let reference = "\(vault.name)/\(relative)"
        let text: String
        if let existing = try? files.read(reference) {
            text = existing.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + body + "\n"
        } else {
            var frontmatter = "criado: \(Self.day(.now))\ntags: [memoria]\norigem: katus"
            if let jobID { frontmatter += "\nkatus_id: \(jobID)" }
            text = "---\n\(frontmatter)\n---\n\n# \(name)\n\n\(body)\n"
        }
        try files.write(reference, content: text)
        files.commit(vault, paths: [relative], message: "memoria: \(name)")
        indexVaultFile(relative)
        Task { await embedPending() }
        return reference
    }

    public func knowledge() -> [Knowledge] {
        (try? store.knowledge()) ?? []
    }

    public func forget(knowledge id: Int64) throws {
        guard try store.forget(knowledge: id) else { throw KatusError("knowledge \(id) not found") }
        indexKnowledge()
    }

    // MARK: Proposals

    static let proposalInstructions = """
    You review a finished job and decide whether anything in it should be remembered for future jobs. \
    Only two kinds of things qualify: facts the user stated about themselves (preferences, decisions, personal or professional context), \
    and durable conventions about their projects, tools or workflow. Ignore the task's own content, temporary details, \
    anything you would have to guess, and anything generic. Most jobs have nothing worth remembering: return an empty list then. \
    At most 2 items. Write title and content in Brazilian Portuguese; content is one or two short sentences. \
    Set about_user to true only for facts about the user.
    """

    static let proposalSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "items": .object([
                "type": .string("array"),
                "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string")]),
                        "content": .object(["type": .string("string")]),
                        "about_user": .object(["type": .string("boolean")]),
                    ]),
                    "required": .array([.string("title"), .string("content"), .string("about_user")]),
                    "additionalProperties": .bool(false),
                ]),
            ]),
        ]),
        "required": .array([.string("items")]),
        "additionalProperties": .bool(false),
    ])

    /// Asks the local model for memories worth keeping; they wait for the user's decision.
    /// Returns how many were queued.
    @discardableResult
    public func proposeMemories(after job: Job, events: [Event]) async -> Int {
        guard proposeEnabled, localModels, !job.isPrivate, !isolates(job), job.status == .done else { return 0 }
        let request = events.last { $0.kind == .input }?.text ?? ""
        let reply = events.last { $0.kind == .reply }?.text ?? ""
        let turn = """
        Job capsule:
        \(job.capsule ?? "(none)")

        Latest request:
        \(Self.clip(request, 2000))

        Latest reply:
        \(Self.clip(reply, 2000))
        """
        guard let raw = try? await client.complete(
            model: writerModel,
            messages: [ChatMessage(role: "system", content: Self.proposalInstructions), ChatMessage(role: "user", content: turn)],
            schema: Self.proposalSchema, maxTokens: 500, timeout: 120),
              let items = JSONValue.parse(raw)?["items"]?.array else { return 0 }

        var queued = 0
        for item in items.prefix(2) {
            guard let title = item["title"]?.string, let content = item["content"]?.string else { continue }
            let name = VaultFiles.fileName(title)
            guard !name.isEmpty,
                  (try? store.isKnownTitle(name)) == false,
                  (try? files.read("\(vault.name)/memoria/\(name).md")) == nil,
                  await !isAlreadyKnown("\(title)\n\(content)") else { continue }
            if (try? store.insert(Proposal(title: name, content: content.trimmingCharacters(in: .whitespacesAndNewlines),
                                           aboutUser: item["about_user"]?.bool ?? false, jobID: job.id))) != nil {
                queued += 1
            }
        }
        return queued
    }

    /// True when the vault or the knowledge already says nearly the same thing.
    /// Job capsules are ignored: the job that produced the proposal always matches itself.
    private func isAlreadyKnown(_ text: String, threshold: Float = 0.68) async -> Bool {
        guard let raw = try? await client.embed(model: embeddingModel, inputs: ["title: none | text: \(text)"]).first else {
            return false
        }
        let probe = Self.normalized(raw)
        return loadVectors().contains { $0.vault != Self.jobSource && Self.dot($0.vector, probe) >= threshold }
    }

    public func proposals() -> [Proposal] {
        (try? store.pendingProposals()) ?? []
    }

    /// Approving saves the memory where it belongs; either way it leaves the queue.
    public func resolve(proposal id: Int64, approve: Bool) throws {
        guard let proposal = try store.proposal(id: id), proposal.status == .pending else {
            throw KatusError("proposal \(id) is not waiting for review")
        }
        if approve {
            try write(title: proposal.title, content: proposal.content, aboutUser: proposal.aboutUser, jobID: proposal.jobID)
        }
        try store.setStatus(approve ? .approved : .discarded, proposal: id)
    }

    // MARK: Formatting

    static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
