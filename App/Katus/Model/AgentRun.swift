import Foundation
import KatusCore

/// One agent working on a job, rebuilt from the engine's run events. The Desk draws one card per run.
struct AgentRun: Identifiable, Equatable {
    enum State: String {
        case running
        case done
        case failed
        case cancelled
    }

    let id: String
    let destination: Destination
    let role: RunRole
    let model: String?
    let startedAt: Date
    var endedAt: Date?
    var state: State
    /// Tools the agent called during this run.
    var steps: [Event] = []
    /// What the agent answered, once it is done.
    var reply: String?

    /// Runs of the job's latest request, in the order they started. Runs within a request are
    /// sequential (conductor, then the agent it picked), so this order is also their tree.
    static func latestTurn(_ events: [Event]) -> [AgentRun] {
        var runs: [AgentRun] = []
        for event in events {
            switch event.kind {
            case .input:
                runs.removeAll()
            case .run:
                guard let id = event.data?["run"]?.string, let destination = event.destination else { continue }
                let state = event.data?["state"]?.string ?? "started"
                if state == "started" {
                    runs.append(AgentRun(id: id, destination: destination,
                                         role: event.data?["role"]?.string.flatMap(RunRole.init(rawValue:)) ?? .agent,
                                         model: event.data?["model"]?.string, startedAt: event.ts, state: .running))
                } else if let index = runs.firstIndex(where: { $0.id == id }) {
                    runs[index].state = State(rawValue: state) ?? .done
                    runs[index].endedAt = event.ts
                }
            case .tool:
                if let index = runs.lastIndex(where: { $0.state == .running }) { runs[index].steps.append(event) }
            case .reply:
                if let index = runs.lastIndex(where: { $0.destination == event.destination }) { runs[index].reply = event.text }
            default:
                break
            }
        }
        return runs
    }
}

extension RunRole {
    /// Why this card is on the Desk; nil for the plain routed agent.
    var caption: String? {
        switch self {
        case .conductor: "Deciding who handles it"
        case .agent: nil
        case .delegate: "Handed over by the conductor"
        case .retry: "Retrying after a rate limit"
        }
    }
}
