import Foundation
import Testing
@testable import KatusCore

@Suite struct TelegramTests {
    private func settings() -> TelegramSettings {
        var settings = TelegramSettings()
        settings.enabled = true
        settings.botID = 123
        settings.accountID = 456
        return settings
    }

    private func store() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appending(path: "telegram-test-\(UUID().uuidString).sqlite"))
    }

    private func update(_ id: Int64, user: Int64 = 456, chat: Int64 = 456, type: String = "private", bot: Bool = false,
                        text: String? = "Olá") -> TelegramUpdate {
        TelegramUpdate(update_id: id, message: TelegramMessage(message_id: id,
            from: TelegramUser(id: user, is_bot: bot), chat: .init(id: chat, type: type), text: text))
    }

    @Test func onlyTheOwnerInTheirPrivateChatCanEnqueueAnything() throws {
        let store = try store(), settings = settings()
        _ = try store.telegramChannel(settings)
        try store.receiveTelegram([
            update(1, user: 999), update(2, chat: -456, type: "group"), update(3, chat: 999),
            update(4, bot: true), update(5, user: 999, text: "/approve abc"),
            TelegramUpdate(update_id: 6, message: nil), update(7)
        ], settings: settings)
        #expect(try store.telegramInputs(123).map(\.updateID) == [7])
        #expect(try store.telegramOffset(123) == 8)
        #expect(try store.nextTelegramOutput(123)?.text == "Recebi. Já vou responder.")
    }

    @Test func duplicatesAndRestartKeepOneConversationAndOneInput() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "telegram-restart-\(UUID().uuidString).sqlite")
        let first = try Store(path: path), settings = settings()
        let channel = try first.telegramChannel(settings)
        try first.receiveTelegram([update(1), update(1), update(2, text: "segunda")], settings: settings)
        let restarted = try Store(path: path)
        #expect(try restarted.telegramChannel(settings).jobID == channel.jobID)
        try restarted.receiveTelegram([update(1), update(2)], settings: settings)
        #expect(try restarted.telegramInputs(123).map(\.updateID) == [1, 2])
        var job = try #require(try restarted.job(channel.jobID))
        job.preferredDestination = .codex
        let input = try #require(try restarted.telegramInputs(123).first)
        try restarted.saveSubmission(job, telegram: [input])
        #expect(try restarted.telegramInputs(123).map(\.updateID) == [2])
        #expect(try restarted.events(of: job.id).first?.data?["updateID"]?.int == 1)
        #expect(try restarted.job(job.id)?.preferredDestination == .codex)
        var otherOwner = settings
        otherOwner.accountID = 789
        #expect(throws: KatusError.self) { try restarted.telegramChannel(otherOwner) }
    }

    @Test func repliesArePersistedOnceAndChunksRemainUntilDelivered() throws {
        let store = try store(), settings = settings()
        let channel = try store.telegramChannel(settings)
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: "subagent", data: .object(["delegated": .bool(true)])))
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: String(repeating: "😀", count: 4100)))
        try store.relayTelegramEvents(123, render: TelegramService.render)
        try store.relayTelegramEvents(123, render: TelegramService.render)
        let pending = try #require(try store.nextTelegramOutput(123))
        #expect(try store.nextTelegramOutput(123)?.id == pending.id)
        var chunks: [String] = []
        while let output = try store.nextTelegramOutput(123) {
            #expect(output.text.utf16.count <= 4000)
            chunks.append(output.text)
            try store.sentTelegram(output)
        }
        #expect(chunks.count == 3)
        #expect(chunks.joined() == String(repeating: "😀", count: 4100))
    }

    @Test func periodicCompactionCountsMainRepliesAndResetsAtManualCompaction() {
        var settings = settings()
        settings.compactEveryTurns = 2
        let old = Date(timeIntervalSince1970: 1000)
        var reply = Event(jobID: "j", kind: .reply, text: "done")
        reply.ts = old
        let delegate = Event(jobID: "j", kind: .reply, text: "child", data: .object(["delegated": .bool(true)]))
        #expect(!settings.shouldCompact([reply, delegate], now: old))
        #expect(settings.shouldCompact([reply, reply], now: old))
        #expect(!settings.shouldCompact([reply, reply, Event(jobID: "j", kind: .compact, text: "summary")], now: old))
        settings.compactEveryTurns = 0
        #expect(!settings.shouldCompact([reply, reply], now: old.addingTimeInterval(359 * 60)))
        #expect(settings.shouldCompact([reply, reply], now: old.addingTimeInterval(360 * 60)))
        settings.compactAfterMinutes = 0
        #expect(!settings.shouldCompact([reply, reply], now: .now))
    }

    @Test func queuedMessagesWaitAndAutomaticCompactionUsesTheExistingFlow() async throws {
        let store = try store()
        var settings = settings()
        settings.compactEveryTurns = 1
        let channel = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try store.receiveTelegram([update(1), update(2)], settings: settings)
        await engine.setRunning(true)
        try await service.processNext()
        #expect(try store.telegramInputs(123).count == 2)
        await engine.setRunning(false)
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: "previous reply"))
        try await service.processNext()
        #expect(await engine.compactions == 1)
        #expect(await engine.submissions == [channel.jobID])
        #expect(try store.telegramInputs(123).isEmpty)
    }

    @Test func manualCompactionAndControlCommandsStayInsideTheChannel() async throws {
        let store = try store(), settings = settings()
        let channel = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try store.receiveTelegram([update(1, text: "/compact projetos")], settings: settings)
        try await service.processNext()
        #expect(await engine.compactions == 1)
        #expect(await engine.lastFocus == "projetos")
        #expect(try store.telegramInputs(123).isEmpty)
        _ = await service.control(TelegramCommandText("/agent codex")!, jobID: channel.jobID)
        #expect(try store.job(channel.jobID)?.preferredDestination == .codex)
        _ = await service.control(TelegramCommandText("/agent claude")!, jobID: channel.jobID)
        #expect(try store.job(channel.jobID)?.preferredDestination == .codex)
        let unrelated = Approval(jobID: "another", destination: .codex, tool: "shell", detail: "echo")
        await engine.addApproval(unrelated)
        _ = await service.control(TelegramCommandText("/approve \(unrelated.id)")!, jobID: channel.jobID)
        #expect(await engine.approvalAnswers == 0)
        _ = await service.control(TelegramCommandText("/agent automatic")!, jobID: channel.jobID)
        #expect(try store.job(channel.jobID)?.preferredDestination == nil)
    }

    @Test func failedCompactionDoesNotLoseOrBlockTheNextMessage() async throws {
        let store = try store()
        var settings = settings()
        settings.compactEveryTurns = 1
        let channel = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        await engine.failCompaction()
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: "previous"))
        try store.receiveTelegram([update(1)], settings: settings)
        try await service.processNext()
        #expect(await engine.submissions.count == 1)
        #expect(try store.telegramInputs(123).isEmpty)
    }

    @Test func deliveryFailureKeepsTheMessageAndRetryGoesOnlyToTheOwner() async throws {
        let store = try store(), settings = settings()
        let channel = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let transport = TelegramRetryTransport()
        let service = TelegramService(settings: settings, engine: engine, transport: transport)
        try store.insert(Event(jobID: channel.jobID, kind: .reply, text: "resposta"))
        await #expect(throws: TelegramAPIError.self) { try await service.deliverNext() }
        #expect(try store.nextTelegramOutput(123)?.text == "resposta")
        #expect(try await service.deliverNext())
        #expect(try store.nextTelegramOutput(123) == nil)
        #expect(await transport.sentTo == [456])
    }

    @Test func receiptsAreImmediateDurableAndNotDuplicatedOnPollingReplay() throws {
        let store = try store(), settings = settings()
        let channel = try store.telegramChannel(settings)
        try store.receiveTelegram([update(1, user: 999)], settings: settings)
        #expect(try store.nextTelegramOutput(123) == nil)
        try store.receiveTelegram([update(2), update(3)], settings: settings)
        let receipt = try #require(try store.nextTelegramOutput(123))
        #expect(receipt.text == "Recebi. Já vou responder.")
        try store.sentTelegram(receipt)
        try store.receiveTelegram([update(2), update(3)], settings: settings)
        #expect(try store.nextTelegramOutput(123) == nil)
        var job = try #require(try store.job(channel.jobID))
        job.status = .running
        try store.save(job)
        try store.receiveTelegram([update(4)], settings: settings)
        #expect(try store.nextTelegramOutput(123)?.text.contains("fila") == true)
    }

    @Test func batchingPreservesAllMessagesAndDoesNotCrossCompactOrMedia() throws {
        let store = try store(), settings = settings()
        let channel = try store.telegramChannel(settings)
        try store.receiveTelegram([update(1, text: "parte um"), update(2, text: "parte dois"),
                                   update(3, text: "/compact"), update(4, text: "parte três")], settings: settings)
        let batch = TelegramInput.batch(try store.telegramInputs(123))
        #expect(batch.map(\.updateID) == [1, 2])
        let job = try #require(try store.job(channel.jobID))
        let event = try store.saveSubmission(job, telegram: batch)
        #expect(event?.text == "parte um\n\nparte dois")
        #expect(event?.data?["updateIDs"]?.array?.compactMap(\.int) == [1, 2])
        #expect(try store.telegramInputs(123).map(\.updateID) == [3, 4])
        #expect(TelegramInput.batch([.init(botID: 123, updateID: 9, text: nil)]).isEmpty)
        let switches: [TelegramInput] = [.init(botID: 123, updateID: 10, text: "parte um"),
                                        .init(botID: 123, updateID: 11, text: "@codex parte dois"),
                                        .init(botID: 123, updateID: 12, text: "mais detalhes")]
        #expect(TelegramInput.batch(switches).map(\.updateID) == [10])
        #expect(TelegramInput.batch(Array(switches.dropFirst())).map(\.updateID) == [11, 12])
    }

    @Test func hermesImportRejectsMultipleOwnersWildcardsAndTokenMismatch() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "hermes-env-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        for owner in ["*", "456,789", "", "@username", "0", "-456"] {
            try "TELEGRAM_BOT_TOKEN=123:fake\nTELEGRAM_ALLOWED_USERS=\(owner)".write(to: file, atomically: true, encoding: .utf8)
            #expect(throws: KatusError.self) { try HermesTelegram.credentials(from: file) }
        }
        try "export TELEGRAM_BOT_TOKEN='123:fake' # secret\nTELEGRAM_ALLOWED_USERS=\"456\"".write(to: file, atomically: true, encoding: .utf8)
        let imported = try HermesTelegram.credentials(from: file)
        #expect(imported.settings.accountID == 456 && imported.settings.botID == 123)
        #expect(throws: KatusError.self) { try imported.settings.validate(token: "999:fake") }
    }

    @Test func settingsSavePreservesUnrelatedConfigAndNeverContainsTheToken() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "telegram-config-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"profile":"keep","unknown":{"keep":true},"telegram":{"enabled":false}}"#.utf8).write(to: file)
        let settings = settings()
        try settings.save(to: file)
        let json = try #require(JSONValue.parse(Data(contentsOf: file)))
        #expect(json["profile"]?.string == "keep")
        #expect(json["unknown"]?["keep"]?.bool == true)
        #expect(json["telegram"]?["accountID"]?.int == 456)
        let info = TelegramInfo(settings: settings, tokenHint: "…fake", connection: .connected, username: "test")
        let encoded = try JSONEncoder().encode(SettingsInfo(agents: AgentSettings(), telegram: info))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("123:fake"))
        #expect(try JSONDecoder().decode(SettingsInfo.self, from: encoded).telegram == info)
        try Data("broken config".utf8).write(to: file)
        #expect(throws: KatusError.self) { try settings.save(to: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "broken config")
    }

    @Test func changingOwnerCannotRedirectAnExistingConversation() throws {
        let store = try store()
        var settings = settings()
        let channel = try store.telegramChannel(settings)
        settings.accountID = 999
        #expect(throws: KatusError.self) { try store.validateTelegramOwner(settings) }
        settings.accountID = 456
        try store.validateTelegramOwner(settings)
        #expect(try store.telegramChannel(settings).jobID == channel.jobID)
    }
}

struct TelegramTestTransport: TelegramTransport {
    func validate(botID: Int64) async throws -> String { "test" }
    func updates(offset: Int64) async throws -> [TelegramUpdate] { [] }
    func send(text: String, html: String?, accountID: Int64) async throws {}
    func typing(accountID: Int64) async throws {}
    func download(_ media: TelegramMedia) async throws -> Data { throw TelegramMediaError.invalidDownload }
    func send(file: URL, caption: String, html: String?, accountID: Int64) async throws {}
}

actor TelegramTestEngine: TelegramEngine {
    nonisolated let store: Store
    var running = false
    var compactions = 0
    var lastFocus: String?
    var submissions: [String] = []
    var approvals: [Approval] = []
    var approvalAnswers = 0
    var compactFails = false
    var submitted: [Submission] = []
    var transcriptions = 0
    var cancelledJobs: [String] = []
    init(store: Store) { self.store = store }
    func setRunning(_ value: Bool) { running = value }
    func failCompaction() { compactFails = true }
    func addApproval(_ approval: Approval) { approvals.append(approval) }
    func isRunning(_ jobID: String) -> Bool { running }
    func settings() -> SettingsInfo { SettingsInfo(agents: AgentSettings(), availableDestinations: [.codex]) }
    func submit(_ submission: Submission) throws -> Job {
        let job = try store.job(submission.jobID)!
        try store.saveSubmission(job, telegram: submission.telegramInputs, text: submission.text, attachments: submission.attachments)
        submissions.append(job.id)
        submitted.append(submission)
        return job
    }
    func transcribe(wav: Data) throws -> String {
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        transcriptions += 1
        return "Procure os documentos do projeto."
    }
    func compact(_ jobID: String, focus: String?) throws -> String {
        compactions += 1
        if compactFails { throw KatusError("test failure") }
        lastFocus = focus
        try store.insert(Event(jobID: jobID, kind: .compact, text: "summary"))
        return "summary"
    }
    func cancel(_ jobID: String) -> Bool { cancelledJobs.append(jobID); running = false; return true }
    func setDestination(_ destination: Destination?, jobID: String) throws -> Job {
        var job = try store.job(jobID)!
        job.preferredDestination = destination
        try store.save(job)
        return job
    }
    func pendingApprovals() -> [Approval] { approvals }
    func answerApproval(_ id: String, with answer: ApprovalAnswer) -> Bool { approvalAnswers += 1; return true }
    func pendingQuestions() -> [UserQuestion] { [] }
    func answerQuestion(_ id: String, answers: QuestionAnswers?) -> Bool { false }
}

@Suite(.serialized) struct TelegramClientTests {
    private func client() -> TelegramClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TelegramURLProtocol.self]
        return TelegramClient(token: "123:fake-secret", session: URLSession(configuration: config))
    }

    @Test func pollingAndLegacyPlainTextUseCorrectFields() async throws {
        TelegramURLProtocol.handler = { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStreamData()) as! [String: Any]
            #expect(request.httpMethod == "POST")
            if request.url!.lastPathComponent == "getUpdates" {
                #expect(body["offset"] as? Int == 42)
                #expect(body["timeout"] as? Int == 25)
                #expect(body["allowed_updates"] as? [String] == ["message"])
                return (200, #"{"ok":true,"result":[{"update_id":42,"message":{"message_id":1,"from":{"id":456,"is_bot":false},"chat":{"id":456,"type":"private"},"text":"Olá"}}]}"#)
            }
            #expect(body["chat_id"] as? Int == 456)
            #expect(body["parse_mode"] == nil)
            #expect(body["text"] as? String == "<code> & _text_")
            return (200, #"{"ok":true,"result":{"message_id":7}}"#)
        }
        let api = client()
        let updates = try await api.updates(offset: 42)
        #expect(updates.first?.message?.text == "Olá")
        try await api.send(text: "<code> & _text_", accountID: 456)
    }

    @Test func convertedMarkdownUsesHTMLAndRetriesRejectedEntitiesAsPlainText() async throws {
        let formatted = try #require(TelegramFormatting.chunks("**Olá** & `x < 2`").first)
        var attempts = 0
        TelegramURLProtocol.handler = { request in
            attempts += 1
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStreamData()) as! [String: Any]
            #expect(body["chat_id"] as? Int == 456)
            if attempts == 1 {
                #expect(body["parse_mode"] as? String == "HTML")
                #expect(body["text"] as? String == "<b>Olá</b> &amp; <code>x &lt; 2</code>")
                return (400, #"{"ok":false,"error_code":400,"description":"Bad Request: can't parse entities: fake-secret"}"#)
            }
            #expect(body["parse_mode"] == nil)
            #expect(body["text"] as? String == "Olá & x < 2")
            return (200, #"{"ok":true,"result":{"message_id":8}}"#)
        }
        try await client().send(text: formatted.text, html: formatted.html, accountID: 456)
        #expect(attempts == 2)
        attempts = 0
        TelegramURLProtocol.handler = { _ in
            attempts += 1
            return (429, #"{"ok":false,"error_code":429,"parameters":{"retry_after":2}}"#)
        }
        await #expect(throws: TelegramAPIError.self) {
            try await client().send(text: formatted.text, html: formatted.html, accountID: 456)
        }
        #expect(attempts == 1)
    }

    @Test func typingIsSentOnlyToTheConfiguredOwner() async throws {
        TelegramURLProtocol.handler = { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStreamData()) as! [String: Any]
            #expect(request.url?.lastPathComponent == "sendChatAction")
            #expect(body["chat_id"] as? Int == 456)
            #expect(body["action"] as? String == "typing")
            #expect(request.timeoutInterval == 5)
            return (200, #"{"ok":true,"result":true}"#)
        }
        try await client().typing(accountID: 456)
    }

    @Test func apiRateLimitsAndNetworkErrorsNeverExposeTheToken() async throws {
        TelegramURLProtocol.handler = { _ in (429, #"{"ok":false,"error_code":429,"description":"fake-secret","parameters":{"retry_after":17}}"#) }
        do {
            try await client().send(text: "hi", accountID: 456)
            Issue.record("Expected rate limit")
        } catch let error as TelegramAPIError {
            #expect(error.retryAfter == 17)
            #expect(!error.localizedDescription.contains("fake-secret"))
        }
        TelegramURLProtocol.handler = { request in throw URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: request.url!]) }
        do {
            _ = try await client().updates(offset: 0)
            Issue.record("Expected network failure")
        } catch {
            #expect(!error.localizedDescription.contains("fake-secret"))
            #expect(!error.localizedDescription.contains("api.telegram.org"))
        }
    }

    @Test func tokenValidationRejectsAnotherBotAndExistingWebhook() async throws {
        TelegramURLProtocol.handler = { _ in (200, #"{"ok":true,"result":{"id":999,"is_bot":true}}"#) }
        await #expect(throws: KatusError.self) { try await client().validate(botID: 123) }
        TelegramURLProtocol.handler = { request in
            if request.url!.lastPathComponent == "getMe" { return (200, #"{"ok":true,"result":{"id":123,"is_bot":true}}"#) }
            return (200, #"{"ok":true,"result":{"url":"https://example.com/webhook"}}"#)
        }
        await #expect(throws: KatusError.self) { try await client().validate(botID: 123) }
    }

    @Test func fileDownloadUsesGetFileAndRejectsUnsafeOrOversizedFiles() async throws {
        TelegramURLProtocol.handler = { request in
            if request.url?.lastPathComponent == "getFile" {
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStreamData()) as! [String: Any]
                #expect(body["file_id"] as? String == "photo-id")
                return (200, #"{"ok":true,"result":{"file_id":"photo-id","file_size":3,"file_path":"photos/file_1.jpg"}}"#)
            }
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/file/bot123:fake-secret/photos/file_1.jpg")
            return (200, "png")
        }
        let media = TelegramMedia(kind: .photo, fileID: "photo-id", size: 3)
        #expect(try await client().download(media) == Data("png".utf8))
        for bad in ["../secrets", "/absolute", "https://example.com/file", "folder//file", "a?token", "a#fragment", "a%2Fb"] {
            #expect(!TelegramClient.safeRemotePath(bad))
        }
        TelegramURLProtocol.handler = { _ in
            Issue.record("Oversized media should be rejected before a network request")
            return (500, "")
        }
        var large = media; large.size = Int64(TelegramFiles.downloadLimit + 1)
        await #expect(throws: TelegramMediaError.self) { try await client().download(large) }
        TelegramURLProtocol.handler = { _ in (200, #"{"ok":true,"result":{"file_id":"photo-id","file_size":30000000,"file_path":"photos/a.jpg"}}"#) }
        await #expect(throws: TelegramMediaError.self) { try await client().download(media) }
    }

    @Test func uploadsUseMultipartAndFallbackToDocumentForUnsupportedMedia() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "telegram-upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "photo.png")
        try TelegramFiles.save(Data("binary-image".utf8), to: file)
        TelegramURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=Katus-") == true)
            let body = String(decoding: request.httpBody ?? request.httpBodyStreamData(), as: UTF8.self)
            #expect(body.contains("name=\"chat_id\"\r\n\r\n456\r\n"))
            #expect(body.contains("name=\"caption\"\r\n\r\n<b>Legenda</b>\r\n"))
            #expect(body.contains("name=\"parse_mode\"\r\n\r\nHTML\r\n"))
            #expect(body.contains("filename=\"photo.png\"") && body.contains("binary-image"))
            if request.url?.lastPathComponent == "sendPhoto" { return (400, #"{"ok":false,"error_code":400}"#) }
            #expect(request.url?.lastPathComponent == "sendDocument")
            #expect(body.contains("name=\"document\""))
            return (200, #"{"ok":true,"result":{"message_id":9}}"#)
        }
        try await client().send(file: file, caption: "Legenda", html: "<b>Legenda</b>", accountID: 456)
    }

    @Test func rejectedCaptionFormattingRetriesWithoutLosingTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "telegram-caption-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "photo.png")
        try TelegramFiles.save(Data("image-data".utf8), to: file)
        var attempts = 0
        TelegramURLProtocol.handler = { request in
            attempts += 1
            #expect(request.url?.lastPathComponent == "sendPhoto")
            let body = String(decoding: request.httpBody ?? request.httpBodyStreamData(), as: UTF8.self)
            #expect(body.contains("name=\"chat_id\"\r\n\r\n456\r\n"))
            #expect(body.contains("image-data"))
            if attempts == 1 {
                #expect(body.contains("name=\"parse_mode\""))
                return (400, #"{"ok":false,"error_code":400,"description":"Bad Request: can't parse entities"}"#)
            }
            #expect(!body.contains("name=\"parse_mode\""))
            #expect(body.contains("name=\"caption\"\r\n\r\nOlá & foto\r\n"))
            return (200, #"{"ok":true,"result":{"message_id":9}}"#)
        }
        try await client().send(file: file, caption: "Olá & foto", html: "<b>Olá</b> &amp; foto", accountID: 456)
        #expect(attempts == 2)
    }
}

private final class TelegramURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, body) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private extension URLRequest {
    func httpBodyStreamData() -> Data {
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

private actor TelegramRetryTransport: TelegramTransport {
    var failed = false
    var sentTo: [Int64] = []
    func validate(botID: Int64) async throws -> String { "test" }
    func updates(offset: Int64) async throws -> [TelegramUpdate] { [] }
    func typing(accountID: Int64) async throws {}
    func download(_ media: TelegramMedia) async throws -> Data { throw TelegramMediaError.invalidDownload }
    func send(file: URL, caption: String, html: String?, accountID: Int64) async throws {}
    func send(text: String, html: String?, accountID: Int64) throws {
        if !failed { failed = true; throw TelegramAPIError(code: 429, retryAfter: 1) }
        sentTo.append(accountID)
    }
}
