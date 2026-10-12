import KatusCore
import SwiftUI

/// Continues the job shown above it. The same agent resumes its session; another agent receives the
/// job capsule. While the job runs, what is sent goes to the agent at work, which takes it in mid-turn.
struct JobComposer: View {
    let jobID: String
    let isRunning: Bool
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var attachments: [URL] = []
    @FocusState private var focused: Bool
    @State private var destination: Destination?
    /// The job's effort; shown, and sent, when a specific agent is picked.
    @State private var effort: ReasoningEffort?
    @State private var voice = VoiceInput()
    @State private var error: String?
    @State private var sending = false
    @State private var compacting = false

    /// One line of text and every control share this height, so a single line sits centered with them.
    static let rowHeight: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = error ?? voice.error {
                Text(message).font(.callout).foregroundStyle(.orange)
            }
            if compacting {
                Label {
                    Text("Compacting the conversation…").foregroundStyle(.secondary)
                } icon: {
                    ProgressView().controlSize(.small)
                }
                .font(.callout)
            }
            ForEach(SlashCommand.matching(text), id: \.command) { suggestion in
                Button {
                    text = suggestion.command + " "
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(suggestion.command).font(Typeface.command)
                        Text(suggestion.summary).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .font(.callout)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                AttachmentsView(attachments: $attachments)
                HStack(alignment: .bottom, spacing: 10) {
                    AttachButton(attachments: $attachments)
                        .frame(height: Self.rowHeight)
                    MicButton(isRecording: voice.phase == .recording,
                              isTranscribing: voice.phase == .transcribing,
                              level: voice.level,
                              action: toggleVoice)
                        .frame(height: Self.rowHeight)
                    TextField(placeholder, text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...8)
                        .focused($focused)
                        .onSubmit(send)
                        .newLineOnShiftReturn()
                        .frame(minHeight: Self.rowHeight)
                    // The agent is chosen when a turn starts; mid-turn the message goes to the one at work.
                    if !isRunning {
                        DestinationPicker(selection: Binding(get: { destination }, set: { chosen in
                            destination = chosen
                            Task {
                                do { try await model.setDestination(chosen, jobID: jobID) }
                                catch { self.error = error.localizedDescription }
                            }
                        }))
                            .frame(height: Self.rowHeight)
                        if destination?.takesEffort == true {
                            EffortPicker(effort: $effort)
                                .frame(height: Self.rowHeight)
                        }
                    }
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .buttonStyle(.borderless)
                        .disabled((text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) || sending)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help(isRunning ? "Send to the agent at work (↩; ⇧↩ for a new line)" : "Send (↩; ⇧↩ for a new line)")
                        .frame(height: Self.rowHeight)
                }
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.composerCorner))
            .attachmentsDropAndPaste(attachments: $attachments, focused: $focused)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .padding(.top, 8)
        .task(id: jobID) {
            effort = model.job(jobID)?.effort
            destination = model.job(jobID)?.preferredDestination
        }
        .onChange(of: model.job(jobID)?.preferredDestination) { _, choice in destination = choice }
    }

    private func run(_ command: SlashCommand) {
        switch command {
        case .compact(let focus):
            guard !isRunning else {
                error = "Wait for this turn to finish before compacting."
                return
            }
            sending = true
            compacting = true
            error = nil
            Task {
                defer {
                    sending = false
                    compacting = false
                }
                do {
                    try await model.compact(jobID, focus: focus)
                    text = ""
                } catch {
                    self.error = "Could not compact: \(error.localizedDescription)"
                }
            }
        }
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
        guard !(typed.isEmpty && attachments.isEmpty), !sending else { return }
        if let command = SlashCommand(typed) { return run(command) }
        sending = true
        error = nil
        let steering = isRunning
        let currentAttachments = attachments.map { $0.path }
        Task {
            defer { sending = false }
            do {
                if steering {
                    try await model.message(typed, jobID: jobID, run: nil, delegated: false, attachments: currentAttachments)
                } else {
                    try await model.submit(typed, continuing: jobID, destination: destination, attachments: currentAttachments,
                                           setsEffort: destination?.takesEffort == true, effort: effort, setsDestination: true)
                }
                text = ""
                attachments.removeAll()
            } catch {
                // Between two steps (a retry starting, a slot freeing up) no agent is there to take it.
                self.error = steering ? "The agent can't take messages right now. Try again in a moment." : error.localizedDescription
            }
        }
    }
}
