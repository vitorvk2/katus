import Foundation

extension TelegramService {
    /// Download only persisted, owner-authorized inputs. A network failure keeps the entire batch queued.
    func prepare(_ inputs: [TelegramInput], jobID: String) async throws -> (text: String, files: [String]) {
        var parts: [String] = [], files: [String] = [], problems: [String] = []
        for input in inputs {
            if let text = input.text, !text.isEmpty { parts.append(text) }
            for (index, media) in (input.media ?? []).enumerated() {
                let folder = filesRoot.appending(path: jobID).appending(path: "telegram/incoming/\(input.updateID)/\(index)")
                let file = folder.appending(path: TelegramFiles.filename(media))
                do {
                    if !FileManager.default.fileExists(atPath: file.path) {
                        let data = try await transport.download(media)
                        guard data.count <= TelegramFiles.downloadLimit else { throw TelegramMediaError.tooLarge }
                        try TelegramFiles.save(data, to: file)
                    }
                    _ = try TelegramFiles.read(file, limit: TelegramFiles.downloadLimit)
                    files.append(file.path)
                } catch let error as TelegramMediaError {
                    problems.append("\(file.lastPathComponent): \(error.localizedDescription)")
                    continue
                }
                guard media.kind == .voice || media.kind == .audio else { continue }
                do {
                    guard (media.duration ?? 0) <= Double(TelegramFiles.transcriptionSeconds) else {
                        throw TelegramMediaError.transcriptionUnavailable
                    }
                    let cached = folder.deletingLastPathComponent().appending(path: "transcripts/\(index).txt")
                    let transcript: String
                    if let saved = try? String(contentsOf: cached, encoding: .utf8), !saved.isEmpty { transcript = saved }
                    else {
                        let wav = try await TelegramFiles.wav(file)
                        transcript = try await engine.transcribe(wav: wav).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !transcript.isEmpty else { throw TelegramMediaError.transcriptionUnavailable }
                        try TelegramFiles.save(Data(transcript.utf8), to: cached)
                    }
                    parts.append("Transcrição de \(file.lastPathComponent):\n\(transcript)")
                } catch {
                    try Task.checkCancellation()
                    parts.append(TelegramMediaError.transcriptionUnavailable.localizedDescription)
                }
            }
        }
        if parts.isEmpty, !files.isEmpty { parts.append("Analise os arquivos anexados.") }
        if !problems.isEmpty { parts.append("Não foi possível receber estes anexos:\n" + problems.joined(separator: "\n")) }
        return (parts.joined(separator: "\n\n"), files)
    }
}
