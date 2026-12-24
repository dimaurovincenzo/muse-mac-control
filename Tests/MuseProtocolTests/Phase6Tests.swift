import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct Phase6Tests {
    @Test func activityLogDropsOldestAndRedacts() {
        let secret = "test-access-token-0001"
        let log = ActivityLog(capacity: 100, secrets: { [secret] })
        for index in 0..<105 {
            log.append(level: .info, category: "test", message: "event \(index)", timestamp: Date(timeIntervalSince1970: Double(index)))
        }
        let snapshot = log.snapshot()
        #expect(snapshot.count == 100)
        #expect(log.count == 100)
        #expect(snapshot.first?.message == "event 5")
        #expect(snapshot.last?.message == "event 104")
        log.append(level: .error, category: "auth", message: "Authorization: Bearer \(secret) hatch_refresh:\(secret)")
        let redacted = log.snapshot().last?.message ?? ""
        #expect(redacted.contains(secret) == false)
        #expect(redacted.contains("[redacted]"))
        log.clear()
        #expect(log.snapshot().isEmpty)
    }

    @Test func commandSummaryIsStatusOnly() {
        let secret = "test-access-token-0001"
        #expect(redactedCommandSummary(name: "device.health", ok: true, secrets: []) == "device.health ok")
        let line = redactedCommandSummary(name: "run \(secret)\nnow", ok: false, secrets: [secret])
        #expect(line.contains(secret) == false)
        #expect(line.hasSuffix(" error"))
        #expect(line.contains("\n") == false)
    }

    @Test func supervisorLogsPhasesWithoutSecrets() async {
        let secret = "test-access-token-0001"
        let vmToken = "vm-auth-token-0001xxxx"
        let logs = CaptureLog()
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        try? store.save(StoredCredentials(
            accessToken: secret,
            refreshToken: "test-refresh-token-0001",
            deviceID: "homelink-a1b2c3",
            sdkToken: "sdk-token-0001xxxx",
            accessTokenSavedAt: Date()
        ))
        let api = FixedVMAPI(vms: [
            VirtualMachine(
                vmURL: "wss://vms.example.test/socket",
                vmAuthToken: vmToken,
                vmName: "vm",
                vmID: "vm-1",
                isDefault: true
            ),
        ])
        let supervisor = ConnectionSupervisor(
            store: store,
            api: api,
            connector: { _, _ in throw LinkError.closed },
            logger: RedactingLogger(sink: logs, secrets: { store.secretValues() })
        )
        await supervisor.connect()
        let messages = supervisor.activity.snapshot().map(\.message).joined(separator: "\n")
        let stderr = logs.text()
        #expect(messages.contains("phase connecting"))
        #expect(messages.contains("virtual machines: 1"))
        #expect(messages.contains(secret) == false)
        #expect(messages.contains(vmToken) == false)
        #expect(messages.contains("wss://") == false)
        #expect(stderr.contains(secret) == false)
        #expect(stderr.contains(vmToken) == false)
        await supervisor.recordCommandOutcome(name: "screen.capture", ok: true)
        await supervisor.recordCommandOutcome(name: "Bearer \(secret)", ok: false)
        let after = supervisor.activity.snapshot().map(\.message).joined(separator: "\n")
        #expect(after.contains("screen.capture ok"))
        #expect(after.contains(secret) == false)
    }

    @Test func missingCredentialsAndKillSwitchAreLogged() async {
        let logs = CaptureLog()
        let supervisor = ConnectionSupervisor(
            store: CredentialStore(backend: InMemoryCredentialBackend()),
            api: FixedVMAPI(vms: []),
            logger: RedactingLogger(sink: logs)
        )
        await supervisor.connect()
        #expect(supervisor.activity.snapshot().contains { $0.message.contains("phase missingCredentials") })

        let blocked = ConnectionSupervisor(
            store: CredentialStore(backend: InMemoryCredentialBackend()),
            api: FixedVMAPI(vms: []),
            logger: RedactingLogger(sink: CaptureLog()),
            killSwitchActive: { true }
        )
        await blocked.connect()
        #expect(blocked.activity.snapshot().contains { $0.message.contains("phase killSwitchActive") })
    }

    @Test func credentialsRefreshIdleStateWithoutConnecting() async throws {
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        let supervisor = ConnectionSupervisor(store: store, api: FixedVMAPI(vms: []), logger: RedactingLogger(sink: CaptureLog()))
        await supervisor.credentialsDidChange()
        #expect(await supervisor.status().state == .missingCredentials)
        try store.save(StoredCredentials(accessToken: UUID().uuidString, refreshToken: UUID().uuidString, deviceID: "demo"))
        await supervisor.credentialsDidChange()
        #expect(await supervisor.status().state == .disconnected)
        try store.clear()
        await supervisor.credentialsDidChange()
        #expect(await supervisor.status().state == .missingCredentials)
    }

    @Test func disconnectCancelsAnInFlightConnect() async {
        let store = CredentialStore(backend: InMemoryCredentialBackend())
        try? store.save(StoredCredentials(
            accessToken: "test-access-token-0001",
            refreshToken: "test-refresh-token-0001",
            deviceID: "homelink-a1b2c3",
            accessTokenSavedAt: Date()
        ))
        let supervisor = ConnectionSupervisor(
            store: store,
            api: SlowVMAPI(),
            connector: { _, _ in throw LinkError.closed },
            logger: RedactingLogger(sink: CaptureLog())
        )
        let start = ContinuousClock.now
        let task = Task { await supervisor.connect() }
        try? await Task.sleep(for: .milliseconds(80))
        await supervisor.disconnect()
        await task.value
        #expect(start.duration(to: .now) < .seconds(10))
        let state = await supervisor.status().state
        #expect(state == .disconnected)
    }

    @Test func shutdownIgnoresASecondSignalAndTimesOut() async {
        let gate = ShutdownGate()
        #expect(gate.begin())
        #expect(gate.begin() == false)
        let start = ContinuousClock.now
        let code = await finishShutdown(timeout: .milliseconds(80)) {
            try? await Task.sleep(for: .seconds(30))
        }
        #expect(code == 0)
        #expect(start.duration(to: .now) < .seconds(10))
        let fast = await finishShutdown(timeout: .seconds(2)) {}
        #expect(fast == 0)
    }

    @Test func onboardingPicksTheFirstIncompleteStep() {
        let fresh = OnboardingStateMachine(hasCredentials: false, screenRecording: false, accessibility: false)
        #expect(fresh.step == .welcome)
        #expect(OnboardingStateMachine.shouldAutoOpen(hasCredentials: false, screenRecording: true, accessibility: true))

        let needsAccess = OnboardingStateMachine(hasCredentials: true, screenRecording: true, accessibility: false)
        #expect(needsAccess.step == .permissions)
        #expect(OnboardingStateMachine.shouldAutoOpen(hasCredentials: true, screenRecording: true, accessibility: false))

        var ready = OnboardingStateMachine(hasCredentials: true, screenRecording: true, accessibility: true)
        #expect(ready.step == .ready)
        #expect(OnboardingStateMachine.shouldAutoOpen(hasCredentials: true, screenRecording: true, accessibility: true) == false)

        var flow = fresh
        flow.advance()
        #expect(flow.step == .signIn)
        flow.advance()
        #expect(flow.step == .permissions)
        flow.advance()
        #expect(flow.step == .ready)
        flow.advance()
        #expect(flow.step == .ready)
        flow.back()
        #expect(flow.step == .permissions)

        ready.back()
        ready.back()
        #expect(ready.step == .signIn)
        #expect(ready.showsSignedInBanner)
        ready.showAnotherAccount()
        #expect(ready.showsSignedInBanner == false)
        ready.noteCredentialsSaved()
        ready.continueSignedIn()
        #expect(ready.step == .permissions)
        ready.noteClearedCredentials()
        #expect(ready.hasCredentials == false)
        #expect(ready.step == .signIn)
        #expect(ready.showsSignedInBanner == false)

        #expect(ConnectionCheck.summary(hasCredentials: false, status: nil, virtualMachines: 0) == "Credentials are missing.")
        #expect(ConnectionCheck.summary(hasCredentials: true, status: 401, virtualMachines: 0) == "The device token was rejected.")
        #expect(ConnectionCheck.summary(hasCredentials: true, status: 200, virtualMachines: 0) == "No virtual machines were returned.")
        #expect(ConnectionCheck.summary(hasCredentials: true, status: 200, virtualMachines: 2) == "Found 2 virtual machine(s).")
        #expect(CommandRegistry.capabilityCount == 37)
    }

    @Test func cliParsesOnboardingPreviewAndRejectsUnknownScreens() {
        #expect(parseCLI(["--show-onboarding"]) == .success(.showOnboarding))
        #expect(parseCLI(["--preview-ui", "dashboard"]) == .success(.preview(.dashboard, screenshot: nil, language: nil)))
        #expect(parseCLI(["--preview-ui", "onboarding-welcome", "--screenshot-out", "docs/screenshots/onboarding-welcome.png"])
            == .success(.preview(.onboardingWelcome, screenshot: "docs/screenshots/onboarding-welcome.png", language: nil)))
        #expect(parseCLI(["--screenshot-out", "docs/screenshots/dashboard.png", "--preview-ui", "dashboard"])
            == .success(.preview(.dashboard, screenshot: "docs/screenshots/dashboard.png", language: nil)))
        #expect(parseCLI(["--preview-ui", "nope"]) == .failure(.invalidPreview("nope")))
        #expect(parseCLI(["--screenshot-out", "out.png"]) == .failure(.usage))
        #expect(parseCLI(["--preview-ui"]) == .failure(.usage))
        #expect(parseCLI(["--show-onboarding", "--preview-ui", "dashboard"]) == .failure(.usage))
        #expect(parseCLI(["--run-daemon"]) == .success(.runDaemon))
        #expect(parseCLI([]) == .success(.gui))
    }
}

private final class FixedVMAPI: DeviceTokenAPI, @unchecked Sendable {
    var vms: [VirtualMachine]
    init(vms: [VirtualMachine]) { self.vms = vms }

    func fetchVMs(accessToken: String) async -> MuseAPIResponse<[VirtualMachine]> {
        MuseAPIResponse(status: 200, value: vms)
    }

    func refreshDeviceToken(
        refreshToken: String,
        deviceID: String,
        sdkToken: String?
    ) async -> MuseAPIResponse<DeviceTokenPair?> {
        MuseAPIResponse(status: 200, value: nil)
    }
}

private final class SlowVMAPI: DeviceTokenAPI, @unchecked Sendable {
    func fetchVMs(accessToken: String) async -> MuseAPIResponse<[VirtualMachine]> {
        try? await Task.sleep(for: .seconds(30))
        return MuseAPIResponse(status: 200, value: [])
    }

    func refreshDeviceToken(
        refreshToken: String,
        deviceID: String,
        sdkToken: String?
    ) async -> MuseAPIResponse<DeviceTokenPair?> {
        MuseAPIResponse(status: 200, value: nil)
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
