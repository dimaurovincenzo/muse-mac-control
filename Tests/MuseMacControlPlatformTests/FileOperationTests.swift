import CryptoKit
import Darwin
import Foundation
import MuseProtocol
import Testing
@testable import MuseMacControlCore

struct FileOperationTests {
    @Test func readChunksAt64KiB() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("blob.bin")
        var data = Data(count: 150_000)
        for index in 0..<data.count {
            data[index] = UInt8(truncatingIfNeeded: index)
        }
        try data.write(to: url)

        var offset = 0
        var assembled = Data()
        var reads = 0
        while true {
            var params: [String: JSONValue] = [
                "path": .string(url.path),
                "offset": .int(offset),
            ]
            if reads == 0 {
                params["limit"] = .int(100_000)
            } else {
                params["max_bytes"] = .int(65_536)
            }
            let result = CommandRegistry.run(command: "file.read", params: params, timeoutMS: nil)
            #expect(result.ok, "\(result.error ?? "")")
            let encoded = try JSONValue.object(result.jsonObject()).jsonData()
            #expect(encoded.count < 240_000)
            #expect(encoded.count < MuseLimits.linkControlMaxOutboundBytes)
            let bytesRead = try #require(result.payload["bytes_read"]?.int)
            #expect(bytesRead <= 65_536)
            if reads == 0 { #expect(bytesRead == 65_536) }
            let b64 = try #require(result.payload["data_b64"]?.string)
            #expect(result.payload["data_base64"]?.string == b64)
            let chunk = try #require(Data(base64Encoded: b64))
            #expect(chunk.count == bytesRead)
            #expect(result.payload["sha256"]?.string == sha256Hex(chunk))
            #expect(result.payload["size"] == .int(150_000))
            #expect(result.payload["total_size"] == .int(150_000))
            #expect(result.payload["offset"] == .int(offset))
            #expect(result.payload["next_offset"] == .int(offset + bytesRead))
            let expectedEOF = offset + bytesRead >= 150_000
            #expect(result.payload["eof"] == .bool(expectedEOF))
            assembled.append(chunk)
            offset += bytesRead
            reads += 1
            if expectedEOF { break }
            #expect(reads < 5)
        }
        #expect(reads == 3)
        #expect(offset == 150_000)
        #expect(assembled == data)
    }

    @Test func multiChunkWriteIsAtomicAndChecksSHA256() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("out.bin")
        try Data("OLD".utf8).write(to: url)
        var payload = Data(count: 70_000)
        for index in 0..<payload.count {
            payload[index] = UInt8(index & 0xFF)
        }
        let first = Data(payload.prefix(65_536))
        let second = Data(payload.dropFirst(65_536))
        let digest = sha256Hex(payload)
        let partial = root.appendingPathComponent(".out.bin.musemaccontrol-partial")

        let started = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(url.path),
                "data_b64": .string(first.base64EncodedString()),
                "offset": .int(0),
                "final": .bool(false),
            ],
            timeoutMS: nil
        )
        #expect(started.ok, "\(started.error ?? "")")
        #expect(started.payload["complete"] == .bool(false))
        #expect(started.payload["received"] == .int(65_536))
        #expect(try Data(contentsOf: url) == Data("OLD".utf8))
        #expect(FileManager.default.fileExists(atPath: partial.path))

        let mismatch = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(url.path),
                "offset": .int(1),
                "data_b64": .string(Data("x".utf8).base64EncodedString()),
                "final": .bool(false),
            ],
            timeoutMS: nil
        )
        #expect(mismatch.error == "invalid_params: expected offset 65536, got 1")
        #expect(try Data(contentsOf: url) == Data("OLD".utf8))

        let done = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(url.path),
                "data_b64": .string(second.base64EncodedString()),
                "offset": .int(65_536),
                "final": .bool(true),
                "sha256": .string(digest.uppercased()),
            ],
            timeoutMS: nil
        )
        #expect(done.ok, "\(done.error ?? "")")
        #expect(done.payload["complete"] == .bool(true))
        #expect(done.payload["size"] == .int(70_000))
        #expect(done.payload["sha256"]?.string == digest)
        #expect(try Data(contentsOf: url) == payload)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func aliasesCreateParentsAndRestartAtOffsetZero() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("a").appendingPathComponent("b").appendingPathComponent("c.txt")
        let body = Data("hello aliases".utf8)
        let created = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(nested.path),
                "data_base64": .string(body.base64EncodedString()),
                "expected_sha256": .string(sha256Hex(body)),
                "create_dirs": .bool(true),
                "mode": .string("640"),
            ],
            timeoutMS: nil
        )
        #expect(created.ok, "\(created.error ?? "")")
        #expect(created.payload["complete"] == .bool(true))
        #expect(try Data(contentsOf: nested) == body)
        var info = stat()
        #expect(stat(nested.path, &info) == 0)
        #expect(Int(info.st_mode & 0o777) == 0o640)

        let replaced = root.appendingPathComponent("restart.bin")
        let first = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(replaced.path),
                "data_b64": .string(Data("AAA".utf8).base64EncodedString()),
                "offset": .int(0),
                "final": .bool(false),
            ],
            timeoutMS: nil
        )
        #expect(first.ok, "\(first.error ?? "")")
        let partial = root.appendingPathComponent(".restart.bin.musemaccontrol-partial")
        #expect(FileManager.default.fileExists(atPath: partial.path))
        let second = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(replaced.path),
                "data_base64": .string(Data("BBB".utf8).base64EncodedString()),
                "offset": .int(0),
            ],
            timeoutMS: nil
        )
        #expect(second.ok, "\(second.error ?? "")")
        #expect(try Data(contentsOf: replaced) == Data("BBB".utf8))
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func badHashAndOverwriteFalseDiscardThePartial() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("keep.txt")
        try Data("OLD".utf8).write(to: url)
        let partial = root.appendingPathComponent(".keep.txt.musemaccontrol-partial")
        let badHash = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(url.path),
                "data_b64": .string(Data("NEW".utf8).base64EncodedString()),
                "sha256": .string(String(repeating: "ab", count: 32)),
            ],
            timeoutMS: nil
        )
        #expect(badHash.error == "failed: sha256 mismatch; write discarded")
        #expect(try Data(contentsOf: url) == Data("OLD".utf8))
        #expect(!FileManager.default.fileExists(atPath: partial.path))

        let denied = CommandRegistry.run(
            command: "file.write",
            params: [
                "path": .string(url.path),
                "data_base64": .string(Data("NEW".utf8).base64EncodedString()),
                "overwrite": .bool(false),
                "final": .bool(true),
            ],
            timeoutMS: nil
        )
        #expect(denied.error == "failed: file exists and overwrite is false")
        #expect(try Data(contentsOf: url) == Data("OLD".utf8))
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func fileOpsRejectBadInput() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let relative = CommandRegistry.run(
            command: "file.write",
            params: ["path": .string("relative"), "data_b64": .string("")],
            timeoutMS: nil
        )
        #expect(relative.error == "invalid_params: path must be an absolute path")
        let badBase64 = CommandRegistry.run(
            command: "file.write",
            params: ["path": .string(root.appendingPathComponent("x.bin").path), "data_b64": .string("!!!!")],
            timeoutMS: nil
        )
        #expect(badBase64.error == "invalid_params: data_b64 is not valid base64")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("x.bin").path))
        let oversized = Data(repeating: 0x61, count: 65_537).base64EncodedString()
        let tooBig = CommandRegistry.run(
            command: "file.write",
            params: ["path": .string(root.appendingPathComponent("y.bin").path), "data_b64": .string(oversized)],
            timeoutMS: nil
        )
        #expect(tooBig.error == "invalid_params: chunk larger than 65536 bytes")
        let negative = CommandRegistry.run(
            command: "file.read",
            params: ["path": .string(root.path), "offset": .int(-1)],
            timeoutMS: nil
        )
        #expect(negative.error == "invalid_params: offset must be >= 0")
        let missing = CommandRegistry.run(
            command: "file.read",
            params: ["path": .string(root.appendingPathComponent("missing.bin").path)],
            timeoutMS: nil
        )
        #expect(missing.error == "not_found: file")
    }
}

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("muse-mac-control-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
