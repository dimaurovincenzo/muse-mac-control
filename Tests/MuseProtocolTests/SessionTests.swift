import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct SessionTests {
    @Test func backoffGrowsFromTwoSecondsToSixty() {
        var backoff = ReconnectBackoff()
        #expect(backoff.nextDelay() == 2)
        #expect(backoff.nextDelay() == 4)
        #expect(backoff.nextDelay() == 8)
        #expect(backoff.nextDelay() == 16)
        #expect(backoff.nextDelay() == 32)
        #expect(backoff.nextDelay() == 60)
        #expect(backoff.nextDelay() == 60)
        backoff.reset()
        #expect(backoff.nextDelay() == 2)
    }

    @Test func noiseURLEncodesVMIdentifier() throws {
        let url = try noiseWebSocketURL(host: "gw.example", vmID: "vm 1&x")
        #expect(url.absoluteString == "wss://gw.example/v1/noise?vm_id=vm%201%26x")
    }

    @Test func refreshTokenUsesTheFinalComponent() {
        #expect(rawRefreshToken("hatch_refresh:abc") == "abc")
        #expect(rawRefreshToken("plain-token") == "plain-token")
    }

    @Test func registerInvokeAndUnpair() async throws {
        let toVM = InMemoryQueue()
        let toDevice = InMemoryQueue()
        let device = QueueTransport(incoming: toDevice, outgoing: toVM)
        let vm = QueueTransport(incoming: toVM, outgoing: toDevice)
        var commands = CommandRegistry.specs()
        commands["device.ping"] = .object(["description": .string("ping")])
        let description = DeviceDescription(
            nodeID: "mac-abcdef",
            displayName: "Test Mac",
            version: museMacControlVersion,
            platform: "macos",
            deviceFamily: "mac",
            modelID: "mac",
            isWakeupSupported: false,
            commandsV2: commands
        )
        let config = LinkSessionConfig(
            noiseHost: "gw.example",
            vmID: "vm 1&x",
            authorizationToken: "test-token",
            device: description,
            connector: { _, headers in
                #expect(headers["Authorization"] == "Bearer test-token")
                return device
            }
        )
        let session = LinkSession(config: config) { command, params, timeout in
            #expect(command == "device.health")
            #expect(params.count == 0)
            #expect(timeout == nil)
            return CommandRegistry.run(command: command, params: params, timeoutMS: timeout).jsonObject()
        }
        let failure = ErrorBox()
        let vmTask = Task {
            do {
                try await serveFakeVM(vm)
            } catch {
                await failure.set(error)
            }
        }
        let outcome = try await withTimeout(8) {
            await session.run()
        }
        await vmTask.value
        if let error = await failure.get() {
            Issue.record("vm failed: \(error)")
        }
        #expect(outcome == .unpaired)
        let registered = await session.registeredAt
        #expect(registered != nil)
    }
}

private func serveFakeVM(_ transport: QueueTransport) async throws {
    let responder = NoiseXXResponder(payload: Data("vm".utf8))
    try responder.initialize()
    let message2 = try responder.readMessage1AndWriteMessage2(try await transport.receive())
    try await transport.send(message2)
    try responder.readMessage3(try await transport.receive())
    let ciphers = try responder.split()
    let decoder = NoiseFrameDecoder()

    let opened = try await nextFrame(transport, recv: ciphers.recv, decoder: decoder)
    guard case .request(let request) = opened.kind else {
        throw SessionTestError.unexpected("expected control request")
    }
    #expect(request.verb == "POST")
    #expect(request.path == "/link-control")
    #expect(!request.endBody)
    try await sendFrame(
        .response(opened.streamID, ApplicationResponse(status: 200, endBody: false)),
        transport: transport,
        send: ciphers.send
    )

    let registerFrame = try await nextFrame(transport, recv: ciphers.recv, decoder: decoder)
    guard case .bodyChunk(let registerChunk) = registerFrame.kind else {
        throw SessionTestError.unexpected("expected register chunk")
    }
    let registerPayloads = try LinkControlDecoder().feed(registerChunk.data)
    let register = try JSONValue.parse(registerPayloads[0]).object ?? [:]
    #expect(register["method"]?.string == "link.register")
    let params = register["params"]?.object ?? [:]
    #expect(params["platform"]?.string == "macos")
    #expect(params["device_family"]?.string == "mac")
    #expect(params["node_id"]?.string == "mac-abcdef")
    #expect(params["commands_v2"]?.object?["system.run"] != nil)
    #expect(params["commands_v2"]?.object?["device.ping"] != nil)
    let registerID = register["id"]?.string ?? ""
    try await sendMessage(
        ["type": .string("res"), "id": .string(registerID), "ok": .bool(true)],
        streamID: opened.streamID,
        transport: transport,
        send: ciphers.send
    )
    try await sendMessage(
        [
            "method": .string("link.invoke"),
            "id": .string("inv-1"),
            "command": .string("device.health"),
            "params": .object([:]),
        ],
        streamID: opened.streamID,
        transport: transport,
        send: ciphers.send
    )
    let resultFrame = try await nextFrame(transport, recv: ciphers.recv, decoder: decoder)
    guard case .bodyChunk(let resultChunk) = resultFrame.kind else {
        throw SessionTestError.unexpected("expected result chunk")
    }
    let result = try JSONValue.parse(try LinkControlDecoder().feed(resultChunk.data)[0]).object ?? [:]
    #expect(result["method"]?.string == "link.result")
    #expect(result["id"]?.string == "inv-1")
    #expect(result["ok"] == .bool(true))
    #expect(!(result["payload"]?.object?["hostname"]?.string?.isEmpty ?? true))
    try await sendMessage(
        ["type": .string("evt"), "event": .string("link.unpaired")],
        streamID: opened.streamID,
        transport: transport,
        send: ciphers.send
    )
}

private func nextFrame(
    _ transport: QueueTransport,
    recv: CipherState,
    decoder: NoiseFrameDecoder
) async throws -> ServiceFrame {
    while true {
        let plain = try recv.decrypt(ad: Data(), ciphertext: try await transport.receive())
        if let assembled = try decoder.decode(plain) {
            let request = try decodeServiceRequest(assembled)
            return try decodeServiceFrame(request.payload)
        }
    }
}

private func sendFrame(
    _ frame: ServiceFrame,
    transport: QueueTransport,
    send: CipherState
) async throws {
    let envelope = try encodeServiceResponse(ServiceResponse(payload: try encodeServiceFrame(frame)))
    for part in try encodeNoiseFrames(envelope) {
        try await transport.send(try send.encrypt(ad: Data(), plaintext: part))
    }
}

private func sendMessage(
    _ message: [String: JSONValue],
    streamID: Int64,
    transport: QueueTransport,
    send: CipherState
) async throws {
    let framed = try encodeLinkControlJSON(.object(message))
    try await sendFrame(.bodyChunk(streamID, BodyChunk(data: framed)), transport: transport, send: send)
}

actor ErrorBox {
    private var error: Error?
    func set(_ error: Error) { self.error = error }
    func get() -> String? { error.map { String(describing: $0) } }
}

enum SessionTestError: Error {
    case unexpected(String)
}

actor InMemoryQueue {
    private var items: [Data] = []
    private var waiters: [CheckedContinuation<Data, Error>] = []
    private var closed = false

    func push(_ data: Data) {
        if closed { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: data)
        } else {
            items.append(data)
        }
    }

    func pop() async throws -> Data {
        if closed { throw LinkError.closed }
        if !items.isEmpty { return items.removeFirst() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                if closed {
                    continuation.resume(throwing: LinkError.closed)
                } else if !items.isEmpty {
                    continuation.resume(returning: items.removeFirst())
                } else {
                    waiters.append(continuation)
                }
            }
        } onCancel: {
            Task { await self.close() }
        }
    }

    func close() {
        closed = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: LinkError.closed)
        }
    }
}

final class QueueTransport: MuseTransport, @unchecked Sendable {
    let incoming: InMemoryQueue
    let outgoing: InMemoryQueue

    init(incoming: InMemoryQueue, outgoing: InMemoryQueue) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    func send(_ data: Data) async throws {
        await outgoing.push(data)
    }

    func receive() async throws -> Data {
        try await incoming.pop()
    }

    func close() async {
        await incoming.close()
        await outgoing.close()
    }
}
