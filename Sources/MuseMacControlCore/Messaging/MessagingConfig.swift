import CryptoKit
import Foundation

public enum MessagingPlatform: String, Codable, Sendable, Equatable {
    case whatsapp
    case telegram
}

public enum MuseChatRoutingMode: String, Codable, Sendable, CaseIterable {
    case mainChat = "main_chat"
    case accountSubchat = "account_subchat"
    case contactSubchat = "contact_subchat"
}

public struct MessagingAccount: Codable, Sendable, Equatable {
    public var id: String
    public var platform: MessagingPlatform
    public var label: String
    public var enabled: Bool
    public var sessionName: String?
    /// Existing `accounts.json` files omit this key; decode as `false` so old accounts stay silent until the user turns forwarding on.
    public var museForwardingEnabled: Bool
    public var museRoutingMode: MuseChatRoutingMode
    public var museSubchatSlug: String?

    public init(
        id: String,
        platform: MessagingPlatform,
        label: String = "",
        enabled: Bool = true,
        sessionName: String? = nil,
        museForwardingEnabled: Bool = false,
        museRoutingMode: MuseChatRoutingMode = .mainChat,
        museSubchatSlug: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.label = label
        self.enabled = enabled
        self.sessionName = sessionName
        self.museForwardingEnabled = museForwardingEnabled
        self.museRoutingMode = museRoutingMode
        self.museSubchatSlug = museSubchatSlug
    }

    enum CodingKeys: String, CodingKey {
        case id, platform, label, enabled, sessionName
        case museForwardingEnabled, museRoutingMode, museSubchatSlug
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        platform = try container.decode(MessagingPlatform.self, forKey: .platform)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sessionName = try container.decodeIfPresent(String.self, forKey: .sessionName)
        museForwardingEnabled = try container.decodeIfPresent(Bool.self, forKey: .museForwardingEnabled) ?? false
        museRoutingMode = try container.decodeIfPresent(MuseChatRoutingMode.self, forKey: .museRoutingMode) ?? .mainChat
        museSubchatSlug = try container.decodeIfPresent(String.self, forKey: .museSubchatSlug)
    }
}

/// Builds a Muse `session_id` that is lowercase, path-safe, and at most 64 characters.
public enum MuseChatRouter {
    public static let maxSessionIDLength = 64

    public static func sessionID(
        for account: MessagingAccount,
        chatID: String,
        contactName: String?
    ) -> String? {
        switch account.museRoutingMode {
        case .mainChat:
            return nil
        case .accountSubchat:
            if let custom = account.museSubchatSlug, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let slug = safeSlug(custom)
                if !slug.isEmpty { return clip(slug) }
            }
            return clip("msg-\(safeSlug(account.id).ifEmpty("account"))")
        case .contactSubchat:
            let accountSlug = safeSlug(account.id).ifEmpty("account")
            let contactSource = (contactName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? chatID
            let contactSlug = safeSlug(contactSource).ifEmpty("chat")
            let hash = shortHash("\(account.id)\n\(chatID)")
            return fit(prefix: "msg-\(accountSlug)-", middle: contactSlug, suffix: "-\(hash)")
        }
    }

    public static func safeSlug(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        var dash = false
        for scalar in folded.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                out.unicodeScalars.append(scalar)
                dash = false
            } else if !out.isEmpty, !dash {
                out.append("-")
                dash = true
            }
        }
        if out.hasSuffix("-") { out.removeLast() }
        out = out.replacingOccurrences(of: "..", with: "-")
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        if out.hasPrefix("-") { out.removeFirst() }
        if out.hasSuffix("-") { out.removeLast() }
        return clip(out)
    }

    private static func shortHash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    private static func clip(_ value: String) -> String {
        var clipped = String(value.prefix(maxSessionIDLength))
        while clipped.hasSuffix("-") { clipped.removeLast() }
        return clipped
    }

    private static func fit(prefix: String, middle: String, suffix: String) -> String {
        let budget = max(1, maxSessionIDLength - prefix.count - suffix.count)
        var body = String(middle.prefix(budget))
        while body.hasSuffix("-") { body.removeLast() }
        if body.isEmpty { body = "c" }
        return clip(prefix + body + suffix)
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

public struct MessagingConfig: Codable, Sendable, Equatable {
    public var accounts: [MessagingAccount]

    public init(accounts: [MessagingAccount] = []) {
        self.accounts = accounts
    }
}

public struct MessagingAutonomyWindow: Codable, Sendable, Equatable {
    public var account: String
    public var minutes: Int
    public var openedAt: String
    public var until: String

    public init(account: String, minutes: Int, openedAt: String, until: String) {
        self.account = account
        self.minutes = minutes
        self.openedAt = openedAt
        self.until = until
    }

    enum CodingKeys: String, CodingKey {
        case account, minutes, until
        case openedAt = "opened_at"
    }
}

public enum MessagingSettings {
    public static let enabledKey = "messagingEnabled"
    public static let baseDirKey = "messagingBaseDir"
    public static let disabledError = "messaging_disabled: enable Messaging in MuseMacControl settings"

    nonisolated(unsafe) public static var defaults: UserDefaults = .standard
    nonisolated(unsafe) public static var baseDirOverride: URL?
    nonisolated(unsafe) public static var credentialBackend: any CredentialBackend = KeychainCredentialBackend()

    public static var messagingEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    public static func defaultBaseDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MuseMacControl/messaging", isDirectory: true)
    }

    public static func baseDir() -> URL {
        if let override = baseDirOverride { return override }
        if let stored = defaults.string(forKey: baseDirKey), !stored.isEmpty {
            return URL(fileURLWithPath: stored, isDirectory: true)
        }
        return defaultBaseDir()
    }

    public static func resetForTests(
        defaults: UserDefaults,
        baseDir: URL,
        credentials: any CredentialBackend = InMemoryCredentialBackend()
    ) {
        self.defaults = defaults
        self.baseDirOverride = baseDir
        self.credentialBackend = credentials
        messagingEnabled = false
    }

    public static func resetRuntimeOverrides() {}
}

public enum MessagingConfigError: Error, Equatable, CustomStringConvertible {
    case invalidAccountID(String)
    case unknownAccount(String)
    case io(String)

    public var description: String {
        switch self {
        case .invalidAccountID(let id):
            return "invalid account id: \(id)"
        case .unknownAccount(let id):
            return "unknown account: \(id)"
        case .io(let message):
            return message
        }
    }
}

public enum MessagingStoreFiles {
    public static func accountsURL(baseDir: URL = MessagingSettings.baseDir()) -> URL {
        baseDir.appendingPathComponent("accounts.json")
    }

    public static func autonomyURL(baseDir: URL = MessagingSettings.baseDir()) -> URL {
        baseDir.appendingPathComponent("autonomy.json")
    }

    public static func accountDir(id: String, baseDir: URL = MessagingSettings.baseDir()) throws -> URL {
        try validateAccountID(id)
        return baseDir.appendingPathComponent(id, isDirectory: true)
    }

    public static func validateAccountID(_ id: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard !id.isEmpty, id.count <= 64, id.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !id.hasPrefix("."), !id.contains("..") else {
            throw MessagingConfigError.invalidAccountID(id)
        }
    }

    public static func ensureBaseDir(_ baseDir: URL = MessagingSettings.baseDir()) throws {
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
    }

    public static func loadConfig(baseDir: URL = MessagingSettings.baseDir()) -> MessagingConfig {
        let url = accountsURL(baseDir: baseDir)
        guard let data = try? Data(contentsOf: url) else { return MessagingConfig() }
        return (try? JSONDecoder().decode(MessagingConfig.self, from: data)) ?? MessagingConfig()
    }

    public static func saveConfig(_ config: MessagingConfig, baseDir: URL = MessagingSettings.baseDir()) throws {
        try ensureBaseDir(baseDir)
        for account in config.accounts {
            try validateAccountID(account.id)
        }
        let data = try JSONEncoder.pretty.encode(config)
        try writePrivate(data, to: accountsURL(baseDir: baseDir))
    }

    public static func account(id: String, baseDir: URL = MessagingSettings.baseDir()) throws -> MessagingAccount {
        guard let found = loadConfig(baseDir: baseDir).accounts.first(where: { $0.id == id }) else {
            throw MessagingConfigError.unknownAccount(id)
        }
        return found
    }

    public static func enabledAccounts(baseDir: URL = MessagingSettings.baseDir()) -> [MessagingAccount] {
        loadConfig(baseDir: baseDir).accounts.filter(\.enabled)
    }

    public static func loadAutonomy(baseDir: URL = MessagingSettings.baseDir()) -> MessagingAutonomyWindow? {
        let url = autonomyURL(baseDir: baseDir)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MessagingAutonomyWindow.self, from: data)
    }

    public static func saveAutonomy(_ window: MessagingAutonomyWindow, baseDir: URL = MessagingSettings.baseDir()) throws {
        try ensureBaseDir(baseDir)
        let data = try JSONEncoder.pretty.encode(window)
        try writePrivate(data, to: autonomyURL(baseDir: baseDir))
    }

    public static func clearAutonomy(baseDir: URL = MessagingSettings.baseDir()) {
        try? FileManager.default.removeItem(at: autonomyURL(baseDir: baseDir))
    }

    public static func autonomyActive(
        account: String? = nil,
        now: Date = Date(),
        baseDir: URL = MessagingSettings.baseDir()
    ) -> MessagingAutonomyWindow? {
        guard let window = loadAutonomy(baseDir: baseDir) else { return nil }
        guard let until = parseISO8601(window.until) else { return nil }
        guard now < until else { return nil }
        if let account, window.account != account { return nil }
        return window
    }

    public static func telegramAPIIDKey(_ accountID: String) -> String {
        "messaging.telegram.\(accountID).api_id"
    }

    public static func telegramAPIHashKey(_ accountID: String) -> String {
        "messaging.telegram.\(accountID).api_hash"
    }

    public static func telegramCredentials(accountID: String) -> (id: String, hash: String)? {
        let backend = MessagingSettings.credentialBackend
        guard let id = try? backend.get(telegramAPIIDKey(accountID)), !id.isEmpty,
              let hash = try? backend.get(telegramAPIHashKey(accountID)), !hash.isEmpty else {
            return nil
        }
        return (id, hash)
    }

    public static func saveTelegramCredentials(accountID: String, apiID: String, apiHash: String) throws {
        try validateAccountID(accountID)
        try MessagingSettings.credentialBackend.set(telegramAPIIDKey(accountID), value: apiID)
        try MessagingSettings.credentialBackend.set(telegramAPIHashKey(accountID), value: apiHash)
    }

    public static func deleteTelegramCredentials(accountID: String) {
        let backend = MessagingSettings.credentialBackend
        try? backend.delete(telegramAPIIDKey(accountID))
        try? backend.delete(telegramAPIHashKey(accountID))
    }

    public static func anyTelegramCredentials(excluding accountID: String? = nil) -> (id: String, hash: String)? {
        for account in loadConfig().accounts where account.platform == .telegram {
            if account.id == accountID { continue }
            if let creds = telegramCredentials(accountID: account.id) { return creds }
        }
        return nil
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum MessagingAccountIDs {
    public static func prefix(for platform: MessagingPlatform) -> String {
        platform == .whatsapp ? "wa" : "tg"
    }

    public static func defaultLabel(
        platform: MessagingPlatform,
        existing: [MessagingAccount],
        platformName: String
    ) -> String {
        let count = existing.filter { $0.platform == platform }.count
        return count == 0 ? platformName : "\(platformName) \(count + 1)"
    }

    public static func makeID(
        platform: MessagingPlatform,
        label: String,
        existingIDs: some Sequence<String>
    ) -> String {
        let taken = Set(existingIDs)
        let prefix = prefix(for: platform)
        var body = slug(label)
        for token in ["whatsapp", "telegram", "wa", "tg"] {
            if body == token {
                body = ""
                break
            }
            if body.hasPrefix(token + "-") {
                body = String(body.dropFirst(token.count + 1))
                break
            }
        }
        if body.isEmpty || body.allSatisfy(\.isNumber) {
            var n = 1
            while taken.contains("\(prefix)-\(n)") { n += 1 }
            return "\(prefix)-\(n)"
        }
        var candidate = clipped("\(prefix)-\(body)")
        if !taken.contains(candidate) { return candidate }
        var n = 2
        while true {
            let suffix = "-\(n)"
            candidate = clipped(String("\(prefix)-\(body)".prefix(max(1, 64 - suffix.count))) + suffix)
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    public static func slug(_ label: String) -> String {
        let folded = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        var dash = false
        for scalar in folded.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                dash = false
            } else if !out.isEmpty, !dash {
                out.append("-")
                dash = true
            }
        }
        if out.hasSuffix("-") { out.removeLast() }
        return out
    }

    private static func clipped(_ id: String) -> String {
        var value = String(id.prefix(64))
        while value.hasSuffix("-") { value.removeLast() }
        return value
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

func parseISO8601(_ text: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: text) { return date }
    return ISO8601DateFormatter().date(from: text)
}

public enum MessagingAutonomy {
    public static func open(account: String, minutes: Int, now: Date = Date(), baseDir: URL = MessagingSettings.baseDir()) throws -> MessagingAutonomyWindow {
        try MessagingStoreFiles.validateAccountID(account)
        _ = try MessagingStoreFiles.account(id: account, baseDir: baseDir)
        guard (1...480).contains(minutes) else {
            throw MessagingConfigError.io("minutes must be between 1 and 480")
        }
        let opened = ISO8601DateFormatter().string(from: now)
        let until = ISO8601DateFormatter().string(from: now.addingTimeInterval(TimeInterval(minutes * 60)))
        let window = MessagingAutonomyWindow(account: account, minutes: minutes, openedAt: opened, until: until)
        try MessagingStoreFiles.saveAutonomy(window, baseDir: baseDir)
        return window
    }

    public static func status(now: Date = Date(), baseDir: URL = MessagingSettings.baseDir()) -> (active: Bool, window: MessagingAutonomyWindow?) {
        guard let window = MessagingStoreFiles.loadAutonomy(baseDir: baseDir) else {
            return (false, nil)
        }
        let active = MessagingStoreFiles.autonomyActive(now: now, baseDir: baseDir) != nil
        return (active, window)
    }

    public static func close(baseDir: URL = MessagingSettings.baseDir()) {
        MessagingStoreFiles.clearAutonomy(baseDir: baseDir)
    }
}
