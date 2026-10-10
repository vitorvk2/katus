import Foundation
import FoundationModels

/// A katus tool as Apple Intelligence calls it. Its arguments are described by a schema built from the
/// tool's JSON schema, and arrive as generated content that is read back as JSON.
struct AppleKatusTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let toolbox: KatusToolbox
    /// Tells the timeline a call starts (name, detail) and ends (nil).
    let report: @Sendable (_ call: (name: String, detail: String)?) -> Void

    func call(arguments: GeneratedContent) async throws -> String {
        let json = JSONValue.parse(Data(arguments.jsonString.utf8)) ?? .object([:])
        report((name, summarize(json)))
        defer { report(nil) }
        return await toolbox.call(name, json)
    }

    static func all(_ toolbox: KatusToolbox, report: @escaping @Sendable ((name: String, detail: String)?) -> Void) -> [AppleKatusTool] {
        toolbox.definitions.compactMap { definition in
            guard let name = definition["name"]?.string,
                  let parameters = try? schema(name, definition["inputSchema"] ?? .object([:])) else { return nil }
            return AppleKatusTool(name: name, description: definition["description"]?.string ?? "", parameters: parameters,
                                  toolbox: toolbox, report: report)
        }
    }

    static func schema(_ name: String, _ json: JSONValue) throws -> GenerationSchema {
        let required = Set(json["required"]?.array?.compactMap(\.string) ?? [])
        let properties = (json["properties"]?.object ?? [:]).sorted { $0.key < $1.key }.map { key, spec in
            DynamicGenerationSchema.Property(name: key, description: spec["description"]?.string,
                                             schema: dynamic(spec, path: "\(name).\(key)"), isOptional: !required.contains(key))
        }
        return try GenerationSchema(root: DynamicGenerationSchema(name: name, properties: properties), dependencies: [])
    }

    static func dynamic(_ spec: JSONValue, path: String) -> DynamicGenerationSchema {
        if let choices = spec["enum"]?.array?.compactMap(\.string), !choices.isEmpty {
            return DynamicGenerationSchema(name: path, anyOf: choices)
        }
        switch spec["type"]?.string {
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "array": return DynamicGenerationSchema(arrayOf: dynamic(spec["items"] ?? .object(["type": .string("string")]), path: path + "[]"))
        default: return DynamicGenerationSchema(type: String.self)
        }
    }
}
