import KatusCore
import SwiftUI
import UniformTypeIdentifiers

/// Continues the job shown above it. The same agent resumes its session; another agent receives the
/// job capsule. While the job runs, what is sent goes to the agent at work, which takes it in mid-turn.
struct JobComposer: View {
    let jobID: String
    let isRunning: Bool
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var attachments: [URL] = []
    @State private var showFilePicker = false
    @State private var destination: Destination?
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
                    Button(action: { showFilePicker = true }) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .font(.title2)
                    .frame(height: Self.rowHeight)
                
                MicButton(isRecording: voice.phase == .recording,
                          isTranscribing: voice.phase == .transcribing,
                          level: voice.level,
                          action: toggleVoice)
                    .frame(height: Self.rowHeight)
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .onSubmit(send)
                    .newLineOnShiftReturn()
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
                    .disabled((text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) || sending)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(isRunning ? "Send to the agent at work (↩; ⇧↩ for a new line)" : "Send (↩; ⇧↩ for a new line)")
                    .frame(height: Self.rowHeight)
                }
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.composerCorner))
            .attachmentsDropAndPaste(attachments: $attachments)
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if let urls = try? result.get() {
                    for url in urls where !attachments.contains(url) {
                        attachments.append(url)
                    }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .padding(.top, 8)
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
                    try await model.submit(typed, continuing: jobID, destination: destination, attachments: currentAttachments)
                    destination = nil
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

struct AttachmentsView: View {
    @Binding var attachments: [URL]

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attachments, id: \.self) { url in
                        HStack(spacing: 4) {
                            if let image = NSImage(contentsOf: url) {
                                Image(nsImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 40, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                Image(systemName: "doc.fill")
                                    .font(.title2)
                                    .frame(width: 40, height: 40)
                                    .background(Color.secondary.opacity(0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            VStack(alignment: .leading) {
                                Text(url.lastPathComponent)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: 100)
                            
                            Button {
                                attachments.removeAll { $0 == url }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 4)
                        }
                        .padding(4)
                        .background(Color.secondary.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxHeight: 50)
            .padding(.bottom, 4)
        }
    }
}

struct AttachmentsDropAndPaste: ViewModifier {
    @Binding var attachments: [URL]

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                handle(providers: providers)
                return true
            }
            .onPasteCommand(of: [.fileURL, .image]) { providers in
                handle(providers: providers)
            }
    }

    private func handle(providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        DispatchQueue.main.async {
                            if !attachments.contains(url) { attachments.append(url) }
                        }
                    } else if let url = item as? URL {
                        DispatchQueue.main.async {
                            if !attachments.contains(url) { attachments.append(url) }
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data = data, let image = NSImage(data: data) {
                        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
                        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                            try? png.write(to: temp)
                            DispatchQueue.main.async { attachments.append(temp) }
                        }
                    }
                }
            }
        }
    }
}

extension View {
    func attachmentsDropAndPaste(attachments: Binding<[URL]>) -> some View {
        self.modifier(AttachmentsDropAndPaste(attachments: attachments))
    }
}
