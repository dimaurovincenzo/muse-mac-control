import Foundation
import MuseProtocol
import Testing
@testable import MuseMacControlCore

struct CredentialTests {
    @Test func saveLoadClearAndRedactedSummary() throws {
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        #expect(store.load() == nil)
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let credentials = StoredCredentials(
            accessToken: "test-access-token-0001",
            refreshToken: "test-refresh-token-0001",
            deviceID: "homelink-abc123",
            sdkToken: "test-sdk-token-0001",
            vmID: "vm-1",
            noiseHost: "gw.example",
            identityID: "identity-1",
            accessTokenSavedAt: savedAt
        )
        try store.save(credentials)
        let loaded = try #require(store.load())
        #expect(loaded == credentials)
        let summary = store.redactedSummary()
        #expect(summary.contains("access_token: present"))
        #expect(summary.contains("refresh_token: present"))
        #expect(summary.contains("sdk_token: present"))
        #expect(!summary.contains("test-access-token-0001"))
        #expect(!summary.contains("test-refresh-token-0001"))
        #expect(!summary.contains("test-sdk-token-0001"))
        #expect(String(describing: loaded) == "StoredCredentials(redacted)")
        #expect(!String(reflecting: loaded).contains("test-access-token-0001"))
        let pair = DeviceTokenPair(accessToken: "test-access-token-0001", refreshToken: "test-refresh-token-0001")
        #expect(String(describing: pair) == "DeviceTokenPair(redacted)")
        #expect(!String(reflecting: pair).contains("test-refresh-token-0001"))
        try store.clear()
        #expect(store.load() == nil)
        #expect(store.redactedSummary().contains("access_token: absent"))
    }

    @Test func importAcceptsSyntheticStateAndLeavesTheFileAlone() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("state.json")
        let body = """
        {"schema":1,"sdk_token":"test-sdk-token-0001","vm_id":"vm-1","noise_host":"gw.example","identity_id":"identity-1","device":{"device_id":"homelink-abc123","access_token":"test-access-token-0001","refresh_token":"test-refresh-token-0001","access_token_saved_at":1700000000}}
        """
        try Data(body.utf8).write(to: file)
        let before = try Data(contentsOf: file)
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        let report = try importAuthState(from: file, into: store)
        #expect(report.missing.isEmpty)
        #expect(try Data(contentsOf: file) == before)
        let loaded = try #require(store.load())
        #expect(loaded.accessToken == "test-access-token-0001")
        #expect(loaded.refreshToken == "test-refresh-token-0001")
        #expect(loaded.deviceID == "homelink-abc123")
        #expect(loaded.vmID == "vm-1")
        #expect(loaded.noiseHost == "gw.example")
        #expect(loaded.identityID == "identity-1")
        #expect(loaded.accessTokenSavedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(!report.description.contains("test-access-token-0001"))
    }

    @Test func importReportsMissingOptionalFields() throws {
        let file = try writeState(#"{"schema":1,"device":{"device_id":"homelink-abc123","access_token":"test-access-token-0001","refresh_token":"test-refresh-token-0001"}}"#)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let report = try importAuthState(from: file, into: CredentialStore(backend: InMemoryCredentialBackend()))
        #expect(report.missing == ["sdk_token", "vm_id", "noise_host", "identity_id", "access_token_saved_at"])
    }

    @Test func importRejectsBadFilesWithoutEchoingThem() throws {
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        let wrong = try writeState(#"{"schema":2,"device":{"device_id":"homelink-abc123","access_token":"test-access-token-0001","refresh_token":"test-refresh-token-0001"}}"#)
        defer { try? FileManager.default.removeItem(at: wrong.deletingLastPathComponent()) }
        #expect(throws: AuthImportError.unsupportedSchema) {
            try importAuthState(from: wrong, into: store)
        }
        let missing = try writeState(#"{"schema":1,"device":{"device_id":"homelink-abc123"}}"#)
        defer { try? FileManager.default.removeItem(at: missing.deletingLastPathComponent()) }
        #expect(throws: AuthImportError.missingDeviceTokens) {
            try importAuthState(from: missing, into: store)
        }
        let broken = try writeState("{")
        defer { try? FileManager.default.removeItem(at: broken.deletingLastPathComponent()) }
        #expect(throws: AuthImportError.invalidJSON) {
            try importAuthState(from: broken, into: store)
        }
        #expect(AuthImportError.invalidJSON.description == "file is not valid JSON")
        #expect(!AuthImportError.missingDeviceTokens.description.contains("test-access-token-0001"))
        let target = try writeState(#"{"schema":1,"device":{"device_id":"d","access_token":"test-access-token-0001","refresh_token":"test-refresh-token-0001"}}"#)
        let link = target.deletingLastPathComponent().appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
        let before = try Data(contentsOf: target)
        #expect(throws: AuthImportError.symlink) {
            try importAuthState(from: link, into: store)
        }
        #expect(try Data(contentsOf: target) == before)
        #expect(store.load() == nil)
    }

    @Test func staleAndForcedRefreshPersistOnePair() async throws {
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        let savedAt = Date(timeIntervalSince1970: 1_000)
        try store.save(StoredCredentials(
            accessToken: "test-access-token-0001",
            refreshToken: "test-refresh-token-0001",
            deviceID: "homelink-abc123",
            sdkToken: "test-sdk-token-0001",
            accessTokenSavedAt: savedAt
        ))
        let api = FakeDeviceAPI()
        let logs = CaptureLog()
        let now = Date(timeIntervalSince1970: 1_000 + 10_800)
        let refresher = TokenRefresher(store: store, api: api, now: { now }, logger: RedactingLogger(sink: logs))
        let fresh = TokenRefresher(
            store: store,
            api: api,
            now: { savedAt.addingTimeInterval(10_799) },
            logger: RedactingLogger(sink: logs)
        )
        #expect(await fresh.refreshIfStale())
        #expect(api.refreshCount == 0)

        #expect(await refresher.refreshIfStale())
        #expect(api.refreshCount == 1)
        let rotated = try #require(store.load())
        #expect(rotated.accessToken == "test-access-token-0002")
        #expect(rotated.refreshToken == "test-refresh-token-0002")
        #expect(rotated.accessTokenSavedAt == now)
        #expect(rotated.deviceID == "homelink-abc123")

        api.holdNext = true
        let refreshing = Task { await refresher.refreshNow() }
        await api.waitUntilHeld()
        let overlapped = await refresher.joinHeldRefresh(api)
        #expect(await refreshing.value)
        #expect(overlapped)
        #expect(api.refreshCount == 2)
        let text = logs.text()
        #expect(text.contains("device token rotated"))
        #expect(!text.contains("test-access-token-0001"))
        #expect(!text.contains("test-access-token-0002"))
        #expect(!text.contains("test-refresh-token-0001"))
        #expect(!text.contains("test-refresh-token-0002"))
        #expect(!text.contains("test-sdk-token-0001"))
    }

    @Test func redactionStripsTokenValuesAndAuthorization() {
        let token = "test-access-token-0001"
        let logs = CaptureLog()
        let logger = RedactingLogger(sink: logs, secrets: { [token] })
        logger.info("using \(token) Authorization: Bearer \(token) hatch_refresh:\(token)")
        let text = logs.text()
        #expect(!text.contains(token))
        #expect(text.contains("[redacted]"))
        #expect(text.contains("Bearer [redacted]"))
    }

    @Test func killSwitchRejectsBeforeTheCommandRuns() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-kill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let params: [String: JSONValue] = [
            "path": .string(url.path),
            "data_b64": .string(Data("x".utf8).base64EncodedString()),
        ]
        let blocked = KillSwitch.shared.whileActive {
            CommandRegistry.run(command: "file.write", params: params, timeoutMS: nil)
        }
        #expect(blocked.ok == false)
        #expect(blocked.error == killSwitchError)
        #expect(FileManager.default.fileExists(atPath: url.path) == false)
        let allowed = CommandRegistry.run(command: "file.write", params: params, timeoutMS: nil)
        #expect(allowed.ok)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func launchAgentPlistRoundTripStaysInATemporaryDirectory() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = "/Applications/MuseMacControl.app/Contents/MacOS/MuseMacControl"
        let data = try LaunchAgentPlist.make(label: museMacControlBundleID, executable: executable)
        let spec = try LaunchAgentPlist.validate(data)
        #expect(spec.label == museMacControlBundleID)
        #expect(spec.programArguments == [executable])
        #expect(spec.runAtLoad)
        try LaunchAgentFiles.install(data, directory: directory, label: museMacControlBundleID)
        #expect(LaunchAgentFiles.isInstalled(directory: directory, label: museMacControlBundleID))
        let written = try Data(contentsOf: LaunchAgentFiles.url(directory: directory, label: museMacControlBundleID))
        #expect(try LaunchAgentPlist.validate(written) == spec)
        try LaunchAgentFiles.remove(directory: directory, label: museMacControlBundleID)
        #expect(LaunchAgentFiles.isInstalled(directory: directory, label: museMacControlBundleID) == false)
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(museMacControlBundleID).plist")
        #expect(directory.path != home.deletingLastPathComponent().path)
    }

    @Test func oversizedResultIsReplacedBeforeFraming() throws {
        let huge = String(repeating: "\u{0}", count: 80_000)
        let result = CommandResult.success(["data": .string(huge)])
        let clamped = OutboundBudget.enforce(result)
        #expect(clamped.ok == false)
        #expect(clamped.error == "result exceeds 256 KiB outbound cap")
        let small = OutboundBudget.enforce(.success(["ok": .bool(true)]))
        #expect(small.ok)
        let bytes = Data(repeating: 0, count: 2_000)
        let fitted = OutboundBudget.fitDataField(bytes: bytes, budget: 500) { prefix, base64 in
            if base64 {
                return .success([
                    "data_base64": .string(prefix.base64EncodedString()),
                    "encoding": .string("base64"),
                    "next_cursor": .int(prefix.count),
                ])
            }
            return .success([
                "data": .string(String(decoding: prefix, as: UTF8.self)),
                "next_cursor": .int(prefix.count),
            ])
        }
        #expect(fitted.consumed > 0)
        #expect(fitted.consumed < bytes.count)
        #expect(fitted.base64)
        #expect(OutboundBudget.fits(fitted.result, budget: 500))
        #expect(fitted.result.payload["next_cursor"] == .int(fitted.consumed))
    }

    @Test func supervisorWithoutCredentialsDoesNotConnect() async {
        let cache = StatusCache()
        let supervisor = ConnectionSupervisor(
            store: CredentialStore(backend: InMemoryCredentialBackend()),
            api: FakeDeviceAPI(),
            cache: cache,
            connector: { _, _ in throw LinkError.closed },
            logger: RedactingLogger(sink: CaptureLog())
        )
        await supervisor.connect()
        #expect(cache.current().state == .missingCredentials)
    }
}

private extension TokenRefresher {
    // Release the fake API on the refresher's actor. The first call cannot
    // finish on this actor until the second call has registered its waiter.
    func joinHeldRefresh(_ api: FakeDeviceAPI) async -> Bool {
        api.release()
        return await refreshNow()
    }
}

private final class FakeDeviceAPI: DeviceTokenAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var refreshes = 0
    private var hold: CheckedContinuation<Void, Never>?
    private var holdWaiter: CheckedContinuation<Void, Never>?
    var holdNext = false

    var refreshCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return refreshes
    }

    func waitUntilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if hold != nil {
                lock.unlock()
                continuation.resume()
            } else {
                holdWaiter = continuation
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        let hold = hold
        self.hold = nil
        lock.unlock()
        hold?.resume()
    }

    private func claimRefresh() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refreshes += 1
        let shouldHold = holdNext
        holdNext = false
        return shouldHold
    }

    func fetchVMs(accessToken: String) async -> MuseAPIResponse<[VirtualMachine]> {
        MuseAPIResponse(status: 200, value: [])
    }

    func refreshDeviceToken(
        refreshToken: String,
        deviceID: String,
        sdkToken: String?
    ) async -> MuseAPIResponse<DeviceTokenPair?> {
        let shouldHold = claimRefresh()
        if shouldHold {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                hold = continuation
                let waiter = holdWaiter
                holdWaiter = nil
                lock.unlock()
                waiter?.resume()
            }
        }
        return MuseAPIResponse(
            status: 200,
            value: DeviceTokenPair(accessToken: "test-access-token-0002", refreshToken: "test-refresh-token-0002")
        )
    }
}

private final class CaptureLog: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func write(_ level: LogLevel, _ message: String) {
        lock.lock()
        lines.append(message)
        lock.unlock()
    }

    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeState(_ json: String) throws -> URL {
    let directory = try makeTempDirectory()
    let file = directory.appendingPathComponent("state.json")
    try Data(json.utf8).write(to: file)
    return file
}
