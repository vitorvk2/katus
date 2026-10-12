import Foundation
import Testing
@testable import KatusCore

@Suite struct TelegramNewTests {
    private func settings() -> TelegramSettings {
        var value = TelegramSettings()
        value.enabled = true; value.botID = 123; value.accountID = 456
        return value
    }

    private func update(_ id: Int64, _ text: String, owner: Int64 = 456, type: String = "private") -> TelegramUpdate {
        TelegramUpdate(update_id: id, message: TelegramMessage(message_id: id,
            from: .init(id: owner, is_bot: false), chat: .init(id: 456, type: type), text: text))
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "telegram-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func newCancelsTheOldTurnKeepsTheAgentAndSwitchesAllSubsequentWork() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        let channel = try store.telegramChannel(settings)
        var previous = try #require(try store.job(channel.jobID))
        previous.preferredDestination = .codex
        previous.capsule = "old context"
        previous.cwd = root.path
        try store.save(previous)
        try store.insert(Event(jobID: previous.id, kind: .reply, text: "old response"))
        let engine = TelegramTestEngine(store: store)
        await engine.setRunning(true)
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try store.receiveTelegram([update(1, "old queued input"), update(2, "/new@my_bot"),
                                   update(3, "new input"), update(4, "/status")], settings: settings)
        try await service.processNext()
        #expect(await engine.submitted.isEmpty)
        try await service.processControls()
        let next = try store.telegramChannel(settings)
        #expect(next.jobID != previous.id && next.accountID == channel.accountID)
        #expect(next.offset == 5 && next.lastEventID == 0)
        #expect(await engine.cancelledJobs == [previous.id])
        let job = try #require(try store.job(next.jobID))
        #expect(job.preferredDestination == .codex && job.cwd == root.path)
        #expect(job.capsule == nil && job.lastDestination == nil && job.worktree == nil)
        #expect(try store.events(of: next.jobID).isEmpty)
        #expect(try store.job(previous.id)?.capsule == "old context")
        #expect(try store.events(of: previous.id).contains { $0.kind == .warning && $0.text?.contains("old queued input") == true })
        #expect(try store.telegramInputs(123).map(\.updateID) == [3])
        var replies: [String] = []
        while let output = try store.nextTelegramOutput(123) {
            replies.append(output.text); try store.sentTelegram(output)
        }
        #expect(replies.count == 2)
        #expect(replies[0].contains("Nova conversa iniciada. Agente: codex."))
        #expect(replies[1].contains(next.jobID) && !replies[1].contains(previous.id))
        // Late events from the cancelled agent cannot enter the new channel.
        try store.insert(Event(jobID: previous.id, kind: .reply, text: "late old reply"))
        try store.relayTelegramEvents(123, render: TelegramService.render)
        #expect(try store.nextTelegramOutput(123) == nil)
        try await service.processNext()
        #expect(await engine.submissions == [next.jobID])
        #expect(await engine.submitted.first?.text == "new input")
        #expect(try store.events(of: next.jobID).first?.text == "new input")
    }

    @Test func restartAndDuplicateUpdatesCannotRotateTwice() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "test.sqlite"), store = try Store(path: path), settings = settings()
        _ = try store.telegramChannel(settings)
        try store.receiveTelegram([update(10, "/new"), update(11, "continue here")], settings: settings)
        let command = try #require(try store.telegramInputs(123).first)
        let first = try #require(try store.newTelegramConversation(command, settings: settings))
        let next = try store.telegramChannel(settings)
        #expect(next.jobID != first.previousJobID)
        let reopened = try Store(path: path)
        try reopened.receiveTelegram([update(10, "/new"), update(11, "continue here")], settings: settings)
        #expect(try reopened.newTelegramConversation(command, settings: settings) == nil)
        #expect(try reopened.telegramChannel(settings).jobID == next.jobID)
        let engine = TelegramTestEngine(store: reopened)
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try await service.processControls()
        try await service.processNext()
        #expect(await engine.submissions == [next.jobID])
        #expect(await engine.cancelledJobs.isEmpty)
        let confirmation = try #require(try reopened.nextTelegramOutput(123))
        #expect(confirmation.text.hasPrefix("Nova conversa iniciada."))
        try reopened.sentTelegram(confirmation)
        #expect(try reopened.nextTelegramOutput(123) == nil)
    }

    @Test func resetRejectsStaleSubmissionsAndClosesOnlyEarlierInputsAndOutputs() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        let previous = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store)
        let service = TelegramService(settings: settings, engine: engine, transport: TelegramTestTransport())
        try store.receiveTelegram([update(1, "old input")], settings: settings)
        let stale = try store.telegramInputs(123)
        let staleOutput = try #require(try store.nextTelegramOutput(123))
        let staged = root.appending(path: "outbox/uuid/photo.png")
        try TelegramFiles.save(Data("image".utf8), to: staged)
        try store.enqueueTelegramFile(staged, caption: "old caption", botID: 123)
        try store.receiveTelegram([update(2, "/new"), update(3, "next input")], settings: settings)
        try await service.processControls()
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        var oldJob = try #require(try store.job(previous.jobID)); oldJob.status = .running
        #expect(throws: KatusError.self) { try store.saveSubmission(oldJob, telegram: stale) }
        #expect(try store.job(previous.jobID)?.status == .done)
        try store.finishTelegram(stale, reply: "stale error")
        try store.failTelegramOutput(staleOutput, reason: "stale upload error")
        let confirmation = try #require(try store.nextTelegramOutput(123))
        try store.sentTelegram(confirmation)
        #expect(try store.nextTelegramOutput(123) == nil)
        #expect(try store.telegramInputs(123).map(\.updateID) == [3])
    }

    @Test func onlyTheOwnerCanResetAndCaptionsAreNeverCommands() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        let previous = try store.telegramChannel(settings)
        let service = TelegramService(settings: settings, engine: TelegramTestEngine(store: store), transport: TelegramTestTransport())
        var media = update(3, "")
        media.message?.text = nil; media.message?.caption = "/new"
        media.message?.document = .init(file_id: "document")
        try store.receiveTelegram([update(1, "/new", owner: 999), update(2, "/new", type: "group"), media], settings: settings)
        try await service.processControls()
        #expect(try store.telegramChannel(settings).jobID == previous.jobID)
        #expect(try store.telegramInputs(123).count == 1)
        #expect(try store.telegramInputs(123).first?.command == nil)
        let batch = TelegramInput.batch([.init(botID: 123, updateID: 4, text: "before"),
                                         .init(botID: 123, updateID: 5, text: "/new"),
                                         .init(botID: 123, updateID: 6, text: "after")])
        #expect(batch.map(\.updateID) == [4])
    }

    @Test func resetDuringDownloadDoesNotSubmitMediaToEitherConversation() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        let previous = try store.telegramChannel(settings)
        let engine = TelegramTestEngine(store: store), transport = TelegramDownloadGate()
        let service = TelegramService(settings: settings, engine: engine, transport: transport, filesRoot: root)
        var media = update(1, "")
        media.message?.text = nil; media.message?.document = .init(file_id: "document", file_name: "file.txt")
        try store.receiveTelegram([media], settings: settings)
        let preparing = Task { try await service.processNext() }
        await transport.waitForDownload()
        try store.receiveTelegram([update(2, "/new"), update(3, "fresh request")], settings: settings)
        try await service.processControls()
        await transport.finishDownload()
        try await preparing.value
        #expect(await engine.submitted.isEmpty)
        try await service.processNext()
        #expect(await engine.submitted.count == 1)
        #expect(await engine.submitted.first?.text == "fresh request")
        #expect(await engine.submitted.first?.jobID != previous.jobID)
        #expect(await engine.submitted.first?.attachments?.isEmpty == true)
    }

    @Test func newCanRecoverADeletedConversationAndApplyLaterAgentCommands() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appending(path: "test.sqlite")), settings = settings()
        let previous = try store.telegramChannel(settings)
        var job = try #require(try store.job(previous.jobID)); job.deletedAt = .now
        try store.save(job)
        let service = TelegramService(settings: settings, engine: TelegramTestEngine(store: store), transport: TelegramTestTransport())
        try store.receiveTelegram([update(1, "/new"), update(2, "/agent codex")], settings: settings)
        try await service.processControls()
        let next = try store.telegramChannel(settings)
        #expect(next.jobID != previous.jobID)
        #expect(try store.job(next.jobID)?.deletedAt == nil)
        #expect(try store.job(next.jobID)?.preferredDestination == .codex)
        #expect(try store.job(previous.jobID)?.deletedAt != nil)
    }
}

private actor TelegramDownloadGate: TelegramTransport {
    private var download: CheckedContinuation<Data, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    func validate(botID: Int64) async throws -> String { "test" }
    func updates(offset: Int64) async throws -> [TelegramUpdate] { [] }
    func send(text: String, html: String?, accountID: Int64) async throws {}
    func typing(accountID: Int64) async throws {}
    func send(file: URL, caption: String, html: String?, accountID: Int64) async throws {}
    func download(_ media: TelegramMedia) async throws -> Data {
        await withCheckedContinuation { continuation in
            download = continuation; waiting?.resume(); waiting = nil
        }
    }
    func waitForDownload() async {
        if download == nil { await withCheckedContinuation { waiting = $0 } }
    }
    func finishDownload() { download?.resume(returning: Data("file".utf8)); download = nil }
}
