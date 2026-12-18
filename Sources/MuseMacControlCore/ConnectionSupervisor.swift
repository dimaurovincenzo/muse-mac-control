import Foundation
import MuseMacControlPlatform
import MuseProtocol

public enum ConnectionState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case killSwitchActive
    case missingCredentials
}

public struct ConnectionStatus: Sendable, Equatable {
    public var state: ConnectionState
    public var vmID: String?
    public var connectedSince: Date?
    public var commandsExecuted: Int
    public var activePTYSessions: Int

    public init(
        state: ConnectionState,
        vmID: String? = nil,
        connectedSince: Date? = nil,
        commandsExecuted: Int = 0,
        activePTYSessions: Int = 0
    ) {
        self.state = state
        self.vmID = vmID
        self.connectedSince = connectedSince
        self.commandsExecuted = commandsExecuted
        self.activePTYSessions = activePTYSessions
    }

    public func uptime(at now: Date = Date()) -> TimeInterval {
        guard let connectedSince else { return 0 }
        return max(0, now.timeIntervalSince(connectedSince))
    }
}

public final class StatusCache: @unchecked Sendable {
    private let lock = NSLock()
    private var status = ConnectionStatus(state: .disconnected)
    private var listener: (@Sendable (ConnectionStatus) -> Void)?

    public init() {}

    public func update(_ status: ConnectionStatus) {
        lock.lock()
        self.status = status
        let listener = listener
        lock.unlock()
        listener?(status)
    }

    public func current() -> ConnectionStatus {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    public func setListener(_ listener: (@Sendable (ConnectionStatus) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        self.listener = listener
    }
}

public final class CommandCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    public init() {}

    public func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    public func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public func activeTerminalSessionCount() -> Int {
    TerminalControl.list().count
}

public actor ConnectionSupervisor: LinkControlling {
    private let store: CredentialStore
    private let api: any DeviceTokenAPI
    private let refresher: TokenRefresher
    private let cache: StatusCache
    private let connector: TransportConnector
    private let counter: CommandCounter
    private let logger: RedactingLogger
    private var session: LinkSession?
    private var generation = 0
    private var vmID: String?
    private var connectedSince: Date?
    private var wantRunning = false
    private var offline = false
    private var suspended = false

    public init(
        store: CredentialStore,
        api: any DeviceTokenAPI,
        cache: StatusCache = StatusCache(),
        connector: TransportConnector? = nil,
        counter: CommandCounter = CommandCounter(),
        logger: RedactingLogger? = nil
    ) {
        self.store = store
        self.api = api
        self.cache = cache
        self.counter = counter
        self.connector = connector ?? { url, headers in
            try await WebSocketMuseTransport.connect(url: url, headers: headers)
        }
        let log = logger ?? RedactingLogger(sink: StandardErrorLog(), secrets: { store.secretValues() })
        self.logger = log
        self.refresher = TokenRefresher(store: store, api: api, logger: log)
    }

    public func status() -> ConnectionStatus { cache.current() }

    public func connect() async {
        if KillSwitch.shared.isActive() {
            wantRunning = false
            publish(.killSwitchActive)
            return
        }
        guard var credentials = store.load(), credentials.hasDeviceTokens,
              credentials.accessToken != nil, let deviceID = credentials.deviceID else {
            wantRunning = false
            publish(.missingCredentials)
            return
        }
        wantRunning = true
        offline = false
        suspended = false
        publish(.connecting)
        _ = await refresher.refreshIfStale()
        credentials = store.load() ?? credentials
        guard let access = credentials.accessToken, !access.isEmpty else {
            publish(.missingCredentials)
            return
        }
        var listed = await api.fetchVMs(accessToken: access)
        if listed.status == 401 {
            guard await refresher.refreshNow(), let rotated = store.load()?.accessToken else {
                publish(.disconnected)
                return
            }
            listed = await api.fetchVMs(accessToken: rotated)
        }
        guard let vm = selectVM(listed.value, preferred: credentials.vmID) else {
            logger.info("no virtual machine available")
            publish(.disconnected)
            return
        }
        let host = credentials.noiseHost.flatMap { $0.isEmpty ? nil : $0 } ?? MuseLimits.defaultNoiseHost
        let token = vm.vmAuthToken
        let resolvedID = vm.vmID.isEmpty ? vm.vmName : vm.vmID
        vmID = resolvedID
        if let session {
            await session.updateConnection(vmID: resolvedID, authorizationToken: token)
            await session.reconnectNow()
            return
        }
        startSession(host: host, vmID: resolvedID, token: token, deviceID: deviceID)
    }

    public func disconnect() async {
        wantRunning = false
        suspended = false
        offline = false
        await stopSession()
        publish(KillSwitch.shared.isActive() ? .killSwitchActive : .disconnected)
    }

    /// Enabling the kill switch disconnects and, by default, closes open PTY sessions.
    public func setKillSwitch(active: Bool, closeSessions: Bool = true) async {
        KillSwitch.shared.setActive(active)
        if active {
            wantRunning = false
            await stopSession()
            if closeSessions { closeAllTerminalSessions() }
            publish(.killSwitchActive)
        } else {
            publish(.disconnected)
        }
    }

    public func suspendForSleep() async {
        suspended = true
        wantRunning = false
        await stopSession()
        publish(.disconnected)
    }

    public func markOffline() async {
        offline = true
        wantRunning = false
        await stopSession()
        publish(.disconnected)
    }

    public func ensureFreshToken() async {
        _ = await refresher.refreshIfStale()
    }

    public func reconnectWithBackoffReset() async {
        suspended = false
        offline = false
        guard !KillSwitch.shared.isActive() else {
            publish(.killSwitchActive)
            return
        }
        await connect()
    }

    private func startSession(host: String, vmID: String, token: String, deviceID: String) {
        generation += 1
        let generation = generation
        let name = ProcessInfo.processInfo.hostName
        let description = macDeviceDescription(nodeID: deviceID, displayName: name.isEmpty ? "Mac" : name)
        let config = LinkSessionConfig(
            noiseHost: host,
            vmID: vmID,
            authorizationToken: token,
            device: description,
            connector: connector
        )
        let counter = counter
        let session = LinkSession(config: config) { command, params, timeout in
            let result = CommandRegistry.run(command: command, params: params, timeoutMS: timeout)
            if result.error != killSwitchError { counter.increment() }
            return result.jsonObject()
        }
        self.session = session
        publish(.connecting)
        Task {
            for await notice in session.notices {
                await self.observe(notice, generation: generation)
            }
        }
        Task {
            let outcome = await session.run()
            self.sessionEnded(outcome, generation: generation)
        }
    }

    private func observe(_ notice: LinkNotice, generation: Int) async {
        guard generation == self.generation else { return }
        switch notice {
        case .phase(.connected):
            if connectedSince == nil { connectedSince = Date() }
            publish(.connected)
        case .phase(.connecting):
            publish(.connecting)
        case .phase(.reconnecting):
            publish(.reconnecting)
        case .phase(.disconnected):
            break
        case .attempt(.authRejected):
            guard await refresher.refreshNow() else { return }
            guard generation == self.generation, let session else { return }
            guard let access = store.load()?.accessToken else { return }
            let listed = await api.fetchVMs(accessToken: access)
            guard let vm = selectVM(listed.value, preferred: store.load()?.vmID) else { return }
            let resolved = vm.vmID.isEmpty ? vm.vmName : vm.vmID
            vmID = resolved
            await session.updateConnection(vmID: resolved, authorizationToken: vm.vmAuthToken)
            guard generation == self.generation else { return }
            await session.reconnectNow()
        case .attempt:
            break
        }
    }

    private func sessionEnded(_ outcome: LinkOutcome, generation: Int) {
        guard generation == self.generation else { return }
        session = nil
        connectedSince = nil
        if outcome == .unpaired {
            wantRunning = false
            logger.info("device unpaired")
        }
        if KillSwitch.shared.isActive() {
            publish(.killSwitchActive)
        } else if store.load()?.hasDeviceTokens != true {
            publish(.missingCredentials)
        } else {
            publish(.disconnected)
        }
    }

    private func stopSession() async {
        generation += 1
        let current = session
        session = nil
        connectedSince = nil
        await current?.stop()
    }

    private func publish(_ state: ConnectionState) {
        if state == .connected {
            if connectedSince == nil { connectedSince = Date() }
        } else {
            connectedSince = nil
        }
        cache.update(
            ConnectionStatus(
                state: state,
                vmID: vmID,
                connectedSince: connectedSince,
                commandsExecuted: counter.current(),
                activePTYSessions: activeTerminalSessionCount()
            )
        )
    }
}

private func selectVM(_ vms: [VirtualMachine], preferred: String?) -> VirtualMachine? {
    if let preferred, !preferred.isEmpty, let match = vms.first(where: { $0.vmID == preferred }) {
        return match
    }
    return vms.first(where: \.isDefault) ?? vms.first
}
