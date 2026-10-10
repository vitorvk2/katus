import Foundation
import KatusCore

extension Event {
    /// "Apple Intelligence, 0.9 s, 95% sure": who routed it, then how fast and how sure.
    var decisionCaption: String {
        let model = data?["model"]?.string.flatMap(OnDeviceModel.init(rawValue:))
        let stage = switch data?["stage"]?.string.flatMap(Stage.init(rawValue:)) {
        case .rule: "Rule"
        case .gatekeeper: model?.displayName ?? "Gatekeeper"
        case .conductor: "Conductor"
        case .fallback: "Fallback"
        case nil: "Routed"
        }
        var parts = [stage]
        if let ms = data?["latencyMs"]?.int, ms > 0 {
            let units: Set<Duration.UnitsFormatStyle.Unit> = ms < 1000 ? [.milliseconds] : [.seconds]
            let style = Duration.UnitsFormatStyle(allowedUnits: units, width: .narrow,
                                                  fractionalPart: .show(length: ms < 1000 ? 0 : 1))
            parts.append(Duration.milliseconds(ms).formatted(style))
        }
        if let confidence = data?["confidence"]?.double {
            parts.append("\(confidence.formatted(.percent.precision(.fractionLength(0)))) sure")
        }
        return parts.joined(separator: ", ")
    }

    var decisionID: Int64? { data?["decisionID"]?.int.map(Int64.init) }

    /// True for events that arrived a moment ago, which get the one route animation.
    var isFresh: Bool { Date.now.timeIntervalSince(ts) < 3 }

    /// The request without the context block, which is shown as chips when sending.
    var requestText: String {
        let text = self.text ?? ""
        guard let range = text.range(of: "\n\n<context>") else { return text }
        return String(text[..<range.lowerBound])
    }
}
