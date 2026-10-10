import Foundation
import FoundationModels

/// The on-device model that judges the calls the instant rules do not recognize.
/// Apple Intelligence or Gemma, in the order chosen for the gatekeeper, each covering for the other.
public struct GuardClassifier: Sendable {
    let client: OpenAIClient
    let gemma: String

    public init(client: OpenAIClient, gemma: String) {
        self.client = client
        self.gemma = gemma
    }

    static let instructions = """
    You guard an AI agent that works for the user without asking for permission. Decide whether the action below may run now, or whether the user should see it first.
    - allow: routine work toward the user's request, anything reversible, anything confined to the job's folder (the agent works in its own copy of the project).
    - ask: irreversible or outward-facing actions the user did not explicitly request: sending emails or messages, publishing, deploying, payments, deleting or overwriting data outside the job's folder, changing production systems or accounts, exposing secrets. Also ask when the action touches what a folder rule talks about.
    Folder rules name specific targets: a rule about the main branch says nothing about other branches. If the user's request explicitly asks for exactly this action and no folder rule talks about it, allow it. When unsure, ask. The reason is one short sentence in English.
    """

    static func prompt(_ call: ToolCall, context: GuardContext) -> String {
        var parts = ["User's request:\n\(clip(context.request, 1200))"]
        parts.append("Job folder: \(context.workdir)" + (context.folder.map { " (a copy of \($0))" } ?? ""))
        if !context.policy.notes.isEmpty {
            parts.append("Folder rules:\n" + clip(context.policy.notes.map { "- \($0)" }.joined(separator: "\n"), 1200))
        }
        if !context.policy.instructions.isEmpty {
            parts.append("Project instructions for agents (excerpt):\n\(context.policy.instructions)")
        }
        // Head and tail: a push at the end of a long command line must still be seen.
        parts.append("Action: \(call.tool)\n\(CapsuleWriter.clip(call.detail, 1200))")
        return parts.joined(separator: "\n\n")
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    public func classify(_ call: ToolCall, context: GuardContext, preferred: OnDeviceModel, gemmaAllowed: Bool) async -> GuardVerdict? {
        var order: [OnDeviceModel] = preferred == .apple ? [.apple, .gemma] : [.gemma, .apple]
        if !gemmaAllowed { order.removeAll { $0 == .gemma } }
        let prompt = Self.prompt(call, context: context)
        for model in order {
            do {
                let (decision, reason) = model == .apple ? try await onApple(prompt) : try await onGemma(prompt)
                return GuardVerdict(decision: decision, reason: reason, source: .classifier)
            } catch {
                Log.warn("guard on \(model.rawValue) failed: \(error.localizedDescription)")
            }
        }
        return nil
    }

    private func onApple(_ prompt: String) async throws -> (GuardDecision, String) {
        guard AppleGatekeeper.isAvailable else { throw KatusError("Apple Intelligence is not available") }
        let decision = DynamicGenerationSchema(name: "Decision", anyOf: ["allow", "ask"])
        let verdict = DynamicGenerationSchema(name: "Verdict", properties: [
            DynamicGenerationSchema.Property(name: "decision", schema: DynamicGenerationSchema(referenceTo: "Decision")),
            DynamicGenerationSchema.Property(name: "reason", schema: DynamicGenerationSchema(type: String.self)),
        ])
        let schema = try GenerationSchema(root: verdict, dependencies: [decision])
        let content = try await AppleModel.respond(instructions: Self.instructions, to: prompt, schema: schema,
                                                   maxTokens: 100, timeout: .seconds(20))
        let name = try content.value(String.self, forProperty: "decision")
        guard let parsed = GuardDecision(rawValue: name) else { throw KatusError("guard answered \(name)") }
        return (parsed, (try? content.value(String.self, forProperty: "reason")) ?? "")
    }

    private func onGemma(_ prompt: String) async throws -> (GuardDecision, String) {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "decision": .object(["type": .string("string"), "enum": .array(["allow", "ask"].map { .string($0) })]),
                "reason": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("decision"), .string("reason")]),
            "additionalProperties": .bool(false),
        ])
        let raw = try await client.complete(model: gemma, messages: [
            ChatMessage(role: "system", content: Self.instructions),
            ChatMessage(role: "user", content: prompt),
        ], schema: schema, maxTokens: 160, timeout: 30)
        guard let json = JSONValue.parse(raw), let parsed = json["decision"]?.string.flatMap(GuardDecision.init(rawValue:)) else {
            throw KatusError("guard returned \(raw.prefix(120))")
        }
        return (parsed, json["reason"]?.string ?? "")
    }
}
