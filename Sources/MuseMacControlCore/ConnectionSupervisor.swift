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
    public nonisolated let activity: ActivityLog
    private var session: LinkSession?
    private var generation = 0
    private var connectGeneration = 0
    private var connectTask: Task<Void, Never>?
    private var activeConnect = 0
    private var allowConnect = true
    private var vmID: String?
    private var connectedSince: Date?
    private var wantRunning = false
    private var offline = false
    private var suspended = false
    private let killSwitchActive: @Sendable () -> Bool

    public init(
        store: CredentialStore,
        api: any DeviceTokenAPI,
        cache: StatusCache = StatusCache(),
        connector: TransportConnector? = nil,
        counter: CommandCounter = CommandCounter(),
        logger: RedactingLogger? = nil,
        activity: ActivityLog? = nil,
        killSwitchActive: @escaping @Sendable () -> Bool = { KillSwitch.shared.isActive() }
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
        self.activity = activity ?? ActivityLog(secrets: { store.secretValues() })
        self.refresher = TokenRefresher(store: store, api: api, logger: log)
        self.killSwitchActive = killSwitchActive
    }

    public func status() -> ConnectionStatus { cache.current() }

    /// Update the idle panel and menu after an import, without initiating a connection.
    public func credentialsDidChange() {
        let state = cache.current().state
        guard state == .disconnected || state == .missingCredentials else { return }
        let next: ConnectionState = store.load()?.hasDeviceTokens == true ? .disconnected : .missingCredentials
        if next != state { publish(next) }
    }

    public func connect() async {
        guard allowConnect else { return }
        connectGeneration += 1
        let generation = connectGeneration
        connectTask?.cancel()
        let task = Task { await self.performConnect(generation: generation) }
        connectTask = task
        activeConnect = generation
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if activeConnect == generation {
            connectTask = nil
        }
    }

    public func disconnect() async {
        connectGeneration += 1
        connectTask?.cancel()
        connectTask = nil
        wantRunning = false
        suspended = false
        offline = false
        await stopSession()
        publish(killSwitchActive() ? .killSwitchActive : .disconnected)
    }

    /// Blocks further connects and cancels an in-flight connect. Used before process exit.
    public func stopConnecting() {
        allowConnect = false
        connectGeneration += 1
        connectTask?.cancel()
        connectTask = nil
    }

    /// Enabling the kill switch disconnects and, by default, closes open PTY sessions.
    public func setKillSwitch(active: Bool, closeSessions: Bool = true) async {
        KillSwitch.shared.setActive(active)
        if active {
            wantRunning = false
            connectGeneration += 1
            connectTask?.cancel()
            connectTask = nil
            await stopSession()
            if closeSessions { closeAllTerminalSessions() }
            MessagingSupervisor.shared.stopAll()
            publish(.killSwitchActive)
        } else {
            MessagingSupervisor.shared.startIfEnabled()
            publish(.disconnected)
        }
    }

    public func suspendForSleep() async {
        suspended = true
        wantRunning = false
        connectGeneration += 1
        connectTask?.cancel()
        connectTask = nil
        await stopSession()
        publish(.disconnected)
    }

    public func markOffline() async {
        offline = true
        wantRunning = false
        connectGeneration += 1
        connectTask?.cancel()
        connectTask = nil
        await stopSession()
        publish(.disconnected)
    }

    public func ensureFreshToken() async {
        _ = await refresher.refreshIfStale()
    }

    /// Posts an incoming messaging turn to Muse. Disconnected sessions and the kill switch are logged and ignored.
    public func sendIncomingChatToMuse(message: String, sessionID: String?) async {
        if killSwitchActive() {
            note(.info, category: "messaging", "muse chat skipped: kill switch")
            return
        }
        guard let session else {
            note(.info, category: "messaging", "muse chat skipped: disconnected")
            return
        }
        do {
            _ = try await session.sendChat(message: message, sessionID: sessionID)
        } catch {
            note(.error, category: "messaging", "muse chat send failed")
        }
    }

    public func reconnectWithBackoffReset() async {
        guard allowConnect else { return }
        suspended = false
        offline = false
        guard !killSwitchActive() else {
            publish(.killSwitchActive)
            return
        }
        await connect()
    }

    func recordCommandOutcome(name: String, ok: Bool) {
        let last = CommandTelemetry.shared.snapshot().last
        logCommand(
            name,
            ok: ok,
            logger: logger,
            activity: activity,
            secrets: store.secretValues(),
            execMS: last?.execMS ?? 0,
            gapMS: last?.sincePrevMS ?? 0
        )
    }

    private func performConnect(generation: Int) async {
        guard generation == connectGeneration, !Task.isCancelled else { return }
        if killSwitchActive() {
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
        guard generation == connectGeneration, !Task.isCancelled else { return }
        credentials = store.load() ?? credentials
        guard let access = credentials.accessToken, !access.isEmpty else {
            publish(.missingCredentials)
            return
        }
        var listed = await api.fetchVMs(accessToken: access)
        guard generation == connectGeneration, !Task.isCancelled else { return }
        if listed.status == 401 {
            guard await refresher.refreshNow(), let rotated = store.load()?.accessToken else {
                publish(.disconnected)
                return
            }
            guard generation == connectGeneration, !Task.isCancelled else { return }
            listed = await api.fetchVMs(accessToken: rotated)
            guard generation == connectGeneration, !Task.isCancelled else { return }
        }
        note(.info, category: "connection", "virtual machines: \(listed.value.count)")
        guard let vm = selectVM(listed.value, preferred: credentials.vmID) else {
            logger.info("no virtual machine available")
            publish(.disconnected)
            return
        }
        let host = credentials.noiseHost.flatMap { $0.isEmpty ? nil : $0 } ?? MuseLimits.defaultNoiseHost
        let token = vm.vmAuthToken
        let resolvedID = vm.vmID.isEmpty ? vm.vmName : vm.vmID
        vmID = resolvedID
        guard generation == connectGeneration, !Task.isCancelled else { return }
        if let session {
            await session.updateConnection(vmID: resolvedID, authorizationToken: token)
            guard generation == connectGeneration, !Task.isCancelled else { return }
            await session.reconnectNow()
            return
        }
        startSession(host: host, vmID: resolvedID, token: token, deviceID: deviceID)
    }

    private func startSession(host: String, vmID: String, token: String, deviceID: String) {
        generation += 1
        let generation = generation
        let description = macDeviceDescription(nodeID: deviceID, displayName: localMachineName())
        let config = LinkSessionConfig(
            noiseHost: host,
            vmID: vmID,
            authorizationToken: token,
            device: description,
            connector: connector
        )
        let counter = counter
        let logger = logger
        let activity = activity
        let store = store
        let box = SessionBox()
        let session = LinkSession(config: config) { command, params, timeout in
            let timed = CommandRegistry.runTimed(
                command: command,
                params: params,
                timeoutMS: timeout,
                chatSession: box.session
            )
            let result = timed.result
            if result.error != killSwitchError { counter.increment() }
            logCommand(
                command,
                ok: result.ok,
                logger: logger,
                activity: activity,
                secrets: store.secretValues(),
                execMS: timed.telemetry.execMS,
                gapMS: timed.telemetry.sincePrevMS
            )
            return result.jsonObject()
        }
        box.session = session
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
            note(.error, category: "connection", "authRejected")
            guard await refresher.refreshNow() else { return }
            guard generation == self.generation, let session else { return }
            guard let access = store.load()?.accessToken else { return }
            let listed = await api.fetchVMs(accessToken: access)
            note(.info, category: "connection", "virtual machines: \(listed.value.count)")
            guard let vm = selectVM(listed.value, preferred: store.load()?.vmID) else { return }
            let resolved = vm.vmID.isEmpty ? vm.vmName : vm.vmID
            vmID = resolved
            await session.updateConnection(vmID: resolved, authorizationToken: vm.vmAuthToken)
            guard generation == self.generation else { return }
            await session.reconnectNow()
        case .attempt(let outcome):
            if outcome == .unpaired { break }
            note(.info, category: "connection", "attempt \(outcome.rawValue)")
        }
    }

    private func sessionEnded(_ outcome: LinkOutcome, generation: Int) {
        guard generation == self.generation else { return }
        session = nil
        connectedSince = nil
        if outcome == .unpaired {
            wantRunning = false
            note(.info, category: "connection", "unpaired")
        }
        if killSwitchActive() {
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
        note(.info, category: "connection", "phase \(state.rawValue)")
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

    private func note(_ level: LogLevel, category: String, _ message: String) {
        logger.write(level, "\(category): \(message)")
        activity.append(level: level, category: category, message: message)
    }
}

final class SessionBox: @unchecked Sendable {
    var session: LinkSession?
}

func selectVM(_ vms: [VirtualMachine], preferred: String?) -> VirtualMachine? {
    if let preferred, !preferred.isEmpty, let match = vms.first(where: { $0.vmID == preferred }) {
        return match
    }
    return vms.first(where: \.isDefault) ?? vms.first
}
