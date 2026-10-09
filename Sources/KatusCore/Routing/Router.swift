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

    public init(routing: Config.Routing, gatekeeper: Gatekeeper) {
        self.routing = routing
        self.gatekeeper = gatekeeper
    }

    /// Closest available stand-in for a destination that is turned off or not configured.
    /// The local models are always available, so every chain ends somewhere.
    public static func substitute(_ destination: Destination, available: Set<Destination>) -> Destination {
        let chain: [Destination] = switch destination {
        case .claude: [.agy, .heavy]
        case .codex: [.claude, .agy, .heavy]
        case .agy: [.claude, .heavy]
        case .openrouter: [.agy, .local]
        case .conductor: [.agy, .heavy]
        case .local, .heavy: [destination]
        }
        return chain.first { available.contains($0) } ?? .heavy
    }

    public func route(
        _ analysis: RuleAnalysis,
        privateJob: Bool,
        continuing: Job?,
        corrections: [Decision],
        available: Set<Destination> = Set(Destination.allCases)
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
            guard available.contains(forced) else {
                let stand = Self.substitute(forced, available: available)
                return Route(destination: stand, stage: .rule, confidence: nil,
                             reason: "@\(forced.rawValue) is turned off, using \(stand.rawValue)", latencyMs: elapsed())
            }
            return Route(destination: forced, stage: .rule, confidence: nil, reason: "forced with @\(forced.rawValue)", latencyMs: elapsed())
        }

        if large {
            var destination: Destination = isPrivate ? .heavy : .conductor
            var reason = "large input (~\(analysis.tokens) tokens) skips the gatekeeper"
            if !available.contains(destination) {
                destination = Self.substitute(destination, available: available)
                reason += "; the conductor is off"
            }
            return Route(destination: destination, stage: .rule, confidence: nil, reason: reason, latencyMs: elapsed())
        }

        do {
            let verdict = try await gatekeeper.decide(analysis.text, continuing: continuing, corrections: corrections,
                                                      available: available)
            var destination = verdict.destination
            var reasons: [String] = []
            if isPrivate && destination.isCloud {
                destination = (destination == .openrouter) ? .local : .heavy
                reasons.append("private job stays local")
            } else if verdict.sensitive && destination == .openrouter {
                destination = .local
                reasons.append("personal data never goes to OpenRouter")
            } else if verdict.confidence < routing.minConfidence && destination != .conductor && available.contains(.conductor) {
                reasons.append("low confidence on \(destination.rawValue)")
                destination = .conductor
            }
            if !available.contains(destination) {
                let stand = Self.substitute(destination, available: available)
                reasons.append("\(destination.rawValue) is off, using \(stand.rawValue)")
                destination = stand
            }
            return Route(destination: destination, stage: .gatekeeper, confidence: verdict.confidence,
                         reason: reasons.joined(separator: ", "), title: verdict.title, latencyMs: elapsed())
        } catch {
            // Without the gatekeeper, private work still stays on the Mac; the rest goes to the conductor.
            let preferred: Destination = isPrivate ? .heavy : .conductor
            let destination = available.contains(preferred) ? preferred : Self.substitute(preferred, available: available)
            return Route(destination: destination, stage: .fallback, confidence: nil,
                         reason: "gatekeeper unavailable: \(error.localizedDescription)", latencyMs: elapsed())
        }
    }
}
