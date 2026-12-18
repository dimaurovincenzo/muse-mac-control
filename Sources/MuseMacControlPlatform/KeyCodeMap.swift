import Carbon.HIToolbox
import CoreGraphics
import Foundation

public struct ResolvedKey: Sendable, Equatable {
    public var keyCode: UInt16
    public var flags: CGEventFlags
    public var layoutModifierBits: UInt32
    public var method: String

    public init(keyCode: UInt16, flags: CGEventFlags, layoutModifierBits: UInt32, method: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.layoutModifierBits = layoutModifierBits
        self.method = method
    }
}

public enum KeyResolutionMethod {
    public static let layout = "layout"
    public static let usANSIFallback = "us_ansi_fallback"
    public static let specialKey = "special_key"
    public static let unicode = "unicode"
}

public enum ModifierSet {
    public static func parse(_ names: [String]) throws -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in names {
            switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cmd", "command":
                flags.insert(.maskCommand)
            case "ctrl", "control":
                flags.insert(.maskControl)
            case "opt", "alt", "option":
                flags.insert(.maskAlternate)
            case "shift":
                flags.insert(.maskShift)
            case "fn":
                flags.insert(.maskSecondaryFn)
            default:
                throw PlatformError.invalidParams("unknown modifier \(name)")
            }
        }
        return flags
    }

    public static func names(_ flags: CGEventFlags) -> [String] {
        var names: [String] = []
        if flags.contains(.maskCommand) { names.append("command") }
        if flags.contains(.maskControl) { names.append("control") }
        if flags.contains(.maskAlternate) { names.append("option") }
        if flags.contains(.maskShift) { names.append("shift") }
        if flags.contains(.maskSecondaryFn) { names.append("fn") }
        return names
    }
}

public enum KeyboardLayout {
    public static func currentLayoutData() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return nil
        }
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        return Data(referencing: data)
    }

    public static func translate(keyCode: UInt16, modifierBits: UInt32, layout: Data) -> String? {
        layout.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            let ptr = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(
                ptr,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                modifierBits,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: Int(length))
        }
    }
}

public enum KeyCodeMap {
    /// `layoutData` nil uses the US ANSI table. A present layout that lacks the character does not fall back.
    public static func resolve(key: String, modifiers: CGEventFlags, layoutData: Data?) -> ResolvedKey? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let keyCode = specialKeyCodes[trimmed.lowercased()] {
            return ResolvedKey(
                keyCode: keyCode,
                flags: modifiers,
                layoutModifierBits: 0,
                method: KeyResolutionMethod.specialKey
            )
        }
        guard trimmed.count == 1, let character = trimmed.first else { return nil }
        if let data = layoutData, let hit = layoutHit(for: character, layout: data) {
            var flags = modifiers
            flags.formUnion(hit.flags)
            return ResolvedKey(
                keyCode: hit.keyCode,
                flags: flags,
                layoutModifierBits: hit.bits,
                method: KeyResolutionMethod.layout
            )
        }
        if layoutData != nil {
            return nil
        }
        guard let hit = usANSIHit(for: character) else { return nil }
        var flags = modifiers
        flags.formUnion(hit.flags)
        return ResolvedKey(
            keyCode: hit.keyCode,
            flags: flags,
            layoutModifierBits: hit.bits,
            method: KeyResolutionMethod.usANSIFallback
        )
    }
}

private struct KeyHit {
    var keyCode: UInt16
    var flags: CGEventFlags
    var bits: UInt32
}

private let specialKeyCodes: [String: UInt16] = [
    "return": UInt16(kVK_Return),
    "enter": UInt16(kVK_Return),
    "tab": UInt16(kVK_Tab),
    "space": UInt16(kVK_Space),
    "spacebar": UInt16(kVK_Space),
    "delete": UInt16(kVK_Delete),
    "backspace": UInt16(kVK_Delete),
    "escape": UInt16(kVK_Escape),
    "esc": UInt16(kVK_Escape),
    "forward_delete": UInt16(kVK_ForwardDelete),
    "forwarddelete": UInt16(kVK_ForwardDelete),
    "del": UInt16(kVK_ForwardDelete),
    "home": UInt16(kVK_Home),
    "end": UInt16(kVK_End),
    "page_up": UInt16(kVK_PageUp),
    "pageup": UInt16(kVK_PageUp),
    "pgup": UInt16(kVK_PageUp),
    "page_down": UInt16(kVK_PageDown),
    "pagedown": UInt16(kVK_PageDown),
    "pgdn": UInt16(kVK_PageDown),
    "pgdown": UInt16(kVK_PageDown),
    "up": UInt16(kVK_UpArrow),
    "arrow_up": UInt16(kVK_UpArrow),
    "up_arrow": UInt16(kVK_UpArrow),
    "down": UInt16(kVK_DownArrow),
    "arrow_down": UInt16(kVK_DownArrow),
    "down_arrow": UInt16(kVK_DownArrow),
    "left": UInt16(kVK_LeftArrow),
    "arrow_left": UInt16(kVK_LeftArrow),
    "left_arrow": UInt16(kVK_LeftArrow),
    "right": UInt16(kVK_RightArrow),
    "arrow_right": UInt16(kVK_RightArrow),
    "right_arrow": UInt16(kVK_RightArrow),
    "f1": UInt16(kVK_F1),
    "f2": UInt16(kVK_F2),
    "f3": UInt16(kVK_F3),
    "f4": UInt16(kVK_F4),
    "f5": UInt16(kVK_F5),
    "f6": UInt16(kVK_F6),
    "f7": UInt16(kVK_F7),
    "f8": UInt16(kVK_F8),
    "f9": UInt16(kVK_F9),
    "f10": UInt16(kVK_F10),
    "f11": UInt16(kVK_F11),
    "f12": UInt16(kVK_F12),
    "fn": UInt16(kVK_Function),
]

private let layoutModifierStates: [(UInt32, CGEventFlags)] = [
    (0, []),
    (UInt32(shiftKey >> 8), .maskShift),
    (UInt32(optionKey >> 8), .maskAlternate),
    (UInt32((shiftKey | optionKey) >> 8), [.maskShift, .maskAlternate]),
]

private func layoutHit(for character: Character, layout: Data) -> KeyHit? {
    let expected = String(character)
    for keyCode: UInt16 in 0..<128 {
        for state in layoutModifierStates {
            guard let produced = KeyboardLayout.translate(
                keyCode: keyCode,
                modifierBits: state.0,
                layout: layout
            ), produced == expected else {
                continue
            }
            return KeyHit(keyCode: keyCode, flags: state.1, bits: state.0)
        }
    }
    return nil
}

private func usANSIHit(for character: Character) -> KeyHit? {
    if let keyCode = usANSIUnshifted[character] {
        return KeyHit(keyCode: keyCode, flags: [], bits: 0)
    }
    if let keyCode = usANSIShifted[character] {
        return KeyHit(keyCode: keyCode, flags: .maskShift, bits: UInt32(shiftKey >> 8))
    }
    return nil
}

private let usANSIUnshifted: [Character: UInt16] = {
    var map: [Character: UInt16] = [:]
    let letters: [(Character, Int)] = [
        ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D),
        ("e", kVK_ANSI_E), ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H),
        ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L),
        ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P),
        ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
        ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X),
        ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
    ]
    for (character, code) in letters {
        map[character] = UInt16(code)
    }
    let symbols: [(Character, Int)] = [
        ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
        ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7),
        ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
        ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal), ("[", kVK_ANSI_LeftBracket),
        ("]", kVK_ANSI_RightBracket), ("\\", kVK_ANSI_Backslash), (";", kVK_ANSI_Semicolon),
        ("'", kVK_ANSI_Quote), (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period),
        ("/", kVK_ANSI_Slash), ("`", kVK_ANSI_Grave), (" ", kVK_Space),
    ]
    for (character, code) in symbols {
        map[character] = UInt16(code)
    }
    return map
}()

private let usANSIShifted: [Character: UInt16] = {
    var map: [Character: UInt16] = [:]
    for (character, code) in usANSIUnshifted where character.isLetter {
        if let upper = character.uppercased().first {
            map[upper] = code
        }
    }
    let shifted: [(Character, Character)] = [
        ("!", "1"), ("@", "2"), ("#", "3"), ("$", "4"), ("%", "5"),
        ("^", "6"), ("&", "7"), ("*", "8"), ("(", "9"), (")", "0"),
        ("_", "-"), ("+", "="), ("{", "["), ("}", "]"), ("|", "\\"),
        (":", ";"), ("\"", "'"), ("<", ","), (">", "."), ("?", "/"), ("~", "`"),
    ]
    for (produced, base) in shifted {
        if let code = usANSIUnshifted[base] {
            map[produced] = code
        }
    }
    return map
}()
