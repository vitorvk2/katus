import Foundation

/// Hands terminal output straight to the views showing it. It bypasses observation on purpose:
/// output can arrive many times a second and only the one view needs it.
final class TerminalStreams {
    static let shared = TerminalStreams()

    typealias Sink = (_ sequence: Int, _ bytes: [UInt8]) -> Void
    private struct Attachment {
        let token: UUID
        let sink: Sink
        /// Called when the stream broke (the engine reconnected): the view replays from scratch.
        let reset: () -> Void
    }
    private var attachments: [String: Attachment] = [:]

    /// Returns a token for `detach`, so a view going away never removes the one that replaced it.
    func attach(_ terminalID: String, sink: @escaping Sink, reset: @escaping () -> Void) -> UUID {
        let token = UUID()
        attachments[terminalID] = Attachment(token: token, sink: sink, reset: reset)
        return token
    }

    func detach(_ terminalID: String, token: UUID) {
        if attachments[terminalID]?.token == token { attachments[terminalID] = nil }
    }

    func deliver(_ terminalID: String, sequence: Int, bytes: [UInt8]) {
        attachments[terminalID]?.sink(sequence, bytes)
    }

    func resetAll() {
        for attachment in attachments.values { attachment.reset() }
    }
}
