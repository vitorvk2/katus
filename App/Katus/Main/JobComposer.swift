import KatusCore
import SwiftUI

/// Continues the job shown above it. The same agent resumes its session;
/// another agent receives the job capsule.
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
                    .disabled(isRunning)
                    .frame(height: Self.rowHeight)
                TextField(isRunning ? "Wait for this turn to finish" : "Continue this job", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                    .disabled(isRunning)
                    .frame(minHeight: Self.rowHeight)
                DestinationPicker(selection: $destination)
                    .frame(height: Self.rowHeight)
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .buttonStyle(.borderless)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRunning || sending)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send (⌘↩)")
                    .frame(height: Self.rowHeight)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.composerCorner))
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .padding(.top, 8)
    }

    private func toggleVoice() {
        Task {
            guard let heard = await voice.toggle(using: model), !heard.isEmpty else { return }
            text = text.isEmpty ? heard : text + " " + heard
        }
    }

    private func send() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !isRunning, !sending else { return }
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                try await model.submit(typed, continuing: jobID, destination: destination)
                text = ""
                destination = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
