import Foundation
import UniformTypeIdentifiers

enum TelegramMediaError: Error, LocalizedError {
    case tooLarge, invalidDownload, invalidFile, outsideExports, transcriptionUnavailable
    var errorDescription: String? {
        switch self {
        case .tooLarge: "O arquivo excede o limite de recebimento de 20 MB. Envie uma versão menor."
        case .invalidDownload: "O Telegram não disponibilizou esse arquivo. Verifique o limite de 20 MB e envie novamente."
        case .invalidFile: "Arquivo vazio, ausente ou acima do limite de envio de 50 MB."
        case .outsideExports: "Save a regular file inside this conversation's Telegram exports folder before sending it. Symlinks outside that folder are not allowed."
        case .transcriptionUnavailable: "Não foi possível transcrever este áudio. O arquivo original foi anexado para o agente."
        }
    }
}

enum TelegramFiles {
    static let downloadLimit = 20 * 1024 * 1024
    static let uploadLimit = 50 * 1024 * 1024
    static let transcriptionSeconds = 600

    static func safeName(_ input: String) -> String {
        let name = input.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last ?? ""
        let clean = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "\"" && $0 != ":" })
        return clean.isEmpty || clean == "." || clean == ".." ? "file" : String(clean.suffix(160))
    }

    static func filename(_ media: TelegramMedia) -> String {
        if let name = media.filename, !name.isEmpty { return safeName(name) }
        let ext = media.mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? {
            switch media.kind {
            case .photo: "jpg"
            case .voice: "ogg"
            case .video, .videoNote, .animation: "mp4"
            case .audio: "mp3"
            case .sticker: "webp"
            case .document: "bin"
            }
        }()
        return "\(media.kind.rawValue).\(ext)"
    }

    static func read(_ file: URL, limit: Int) throws -> Data {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size > 0, size <= limit,
              let handle = try? FileHandle(forReadingFrom: file) else { throw TelegramMediaError.invalidFile }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard !data.isEmpty, data.count <= limit else { throw TelegramMediaError.invalidFile }
        return data
    }

    static func save(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func uploadField(_ file: URL, size: Int) -> String {
        if ["jpg", "jpeg", "png"].contains(file.pathExtension.lowercased()), size <= 10 * 1024 * 1024 { return "photo" }
        switch file.pathExtension.lowercased() {
        case "mp4": return "video"
        case "mp3", "m4a": return "audio"
        case "ogg", "opus": return "voice"
        case "gif": return "animation"
        default: return "document"
        }
    }

    static func exports(jobID: String) -> URL { Paths.jobFolder(jobID).appending(path: "telegram/exports", directoryHint: .isDirectory) }

    /// Snapshot the selected bytes now, so a later edit cannot change an already queued upload.
    static func stage(_ file: URL, exports: URL, outbox: URL) throws -> URL {
        let root = exports.standardizedFileURL.resolvingSymlinksInPath()
        let source = file.standardizedFileURL.resolvingSymlinksInPath()
        guard (try? exports.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
              source.path.hasPrefix(root.path + "/") else {
            throw TelegramMediaError.outsideExports
        }
        let data = try read(source, limit: uploadLimit)
        let target = outbox.appending(path: UUID().uuidString, directoryHint: .isDirectory).appending(path: safeName(file.lastPathComponent))
        try save(data, to: target)
        return target
    }

    static func removeStaged(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        let parent = file.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    /// ffmpeg decodes Telegram's OGG/Opus voice notes; the existing transcriber receives 16 kHz WAV.
    static func wav(_ file: URL) async throws -> Data {
        let candidates = SystemEnv.loginPath.split(separator: ":").map { String($0) + "/ffmpeg" }
        guard let binary = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw TelegramMediaError.transcriptionUnavailable
        }
        let target = file.deletingLastPathComponent().appending(path: "\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: target) }
        let result = try await ChildProcess.output(executable: binary, arguments: [
            "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe",
            "-format_whitelist", "wav,mp3,ogg,mov,flac,aac,matroska,webm,amr,aiff",
            "-i", file.path, "-t", String(transcriptionSeconds + 1), "-vn", "-ac", "1", "-ar", "16000",
            "-c:a", "pcm_s16le", "-y", target.path
        ], cwd: file.deletingLastPathComponent(), timeout: .seconds(90))
        guard result.status == 0 else { throw TelegramMediaError.transcriptionUnavailable }
        // Read one extra second, then reject overlong audio instead of silently truncating it.
        let data = try read(target, limit: (transcriptionSeconds + 2) * 32000)
        guard data.count <= transcriptionSeconds * 32000 + 512 else { throw TelegramMediaError.transcriptionUnavailable }
        return data
    }
}
