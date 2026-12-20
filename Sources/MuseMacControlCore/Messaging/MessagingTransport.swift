import Darwin
import Foundation

public enum MessagingTransportError: Error, Equatable, CustomStringConvertible {
    case socketMissing
    case timeout
    case badResponse
    case remote(String)
    case processFailed(String)

    public var description: String {
        switch self {
        case .socketMissing:
            return "WhatsApp listener socket is not available"
        case .timeout:
            return "messaging transport timeout"
        case .badResponse:
            return "messaging transport returned an invalid response"
        case .remote(let message):
            return message
        case .processFailed(let message):
            return message
        }
    }
}

public enum MessagingTransport {
    public static func whatsappStatus(accountDir: URL) throws -> [String: Any] {
        try unixJSON(socketPath: accountDir.appendingPathComponent("ctl.sock").path, method: "GET", path: "/status", body: nil)
    }

    public static func whatsappCall(accountDir: URL, endpoint: String, payload: [String: Any]) throws -> [String: Any] {
        try unixJSON(
            socketPath: accountDir.appendingPathComponent("ctl.sock").path,
            method: "POST",
            path: endpoint,
            body: payload
        )
    }

    public static func telegramSend(account: MessagingAccount, chatID: String, text: String, threadID: Int?) throws -> String {
        try NativeTelegramManager.shared.ensureReady(account)
        return try NativeTelegramManager.shared.sendTextSync(account: account, chatID: chatID, text: text, threadID: threadID)
    }

    public static func telegramSendMedia(
        account: MessagingAccount,
        chatID: String,
        path: String,
        caption: String,
        kind: String,
        voice: Bool,
        threadID: Int?
    ) throws -> String {
        try NativeTelegramManager.shared.ensureReady(account)
        return try NativeTelegramManager.shared.sendMediaSync(
            account: account, chatID: chatID, path: path, caption: caption,
            kind: kind, voice: voice, threadID: threadID
        )
    }

    public static func telegramEdit(account: MessagingAccount, chatID: String, msgID: String, text: String) throws -> String {
        try NativeTelegramManager.shared.ensureReady(account)
        return try NativeTelegramManager.shared.editMessageSync(account: account, chatID: chatID, msgID: msgID, text: text)
    }

    public static func telegramDelete(account: MessagingAccount, chatID: String, msgID: String) throws -> String {
        try NativeTelegramManager.shared.ensureReady(account)
        return try NativeTelegramManager.shared.deleteMessageSync(account: account, chatID: chatID, msgID: msgID)
    }

    public static func telegramDownload(account: MessagingAccount, chatID: String, msgID: String) throws -> String {
        try NativeTelegramManager.shared.ensureReady(account)
        return try NativeTelegramManager.shared.downloadMediaSync(account: account, chatID: chatID, msgID: msgID)
    }

    private static func unixJSON(socketPath: String, method: String, path: String, body: [String: Any]?) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw MessagingTransportError.socketMissing
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MessagingTransportError.socketMissing }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw MessagingTransportError.remote("socket path is too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            pathBytes.withUnsafeBytes { src in
                dest.copyMemory(from: UnsafeRawBufferPointer(rebasing: src.prefix(dest.count)))
            }
        }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw MessagingTransportError.socketMissing }
        var payload = Data()
        if let body {
            payload = try JSONSerialization.data(withJSONObject: body)
        }
        let request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        var requestData = Data(request.utf8)
        requestData.append(payload)
        try writeAll(fd, requestData)
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                response.append(contentsOf: buffer[0..<n])
            } else {
                break
            }
        }
        guard let text = String(data: response, encoding: .utf8),
              let range = text.range(of: "\r\n\r\n") else {
            throw MessagingTransportError.badResponse
        }
        let header = String(text[..<range.lowerBound])
        let bodyText = String(text[range.upperBound...])
        let statusLine = header.split(separator: "\r\n").first ?? ""
        let code = Int(statusLine.split(separator: " ").dropFirst().first ?? "0") ?? 0
        let parsed = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any] ?? [:]
        if code >= 400 {
            throw MessagingTransportError.remote((parsed["error"] as? String) ?? "HTTP \(code)")
        }
        return parsed
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var sent = 0
            let total = raw.count
            while sent < total {
                let n = write(fd, raw.baseAddress!.advanced(by: sent), total - sent)
                if n <= 0 { throw MessagingTransportError.timeout }
                sent += n
            }
        }
    }
}
