import KatusCore
import SwiftUI

struct PanelInputRow: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: PanelSession
    let controller: QuickPanelController
    var inputFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 12) {
            MicButton(isRecording: session.phase == .recording,
                      isTranscribing: session.phase == .transcribing,
                      level: session.level,
                      action: controller.toggleRecording)

            TextField(session.placeholder, text: $session.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Typeface.panelInput)
                .lineLimit(1...6)
                .focused(inputFocused)
                .onSubmit(controller.send)
                .newLineOnShiftReturn()
                .disabled(session.phase != .composing)

            if session.isSending {
                ProgressView().controlSize(.small)
            }

            DestinationPicker(selection: Binding(get: { session.destination }, set: { chosen in
                session.destination = chosen
                if let jobID = session.jobID {
                    Task {
                        do { try await model.setDestination(chosen, jobID: jobID) }
                        catch { session.error = error.localizedDescription }
                    }
                }
            }))
            if session.destination?.takesEffort == true {
                EffortPicker(effort: $session.effort)
            }
            PrivacyToggle(isPrivate: $session.isPrivate)
        }
        .onChange(of: session.jobID.flatMap { model.job($0)?.preferredDestination }) { _, choice in
            if session.jobID != nil { session.destination = choice }
        }
    }
}
