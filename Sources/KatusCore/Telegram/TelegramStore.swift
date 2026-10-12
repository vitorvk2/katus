import Foundation
import GRDB

struct TelegramChannel: Codable, FetchableRecord, PersistableRecord, Sendable {
    var botID: Int64
    var accountID: Int64
    var jobID: String
    var offset: Int64 = 0
    var lastEventID: Int64 = 0
}

extension TelegramInput: FetchableRecord, PersistableRecord {
    static let databaseTableName = "telegramInbox"
}

struct TelegramOutput: Codable, FetchableRecord, PersistableRecord, Sendable {
    static let databaseTableName = "telegramOutbox"
    var id: Int64?
    var botID: Int64
    var text: String
    var file: String?
    var html: String?
}

extension Store {
    func validateTelegramOwner(_ settings: TelegramSettings) throws {
        try db.read { db in
            if let channel = try TelegramChannel.fetchOne(db, key: settings.botID), channel.accountID != settings.accountID {
                throw KatusError("This bot already has a conversation with another account. Use a different bot to change the owner.")
            }
        }
    }

    func telegramChannel(_ settings: TelegramSettings) throws -> TelegramChannel {
        try db.write { db in
            if let channel = try TelegramChannel.fetchOne(db, key: settings.botID) {
                guard channel.accountID == settings.accountID else {
                    throw KatusError("Telegram accountID changed. Use a different bot to keep conversations separate.")
                }
                return channel
            }
            let channel = TelegramChannel(botID: settings.botID, accountID: settings.accountID, jobID: Job.newID())
            var job = Job(id: channel.jobID, title: "Telegram", isPrivate: false, cwd: nil)
            job.status = .done
            try job.insert(db)
            try channel.insert(db)
            return channel
        }
    }

    /// Persist the cursor and authorized inputs together before acknowledging them to Telegram.
    func receiveTelegram(_ updates: [TelegramUpdate], settings: TelegramSettings) throws {
        try db.write { db in
            guard var channel = try TelegramChannel.fetchOne(db, key: settings.botID) else { throw KatusError("Telegram channel is missing.") }
            var received = 0
            for update in updates.sorted(by: { $0.update_id < $1.update_id }) where update.update_id >= channel.offset {
                if let message = update.message, settings.accepts(message) {
                    let media = message.media
                    let input = TelegramInput(botID: settings.botID, updateID: update.update_id,
                                              text: message.text ?? (media.isEmpty ? nil : message.caption), media: media.isEmpty ? nil : media,
                                              albumID: message.media_group_id, receivedAt: .now)
                    try input.insert(db, onConflict: .ignore)
                    if input.hasMedia || (input.text != nil && input.command == nil) { received += 1 }
                }
                channel.offset = update.update_id + 1
            }
            if received > 0 {
                let busy = try Job.fetchOne(db, key: channel.jobID)?.status == .running
                let notice = busy ? "Recebi. Estou concluindo a resposta anterior; sua mensagem ficou na fila."
                                  : "Recebi. Já vou responder."
                try Self.enqueueTelegram(notice, botID: settings.botID, db: db)
            }
            try channel.update(db)
        }
    }

    func telegramOffset(_ botID: Int64) throws -> Int64 {
        try db.read { try TelegramChannel.fetchOne($0, key: botID)?.offset ?? 0 }
    }

    func telegramInputs(_ botID: Int64) throws -> [TelegramInput] {
        try db.read { try TelegramInput.filter(Column("botID") == botID).order(Column("updateID")).fetchAll($0) }
    }

    /// Rotation, acknowledgement and confirmation are one transaction: replaying /new cannot
    /// create another conversation. Later inputs stay queued for the fresh conversation.
    func newTelegramConversation(_ input: TelegramInput, settings: TelegramSettings) throws -> (previousJobID: String, files: [String])? {
        try db.write { db in
            guard input.botID == settings.botID, input.command?.name == "/new",
                  try TelegramInput.fetchOne(db, key: ["botID": input.botID, "updateID": input.updateID]) != nil else { return nil }
            guard var channel = try TelegramChannel.fetchOne(db, key: settings.botID), channel.accountID == settings.accountID else {
                throw KatusError("Telegram channel owner does not match.")
            }
            let previousID = channel.jobID
            let previous = try Job.fetchOne(db, key: previousID)
            var job = Job(id: Job.newID(), title: "Telegram", isPrivate: previous?.isPrivate ?? false,
                          cwd: previous?.cwd, projectID: previous?.projectID)
            job.status = .done
            job.preferredDestination = previous?.preferredDestination
            job.sandboxed = previous?.sandboxed
            job.effort = previous?.effort
            try job.insert(db)

            let pending = TelegramInput.filter(Column("botID") == settings.botID && Column("updateID") <= input.updateID)
            let earlier = try pending.order(Column("updateID")).fetchAll(db).filter { $0.updateID < input.updateID }
            if previous != nil {
                let details = earlier.map { item in
                    ([item.text].compactMap { $0 } + (item.media ?? []).map { "Anexo: \(TelegramFiles.filename($0))" }).joined(separator: "\n")
                }.joined(separator: "\n\n")
                var event = Event(jobID: previousID, kind: .warning,
                                  text: "Conversa encerrada no Telegram por /new." + (details.isEmpty ? "" : "\nMensagens pendentes não executadas:\n\(details)"),
                                  data: .object(["source": .string("telegram"), "nextJobID": .string(job.id)]))
                try event.insert(db)
            }
            try pending.deleteAll(db)
            let outgoing = TelegramOutput.filter(Column("botID") == settings.botID)
            let files = try outgoing.fetchAll(db).compactMap(\.file)
            try outgoing.deleteAll(db)
            channel.jobID = job.id
            channel.lastEventID = 0
            try channel.update(db)
            var reply = "Nova conversa iniciada. Agente: \(job.preferredDestination?.rawValue ?? "automatic")."
            if !earlier.isEmpty { reply += "\nOs envios pendentes anteriores foram encerrados; o histórico permanece salvo no Katus." }
            try Self.enqueueTelegram(reply, botID: settings.botID, db: db)
            return (previousID, files)
        }
    }

    /// The input event and the queue acknowledgement cannot get separated by an engine restart.
    @discardableResult
    func saveSubmission(_ job: Job, telegram: [TelegramInput]?, text: String? = nil, attachments: [String]? = nil) throws -> Event? {
        try db.write { db in
            if let telegram, let first = telegram.first {
                guard try TelegramChannel.fetchOne(db, key: first.botID)?.jobID == job.id,
                      try telegram.allSatisfy({ input in
                          guard input.botID == first.botID else { return false }
                          return try TelegramInput.fetchOne(db, key: ["botID": input.botID, "updateID": input.updateID]) != nil
                      }) else { throw KatusError("Telegram conversation changed before this message could be submitted.") }
            }
            try job.save(db)
            guard let telegram, let first = telegram.first else { return nil }
            var content = text ?? telegram.compactMap(\.text).joined(separator: "\n\n")
            if let attachments, !attachments.isEmpty {
                content += "\n\n" + attachments.map { "Attached: \($0)" }.joined(separator: "\n")
            }
            let analysis = Rules.analyze(content)
            var event = Event(jobID: job.id, kind: .input, text: analysis.text, data: .object([
                "source": .string("telegram"), "updateID": .number(Double(first.updateID)),
                "updateIDs": .array(telegram.map { .number(Double($0.updateID)) }),
                "tokens": .number(Double(analysis.tokens))
            ]))
            try event.insert(db)
            for input in telegram { try input.delete(db) }
            return event
        }
    }

    func finishTelegram(_ input: TelegramInput, reply: String?) throws {
        try finishTelegram([input], reply: reply)
    }

    func finishTelegram(_ inputs: [TelegramInput], reply: String?) throws {
        try db.write { db in
            let pending = try inputs.filter { try TelegramInput.fetchOne(db, key: ["botID": $0.botID, "updateID": $0.updateID]) != nil }
            if let reply, let input = pending.first { try Self.enqueueTelegram(reply, botID: input.botID, db: db) }
            for input in pending { try input.delete(db) }
        }
    }

    func telegramChannel(for jobID: String) throws -> TelegramChannel? {
        try db.read { try TelegramChannel.filter(Column("jobID") == jobID).fetchOne($0) }
    }

    func enqueueTelegramFile(_ file: URL, caption: String, botID: Int64) throws {
        let parts = TelegramFormatting.chunks(caption, limit: 1024)
        guard parts.count <= 1 else { throw KatusError("Telegram file captions must be at most 1024 characters after formatting.") }
        let caption = parts.first ?? TelegramFormattedText(text: "", html: nil)
        try db.write { try TelegramOutput(botID: botID, text: caption.text, file: file.path, html: caption.html).insert($0) }
    }

    func failTelegramOutput(_ output: TelegramOutput, reason: String) throws {
        try db.write { db in
            guard let id = output.id, try TelegramOutput.fetchOne(db, key: id) != nil else { return }
            try Self.enqueueTelegram(reason, botID: output.botID, db: db)
            try output.delete(db)
        }
    }

    func relayTelegramEvents(_ botID: Int64, render: (Event) -> String?) throws {
        try db.write { db in
            guard var channel = try TelegramChannel.fetchOne(db, key: botID) else { return }
            let events = try Event.filter(Column("jobID") == channel.jobID && Column("id") > channel.lastEventID)
                .order(Column("id")).limit(200).fetchAll(db)
            for event in events {
                if let text = render(event) { try Self.enqueueTelegram(text, botID: botID, db: db) }
                channel.lastEventID = event.id ?? channel.lastEventID
            }
            try channel.update(db)
        }
    }

    private static func enqueueTelegram(_ text: String, botID: Int64, db: Database) throws {
        for chunk in TelegramFormatting.chunks(text) {
            try TelegramOutput(botID: botID, text: chunk.text, html: chunk.html).insert(db)
        }
    }

    func nextTelegramOutput(_ botID: Int64) throws -> TelegramOutput? {
        try db.read { try TelegramOutput.filter(Column("botID") == botID).order(Column("id")).fetchOne($0) }
    }

    func sentTelegram(_ output: TelegramOutput) throws {
        try db.write { _ = try output.delete($0) }
    }
}
