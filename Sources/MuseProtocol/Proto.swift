import Foundation

public enum ProtoError: Error, Equatable {
    case truncated
    case malformedVarint
    case invalidFieldNumber
    case invalidWireType
    case wrongWireType(String)
    case invalidUTF8
    case outOfRange(String)
    case unknownEnum(String)
    case badFrame(String)
}

private let maxFieldNumber = (1 << 29) - 1
private let firstReservedField = 19000
private let lastReservedField = 19999

private func validFieldNumber(_ field: Int) -> Bool {
    field != 0 && field <= maxFieldNumber && !(firstReservedField...lastReservedField).contains(field)
}

func encodeVarint(_ value: UInt64) -> Data {
    var out = Data()
    var remaining = value
    while true {
        var byte = UInt8(remaining & 0x7F)
        remaining >>= 7
        if remaining != 0 {
            byte |= 0x80
            out.append(byte)
        } else {
            out.append(byte)
            return out
        }
    }
}

private func encodeKey(field: Int, wire: Int) throws -> Data {
    guard validFieldNumber(field) else { throw ProtoError.invalidFieldNumber }
    guard wire == 0 || wire == 1 || wire == 2 || wire == 5 else { throw ProtoError.invalidWireType }
    return encodeVarint(UInt64((field << 3) | wire))
}

private func varintField(_ field: Int, _ value: UInt64) throws -> Data {
    try encodeKey(field: field, wire: 0) + encodeVarint(value)
}

private func delimitedField(_ field: Int, _ payload: Data) throws -> Data {
    try encodeKey(field: field, wire: 2) + encodeVarint(UInt64(payload.count)) + payload
}

private func uint32Field(_ field: Int, _ value: UInt32) throws -> Data {
    try varintField(field, UInt64(value))
}

private func int64Field(_ field: Int, _ value: Int64) throws -> Data {
    try varintField(field, UInt64(bitPattern: value))
}

private func int32Field(_ field: Int, _ value: Int32) throws -> Data {
    try varintField(field, UInt64(bitPattern: Int64(value)))
}

private func boolField(_ field: Int, _ value: Bool) throws -> Data {
    try varintField(field, value ? 1 : 0)
}

private func stringField(_ field: Int, _ value: String) throws -> Data {
    try delimitedField(field, Data(value.utf8))
}

private func bytesField(_ field: Int, _ value: Data) throws -> Data {
    try delimitedField(field, value)
}

private struct ProtoCursor {
    let data: Data
    var offset = 0

    var finished: Bool { offset >= data.count }

    mutating func readVarint() throws -> UInt64 {
        var value: UInt64 = 0
        var shift = 0
        for index in 0..<10 {
            guard offset < data.count else { throw ProtoError.truncated }
            let byte = data[offset]
            offset += 1
            if index == 9 && (byte & 0xFE) != 0 { throw ProtoError.malformedVarint }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        throw ProtoError.malformedVarint
    }

    mutating func readKey() throws -> (field: Int, wire: Int) {
        let key = try readVarint()
        let field = Int(key >> 3)
        let wire = Int(key & 0x07)
        guard validFieldNumber(field) else { throw ProtoError.invalidFieldNumber }
        guard wire == 0 || wire == 1 || wire == 2 || wire == 5 else { throw ProtoError.invalidWireType }
        return (field, wire)
    }

    mutating func readDelimited() throws -> Data {
        let length = try readVarint()
        guard length <= UInt64(data.count - offset) else { throw ProtoError.truncated }
        let count = Int(length)
        let end = offset + count
        let payload = data.subdata(in: offset..<end)
        offset = end
        return payload
    }

    mutating func skip(_ wire: Int) throws {
        switch wire {
        case 0:
            _ = try readVarint()
        case 1:
            guard offset + 8 <= data.count else { throw ProtoError.truncated }
            offset += 8
        case 2:
            _ = try readDelimited()
        case 5:
            guard offset + 4 <= data.count else { throw ProtoError.truncated }
            offset += 4
        default:
            throw ProtoError.invalidWireType
        }
    }
}

private func decodeInt64(_ value: UInt64) -> Int64 {
    Int64(bitPattern: value)
}

private func decodeInt32(_ value: UInt64) throws -> Int32 {
    let signed = Int64(bitPattern: value)
    guard signed >= Int64(Int32.min), signed <= Int64(Int32.max) else {
        throw ProtoError.outOfRange("int32")
    }
    return Int32(signed)
}

private func decodeUInt32(_ value: UInt64) throws -> UInt32 {
    guard value <= UInt64(UInt32.max) else { throw ProtoError.outOfRange("uint32") }
    return UInt32(value)
}

private func decodeString(_ data: Data) throws -> String {
    guard let text = String(data: data, encoding: .utf8) else { throw ProtoError.invalidUTF8 }
    return text
}

public struct NoiseTransportFrame: Equatable, Sendable {
    public var chunkID: Int64
    public var chunkIndex: UInt32
    public var totalChunks: UInt32
    public var payload: Data

    public init(chunkID: Int64 = 0, chunkIndex: UInt32 = 0, totalChunks: UInt32 = 1, payload: Data = Data()) {
        self.chunkID = chunkID
        self.chunkIndex = chunkIndex
        self.totalChunks = totalChunks
        self.payload = payload
    }
}

public func encodeNoiseFrame(_ frame: NoiseTransportFrame) throws -> Data {
    var out = Data()
    if frame.chunkID != 0 { out.append(try int64Field(1, frame.chunkID)) }
    if frame.chunkIndex != 0 { out.append(try uint32Field(2, frame.chunkIndex)) }
    if frame.totalChunks != 0 { out.append(try uint32Field(3, frame.totalChunks)) }
    if !frame.payload.isEmpty { out.append(try bytesField(4, frame.payload)) }
    return out
}

public func decodeNoiseFrame(_ data: Data) throws -> NoiseTransportFrame {
    var cursor = ProtoCursor(data: data)
    var chunkID: Int64 = 0
    var chunkIndex: UInt32 = 0
    var totalChunks: UInt32 = 1
    var payload = Data()
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 0 else { throw ProtoError.wrongWireType("NoiseTransportFrame.chunk_id") }
            chunkID = decodeInt64(try cursor.readVarint())
        case 2:
            guard wire == 0 else { throw ProtoError.wrongWireType("NoiseTransportFrame.chunk_index") }
            chunkIndex = try decodeUInt32(try cursor.readVarint())
        case 3:
            guard wire == 0 else { throw ProtoError.wrongWireType("NoiseTransportFrame.total_chunks") }
            totalChunks = try decodeUInt32(try cursor.readVarint())
        case 4:
            guard wire == 2 else { throw ProtoError.wrongWireType("NoiseTransportFrame.payload") }
            payload = try cursor.readDelimited()
        default:
            try cursor.skip(wire)
        }
    }
    return NoiseTransportFrame(
        chunkID: chunkID,
        chunkIndex: chunkIndex,
        totalChunks: totalChunks,
        payload: payload
    )
}

public struct Header: Equatable, Sendable {
    public var key: String
    public var value: String

    public init(key: String = "", value: String = "") {
        self.key = key
        self.value = value
    }
}

public struct ApplicationRequest: Equatable, Sendable {
    public var verb: String
    public var path: String
    public var headers: [Header]
    public var body: Data
    public var endBody: Bool

    public init(verb: String = "", path: String = "", headers: [Header] = [], body: Data = Data(), endBody: Bool = false) {
        self.verb = verb
        self.path = path
        self.headers = headers
        self.body = body
        self.endBody = endBody
    }
}

public struct ApplicationResponse: Equatable, Sendable {
    public var status: Int32
    public var headers: [Header]
    public var body: Data
    public var endBody: Bool

    public init(status: Int32 = 0, headers: [Header] = [], body: Data = Data(), endBody: Bool = false) {
        self.status = status
        self.headers = headers
        self.body = body
        self.endBody = endBody
    }
}

public struct BodyChunk: Equatable, Sendable {
    public var data: Data
    public var endBody: Bool

    public init(data: Data = Data(), endBody: Bool = false) {
        self.data = data
        self.endBody = endBody
    }
}

public enum ResetCode: Int32, Equatable, Sendable {
    case unspecified = 0
    case cancelled = 1
    case timeout = 2
    case protocolError = 3
    case refusedStream = 4
    case internalError = 5
    case serviceUnavailable = 6
}

public struct Reset: Equatable, Sendable {
    public var code: ResetCode
    public var reason: String

    public init(code: ResetCode = .unspecified, reason: String = "") {
        self.code = code
        self.reason = reason
    }
}

public enum ServiceFrameKind: Equatable, Sendable {
    case request(ApplicationRequest)
    case response(ApplicationResponse)
    case bodyChunk(BodyChunk)
    case reset(Reset)
}

public struct ServiceFrame: Equatable, Sendable {
    public var streamID: Int64
    public var kind: ServiceFrameKind?

    public init(streamID: Int64 = 0, kind: ServiceFrameKind? = nil) {
        self.streamID = streamID
        self.kind = kind
    }

    public static func request(_ streamID: Int64, _ request: ApplicationRequest) -> ServiceFrame {
        ServiceFrame(streamID: streamID, kind: .request(request))
    }

    public static func response(_ streamID: Int64, _ response: ApplicationResponse) -> ServiceFrame {
        ServiceFrame(streamID: streamID, kind: .response(response))
    }

    public static func bodyChunk(_ streamID: Int64, _ chunk: BodyChunk) -> ServiceFrame {
        ServiceFrame(streamID: streamID, kind: .bodyChunk(chunk))
    }

    public static func reset(_ streamID: Int64, _ reset: Reset) -> ServiceFrame {
        ServiceFrame(streamID: streamID, kind: .reset(reset))
    }
}

public enum ServiceType: Int, Equatable, Sendable {
    case daemon = 0
    case sentinel = 1
    case vault = 2
    case authd = 3
}

public struct ServiceRequest: Equatable, Sendable {
    public var service: ServiceType
    public var payload: Data

    public init(service: ServiceType = .daemon, payload: Data = Data()) {
        self.service = service
        self.payload = payload
    }
}

public struct ServiceResponse: Equatable, Sendable {
    public var payload: Data

    public init(payload: Data = Data()) {
        self.payload = payload
    }
}

private func encodeHeader(_ header: Header) throws -> Data {
    var out = Data()
    if !header.key.isEmpty { out.append(try stringField(1, header.key)) }
    if !header.value.isEmpty { out.append(try stringField(2, header.value)) }
    return out
}

private func decodeHeader(_ data: Data) throws -> Header {
    var cursor = ProtoCursor(data: data)
    var key = ""
    var value = ""
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 2 else { throw ProtoError.wrongWireType("Header.key") }
            key = try decodeString(try cursor.readDelimited())
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("Header.value") }
            value = try decodeString(try cursor.readDelimited())
        default:
            try cursor.skip(wire)
        }
    }
    return Header(key: key, value: value)
}

public func encodeApplicationRequest(_ request: ApplicationRequest) throws -> Data {
    var out = Data()
    if !request.verb.isEmpty { out.append(try stringField(1, request.verb)) }
    if !request.path.isEmpty { out.append(try stringField(2, request.path)) }
    for header in request.headers {
        out.append(try delimitedField(3, try encodeHeader(header)))
    }
    if !request.body.isEmpty { out.append(try bytesField(4, request.body)) }
    if request.endBody { out.append(try boolField(5, true)) }
    return out
}

public func decodeApplicationRequest(_ data: Data) throws -> ApplicationRequest {
    var cursor = ProtoCursor(data: data)
    var verb = ""
    var path = ""
    var headers: [Header] = []
    var body = Data()
    var endBody = false
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationRequest.verb") }
            verb = try decodeString(try cursor.readDelimited())
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationRequest.path") }
            path = try decodeString(try cursor.readDelimited())
        case 3:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationRequest.headers") }
            headers.append(try decodeHeader(try cursor.readDelimited()))
        case 4:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationRequest.body") }
            body = try cursor.readDelimited()
        case 5:
            guard wire == 0 else { throw ProtoError.wrongWireType("ApplicationRequest.end_body") }
            endBody = try cursor.readVarint() != 0
        default:
            try cursor.skip(wire)
        }
    }
    return ApplicationRequest(verb: verb, path: path, headers: headers, body: body, endBody: endBody)
}

public func encodeApplicationResponse(_ response: ApplicationResponse) throws -> Data {
    var out = Data()
    if response.status != 0 { out.append(try int32Field(1, response.status)) }
    for header in response.headers {
        out.append(try delimitedField(2, try encodeHeader(header)))
    }
    if !response.body.isEmpty { out.append(try bytesField(3, response.body)) }
    if response.endBody { out.append(try boolField(4, true)) }
    return out
}

public func decodeApplicationResponse(_ data: Data) throws -> ApplicationResponse {
    var cursor = ProtoCursor(data: data)
    var status: Int32 = 0
    var headers: [Header] = []
    var body = Data()
    var endBody = false
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 0 else { throw ProtoError.wrongWireType("ApplicationResponse.status") }
            status = try decodeInt32(try cursor.readVarint())
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationResponse.headers") }
            headers.append(try decodeHeader(try cursor.readDelimited()))
        case 3:
            guard wire == 2 else { throw ProtoError.wrongWireType("ApplicationResponse.body") }
            body = try cursor.readDelimited()
        case 4:
            guard wire == 0 else { throw ProtoError.wrongWireType("ApplicationResponse.end_body") }
            endBody = try cursor.readVarint() != 0
        default:
            try cursor.skip(wire)
        }
    }
    return ApplicationResponse(status: status, headers: headers, body: body, endBody: endBody)
}

public func encodeBodyChunk(_ chunk: BodyChunk) throws -> Data {
    var out = Data()
    if !chunk.data.isEmpty { out.append(try bytesField(1, chunk.data)) }
    if chunk.endBody { out.append(try boolField(2, true)) }
    return out
}

public func decodeBodyChunk(_ data: Data) throws -> BodyChunk {
    var cursor = ProtoCursor(data: data)
    var payload = Data()
    var endBody = false
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 2 else { throw ProtoError.wrongWireType("BodyChunk.data") }
            payload = try cursor.readDelimited()
        case 2:
            guard wire == 0 else { throw ProtoError.wrongWireType("BodyChunk.end_body") }
            endBody = try cursor.readVarint() != 0
        default:
            try cursor.skip(wire)
        }
    }
    return BodyChunk(data: payload, endBody: endBody)
}

public func encodeReset(_ reset: Reset) throws -> Data {
    var out = Data()
    if reset.code != .unspecified { out.append(try int32Field(1, reset.code.rawValue)) }
    if !reset.reason.isEmpty { out.append(try stringField(2, reset.reason)) }
    return out
}

public func decodeReset(_ data: Data) throws -> Reset {
    var cursor = ProtoCursor(data: data)
    var code = ResetCode.unspecified
    var reason = ""
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 0 else { throw ProtoError.wrongWireType("Reset.code") }
            let raw = try decodeInt32(try cursor.readVarint())
            guard let parsed = ResetCode(rawValue: raw) else { throw ProtoError.unknownEnum("reset code") }
            code = parsed
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("Reset.reason") }
            reason = try decodeString(try cursor.readDelimited())
        default:
            try cursor.skip(wire)
        }
    }
    return Reset(code: code, reason: reason)
}

public func encodeServiceFrame(_ frame: ServiceFrame) throws -> Data {
    var out = Data()
    if frame.streamID != 0 { out.append(try int64Field(1, frame.streamID)) }
    switch frame.kind {
    case nil:
        return out
    case .request(let request):
        out.append(try delimitedField(2, try encodeApplicationRequest(request)))
    case .response(let response):
        out.append(try delimitedField(3, try encodeApplicationResponse(response)))
    case .bodyChunk(let chunk):
        out.append(try delimitedField(4, try encodeBodyChunk(chunk)))
    case .reset(let reset):
        out.append(try delimitedField(5, try encodeReset(reset)))
    }
    return out
}

public func decodeServiceFrame(_ data: Data) throws -> ServiceFrame {
    var cursor = ProtoCursor(data: data)
    var streamID: Int64 = 0
    var kind: ServiceFrameKind?
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 0 else { throw ProtoError.wrongWireType("ServiceFrame.stream_id") }
            streamID = decodeInt64(try cursor.readVarint())
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceFrame.request") }
            kind = .request(try decodeApplicationRequest(try cursor.readDelimited()))
        case 3:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceFrame.response") }
            kind = .response(try decodeApplicationResponse(try cursor.readDelimited()))
        case 4:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceFrame.body_chunk") }
            kind = .bodyChunk(try decodeBodyChunk(try cursor.readDelimited()))
        case 5:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceFrame.reset") }
            kind = .reset(try decodeReset(try cursor.readDelimited()))
        default:
            try cursor.skip(wire)
        }
    }
    return ServiceFrame(streamID: streamID, kind: kind)
}

public func encodeServiceRequest(_ request: ServiceRequest) throws -> Data {
    var out = Data()
    if request.service != .daemon { out.append(try varintField(1, UInt64(request.service.rawValue))) }
    if !request.payload.isEmpty { out.append(try bytesField(2, request.payload)) }
    return out
}

public func decodeServiceRequest(_ data: Data) throws -> ServiceRequest {
    var cursor = ProtoCursor(data: data)
    var service = ServiceType.daemon
    var payload = Data()
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 0 else { throw ProtoError.wrongWireType("ServiceRequest.service") }
            let raw = try cursor.readVarint()
            guard raw <= UInt64(Int.max), let parsed = ServiceType(rawValue: Int(raw)) else {
                throw ProtoError.unknownEnum("service type")
            }
            service = parsed
        case 2:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceRequest.payload") }
            payload = try cursor.readDelimited()
        default:
            try cursor.skip(wire)
        }
    }
    return ServiceRequest(service: service, payload: payload)
}

public func encodeServiceResponse(_ response: ServiceResponse) throws -> Data {
    guard !response.payload.isEmpty else { return Data() }
    return try bytesField(1, response.payload)
}

public func decodeServiceResponse(_ data: Data) throws -> ServiceResponse {
    var cursor = ProtoCursor(data: data)
    var payload = Data()
    while !cursor.finished {
        let (field, wire) = try cursor.readKey()
        switch field {
        case 1:
            guard wire == 2 else { throw ProtoError.wrongWireType("ServiceResponse.payload") }
            payload = try cursor.readDelimited()
        default:
            try cursor.skip(wire)
        }
    }
    return ServiceResponse(payload: payload)
}
