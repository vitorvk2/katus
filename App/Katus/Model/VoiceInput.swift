import Foundation

/// Click-to-talk for the main window's composers: records, then transcribes on this Mac.
@Observable
final class VoiceInput {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
    }

    private(set) var phase: Phase = .idle
    private(set) var level: Float = 0
    var error: String?

    @ObservationIgnored private let recorder = VoiceRecorder()

    /// Starts recording, or stops and returns the transcription.
    func toggle(using model: AppModel) async -> String? {
        switch phase {
        case .idle:
            await start()
            return nil
        case .recording:
            return await finish(using: model)
        case .transcribing:
            return nil
        }
    }

    private func start() async {
        guard await VoiceRecorder.requestPermission() else {
            error = "Katus needs the microphone. Allow it in System Settings > Privacy & Security > Microphone."
            return
        }
        recorder.onLevel = { [weak self] level in
            Task { @MainActor in self?.level = level }
        }
        do {
            try recorder.start()
            phase = .recording
            error = nil
        } catch {
            self.error = "The microphone did not start: \(error.localizedDescription)"
        }
    }

    private func finish(using model: AppModel) async -> String? {
        let tooShort = recorder.duration < 0.4
        let wav = recorder.stop()
        level = 0
        guard !tooShort else {
            phase = .idle
            return nil
        }
        phase = .transcribing
        defer { phase = .idle }
        do {
            return try await model.transcribe(wav)
        } catch {
            self.error = "Transcription failed: \(error.localizedDescription)"
            return nil
        }
    }
}
