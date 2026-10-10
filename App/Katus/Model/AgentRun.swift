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
    let title: String?
    let effort: Effort?
    var startedAt: Date
    var endedAt: Date?
    var state: State
    /// Tools the agent called during this run.
    var steps: [Event] = []
    /// What the agent answered, once it is done.
    var reply: String?

    /// Runs of the job's latest request, in the order they started: the agent that took the request
    /// (or the conductor), then the agents the conductor delegated to. Once the job stopped no run can
    /// still be at work, even one whose end was never recorded (the engine stopped mid-turn).
    static func latestTurn(_ events: [Event], jobRunning: Bool = true) -> [AgentRun] {
        var runs: [AgentRun] = []
        for event in events {
            switch event.kind {
            case .input:
                runs.removeAll()
            case .run:
                guard let id = event.data?["run"]?.string, let destination = event.destination else { continue }
                let state = event.data?["state"]?.string ?? "started"
                if state == "started", let index = runs.firstIndex(where: { $0.id == id }) {
                    // A follow-up for a delegated agent continues its run.
                    runs[index].state = .running
                    runs[index].endedAt = nil
                } else if state == "started" {
                    runs.append(AgentRun(id: id, destination: destination,
                                         role: event.data?["role"]?.string.flatMap(RunRole.init(rawValue:)) ?? .agent,
                                         model: event.data?["model"]?.string, title: event.data?["title"]?.string,
                                         effort: event.data?["effort"]?.string.flatMap(Effort.init(rawValue:)),
                                         startedAt: event.ts, state: .running))
                } else if let index = runs.firstIndex(where: { $0.id == id }) {
                    runs[index].state = State(rawValue: state) ?? .done
                    runs[index].endedAt = event.ts
                }
            case .tool:
                let run = event.data?["run"]?.string
                if let index = runs.lastIndex(where: { candidate in run.map { candidate.id == $0 } ?? (candidate.state == .running) }) {
                    runs[index].steps.append(event)
                }
            case .reply:
                let run = event.data?["run"]?.string
                if let index = runs.lastIndex(where: { candidate in run.map { candidate.id == $0 } ?? (candidate.destination == event.destination) }) {
                    runs[index].reply = event.text
                }
            default:
                break
            }
        }
        if !jobRunning {
            for index in runs.indices where runs[index].state == .running { runs[index].state = .failed }
        }
        return runs
    }
}

extension AgentRun {
    var isDelegated: Bool { role == .delegate }

    /// "Codex · high", "Claude · conductor"
    var subtitle: String {
        var parts: [String] = []
        if role == .conductor { parts.append("conductor") }
        if let effort { parts.append(effort.rawValue) }
        if let model { parts.append(ModelName.display(model)) }
        return parts.joined(separator: " · ")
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
