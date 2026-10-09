import Foundation

public struct Route: Sendable, Equatable {
    public var destination: Destination
    public var stage: Stage
    public var confidence: Double?
    public var reason: String
    public var title: String?
    public var latencyMs: Int
}

/// Runs stage 0 (rules) and stage 1 (gatekeeper). Stage 2, the conductor,
/// is executed by the engine because it is a real agent run.
public struct Router: Sendable {
    let routing: Config.Routing
    let gatekeeper: Gatekeeper
    let openRouterAvailable: Bool

    public init(routing: Config.Routing, gatekeeper: Gatekeeper, openRouterAvailable: Bool) {
        self.routing = routing
        self.gatekeeper = gatekeeper
        self.openRouterAvailable = openRouterAvailable
    }

    public func route(
        _ analysis: RuleAnalysis,
        privateJob: Bool,
        continuing: Job?,
        corrections: [Decision]
    ) async -> Route {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Int { (clock.now - start).milliseconds }
        let isPrivate = analysis.isPrivate || privateJob
        let large = analysis.tokens > routing.gatekeeperTokenLimit

        if let forced = analysis.forced {
            if isPrivate && forced.isCloud {
                let local: Destination = large ? .heavy : .local
                return Route(destination: local, stage: .rule, confidence: nil,
                             reason: "private job, @\(forced.rawValue) replaced by \(local.rawValue)", latencyMs: elapsed())
            }
            return Route(destination: forced, stage: .rule, confidence: nil, reason: "forced with @\(forced.rawValue)", latencyMs: elapsed())
        }

        if large {
            let destination: Destination = isPrivate ? .heavy : .conductor
            return Route(destination: destination, stage: .rule, confidence: nil,
                         reason: "large input (~\(analysis.tokens) tokens) skips the gatekeeper", latencyMs: elapsed())
        }

        do {
            let verdict = try await gatekeeper.decide(analysis.text, continuing: continuing, corrections: corrections)
            var destination = verdict.destination
            var reasons: [String] = []
            if isPrivate && destination.isCloud {
                destination = (destination == .openrouter) ? .local : .heavy
                reasons.append("private job stays local")
            } else if verdict.sensitive && destination == .openrouter {
                destination = .local
                reasons.append("personal data never goes to OpenRouter")
            } else if verdict.confidence < routing.minConfidence && destination != .conductor {
                reasons.append("low confidence on \(destination.rawValue)")
                destination = .conductor
            }
            if destination == .openrouter && !openRouterAvailable {
                destination = .agy
                reasons.append("no OpenRouter key")
            }
            return Route(destination: destination, stage: .gatekeeper, confidence: verdict.confidence,
                         reason: reasons.joined(separator: ", "), title: verdict.title, latencyMs: elapsed())
        } catch {
            // Without the gatekeeper, private work still stays on the Mac; the rest goes to the conductor.
            let destination: Destination = isPrivate ? .heavy : .conductor
            return Route(destination: destination, stage: .fallback, confidence: nil,
                         reason: "gatekeeper unavailable: \(error.localizedDescription)", latencyMs: elapsed())
        }
    }
}
