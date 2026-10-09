import ArgumentParser
import Foundation
import KatusCore

struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the memory tools over MCP (stdio). Agents launched by the engine start this themselves."
    )

    func run() async throws {
        await MCPServer().run()
    }
}

struct Memory: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Search and manage the long-term memory.",
        subcommands: [Search.self, Sync.self, Review.self, Approve.self, Discard.self, Knowledge.self, Add.self, Forget.self]
    )

    struct Search: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Search your vault, agent knowledge and earlier jobs.")

        @Option(name: .shortAndLong, help: "all, personal (your vault) or agent (knowledge and jobs).")
        var scope: MemoryScope = .all

        @Argument(parsing: .remaining, help: "What to look for.")
        var words: [String]

        func run() async throws {
            var request = Request(op: .memorySearch)
            request.query = words.joined(separator: " ")
            request.scope = scope
            let hits = try await EngineClient().call(request).hits ?? []
            if hits.isEmpty { return print("Nothing found.") }
            for hit in hits {
                print(Terminal.bold(hit.reference) + (hit.heading.isEmpty ? "" : "  > \(hit.heading)"))
                print(hit.snippet.replacing("\n", with: " ").prefix(220) + "\n")
            }
        }
    }

    struct Sync: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Re-index now.")

        func run() async throws {
            guard let stats = try await EngineClient().call(Request(op: .memorySync)).memory else { return }
            print("\(stats.notes) entries, \(stats.chunks) sections, \(stats.embedded) with embeddings.")
        }
    }

    struct Review: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List memories the local model proposed.")

        func run() async throws {
            let proposals = try await EngineClient().call(Request(op: .proposals)).proposals ?? []
            if proposals.isEmpty { return print("Nothing to review.") }
            for proposal in proposals {
                let destination = proposal.aboutUser ? "goes to your vault" : "becomes agent knowledge"
                print(Terminal.bold("#\(proposal.id ?? 0) \(proposal.title)") + "  (\(destination))")
                print(proposal.content + "\n")
            }
            print(Terminal.dim("katus memory approve <n>  or  katus memory discard <n>"))
        }
    }

    struct Approve: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Keep a proposed memory.")

        @Argument(help: "Number shown by `katus memory review`.")
        var id: Int64

        func run() async throws {
            try await Memory.resolve(id, approve: true)
            print("Saved.")
        }
    }

    struct Discard: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Drop a proposed memory.")

        @Argument(help: "Number shown by `katus memory review`.")
        var id: Int64

        func run() async throws {
            try await Memory.resolve(id, approve: false)
            print("Discarded.")
        }
    }

    struct Knowledge: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List what agents learned.")

        func run() async throws {
            let entries = try await EngineClient().call(Request(op: .knowledge)).knowledge ?? []
            if entries.isEmpty { return print("No knowledge yet.") }
            for entry in entries {
                print(Terminal.bold("#\(entry.id ?? 0) \(entry.title)"))
                print(entry.content + "\n")
            }
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Teach the agents something (kept by Katus, not in your vault).")

        @Argument(help: "Short title.")
        var title: String

        @Argument(help: "What to remember.")
        var content: String

        func run() async throws {
            var request = Request(op: .memoryWrite)
            request.title = title
            request.content = content
            request.aboutUser = false
            let reference = try await EngineClient().call(request).text ?? ""
            print("Saved as \(reference).")
        }
    }

    struct Forget: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a knowledge entry.")

        @Argument(help: "Number shown by `katus memory knowledge`.")
        var id: Int64

        func run() async throws {
            var request = Request(op: .forgetKnowledge)
            request.itemID = id
            _ = try await EngineClient().call(request)
            print("Forgotten.")
        }
    }

    static func resolve(_ id: Int64, approve: Bool) async throws {
        var request = Request(op: .resolveProposal)
        request.itemID = id
        request.approve = approve
        _ = try await EngineClient().call(request)
    }
}

extension MemoryScope: ExpressibleByArgument {}
