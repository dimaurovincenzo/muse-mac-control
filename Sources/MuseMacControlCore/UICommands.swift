import Foundation
import MuseMacControlPlatform
import MuseProtocol

func uiTreeCommand(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
    do {
        let request = try parseUITreeRequest(params, timeoutMS: timeoutMS)
        guard AccessibilityPermission.isGranted() else {
            throw PlatformError.permissionDenied("accessibility")
        }
        return .success(try AXCommands.tree(request))
    } catch {
        return commandFailure(error)
    }
}

func uiActionCommand(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
    do {
        let request = try parseUIActionRequest(params, timeoutMS: timeoutMS)
        guard AccessibilityPermission.isGranted() else {
            throw PlatformError.permissionDenied("accessibility")
        }
        return .success(try AXCommands.action(request))
    } catch {
        return commandFailure(error)
    }
}

func parseUITreeRequest(_ params: [String: JSONValue], timeoutMS: Int?) throws -> AXTreeRequest {
    let selection = try parseAXSelection(params, timeoutMS: timeoutMS)
    let depth = try bounded(params, "max_depth", default: AXLimits.defaultDepth, min: 1, max: AXLimits.maxDepth)
    let nodes = try bounded(params, "max_nodes", default: AXLimits.defaultNodes, min: 1, max: AXLimits.maxNodes)
    let bytes = try parseMaxBytes(params)
    return AXTreeRequest(
        pid: selection.pid,
        bundleID: selection.bundleID,
        appName: selection.appName,
        windowTitle: selection.windowTitle,
        windowIndex: selection.windowIndex,
        maxDepth: depth,
        maxNodes: nodes,
        maxBytes: bytes,
        interactiveOnly: try optionalBool(params, "interactive_only") ?? false,
        focusedOnly: try optionalBool(params, "focused_only") ?? false,
        timeout: selection.timeout
    )
}

func parseUIActionRequest(_ params: [String: JSONValue], timeoutMS: Int?) throws -> AXActionRequest {
    let action = try parseUIAction(params)
    let target = try parseAXTarget(params)
    let selection = try parseAXSelection(params, timeoutMS: timeoutMS)
    return AXActionRequest(
        pid: selection.pid,
        bundleID: selection.bundleID,
        appName: selection.appName,
        windowTitle: selection.windowTitle,
        windowIndex: selection.windowIndex,
        target: target,
        action: action,
        timeout: selection.timeout
    )
}

private struct AXSelection {
    var pid: Int32?
    var bundleID: String?
    var appName: String?
    var windowTitle: String?
    var windowIndex: Int?
    var timeout: TimeInterval
}

private func parseAXSelection(_ params: [String: JSONValue], timeoutMS: Int?) throws -> AXSelection {
    let appKeys = ["pid", "bundle_id", "app_name"].filter { params[$0] != nil }
    if appKeys.count > 1 {
        throw PlatformError.invalidParams("conflicting app selectors")
    }
    if params["window_title"] != nil, params["window_index"] != nil {
        throw PlatformError.invalidParams("conflicting window selectors")
    }
    let pid = try optionalPID(params)
    let bundleID = try blankToNil(optionalString(params, "bundle_id"))
    let appName = try blankToNil(optionalString(params, "app_name"))
    let windowTitle = try blankToNil(optionalString(params, "window_title"))
    let windowIndex = try optionalWindowIndex(params)
    return AXSelection(
        pid: pid,
        bundleID: bundleID,
        appName: appName,
        windowTitle: windowTitle,
        windowIndex: windowIndex,
        timeout: try parseAXTimeout(params, invoke: timeoutMS)
    )
}

private func parseAXTarget(_ params: [String: JSONValue]) throws -> AXTargetSpec {
    let selectors = ["ref", "query", "focused"].filter { params[$0] != nil }
    if selectors.count > 1 {
        throw PlatformError.invalidParams("conflicting target selectors")
    }
    if selectors.isEmpty {
        throw PlatformError.invalidParams("ref, query, or focused is required")
    }
    if params["ref"] != nil {
        guard let ref = try optionalString(params, "ref") else {
            throw PlatformError.invalidParams("ref is invalid")
        }
        _ = try AXRef.parse(ref)
        return .ref(ref)
    }
    if params["query"] != nil {
        return .query(try parseQuery(params["query"]))
    }
    guard let focused = try optionalBool(params, "focused") else {
        throw PlatformError.invalidParams("focused must be a boolean")
    }
    guard focused else {
        throw PlatformError.invalidParams("focused must be true")
    }
    return .focused
}

private func parseUIAction(_ params: [String: JSONValue]) throws -> AXUIAction {
    guard let name = params["action"]?.string else {
        throw PlatformError.invalidParams("action is required")
    }
    switch name {
    case "press":
        return .press
    case "raise":
        return .raise
    case "confirm":
        return .confirm
    case "cancel":
        return .cancel
    case "show_menu":
        return .showMenu
    case "focus":
        return .focus
    case "set_value":
        guard params["value"] != nil else {
            throw PlatformError.invalidParams("value is required")
        }
        return .setValue(try parseActionValue(params["value"]))
    case "move_window":
        guard let x = try optionalDouble(params, "x"), let y = try optionalDouble(params, "y") else {
            throw PlatformError.invalidParams("x and y are required")
        }
        guard x.isFinite, y.isFinite else {
            throw PlatformError.invalidParams("x and y must be finite numbers")
        }
        return .moveWindow(x: x, y: y)
    case "resize_window":
        guard let width = try optionalDouble(params, "width"),
              let height = try optionalDouble(params, "height") else {
            throw PlatformError.invalidParams("width and height must be positive")
        }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw PlatformError.invalidParams("width and height must be positive")
        }
        return .resizeWindow(width: width, height: height)
    case "perform":
        guard let actionName = try optionalString(params, "name"), !actionName.isEmpty else {
            throw PlatformError.invalidParams("name is required")
        }
        guard isAXActionName(actionName) else {
            throw PlatformError.invalidParams("name must be an AX action")
        }
        return .perform(actionName)
    default:
        throw PlatformError.invalidParams("unknown action \(name)")
    }
}

private func parseQuery(_ value: JSONValue?) throws -> AXQuery {
    guard let object = value?.object else {
        throw PlatformError.invalidParams("query must be an object")
    }
    let role = try blankToNil(optionalString(object, "role"))
    let title = try optionalString(object, "title")
    let titleContains = try blankToNil(optionalString(object, "title_contains"))
    let identifier = try optionalString(object, "identifier")
    if role == nil, title == nil, titleContains == nil, identifier == nil {
        throw PlatformError.invalidParams("query needs role, title, title_contains, or identifier")
    }
    let index = try optionalInt(object, "index") ?? 0
    guard (0...10_000).contains(index) else {
        throw PlatformError.invalidParams("index is out of range")
    }
    return AXQuery(
        role: role,
        title: title,
        titleContains: titleContains,
        identifier: identifier,
        index: index
    )
}

private func parseActionValue(_ value: JSONValue?) throws -> AXAttributeValue {
    switch value {
    case .string(let text):
        return .string(text)
    case .bool(let flag):
        return .bool(flag)
    case .int(let number):
        return .number(Double(number))
    case .double(let number) where number.isFinite:
        return .number(number)
    default:
        throw PlatformError.invalidParams("value must be a string, number, or bool")
    }
}

private func parseMaxBytes(_ params: [String: JSONValue]) throws -> Int {
    guard params["max_bytes"] != nil else { return AXLimits.defaultBytes }
    guard let value = try optionalInt(params, "max_bytes"), value >= 1 else {
        throw PlatformError.invalidParams("max_bytes must be a positive integer")
    }
    return AXLimits.clampBytes(value)
}

private func bounded(
    _ params: [String: JSONValue],
    _ key: String,
    default defaultValue: Int,
    min: Int,
    max: Int
) throws -> Int {
    guard params[key] != nil else { return defaultValue }
    guard let value = try optionalInt(params, key), (min...max).contains(value) else {
        throw PlatformError.invalidParams("\(key) must be from \(min) to \(max)")
    }
    return value
}

private func parseAXTimeout(_ params: [String: JSONValue], invoke: Int?) throws -> TimeInterval {
    if params["timeout_ms"] != nil {
        guard let value = try optionalInt(params, "timeout_ms"),
              (1...AXLimits.maxTimeoutMS).contains(value) else {
            throw PlatformError.invalidParams("timeout_ms must be from 1 to \(AXLimits.maxTimeoutMS)")
        }
        return TimeInterval(value) / 1000
    }
    if let invoke {
        return TimeInterval(min(max(invoke, 1), AXLimits.maxTimeoutMS)) / 1000
    }
    return TimeInterval(AXLimits.defaultTimeoutMS) / 1000
}

private func optionalPID(_ params: [String: JSONValue]) throws -> Int32? {
    guard params["pid"] != nil else { return nil }
    guard let value = try optionalInt(params, "pid"), value >= 0, value <= Int(Int32.max) else {
        throw PlatformError.invalidParams("pid is out of range")
    }
    return Int32(value)
}

private func optionalWindowIndex(_ params: [String: JSONValue]) throws -> Int? {
    guard params["window_index"] != nil else { return nil }
    guard let value = try optionalInt(params, "window_index"),
          (0..<AXLimits.childCap).contains(value) else {
        throw PlatformError.invalidParams("window_index must be from 0 to \(AXLimits.childCap - 1)")
    }
    return value
}

private func optionalBool(_ params: [String: JSONValue], _ key: String) throws -> Bool? {
    guard let value = params[key] else { return nil }
    guard let flag = value.bool else {
        throw PlatformError.invalidParams("\(key) must be a boolean")
    }
    return flag
}

private func blankToNil(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

private func isAXActionName(_ name: String) -> Bool {
    guard name.count >= 3, name.count <= 66, name.hasPrefix("AX") else { return false }
    return name.dropFirst(2).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
}
