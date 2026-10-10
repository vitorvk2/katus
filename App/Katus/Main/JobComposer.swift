import KatusCore
import SwiftUI

/// Continues the job shown above it. The same agent resumes its session; another agent receives the
/// job capsule. While the job runs, what is sent goes to the agent at work, which takes it in mid-turn.
struct JobComposer: View {
    let jobID: String
    let isRunning: Bool
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var destination: Destination?
    @State private var voice = VoiceInput()
    @State private var error: String?
    @State private var sending = false

    /// One line of text and every control share this height, so a single line sits centered with them.
    static let rowHeight: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = error ?? voice.error {
                Text(message).font(.callout).foregroundStyle(.orange)
            }
            HStack(alignment: .bottom, spacing: 10) {
                MicButton(isRecording: voice.phase == .recording,
                          isTranscribing: voice.phase == .transcribing,
                          level: voice.level,
                          action: toggleVoice)
                    .frame(height: Self.rowHeight)
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                    .frame(minHeight: Self.rowHeight)
                // The agent is chosen when a turn starts; mid-turn the message goes to the one at work.
                if !isRunning {
                    DestinationPicker(selection: $destination)
                        .frame(height: Self.rowHeight)
                }
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .buttonStyle(.borderless)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(isRunning ? "Send to the agent at work (⌘↩)" : "Send (⌘↩)")
                    .frame(height: Self.rowHeight)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.composerCorner))
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .padding(.top, 8)
    }

    private var placeholder: String {
        guard isRunning else { return "Continue this job" }
        return "Message \(model.workingAgent(of: jobID)?.displayName ?? "the agent") while it works"
    }

    private func toggleVoice() {
        Task {
            guard let heard = await voice.toggle(using: model), !heard.isEmpty else { return }
            text = text.isEmpty ? heard : text + " " + heard
        }
    }

    private func send() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !sending else { return }
        sending = true
        error = nil
        let steering = isRunning
        Task {
            defer { sending = false }
            do {
                if steering {
                    try await model.message(typed, jobID: jobID, run: nil, delegated: false)
                } else {
                    try await model.submit(typed, continuing: jobID, destination: destination)
                    destination = nil
                }
                text = ""
            } catch {
                // Between two steps (a retry starting, a slot freeing up) no agent is there to take it.
                self.error = steering ? "The agent can't take messages right now. Try again in a moment." : error.localizedDescription
            }
        }
    }
}
