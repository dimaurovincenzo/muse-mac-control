import Foundation

public enum LinkError: Error, Equatable {
    case invalidURL
    case unexpectedTextFrame
    case closed
    case timeout
    case upgradeRejected(Int)
    case handshakeFailed
}

public enum LinkOutcome: String, Sendable, Equatable {
    case closed
    case authRejected
    case forbidden
    case unpaired
    case stopped
}

public struct ReconnectBackoff: Sendable, Equatable {
    public private(set) var failures = 0

    public init() {}

    public mutating func nextDelay() -> TimeInterval {
        let delay = min(
            MuseLimits.reconnectBackoffBase * pow(2.0, Double(failures)),
            MuseLimits.reconnectBackoffMax
        )
        failures += 1
        return delay
    }

    public mutating func reset() {
        failures = 0
    }
}

public func noiseWebSocketURL(host: String, vmID: String) throws -> URL {
    guard !host.isEmpty, !host.contains("/"), !host.contains("?"), !host.contains("@") else {
        throw LinkError.invalidURL
    }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.!~*'()")
    let encoded = vmID.addingPercentEncoding(withAllowedCharacters: allowed) ?? vmID
    guard let url = URL(string: "wss://\(host)\(MuseLimits.noisePath)?vm_id=\(encoded)") else {
        throw LinkError.invalidURL
    }
    return url
}

public protocol MuseTransport: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close() async
    func rejectedStatus() async -> Int?
}

extension MuseTransport {
    public func rejectedStatus() async -> Int? { nil }
}

public typealias TransportConnector = @Sendable (URL, [String: String]) async throws -> any MuseTransport

public struct DeviceDescription: Sendable, Equatable {
    public var nodeID: String
    public var displayName: String
    public var version: String
    public var platform: String
    public var deviceFamily: String
    public var modelID: String
    public var isWakeupSupported: Bool
    public var commandsV2: [String: JSONValue]

    public init(
        nodeID: String,
        displayName: String,
        version: String,
        platform: String,
        deviceFamily: String,
        modelID: String,
        isWakeupSupported: Bool,
        commandsV2: [String: JSONValue]
    ) {
        self.nodeID = nodeID
        self.displayName = displayName
        self.version = version
        self.platform = platform
        self.deviceFamily = deviceFamily
        self.modelID = modelID
        self.isWakeupSupported = isWakeupSupported
        self.commandsV2 = commandsV2
    }

    public func registerParams() -> [String: JSONValue] {
        [
            "node_id": .string(nodeID),
            "display_name": .string(displayName),
            "platform": .string(platform),
            "version": .string(version),
            "device_family": .string(deviceFamily),
            "model_id": .string(modelID),
            "is_wakeup_supported": .bool(isWakeupSupported),
            "commands_v2": .object(commandsV2),
        ]
    }
}

public enum LinkPhase: String, Sendable, Equatable {
    case connecting
    case connected
    case reconnecting
    case disconnected
}

public enum LinkNotice: Sendable, Equatable {
    case phase(LinkPhase)
    case attempt(LinkOutcome)
}

public struct LinkSessionConfig: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var noiseHost: String
    public var vmID: String
    public var authorizationToken: String
    public var device: DeviceDescription
    public var connector: TransportConnector
    public var userAgent: String

    public var description: String { "LinkSessionConfig(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    public init(
        noiseHost: String,
        vmID: String,
        authorizationToken: String,
        device: DeviceDescription,
        connector: TransportConnector? = nil,
        userAgent: String = museUserAgent()
    ) {
        self.noiseHost = noiseHost
        self.vmID = vmID
        self.authorizationToken = authorizationToken
        self.device = device
        self.userAgent = userAgent
        self.connector = connector ?? { url, headers in
            try await WebSocketMuseTransport.connect(url: url, headers: headers)
        }
    }
}

public typealias CommandHandler = @Sendable (String, [String: JSONValue], Int?) -> [String: JSONValue]

public actor LinkSession {
    public private(set) var config: LinkSessionConfig
    public private(set) var registeredAt: Date?
    public nonisolated let notices: AsyncStream<LinkNotice>
    private let handler: CommandHandler
    private let slots = AsyncSemaphore(MuseLimits.maxConcurrentInvocations)
    private let noticeContinuation: AsyncStream<LinkNotice>.Continuation
    private var invokeTasks: [Task<Void, Never>] = []
    private var phaseHandler: (@Sendable (LinkPhase) -> Void)?
    private var activeTransport: (any MuseTransport)?
    private var stopRequested = false
    private var reconnectRequested = false
    private var resetBackoffRequested = false
    private var sleepContinuation: CheckedContinuation<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var sleepGeneration: UInt64 = 0

    public init(config: LinkSessionConfig, handler: @escaping CommandHandler) {
        self.config = config
        self.handler = handler
        var continuation: AsyncStream<LinkNotice>.Continuation!
        notices = AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation = $0 }
        noticeContinuation = continuation
    }

    /// Ends `run()` with `.stopped`, closes the transport, and cancels in-flight invokes.
    public func stop() async {
        stopRequested = true
        wakeSleep()
        await activeTransport?.close()
        cancelInvokes()
    }

    /// Drops the current transport, resets reconnect backoff, and connects again immediately.
    public func reconnectNow() async {
        reconnectRequested = true
        resetBackoffRequested = true
        wakeSleep()
        await activeTransport?.close()
    }

    public func updateAuthorizationToken(_ token: String) {
        config.authorizationToken = token
    }

    public func updateConnection(vmID: String, authorizationToken: String) {
        config.vmID = vmID
        config.authorizationToken = authorizationToken
    }

    /// Called off the actor. Must not call back into this session synchronously.
    public func setPhaseHandler(_ handler: (@Sendable (LinkPhase) -> Void)?) {
        phaseHandler = handler
    }

    /// Connect, serve invokes, and reconnect with backoff until stop, unpair, or cancellation.
    public func run() async -> LinkOutcome {
        defer {
            emit(.phase(.disconnected))
            noticeContinuation.finish()
        }
        var backoff = ReconnectBackoff()
        var reconnecting = false
        while !stopRequested && !Task.isCancelled {
            emit(.phase(reconnecting ? .reconnecting : .connecting))
            let started = ContinuousClock.now
            let outcome = await runOnce()
            emit(.attempt(outcome))
            if stopRequested || Task.isCancelled { return .stopped }
            if outcome == .unpaired { return .unpaired }
            if outcome == .stopped { return .stopped }
            let lasted = Double(started.duration(to: .now).components.seconds)
                + Double(started.duration(to: .now).components.attoseconds) / 1e18
            if lasted >= MuseLimits.healthySession { backoff.reset() }
            if resetBackoffRequested {
                backoff.reset()
                resetBackoffRequested = false
            }
            if reconnectRequested {
                reconnectRequested = false
                reconnecting = true
                continue
            }
            let delay = backoff.nextDelay()
            emit(.phase(.reconnecting))
            await interruptibleSleep(delay)
            if stopRequested || Task.isCancelled { return .stopped }
            if resetBackoffRequested {
                backoff.reset()
                resetBackoffRequested = false
            }
            reconnectRequested = false
            reconnecting = true
        }
        return .stopped
    }

    private func interruptibleSleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if stopRequested || reconnectRequested {
                continuation.resume()
                return
            }
            sleepContinuation = continuation
            let token = sleepGeneration
            sleepTask = Task {
                try? await Task.sleep(for: .seconds(seconds))
                self.completeSleep(token)
            }
        }
    }

    private func completeSleep(_ token: UInt64) {
        guard token == sleepGeneration else { return }
        resumeSleep()
    }

    private func wakeSleep() {
        sleepGeneration &+= 1
        sleepTask?.cancel()
        sleepTask = nil
        resumeSleep()
    }

    private func resumeSleep() {
        guard let continuation = sleepContinuation else { return }
        sleepContinuation = nil
        continuation.resume()
    }

    private func emit(_ notice: LinkNotice) {
        noticeContinuation.yield(notice)
        guard case .phase(let phase) = notice, let phaseHandler else { return }
        Task.detached { phaseHandler(phase) }
    }

    private func runOnce() async -> LinkOutcome {
        if stopRequested { return .stopped }
        registeredAt = nil
        let transport: any MuseTransport
        do {
            let url = try noiseWebSocketURL(host: config.noiseHost, vmID: config.vmID)
            let headers = [
                "Authorization": "Bearer \(config.authorizationToken)",
                "User-Agent": config.userAgent,
            ]
            transport = try await config.connector(url, headers)
        } catch LinkError.upgradeRejected(let status) {
            return status == 401 ? .authRejected : .forbidden
        } catch {
            return stopRequested ? .stopped : .closed
        }
        activeTransport = transport
        if stopRequested {
            await transport.close()
            activeTransport = nil
            return .stopped
        }

        let outcome: LinkOutcome
        do {
            outcome = try await serve(transport)
        } catch LinkError.upgradeRejected(let status) {
            outcome = status == 401 ? .authRejected : .forbidden
        } catch LinkError.timeout {
            outcome = .closed
        } catch {
            outcome = .closed
        }
        await transport.close()
        activeTransport = nil
        cancelInvokes()
        if stopRequested { return .stopped }
        if let status = await transport.rejectedStatus(), outcome == .closed {
            return status == 401 ? .authRejected : (status == 403 ? .forbidden : outcome)
        }
        return outcome
    }

    private func serve(_ transport: any MuseTransport) async throws -> LinkOutcome {
        let noise = try await handshake(transport)
        let opened = try noise.startStreamRequest(method: "POST", path: MuseLimits.linkControlPath)
        for frame in opened.frames {
            try await transport.send(frame)
        }
        let registerID = UUID().uuidString
        try await sendControl(
            noise: noise,
            transport: transport,
            streamID: opened.streamID,
            message: [
                "type": .string("req"),
                "id": .string(registerID),
                "method": .string("link.register"),
                "params": .object(config.device.registerParams()),
            ]
        )

        let decoder = LinkControlDecoder()
        while !Task.isCancelled {
            let raw: Data
            do {
                raw = try await transport.receive()
            } catch LinkError.unexpectedTextFrame {
                continue
            } catch {
                return Task.isCancelled ? .stopped : .closed
            }
            let decrypted: DecryptedFrame?
            do {
                decrypted = try noise.decryptFrame(raw)
            } catch {
                return .closed
            }
            guard let decrypted else { continue }
            guard decrypted.streamID == opened.streamID else { continue }

            let payload: Data
            let ended: Bool
            switch decrypted.kind {
            case .reset:
                return .closed
            case .response(let response):
                if response.status >= 400 {
                    return response.status == 403 ? .forbidden : .closed
                }
                payload = response.body
                ended = response.endBody
            case .bodyChunk(let chunk):
                payload = chunk.data
                ended = chunk.endBody
            case .request:
                return .closed
            }
            let messages = try decoder.feed(payload)
            for bytes in messages {
                guard let message = try? JSONValue.parse(bytes).object else { continue }
                if let outcome = handle(message, registerID: registerID, noise: noise, transport: transport, streamID: opened.streamID) {
                    return outcome
                }
            }
            if ended { return .closed }
        }
        return .stopped
    }

    private func handle(
        _ message: [String: JSONValue],
        registerID: String,
        noise: NoiseTransport,
        transport: any MuseTransport,
        streamID: Int64
    ) -> LinkOutcome? {
        if message["id"]?.string == registerID && message["method"] == nil {
            if message["error"] == nil {
                registeredAt = Date()
                emit(.phase(.connected))
            }
            return nil
        }
        if let event = message["event"]?.string, event == "link.unpaired" || event == "node.unpaired" {
            return .unpaired
        }
        if message["method"]?.string == "link.invoke" {
            guard let invokeID = message["id"]?.string, !invokeID.isEmpty else { return nil }
            let command = message["command"]?.string ?? ""
            let params = message["params"]?.object ?? [:]
            let timeout = message["timeout_ms"]?.int
            let task = Task { [handler] in
                await self.performInvoke(
                    id: invokeID,
                    command: command,
                    params: params,
                    timeout: timeout,
                    handler: handler,
                    noise: noise,
                    transport: transport,
                    streamID: streamID
                )
            }
            invokeTasks.append(task)
            return nil
        }
        return nil
    }

    private func performInvoke(
        id: String,
        command: String,
        params: [String: JSONValue],
        timeout: Int?,
        handler: @escaping CommandHandler,
        noise: NoiseTransport,
        transport: any MuseTransport,
        streamID: Int64
    ) async {
        await slots.acquire()
        let result = await Task.detached(priority: .userInitiated) {
            handler(command, params, timeout)
        }.value
        slots.release()
        var message = result
        message["method"] = .string("link.result")
        message["id"] = .string(id)
        message = boundedLinkResult(message)
        do {
            try await sendControl(noise: noise, transport: transport, streamID: streamID, message: message)
        } catch LinkControlError.payloadTooLarge {
            let fallback: [String: JSONValue] = [
                "method": .string("link.result"),
                "id": .string(id),
                "ok": .bool(false),
                "error": .string("result exceeds 256 KiB outbound cap"),
            ]
            try? await sendControl(noise: noise, transport: transport, streamID: streamID, message: fallback)
        } catch {
            return
        }
    }

    private func sendControl(
        noise: NoiseTransport,
        transport: any MuseTransport,
        streamID: Int64,
        message: [String: JSONValue]
    ) async throws {
        let payload = try encodeLinkControlJSON(.object(message))
        let frames = try noise.encryptBodyChunk(streamID: streamID, data: payload)
        for frame in frames {
            try await transport.send(frame)
        }
    }

    private func handshake(_ transport: any MuseTransport) async throws -> NoiseTransport {
        try await withTimeout(MuseLimits.handshakeTimeout) {
            let initiator = NoiseXXInitiator()
            try initiator.initialize()
            try await transport.send(try initiator.writeMessage1())
            let message2 = try await transport.receive()
            _ = try initiator.readMessage2(message2)
            try await transport.send(try initiator.writeMessage3())
            let ciphers = try initiator.split()
            return NoiseTransport(send: ciphers.send, recv: ciphers.recv)
        }
    }

    private func cancelInvokes() {
        for task in invokeTasks { task.cancel() }
        invokeTasks.removeAll()
    }
}

public actor WebSocketMuseTransport: MuseTransport {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private var pingTask: Task<Void, Never>?
    private var failedStatus: Int?

    public static func connect(
        url: URL,
        headers: [String: String],
        pingInterval: TimeInterval = MuseLimits.webSocketPingInterval
    ) async throws -> WebSocketMuseTransport {
        let session = URLSession(configuration: .ephemeral)
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let task = session.webSocketTask(with: request)
        task.resume()
        let transport = WebSocketMuseTransport(session: session, task: task)
        await transport.startPing(every: pingInterval)
        return transport
    }

    private init(session: URLSession, task: URLSessionWebSocketTask) {
        self.session = session
        self.task = task
    }

    public func send(_ data: Data) async throws {
        do {
            try await task.send(.data(data))
        } catch {
            throw map(error)
        }
    }

    public func receive() async throws -> Data {
        do {
            switch try await task.receive() {
            case .data(let data):
                return data
            case .string:
                throw LinkError.unexpectedTextFrame
            @unknown default:
                throw LinkError.unexpectedTextFrame
            }
        } catch let error as LinkError {
            throw error
        } catch {
            throw map(error)
        }
    }

    public func close() {
        pingTask?.cancel()
        pingTask = nil
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    public func rejectedStatus() -> Int? { failedStatus }

    private func startPing(every interval: TimeInterval) {
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                await self?.ping()
            }
        }
    }

    private func ping() {
        task.sendPing { [weak self] error in
            guard let self, error != nil else { return }
            Task { await self.failPing() }
        }
    }

    private func failPing() {
        failedStatus = (task.response as? HTTPURLResponse)?.statusCode
        task.cancel(with: .goingAway, reason: nil)
    }

    private func map(_ error: Error) -> Error {
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status == 401 || status == 403 {
            failedStatus = status
            return LinkError.upgradeRejected(status)
        }
        return error
    }
}

final class AsyncSemaphore: @unchecked Sendable {
    private let lock = NSLock()
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ value: Int) {
        available = value
    }

    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if available > 0 {
                available -= 1
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            available += 1
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}

func withTimeout<T: Sendable>(
    _ seconds: TimeInterval,
    operation: @Sendable @escaping () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: TimeoutRace<T>.self) { group in
        group.addTask {
            .success(try await operation())
        }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            return .timedOut
        }
        let outcome = try await group.next() ?? .timedOut
        group.cancelAll()
        _ = try? await group.next()
        switch outcome {
        case .success(let value):
            return value
        case .timedOut:
            throw LinkError.timeout
        }
    }
}

private enum TimeoutRace<T: Sendable>: Sendable {
    case success(T)
    case timedOut
}
