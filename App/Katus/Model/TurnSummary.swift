import KatusCore

/// The latest turn of a job, condensed for the quick panel.
struct TurnSummary {
    let decision: Event?
    let tools: [Event]
    let reply: String?
    let problem: Event?

    init(events: [Event]) {
        let start = events.lastIndex { $0.kind == .input } ?? events.startIndex
        let turn = events[start...]
        decision = turn.last { $0.kind == .decision }
        tools = turn.filter { $0.kind == .tool }
        reply = turn.last { $0.kind == .reply }?.text
        problem = turn.last { $0.kind == .error || $0.kind == .warning }
    }
}
