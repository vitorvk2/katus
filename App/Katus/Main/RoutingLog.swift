import KatusCore
import SwiftUI

/// Every routing call, so the gatekeeper's mistakes are visible and fixable in one click.
struct RoutingLog: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Decision.ID?

    var body: some View {
        Table(model.decisions, selection: $selection) {
            TableColumn("When") { decision in
                Text(decision.ts, format: .dateTime.day().month().hour().minute())
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 105)

            TableColumn("Request") { decision in
                Text(decision.input.replacing("\n", with: " "))
                    .lineLimit(1)
                    .help(decision.input)
            }
            .width(min: 180)

            TableColumn("Agent") { decision in
                DestinationMark(destination: decision.destination)
            }
            .width(min: 100, ideal: 110)

            TableColumn("Decided by") { decision in
                Text(stageName(decision.stage)).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 90)

            TableColumn("Confidence") { decision in
                Text(decision.confidence.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 70)

            TableColumn("Correction") { decision in
                Menu {
                    ForEach(model.availableDestinations.filter { $0 != decision.destination }, id: \.self) { destination in
                        Button(destination.displayName) { model.correct(decision, to: destination) }
                    }
                } label: {
                    if let fixed = decision.correctedTo {
                        Text("Should be \(fixed.displayName)").foregroundStyle(fixed.tint)
                    } else {
                        Text("Correct")
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .tint(.secondary)
            }
            .width(min: 110, ideal: 130)
        }
        .contextMenu(forSelectionType: Decision.ID.self) { _ in } primaryAction: { ids in
            guard let id = ids.first, let decision = model.decisions.first(where: { $0.id == id }) else { return }
            model.selection = .job(decision.jobID)
        }
        .navigationTitle("Routing log")
        .navigationSubtitle(summary)
        .overlay {
            if model.decisions.isEmpty {
                ContentUnavailableView("No routing yet", systemImage: "arrow.triangle.branch",
                                       description: Text("Each request you send is listed here with who handled it."))
            }
        }
        .task { await model.refresh(.decisions) }
    }

    private var summary: String {
        let corrected = model.decisions.count(where: { $0.correctedTo != nil })
        return corrected == 0 ? "\(model.decisions.count) decisions" : "\(model.decisions.count) decisions, \(corrected) corrected"
    }

    private func stageName(_ stage: Stage) -> String {
        switch stage {
        case .rule: "Rule"
        case .gatekeeper: "Gatekeeper"
        case .conductor: "Conductor"
        case .fallback: "Fallback"
        }
    }
}
