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

    public func publish(_ event: Event) {
        for (_, s) in subscribers where s.jobID == nil || s.jobID == event.jobID {
            s.continuation.yield(event)
        }
    }
}
