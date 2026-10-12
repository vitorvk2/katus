import Foundation

/// The katus tools for agents that call functions themselves (the oMLX models, OpenRouter, Apple
/// Intelligence): the ones Claude and Codex reach through `katus mcp`, run in the engine's process.
public struct KatusToolbox: Sendable {
    let server: MCPServer
    /// In MCP's form: name, description and the JSON schema of the arguments.
    public let definitions: [JSONValue]

    public init(jobID: String, run: String, personal: Bool) {
        server = MCPServer(jobID: jobID, runID: run, personal: personal)
        definitions = MCPServer.tools(for: jobID)
    }

    public func call(_ name: String, _ arguments: JSONValue) async -> String {
        let result = await server.callTool(name, arguments: arguments)
        return result.failed ? "Error: \(result.text)" : result.text
    }

    /// The tools in OpenAI's `tools` format.
    var openAI: JSONValue {
        .array(definitions.map { tool in
            .object(["type": .string("function"), "function": .object([
                "name": tool["name"] ?? .string(""),
                "description": tool["description"] ?? .string(""),
                "parameters": tool["inputSchema"] ?? .object([:]),
            ])])
        })
    }
}
