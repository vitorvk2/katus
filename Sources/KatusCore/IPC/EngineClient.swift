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
                        continuation.yield(try Wire.decoder.decode(Response.self, from: Data(line.utf8)))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Sends one request and returns its single reply.
    public func call(_ request: Request) async throws -> Response {
        try send(request)
        for try await response in responses() {
            if response.kind == .error { throw KatusError(response.error ?? "engine error") }
            return response
        }
        throw KatusError("engine closed the connection")
    }

    public func close() {
        connection.close()
    }
}
