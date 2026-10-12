import Foundation

struct TelegramAPIError: Error, LocalizedError {
    var code: Int
    var retryAfter: Int?
    var formattingRejected: Bool = false
    var errorDescription: String? {
        switch code {
        case 401: "Telegram rejected the bot token (401)."
        case 403: "Telegram cannot deliver to the owner: open the bot and send /start (403)."
        case 409: "Telegram polling conflict: stop the Hermes gateway or other consumer of this bot (409)."
        case 429: "Telegram rate limit; delivery will be retried (429)."
        default: "Telegram request failed (\(code)); it will be retried."
        }
    }
}

protocol TelegramTransport: Sendable {
    func validate(botID: Int64) async throws -> String
    func updates(offset: Int64) async throws -> [TelegramUpdate]
    func send(text: String, html: String?, accountID: Int64) async throws
    func typing(accountID: Int64) async throws
    func download(_ media: TelegramMedia) async throws -> Data
    func send(file: URL, caption: String, html: String?, accountID: Int64) async throws
}

public struct TelegramClient: TelegramTransport, Sendable {
    private let token: String
    private let session: URLSession

    public init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    public func validate(botID: Int64) async throws -> String {
        let me: TelegramUser = try await call("getMe", body: [:])
        guard me.is_bot, me.id == botID else { throw KatusError("Telegram returned a different bot ID.") }
        struct Webhook: Decodable { var url: String }
        let webhook: Webhook = try await call("getWebhookInfo", body: [:])
        guard webhook.url.isEmpty else {
            throw KatusError("This Telegram bot has a webhook. Remove it before enabling Katus polling.")
        }
        return me.username ?? String(me.id)
    }

    func updates(offset: Int64) async throws -> [TelegramUpdate] {
        try await call("getUpdates", body: ["offset": offset, "timeout": 25, "allowed_updates": ["message"]])
    }

    func send(text: String, html: String? = nil, accountID: Int64) async throws {
        struct Sent: Decodable { var message_id: Int64 }
        var body: [String: Any] = ["chat_id": accountID, "text": html ?? text,
                                  "link_preview_options": ["is_disabled": true]]
        if html != nil { body["parse_mode"] = "HTML" }
        do { let _: Sent = try await call("sendMessage", body: body) }
        catch let error as TelegramAPIError where html != nil && error.formattingRejected {
            // A rejected request wasn't delivered. Retry once without formatting; network/429
            // failures still leave this exact chunk in the durable outbox.
            try await send(text: text, html: nil, accountID: accountID)
        }
    }

    func typing(accountID: Int64) async throws {
        let _: Bool = try await call("sendChatAction", body: ["chat_id": accountID, "action": "typing"], timeout: 5)
    }

    func download(_ media: TelegramMedia) async throws -> Data {
        if let size = media.size, size > TelegramFiles.downloadLimit { throw TelegramMediaError.tooLarge }
        let file: TelegramRemoteFile
        do { file = try await call("getFile", body: ["file_id": media.fileID]) }
        catch let error as TelegramAPIError where [400, 404, 413].contains(error.code) {
            throw TelegramMediaError.invalidDownload
        }
        if let size = file.file_size, size > TelegramFiles.downloadLimit { throw TelegramMediaError.tooLarge }
        guard let path = file.file_path, Self.safeRemotePath(path),
              let url = URL(string: "https://api.telegram.org/file/bot\(token)/\(path)") else {
            throw TelegramMediaError.invalidDownload
        }
        let (data, response) = try await perform(URLRequest(url: url, timeoutInterval: 120))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            if [400, 404, 413].contains(code) { throw TelegramMediaError.invalidDownload }
            throw TelegramAPIError(code: code, retryAfter: nil)
        }
        guard !data.isEmpty else { throw TelegramMediaError.invalidDownload }
        guard data.count <= TelegramFiles.downloadLimit else { throw TelegramMediaError.tooLarge }
        if let size = file.file_size, size != data.count { throw KatusError("Telegram file download was incomplete; retrying.") }
        return data
    }

    static func safeRemotePath(_ path: String) -> Bool {
        !path.isEmpty && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
            }
        }
    }

    func send(file: URL, caption: String, html: String? = nil, accountID: Int64) async throws {
        let data = try TelegramFiles.read(file, limit: TelegramFiles.uploadLimit)
        var field = TelegramFiles.uploadField(file, size: data.count)
        do { try await upload(data, file: file, field: field, caption: caption, html: html, accountID: accountID) }
        catch let error as TelegramAPIError where error.code == 400 && field != "document" {
            // An uncommon codec or image dimension can still be sent losslessly as a document.
            field = "document"
            try await upload(data, file: file, field: field, caption: caption, html: html, accountID: accountID)
        }
    }

    private func upload(_ data: Data, file: URL, field: String, caption: String, html: String?, accountID: Int64) async throws {
        let method = "send" + field.prefix(1).uppercased() + field.dropFirst()
        let boundary = "Katus-" + UUID().uuidString
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        var fields = [("chat_id", String(accountID)), ("caption", html ?? caption)]
        if html != nil { fields.append(("parse_mode", "HTML")) }
        for (key, value) in fields {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        let name = TelegramFiles.safeName(file.lastPathComponent)
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")
        var request = URLRequest(url: URL(string: "https://api.telegram.org/bot\(token)/\(method)")!, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (responseData, response) = try await perform(request)
        struct Sent: Decodable { var message_id: Int64 }
        do { let _: Sent = try decode(responseData, response: response) }
        catch let error as TelegramAPIError where html != nil && error.formattingRejected {
            try await upload(data, file: file, field: field, caption: caption, html: nil, accountID: accountID)
        }
    }

    private struct Envelope<T: Decodable>: Decodable {
        var ok: Bool
        var result: T?
        var error_code: Int?
        var description: String?
        var parameters: Parameters?
        struct Parameters: Decodable { var retry_after: Int? }
    }

    private func call<T: Decodable>(_ method: String, body: [String: Any], timeout: TimeInterval = 40) async throws -> T {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            throw KatusError("Invalid Telegram token.")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await perform(request)
        return try decode(data, response: response)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            // URLSession errors can include the token-bearing URL. Never forward them.
            throw KatusError("Telegram network request failed (\((error as NSError).code)).")
        }
    }

    private func decode<T: Decodable>(_ data: Data, response: URLResponse) throws -> T {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw TelegramAPIError(code: code, retryAfter: nil)
        }
        guard envelope.ok, let result = envelope.result else {
            let code = envelope.error_code ?? code
            // Classify formatting errors, but never expose Telegram's raw error (may include secrets).
            let formatting = code == 400 && (envelope.description?.lowercased().contains("can't parse entities") == true)
            throw TelegramAPIError(code: code, retryAfter: envelope.parameters?.retry_after, formattingRejected: formatting)
        }
        return result
    }
}
