import AVFoundation
import Foundation
import Speech

/// Speech to text with Apple's on-device recognizer (the one behind dictation and Siri).
/// Much faster than the Gemma transcriber, weaker on technical names.
public struct AppleTranscriber: Sendable {
    let locale: Locale
    let vocabulary: [String]

    public init(locale: Locale = Locale(identifier: "pt_BR"), vocabulary: [String]) {
        self.locale = locale
        self.vocabulary = vocabulary
    }

    public static func isSupported(_ locale: Locale = Locale(identifier: "pt_BR")) async -> Bool {
        let wanted = locale.identifier(.bcp47)
        return await SpeechTranscriber.supportedLocales.contains { $0.identifier(.bcp47) == wanted }
    }

    public func transcribe(wav: Data) async throws -> String {
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        // The language model for the locale is downloaded once, on first use.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "katus-\(UUID().uuidString).wav")
        try wav.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let analyzer = SpeechAnalyzer(modules: [module])
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        try await analyzer.setContext(context)
        async let text: String = module.results.reduce(into: "") { text, result in
            text += String(result.text.characters)
        }
        try await analyzer.start(inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
        return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
