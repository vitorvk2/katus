import Foundation

/// Fans engine events out to whoever is listening (CLI followers, the app).
public actor EventHub {
    private var subscribers: [UUID: (jobID: String?, continuation: AsyncStream<Event>.Continuation)] = [:]

    public init() {}

    /// `jobID == nil` receives every event.
    public func subscribe(jobID: String?) -> (UUID, AsyncStream<Event>) {
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(2000))
        let id = UUID()
        subscribers[id] = (jobID, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id) }
        }
        return (id, stream)
    }

    public func unsubscribe(_ id: UUID) {
        subscribers[id]?.continuation.finish()
        subscribers[id] = nil
    }

    private func drop(_ id: UUID) {
        subscribers[id] = nil
    }

    /// A subscriber too far behind to keep up loses its subscription rather than events here and there:
    /// it reconnects and loads what it missed, instead of going on with holes it cannot see.
    public func publish(_ event: Event) {
        for (id, s) in subscribers where s.jobID == nil || s.jobID == event.jobID {
            if case .dropped = s.continuation.yield(event) {
                Log.warn("a client fell behind on the event stream; it will reconnect")
                s.continuation.finish()
                subscribers[id] = nil
            }
        }
    }
}
