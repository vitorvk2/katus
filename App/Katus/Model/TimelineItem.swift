import KatusCore

/// An event ready to draw, with the destination whose rail it sits on.
struct TimelineItem: Identifiable {
    let event: Event
    let rail: Destination?
    let index: Int
    /// For a permission request, how it was answered; nil while it waits.
    var answer: ApprovalAnswer?

    var id: String { event.id.map(String.init) ?? "live-\(index)" }

    /// Events that read as noise in a timeline are dropped; tools, replies and
    /// warnings inherit the destination of the decision before them.
    static func build(_ events: [Event]) -> [TimelineItem] {
        var items: [TimelineItem] = []
        var rail: Destination?
        // Each request appears once, where it was asked, showing how it ended.
        var answers: [String: ApprovalAnswer] = [:]
        for event in events where event.kind == .approval {
            if let id = event.data?["approval"]?.string,
               let answer = event.data?["state"]?.string.flatMap(ApprovalAnswer.init(rawValue:)) {
                answers[id] = answer
            }
        }
        for (index, event) in events.enumerated() {
            switch event.kind {
            case .input:
                rail = nil
                items.append(TimelineItem(event: event, rail: nil, index: index))
            case .decision:
                rail = event.destination
                items.append(TimelineItem(event: event, rail: rail, index: index))
            case .compact:
                rail = nil
                items.append(TimelineItem(event: event, rail: nil, index: index))
            case .tool, .warning, .error, .changes, .guarded, .steer:
                items.append(TimelineItem(event: event, rail: event.destination ?? rail, index: index))
            case .approval:
                guard event.data?["state"]?.string == "pending" else { continue }
                let id = event.data?["approval"]?.string ?? ""
                items.append(TimelineItem(event: event, rail: event.destination ?? rail, index: index, answer: answers[id]))
            case .status:
                if JobStatus(rawValue: event.text ?? "") == .cancelled {
                    items.append(TimelineItem(event: event, rail: rail, index: index))
                }
            case .reply:
                items.append(TimelineItem(event: event, rail: event.destination ?? rail, index: index))
            case .question:
                guard event.data?["state"]?.string == "pending" else { continue }
                items.append(TimelineItem(event: event, rail: event.destination ?? rail, index: index))
            case .terminal:
                guard event.data?["state"]?.string == "opened" else { continue }
                items.append(TimelineItem(event: event, rail: rail, index: index))
            case .session, .usage, .text, .capsule, .proposal, .run, .progress:
                continue
            }
        }
        return items
    }
}

extension TimelineItem {
    /// How much of a long timeline is drawn at a time, in characters of text (each row counts for some
    /// too): every row of a conversation with hundreds of replies is drawn and measured before the
    /// window can show anything, which held it for seconds.
    static let chunkBudget = 24_000

    /// Where the drawn part starts when `chunks` chunks are shown, counting from the end. A chunk starts
    /// at a request when one is near, so a turn is not cut in half.
    /// The first chunk ends at the latest compaction: what came before it is in its summary. One made
    /// because a turn ran out of context keeps that turn's request in view.
    static func windowStart(_ items: [TimelineItem], chunks: Int) -> Int {
        let compacted = items.lastIndex { $0.event.kind == .compact }.map { index in
            items[index].event.data?["automatic"]?.bool == true
                ? items[..<index].lastIndex { $0.event.kind == .input } ?? index
                : index
        }
        var start = items.count
        for chunk in 0..<max(1, chunks) {
            var spent = 0
            while start > 0, spent < chunkBudget {
                start -= 1
                spent += 200 + (items[start].event.kind == .reply ? items[start].event.text?.utf8.count ?? 0 : 0)
            }
            if start > 0, items[start].event.kind != .input,
               let request = items[..<start].lastIndex(where: { $0.event.kind == .input }), start - request <= 40 {
                start = request
            }
            if chunk == 0, let compacted, start < compacted { start = compacted }
            if start == 0 { break }
        }
        return start
    }
}
