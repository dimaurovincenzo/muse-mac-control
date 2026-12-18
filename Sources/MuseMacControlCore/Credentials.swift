import Darwin
import Foundation
import MuseProtocol
import Security

public let museMacControlBundleID = "io.musemaccontrol.app"

public protocol CredentialBackend: Sendable {
    func get(_ key: String) throws -> String?
    func set(_ key: String, value: String) throws
    func delete(_ key: String) throws
}

public enum CredentialError: Error, Equatable, CustomStringConvertible {
    case keychain(OSStatus)

    public var description: String {
        switch self {
        case .keychain(let status):
            return "keychain status \(status)"
        }
    }
}

public final class InMemoryCredentialBackend: CredentialBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func get(_ key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func set(_ key: String, value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }

    public func delete(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = nil
    }
}

public struct KeychainCredentialBackend: CredentialBackend {
    public var service: String

    public init(service: String = museMacControlBundleID) {
        self.service = service
    }

    public func get(_ key: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw CredentialError.keychain(status)
        }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ key: String, value: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let data = Data(value.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        if update != errSecItemNotFound { throw CredentialError.keychain(update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialError.keychain(status) }
    }

    public func delete(_ key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        throw CredentialError.keychain(status)
    }
}

public struct StoredCredentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var accessToken: String?
    public var refreshToken: String?
    public var deviceID: String?
    public var sdkToken: String?
    public var vmID: String?
    public var noiseHost: String?
    public var identityID: String?
    public var accessTokenSavedAt: Date?

    public init(
        accessToken: String? = nil,
        refreshToken: String? = nil,
        deviceID: String? = nil,
        sdkToken: String? = nil,
        vmID: String? = nil,
        noiseHost: String? = nil,
        identityID: String? = nil,
        accessTokenSavedAt: Date? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.deviceID = deviceID
        self.sdkToken = sdkToken
        self.vmID = vmID
        self.noiseHost = noiseHost
        self.identityID = identityID
        self.accessTokenSavedAt = accessTokenSavedAt
    }

    public var hasDeviceTokens: Bool {
        nonempty(accessToken) && nonempty(refreshToken) && nonempty(deviceID)
    }

    public var description: String { "StoredCredentials(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

public final class CredentialStore: @unchecked Sendable {
    public static let keys = [
        "access_token", "refresh_token", "device_id", "sdk_token",
        "vm_id", "noise_host", "identity_id", "access_token_saved_at",
    ]

    private let backend: any CredentialBackend
    private let lock = NSLock()

    public init(backend: any CredentialBackend) {
        self.backend = backend
    }

    public func load() -> StoredCredentials? {
        lock.lock()
        defer { lock.unlock() }
        let values = (try? readUnlocked()) ?? [:]
        if values.isEmpty { return nil }
        return credentials(from: values)
    }

    public func save(_ credentials: StoredCredentials) throws {
        lock.lock()
        defer { lock.unlock() }
        let values = dictionary(from: credentials)
        for key in Self.keys {
            if let value = values[key] {
                try backend.set(key, value: value)
            } else {
                try backend.delete(key)
            }
        }
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        for key in Self.keys {
            try backend.delete(key)
        }
    }

    /// Field names and present/absent only. Never includes secret values.
    public func redactedSummary() -> String {
        let values = (try? lockedRead()) ?? [:]
        return Self.keys.map { key in
            let state = values[key].map { $0.isEmpty ? "absent" : "present" } ?? "absent"
            return "\(key): \(state)"
        }.joined(separator: "\n")
    }

    public func secretValues() -> [String] {
        guard let loaded = load() else { return [] }
        return [loaded.accessToken, loaded.refreshToken, loaded.sdkToken].compactMap { value in
            guard let value, value.count >= 8 else { return nil }
            return value
        }
    }

    private func lockedRead() throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return try readUnlocked()
    }

    private func readUnlocked() throws -> [String: String] {
        var values: [String: String] = [:]
        for key in Self.keys {
            if let value = try backend.get(key), !value.isEmpty {
                values[key] = value
            }
        }
        return values
    }
}

public enum AuthImportError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case symlink
    case notRegularFile
    case unreadable
    case tooLarge
    case invalidJSON
    case notObject
    case unsupportedSchema
    case missingDeviceTokens

    public var description: String {
        switch self {
        case .symlink:
            return "refusing a symlink"
        case .notRegularFile:
            return "not a regular file"
        case .unreadable:
            return "state file is not readable"
        case .tooLarge:
            return "state file is too large"
        case .invalidJSON:
            return "file is not valid JSON"
        case .notObject:
            return "state file must be a JSON object"
        case .unsupportedSchema:
            return "unsupported schema"
        case .missingDeviceTokens:
            return "device.access_token, device.refresh_token, and device.device_id are required"
        }
    }

    public var errorDescription: String? { description }
}

public struct AuthImportReport: Sendable, Equatable, CustomStringConvertible {
    public var missing: [String]

    public var description: String {
        missing.isEmpty ? "imported" : "imported; missing: \(missing.joined(separator: ", "))"
    }
}

/// Reads a muse-auth state file once. Does not modify or delete the source.
public func importAuthState(from url: URL, into store: CredentialStore) throws -> AuthImportReport {
    let data = try readRegularFile(url)
    let root: [String: JSONValue]
    do {
        guard let object = try JSONValue.parse(data).object else { throw AuthImportError.notObject }
        root = object
    } catch let error as AuthImportError {
        throw error
    } catch {
        throw AuthImportError.invalidJSON
    }
    if let schema = root["schema"] {
        let version: Int?
        switch schema {
        case .int(let value):
            version = value
        default:
            version = nil
        }
        guard version == 1 else { throw AuthImportError.unsupportedSchema }
    }
    guard let device = root["device"]?.object else { throw AuthImportError.missingDeviceTokens }
    guard let access = nonEmpty(device["access_token"]),
          let refresh = nonEmpty(device["refresh_token"]),
          let deviceID = nonEmpty(device["device_id"]) else {
        throw AuthImportError.missingDeviceTokens
    }
    let sdk = nonEmpty(root["sdk_token"]) ?? nonEmpty(device["sdk_token"])
    let vmID = nonEmpty(root["vm_id"]) ?? nonEmpty(device["vm_id"])
    let noise = nonEmpty(root["noise_host"]) ?? nonEmpty(device["noise_host"])
    let identity = nonEmpty(root["identity_id"]) ?? nonEmpty(device["identity_id"])
    let savedAt = unixDate(device["access_token_saved_at"]) ?? unixDate(root["access_token_saved_at"])
    let stored = StoredCredentials(
        accessToken: access,
        refreshToken: refresh,
        deviceID: deviceID,
        sdkToken: sdk,
        vmID: vmID,
        noiseHost: noise,
        identityID: identity,
        accessTokenSavedAt: savedAt
    )
    try store.save(stored)
    var missing: [String] = []
    if sdk == nil { missing.append("sdk_token") }
    if vmID == nil { missing.append("vm_id") }
    if noise == nil { missing.append("noise_host") }
    if identity == nil { missing.append("identity_id") }
    if savedAt == nil { missing.append("access_token_saved_at") }
    return AuthImportReport(missing: missing)
}

public func saveMintedCredentials(
    _ tokens: MintedDeviceTokens,
    deviceID: String,
    sdkToken: String,
    savedAt: Date = Date(),
    to store: CredentialStore
) throws {
    var current = store.load() ?? StoredCredentials()
    current.accessToken = tokens.accessToken
    current.refreshToken = tokens.refreshToken
    current.deviceID = deviceID
    current.sdkToken = sdkToken
    current.accessTokenSavedAt = savedAt
    try store.save(current)
}

public enum LogLevel: String, Sendable, Equatable {
    case debug
    case info
    case error
}

public protocol LogSink: Sendable {
    func write(_ level: LogLevel, _ message: String)
}

public struct StandardErrorLog: LogSink {
    public init() {}

    public func write(_ level: LogLevel, _ message: String) {
        let line = "[\(level.rawValue)] \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

public enum Redaction {
    public static func redact(_ message: String, secrets: [String]) -> String {
        var text = message
        for secret in secrets where secret.count >= 8 {
            text = text.replacingOccurrences(of: secret, with: "[redacted]")
        }
        text = text.replacingOccurrences(
            of: #"Authorization:\s*Bearer\s+\S+"#,
            with: "Authorization: Bearer [redacted]",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"Bearer\s+\S+"#,
            with: "Bearer [redacted]",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"hatch_refresh:\S+"#,
            with: "hatch_refresh:[redacted]",
            options: .regularExpression
        )
        return text
    }
}

public struct RedactingLogger: Sendable {
    private let sink: any LogSink
    private let secrets: @Sendable () -> [String]

    public init(sink: any LogSink, secrets: @escaping @Sendable () -> [String] = { [] }) {
        self.sink = sink
        self.secrets = secrets
    }

    public func info(_ message: String) { write(.info, message) }
    public func error(_ message: String) { write(.error, message) }

    public func write(_ level: LogLevel, _ message: String) {
        sink.write(level, Redaction.redact(message, secrets: secrets()))
    }
}

private func nonempty(_ value: String?) -> Bool {
    guard let value else { return false }
    return !value.isEmpty
}

private func nonEmpty(_ value: JSONValue?) -> String? {
    guard let text = value?.string, !text.isEmpty else { return nil }
    return text
}

private func unixDate(_ value: JSONValue?) -> Date? {
    switch value {
    case .int(let seconds):
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    case .double(let seconds):
        return Date(timeIntervalSince1970: seconds)
    case .string(let text):
        guard let seconds = TimeInterval(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    default:
        return nil
    }
}

private func credentials(from values: [String: String]) -> StoredCredentials {
    StoredCredentials(
        accessToken: values["access_token"],
        refreshToken: values["refresh_token"],
        deviceID: values["device_id"],
        sdkToken: values["sdk_token"],
        vmID: values["vm_id"],
        noiseHost: values["noise_host"],
        identityID: values["identity_id"],
        accessTokenSavedAt: values["access_token_saved_at"].flatMap { text in
            guard let seconds = TimeInterval(text) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
    )
}

private func dictionary(from credentials: StoredCredentials) -> [String: String] {
    var values: [String: String] = [:]
    func put(_ key: String, _ value: String?) {
        guard let value, !value.isEmpty else { return }
        values[key] = value
    }
    put("access_token", credentials.accessToken)
    put("refresh_token", credentials.refreshToken)
    put("device_id", credentials.deviceID)
    put("sdk_token", credentials.sdkToken)
    put("vm_id", credentials.vmID)
    put("noise_host", credentials.noiseHost)
    put("identity_id", credentials.identityID)
    if let saved = credentials.accessTokenSavedAt {
        values["access_token_saved_at"] = String(Int(saved.timeIntervalSince1970))
    }
    return values
}

private func readRegularFile(_ url: URL) throws -> Data {
    let path = url.path
    let fd = open(path, O_RDONLY | O_NOFOLLOW)
    if fd < 0 {
        if errno == ELOOP || errno == EMLINK { throw AuthImportError.symlink }
        throw errno == ENOENT ? AuthImportError.notRegularFile : AuthImportError.unreadable
    }
    defer { _ = Darwin.close(fd) }
    var info = stat()
    if fstat(fd, &info) != 0 { throw AuthImportError.unreadable }
    if info.st_mode & S_IFMT != S_IFREG { throw AuthImportError.notRegularFile }
    if info.st_size > 1_048_576 { throw AuthImportError.tooLarge }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let data = try handle.readToEnd() ?? Data()
    return data
}
