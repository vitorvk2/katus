import Foundation
import Testing
@testable import KatusCore

@Suite struct ToolboxTests {
    @Test func everyToolBecomesAnAppleTool() {
        let toolbox = KatusToolbox(jobID: "j1", run: "r1", personal: true)
        let tools = AppleKatusTool.all(toolbox) { _ in }
        #expect(tools.count == MCPServer.tools.count)
        #expect(tools.map(\.name).contains("memory_search") && tools.map(\.name).contains("schedule_create"))
    }

    @Test func toolsAreOfferedInOpenAIsForm() throws {
        let tools = try #require(KatusToolbox(jobID: "j1", run: "r1", personal: true).openAI.array)
        let search = try #require(tools.first { $0["function"]?["name"]?.string == "memory_search" })
        #expect(search["type"]?.string == "function")
        #expect(search["function"]?["parameters"]?["required"]?.array?.first?.string == "query")
    }

    @Test func anImpersonalAgentCannotOpenTheVault() async {
        let server = MCPServer(jobID: "j1", runID: "r1", personal: false)
        let note = await server.callTool("memory_read", arguments: .object(["reference": .string("Notes/projetos/Viagem.md")]))
        #expect(note.failed && note.text.contains("not open"))
    }
}
