import CryptoKit
import Foundation

public enum NoiseXXError: Error, Equatable, CustomStringConvertible {
    case lowOrderPublicKey
    case allZeroSharedSecret
    case invalidPublicKeyLength
    case invalidKeyLength
    case invalidSharedSecret
    case nonceExhausted
    case decryptFailed
    case poisoned
    case messageTooShort(Int, minimum: Int)
    case wrongPhase(String, expected: Int, actual: Int)
    case deadHandshake(String)
    case missingKey(String)

    public var description: String {
        switch self {
        case .lowOrderPublicKey: return "x25519: rejected low-order public key"
        case .allZeroSharedSecret: return "x25519: DH produced all-zeros output"
        case .invalidPublicKeyLength: return "x25519: invalid public key length"
        case .invalidKeyLength: return "CipherState: AES-GCM key must be 32 bytes"
        case .invalidSharedSecret: return "x25519: shared secret must be 32 bytes"
        case .nonceExhausted: return "CipherState: nonce exhausted"
        case .decryptFailed: return "CipherState: decrypt failed"
        case .poisoned: return "CipherState: poisoned after prior failure"
        case .messageTooShort(let got, let minimum):
            return "NoiseXX: message too short (\(got) < \(minimum))"
        case .wrongPhase(let method, let expected, let actual):
            return "NoiseXX: \(method) called in wrong phase (expected \(expected), got \(actual))"
        case .deadHandshake(let method):
            return "NoiseXX: \(method) called on dead handshake"
        case .missingKey(let name):
            return "NoiseXX: missing \(name)"
        }
    }
}

public let noiseProtocolName = Data("Noise_XX_25519_AESGCM_SHA256".utf8)
public let noiseDHLength = 32
public let noiseTagLength = 16
public let noiseMinMessage2Length = noiseDHLength + (noiseDHLength + noiseTagLength) + noiseTagLength
public let noiseMinMessage3Length = (noiseDHLength + noiseTagLength) + noiseTagLength
public let noiseMaxSafeNonce: UInt64 = (1 << 53) - 1

enum X25519 {
    static let lowOrderPoints: [Data] = [
        Data(repeating: 0x00, count: 32),
        Data([0x01]) + Data(repeating: 0x00, count: 31),
        hex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"),
        hex("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"),
        hex("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
        hex("edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
        hex("eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"),
    ]

    static func sharedSecret(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peer publicBytes: Data
    ) throws -> Data {
        guard publicBytes.count == noiseDHLength else { throw NoiseXXError.invalidPublicKeyLength }
        if isLowOrder(publicBytes) { throw NoiseXXError.lowOrderPublicKey }
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicBytes)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let bytes = shared.withUnsafeBytes { Data($0) }
        try rejectZeroSharedSecret(bytes)
        return bytes
    }

    static func rejectZeroSharedSecret(_ shared: Data) throws {
        guard shared.count == noiseDHLength else { throw NoiseXXError.invalidSharedSecret }
        if constantTimeEqual(shared, Data(repeating: 0, count: noiseDHLength)) {
            throw NoiseXXError.allZeroSharedSecret
        }
    }

    private static func isLowOrder(_ key: Data) -> Bool {
        var matched = false
        for point in lowOrderPoints where constantTimeEqual(key, point) {
            matched = true
        }
        return matched
    }
}

func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var diff: UInt8 = 0
    for index in 0..<lhs.count {
        diff |= lhs[index] ^ rhs[index]
    }
    return diff == 0
}

func noiseNonceIV(_ nonce: UInt64) -> Data {
    var iv = Data(count: 12)
    var big = nonce.bigEndian
    withUnsafeBytes(of: &big) { raw in
        iv.replaceSubrange(4..<12, with: raw)
    }
    return iv
}

private func hmacSHA256(key: Data, data: Data) -> Data {
    let code = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
    return Data(code)
}

func noiseHKDF(chainingKey: Data, input: Data, outputs: Int) -> [Data] {
    precondition(outputs == 2 || outputs == 3)
    let temp = hmacSHA256(key: chainingKey, data: input)
    let out1 = hmacSHA256(key: temp, data: Data([0x01]))
    let out2 = hmacSHA256(key: temp, data: out1 + Data([0x02]))
    if outputs == 2 { return [out1, out2] }
    let out3 = hmacSHA256(key: temp, data: out2 + Data([0x03]))
    return [out1, out2, out3]
}

public final class CipherState: @unchecked Sendable {
    private let lock = NSLock()
    private var key: SymmetricKey?
    private var nonce: UInt64 = 0
    private var poisoned = false

    public init() {}

    public func initializeKey(_ key: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        try assertAlive()
        guard key.count == 32 else { throw NoiseXXError.invalidKeyLength }
        self.key = SymmetricKey(data: key)
        nonce = 0
    }

    public var hasKey: Bool {
        lock.lock()
        defer { lock.unlock() }
        return key != nil
    }

    public func encrypt(ad: Data, plaintext: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try assertAlive()
        guard let key else { return plaintext }
        let current = try nextNonce()
        do {
            let nonce = try AES.GCM.Nonce(data: noiseNonceIV(current))
            let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: ad)
            // ciphertext/tag are slices of nonce || body || tag and keep a non-zero startIndex.
            var out = Data()
            out.reserveCapacity(sealed.ciphertext.count + sealed.tag.count)
            out.append(contentsOf: sealed.ciphertext)
            out.append(contentsOf: sealed.tag)
            return out
        } catch {
            poisoned = true
            throw error
        }
    }

    public func decrypt(ad: Data, ciphertext: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try assertAlive()
        guard let key else { return ciphertext }
        let current = try nextNonce()
        do {
            guard ciphertext.count >= noiseTagLength else {
                poisoned = true
                throw NoiseXXError.decryptFailed
            }
            let split = ciphertext.count - noiseTagLength
            let body = ciphertext.prefix(split)
            let tag = ciphertext.suffix(noiseTagLength)
            let nonce = try AES.GCM.Nonce(data: noiseNonceIV(current))
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: body, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: ad)
        } catch let error as NoiseXXError {
            poisoned = true
            throw error
        } catch {
            poisoned = true
            throw NoiseXXError.decryptFailed
        }
    }

    private func assertAlive() throws {
        if poisoned { throw NoiseXXError.poisoned }
    }

    private func nextNonce() throws -> UInt64 {
        if nonce >= noiseMaxSafeNonce {
            poisoned = true
            throw NoiseXXError.nonceExhausted
        }
        let current = nonce
        nonce += 1
        return current
    }
}

private struct X25519Key {
    var privateKey: Curve25519.KeyAgreement.PrivateKey
    var publicBytes: Data

    static func generate() -> X25519Key {
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        return X25519Key(privateKey: privateKey, publicBytes: privateKey.publicKey.rawRepresentation)
    }
}

private final class SymmetricState {
    private var chainingKey = Data(count: 32)
    private var hash = Data(count: 32)
    private var cipher = CipherState()

    func initialize() {
        var padded = Data(count: 32)
        padded.replaceSubrange(0..<noiseProtocolName.count, with: noiseProtocolName)
        hash = padded
        chainingKey = padded
        mixHash(Data())
    }

    func mixHash(_ data: Data) {
        hash = Data(SHA256.hash(data: hash + data))
    }

    func mixKey(_ input: Data) throws {
        let derived = noiseHKDF(chainingKey: chainingKey, input: input, outputs: 2)
        chainingKey = derived[0]
        let next = CipherState()
        try next.initializeKey(derived[1])
        cipher = next
    }

    func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ciphertext = try cipher.encrypt(ad: hash, plaintext: plaintext)
        mixHash(ciphertext)
        return ciphertext
    }

    func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let plaintext = try cipher.decrypt(ad: hash, ciphertext: ciphertext)
        mixHash(ciphertext)
        return plaintext
    }

    func split() throws -> (CipherState, CipherState) {
        let derived = noiseHKDF(chainingKey: chainingKey, input: Data(), outputs: 2)
        chainingKey = Data(count: 32)
        hash = Data(count: 32)
        let first = CipherState()
        try first.initializeKey(derived[0])
        let second = CipherState()
        try second.initializeKey(derived[1])
        return (first, second)
    }

    func handshakeHash() -> Data { hash }
}

private enum HandshakePhase: Int {
    case created = 0
    case initialized = 1
    case message1Sent = 2
    case message2Read = 3
    case message3Sent = 4
    case split = 5
    case dead = 6
}

private func requirePhase(_ actual: HandshakePhase, _ expected: HandshakePhase, _ method: String) throws {
    if actual == .dead { throw NoiseXXError.deadHandshake(method) }
    if actual != expected {
        throw NoiseXXError.wrongPhase(method, expected: expected.rawValue, actual: actual.rawValue)
    }
}

public final class NoiseXXInitiator {
    private let state = SymmetricState()
    private var ephemeral: X25519Key?
    private var staticKey: X25519Key?
    private var remoteEphemeral: Data?
    private var remoteStatic: Data?
    private var phase: HandshakePhase = .created

    public init() {}

    public func initialize() throws {
        try requirePhase(phase, .created, "initialize")
        state.initialize()
        phase = .initialized
    }

    public func writeMessage1() throws -> Data {
        try requirePhase(phase, .initialized, "writeMessage1")
        do {
            let key = X25519Key.generate()
            ephemeral = key
            state.mixHash(key.publicBytes)
            _ = try state.encryptAndHash(Data())
            phase = .message1Sent
            return key.publicBytes
        } catch {
            phase = .dead
            throw error
        }
    }

    public func readMessage2(_ message: Data) throws -> Data {
        try requirePhase(phase, .message1Sent, "readMessage2")
        guard message.count >= noiseMinMessage2Length else {
            phase = .dead
            throw NoiseXXError.messageTooShort(message.count, minimum: noiseMinMessage2Length)
        }
        let message = Data(message)
        do {
            var offset = 0
            let remote = message.subdata(in: offset..<(offset + noiseDHLength))
            remoteEphemeral = remote
            state.mixHash(remote)
            offset += noiseDHLength
            guard let ephemeral else { throw NoiseXXError.missingKey("initiator ephemeral key") }
            let ee = try X25519.sharedSecret(privateKey: ephemeral.privateKey, peer: remote)
            try state.mixKey(ee)
            let staticCipher = message.subdata(in: offset..<(offset + noiseDHLength + noiseTagLength))
            let remoteStatic = try state.decryptAndHash(staticCipher)
            self.remoteStatic = remoteStatic
            offset += noiseDHLength + noiseTagLength
            let es = try X25519.sharedSecret(privateKey: ephemeral.privateKey, peer: remoteStatic)
            try state.mixKey(es)
            let payload = try state.decryptAndHash(message.subdata(in: offset..<message.count))
            phase = .message2Read
            return payload
        } catch {
            phase = .dead
            throw error
        }
    }

    public func writeMessage3() throws -> Data {
        try requirePhase(phase, .message2Read, "writeMessage3")
        do {
            let key = X25519Key.generate()
            staticKey = key
            let encryptedStatic = try state.encryptAndHash(key.publicBytes)
            guard let remoteEphemeral else { throw NoiseXXError.missingKey("responder ephemeral key") }
            let se = try X25519.sharedSecret(privateKey: key.privateKey, peer: remoteEphemeral)
            try state.mixKey(se)
            let encryptedPayload = try state.encryptAndHash(Data())
            phase = .message3Sent
            return encryptedStatic + encryptedPayload
        } catch {
            phase = .dead
            throw error
        }
    }

    /// Initiator transport ciphers: `(send, recv)`.
    public func split() throws -> (send: CipherState, recv: CipherState) {
        try requirePhase(phase, .message3Sent, "split")
        phase = .split
        let ciphers = try state.split()
        ephemeral = nil
        staticKey = nil
        remoteEphemeral = nil
        remoteStatic = nil
        return ciphers
    }

    public func destroy() {
        ephemeral = nil
        staticKey = nil
        remoteEphemeral = nil
        remoteStatic = nil
        phase = .dead
    }

    public func remoteStaticPublicKey() -> Data? {
        remoteStatic.map { Data($0) }
    }

    public func handshakeHash() -> Data { state.handshakeHash() }
}

/// Responder used to verify the initiator, including against the reference SDK.
public final class NoiseXXResponder {
    private let state = SymmetricState()
    private var ephemeral: X25519Key?
    private var staticKey: X25519Key?
    private var remoteEphemeral: Data?
    private let payload: Data
    private var phase: HandshakePhase = .created

    public init(payload: Data = Data()) {
        self.payload = payload
    }

    public func initialize() throws {
        try requirePhase(phase, .created, "initialize")
        state.initialize()
        phase = .initialized
    }

    public func readMessage1AndWriteMessage2(_ message: Data) throws -> Data {
        try requirePhase(phase, .initialized, "readMessage1AndWriteMessage2")
        guard message.count >= noiseDHLength else {
            phase = .dead
            throw NoiseXXError.messageTooShort(message.count, minimum: noiseDHLength)
        }
        let message = Data(message)
        do {
            let remote = message.prefix(noiseDHLength)
            remoteEphemeral = Data(remote)
            state.mixHash(Data(remote))
            _ = try state.decryptAndHash(message.subdata(in: noiseDHLength..<message.count))
            let ephemeral = X25519Key.generate()
            self.ephemeral = ephemeral
            state.mixHash(ephemeral.publicBytes)
            guard let remoteEphemeral else { throw NoiseXXError.missingKey("initiator ephemeral key") }
            let ee = try X25519.sharedSecret(privateKey: ephemeral.privateKey, peer: remoteEphemeral)
            try state.mixKey(ee)
            let staticKey = X25519Key.generate()
            self.staticKey = staticKey
            let encryptedStatic = try state.encryptAndHash(staticKey.publicBytes)
            let es = try X25519.sharedSecret(privateKey: staticKey.privateKey, peer: remoteEphemeral)
            try state.mixKey(es)
            let encryptedPayload = try state.encryptAndHash(payload)
            phase = .message2Read
            return ephemeral.publicBytes + encryptedStatic + encryptedPayload
        } catch {
            phase = .dead
            throw error
        }
    }

    public func readMessage3(_ message: Data) throws {
        try requirePhase(phase, .message2Read, "readMessage3")
        guard message.count >= noiseMinMessage3Length else {
            phase = .dead
            throw NoiseXXError.messageTooShort(message.count, minimum: noiseMinMessage3Length)
        }
        let message = Data(message)
        do {
            let encryptedStatic = message.prefix(noiseDHLength + noiseTagLength)
            let remoteStatic = try state.decryptAndHash(Data(encryptedStatic))
            guard let ephemeral else { throw NoiseXXError.missingKey("responder ephemeral key") }
            let se = try X25519.sharedSecret(privateKey: ephemeral.privateKey, peer: remoteStatic)
            try state.mixKey(se)
            _ = try state.decryptAndHash(message.subdata(in: (noiseDHLength + noiseTagLength)..<message.count))
            phase = .message3Sent
        } catch {
            phase = .dead
            throw error
        }
    }

    /// Responder transport ciphers: `(send, recv)`, swapped relative to the initiator.
    public func split() throws -> (send: CipherState, recv: CipherState) {
        try requirePhase(phase, .message3Sent, "split")
        phase = .split
        let ciphers = try state.split()
        ephemeral = nil
        staticKey = nil
        remoteEphemeral = nil
        return (ciphers.1, ciphers.0)
    }

    public func handshakeHash() -> Data { state.handshakeHash() }
}

private func hex(_ text: String) -> Data {
    var data = Data()
    data.reserveCapacity(text.count / 2)
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        guard let byte = UInt8(text[index..<next], radix: 16) else { break }
        data.append(byte)
        index = next
    }
    return data
}
