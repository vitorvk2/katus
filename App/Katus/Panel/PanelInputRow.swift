import KatusCore
import SwiftUI

struct PanelInputRow: View {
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

            DestinationPicker(selection: $session.destination)
            if session.destination?.takesEffort == true {
                EffortPicker(effort: $session.effort)
            }
            PrivacyToggle(isPrivate: $session.isPrivate)
        }
    }
}
