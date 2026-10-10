import SwiftUI

/// How long a run took, ticking while it is still going.
struct RunClock: View {
    let run: AgentRun

    var body: some View {
        if let end = run.endedAt {
            Text(Self.format(end.timeIntervalSince(run.startedAt)))
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.format(context.date.timeIntervalSince(run.startedAt)))
            }
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}
