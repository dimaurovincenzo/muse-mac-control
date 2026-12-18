import CoreGraphics
import Foundation
import MuseProtocol

public enum AXUIAction: Equatable, Sendable {
    case press
    case raise
    case confirm
    case cancel
    case showMenu
    case focus
    case setValue(AXAttributeValue)
    case moveWindow(x: Double, y: Double)
    case resizeWindow(width: Double, height: Double)
    case perform(String)

    public var commandName: String {
        switch self {
        case .press: "press"
        case .raise: "raise"
        case .confirm: "confirm"
        case .cancel: "cancel"
        case .showMenu: "show_menu"
        case .focus: "focus"
        case .setValue: "set_value"
        case .moveWindow: "move_window"
        case .resizeWindow: "resize_window"
        case .perform: "perform"
        }
    }

    /// AX action name for the perform-style commands. Attribute writes return nil.
    public var systemAction: String? {
        switch self {
        case .press: "AXPress"
        case .raise: "AXRaise"
        case .confirm: "AXConfirm"
        case .cancel: "AXCancel"
        case .showMenu: "AXShowMenu"
        case .perform(let name): name
        case .focus, .setValue, .moveWindow, .resizeWindow: nil
        }
    }

    /// Attribute written by focus, set_value, move_window, and resize_window.
    public var systemAttribute: String? {
        switch self {
        case .focus: AXAttr.focused
        case .setValue: AXAttr.value
        case .moveWindow: AXAttr.position
        case .resizeWindow: AXAttr.size
        default: nil
        }
    }
}

public enum AXActionEngine {
    public static func perform(
        _ action: AXUIAction,
        on target: any AXNode,
        ref: String?
    ) throws -> [String: JSONValue] {
        switch action {
        case .press:
            try performNamed("AXPress", on: target)
        case .raise:
            try performNamed("AXRaise", on: target)
        case .confirm:
            try performNamed("AXConfirm", on: target)
        case .cancel:
            try performNamed("AXCancel", on: target)
        case .showMenu:
            try performNamed("AXShowMenu", on: target)
        case .perform(let name):
            try performNamed(name, on: target)
        case .focus:
            guard target.axIsAttributeSettable(AXAttr.focused) else {
                throw PlatformError.attributeUnsupported(AXAttr.focused)
            }
            try target.axSetAttribute(AXAttr.focused, value: .bool(true))
            if let window = target.axWindow(), window.axActions().contains("AXRaise") {
                try? window.axPerform("AXRaise")
            }
        case .setValue(let value):
            guard target.axIsAttributeSettable(AXAttr.value) else {
                throw PlatformError.attributeUnsupported(AXAttr.value)
            }
            try target.axSetAttribute(AXAttr.value, value: value)
        case .moveWindow(let x, let y):
            let window = try window(of: target)
            guard window.axIsAttributeSettable(AXAttr.position) else {
                throw PlatformError.attributeUnsupported(AXAttr.position)
            }
            // kAXPositionAttribute is already the top-left corner in Quartz points, y down.
            try window.axSetAttribute(AXAttr.position, value: .point(CGPoint(x: x, y: y)))
        case .resizeWindow(let width, let height):
            let window = try window(of: target)
            guard window.axIsAttributeSettable(AXAttr.size) else {
                throw PlatformError.attributeUnsupported(AXAttr.size)
            }
            try window.axSetAttribute(AXAttr.size, value: .size(CGSize(width: width, height: height)))
        }
        return result(action, target: target, ref: ref)
    }

    private static func performNamed(_ name: String, on target: any AXNode) throws {
        guard target.axActions().contains(name) else {
            throw PlatformError.actionUnsupported(name)
        }
        try target.axPerform(name)
    }

    private static func window(of target: any AXNode) throws -> any AXNode {
        guard let window = target.axWindow() else {
            throw PlatformError.notFound("window")
        }
        return window
    }

    private static func result(
        _ action: AXUIAction,
        target: any AXNode,
        ref: String?
    ) -> [String: JSONValue] {
        var payload: [String: JSONValue] = [
            "ok": .bool(true),
            "action": .string(action.commandName),
        ]
        if let role = target.axRole(), !role.isEmpty {
            payload["target_role"] = .string(role)
        }
        if let title = target.axTitle(), !title.isEmpty {
            payload["target_title"] = .string(title)
        }
        if let frame = target.axFrame() {
            payload["frame"] = .object([
                "x": jsonNumber(Double(frame.origin.x)),
                "y": jsonNumber(Double(frame.origin.y)),
                "width": jsonNumber(Double(frame.size.width)),
                "height": jsonNumber(Double(frame.size.height)),
            ])
        }
        if let ref, !ref.isEmpty {
            payload["ref"] = .string(ref)
        }
        return payload
    }
}

private func jsonNumber(_ value: Double) -> JSONValue {
    if value.isFinite, value.rounded() == value, value >= Double(Int.min), value <= Double(Int.max) {
        return .int(Int(value))
    }
    return .double(value)
}
