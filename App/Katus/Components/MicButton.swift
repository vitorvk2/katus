import SwiftUI

/// Talk button: a microphone at rest, a level-driven waveform while recording,
/// a spinner while the local model transcribes.
struct MicButton: View {
    let isRecording: Bool
    let isTranscribing: Bool
    let level: Float
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(isRecording ? "Stop and transcribe" : "Talk", systemImage: isRecording ? "waveform" : "mic")
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .scaleEffect(1 + CGFloat(level) * 0.35)
                .animation(.easeOut(duration: 0.08), value: level)
                .opacity(isTranscribing ? 0 : 1)
                .overlay {
                    if isTranscribing { ProgressView().controlSize(.small) }
                }
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.borderless)
        .help(isRecording ? "Stop and transcribe" : "Talk")
        .disabled(isTranscribing)
    }
}
