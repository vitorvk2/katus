import Foundation

/// Talks to a running engine over its Unix socket.
public final class EngineClient: @unchecked Sendable {
    private let connection: LineConnection

    public init(path: String = Paths.socket.path) throws {
        connection = LineConnection(fd: try UnixSocket.connect(to: path))
    }

    public func send(_ request: Request) throws {
        try connection.send(request)
    }

    public func responses() -> AsyncThrowingStream<Response, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in connection.lines() {
                        // A line this build cannot read (a newer engine's event) is skipped, not fatal.
                        guard let response = try? Wire.decoder.decode(Response.self, from: Data(line.utf8)) else { continue }
                        continuation.yield(response)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Sends one request and returns its single reply, giving up when the engine does not answer in time.
    public func call(_ request: Request, timeout: Duration? = nil) async throws -> Response {
        try send(request)
        let limit = timeout ?? Self.deadline(for: request)
        do {
            return try await withDeadline(limit) { [self] in
                for try await response in responses() where response.kind != .ping {
                    if response.kind == .error { throw KatusError(response.error ?? "engine error") }
                    return response
                }
                throw KatusError("engine closed the connection")
            }
        } catch is DeadlineExceeded {
            close()
            throw KatusError("the engine did not answer \(request.op.rawValue) within \(limit)")
        }
    }

    /// How long a request may take: most answer at once; some wait on git, a model or other agents.
    static func deadline(for request: Request) -> Duration {
        switch request.op {
        case .waitDelegations: .seconds((request.timeout ?? 600) + 60)
        case .transcribe, .merge, .pullRequest, .discard, .delegate, .memorySearch, .changes: .seconds(300)
        case .compact: .seconds(900)
        case .updateTelegram, .importTelegramHermes: .seconds(180)
        default: .seconds(60)
        }
    }

    public func close() {
        connection.close()
    }
}
