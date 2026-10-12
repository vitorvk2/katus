import Foundation

public struct TelegramSettings: Codable, Sendable, Equatable {
    public var enabled = false
    public var botID: Int64 = 0
    public var accountID: Int64 = 0
    public var compactEveryTurns = 20
    public var compactAfterMinutes = 360

    public init() {}

    /// Replace only this section, preserving unrelated and unknown configuration keys.
    public func save(to url: URL = Paths.config) throws {
        let data = try Data(contentsOf: url)
        guard var config = JSONValue.parse(data)?.object,
              let value = JSONValue.parse(try JSONEncoder().encode(self)) else {
            throw KatusError("Invalid config.json; Telegram settings were not changed.")
        }
        config["telegram"] = value
        try Data(JSONValue.object(config).compactText.utf8).write(to: url, options: .atomic)
    }

    public func validate(token: String?) throws {
        guard botID > 0, accountID > 0 else { throw KatusError("Telegram needs a positive botID and accountID.") }
        let parts = token?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        guard parts.count == 2, Int64(parts[0]) == botID, !parts[1].isEmpty,
              parts[1].utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw KatusError("Telegram token is missing or does not match botID.")
        }
        guard compactEveryTurns >= 0, compactAfterMinutes >= 0 else {
            throw KatusError("Telegram compaction intervals cannot be negative (0 disables a limit).")
        }
    }

    func accepts(_ message: TelegramMessage) -> Bool {
        message.chat.type == "private" && message.chat.id == accountID
            && message.from?.id == accountID && message.from?.is_bot == false
    }

    func shouldCompact(_ events: [Event], now: Date = .now) -> Bool {
        let last = events.lastIndex { $0.kind == .compact }
        let recent = events.suffix(from: last.map { $0 + 1 } ?? 0)
        let replies = recent.filter { $0.kind == .reply && $0.data?["delegated"]?.bool != true }
        guard !replies.isEmpty else { return false }
        if compactEveryTurns > 0 && replies.count >= compactEveryTurns { return true }
        let since = last.map { events[$0].ts } ?? recent.first?.ts ?? now
        return compactAfterMinutes > 0 && replies.count >= 2
            && now.timeIntervalSince(since) >= Double(compactAfterMinutes) * 60
    }
}

public enum TelegramConnection: String, Codable, Sendable {
    case disabled, connecting, connected, retrying
}

/// Safe to send to the app: the token itself is never included.
public struct TelegramInfo: Codable, Sendable, Equatable {
    public var settings: TelegramSettings
    public var tokenHint: String?
    public var connection: TelegramConnection = .disabled
    public var username: String?
    public var problem: String?
}

struct TelegramUser: Codable, Sendable {
    var id: Int64
    var is_bot: Bool
    var username: String?
}

struct TelegramMessage: Codable, Sendable {
    struct Chat: Codable, Sendable { var id: Int64; var type: String }
    var message_id: Int64
    var from: TelegramUser?
    var chat: Chat
    var text: String?
    var caption: String?
    var media_group_id: String?
    var photo: [TelegramRemoteFile]?
    var document: TelegramRemoteFile?
    var video: TelegramRemoteFile?
    var video_note: TelegramRemoteFile?
    var animation: TelegramRemoteFile?
    var audio: TelegramRemoteFile?
    var voice: TelegramRemoteFile?
    var sticker: TelegramRemoteFile?

    var media: [TelegramMedia] {
        let candidates: [(TelegramMedia.Kind, TelegramRemoteFile?)] = [
            (.photo, photo?.max {
                ($0.width ?? 0) * ($0.height ?? 0) < ($1.width ?? 0) * ($1.height ?? 0)
                    || ($0.width == nil && $1.width == nil && ($0.file_size ?? 0) < ($1.file_size ?? 0))
            }),
            (.animation, animation), (.video, video), (.videoNote, video_note),
            (.voice, voice), (.audio, audio), (.sticker, sticker), (.document, document)
        ]
        // Telegram also sets document for animations. Keep the attachment only once.
        guard let (kind, file) = candidates.first(where: { $0.1 != nil }), let file else { return [] }
        return [TelegramMedia(kind: kind, fileID: file.file_id, filename: file.file_name,
                              mimeType: file.mime_type, size: file.file_size, duration: file.duration)]
    }
}

struct TelegramRemoteFile: Codable, Sendable {
    var file_id: String
    var file_size: Int64?
    var file_name: String?
    var mime_type: String?
    var duration: Double?
    var file_path: String?
    var width: Int?
    var height: Int?
}

struct TelegramMedia: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case photo, document, video, videoNote, animation, audio, voice, sticker }
    var kind: Kind
    var fileID: String
    var filename: String?
    var mimeType: String?
    var size: Int64?
    var duration: Double?
}

struct TelegramUpdate: Codable, Sendable {
    var update_id: Int64
    var message: TelegramMessage?
}

struct TelegramInput: Codable, Sendable {
    var botID: Int64
    var updateID: Int64
    var text: String?
    var media: [TelegramMedia]?
    var albumID: String?
    var receivedAt: Date?

    var hasMedia: Bool { media?.isEmpty == false }
    /// A caption is content for the agent, never a channel control command.
    var command: TelegramCommandText? { hasMedia ? nil : text.flatMap(TelegramCommandText.init) }

    /// Merge queued texts without crossing a command, agent switch or media input.
    static func batch(_ inputs: [TelegramInput], limit: Int = 20) -> [TelegramInput] {
        // /new is a boundary even though the control worker handles it immediately.
        let ordinary = inputs.prefix { $0.command?.name != "/new" }.filter { !($0.command?.interrupts ?? false) }
        if let first = ordinary.first, first.hasMedia {
            guard let album = first.albumID else { return [first] }
            return Array(ordinary.prefix(10).prefix { $0.hasMedia && $0.albumID == album })
        }
        return ordinary.prefix(limit).enumerated().prefix { index, input in
            guard !input.hasMedia else { return false }
            guard let text = input.text, !text.isEmpty else { return false }
            if index > 0, Rules.analyze(text).forced != nil { return false }
            return TelegramCommandText(text) == nil
        }.map(\.element)
    }
}

/// Commands bypass the normal queue so an approval can unblock an earlier turn.
struct TelegramCommandText: Sendable {
    var name: String
    var argument: String

    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let first = parts.first, first.hasPrefix("/") else { return nil }
        name = String(first.split(separator: "@")[0]).lowercased()
        argument = parts.count > 1 ? String(parts[1]) : ""
    }

    var interrupts: Bool { ["/start", "/help", "/new", "/status", "/stop", "/approve", "/deny", "/answer", "/agent"].contains(name) }
}

/// Plain-text fallback; formatted messages are split by the converter before entering the outbox.
enum TelegramText {
    static func chunks(_ text: String, limit: Int = 4000) -> [String] {
        var chunks: [String] = [], chunk = "", count = 0
        // Scalar boundaries preserve surrogate pairs, including unusually long grapheme clusters.
        for scalar in text.unicodeScalars {
            let size = scalar.utf16.count
            if count + size > limit && !chunk.isEmpty { chunks.append(chunk); chunk = ""; count = 0 }
            chunk.unicodeScalars.append(scalar)
            count += size
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }
}

public enum HermesTelegram {
    /// Reads data only. Never source a shell file containing credentials.
    public static func credentials(from url: URL) throws -> (settings: TelegramSettings, token: String) {
        let text = try String(contentsOf: url, encoding: .utf8)
        var values: [String: String] = [:]
        for row in text.components(separatedBy: .newlines) {
            var line = row.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
            guard let equal = line.firstIndex(of: "=") else { continue }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard ["TELEGRAM_BOT_TOKEN", "TELEGRAM_ALLOWED_USERS"].contains(key) else { continue }
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'" {
                guard let end = value.dropFirst().firstIndex(of: quote) else { throw KatusError("Invalid Telegram value in Hermes .env.") }
                value = String(value[value.index(after: value.startIndex)..<end])
            } else if let comment = value.range(of: " #") { value = String(value[..<comment.lowerBound]) }
            values[key] = value.trimmingCharacters(in: .whitespaces)
        }
        guard let token = values["TELEGRAM_BOT_TOKEN"],
              let account = values["TELEGRAM_ALLOWED_USERS"], let accountID = Int64(account) else {
            throw KatusError("Hermes must have a Telegram token and exactly one numeric TELEGRAM_ALLOWED_USERS ID.")
        }
        var settings = TelegramSettings()
        settings.enabled = true
        settings.botID = Int64(token.split(separator: ":").first ?? "") ?? 0
        settings.accountID = accountID
        try settings.validate(token: token)
        return (settings, token)
    }
}
