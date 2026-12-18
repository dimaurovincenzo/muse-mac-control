import Foundation
import Testing
@testable import MuseProtocol

func expectThrows<E: Error>(_ expression: () throws -> some Any, as match: (E) -> Bool) {
    do {
        _ = try expression()
        Issue.record("expected \(E.self)")
    } catch let error as E {
        if !match(error) {
            Issue.record("unexpected \(E.self): \(error)")
        }
    } catch {
        Issue.record("unexpected error: \(error)")
    }
}

struct WireTests {
    @Test func noiseFrameWireVectors() throws {
        let frame = NoiseTransportFrame(chunkID: -1, chunkIndex: 2, totalChunks: 4, payload: Data("abc".utf8))
        let encoded = try encodeNoiseFrame(frame)
        #expect(hex(encoded) == "08ffffffffffffffffff01100218042203616263")
        #expect(try decodeNoiseFrame(encoded) == frame)

        let empty = try encodeNoiseFrame(NoiseTransportFrame())
        #expect(hex(empty) == "1801")
        #expect(try decodeNoiseFrame(empty).totalChunks == 1)
        #expect(try decodeNoiseFrame(Data()).chunkID == 0)
    }

    @Test func serviceEnvelopeWireVectors() throws {
        let request = ServiceRequest(service: .daemon, payload: Data([0x01, 0x02]))
        #expect(hex(try encodeServiceRequest(request)) == "12020102")
        #expect(try decodeServiceRequest(try encodeServiceRequest(request)) == request)

        let response = ServiceResponse(payload: Data("xyz".utf8))
        #expect(hex(try encodeServiceResponse(response)) == "0a0378797a")
        #expect(try decodeServiceResponse(try encodeServiceResponse(response)).payload == Data("xyz".utf8))
        #expect(try encodeServiceResponse(ServiceResponse()) == Data())

        let application = ApplicationRequest(
            verb: "POST",
            path: "/link-control",
            headers: [Header(key: "Content-Type", value: "application/json")],
            body: Data("{}".utf8),
            endBody: true
        )
        let serviceRequest = ServiceFrame.request(7, application)
        #expect(
            hex(try encodeServiceFrame(serviceRequest))
                == "0807123d0a04504f5354120d2f6c696e6b2d636f6e74726f6c1a200a0c436f6e74656e742d5479706512106170706c69636174696f6e2f6a736f6e22027b7d2801"
        )
        #expect(try decodeServiceFrame(try encodeServiceFrame(serviceRequest)) == serviceRequest)

        let applicationResponse = ApplicationResponse(
            status: 200,
            headers: [Header(key: "X-A", value: "b")],
            body: Data("ok".utf8),
            endBody: true
        )
        let serviceResponse = ServiceFrame.response(7, applicationResponse)
        #expect(hex(try encodeServiceFrame(serviceResponse)) == "08071a1308c80112080a03582d411201621a026f6b2001")
        #expect(try decodeServiceFrame(try encodeServiceFrame(serviceResponse)) == serviceResponse)

        let body = ServiceFrame.bodyChunk(7, BodyChunk(data: Data("zz".utf8), endBody: false))
        #expect(hex(try encodeServiceFrame(body)) == "080722040a027a7a")
        let reset = ServiceFrame.reset(7, Reset(code: .cancelled, reason: "bye"))
        #expect(hex(try encodeServiceFrame(reset)) == "08072a0708011203627965")
        #expect(try decodeServiceFrame(try encodeServiceFrame(reset)) == reset)
    }

    @Test func chunkReassemblyOutOfOrderAndLimits() throws {
        let payload = Data(repeating: 0x61, count: MuseLimits.maxChunkPayload + 10)
        let frames = try encodeNoiseFrames(payload, chunkID: 42)
        #expect(frames.count == 2)
        let decoder = NoiseFrameDecoder()
        #expect(try decoder.decode(frames[1]) == nil)
        let joined = try decoder.decode(frames[0])
        #expect(joined == payload)

        #expect(try noiseChunkCount(payloadBytes: 0) == 1)
        #expect(try noiseChunkCount(payloadBytes: MuseLimits.maxChunkPayload) == 1)
        #expect(try noiseChunkCount(payloadBytes: MuseLimits.maxChunkPayload + 1) == 2)
        expectThrows(
            { try noiseChunkCount(payloadBytes: MuseLimits.maxChunkPayload * MuseLimits.maxTotalChunks + 1) }
        ) { (error: FramingError) in
            if case .payloadTooLarge = error { return true }
            return false
        }

        let oversized = try encodeNoiseFrame(
            NoiseTransportFrame(
                chunkID: 1,
                chunkIndex: 0,
                totalChunks: 1,
                payload: Data(repeating: 1, count: MuseLimits.maxChunkPayload + 1)
            )
        )
        expectThrows({ try NoiseFrameDecoder().decode(oversized) }) { (error: FramingError) in
            if case .chunkPayloadTooLarge = error { return true }
            return false
        }

        let tooMany = try encodeNoiseFrame(
            NoiseTransportFrame(
                chunkID: 1,
                chunkIndex: 0,
                totalChunks: UInt32(MuseLimits.maxTotalChunks + 1),
                payload: Data([1])
            )
        )
        let poisoned = NoiseFrameDecoder()
        #expect(throws: FramingError.self) { try poisoned.decode(tooMany) }
        #expect(throws: FramingError.poisoned) { try poisoned.decode(tooMany) }

        #expect(throws: FramingError.assemblyByteBudgetExceeded) {
            try checkedAssemblyTotal(current: MuseLimits.maxAssemblyBytes, adding: 1)
        }
        #expect(try checkedAssemblyTotal(current: 10, adding: 5) == 15)
    }

    @Test func duplicateInconsistentPendingAndTTL() throws {
        let first = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 9, chunkIndex: 0, totalChunks: 2, payload: Data("a".utf8))
        )
        let duplicate = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 9, chunkIndex: 0, totalChunks: 2, payload: Data("b".utf8))
        )
        let duplicateDecoder = NoiseFrameDecoder()
        #expect(try duplicateDecoder.decode(first) == nil)
        expectThrows({ try duplicateDecoder.decode(duplicate) }) { (error: FramingError) in
            if case .duplicateChunk = error { return true }
            return false
        }

        let changed = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 9, chunkIndex: 1, totalChunks: 3, payload: Data("c".utf8))
        )
        let inconsistent = NoiseFrameDecoder()
        #expect(try inconsistent.decode(first) == nil)
        expectThrows({ try inconsistent.decode(changed) }) { (error: FramingError) in
            if case .inconsistentTotalChunks = error { return true }
            return false
        }

        let clock = MutableClock(date: Date(timeIntervalSince1970: 1_000))
        let ttl = NoiseFrameDecoder { clock.date }
        #expect(try ttl.decode(first) == nil)
        clock.date = clock.date.addingTimeInterval(MuseLimits.assemblyTTL + 1)
        let again = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 9, chunkIndex: 0, totalChunks: 2, payload: Data("a".utf8))
        )
        let second = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 9, chunkIndex: 1, totalChunks: 2, payload: Data("z".utf8))
        )
        #expect(try ttl.decode(again) == nil)
        #expect(try ttl.decode(second) == Data("az".utf8))

        let pending = NoiseFrameDecoder()
        for id in 0..<MuseLimits.maxPendingAssemblies {
            let partial = try encodeNoiseFrame(
                NoiseTransportFrame(chunkID: Int64(id), chunkIndex: 0, totalChunks: 2, payload: Data([UInt8(id)]))
            )
            #expect(try pending.decode(partial) == nil)
        }
        let extra = try encodeNoiseFrame(
            NoiseTransportFrame(chunkID: 100, chunkIndex: 0, totalChunks: 2, payload: Data([1]))
        )
        #expect(throws: FramingError.tooManyPendingAssemblies) { try pending.decode(extra) }
    }

    @Test func linkControlFramingAndOutboundCap() throws {
        let payload = Data("hello".utf8)
        let framed = try encodeLinkControlPayload(payload)
        #expect([UInt8](framed.prefix(4)) == [5, 0, 0, 0])
        #expect(framed.dropFirst(4) == payload)

        let decoder = LinkControlDecoder()
        #expect(try decoder.feed(framed.prefix(3)) == [])
        let messages = try decoder.feed(framed.dropFirst(3))
        #expect(messages == [payload])

        let keepalive = encodeLinkControlKeepalive()
        #expect(keepalive == Data(count: 4))
        #expect(try LinkControlDecoder().feed(keepalive + framed) == [payload])

        let value = JSONValue.object([
            "method": .string("link.result"),
            "ok": .bool(true),
            "n": .int(1),
        ])
        let jsonFrame = try encodeLinkControlJSON(value)
        let decoded = try LinkControlDecoder().feed(jsonFrame)
        #expect(try JSONValue.parse(decoded[0]) == value)

        let limit = Data(repeating: 0x61, count: MuseLimits.linkControlMaxOutboundBytes)
        #expect(try encodeLinkControlPayload(limit).count == 4 + MuseLimits.linkControlMaxOutboundBytes)
        let over = Data(repeating: 0x61, count: MuseLimits.linkControlMaxOutboundBytes + 1)
        #expect(throws: LinkControlError.payloadTooLarge(MuseLimits.linkControlMaxOutboundBytes + 1)) {
            try encodeLinkControlPayload(over)
        }
    }
}

final class MutableClock: @unchecked Sendable {
    var date: Date
    init(date: Date) { self.date = date }
}
