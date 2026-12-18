import Foundation

public enum LinkControlError: Error, Equatable {
    /// JSON payload exceeds `MuseLimits.linkControlMaxOutboundBytes`. Nothing was framed.
    case payloadTooLarge(Int)
    case inboundMessageTooLarge(UInt32)
}

public func encodeUInt32LE(_ value: UInt32) -> Data {
    var little = value.littleEndian
    return withUnsafeBytes(of: &little) { Data($0) }
}

public func decodeUInt32LE(_ data: Data) -> UInt32 {
    data.prefix(4).withUnsafeBytes { raw in
        UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self))
    }
}

/// Length-prefixed `/link-control` payload. Rejects anything over 256 KiB before framing.
public func encodeLinkControlPayload(_ payload: Data) throws -> Data {
    if payload.count > MuseLimits.linkControlMaxOutboundBytes {
        throw LinkControlError.payloadTooLarge(payload.count)
    }
    var framed = Data(capacity: 4 + payload.count)
    framed.append(encodeUInt32LE(UInt32(payload.count)))
    framed.append(payload)
    return framed
}

public func encodeLinkControlJSON(_ value: JSONValue) throws -> Data {
    try encodeLinkControlPayload(try value.jsonData())
}

/// Replaces a `link.result` that would not frame. The replacement is a short structured error.
public func boundedLinkResult(_ message: [String: JSONValue]) -> [String: JSONValue] {
    if let data = try? JSONValue.object(message).jsonData(), data.count <= MuseLimits.linkControlMaxOutboundBytes {
        return message
    }
    return [
        "method": .string("link.result"),
        "id": message["id"] ?? .string(""),
        "ok": .bool(false),
        "error": .string("result exceeds 256 KiB outbound cap"),
    ]
}

/// A keepalive is a frame whose length prefix is zero.
public func encodeLinkControlKeepalive() -> Data {
    Data(count: 4)
}

public final class LinkControlDecoder {
    private var buffer = Data()

    public init() {}

    /// Returns complete JSON payloads. Keepalives (length 0) are consumed and not returned.
    public func feed(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var messages: [Data] = []
        while buffer.count >= 4 {
            let length = decodeUInt32LE(buffer)
            if length > UInt32(MuseLimits.linkControlMaxInboundBytes) {
                throw LinkControlError.inboundMessageTooLarge(length)
            }
            let total = 4 + Int(length)
            guard buffer.count >= total else { break }
            let payload = buffer.subdata(in: 4..<total)
            buffer.removeSubrange(0..<total)
            if payload.isEmpty { continue }
            messages.append(payload)
        }
        return messages
    }
}
