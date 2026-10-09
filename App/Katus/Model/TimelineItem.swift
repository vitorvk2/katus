import KatusCore

/// An event ready to draw, with the destination whose rail it sits on.
struct TimelineItem: Identifiable {
    let event: Event
    let rail: Destination?
    let index: Int

    var id: String { event.id.map(String.init) ?? "live-\(index)" }

    /// Events that read as noise in a timeline are dropped; tools, replies and
    /// warnings inherit the destination of the decision before them.
    static func build(_ events: [Event]) -> [TimelineItem] {
        var items: [TimelineItem] = []
        var rail: Destination?
        for (index, event) in events.enumerated() {
            switch event.kind {
            case .input:
                rail = nil
                items.append(TimelineItem(event: event, rail: nil, index: index))
            case .decision:
                rail = event.destination
                items.append(TimelineItem(event: event, rail: rail, index: index))
            case .tool, .reply, .warning, .error:
                items.append(TimelineItem(event: event, rail: event.destination ?? rail, index: index))
            case .status:
                if JobStatus(rawValue: event.text ?? "") == .cancelled {
                    items.append(TimelineItem(event: event, rail: rail, index: index))
                }
            case .session, .usage, .text, .capsule, .proposal:
                continue
            }
        }
        return items
    }
}
