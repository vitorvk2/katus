import KatusCore

/// Tokens and cost spent by one agent within a job.
struct UsageTotal: Identifiable {
    let destination: Destination
    var input = 0
    var output = 0
    var cost: Double = 0
    var id: Destination { destination }

    static func sum(_ events: [Event]) -> [UsageTotal] {
        var totals: [Destination: UsageTotal] = [:]
        for event in events where event.kind == .usage {
            guard let destination = event.destination else { continue }
            var total = totals[destination] ?? UsageTotal(destination: destination)
            total.input += event.data?["input"]?.int ?? 0
            total.output += event.data?["output"]?.int ?? 0
            total.cost += event.data?["costUSD"]?.double ?? 0
            totals[destination] = total
        }
        return totals.values.sorted { $0.destination.rawValue < $1.destination.rawValue }
    }

    var summary: String {
        let tokens = "\(input.formatted(.number.notation(.compactName))) in, \(output.formatted(.number.notation(.compactName))) out"
        guard cost > 0 else { return tokens }
        return "\(tokens), \(cost.formatted(.currency(code: "USD").precision(.fractionLength(3))))"
    }
}
