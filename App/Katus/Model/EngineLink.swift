import Foundation
import KatusCore

/// Async access to the engine socket. Calls open their own short connection and run
/// off the main actor; `updates()` keeps one subscription alive and reconnects when
/// the engine restarts.
nonisolated struct EngineLink: Sendable {
    enum Update: Sendable {
        case connected
        case disconnected
        case event(Event)
    }

    @concurrent
    func call(_ request: Request) async throws -> Response {
        let client = try EngineClient()
        defer { client.close() }
        return try await client.call(request)
    }

    func updates() -> AsyncStream<Update> {
        AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do {
                        let client = try EngineClient()
                        try client.send(Request(op: .subscribe))
                        // The engine pings a quiet stream every 15 s: longer silence means it is stuck or
                        // gone, and the subscription starts over.
                        let heard = Heartbeat()
                        let watchdog = Task {
                            while !Task.isCancelled {
                                try? await Task.sleep(for: .seconds(5))
                                if heard.silence > .seconds(45) {
                                    client.close()
                                    return
                                }
                            }
                        }
                        defer { watchdog.cancel() }
                        for try await response in client.responses() {
                            heard.beat()
                            switch response.kind {
                            case .ok: continuation.yield(.connected)
                            case .event: if let event = response.event { continuation.yield(.event(event)) }
                            case .ping, .error, .end: break
                            }
                        }
                        client.close()
                    } catch {
                        // Connection refused or dropped: report it below and retry.
                    }
                    continuation.yield(.disconnected)
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Submits and waits for the final reply (used by Shortcuts and Siri).
    @concurrent
    func ask(_ text: String) async throws -> String {
        let client = try EngineClient()
        defer { client.close() }
        var request = Request(op: .submit)
        request.text = text
        request.follow = true
        try client.send(request)
        var reply = ""
        for try await response in client.responses() {
            switch response.kind {
            case .error:
                throw KatusError(response.error ?? "engine error")
            case .event:
                guard let event = response.event else { continue }
                if event.kind == .reply { reply = event.text ?? "" }
                if event.kind == .error { throw KatusError(event.text ?? "the job failed") }
            case .end:
                return reply
            case .ok, .ping:
                continue
            }
        }
        return reply
    }
}

/// When the subscription last heard from the engine.
private nonisolated final class Heartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now

    func beat() {
        lock.withLock { last = .now }
    }

    var silence: Duration {
        lock.withLock { ContinuousClock.now - last }
    }
}
