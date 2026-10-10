import Foundation

/// Minimal client for OpenAI-compatible endpoints (oMLX and OpenRouter).
public struct OpenAIClient: Sendable {
    public enum StreamEvent: Sendable {
        case delta(String)
        case usage(input: Int, output: Int)
        /// A function the model calls, once its arguments have all come in.
        case toolCall(id: String, name: String, arguments: String)
    }

    public let baseURL: URL
    public let apiKey: String?
    public let extraHeaders: [String: String]

    public init(baseURL: URL, apiKey: String?, extraHeaders: [String: String] = [:]) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.extraHeaders = extraHeaders
    }

    private func request(_ path: String, body: JSONValue?, timeout: TimeInterval) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appending(path: path))
        req.timeoutInterval = timeout
        if let apiKey { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        return req
    }

    private static func messagesJSON(_ messages: [ChatMessage]) -> JSONValue {
        .array(messages.map { .object(["role": .string($0.role), "content": .string($0.content)]) })
    }

    private static func check(_ response: URLResponse, body: () async throws -> String) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        let text = (try? await body()) ?? ""
        throw AgentError(message: "HTTP \(http.statusCode): \(text.prefix(500))", rateLimited: http.statusCode == 429)
    }

    /// Non-streaming completion. With `schema`, asks for structured JSON output.
    public func complete(
        model: String,
        messages: [ChatMessage],
        schema: JSONValue? = nil,
        maxTokens: Int = 512,
        temperature: Double = 0,
        timeout: TimeInterval = 120
    ) async throws -> String {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": Self.messagesJSON(messages),
            "max_tokens": .number(Double(maxTokens)),
            "temperature": .number(temperature),
        ]
        if let schema {
            body["response_format"] = .object([
                "type": .string("json_schema"),
                "json_schema": .object(["name": .string("output"), "strict": .bool(true), "schema": schema]),
            ])
        }
        let req = try request("chat/completions", body: .object(body), timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        try await Self.check(response) { String(decoding: data, as: UTF8.self) }
        guard let content = JSONValue.parse(data)?["choices"]?.array?.first?["message"]?["content"]?.string else {
            throw KatusError("unexpected completion response: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        return content
    }

    /// Streaming completion over server-sent events.
    public func stream(model: String, messages: [ChatMessage], maxTokens: Int? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        chat(model: model, messages: Self.messagesJSON(messages).array ?? [], tools: nil, maxTokens: maxTokens)
    }

    /// Streaming completion with messages in OpenAI's own form, so they can carry tool calls and their
    /// results; with `tools`, the model may call them, and each call comes once it is whole.
    public func chat(model: String, messages: [JSONValue], tools: JSONValue?, maxTokens: Int? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var body: [String: JSONValue] = [
                        "model": .string(model),
                        "messages": .array(messages),
                        "stream": .bool(true),
                        "stream_options": .object(["include_usage": .bool(true)]),
                    ]
                    if let tools { body["tools"] = tools }
                    if let maxTokens { body["max_tokens"] = .number(Double(maxTokens)) }
                    let req = try request("chat/completions", body: .object(body), timeout: 900)
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    try await Self.check(response) {
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        return text
                    }
                    // Tool calls arrive in pieces, by index: the name first, the arguments a bit at a time.
                    var calls: [Int: (id: String, name: String, arguments: String)] = [:]
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let json = JSONValue.parse(payload) else { continue }
                        if let error = json["error"] {
                            throw AgentError(message: error["message"]?.string ?? error.compactText, rateLimited: error["code"]?.int == 429)
                        }
                        let delta = json["choices"]?.array?.first?["delta"]
                        if let text = delta?["content"]?.string, !text.isEmpty {
                            continuation.yield(.delta(text))
                        }
                        for piece in delta?["tool_calls"]?.array ?? [] {
                            let index = piece["index"]?.int ?? calls.count
                            var call = calls[index] ?? ("", "", "")
                            if let id = piece["id"]?.string, !id.isEmpty { call.id = id }
                            if let name = piece["function"]?["name"]?.string { call.name += name }
                            if let arguments = piece["function"]?["arguments"]?.string { call.arguments += arguments }
                            calls[index] = call
                        }
                        if let usage = json["usage"], usage != .null {
                            continuation.yield(.usage(input: usage["prompt_tokens"]?.int ?? 0, output: usage["completion_tokens"]?.int ?? 0))
                        }
                    }
                    for index in calls.keys.sorted() {
                        guard let call = calls[index], !call.name.isEmpty else { continue }
                        continuation.yield(.toolCall(id: call.id.isEmpty ? "call_\(index)" : call.id, name: call.name,
                                                     arguments: call.arguments.isEmpty ? "{}" : call.arguments))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Speech to text through a chat model that accepts audio input (WAV).
    public func transcribe(model: String, wav: Data, instructions: String, timeout: TimeInterval = 120) async throws -> String {
        let content: JSONValue = .array([
            .object(["type": .string("input_audio"),
                     "input_audio": .object(["data": .string(wav.base64EncodedString()), "format": .string("wav")])]),
            .object(["type": .string("text"), "text": .string(instructions)]),
        ])
        let body: JSONValue = .object([
            "model": .string(model),
            "messages": .array([.object(["role": .string("user"), "content": content])]),
            "max_tokens": .number(1024),
            "temperature": .number(0),
        ])
        let req = try request("chat/completions", body: body, timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        try await Self.check(response) { String(decoding: data, as: UTF8.self) }
        guard let text = JSONValue.parse(data)?["choices"]?.array?.first?["message"]?["content"]?.string else {
            throw KatusError("unexpected transcription response")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Embeddings for each input, in order.
    public func embed(model: String, inputs: [String], timeout: TimeInterval = 120) async throws -> [[Float]] {
        let body: JSONValue = .object(["model": .string(model), "input": .array(inputs.map { .string($0) })])
        let req = try request("embeddings", body: body, timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        try await Self.check(response) { String(decoding: data, as: UTF8.self) }
        guard let items = JSONValue.parse(data)?["data"]?.array else { throw KatusError("unexpected embeddings response") }
        let ordered = items.sorted { ($0["index"]?.int ?? 0) < ($1["index"]?.int ?? 0) }
        let vectors = ordered.compactMap { $0["embedding"]?.array?.compactMap { $0.double.map(Float.init) } }
        guard vectors.count == inputs.count else { throw KatusError("expected \(inputs.count) embeddings, got \(vectors.count)") }
        return vectors
    }

    public func models(timeout: TimeInterval = 3) async throws -> [String] {
        let req = try request("models", body: nil, timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        try await Self.check(response) { String(decoding: data, as: UTF8.self) }
        return JSONValue.parse(data)?["data"]?.array?.compactMap { $0["id"]?.string } ?? []
    }
}
