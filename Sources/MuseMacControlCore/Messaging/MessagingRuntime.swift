import Foundation

public struct MessagingRuntimeHealth: Sendable, Equatable {
    public var whatsappBridgeReady: Bool
    public var telegramEngineReady: Bool
    public var mediaEngineReady: Bool
    public var ffmpegFallbackAvailable: Bool

    public init(
        whatsappBridgeReady: Bool,
        telegramEngineReady: Bool,
        mediaEngineReady: Bool,
        ffmpegFallbackAvailable: Bool
    ) {
        self.whatsappBridgeReady = whatsappBridgeReady
        self.telegramEngineReady = telegramEngineReady
        self.mediaEngineReady = mediaEngineReady
        self.ffmpegFallbackAvailable = ffmpegFallbackAvailable
    }
}

public enum MessagingRuntimeSupport {
    public static func health() -> MessagingRuntimeHealth {
        MessagingRuntimeHealth(
            whatsappBridgeReady: MessagingSupervisor.whatsappBridgePath() != nil,
            telegramEngineReady: true,
            mediaEngineReady: true,
            ffmpegFallbackAvailable: findExecutable("ffmpeg") != nil
        )
    }

    public static func parseWhatsAppPairEvent(_ line: String) -> [String: String]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return nil
        }
        var out = ["type": type]
        if let code = obj["code"] as? String { out["code"] = code }
        if let message = obj["message"] as? String { out["message"] = message }
        if let jid = obj["jid"] as? String { out["jid"] = jid }
        if let phone = obj["phone"] as? String { out["phone"] = phone }
        return out
    }

    public static func parseWhatsAppPairingCode(_ output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            if let event = parseWhatsAppPairEvent(String(line)), event["type"] == "pair_code",
               let code = event["code"], !code.isEmpty {
                return code
            }
            let text = String(line)
            guard let range = text.range(of: "Pairing code:") else { continue }
            let rest = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            let code = rest.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            if code.count >= 8 { return String(code.prefix(9)) }
        }
        return nil
    }

    public static func whatsappLooksPaired(accountID: String) -> Bool {
        guard let dir = try? MessagingStoreFiles.accountDir(id: accountID) else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("paired").path)
    }

    public static func telegramLooksAuthorized(accountID: String, sessionName: String?) -> Bool {
        _ = sessionName
        guard let dir = try? MessagingStoreFiles.accountDir(id: accountID) else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("authorized").path)
    }

    public static func startWhatsAppPair(accountID: String, phone: String?) throws -> Process {
        guard let bridge = MessagingSupervisor.whatsappBridgePath() else {
            throw MessagingConfigError.io("muse-wa-bridge is not installed")
        }
        let dir = try MessagingStoreFiles.accountDir(id: accountID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bridge)
        if let phone, !phone.isEmpty {
            process.arguments = ["pair-code", "--phone", phone.filter(\.isNumber)]
        } else {
            process.arguments = ["pair-qr"]
        }
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath()
        env["WA_DATA_DIR"] = dir.path
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        return process
    }
}
