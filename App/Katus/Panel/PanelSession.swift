import KatusCore
import SwiftUI

/// State of the quick panel. A fresh session is a fresh job: no context is carried over.
@Observable
final class PanelSession {
    enum Phase: Equatable {
        case composing
        case recording
        case transcribing
    }

    var text = ""
    var context: [ContextItem] = []
    /// `nil` lets the gatekeeper decide.
    var destination: Destination?
    var effort: ReasoningEffort?
    var isPrivate = false
    /// Job shown below the input; typing again continues it.
    var jobID: String?
    var phase: Phase = .composing
    var level: Float = 0
    var error: String?
    var isSending = false
    /// Bumped to move keyboard focus to the input.
    var focusRequest = 0

    var folder: String? { context.last { $0.kind == .folder }?.value }

    var placeholder: String {
        switch phase {
        case .recording: "Listening…"
        case .transcribing: "Transcribing on this Mac…"
        case .composing: jobID == nil ? "Ask Katus" : "Continue this job"
        }
    }

    /// First-use guidance, shown only on an empty, fresh panel.
    var showsHint: Bool {
        jobID == nil && text.isEmpty && phase == .composing
    }

    func startFresh(context: [ContextItem]) {
        text = ""
        self.context = context
        destination = nil
        isPrivate = false
        jobID = nil
        phase = .composing
        error = nil
        focusRequest += 1
    }

    func add(_ items: [ContextItem]) {
        for item in items {
            // A later folder (from Finder) is more precise than one guessed from a window title.
            if item.kind == .folder { context.removeAll { $0.kind == .folder } }
            context.append(item)
        }
    }
}
