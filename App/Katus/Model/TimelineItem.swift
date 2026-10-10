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
