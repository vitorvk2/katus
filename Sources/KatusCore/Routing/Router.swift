import Foundation

public struct Route: Sendable, Equatable {
    public var destination: Destination
    public var stage: Stage
    public var confidence: Double?
    public var reason: String
    public var title: String?
    public var latencyMs: Int
    /// Which on-device model made a gatekeeper decision.
    public var model: OnDeviceModel?
}

/// Runs stage 0 (rules) and stage 1 (gatekeeper). Stage 2, the conductor,
/// is executed by the engine because it is a real agent run.
public struct Router: Sendable {
    let routing: Config.Routing
    let gatekeeper: Gatekeeper
    let appleGatekeeper: AppleGatekeeper

    /// Apple's on-device model has a 4k-token window, shared with the instructions.
    static let appleTokenLimit = 2500

    public init(routing: Config.Routing, gatekeeper: Gatekeeper, appleGatekeeper: AppleGatekeeper = AppleGatekeeper()) {
        self.routing = routing
        self.gatekeeper = gatekeeper
        self.appleGatekeeper = appleGatekeeper
    }

    /// Asks the preferred on-device model, falling back to the other one.
    private func verdict(_ analysis: RuleAnalysis, continuing: Job?, corrections: [Decision], available: Set<Destination>,
                         preferred: OnDeviceModel, gemmaAllowed: Bool) async throws -> (GatekeeperVerdict, OnDeviceModel) {
        var order: [OnDeviceModel] = preferred == .apple ? [.apple, .gemma] : [.gemma, .apple]
        if analysis.tokens > Self.appleTokenLimit { order.removeAll { $0 == .apple } }
        if !gemmaAllowed { order.removeAll { $0 == .gemma } }
        var failure: Error = KatusError("no gatekeeper model is available")
        for model in order {
            do {
                switch model {
                case .apple:
                    return (try await appleGatekeeper.decide(analysis.text, continuing: continuing, corrections: corrections,
                                                             available: available), .apple)
                case .gemma:
                    return (try await gatekeeper.decide(analysis.text, continuing: continuing, corrections: corrections,
                                                        available: available), .gemma)
                }
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// Closest available stand-in for a destination that is turned off or not configured.
    /// Prefer the nearest stand-in, then any enabled destination. The engine handles an empty pool.
    public static func substitute(_ destination: Destination, available: Set<Destination>) -> Destination {
        let chain: [Destination] = switch destination {
        case .claude: [.agy, .heavy]
        case .codex: [.claude, .agy, .heavy]
        case .agy: [.claude, .heavy]
        case .openrouter: [.agy, .local]
        case .conductor: [.agy, .heavy]
        case .local: [.openrouter, .agy, .claude]
        case .heavy: [.claude, .agy]
        }
        return chain.first { available.contains($0) }
            ?? Destination.allCases.first { available.contains($0) } ?? .heavy
    }

    public func route(
        _ analysis: RuleAnalysis,
        privateJob: Bool,
        continuing: Job?,
        corrections: [Decision],
        available: Set<Destination> = Set(Destination.allCases),
        gatekeeperModel: OnDeviceModel = .gemma,
        gemmaAllowed: Bool = true
    ) async -> Route {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Int { (clock.now - start).milliseconds }
        let isPrivate = analysis.isPrivate || privateJob
        let large = analysis.tokens > routing.gatekeeperTokenLimit

        if isPrivate && !available.contains(.local) && !available.contains(.heavy) {
            return Route(destination: .local, stage: .rule, confidence: nil,
                         reason: "private conversation needs an enabled local agent", latencyMs: elapsed())
        }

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

        if available.contains(.local), Rules.isSmallTalk(analysis.text) {
            return Route(destination: .local, stage: .rule, confidence: nil,
                         reason: "greeting or connectivity check stays on this Mac", latencyMs: elapsed())
        }

        if large {
            var destination: Destination = isPrivate ? .heavy : .conductor
            var reason = "large input (~\(analysis.tokens) tokens) skips the gatekeeper"
            if !available.contains(destination) && !isPrivate {
                destination = Self.substitute(destination, available: available)
                reason += "; the conductor is off"
            }
            return Route(destination: destination, stage: .rule, confidence: nil, reason: reason, latencyMs: elapsed())
        }

        do {
            let (verdict, model) = try await verdict(analysis, continuing: continuing, corrections: corrections,
                                                     available: available, preferred: gatekeeperModel, gemmaAllowed: gemmaAllowed)
            var destination = verdict.destination
            var reasons: [String] = []
            if model != gatekeeperModel { reasons.append("\(gatekeeperModel.rawValue) gatekeeper unavailable") }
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
            // A private job never leaves the Mac, even when no local model is up; the engine then explains why.
            if !available.contains(destination) && !(isPrivate && !destination.isCloud) {
                let stand = Self.substitute(destination, available: available)
                reasons.append("\(destination.rawValue) is off, using \(stand.rawValue)")
                destination = stand
            }
            return Route(destination: destination, stage: .gatekeeper, confidence: verdict.confidence,
                         reason: reasons.joined(separator: ", "), title: verdict.title, latencyMs: elapsed(), model: model)
        } catch {
            // Without the gatekeeper, private work still stays on the Mac; the rest goes to the conductor.
            let preferred: Destination = isPrivate ? .heavy : .conductor
            let destination = isPrivate || available.contains(preferred) ? preferred : Self.substitute(preferred, available: available)
            return Route(destination: destination, stage: .fallback, confidence: nil,
                         reason: "gatekeeper unavailable: \(error.localizedDescription)", latencyMs: elapsed())
        }
    }
}
