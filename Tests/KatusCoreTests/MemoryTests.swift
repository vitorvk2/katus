import Foundation
import Testing
@testable import KatusCore

@Suite struct MemoryTests {
    @Test func chunksFollowHeadingsAndSkipFrontmatter() {
        let note = """
        ---
        criado: 2026-10-09
        tags: [memoria]
        ---

        # Perfil

        Intro.

        ## Stack

        Swift e Go.

        ```
        # não é título
        ```
        """
        let chunks = MarkdownChunker.chunks(note)
        #expect(chunks.map(\.heading) == ["Perfil", "Stack"])
        #expect(chunks[1].text.contains("# não é título"))
        #expect(MarkdownChunker.frontmatter(of: note)["criado"] == "2026-10-09")
        #expect(!MarkdownChunker.body(of: note).contains("tags:"))
    }

    @Test func longSectionsAreSplit() {
        let paragraph = String(repeating: "palavra ", count: 120)
        let chunks = MarkdownChunker.chunks("# T\n\n\(paragraph)\n\n\(paragraph)\n\n\(paragraph)", maxCharacters: 1400)
        #expect(chunks.count == 3)
        #expect(chunks.allSatisfy { $0.text.count <= 1400 })
    }

    @Test func ftsQueryDropsStopWords() {
        #expect(MarkdownChunker.ftsQuery("qual é a stack do monitor?") == "\"stack\"* OR \"monitor\"*")
        #expect(MarkdownChunker.ftsQuery("de a o") == nil)
    }

    @Test func vaultPathsCannotEscape() throws {
        let vault = Config.Vault(name: "Notes", path: "/tmp/katus-vault-test", writable: ["memoria"], exclude: [])
        let files = VaultFiles(vaults: [vault])
        #expect(try files.resolve("Notes/memoria/Nota.md").relative == "memoria/Nota.md")
        #expect(throws: KatusError.self) { _ = try files.resolve("Notes/../segredo.md") }
        #expect(throws: KatusError.self) { _ = try files.resolve("Outro/nota.md") }
        #expect(files.canWrite(vault, relative: "memoria/Nota.md"))
        #expect(!files.canWrite(vault, relative: "pessoal/diario/hoje.md"))
    }

    @Test func isolatedFoldersCoverTheirInsideAndSymlinks() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "katus-iso-\(UUID().uuidString)")
        let work = base.appending(path: "work/acme/api")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appending(path: "home"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: base.appending(path: "home/notes"), withDestinationURL: base.appending(path: "work/acme"))
        defer { try? FileManager.default.removeItem(at: base) }
        let vault = Config.Vault(name: "Notes", path: base.appending(path: "vault").path, writable: ["memoria"], exclude: [])
        let memory = Config.Memory(vault: vault, proposeMemories: true, isolatedFolders: [base.appending(path: "work").path])
        #expect(memory.isolates(base.appending(path: "work").path))
        #expect(memory.isolates(work.path))
        #expect(memory.isolates(base.appending(path: "home/notes").path))
        #expect(!memory.isolates(base.appending(path: "workshop").path))
        #expect(!memory.isolates(base.appending(path: "home").path))
        #expect(!memory.isolates(nil))
        #expect(!Config.Memory(vault: vault, proposeMemories: true, isolatedFolders: []).isolates(work.path))
    }

    @Test func titlesAndTextFollowVaultRules() {
        #expect(VaultFiles.fileName("Stack: Swift/Go #dev") == "Stack Swift Go dev")
        #expect(VaultFiles.plain("Rápido — e direto") == "Rápido, e direto")
    }

    @Test func indexFindsNotesWithoutAccents() throws {
        let index = try MemoryIndex(path: FileManager.default.temporaryDirectory.appending(path: "katus-index-\(UUID().uuidString).sqlite"))
        try index.replace(vault: "Notes", path: "memoria/Viagem.md", title: "Viagem", mtime: 1,
                          chunks: [NoteChunk(heading: "Japão", text: "Reserva de hotel e passagem de trem para Tóquio.")])
        try index.replace(vault: "Katus", path: "conhecimento/Testes.md", title: "Testes", mtime: 1,
                          chunks: [NoteChunk(heading: "", text: "Rodar swift test fora do sandbox.")])
        let query = try #require(MarkdownChunker.ftsQuery("toquio japao"))
        let ids = try index.textSearch(query, vaults: ["Notes", "Katus"], limit: 10)
        #expect(ids.count == 1)
        #expect(try index.textSearch(query, vaults: ["Katus"], limit: 10).isEmpty)
        #expect(try index.stats() == MemoryStats(notes: 2, chunks: 2, embedded: 0))
        try index.remove(vault: "Notes", path: "memoria/Viagem.md")
        #expect(try index.textSearch(query, vaults: ["Notes"], limit: 10).isEmpty)
    }

    @Test func mcpAnswersInitializeAndListsTools() async throws {
        let server = MCPServer()
        let initialize = try #require(await server.handle(.object([
            "jsonrpc": .string("2.0"), "id": .number(1), "method": .string("initialize"),
            "params": .object(["protocolVersion": .string("2025-06-18")]),
        ])))
        #expect(initialize["result"]?["serverInfo"]?["name"]?.string == "katus")
        #expect(initialize["result"]?["protocolVersion"]?.string == "2025-06-18")

        let list = try #require(await server.handle(.object(["jsonrpc": .string("2.0"), "id": .number(2), "method": .string("tools/list")])))
        let names = list["result"]?["tools"]?.array?.compactMap { $0["name"]?.string }
        #expect(names == ["telegram_send_file", "memory_search", "memory_read", "memory_write", "job_context", "recent_jobs",
                          "schedule_create", "schedule_list", "schedule_delete"])

        #expect(await server.handle(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")])) == nil)
        let unknown = try #require(await server.handle(.object(["jsonrpc": .string("2.0"), "id": .number(3), "method": .string("nope")])))
        #expect(unknown["error"]?["code"]?.int == -32601)
    }
}
