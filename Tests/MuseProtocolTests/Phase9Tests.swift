import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct Phase9Tests {
    @Test func checkImageRejectsEmptyOversizeAndUnsupportedMIME() throws {
        #expect(throws: ChatImageError.empty) {
            try checkImage(Data(), mimeType: "image/png")
        }
        #expect(throws: ChatImageError.tooLarge(MuseLimits.maxImageBytes + 1)) {
            try checkImage(Data(count: MuseLimits.maxImageBytes + 1), mimeType: "image/jpeg")
        }
        #expect(throws: ChatImageError.unsupportedMIME) {
            try checkImage(Data([0x89, 0x50]), mimeType: "image/bmp")
        }
        try checkImage(Data(count: MuseLimits.maxImageBytes), mimeType: "image/webp")
        try checkImage(Data([0xFF, 0xD8]), mimeType: "image/jpeg")
    }

    @Test func sendImageBodyOmitsEmptyTextFilenameAndSession() throws {
        let image = Data([0x89, 0x50, 0x4E, 0x47])
        let bare = try JSONValue.parse(
            try encodeSendImageBody(imageBytes: image, mimeType: "image/png", deviceID: "mac-1", message: "  ")
        ).object ?? [:]
        #expect(bare["message"] == .string("  "))
        #expect(bare["output_modality"] == .string("text"))
        #expect(bare["device_id"] == .string("mac-1"))
        #expect(bare["session_id"] == nil)
        let items = bare["items"]?.arrayValue ?? []
        #expect(items.count == 1)
        #expect(items[0].object?["type"] == .string("image"))
        #expect(items[0].object?["mime_type"] == .string("image/png"))
        #expect(items[0].object?["filename"] == nil)
        #expect(items[0].object?["data_base64"]?.string == image.base64EncodedString())

        let full = try JSONValue.parse(
            try encodeSendImageBody(
                imageBytes: image,
                mimeType: "image/png",
                deviceID: "mac-1",
                message: "look",
                filename: "x.png",
                sessionID: "side-1"
            )
        ).object ?? [:]
        #expect(full["session_id"] == .string("side-1"))
        let fullItems = full["items"]?.arrayValue ?? []
        #expect(fullItems.count == 2)
        #expect(fullItems[0].object?["type"] == .string("text"))
        #expect(fullItems[0].object?["text"] == .string("look"))
        #expect(fullItems[1].object?["filename"] == .string("x.png"))
    }

    @Test func cliParsesSendImageAndRejectsOrphanMessage() {
        #expect(parseCLI(["--send-image", "shot.png"]) == .success(.sendImage(path: "shot.png", message: nil)))
        #expect(
            parseCLI(["--send-image", "shot.jpg", "--message", "see this"])
                == .success(.sendImage(path: "shot.jpg", message: "see this"))
        )
        #expect(
            parseCLI(["--message", "see this", "--send-image", "shot.jpg"])
                == .success(.sendImage(path: "shot.jpg", message: "see this"))
        )
        #expect(parseCLI(["--message", "see this"]) == .failure(.usage))
        #expect(parseCLI(["--send-image"]) == .failure(.usage))
        #expect(cliUsage().contains("--send-image <path> [--message <text>]"))
        #expect(CommandRegistry.specs()["screen.send_to_chat"] != nil)
        #expect(CommandRegistry.capabilityCount == 37)
        let disconnected = CommandRegistry.run(command: "screen.send_to_chat", params: [:], timeoutMS: nil)
        #expect(disconnected.error == "failed: Muse session is not connected")
    }

    @Test func sendImageUsesInlineRequestAtMost64KiB() async throws {
        let image = Data(repeating: 0x11, count: 32)
        let body = try encodeSendImageBody(
            imageBytes: image,
            mimeType: "image/png",
            deviceID: "mac-abcdef",
            message: "hi",
            filename: "x.png"
        )
        #expect(body.count <= MuseLimits.maxInlineRequestBytes)
        let observed = try await runChatSession(image: image, message: "hi", filename: "x.png", chunkedResponse: false)
        #expect(observed.inline)
        #expect(!observed.chunked)
        #expect(observed.path == "/chat/stream")
        #expect(observed.verb == "POST")
        #expect(observed.headers["Content-Type"] == "application/json")
        #expect(observed.headers["x-app-id"] == "musegadget")
        #expect(!(observed.headers["x-request-id"] ?? "").isEmpty)
        let json = try JSONValue.parse(observed.body).object ?? [:]
        #expect(json["message"] == .string("hi"))
        #expect(json["device_id"] == .string("mac-abcdef"))
        #expect(json["items"]?.arrayValue?.count == 2)
        #expect(observed.result.status == 200)
        #expect(observed.result.ok)
        #expect(observed.result.response.object?["ok"] == .bool(true))
    }

    @Test func sendImageChunksBodiesOver64KiBIn16KiBFrames() async throws {
        let image = Data(repeating: 0x22, count: 50_000)
        let body = try encodeSendImageBody(
            imageBytes: image,
            mimeType: "image/jpeg",
            deviceID: "mac-abcdef"
        )
        #expect(body.count > MuseLimits.maxInlineRequestBytes)
        let observed = try await runChatSession(
            image: image,
            mimeType: "image/jpeg",
            message: "",
            filename: nil,
            chunkedResponse: true
        )
        #expect(observed.chunked)
        #expect(!observed.inline)
        #expect(observed.body.count == body.count)
        #expect(try JSONValue.parse(observed.body) == JSONValue.parse(body))
        #expect(observed.chunkSizes.allSatisfy { $0 <= MuseLimits.chatRequestChunkBytes })
        #expect(observed.chunkSizes.dropLast().allSatisfy { $0 == MuseLimits.chatRequestChunkBytes })
        #expect(observed.result.status == 200)
        #expect(observed.assembledByStreamID)
    }

    @Test func sendImageKeepsNonceOrderWhenMultiplexedWithLinkControl() async throws {
        let image = Data(repeating: 0x33, count: 50_000)
        let observed = try await runChatSession(
            image: image,
            mimeType: "image/png",
            message: "mux",
            filename: "mux.png",
            chunkedResponse: false,
            invokeDuringUpload: true
        )
        #expect(observed.chunked)
        #expect(observed.sawInvokeResult)
        #expect(observed.decryptOK)
        #expect(observed.result.ok)
    }
}

private struct ChatObservation: Sendable {
    var inline = false
    var chunked = false
    var path = ""
    var verb = ""
    var headers: [String: String] = [:]
    var body = Data()
    var chunkSizes: [Int] = []
    var result = ChatSendResult(ok: false, status: 0, response: .null)
    var assembledByStreamID = false
    var sawInvokeResult = false
    var decryptOK = false
}

private func runChatSession(
    image: Data,
    mimeType: String = "image/png",
    message: String,
    filename: String?,
    chunkedResponse: Bool,
    invokeDuringUpload: Bool = false
) async throws -> ChatObservation {
    let toVM = Phase9Queue()
    let toDevice = Phase9Queue()
    let device = Phase9Transport(incoming: toDevice, outgoing: toVM)
    let vm = Phase9Transport(incoming: toVM, outgoing: toDevice)
    let description = DeviceDescription(
        nodeID: "mac-abcdef",
        displayName: "Test Mac",
        version: museMacControlVersion,
        platform: "macos",
        deviceFamily: "mac",
        modelID: "mac",
        isWakeupSupported: false,
        commandsV2: CommandRegistry.specs()
    )
    let config = LinkSessionConfig(
        noiseHost: "gw.example",
        vmID: "vm",
        authorizationToken: "test-token",
        device: description,
        connector: { _, _ in device }
    )
    let session = LinkSession(config: config) { command, params, timeout in
        CommandRegistry.run(command: command, params: params, timeoutMS: timeout).jsonObject()
    }
    let observed = ObservationBox()
    let vmTask = Task {
        try await serveChatVM(
            vm,
            observed: observed,
            chunkedResponse: chunkedResponse,
            invokeDuringUpload: invokeDuringUpload
        )
    }
    let runTask = Task { await session.run() }
    let ready = await waitRegistered(session)
    #expect(ready)
    let result = try await session.sendImage(
        imageBytes: image,
        mimeType: mimeType,
        message: message,
        filename: filename
    )
    await observed.setResult(result)
    try await vmTask.value
    await session.stop()
    _ = await runTask.value
    return await observed.snapshot()
}

private func waitRegistered(_ session: LinkSession) async -> Bool {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        if await session.registeredAt != nil { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

private actor ObservationBox {
    private var value = ChatObservation()

    func update(_ body: (inout ChatObservation) -> Void) {
        body(&value)
    }

    func setResult(_ result: ChatSendResult) {
        value.result = result
    }

    func snapshot() -> ChatObservation { value }
}

private func serveChatVM(
    _ transport: Phase9Transport,
    observed: ObservationBox,
    chunkedResponse: Bool,
    invokeDuringUpload: Bool
) async throws {
    let responder = NoiseXXResponder(payload: Data("vm".utf8))
    try responder.initialize()
    let message2 = try responder.readMessage1AndWriteMessage2(try await transport.receive())
    try await transport.send(message2)
    try responder.readMessage3(try await transport.receive())
    let ciphers = try responder.split()
    let decoder = NoiseFrameDecoder()

    let opened = try await nextDeviceFrame(transport, recv: ciphers.recv, decoder: decoder)
    guard case .request(let control) = opened.kind else {
        throw Phase9Error.unexpected("expected control request")
    }
    #expect(control.path == "/link-control")
    try await sendVMFrame(
        .response(opened.streamID, ApplicationResponse(status: 200, endBody: false)),
        transport: transport,
        send: ciphers.send
    )
    let registerFrame = try await nextDeviceFrame(transport, recv: ciphers.recv, decoder: decoder)
    guard case .bodyChunk(let registerChunk) = registerFrame.kind else {
        throw Phase9Error.unexpected("expected register chunk")
    }
    let register = try JSONValue.parse(try LinkControlDecoder().feed(registerChunk.data)[0]).object ?? [:]
    let registerID = register["id"]?.string ?? ""
    try await sendControlMessage(
        ["type": .string("res"), "id": .string(registerID), "ok": .bool(true)],
        streamID: opened.streamID,
        transport: transport,
        send: ciphers.send
    )

    var chatStream: Int64?
    var chatBody = Data()
    var invokeSent = false
    var chatReplied = false
    var invokeDone = !invokeDuringUpload
    await observed.update { $0.decryptOK = true }
    while true {
        let frame: ServiceFrame
        do {
            frame = try await nextDeviceFrame(transport, recv: ciphers.recv, decoder: decoder)
        } catch {
            await observed.update { $0.decryptOK = false }
            throw error
        }
        switch frame.kind {
        case .request(let request) where request.path == "/chat/stream":
            chatStream = frame.streamID
            chatBody = request.body
            await observed.update {
                $0.path = request.path
                $0.verb = request.verb
                $0.headers = Dictionary(uniqueKeysWithValues: request.headers.map { ($0.key, $0.value) })
                $0.inline = request.endBody && !request.body.isEmpty
                $0.chunked = !request.endBody
            }
            if invokeDuringUpload && !invokeSent {
                invokeSent = true
                try await sendControlMessage(
                    [
                        "method": .string("link.invoke"),
                        "id": .string("inv-chat"),
                        "command": .string("device.health"),
                        "params": .object([:]),
                    ],
                    streamID: opened.streamID,
                    transport: transport,
                    send: ciphers.send
                )
            }
            if request.endBody {
                try await replyChat(
                    streamID: frame.streamID,
                    chunked: chunkedResponse,
                    transport: transport,
                    send: ciphers.send
                )
                await observed.update {
                    $0.body = chatBody
                    $0.assembledByStreamID = true
                }
                chatReplied = true
                if chatReplied && invokeDone {
                    try await sendControlMessage(
                        ["type": .string("evt"), "event": .string("link.unpaired")],
                        streamID: opened.streamID,
                        transport: transport,
                        send: ciphers.send
                    )
                    return
                }
            }
        case .bodyChunk(let chunk) where frame.streamID == chatStream:
            chatBody.append(chunk.data)
            await observed.update { $0.chunkSizes.append(chunk.data.count) }
            if chunk.endBody {
                await observed.update { $0.body = chatBody }
                try await replyChat(
                    streamID: frame.streamID,
                    chunked: chunkedResponse,
                    transport: transport,
                    send: ciphers.send
                )
                await observed.update { $0.assembledByStreamID = true }
                chatReplied = true
                if chatReplied && invokeDone {
                    try await sendControlMessage(
                        ["type": .string("evt"), "event": .string("link.unpaired")],
                        streamID: opened.streamID,
                        transport: transport,
                        send: ciphers.send
                    )
                    return
                }
            }
        case .bodyChunk(let chunk) where frame.streamID == opened.streamID:
            if let payloads = try? LinkControlDecoder().feed(chunk.data),
               let first = payloads.first,
               let message = try? JSONValue.parse(first).object,
                message["method"]?.string == "link.result" {
                await observed.update { $0.sawInvokeResult = true }
                invokeDone = true
                if chatReplied && invokeDone {
                    try await sendControlMessage(
                        ["type": .string("evt"), "event": .string("link.unpaired")],
                        streamID: opened.streamID,
                        transport: transport,
                        send: ciphers.send
                    )
                    return
                }
            }
        default:
            continue
        }
    }
}

private func replyChat(
    streamID: Int64,
    chunked: Bool,
    transport: Phase9Transport,
    send: CipherState
) async throws {
    let payload = Data(#"{"ok":true}"#.utf8)
    if chunked {
        try await sendVMFrame(
            .response(streamID, ApplicationResponse(status: 200, body: Data(), endBody: false)),
            transport: transport,
            send: send
        )
        try await sendVMFrame(
            .bodyChunk(streamID, BodyChunk(data: payload, endBody: true)),
            transport: transport,
            send: send
        )
    } else {
        try await sendVMFrame(
            .response(streamID, ApplicationResponse(status: 200, body: payload, endBody: true)),
            transport: transport,
            send: send
        )
    }
}

private func nextDeviceFrame(
    _ transport: Phase9Transport,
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

private func sendVMFrame(
    _ frame: ServiceFrame,
    transport: Phase9Transport,
    send: CipherState
) async throws {
    let envelope = try encodeServiceResponse(ServiceResponse(payload: try encodeServiceFrame(frame)))
    for part in try encodeNoiseFrames(envelope) {
        try await transport.send(try send.encrypt(ad: Data(), plaintext: part))
    }
}

private func sendControlMessage(
    _ message: [String: JSONValue],
    streamID: Int64,
    transport: Phase9Transport,
    send: CipherState
) async throws {
    let framed = try encodeLinkControlJSON(.object(message))
    try await sendVMFrame(.bodyChunk(streamID, BodyChunk(data: framed)), transport: transport, send: send)
}

private enum Phase9Error: Error {
    case unexpected(String)
}

private actor Phase9Queue {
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
        return try await withCheckedThrowingContinuation { continuation in
            if closed {
                continuation.resume(throwing: LinkError.closed)
            } else if !items.isEmpty {
                continuation.resume(returning: items.removeFirst())
            } else {
                waiters.append(continuation)
            }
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

private final class Phase9Transport: MuseTransport, @unchecked Sendable {
    let incoming: Phase9Queue
    let outgoing: Phase9Queue

    init(incoming: Phase9Queue, outgoing: Phase9Queue) {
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
