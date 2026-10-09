import Foundation

/// Newline-delimited JSON over the engine's Unix socket.
public enum Operation: String, Codable, Sendable {
    case submit
    case jobs
    case job
    case cancel
    case subscribe
    case status
    case decisions
    case correct
    case transcribe
}

public struct Request: Codable, Sendable {
    public var op: Operation
    public var text: String?
    public var jobID: String?
    /// Continue the most recently updated job.
    public var continueLatest: Bool?
    public var destination: Destination?
    public var isPrivate: Bool?
    public var cwd: String?
    /// Stream the job's events until it finishes.
    public var follow: Bool?
    public var limit: Int?
    public var decisionID: Int64?
    /// Base64 WAV for `transcribe`.
    public var audio: String?

    public init(op: Operation) { self.op = op }
}

public enum ResponseKind: String, Codable, Sendable {
    case ok
    case error
    case event
    case end
}

public struct Response: Codable, Sendable {
    public var kind: ResponseKind
    public var error: String?
    public var event: Event?
    public var job: Job?
    public var jobs: [Job]?
    public var events: [Event]?
    public var decisions: [Decision]?
    public var status: EngineStatus?
    public var text: String?

    public init(kind: ResponseKind) { self.kind = kind }

    public static func failure(_ message: String) -> Response {
        var r = Response(kind: .error)
        r.error = message
        return r
    }
}

public enum Wire {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
}
