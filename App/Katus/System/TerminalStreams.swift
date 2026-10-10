import Foundation

/// Hands terminal output straight to the views showing it. It bypasses observation on purpose:
/// output can arrive many times a second and only the one view needs it.
final class TerminalStreams {
    static let shared = TerminalStreams()

    typealias Sink = (_ sequence: Int, _ bytes: [UInt8]) -> Void
    private var sinks: [String: Sink] = [:]

    func attach(_ terminalID: String, sink: @escaping Sink) {
        sinks[terminalID] = sink
    }

    func detach(_ terminalID: String) {
        sinks[terminalID] = nil
    }

    func deliver(_ terminalID: String, sequence: Int, bytes: [UInt8]) {
        sinks[terminalID]?(sequence, bytes)
    }
}
