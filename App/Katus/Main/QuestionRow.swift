import KatusCore
import SwiftUI

/// A question in the timeline: the card while the agent waits, the answer once given.
struct QuestionRow: View {
    let event: Event
    @Environment(AppModel.self) private var model

    var body: some View {
        let id = event.data?["question"]?.string
        if let pending = model.questions.first(where: { $0.id == id }) {
            QuestionCard(question: pending)
                .frame(maxWidth: 560, alignment: .leading)
        } else {
            let answers = answered
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: answers == nil ? "clock.badge.xmark" : "questionmark.bubble")
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(event.text ?? "").font(.callout).foregroundStyle(.secondary)
                Text(answers ?? "No answer").font(.callout.weight(.medium))
            }
        }
    }

    /// The answer, from the event that closed the question.
    private var answered: String? {
        let id = event.data?["question"]?.string
        let closing = model.timeline(event.jobID).last { $0.kind == .question && $0.data?["question"]?.string == id && $0.data?["state"]?.string == "answered" }
        return closing?.data?["answers"]?.object?.values.compactMap(\.string).joined(separator: "; ")
    }
}
