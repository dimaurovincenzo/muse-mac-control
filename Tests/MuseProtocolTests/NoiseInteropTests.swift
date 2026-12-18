import Foundation
import Testing
@testable import MuseProtocol

struct NoiseInteropTests {
    /// Skipped when `MUSE_GADGET_SDK_PATH` is unset. Swift Testing `.enabled(if:)` is the
    /// skip used here because the Command Line Tools toolchain has no XCTest module.
    @Test(.enabled(if: sdkPathIsSet, "MUSE_GADGET_SDK_PATH is not set"))
    func pythonResponderInterop() throws {
        let sdk = ProcessInfo.processInfo.environment["MUSE_GADGET_SDK_PATH"] ?? ""
        #expect(!sdk.isEmpty)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-u", "-c", pythonResponder]
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        defer {
            killer.cancel()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let reader = LineReader(handle: output.fileHandleForReading)
        let initiator = NoiseXXInitiator()
        try initiator.initialize()
        writeLine(try initiator.writeMessage1(), to: input.fileHandleForWriting)
        let message2 = try data(hex: reader.next())
        let payload = try initiator.readMessage2(message2)
        #expect(payload == Data("py-ok".utf8))
        writeLine(try initiator.writeMessage3(), to: input.fileHandleForWriting)
        let remoteHash = try data(hex: reader.next())
        #expect(remoteHash == initiator.handshakeHash())
        let ciphers = try initiator.split()
        writeLine(try ciphers.send.encrypt(ad: Data(), plaintext: Data("ping".utf8)), to: input.fileHandleForWriting)
        #expect(try data(hex: reader.next()) == Data("ping".utf8))
        let reply = try ciphers.recv.decrypt(ad: Data(), ciphertext: try data(hex: reader.next()))
        #expect(reply == Data("pong".utf8))
        try input.fileHandleForWriting.close()

        if process.isRunning {
            process.waitUntilExit()
        }
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(stderr)")
    }
}

private let sdkPathIsSet = !(ProcessInfo.processInfo.environment["MUSE_GADGET_SDK_PATH"] ?? "").isEmpty

private func writeLine(_ data: Data, to handle: FileHandle) {
    var line = Data(hex(data).utf8)
    line.append(0x0A)
    handle.write(line)
}

private final class LineReader {
    let handle: FileHandle
    var buffer = Data()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func next() throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.prefix(upTo: newline)
                buffer.removeSubrange(0...newline)
                return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let chunk = handle.availableData
            if chunk.isEmpty { throw InteropIOError.closed }
            buffer.append(chunk)
        }
    }
}

private enum InteropIOError: Error {
    case closed
}

private let pythonResponder = #"""
import os, sys
sdk = os.environ.get("MUSE_GADGET_SDK_PATH", "")
if not sdk:
    sys.stderr.write("MUSE_GADGET_SDK_PATH missing\n")
    raise SystemExit(3)
sys.path.insert(0, sdk)
from musegadget.noise.noise_xx import NoiseXXResponder

def read():
    line = sys.stdin.readline()
    if not line:
        raise SystemExit(2)
    return bytes.fromhex(line.strip())

def write(data):
    sys.stdout.write(data.hex() + "\n")
    sys.stdout.flush()

responder = NoiseXXResponder(payload=b"py-ok")
responder.initialize()
write(responder.read_message1_and_write_message2(read()))
responder.read_message3(read())
write(responder.handshake_hash())
send_cipher, recv_cipher = responder.split()
plain = recv_cipher.decrypt_with_ad(b"", read())
write(plain)
write(send_cipher.encrypt_with_ad(b"", b"pong"))
"""#
