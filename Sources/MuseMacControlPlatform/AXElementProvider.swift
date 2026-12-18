import ApplicationServices
import CoreGraphics
import Foundation

/// Budgets for `ui.tree`. `byteCap` is below 220_000 so a `link.result` wrapper still fits in 256 KiB.
public enum AXLimits {
    public static let defaultDepth = 6
    public static let maxDepth = 12
    public static let defaultNodes = 250
    public static let maxNodes = 600
    public static let defaultBytes = 180_000
    public static let byteCap = 200_000
    public static let valueLimit = 256
    public static let textLimit = 1_024
    /// ponytail: one element can expose a huge child array. Reads stop here; a later cursor over `AXUIElementCopyAttributeValues` can page further.
    public static let childCap = 1_024
    public static let defaultTimeoutMS = 8_000
    public static let maxTimeoutMS = 30_000
    public static let messagingTimeoutCap: TimeInterval = 2

    public static func clampBytes(_ requested: Int) -> Int {
        min(max(requested, 1), byteCap)
    }

    public static func messagingTimeout(for commandTimeout: TimeInterval) -> Float {
        Float(min(messagingTimeoutCap, max(0.1, commandTimeout)))
    }
}

public enum AXAttr {
    public static let role = "AXRole"
    public static let subrole = "AXSubrole"
    public static let title = "AXTitle"
    public static let description = "AXDescription"
    public static let identifier = "AXIdentifier"
    public static let value = "AXValue"
    public static let enabled = "AXEnabled"
    public static let focused = "AXFocused"
    public static let position = "AXPosition"
    public static let size = "AXSize"
    public static let children = "AXChildren"
    public static let parent = "AXParent"
    public static let window = "AXWindow"
    public static let focusedElement = "AXFocusedUIElement"
}

public enum AXAttributeValue: Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case point(CGPoint)
    case size(CGSize)
}

public struct AXChildList {
    public var children: [any AXNode]
    public var hitCap: Bool
    public var error: AXError?

    public init(children: [any AXNode], hitCap: Bool, error: AXError?) {
        self.children = children
        self.hitCap = hitCap
        self.error = error
    }
}

/// One accessibility element. The system wrapper talks to `AXUIElement`; tests use `MockAXNode`.
public protocol AXNode: AnyObject {
    func axRole() -> String?
    func axSubrole() -> String?
    func axTitle() -> String?
    func axDescription() -> String?
    func axIdentifier() -> String?
    func axValueText() -> String?
    func axEnabled() -> Bool?
    func axFocused() -> Bool?
    func axFrame() -> CGRect?
    func axActions() -> [String]
    func axChildCount() -> Int
    func axChildren(limit: Int) -> AXChildList
    func axFocusedChild() -> (any AXNode)?
    func axParent() -> (any AXNode)?
    func axWindow() -> (any AXNode)?
    func axIsAttributeSettable(_ attribute: String) -> Bool
    func axSetAttribute(_ attribute: String, value: AXAttributeValue) throws
    func axPerform(_ action: String) throws
    func axMatches(_ other: any AXNode) -> Bool
    func axAccessError() -> AXError?
}

public enum AXErrors {
    public static func platform(_ error: AXError, detail: String) -> PlatformError {
        if error == .failure { return .failed(detail) }
        if error == .illegalArgument { return .illegalArgument(detail) }
        if error == .invalidUIElement { return .invalidElement(detail) }
        if error == .invalidUIElementObserver { return .invalidElement("observer \(detail)") }
        if error == .cannotComplete { return .cannotComplete(detail) }
        if error == .attributeUnsupported { return .attributeUnsupported(detail) }
        if error == .actionUnsupported { return .actionUnsupported(detail) }
        if error == .notificationUnsupported { return .notificationUnsupported(detail) }
        if error == .notImplemented { return .notImplemented(detail) }
        if error == .notificationAlreadyRegistered { return .notificationAlreadyRegistered(detail) }
        if error == .notificationNotRegistered { return .notificationNotRegistered(detail) }
        if error == .apiDisabled { return .apiDisabled }
        if error == .noValue { return .noValue(detail) }
        if error == .parameterizedAttributeUnsupported { return .parameterizedAttributeUnsupported(detail) }
        if error == .notEnoughPrecision { return .notEnoughPrecision(detail) }
        return .failed("ax error \(error.rawValue)")
    }
}

enum AXHierarchy {
    static func ancestor(of node: any AXNode, role: String) -> (any AXNode)? {
        var current = node.axParent()
        var hops = 0
        while let next = current, hops < 64 {
            if next.axRole() == role { return next }
            current = next.axParent()
            hops += 1
        }
        return nil
    }

    static func contains(_ node: any AXNode, ancestor: any AXNode) -> Bool {
        if node.axMatches(ancestor) { return true }
        var current = node.axParent()
        var hops = 0
        while let next = current, hops < 64 {
            if next.axMatches(ancestor) { return true }
            current = next.axParent()
            hops += 1
        }
        return false
    }
}

/// In-memory element. Production commands never build one.
public final class MockAXNode: AXNode {
    public var role: String?
    public var subrole: String?
    public var title: String?
    public var descriptionText: String?
    public var identifier: String?
    public var valueText: String?
    public var enabled: Bool?
    public var focused: Bool?
    public var frame: CGRect?
    public var actions: [String]
    public var settable: Set<String>
    public var children: [MockAXNode] = [] {
        didSet { bind(children) }
    }
    public var actionErrors: [String: AXError] = [:]
    public var setErrors: [String: AXError] = [:]
    public private(set) var writes: [(attribute: String, value: AXAttributeValue)] = []
    public private(set) var performed: [String] = []
    weak var parentNode: MockAXNode?

    public init(
        role: String? = nil,
        subrole: String? = nil,
        title: String? = nil,
        descriptionText: String? = nil,
        identifier: String? = nil,
        valueText: String? = nil,
        enabled: Bool? = nil,
        focused: Bool? = nil,
        frame: CGRect? = nil,
        actions: [String] = [],
        settable: Set<String> = [AXAttr.value, AXAttr.focused, AXAttr.position, AXAttr.size],
        children: [MockAXNode] = []
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.descriptionText = descriptionText
        self.identifier = identifier
        self.valueText = valueText
        self.enabled = enabled
        self.focused = focused
        self.frame = frame
        self.actions = actions
        self.settable = settable
        self.children = children
        bind(children)
    }

    public func axRole() -> String? { role }
    public func axSubrole() -> String? { subrole }
    public func axTitle() -> String? { title }
    public func axDescription() -> String? { descriptionText }
    public func axIdentifier() -> String? { identifier }
    public func axValueText() -> String? { valueText }
    public func axEnabled() -> Bool? { enabled }
    public func axFocused() -> Bool? { focused }
    public func axFrame() -> CGRect? { frame }
    public func axActions() -> [String] { actions }
    public func axChildCount() -> Int { children.count }

    public func axChildren(limit: Int) -> AXChildList {
        let capped = max(limit, 0)
        return AXChildList(
            children: Array(children.prefix(capped)),
            hitCap: children.count > capped,
            error: nil
        )
    }

    public func axFocusedChild() -> (any AXNode)? {
        if focused == true { return self }
        for child in children {
            if let found = child.axFocusedChild() { return found }
        }
        return nil
    }

    public func axParent() -> (any AXNode)? { parentNode }

    public func axWindow() -> (any AXNode)? {
        if role == "AXWindow" { return self }
        return AXHierarchy.ancestor(of: self, role: "AXWindow")
    }

    public func axIsAttributeSettable(_ attribute: String) -> Bool {
        settable.contains(attribute)
    }

    public func axSetAttribute(_ attribute: String, value: AXAttributeValue) throws {
        if let error = setErrors[attribute] {
            throw AXErrors.platform(error, detail: attribute)
        }
        guard settable.contains(attribute) else {
            throw PlatformError.attributeUnsupported(attribute)
        }
        writes.append((attribute, value))
        switch (attribute, value) {
        case (AXAttr.position, .point(let point)):
            frame = CGRect(origin: point, size: frame?.size ?? .zero)
        case (AXAttr.size, .size(let size)):
            frame = CGRect(origin: frame?.origin ?? .zero, size: size)
        case (AXAttr.focused, .bool(let flag)):
            focused = flag
        case (AXAttr.value, .string(let text)):
            valueText = text
        case (AXAttr.value, .bool(let flag)):
            valueText = flag ? "true" : "false"
        case (AXAttr.value, .number(let number)):
            valueText = AXValues.numberText(number)
        default:
            break
        }
    }

    public func axPerform(_ action: String) throws {
        if let error = actionErrors[action] {
            throw AXErrors.platform(error, detail: action)
        }
        guard actions.contains(action) else {
            throw PlatformError.actionUnsupported(action)
        }
        performed.append(action)
    }

    public func axMatches(_ other: any AXNode) -> Bool {
        other === self
    }

    public func axAccessError() -> AXError? { nil }

    private func bind(_ nodes: [MockAXNode]) {
        for node in nodes {
            node.parentNode = self
        }
    }
}

enum AXValues {
    static func numberText(_ number: Double) -> String {
        if number.isFinite, number.rounded() == number, number >= Double(Int.min), number <= Double(Int.max) {
            return String(Int(number))
        }
        return String(number)
    }

    static func clipped(_ text: String?, limit: Int) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if text.count <= limit { return text }
        return String(text.prefix(limit))
    }
}

/// `AXUIElement` wrapper. Messaging timeout is set on each element this command touches.
/// The process-wide timeout is left alone: it is shared by every in-flight call.
final class SystemAXNode: AXNode {
    let element: AXUIElement
    let messagingTimeout: Float

    init(element: AXUIElement, messagingTimeout: Float) {
        self.element = element
        self.messagingTimeout = messagingTimeout
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
    }

    func axRole() -> String? { string(AXAttr.role) }
    func axSubrole() -> String? { AXValues.clipped(string(AXAttr.subrole), limit: AXLimits.textLimit) }
    func axTitle() -> String? { AXValues.clipped(string(AXAttr.title), limit: AXLimits.textLimit) }
    func axDescription() -> String? { AXValues.clipped(string(AXAttr.description), limit: AXLimits.textLimit) }
    func axIdentifier() -> String? { AXValues.clipped(string(AXAttr.identifier), limit: AXLimits.textLimit) }

    func axValueText() -> String? {
        let (raw, error) = copy(AXAttr.value)
        guard error == .success, let raw else { return nil }
        return AXValues.clipped(Self.stringify(raw), limit: AXLimits.valueLimit)
    }

    func axEnabled() -> Bool? { bool(AXAttr.enabled) }
    func axFocused() -> Bool? { bool(AXAttr.focused) }

    func axFrame() -> CGRect? {
        let (positionRaw, positionError) = copy(AXAttr.position)
        let (sizeRaw, sizeError) = copy(AXAttr.size)
        guard positionError == .success, sizeError == .success,
              let positionRaw, let sizeRaw,
              let origin = Self.point(positionRaw),
              let size = Self.size(sizeRaw) else {
            return nil
        }
        let rect = CGRect(origin: origin, size: size)
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else {
            return nil
        }
        return rect
    }

    func axActions() -> [String] {
        var names: CFArray?
        let error = AXUIElementCopyActionNames(element, &names)
        guard error == .success, let names else { return [] }
        return names as? [String] ?? []
    }

    func axChildCount() -> Int {
        var count: CFIndex = 0
        let error = AXUIElementGetAttributeValueCount(element, AXAttr.children as CFString, &count)
        guard error == .success, count > 0 else { return 0 }
        return count
    }

    func axChildren(limit: Int) -> AXChildList {
        let capped = max(min(limit, AXLimits.childCap), 0)
        guard capped > 0 else {
            return AXChildList(children: [], hitCap: axChildCount() > 0, error: nil)
        }
        var values: CFArray?
        let error = AXUIElementCopyAttributeValues(
            element,
            AXAttr.children as CFString,
            0,
            capped,
            &values
        )
        guard error == .success, let values else {
            return AXChildList(children: [], hitCap: false, error: error == .success ? nil : error)
        }
        let children = Self.elements(values).map {
            SystemAXNode(element: $0, messagingTimeout: messagingTimeout)
        }
        let hitCap = axChildCount() > children.count
        return AXChildList(children: children, hitCap: hitCap, error: nil)
    }

    func axFocusedChild() -> (any AXNode)? {
        let (raw, error) = copy(AXAttr.focusedElement)
        guard error == .success, let raw, let element = Self.element(raw) else { return nil }
        return SystemAXNode(element: element, messagingTimeout: messagingTimeout)
    }

    func axParent() -> (any AXNode)? {
        let (raw, error) = copy(AXAttr.parent)
        guard error == .success, let raw, let element = Self.element(raw) else { return nil }
        return SystemAXNode(element: element, messagingTimeout: messagingTimeout)
    }

    func axWindow() -> (any AXNode)? {
        if axRole() == "AXWindow" { return self }
        let (raw, error) = copy(AXAttr.window)
        if error == .success, let raw, let element = Self.element(raw) {
            return SystemAXNode(element: element, messagingTimeout: messagingTimeout)
        }
        return AXHierarchy.ancestor(of: self, role: "AXWindow")
    }

    func axIsAttributeSettable(_ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return error == .success && settable.boolValue
    }

    func axSetAttribute(_ attribute: String, value: AXAttributeValue) throws {
        let encoded = try Self.encode(value)
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, encoded)
        if error != .success {
            throw AXErrors.platform(error, detail: attribute)
        }
    }

    func axPerform(_ action: String) throws {
        let error = AXUIElementPerformAction(element, action as CFString)
        if error != .success {
            throw AXErrors.platform(error, detail: action)
        }
    }

    func axMatches(_ other: any AXNode) -> Bool {
        guard let other = other as? SystemAXNode else { return false }
        return CFEqual(element, other.element)
    }

    func axAccessError() -> AXError? {
        let (_, error) = copy(AXAttr.role)
        if error == .success || error == .noValue || error == .attributeUnsupported {
            return nil
        }
        return error
    }

    private func string(_ attribute: String) -> String? {
        let (raw, error) = copy(attribute)
        guard error == .success, let raw else { return nil }
        return raw as? String
    }

    private func bool(_ attribute: String) -> Bool? {
        let (raw, error) = copy(attribute)
        guard error == .success, let raw else { return nil }
        if CFGetTypeID(raw) == CFBooleanGetTypeID() {
            return (raw as? NSNumber)?.boolValue ?? false
        }
        if let number = raw as? NSNumber { return number.boolValue }
        return nil
    }

    private func copy(_ attribute: String) -> (CFTypeRef?, AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (value, error)
    }

    private static func elements(_ values: CFArray) -> [AXUIElement] {
        let count = CFArrayGetCount(values)
        var result: [AXUIElement] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            guard let pointer = CFArrayGetValueAtIndex(values, index) else { continue }
            result.append(Unmanaged<AXUIElement>.fromOpaque(pointer).takeUnretainedValue())
        }
        return result
    }

    private static func element(_ raw: CFTypeRef) -> AXUIElement? {
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func stringify(_ raw: CFTypeRef) -> String? {
        if let text = raw as? String { return text }
        if let text = raw as? NSAttributedString { return text.string }
        if CFGetTypeID(raw) == CFBooleanGetTypeID() {
            return ((raw as? NSNumber)?.boolValue ?? false) ? "true" : "false"
        }
        if let point = point(raw) {
            return "\(AXValues.numberText(Double(point.x))),\(AXValues.numberText(Double(point.y)))"
        }
        if let size = size(raw) {
            return "\(AXValues.numberText(Double(size.width)))x\(AXValues.numberText(Double(size.height)))"
        }
        if let number = raw as? NSNumber {
            if CFNumberIsFloatType(number) {
                return AXValues.numberText(number.doubleValue)
            }
            return String(number.int64Value)
        }
        return nil
    }

    private static func point(_ raw: CFTypeRef) -> CGPoint? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        guard AXValueGetType(value) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ raw: CFTypeRef) -> CGSize? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        guard AXValueGetType(value) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    private static func encode(_ value: AXAttributeValue) throws -> CFTypeRef {
        switch value {
        case .bool(let flag):
            return (flag ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef
        case .number(let number):
            return NSNumber(value: number) as CFTypeRef
        case .string(let text):
            return text as CFString
        case .point(let point):
            var point = point
            guard let encoded = AXValueCreate(.cgPoint, &point) else {
                throw PlatformError.failed("could not encode position")
            }
            return encoded
        case .size(let size):
            var size = size
            guard let encoded = AXValueCreate(.cgSize, &size) else {
                throw PlatformError.failed("could not encode size")
            }
            return encoded
        }
    }
}
