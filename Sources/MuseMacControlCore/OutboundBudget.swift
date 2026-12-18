import Foundation
import MuseProtocol

struct ChunkFit: Sendable {
    var result: CommandResult
    var consumed: Int
    var base64: Bool
}

enum OutboundBudget {
    static let probeID = "00000000-0000-0000-0000-000000000000"

    static func linkResultSize(_ result: CommandResult, id: String = probeID) -> Int? {
        var message = result.jsonObject()
        message["method"] = .string("link.result")
        message["id"] = .string(id)
        return try? JSONValue.object(message).jsonData().count
    }

    static func fits(_ result: CommandResult, budget: Int = MuseLimits.outboundSafeBudget) -> Bool {
        guard let size = linkResultSize(result) else { return false }
        return size <= budget
    }

    static func enforce(_ result: CommandResult) -> CommandResult {
        guard let size = linkResultSize(result), size <= MuseLimits.linkControlMaxOutboundBytes else {
            return .failure("result exceeds 256 KiB outbound cap")
        }
        return result
    }

    /// Picks text or base64, then the longest prefix that stays inside `budget`.
    /// Text is kept when the whole buffer fits as text. Base64 is used when it carries more bytes.
    /// ponytail: each probe re-serializes JSON, O(n log n) on a <=96 KiB chunk. Upgrade path: estimate escaped size.
    static func fitDataField(
        bytes: Data,
        budget: Int = MuseLimits.outboundSafeBudget,
        make: (Data, Bool) -> CommandResult
    ) -> ChunkFit {
        let raw = [UInt8](bytes)
        let textBest = maxFitting(raw, base64: false, budget: budget, make: make)
        let base64Best = maxFitting(raw, base64: true, budget: budget, make: make)
        let useBase64: Bool
        let consumed: Int
        if textBest == raw.count && textBest > 0 {
            useBase64 = false
            consumed = textBest
        } else if base64Best > textBest {
            useBase64 = true
            consumed = base64Best
        } else if textBest > 0 {
            useBase64 = false
            consumed = textBest
        } else if base64Best > 0 {
            useBase64 = true
            consumed = base64Best
        } else {
            return ChunkFit(result: make(Data(), false), consumed: 0, base64: false)
        }
        let prefix = Data(raw.prefix(consumed))
        return ChunkFit(result: make(prefix, useBase64), consumed: consumed, base64: useBase64)
    }

    private static func maxFitting(
        _ bytes: [UInt8],
        base64: Bool,
        budget: Int,
        make: (Data, Bool) -> CommandResult
    ) -> Int {
        var low = 0
        var high = bytes.count
        var best = 0
        while low <= high {
            let mid = low + (high - low) / 2
            let cut = base64 ? mid : utf8Cut(bytes, mid)
            if cut > 0 && fits(make(Data(bytes.prefix(cut)), base64), budget: budget) {
                best = cut
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best
    }
}

private func utf8Cut(_ bytes: [UInt8], _ limit: Int) -> Int {
    let limit = min(max(limit, 0), bytes.count)
    var index = 0
    var end = 0
    while index < limit {
        let length = utf8Length(bytes[index])
        if length == 0 || index + length > limit { break }
        index += length
        end = index
    }
    return end
}

private func utf8Length(_ byte: UInt8) -> Int {
    if byte & 0x80 == 0 { return 1 }
    if byte & 0xE0 == 0xC0 { return 2 }
    if byte & 0xF0 == 0xE0 { return 3 }
    if byte & 0xF8 == 0xF0 { return 4 }
    return 0
}
