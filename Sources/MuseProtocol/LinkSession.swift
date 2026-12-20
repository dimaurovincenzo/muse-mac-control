import Foundation

public enum LinkError: Error, Equatable {
    case invalidURL
    case unexpectedTextFrame
    case closed
    case timeout
    case upgradeRejected(Int)
    case handshakeFailed
    case notConnected
    case requestFailed(String)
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
    private var liveNoise: NoiseTransport?
    private var liveTransport: (any MuseTransport)?
    private var controlStreamID: Int64?
    private var sessionOpen = false
    private var pendingRequests: [Int64: PendingHTTPRequest] = [:]
    private var sendLockHeld = false
    private var sendLockWaiters: [CheckedContinuation<Void, Never>] = []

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

    /// Posts a picture on the existing Noise session as `POST /chat/stream`.
    /// Creates a user turn in Muse chat. `sessionID` nil targets the main chat.
    public func sendImage(
        imageBytes: Data,
        mimeType: String,
        message: String = "",
        filename: String? = nil,
        sessionID: String? = nil
    ) async throws -> ChatSendResult {
        try checkImage(imageBytes, mimeType: mimeType)
        guard sessionOpen, registeredAt != nil else { throw LinkError.notConnected }
        let body = try encodeSendImageBody(
            imageBytes: imageBytes,
            mimeType: mimeType,
            deviceID: config.device.nodeID,
            message: message,
            filename: filename,
            sessionID: sessionID
        )
        return try await postChat(body)
    }

    /// Posts a text turn on the existing Noise session as `POST /chat/stream`.
    public func sendChat(
        message: String,
        sessionID: String? = nil,
        outputModality: String = "text"
    ) async throws -> ChatSendResult {
        guard sessionOpen, registeredAt != nil else { throw LinkError.notConnected }
        let body = try encodeSendChatBody(
            message: message,
            deviceID: config.device.nodeID,
            sessionID: sessionID,
            outputModality: outputModality
        )
        return try await postChat(body)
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
        liveNoise = noise
        liveTransport = transport
        sessionOpen = true
        defer { closeLiveSession() }
        let opened = try await sendEncryptedFrames {
            try noise.startStreamRequest(method: "POST", path: MuseLimits.linkControlPath)
        }
        controlStreamID = opened.streamID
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
            if decrypted.streamID != opened.streamID {
                handlePendingFrame(decrypted)
                continue
            }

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
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<[String: JSONValue], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: handler(command, params, timeout))
            }
        }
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
        _ = transport
        try await sendEncryptedBytes {
            try noise.encryptBodyChunk(streamID: streamID, data: payload)
        }
    }

    private func postChat(_ body: Data) async throws -> ChatSendResult {
        guard sessionOpen, let noise = liveNoise else { throw LinkError.notConnected }
        let headers = chatRequestHeaders()
        let uploadInParts = body.count > MuseLimits.maxInlineRequestBytes
        var streamID: Int64?
        var completed = false
        do {
            if uploadInParts {
                let opened = try await sendEncryptedFrames {
                    let encrypted = try noise.startStreamRequest(
                        method: "POST",
                        path: MuseLimits.chatStreamPath,
                        service: .daemon,
                        headers: headers
                    )
                    self.beginPending(encrypted.streamID)
                    return encrypted
                }
                streamID = opened.streamID
                var offset = 0
                while offset < body.count {
                    let end = min(offset + MuseLimits.chatRequestChunkBytes, body.count)
                    let part = body.subdata(in: offset..<end)
                    let last = end == body.count
                    let chunkStream = opened.streamID
                    try await sendEncryptedBytes {
                        try noise.encryptBodyChunk(
                            streamID: chunkStream,
                            data: part,
                            service: .daemon,
                            endBody: last
                        )
                    }
                    offset = end
                }
            } else {
                let opened = try await sendEncryptedFrames {
                    let encrypted = try noise.encryptHTTPRequest(
                        method: "POST",
                        path: MuseLimits.chatStreamPath,
                        body: body,
                        service: .daemon,
                        headers: headers
                    )
                    self.beginPending(encrypted.streamID)
                    return encrypted
                }
                streamID = opened.streamID
            }
            guard let streamID else { throw LinkError.requestFailed("missing stream id") }
            let reply = try await waitForPending(streamID, timeout: MuseLimits.chatRequestTimeout)
            completed = true
            pendingRequests.removeValue(forKey: streamID)
            return ChatSendResult(
                ok: (200..<300).contains(reply.status),
                status: reply.status,
                response: decodeChatResponse(reply.body)
            )
        } catch {
            if let streamID {
                pendingRequests.removeValue(forKey: streamID)
                if !completed, sessionOpen {
                    try? await sendReset(streamID)
                }
            }
            throw error
        }
    }

    private func sendReset(_ streamID: Int64) async throws {
        guard let noise = liveNoise else { return }
        try await sendEncryptedBytes {
            try noise.encryptReset(streamID: streamID, service: .daemon, reason: "request ended")
        }
    }

    private func beginPending(_ streamID: Int64) {
        pendingRequests[streamID] = PendingHTTPRequest()
    }

    private func handlePendingFrame(_ frame: DecryptedFrame) {
        guard let request = pendingRequests[frame.streamID] else { return }
        request.apply(frame)
        if let finished = request.finished, let continuation = request.continuation {
            request.continuation = nil
            continuation.resume(with: finished)
        }
    }

    private func waitForPending(_ streamID: Int64, timeout: TimeInterval) async throws -> HTTPReply {
        try await withThrowingTaskGroup(of: HTTPReply.self) { group in
            group.addTask {
                try await self.awaitPending(streamID)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw LinkError.timeout
            }
            guard let reply = try await group.next() else { throw LinkError.timeout }
            group.cancelAll()
            return reply
        }
    }

    private func awaitPending(_ streamID: Int64) async throws -> HTTPReply {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HTTPReply, Error>) in
                guard let request = pendingRequests[streamID] else {
                    continuation.resume(throwing: LinkError.closed)
                    return
                }
                if let finished = request.finished {
                    continuation.resume(with: finished)
                    return
                }
                request.continuation = continuation
            }
        } onCancel: {
            Task { await self.cancelPending(streamID) }
        }
    }

    private func cancelPending(_ streamID: Int64) {
        guard let request = pendingRequests[streamID] else { return }
        if request.finished == nil {
            request.finished = .failure(LinkError.timeout)
        }
        if let continuation = request.continuation {
            request.continuation = nil
            continuation.resume(throwing: LinkError.timeout)
        }
    }

    private func sendEncryptedFrames(_ encrypt: () throws -> EncryptedFrames) async throws -> EncryptedFrames {
        await acquireSendLock()
        defer { releaseSendLock() }
        guard sessionOpen, let transport = liveTransport else { throw LinkError.notConnected }
        do {
            let encrypted = try encrypt()
            for frame in encrypted.frames {
                try await transport.send(frame)
            }
            return encrypted
        } catch {
            await failLiveSend()
            throw error
        }
    }

    private func sendEncryptedBytes(_ encrypt: () throws -> [Data]) async throws {
        await acquireSendLock()
        defer { releaseSendLock() }
        guard sessionOpen, let transport = liveTransport else { throw LinkError.notConnected }
        do {
            let frames = try encrypt()
            for frame in frames {
                try await transport.send(frame)
            }
        } catch {
            await failLiveSend()
            throw error
        }
    }

    private func acquireSendLock() async {
        if !sendLockHeld {
            sendLockHeld = true
            return
        }
        await withCheckedContinuation { continuation in
            sendLockWaiters.append(continuation)
        }
    }

    private func releaseSendLock() {
        if sendLockWaiters.isEmpty {
            sendLockHeld = false
        } else {
            let next = sendLockWaiters.removeFirst()
            next.resume()
        }
    }

    private func failLiveSend() async {
        sessionOpen = false
        failPending(LinkError.closed)
        await liveTransport?.close()
    }

    private func closeLiveSession() {
        sessionOpen = false
        liveNoise = nil
        liveTransport = nil
        controlStreamID = nil
        failPending(LinkError.closed)
    }

    private func failPending(_ error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, request) in pending {
            request.continuation?.resume(throwing: error)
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

struct HTTPReply: Sendable, Equatable {
    var status: Int
    var body: Data
}

final class PendingHTTPRequest: @unchecked Sendable {
    var status = 0
    var body = Data()
    var finished: Result<HTTPReply, Error>?
    var continuation: CheckedContinuation<HTTPReply, Error>?

    func apply(_ frame: DecryptedFrame) {
        if finished != nil { return }
        let data: Data
        let ended: Bool
        switch frame.kind {
        case .reset(let reset):
            finished = .failure(LinkError.requestFailed("stream reset: \(reset.reason)"))
            return
        case .response(let response):
            if status != 0 || !(100...599).contains(Int(response.status)) {
                finished = .failure(LinkError.requestFailed("invalid or duplicate response head"))
                return
            }
            status = Int(response.status)
            data = response.body
            ended = response.endBody
        case .bodyChunk(let chunk) where status != 0:
            data = chunk.data
            ended = chunk.endBody
        default:
            finished = .failure(LinkError.requestFailed("response body before head"))
            return
        }
        if body.count + data.count > MuseLimits.maxChatResponseBytes {
            finished = .failure(LinkError.requestFailed("response too large"))
            return
        }
        body.append(data)
        if ended {
            finished = .success(HTTPReply(status: status, body: body))
        }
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
