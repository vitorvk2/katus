import Foundation
import KatusCore

/// What a running job's agent is doing right now, for the line at the end of its timeline and its
/// Desk tile: a command can run for minutes with nothing else on screen to say the job is alive.
struct TurnActivity: Equatable {
    enum Kind: Equatable {
        case choosing
        case starting
        case running(tool: String, detail: String)
        case thinking
        case writing
        case waitingForAgents(Int)
        case waitingForYou
    }

    let kind: Kind
    let destination: Destination?
    /// When this state began, for the clock next to it.
    let since: Date

    /// - Parameters:
    ///   - run: one run of the job (a Desk tile); nil for the agent answering the user.
    ///   - toolFinished: when the run's last tool finished, as live events report it.
    ///   - wrote: when the run last streamed text.
    static func current(events: [Event], run: String?, waitingOnUser: Bool,
                        toolFinished: (String) -> Date?, wrote: (String) -> Date?) -> TurnActivity? {
        guard let input = events.lastIndex(where: { $0.kind == .input }) else { return nil }
        let turn = events[input...]
        guard let decision = turn.last(where: { $0.kind == .decision }) else {
            return TurnActivity(kind: .choosing, destination: nil, since: events[input].ts)
        }
        let runs = AgentRun.latestTurn(Array(turn))
        let agent = run.map { id in runs.first { $0.id == id } } ?? runs.last { !$0.isDelegated && $0.state == .running }
        guard let agent, agent.state == .running else {
            return run == nil ? TurnActivity(kind: .starting, destination: decision.destination, since: decision.ts) : nil
        }
        if waitingOnUser {
            let asked = turn.last { [.approval, .question].contains($0.kind) }?.ts ?? agent.startedAt
            return TurnActivity(kind: .waitingForYou, destination: agent.destination, since: asked)
        }
        let delegates = runs.filter { $0.isDelegated && $0.state == .running }.count
        guard let tool = agent.steps.last else {
            let kind: Kind = wrote(agent.id) != nil ? .writing : .thinking
            return TurnActivity(kind: kind, destination: agent.destination, since: agent.startedAt)
        }
        let name = tool.text ?? "tool"
        if name.hasSuffix("wait_for"), delegates > 0, (toolFinished(agent.id) ?? .distantPast) < tool.ts {
            return TurnActivity(kind: .waitingForAgents(delegates), destination: agent.destination, since: tool.ts)
        }
        guard let finished = toolFinished(agent.id), finished >= tool.ts else {
            return TurnActivity(kind: .running(tool: name, detail: tool.data?["detail"]?.string ?? ""),
                                destination: agent.destination, since: tool.ts)
        }
        let writing = (wrote(agent.id) ?? .distantPast) > finished
        return TurnActivity(kind: writing ? .writing : .thinking, destination: agent.destination, since: finished)
    }

    /// "Running", "Thinking", "Waiting for 2 agents".
    var title: String {
        switch kind {
        case .choosing: "Choosing the agent"
        case .starting: "Starting \(destination?.displayName ?? "the agent")"
        case .running(AgentEvent.compaction, _): "Compacting the conversation"
        case .running(let tool, _): tool == "Bash" || tool == "shell" ? "Running" : "Using \(tool)"
        case .thinking: "Thinking"
        case .writing: "Writing"
        case .waitingForAgents(let count): count == 1 ? "Waiting for 1 agent" : "Waiting for \(count) agents"
        case .waitingForYou: "Waiting for your answer"
        }
    }

    /// The command or file the tool works on.
    var detail: String? {
        if case .running(_, let detail) = kind, !detail.isEmpty { return detail }
        return nil
    }
}
