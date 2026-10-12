import Foundation
import Testing
@testable import KatusCore

@Suite struct TelegramMediaTests {
    private func settings() -> TelegramSettings {
        var result = TelegramSettings()
        result.enabled = true; result.botID = 123; result.accountID = 456
        return result
    }

    private func folder() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appending(path: "telegram-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private func update(_ id: Int64, caption: String? = nil, album: String? = nil, owner: Int64 = 456,
                        size: Int64 = 3, name: String = "photo.png") -> TelegramUpdate {
        let file = TelegramRemoteFile(file_id: String(id), file_size: size, file_name: name)
        var message = TelegramMessage(message_id: id, from: .init(id: owner, is_bot: false),
                                      chat: .init(id: 456, type: "private"), caption: caption, media_group_id: album)
        message.document = file
        return TelegramUpdate(update_id: id, message: message)
    }

    @Test func decodesPhotosAudioVideoDocumentsAndCaptionsWithoutTreatingCaptionsAsCommands() throws {
        let payload = #"{"message_id":1,"chat":{"id":456,"type":"private"},"caption":"/stop","media_group_id":"album","photo":[{"file_id":"small","width":40,"height":40},{"file_id":"large","width":800,"height":600}]}"#
        let photo = try JSONDecoder().decode(TelegramMessage.self, from: Data(payload.utf8))
        #expect(photo.media.first?.fileID == "large")
        let input = TelegramInput(botID: 123, updateID: 1, text: photo.caption, media: photo.media)
        #expect(input.command == nil)
        for type in ["document", "voice", "audio", "video", "video_note", "animation", "sticker"] {
            let json = "{\"message_id\":1,\"chat\":{\"id\":456,\"type\":\"private\"},\"\(type)\":{\"file_id\":\"media\",\"duration\":2}}"
            let message = try JSONDecoder().decode(TelegramMessage.self, from: Data(json.utf8))
            #expect(message.media.count == 1)
            #expect(message.media[0].fileID == "media")
        }
        var animation = TelegramMessage(message_id: 1, chat: .init(id: 456, type: "private"))
        animation.document = .init(file_id: "duplicated")
        animation.animation = .init(file_id: "duplicated")
        #expect(animation.media.count == 1 && animation.media[0].kind == .animation)
    }

    @Test func authorizedAlbumsSurviveRestartKeepCaptionsAndAppearInTheConversation() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "test.sqlite"), settings = settings()
        let store = try Store(path: db), channel = try store.telegramChannel(settings)
        try store.receiveTelegram([update(1, owner: 999), update(2, caption: "Compare", album: "a"),
                                   update(3, caption: "/stop", album: "a")], settings: settings)
        let reopened = try Store(path: db), engine = TelegramTestEngine(store: reopened), transport = MediaTestTransport()
        let service = TelegramService(settings: settings, engine: engine, transport: transport, filesRoot: root)
        let inputs = try reopened.telegramInputs(123)
        #expect(inputs.map(\.updateID) == [2, 3])
        #expect(inputs.allSatisfy { $0.hasMedia && $0.albumID == "a" })
        try await service.processNext(now: inputs[1].receivedAt!)
        #expect(await transport.downloads.isEmpty)
        try await service.processNext(now: .now.addingTimeInterval(2))
        let submission = try #require(await engine.submitted.first)
        #expect(submission.text == "Compare\n\n/stop")
        #expect(submission.attachments?.count == 2)
        #expect(await transport.downloads == ["2", "3"])
        let text = try #require(try reopened.events(of: channel.jobID, kind: .input).first?.text)
        #expect(text.contains("Attached: ") && text.contains("/stop"))
        #expect(try reopened.telegramInputs(123).isEmpty)
        #expect(try reopened.telegramChannel(settings).jobID == channel.jobID)
    }

    @Test func transientFailureKeepsMediaQueuedAndRetryReusesCompletedDownloads() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        _ = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store), transport = MediaTestTransport()
        await transport.failDownload("2")
        try store.receiveTelegram([update(1, album: "a"), update(2, album: "a")], settings: settings)
        let service = TelegramService(settings: settings, engine: engine, transport: transport, filesRoot: root)
        await #expect(throws: KatusError.self) { try await service.processNext(now: .now.addingTimeInterval(2)) }
        #expect(try store.telegramInputs(123).count == 2)
        let restarted = TelegramService(settings: settings, engine: engine, transport: transport, filesRoot: root)
        try await restarted.processNext(now: .now.addingTimeInterval(2))
        #expect(await transport.downloads == ["1", "2", "2"])
        #expect(await engine.submitted.count == 1)
    }

    @Test func oversizedMediaDoesNotBlockTheNextMessage() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        _ = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let service = TelegramService(settings: settings, engine: engine, transport: MediaTestTransport(), filesRoot: root)
        var next = update(2); next.message?.document = nil; next.message?.text = "continue"
        try store.receiveTelegram([update(1, size: Int64(TelegramFiles.downloadLimit + 1)), next], settings: settings)
        try await service.processNext()
        #expect(try store.telegramInputs(123).map(\.updateID) == [2])
        try await service.processNext()
        #expect(await engine.submitted.first?.text == "continue")
    }

    @Test func filenamesAndExportSnapshotsCannotEscapeTheirFolders() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(TelegramFiles.safeName("../../dir\\bad\n\"name.png") == "badname.png")
        let exports = root.appending(path: "exports"), source = exports.appending(path: "picture.png")
        try TelegramFiles.save(Data("original".utf8), to: source)
        let staged = try TelegramFiles.stage(source, exports: exports, outbox: root.appending(path: "outbox"))
        try Data("changed".utf8).write(to: source)
        #expect(try Data(contentsOf: staged) == Data("original".utf8))
        let outside = root.appending(path: "private.txt")
        try Data("private".utf8).write(to: outside)
        let link = exports.appending(path: "escape.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: TelegramMediaError.self) { try TelegramFiles.stage(link, exports: exports, outbox: root) }
        #expect(throws: TelegramMediaError.self) { try TelegramFiles.stage(outside, exports: exports, outbox: root) }
        #expect(TelegramFiles.uploadField(source, size: 11 * 1024 * 1024) == "document")
        #expect(TelegramFiles.uploadField(source, size: 100) == "photo")
    }

    @Test func outboundFileSurvivesFailureAndIsRemovedOnlyAfterDelivery() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        _ = try store.telegramChannel(settings)
        let file = root.appending(path: "outbox/upload/photo.png")
        try TelegramFiles.save(Data("png".utf8), to: file)
        try store.enqueueTelegramFile(file, caption: "Aqui está", botID: 123)
        let transport = MediaTestTransport()
        await transport.failUpload()
        let service = TelegramService(settings: settings, engine: TelegramTestEngine(store: store), transport: transport, filesRoot: root)
        await #expect(throws: TelegramAPIError.self) { try await service.deliverNext() }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try store.nextTelegramOutput(123)?.file == file.path)
        #expect(try await service.deliverNext())
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try store.nextTelegramOutput(123) == nil)
        #expect(await transport.fileRecipients == [456])
    }

    @Test func voiceNotesAreDecodedToWAVAndTranscribedBeforeSubmission() async throws {
        guard let ffmpeg = SystemEnv.loginPath.split(separator: ":").map({ String($0) + "/ffmpeg" })
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return }
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "test.ogg")
        let generated = try await ChildProcess.output(executable: ffmpeg,
            arguments: ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=0.1", "-c:a", "libopus", source.path], cwd: root)
        #expect(generated.status == 0)
        let bytes = try Data(contentsOf: source)
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        _ = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let transport = MediaTestTransport(bytes: bytes)
        var voice = update(1); voice.message?.document = nil
        voice.message?.voice = .init(file_id: "voice", file_size: Int64(bytes.count), mime_type: "audio/ogg", duration: 0.1)
        try store.receiveTelegram([voice], settings: settings)
        let service = TelegramService(settings: settings, engine: engine, transport: transport, filesRoot: root)
        try await service.processNext()
        #expect(await engine.transcriptions == 1)
        #expect(await engine.submitted.first?.text.contains("Procure os documentos") == true)
        #expect(await engine.submitted.first?.attachments?.first?.hasSuffix("voice.ogg") == true)
        // A sender-controlled filename must never collide with the cached transcript.
        var audio = update(2); audio.message?.document = nil
        audio.message?.audio = .init(file_id: "audio", file_size: Int64(bytes.count), file_name: ".transcript.txt", mime_type: "audio/ogg", duration: 0.1)
        try store.receiveTelegram([audio], settings: settings)
        try await service.processNext()
        let path = try #require(await engine.submitted.last?.attachments?.first)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
        #expect(await engine.transcriptions == 2)
    }
}

private actor MediaTestTransport: TelegramTransport {
    var downloads: [String] = []
    var fileRecipients: [Int64] = []
    var downloadFailure: String?
    var uploadFailure = false
    let bytes: Data
    init(bytes: Data = Data("png".utf8)) { self.bytes = bytes }
    func failDownload(_ id: String) { downloadFailure = id }
    func failUpload() { uploadFailure = true }
    func validate(botID: Int64) async throws -> String { "test" }
    func updates(offset: Int64) async throws -> [TelegramUpdate] { [] }
    func typing(accountID: Int64) async throws {}
    func send(text: String, html: String?, accountID: Int64) async throws {}
    func download(_ media: TelegramMedia) throws -> Data {
        downloads.append(media.fileID)
        if (media.size ?? 0) > TelegramFiles.downloadLimit { throw TelegramMediaError.tooLarge }
        if downloadFailure == media.fileID { downloadFailure = nil; throw KatusError("network down") }
        return bytes
    }
    func send(file: URL, caption: String, html: String?, accountID: Int64) throws {
        if uploadFailure { uploadFailure = false; throw TelegramAPIError(code: 429) }
        fileRecipients.append(accountID)
    }
}
