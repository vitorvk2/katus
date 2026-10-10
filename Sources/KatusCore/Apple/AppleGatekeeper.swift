import Foundation
import FoundationModels

/// The gatekeeper on Apple Intelligence: the system's on-device model, no oMLX memory needed.
/// It answers with the same verdict as the Gemma gatekeeper and gets the same instructions.
public struct AppleGatekeeper: Sendable {
    public init() {}

    public static var isAvailable: Bool {
        SystemLanguageModel.default.availability == .available
    }

    /// The schema is built per call so the destination choices match the agents that are on.
    static func schema(available: Set<Destination>) throws -> GenerationSchema {
        let names = Destination.allCases.filter { available.contains($0) }.map(\.rawValue)
        let destination = DynamicGenerationSchema(name: "Destination", anyOf: names)
        let verdict = DynamicGenerationSchema(name: "Verdict", properties: [
            DynamicGenerationSchema.Property(name: "destination", description: "Where the request goes",
                                             schema: DynamicGenerationSchema(referenceTo: "Destination")),
            DynamicGenerationSchema.Property(name: "confidence", description: "From 0 to 1",
                                             schema: DynamicGenerationSchema(type: Double.self)),
            DynamicGenerationSchema.Property(name: "sensitive", description: "True when the request contains personal data",
                                             schema: DynamicGenerationSchema(type: Bool.self)),
            DynamicGenerationSchema.Property(name: "title", description: "Up to 6 words in the request's language",
                                             schema: DynamicGenerationSchema(type: String.self)),
        ])
        return try GenerationSchema(root: verdict, dependencies: [destination])
    }

    public func decide(_ text: String, continuing: Job?, corrections: [Decision],
                       available: Set<Destination>) async throws -> GatekeeperVerdict {
        guard Self.isAvailable else { throw KatusError("Apple Intelligence is not available on this Mac") }
        let instructions = Gatekeeper.systemPrompt(continuing: continuing, corrections: corrections, available: available)
        let content = try await AppleModel.respond(instructions: instructions, to: text, schema: Self.schema(available: available),
                                                   maxTokens: 120, timeout: .seconds(20))
        let name = try content.value(String.self, forProperty: "destination")
        guard let destination = Destination(rawValue: name) else { throw KatusError("Apple gatekeeper chose \(name)") }
        return GatekeeperVerdict(destination: destination,
                                 confidence: (try? content.value(Double.self, forProperty: "confidence")) ?? 0.5,
                                 sensitive: (try? content.value(Bool.self, forProperty: "sensitive")) ?? false,
                                 title: (try? content.value(String.self, forProperty: "title")) ?? "")
    }
}
