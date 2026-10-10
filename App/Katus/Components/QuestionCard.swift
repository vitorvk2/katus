import KatusCore
import SwiftUI

/// An agent's questions with their options, or a free answer. The agent waits until it is sent.
struct QuestionCard: View {
    let question: UserQuestion
    var compact = false
    @Environment(AppModel.self) private var model
    @State private var answers: QuestionAnswers = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(question.destination.displayName) asks", systemImage: "questionmark.bubble.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(question.destination.tint)
            ForEach(question.items, id: \.question) { item in
                QuestionItemView(item: item) { answers[item.question] = $0 }
            }
            HStack {
                Spacer()
                Button("Send Answer", action: send)
                    .buttonStyle(.borderedProminent)
                    .tint(question.destination.tint)
                    .disabled(question.items.contains { answers[$0.question] == nil })
            }
            .controlSize(compact ? .small : .regular)
        }
        .padding(compact ? 10 : 14)
        .background(question.destination.tint.opacity(0.08), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(question.destination.tint.opacity(0.45), lineWidth: 1)
        }
    }

    private func send() {
        model.answer(question: question.id, answers: answers)
    }
}

/// One question: its options to pick, or the user's own words, which win when given.
private struct QuestionItemView: View {
    let item: QuestionItem
    let onAnswer: (String?) -> Void
    @State private var picked: Set<String> = []
    @State private var written = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.question).font(.body.weight(.medium)).textSelection(.enabled)
            ForEach(item.options, id: \.label) { option in
                Button { toggle(option.label) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(selected: picked.contains(option.label)))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label)
                            if let description = option.description, !description.isEmpty {
                                Text(description).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked.contains(option.label) ? .isSelected : [])
            }
            TextField(item.options.isEmpty ? "Your answer" : "Or answer in your own words", text: $written, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
        }
        .onChange(of: picked) { report() }
        .onChange(of: written) { report() }
    }

    private func symbol(selected: Bool) -> String {
        if item.multiSelect { return selected ? "checkmark.square.fill" : "square" }
        return selected ? "largecircle.fill.circle" : "circle"
    }

    private func toggle(_ label: String) {
        if item.multiSelect {
            if picked.contains(label) { picked.remove(label) } else { picked.insert(label) }
        } else {
            picked = [label]
        }
    }

    private func report() {
        let own = written.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return onAnswer(own) }
        let chosen = item.options.map(\.label).filter(picked.contains)
        onAnswer(chosen.isEmpty ? nil : chosen.joined(separator: ", "))
    }
}
