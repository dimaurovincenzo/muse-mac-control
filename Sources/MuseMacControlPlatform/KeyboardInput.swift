import CoreGraphics
import Foundation

public enum UnicodeChunker {
    /// Splits on extended grapheme clusters and never breaks a UTF-16 surrogate pair.
    /// ponytail: 16 UTF-16 units per event. Raise the cap if a target accepts longer strings.
    public static func chunks(_ text: String, maxUTF16Units: Int = 16) -> [String] {
        let limit = max(1, maxUTF16Units)
        var chunks: [String] = []
        var current = ""
        var units = 0
        for character in text {
            let piece = String(character)
            let pieceUnits = piece.utf16.count
            if units > 0, units + pieceUnits > limit {
                chunks.append(current)
                current = ""
                units = 0
            }
            current.append(piece)
            units += pieceUnits
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}

public struct KeyboardRequest: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable {
        case typeText
        case keyPress
        case shortcut
    }

    public var action: Action
    public var text: String?
    public var key: String?
    public var modifiers: CGEventFlags
    public var delayMS: Int

    public init(
        action: Action,
        text: String? = nil,
        key: String? = nil,
        modifiers: CGEventFlags = [],
        delayMS: Int = 10
    ) {
        self.action = action
        self.text = text
        self.key = key
        self.modifiers = modifiers
        self.delayMS = delayMS
    }
}

public struct KeyPlan: Sendable, Equatable {
    public var method: String
    public var keyCode: UInt16?
    public var flags: CGEventFlags
    public var chunks: [String]

    public init(method: String, keyCode: UInt16?, flags: CGEventFlags, chunks: [String]) {
        self.method = method
        self.keyCode = keyCode
        self.flags = flags
        self.chunks = chunks
    }
}

public enum KeyboardInput {
    public static func plan(_ request: KeyboardRequest, layoutData: Data?) throws -> KeyPlan {
        switch request.action {
        case .typeText:
            let text = request.text ?? ""
            guard !text.isEmpty else {
                throw PlatformError.invalidParams("text is required")
            }
            return KeyPlan(
                method: KeyResolutionMethod.unicode,
                keyCode: nil,
                flags: request.modifiers,
                chunks: text.map(String.init)
            )
        case .keyPress, .shortcut:
            if request.action == .shortcut, request.modifiers.isEmpty {
                throw PlatformError.invalidParams("modifiers is required")
            }
            guard let key = request.key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PlatformError.invalidParams("key is required")
            }
            guard let resolved = KeyCodeMap.resolve(key: key, modifiers: request.modifiers, layoutData: layoutData) else {
                throw PlatformError.invalidParams("unknown key \(key)")
            }
            return KeyPlan(
                method: resolved.method,
                keyCode: resolved.keyCode,
                flags: resolved.flags,
                chunks: []
            )
        }
    }

    /// Builds events. Does not post them.
    public static func makeEvents(_ plan: KeyPlan) -> [CGEvent] {
        if plan.method == KeyResolutionMethod.unicode {
            return plan.chunks.flatMap { chunk -> [CGEvent] in
                if chunk == "\n" || chunk == "\r" || chunk == "\r\n" {
                    return keyEvents(keyCode: 36, flags: plan.flags)
                }
                if chunk == "\t" {
                    return keyEvents(keyCode: 48, flags: plan.flags)
                }
                return textEvents(chunk, flags: plan.flags)
            }
        }
        guard let keyCode = plan.keyCode else { return [] }
        return keyEvents(keyCode: keyCode, flags: plan.flags)
    }

    public static func post(_ events: [CGEvent]) {
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }

    public static func unicodeString(of event: CGEvent) -> String {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 64)
        event.keyboardGetUnicodeString(
            maxStringLength: buffer.count,
            actualStringLength: &length,
            unicodeString: &buffer
        )
        guard length > 0 else { return "" }
        return String(utf16CodeUnits: buffer, count: length)
    }
}

private func keyEvents(keyCode: UInt16, flags: CGEventFlags) -> [CGEvent] {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
        return []
    }
    down.flags = flags
    up.flags = flags
    return [down, up]
}

private func textEvents(_ text: String, flags: CGEventFlags) -> [CGEvent] {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
        return []
    }
    setUnicode(text, on: down)
    setUnicode(text, on: up)
    down.flags = flags
    up.flags = flags
    return [down, up]
}

private func setUnicode(_ text: String, on event: CGEvent) {
    let units = Array(text.utf16)
    guard !units.isEmpty else { return }
    units.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return }
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: base)
    }
}
