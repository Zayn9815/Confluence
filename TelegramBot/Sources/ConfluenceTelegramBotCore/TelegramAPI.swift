import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Telegram Bot API Models

public struct TGInlineKeyboardButton: Codable, Sendable, Equatable {
    public let text: String
    public let callback_data: String?
    public let url: String?

    public init(text: String, callbackData: String) {
        self.text = text
        self.callback_data = callbackData
        self.url = nil
    }

    public init(text: String, url: String) {
        self.text = text
        self.callback_data = nil
        self.url = url
    }
}

public struct TGInlineKeyboardMarkup: Codable, Sendable, Equatable {
    public let inline_keyboard: [[TGInlineKeyboardButton]]

    public init(rows: [[TGInlineKeyboardButton]]) {
        self.inline_keyboard = rows
    }
}

public struct TGUser: Decodable, Sendable {
    public let id: Int64
    public let first_name: String?
    public let username: String?
}

public struct TGChat: Decodable, Sendable {
    public let id: Int64
}

public struct TGMessage: Decodable, Sendable {
    public let message_id: Int64
    public let from: TGUser?
    public let chat: TGChat
    public let text: String?
}

public struct TGCallbackQuery: Decodable, Sendable {
    public let id: String
    public let from: TGUser
    public let message: TGMessage?
    public let data: String?
}

public struct TGUpdate: Decodable, Sendable {
    public let update_id: Int64
    public let message: TGMessage?
    public let callback_query: TGCallbackQuery?
}

private struct TGResponseEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let result: T?
    let description: String?
}

// MARK: - Telegram Bot API Client (Long-Polling + Inline Menus)

public struct TelegramAPIClient: Sendable {
    private let token: String
    private let http: CloudHTTPClient
    private let baseURL: String

    public init(token: String, http: CloudHTTPClient) {
        self.token = token
        self.http = http
        self.baseURL = "https://api.telegram.org/bot\(token)"
    }

    public func getUpdates(offset: Int64?, timeoutSeconds: Int = 25) async throws -> [TGUpdate] {
        var components = "\(baseURL)/getUpdates?timeout=\(timeoutSeconds)&allowed_updates=%5B%22message%22,%22callback_query%22%5D"
        if let offset {
            components += "&offset=\(offset)"
        }
        guard let url = URL(string: components) else {
            throw CloudHTTPError.invalidURL("getUpdates")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = TimeInterval(timeoutSeconds + 15)
        let res = try await http.send(req, maxRetries: 0)
        let env = try JSONDecoder().decode(TGResponseEnvelope<[TGUpdate]>.self, from: res.data)
        guard env.ok else {
            throw CloudHTTPError.decodingFailed(env.description ?? "getUpdates ok=false")
        }
        return env.result ?? []
    }

    public func sendMessage(
        chatID: Int64,
        htmlText: String,
        replyMarkup: TGInlineKeyboardMarkup? = nil
    ) async throws {
        struct Payload: Encodable {
            let chat_id: Int64
            let text: String
            let parse_mode: String
            let disable_web_page_preview: Bool
            let reply_markup: TGInlineKeyboardMarkup?
        }
        let body = Payload(
            chat_id: chatID,
            text: htmlText,
            parse_mode: "HTML",
            disable_web_page_preview: true,
            reply_markup: replyMarkup
        )
        try await postJSON(method: "sendMessage", payload: body)
    }

    public func editMessageText(
        chatID: Int64,
        messageID: Int64,
        htmlText: String,
        replyMarkup: TGInlineKeyboardMarkup? = nil
    ) async throws {
        struct Payload: Encodable {
            let chat_id: Int64
            let message_id: Int64
            let text: String
            let parse_mode: String
            let disable_web_page_preview: Bool
            let reply_markup: TGInlineKeyboardMarkup?
        }
        let body = Payload(
            chat_id: chatID,
            message_id: messageID,
            text: htmlText,
            parse_mode: "HTML",
            disable_web_page_preview: true,
            reply_markup: replyMarkup
        )
        try await postJSON(method: "editMessageText", payload: body)
    }

    public func answerCallbackQuery(id: String, text: String? = nil) async {
        struct Payload: Encodable {
            let callback_query_id: String
            let text: String?
        }
        let body = Payload(callback_query_id: id, text: text)
        try? await postJSON(method: "answerCallbackQuery", payload: body)
    }

    private func postJSON<P: Encodable>(method: String, payload: P) async throws {
        guard let url = URL(string: "\(baseURL)/\(method)") else {
            throw CloudHTTPError.invalidURL(method)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)
        _ = try await http.send(req, maxRetries: 1)
    }
}
