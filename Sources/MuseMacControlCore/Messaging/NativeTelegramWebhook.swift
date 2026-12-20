import Foundation

/// Metadata-only wake-up webhook. Never includes message text.
final class NativeTelegramWebhook: @unchecked Sendable {
    private let dataDir: URL
    private let lock = NSLock()
    private var pending: [String: (meta: [String: Any], count: Int)] = [:]
    private var warned = false

    init(dataDir: URL) {
        self.dataDir = dataDir
    }

    func isWatched(chatID: String) -> Bool {
        let url = dataDir.appendingPathComponent("watched_chats.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["telegram"] as? [Any] else {
            return false
        }
        return list.contains { String(describing: $0) == chatID }
    }

    func notify(_ meta: [String: Any]) {
        guard let chatID = meta["chat_id"] as? String else { return }
        let key = "telegram:\(chatID)"
        lock.lock()
        if var existing = pending[key] {
            existing.meta = meta
            existing.count += 1
            pending[key] = existing
            lock.unlock()
            return
        }
        pending[key] = (meta, 1)
        lock.unlock()
        let delay = debounceSeconds()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.flush(key)
        }
    }

    private func flush(_ key: String) {
        lock.lock()
        let entry = pending.removeValue(forKey: key)
        lock.unlock()
        guard var payload = entry?.meta else { return }
        payload["count"] = entry?.count ?? 1
        post(payload)
    }

    private func post(_ payload: [String: Any]) {
        let conf = config()
        guard !conf.url.isEmpty, !conf.key.isEmpty else {
            lock.lock()
            let already = warned
            warned = true
            lock.unlock()
            _ = already
            return
        }
        guard let url = URL(string: conf.url),
              let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(conf.headerValue, forHTTPHeaderField: conf.headerName)
        request.httpBody = body
        let session = URLSession(configuration: .ephemeral)
        let retryRequest = request
        session.dataTask(with: request) { _, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code >= 500 || code == 429 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    session.dataTask(with: retryRequest).resume()
                }
            }
        }.resume()
    }

    private func debounceSeconds() -> TimeInterval {
        let raw = config().debounce
        return raw > 0 ? raw : 20
    }

    private func config() -> (url: String, key: String, headerName: String, headerValue: String, debounce: TimeInterval) {
        var fileVals: [String: String] = [:]
        let envFile = dataDir.appendingPathComponent(".webhook.env")
        if let text = try? String(contentsOf: envFile, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                var key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("export ") { key = String(key.dropFirst(7)) }
                var value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                    value = String(value.dropFirst().dropLast())
                }
                fileVals[key] = value
            }
        }
        func value(_ key: String) -> String {
            ProcessInfo.processInfo.environment[key] ?? fileVals[key] ?? ""
        }
        let url = value("MSG_WEBHOOK_URL")
        let key = value("MSG_WEBHOOK_KEY")
        let header = value("MSG_WEBHOOK_KEY_HEADER").isEmpty ? "Authorization: Bearer <key>" : value("MSG_WEBHOOK_KEY_HEADER")
        let debounce = TimeInterval(value("MSG_WEBHOOK_DEBOUNCE_S")) ?? 20
        let parsed = authHeader(header, key: key)
        return (url, key, parsed.0, parsed.1, debounce)
    }

    private func authHeader(_ template: String, key: String) -> (String, String) {
        guard let colon = template.firstIndex(of: ":") else {
            return (template.trimmingCharacters(in: .whitespaces), key)
        }
        let name = String(template[..<colon]).trimmingCharacters(in: .whitespaces)
        let value = String(template[template.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        if value.contains("<key>") {
            return (name, value.replacingOccurrences(of: "<key>", with: key))
        }
        if value.isEmpty { return (name, key) }
        return (name, value + " " + key)
    }
}
