import Foundation

struct TgUpdate {
    var updateId: Int
    var text: String
    var chatId: Int
    var name: String
}

struct TgError: Error, Equatable, ExpressibleByStringLiteral {
    var message: String
    init(_ message: String) { self.message = message }
    init(stringLiteral value: String) { self.message = value }
}

enum TelegramClient {
    static func getMe(token: String) async -> Result<String, TgError> {
        let data = await call(token: token, method: "getMe", body: [:])
        switch data {
        case .failure(let message):
            return .failure(message)
        case .success(let json):
            let user = json["result"] as? [String: Any]
            let name = user?["username"] as? String ?? ""
            if name.isEmpty { return .failure("У бота нет имени.") }
            return .success(name)
        }
    }

    static func getUpdates(token: String, offset: Int) async -> Result<[TgUpdate], TgError> {
        let data = await call(token: token, method: "getUpdates", body: [
            "offset": offset,
            "timeout": 0,
            "limit": 10,
            "allowed_updates": ["message"],
        ])
        switch data {
        case .failure(let message):
            return .failure(message)
        case .success(let json):
            let list = json["result"] as? [[String: Any]] ?? []
            let updates: [TgUpdate] = list.compactMap { item -> TgUpdate? in
                guard let id = item["update_id"] as? Int,
                      let message = item["message"] as? [String: Any],
                      let chat = message["chat"] as? [String: Any],
                      let chatId = chat["id"] as? Int else { return nil }
                let from = message["from"] as? [String: Any]
                return TgUpdate(
                    updateId: id,
                    text: (message["text"] as? String ?? "").prefix(2000).description,
                    chatId: chatId,
                    name: from?["first_name"] as? String ?? "кто-то"
                )
            }
            return .success(updates)
        }
    }

    static func send(token: String, chatId: Int, text: String) async -> Result<Void, TgError> {
        let data = await call(token: token, method: "sendMessage", body: [
            "chat_id": chatId,
            "text": String(text.prefix(3500)),
        ])
        switch data {
        case .failure(let message):
            return .failure(message)
        case .success:
            return .success(())
        }
    }

    private static func call(token: String, method: String, body: [String: Any]) async -> Result<[String: Any], TgError> {
        guard token.range(of: #"^\d{6,12}:[A-Za-z0-9_-]{30,}$"#, options: .regularExpression) != nil else {
            return .failure("Токен не похож на токен BotFather.")
        }
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            return .failure("Плохой адрес.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            if json["ok"] as? Bool == true { return .success(json) }
            return .failure(TgError(json["description"] as? String ?? "Telegram отказал."))
        } catch {
            return .failure("Сеть до Telegram не открылась.")
        }
    }
}
