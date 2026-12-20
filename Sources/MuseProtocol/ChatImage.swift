import Foundation

public enum ChatImageError: Error, Equatable, Sendable {
    case unsupportedMIME
    case empty
    case tooLarge(Int)

    public var message: String {
        switch self {
        case .unsupportedMIME:
            return "images must be JPEG, PNG, GIF or WebP"
        case .empty:
            return "the image is empty"
        case .tooLarge(let bytes):
            return "the image is \(bytes) bytes; images must be 2 MiB or less"
        }
    }
}

public struct ChatSendResult: Sendable, Equatable {
    public var ok: Bool
    public var status: Int
    public var response: JSONValue

    public init(ok: Bool, status: Int, response: JSONValue) {
        self.ok = ok
        self.status = status
        self.response = response
    }
}

/// Matches upstream `check_image`: allowed MIME, non-empty, at most 2 MiB.
public func checkImage(_ imageBytes: Data, mimeType: String) throws {
    if !MuseLimits.imageMIMETypes.contains(mimeType) {
        throw ChatImageError.unsupportedMIME
    }
    if imageBytes.isEmpty {
        throw ChatImageError.empty
    }
    if imageBytes.count > MuseLimits.maxImageBytes {
        throw ChatImageError.tooLarge(imageBytes.count)
    }
}

/// JSON body for `POST /chat/stream` `send_image`. Empty/whitespace `message` omits the text item.
public func encodeSendImageBody(
    imageBytes: Data,
    mimeType: String,
    deviceID: String,
    message: String = "",
    filename: String? = nil,
    sessionID: String? = nil,
    outputModality: String = "text"
) throws -> Data {
    try checkImage(imageBytes, mimeType: mimeType)
    var image: [String: JSONValue] = [
        "type": .string("image"),
        "mime_type": .string(mimeType),
        "data_base64": .string(imageBytes.base64EncodedString()),
    ]
    if let filename, !filename.isEmpty {
        image["filename"] = .string(filename)
    }
    var items: [JSONValue] = []
    if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        items.append(.object([
            "type": .string("text"),
            "text": .string(message),
        ]))
    }
    items.append(.object(image))
    var body: [String: JSONValue] = [
        "message": .string(message),
        "output_modality": .string(outputModality),
        "device_id": .string(deviceID),
        "items": .array(items),
    ]
    if let sessionID, !sessionID.isEmpty {
        body["session_id"] = .string(sessionID)
    }
    return try JSONValue.object(body).jsonData()
}

/// JSON body for a text-only `POST /chat/stream` turn.
public func encodeSendChatBody(
    message: String,
    deviceID: String,
    sessionID: String? = nil,
    outputModality: String = "text"
) throws -> Data {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw ChatImageError.empty }
    var body: [String: JSONValue] = [
        "message": .string(text),
        "output_modality": .string(outputModality),
        "device_id": .string(deviceID),
        "items": .array([
            .object([
                "type": .string("text"),
                "text": .string(text),
            ]),
        ]),
    ]
    if let sessionID, !sessionID.isEmpty {
        body["session_id"] = .string(sessionID)
    }
    return try JSONValue.object(body).jsonData()
}

public func chatRequestHeaders() -> [Header] {
    [
        Header(key: "Content-Type", value: "application/json"),
        Header(key: "x-request-id", value: UUID().uuidString.lowercased()),
        Header(key: "x-app-id", value: MuseLimits.chatAppID),
    ]
}

func decodeChatResponse(_ data: Data) -> JSONValue {
    if data.isEmpty { return .null }
    if let parsed = try? JSONValue.parse(data) { return parsed }
    let text = String(decoding: data, as: UTF8.self)
    return .string(String(text.prefix(2000)))
}
