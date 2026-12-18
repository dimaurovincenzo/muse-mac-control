import CryptoKit
import Foundation
import Testing
@testable import MuseProtocol

struct NoiseXXTests {
    @Test func initiatorAndResponderTransport() throws {
        let initiator = NoiseXXInitiator()
        try initiator.initialize()
        let responder = NoiseXXResponder(payload: Data("swift-ok".utf8))
        try responder.initialize()

        let message1 = try initiator.writeMessage1()
        #expect(message1.count == noiseDHLength)
        let message2 = try responder.readMessage1AndWriteMessage2(message1)
        let payload = try initiator.readMessage2(message2)
        #expect(payload == Data("swift-ok".utf8))
        #expect(initiator.remoteStaticPublicKey()?.count == noiseDHLength)
        let message3 = try initiator.writeMessage3()
        try responder.readMessage3(message3)
        #expect(initiator.handshakeHash() == responder.handshakeHash())

        let initiatorCiphers = try initiator.split()
        let responderCiphers = try responder.split()
        let sealed = try initiatorCiphers.send.encrypt(ad: Data(), plaintext: Data("ping".utf8))
        let opened = try responderCiphers.recv.decrypt(ad: Data(), ciphertext: sealed)
        #expect(opened == Data("ping".utf8))
        let reply = try responderCiphers.send.encrypt(ad: Data(), plaintext: Data("pong".utf8))
        #expect(try initiatorCiphers.recv.decrypt(ad: Data(), ciphertext: reply) == Data("pong".utf8))

        var tampered = sealed
        tampered[0] ^= 0x01
        #expect(throws: NoiseXXError.decryptFailed) {
            try responderCiphers.recv.decrypt(ad: Data(), ciphertext: tampered)
        }
        #expect(throws: NoiseXXError.poisoned) {
            try responderCiphers.recv.decrypt(ad: Data(), ciphertext: sealed)
        }
    }

    @Test func lowOrderPublicKeysAreRejected() throws {
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        for point in X25519.lowOrderPoints {
            #expect(point.count == 32)
            #expect(throws: NoiseXXError.lowOrderPublicKey) {
                try X25519.sharedSecret(privateKey: privateKey, peer: point)
            }
        }
    }

    @Test func allZeroSharedSecretIsRejected() throws {
        #expect(throws: NoiseXXError.allZeroSharedSecret) {
            try X25519.rejectZeroSharedSecret(Data(repeating: 0, count: 32))
        }
        try X25519.rejectZeroSharedSecret(Data(repeating: 1, count: 32))
    }

    @Test func nonceIVLayout() {
        #expect(hex(noiseNonceIV(0)) == "000000000000000000000000")
        #expect(hex(noiseNonceIV(1)) == "000000000000000000000001")
        #expect(hex(noiseNonceIV(0x0102)) == "000000000000000000000102")
    }

    @Test func messageTooShortKillsHandshake() throws {
        let initiator = NoiseXXInitiator()
        try initiator.initialize()
        _ = try initiator.writeMessage1()
        #expect(throws: NoiseXXError.self) {
            try initiator.readMessage2(Data(repeating: 0, count: 8))
        }
        #expect(throws: NoiseXXError.deadHandshake("writeMessage3")) {
            try initiator.writeMessage3()
        }
    }
}
