import KatusCore
import SwiftUI
import UniformTypeIdentifiers

/// Starts a job from the main window. Like the panel, a new job begins with no context.
struct NewJobView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var attachments: [URL] = []
    @State private var showFilePicker = false
    @State private var destination: Destination?
    @State private var isPrivate = false
    @State private var folder: String?
    @State private var project: String?
    @State private var voice = VoiceInput()
    @State private var sending = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                AttachmentsView(attachments: $attachments)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                
                TextField("Describe the job. Start with @codex or @claude to pick the agent yourself.",
                          text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .lineLimit(4...14)
                    .focused($focused)
                    .onSubmit(send)
                    .newLineOnShiftReturn()
                    .padding(16)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.composerCorner))
            .attachmentsDropAndPaste(attachments: $attachments)
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if let urls = try? result.get() {
                    for url in urls where !attachments.contains(url) {
                        attachments.append(url)
                    }
                }
            }

            HStack(spacing: 14) {
                Button(action: { showFilePicker = true }) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .font(.title2)
                
                MicButton(isRecording: voice.phase == .recording,
                          isTranscribing: voice.phase == .transcribing,
                          level: voice.level,
                          action: toggleVoice)
                DestinationPicker(selection: $destination)
                DeskToggle(destination: $destination)
                PrivacyToggle(isPrivate: $isPrivate)
                FolderPicker(folder: $folder)
                ProjectPicker(project: $project)
                Spacer()
                if sending { ProgressView().controlSize(.small) }
                Button("Start job", action: send)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled((text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) || sending)
            }

            if let message = error ?? voice.error {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                Text("Each job starts fresh. To build on an earlier one, open it and continue there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: Metrics.readableWidth)
        .padding(Metrics.timelineInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 40)
        .navigationTitle("New job")
        .onAppear {
            focused = true
            takeProject()
        }
        .onChange(of: model.newJobProject) { takeProject() }
    }

    /// "New Job in Project" from the sidebar picks the project once.
    private func takeProject() {
        guard let chosen = model.newJobProject else { return }
        project = chosen
        model.newJobProject = nil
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
        sending = true
        error = nil
        let currentAttachments = attachments.map { $0.path }
        Task {
            defer { sending = false }
            do {
                let job = try await model.submit(typed, destination: destination, isPrivate: isPrivate, cwd: folder,
                                                 projectID: project, attachments: currentAttachments)
                if destination == .conductor { model.deskJobs[job.id] = true }
                text = ""
                attachments.removeAll()
                destination = nil
                isPrivate = false
                // The sidebar puts the row in first: a row created already selected can be drawn with a
                // white highlight that hides its text.
                try? await Task.sleep(for: .milliseconds(80))
                model.selection = .job(job.id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
