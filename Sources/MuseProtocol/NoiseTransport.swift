import Foundation

public struct EncryptedFrames: Equatable, Sendable {
    public var streamID: Int64
    public var frames: [Data]

    public init(streamID: Int64, frames: [Data]) {
        self.streamID = streamID
        self.frames = frames
    }
}

public struct DecryptedFrame: Equatable, Sendable {
    public var streamID: Int64
    public var kind: ServiceFrameKind

    public init(streamID: Int64, kind: ServiceFrameKind) {
        self.streamID = streamID
        self.kind = kind
    }
}

public enum NoiseTransportError: Error, Equatable {
    case dead
    case emptyResponse
    case unexpectedRequest
}

/// Encrypts service envelopes onto a finished Noise XX session.
public final class NoiseTransport: @unchecked Sendable {
    private let send: CipherState
    private let recv: CipherState
    private let decoder = NoiseFrameDecoder()
    private var nextStreamID: Int64 = 1
    private var dead = false
    private let lock = NSLock()

    public init(send: CipherState, recv: CipherState) {
        self.send = send
        self.recv = recv
    }

    public func encryptHTTPRequest(
        method: String,
        path: String,
        body: Data = Data(),
        service: ServiceType = .daemon,
        headers: [Header] = []
    ) throws -> EncryptedFrames {
        try sendApplication(
            method: method,
            path: path,
            body: body,
            service: service,
            headers: headers,
            endBody: true
        )
    }

    public func startStreamRequest(
        method: String,
        path: String,
        service: ServiceType = .daemon,
        headers: [Header] = []
    ) throws -> EncryptedFrames {
        try sendApplication(
            method: method,
            path: path,
            body: Data(),
            service: service,
            headers: headers,
            endBody: false
        )
    }

    public func encryptBodyChunk(
        streamID: Int64,
        data: Data,
        service: ServiceType = .daemon,
        endBody: Bool = false
    ) throws -> [Data] {
        try encrypt(service: service, frame: .bodyChunk(streamID, BodyChunk(data: data, endBody: endBody)))
    }

    public func encryptReset(
        streamID: Int64,
        service: ServiceType = .daemon,
        reason: String = "",
        code: ResetCode = .cancelled
    ) throws -> [Data] {
        try encrypt(service: service, frame: .reset(streamID, Reset(code: code, reason: reason)))
    }

    public func decryptFrame(_ ciphertext: Data) throws -> DecryptedFrame? {
        lock.lock()
        defer { lock.unlock() }
        if dead { throw NoiseTransportError.dead }
        do {
            let plain = try recv.decrypt(ad: Data(), ciphertext: ciphertext)
            guard let assembled = try decoder.decode(plain) else { return nil }
            let response = try decodeServiceResponse(assembled)
            guard !response.payload.isEmpty else { throw NoiseTransportError.emptyResponse }
            let frame = try decodeServiceFrame(response.payload)
            switch frame.kind {
            case .response, .bodyChunk, .reset:
                return DecryptedFrame(streamID: frame.streamID, kind: frame.kind!)
            case .request:
                throw NoiseTransportError.unexpectedRequest
            case nil:
                return nil
            }
        } catch {
            dead = true
            throw error
        }
    }

    private func sendApplication(
        method: String,
        path: String,
        body: Data,
        service: ServiceType,
        headers: [Header],
        endBody: Bool
    ) throws -> EncryptedFrames {
        lock.lock()
        defer { lock.unlock() }
        if dead { throw NoiseTransportError.dead }
        do {
            let streamID = nextStreamID
            nextStreamID += 1
            let request = ApplicationRequest(
                verb: method,
                path: path,
                headers: headers,
                body: body,
                endBody: endBody
            )
            let frames = try encryptUnlocked(service: service, frame: .request(streamID, request))
            return EncryptedFrames(streamID: streamID, frames: frames)
        } catch {
            dead = true
            throw error
        }
    }

    private func encrypt(service: ServiceType, frame: ServiceFrame) throws -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        if dead { throw NoiseTransportError.dead }
        do {
            return try encryptUnlocked(service: service, frame: frame)
        } catch {
            dead = true
            throw error
        }
    }

    private func encryptUnlocked(service: ServiceType, frame: ServiceFrame) throws -> [Data] {
        let request = try encodeServiceRequest(
            ServiceRequest(service: service, payload: try encodeServiceFrame(frame))
        )
        return try encodeNoiseFrames(request).map { try send.encrypt(ad: Data(), plaintext: $0) }
    }
}
