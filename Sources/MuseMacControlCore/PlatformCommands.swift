import CoreGraphics
import Foundation
import MuseMacControlPlatform
import MuseProtocol

func platformCommandSpecs() -> [String: JSONValue] {
    var specs: [String: JSONValue] = [
        "screen.capture": .object([
            "description": .string(
                "Capture a display, window, or Quartz crop. JPEG, PNG, or WebP, at most 170 KiB."
            ),
            "required": .object([:]),
            "optional": .object([
                "display_id": field("integer", "Display to capture. Default: main display."),
                "window_id": field("integer", "Capture this window instead of a display."),
                "crop": field("object", "Quartz top-left rect in points: x, y, width, height."),
                "max_width": field("integer", "Fit the image inside this pixel width."),
                "max_height": field("integer", "Fit the image inside this pixel height."),
                "format": field("string", "jpeg (default), png, or webp."),
                "quality": field("number", "Lossy quality from 1 to 100. Default 80."),
                "timeout_ms": field("integer", "Capture deadline. Default 15000, max 60000."),
            ]),
            "timeout_ms": .int(60_000),
        ]),
        "screen.send_to_chat": .object([
            "description": .string(
                "Capture the screen as JPEG or PNG up to 2 MiB and post it to Muse chat. Creates a user turn. Do not poll this in a loop."
            ),
            "required": .object([:]),
            "optional": .object([
                "message": field("string", "Optional chat text sent with the image."),
                "session_id": field("string", "Side chat id. Omit to use the main chat."),
                "display_id": field("integer", "Display to capture. Default: main display."),
                "window_id": field("integer", "Capture this window instead of a display."),
                "crop": field("object", "Quartz top-left rect in points: x, y, width, height."),
                "max_width": field("integer", "Fit the image inside this pixel width."),
                "max_height": field("integer", "Fit the image inside this pixel height."),
                "format": field("string", "jpeg (default) or png."),
                "quality": field("number", "Lossy quality from 1 to 100. Default 80."),
                "timeout_ms": field("integer", "Capture deadline. Default 15000, max 60000."),
            ]),
            "timeout_ms": .int(120_000),
        ]),
        "input.mouse": .object([
            "description": .string(
                "Move, click, drag, or scroll. x and y are Quartz points, or image pixels when from_image is set."
            ),
            "required": .object([
                "action": field(
                    "string",
                    "move, click, double_click, triple_click, right_click, middle_click, down, up, drag, or scroll."
                ),
            ]),
            "optional": .object([
                "x": field("number", "Quartz x, or an image x when from_image is set."),
                "y": field("number", "Quartz y, or an image y when from_image is set."),
                "from_x": field("number", "Drag start x."),
                "from_y": field("number", "Drag start y."),
                "to_x": field("number", "Drag end x."),
                "to_y": field("number", "Drag end y."),
                "delta_x": field("integer", "Horizontal scroll amount."),
                "delta_y": field("integer", "Vertical scroll amount."),
                "unit": field("string", "Scroll unit: pixel or line. Default line."),
                "button": field("string", "left, right, or middle."),
                "modifiers": field("array", "cmd, ctrl, opt, shift, fn."),
                "from_image": field(
                    "object",
                    "Previous capture: image_width, image_height, logical_bounds {x, y, width, height}."
                ),
            ]),
        ]),
        "input.keyboard": .object([
            "description": .string(
                "Type Unicode text, press a key, or send a shortcut using the active keyboard layout."
            ),
            "required": .object([
                "action": field("string", "type_text, key_press, or shortcut."),
            ]),
            "optional": .object([
                "text": field("string", "Unicode text for type_text."),
                "key": field("string", "Key name or character for key_press and shortcut."),
                "modifiers": field("array", "cmd, ctrl, opt, shift, fn. Required for shortcut."),
                "delay_ms": field("integer", "Pause between type_text characters. Default 10, range 0...200."),
            ]),
        ]),
        "window.list": .object([
            "description": .string("On-screen windows, front to back. Bounds are Quartz points."),
            "required": .object([:]),
            "optional": .object([
                "app_name": field("string", "Case-insensitive application name."),
                "bundle_id": field("string", "Bundle identifier filter."),
            ]),
        ]),
        "app.list": .object([
            "description": .string("Running applications."),
            "required": .object([:]),
            "optional": .object([:]),
        ]),
        "app.launch": .object([
            "description": .string("Launch an application by bundle_id, app_name, or path."),
            "required": .object([:]),
            "optional": .object([
                "bundle_id": field("string", "Bundle identifier."),
                "app_name": field("string", "Application name, with or without .app."),
                "path": field("string", "Path to an application bundle."),
                "timeout_ms": field("integer", "Launch deadline. Default 30000, max 120000."),
            ]),
            "timeout_ms": .int(120_000),
        ]),
        "app.activate": .object([
            "description": .string("Bring an application to the front by pid, bundle_id, or app_name."),
            "required": .object([:]),
            "optional": .object([
                "pid": field("integer", "Process identifier."),
                "bundle_id": field("string", "Bundle identifier."),
                "app_name": field("string", "Application name."),
            ]),
        ]),
        "ui.tree": .object([
            "description": .string(
                "Compact accessibility tree for one app or window. Requires Accessibility. Payload stays under 200000 bytes."
            ),
            "required": .object([:]),
            "optional": .object([
                "pid": field("integer", "Process id. Default: the frontmost app."),
                "bundle_id": field("string", "Bundle id. Do not combine with pid or app_name."),
                "app_name": field("string", "Application name. Do not combine with pid or bundle_id."),
                "window_title": field("string", "Case-insensitive title substring. Do not combine with window_index."),
                "window_index": field("integer", "0-based AXWindow among the application's children."),
                "max_depth": field("integer", "Deepest level. The root is level 1. Default 6, max 12."),
                "max_nodes": field("integer", "Maximum nodes. Default 250, max 600."),
                "max_bytes": field("integer", "Max UTF-8 result bytes. Default 180000, clamped to 200000."),
                "interactive_only": field("boolean", "Keep interactive elements and prune empty containers."),
                "focused_only": field("boolean", "Return only the focused element."),
                "timeout_ms": field("integer", "Traversal deadline. Default 8000, max 30000."),
            ]),
            "timeout_ms": .int(30_000),
        ]),
        "ui.action": .object([
            "description": .string(
                "Accessibility action on a ref, a query match, or the focused element. Requires Accessibility."
            ),
            "required": .object([
                "action": field(
                    "string",
                    "press, raise, confirm, cancel, show_menu, focus, set_value, move_window, resize_window, or perform."
                ),
            ]),
            "optional": .object([
                "pid": field("integer", "Process id. Default: the frontmost app."),
                "bundle_id": field("string", "Bundle id. Do not combine with pid or app_name."),
                "app_name": field("string", "Application name. Do not combine with pid or bundle_id."),
                "window_title": field("string", "Limit the search to one window. Do not combine with window_index."),
                "window_index": field("integer", "0-based AXWindow among the application's children."),
                "ref": field("string", "Path from ui.tree, such as w0/c2/b1. Do not combine with query or focused."),
                "query": field("object", "role, title, title_contains, identifier, and index."),
                "focused": field("boolean", "Target the focused element. Must be true."),
                "value": field("string", "Value for set_value. Handler also accepts a number or bool."),
                "x": field("number", "Quartz x for move_window."),
                "y": field("number", "Quartz y for move_window."),
                "width": field("number", "Point width for resize_window."),
                "height": field("number", "Point height for resize_window."),
                "name": field("string", "AX action for perform, such as AXIncrement."),
                "timeout_ms": field("integer", "Deadline. Default 8000, max 30000."),
            ]),
            "timeout_ms": .int(30_000),
        ]),
    ]
    for (name, spec) in terminalAndFileCommandSpecs() {
        specs[name] = spec
    }
    specs["action.batch"] = ActionBatch.spec()
    return specs
}

func runPlatformCommand(
    command: String,
    params: [String: JSONValue],
    timeoutMS: Int?,
    chatSession: LinkSession? = nil
) -> CommandResult? {
    switch command {
    case "screen.capture":
        return screenCaptureCommand(params: params, timeoutMS: timeoutMS)
    case "screen.send_to_chat":
        return screenSendToChatCommand(params: params, timeoutMS: timeoutMS, chatSession: chatSession)
    case "input.mouse":
        return mouseCommand(params: params)
    case "input.keyboard":
        return keyboardCommand(params: params)
    case "window.list":
        return windowListCommand(params: params)
    case "app.list":
        return appListCommand()
    case "app.launch":
        return appLaunchCommand(params: params, timeoutMS: timeoutMS)
    case "app.activate":
        return appActivateCommand(params: params)
    case "ui.tree":
        return uiTreeCommand(params: params, timeoutMS: timeoutMS)
    case "ui.action":
        return uiActionCommand(params: params, timeoutMS: timeoutMS)
    case "terminal.open", "terminal.write", "terminal.read", "terminal.resize",
        "terminal.signal", "terminal.close", "terminal.list":
        return runTerminalCommand(command: command, params: params)
    case "file.read", "file.write":
        return runFileCommand(command: command, params: params)
    default:
        return nil
    }
}

func captureResultPayload(_ capture: CaptureImage) -> [String: JSONValue] {
    var payload: [String: JSONValue] = [
        "image_base64": .string(capture.data.base64EncodedString()),
        "mime_type": .string(capture.mimeType),
        "byte_size": .int(capture.byteSize),
        "image_width": .int(capture.imageWidth),
        "image_height": .int(capture.imageHeight),
        "logical_bounds": jsonRect(capture.logicalBounds),
        "scale_factor": jsonNumber(capture.scaleFactor),
        "image_to_logical_scale": jsonNumber(capture.imageToLogicalScale),
    ]
    if let displayID = capture.displayID {
        payload["display_id"] = .int(Int(displayID))
    }
    if let windowID = capture.windowID {
        payload["window_id"] = .int(Int(windowID))
    }
    return payload
}

func field(_ type: String, _ description: String) -> JSONValue {
    .object([
        "type": .string(type),
        "description": .string(description),
    ])
}

private func screenCaptureCommand(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
    do {
        var parsed = try parseCaptureOptions(params)
        if let maxBytes = try optionalPositiveInt(params, "max_bytes") {
            parsed.byteBudget = min(maxBytes, ImageBudgetEncoder.maxBinaryBytes)
        }
        let options = parsed
        let timeout = commandTimeout(params: params, invoke: timeoutMS, defaultMS: 15_000, maxMS: 60_000)
        let capture = try SyncWait.value(timeout: timeout) {
            try await ScreenCapture.capture(options)
        }
        return .success(captureResultPayload(capture))
    } catch {
        return commandFailure(error)
    }
}

private func screenSendToChatCommand(
    params: [String: JSONValue],
    timeoutMS: Int?,
    chatSession: LinkSession?
) -> CommandResult {
    do {
        var parsed = try parseCaptureOptions(params)
        if parsed.format == .webp {
            throw PlatformError.unsupportedFormat("webp")
        }
        parsed.byteBudget = MuseLimits.maxImageBytes
        let options = parsed
        let message = try optionalString(params, "message") ?? ""
        let sessionID = try optionalString(params, "session_id")
        guard let session = chatSession else {
            throw PlatformError.failed("Muse session is not connected")
        }
        let captureTimeout = commandTimeout(params: params, invoke: timeoutMS, defaultMS: 15_000, maxMS: 60_000)
        let capture = try SyncWait.value(timeout: captureTimeout) {
            try await ScreenCapture.capture(options)
        }
        try checkImage(capture.data, mimeType: capture.mimeType)
        let filename = options.format == .png ? "screen.png" : "screen.jpg"
        let sent = try SyncWait.value(timeout: MuseLimits.chatRequestTimeout + 5) {
            try await session.sendImage(
                imageBytes: capture.data,
                mimeType: capture.mimeType,
                message: message,
                filename: filename,
                sessionID: sessionID
            )
        }
        return .success([
            "status": .int(sent.status),
            "byte_size": .int(capture.byteSize),
            "image_width": .int(capture.imageWidth),
            "image_height": .int(capture.imageHeight),
            "mime_type": .string(capture.mimeType),
        ])
    } catch let error as ChatImageError {
        return .failure(error.message)
    } catch let error as LinkError {
        return .failure(linkFailure(error))
    } catch {
        return commandFailure(error)
    }
}

private func linkFailure(_ error: LinkError) -> String {
    switch error {
    case .notConnected:
        return "failed: Muse session is not connected"
    case .timeout:
        return "timeout: chat request exceeded the time limit"
    case .requestFailed(let detail):
        return "failed: \(detail)"
    default:
        return "failed: chat request failed"
    }
}

private func mouseCommand(params: [String: JSONValue]) -> CommandResult {
    do {
        let request = try parseMouseRequest(params)
        let steps = try MouseInput.plan(request)
        guard AccessibilityPermission.isGranted() else {
            throw PlatformError.permissionDenied("accessibility")
        }
        let events = MouseInput.makeEvents(steps)
        guard events.count == steps.count else {
            throw PlatformError.failed("could not build mouse events")
        }
        MouseInput.post(events)
        var payload: [String: JSONValue] = [
            "action": .string(mouseActionName(request.action)),
            "events": .int(events.count),
        ]
        if let position = steps.last(where: { $0.position != nil })?.position {
            payload["x"] = jsonNumber(Double(position.x))
            payload["y"] = jsonNumber(Double(position.y))
        }
        return .success(payload)
    } catch {
        return commandFailure(error)
    }
}

private func keyboardCommand(params: [String: JSONValue]) -> CommandResult {
    do {
        let request = try parseKeyboardRequest(params)
        let layout = KeyboardLayout.currentLayoutData()
        let plan = try KeyboardInput.plan(request, layoutData: layout)
        guard AccessibilityPermission.isGranted() else {
            throw PlatformError.permissionDenied("accessibility")
        }
        let events = KeyboardInput.makeEvents(plan)
        guard !events.isEmpty else {
            throw PlatformError.failed("could not build keyboard events")
        }
        if request.action == .typeText {
            try postTypedEvents(events, delayMS: request.delayMS)
        } else {
            KeyboardInput.post(events)
        }
        var payload: [String: JSONValue] = [
            "action": .string(keyboardActionName(request.action)),
            "keycode_method": .string(plan.method),
            "events": .int(events.count),
        ]
        if let keyCode = plan.keyCode {
            payload["key_code"] = .int(Int(keyCode))
        }
        if plan.method != KeyResolutionMethod.unicode {
            payload["modifiers"] = .array(ModifierSet.names(plan.flags).map { .string($0) })
        }
        return .success(payload)
    } catch {
        return commandFailure(error)
    }
}

private func windowListCommand(params: [String: JSONValue]) -> CommandResult {
    do {
        let appName = try optionalString(params, "app_name")
        let bundleID = try optionalString(params, "bundle_id")
        let windows = try MainThread.call {
            WindowList.current(appName: appName, bundleID: bundleID)
        }
        return .success([
            "windows": .array(windows.map(windowJSON)),
        ])
    } catch {
        return commandFailure(error)
    }
}

private func appListCommand() -> CommandResult {
    do {
        let apps = try MainThread.call { AppControl.list() }
        return .success([
            "apps": .array(apps.map { .object(appFields($0)) }),
        ])
    } catch {
        return commandFailure(error)
    }
}

private func appLaunchCommand(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
    do {
        let bundleID = try optionalString(params, "bundle_id")
        let name = try optionalString(params, "app_name")
        let path = try optionalString(params, "path")
        let url = try MainThread.call {
            try AppControl.resolve(bundleID: bundleID, name: name, path: path)
        }
        let timeout = commandTimeout(params: params, invoke: timeoutMS, defaultMS: 30_000, maxMS: 120_000)
        let launched = try SyncWait.value(timeout: timeout) {
            try await AppControl.launch(url)
        }
        return .success(appFields(launched))
    } catch {
        return commandFailure(error)
    }
}

private func appActivateCommand(params: [String: JSONValue]) -> CommandResult {
    do {
        let pid = try optionalInt(params, "pid")
        let bundleID = try optionalString(params, "bundle_id")
        let name = try optionalString(params, "app_name")
        if pid == nil, (bundleID ?? "").isEmpty, (name ?? "").isEmpty {
            throw PlatformError.invalidParams("pid, bundle_id, or app_name is required")
        }
        let app = try MainThread.call {
            try AppControl.activate(
                pid: pid.map(Int32.init),
                bundleID: bundleID,
                name: name
            )
        }
        return .success(appFields(app))
    } catch {
        return commandFailure(error)
    }
}

func parseCaptureOptions(_ params: [String: JSONValue]) throws -> CaptureOptions {
    let formatName = try optionalString(params, "format") ?? "jpeg"
    guard let format = ImageFormat.parse(formatName) else {
        throw PlatformError.unsupportedFormat(formatName)
    }
    guard ImageBudgetEncoder.supports(format) else {
        throw PlatformError.unsupportedFormat(formatName)
    }
    let quality = try parseQuality(params["quality"])
    let crop = try parseCrop(params["crop"])
    return CaptureOptions(
        displayID: try optionalUInt(params, "display_id"),
        windowID: try optionalUInt(params, "window_id"),
        crop: crop,
        maxWidth: try optionalPositiveInt(params, "max_width"),
        maxHeight: try optionalPositiveInt(params, "max_height"),
        format: format,
        quality: quality
    )
}

func parseMouseRequest(_ params: [String: JSONValue]) throws -> MouseRequest {
    guard let actionName = params["action"]?.string else {
        throw PlatformError.invalidParams("action is required")
    }
    guard let action = mouseAction(actionName) else {
        throw PlatformError.invalidParams("unknown action \(actionName)")
    }
    let unitName = try optionalString(params, "unit") ?? "line"
    let unit: MouseRequest.ScrollUnit
    switch unitName.lowercased() {
    case "line":
        unit = .line
    case "pixel":
        unit = .pixel
    default:
        throw PlatformError.invalidParams("unit must be pixel or line")
    }
    return MouseRequest(
        action: action,
        x: try optionalDouble(params, "x"),
        y: try optionalDouble(params, "y"),
        fromX: try optionalDouble(params, "from_x"),
        fromY: try optionalDouble(params, "from_y"),
        toX: try optionalDouble(params, "to_x"),
        toY: try optionalDouble(params, "to_y"),
        deltaX: try optionalInt(params, "delta_x") ?? 0,
        deltaY: try optionalInt(params, "delta_y") ?? 0,
        scrollUnit: unit,
        button: try parseButton(params["button"]),
        modifiers: try parseModifiers(params["modifiers"]),
        imageMapping: try parseImageMapping(params["from_image"])
    )
}

func parseKeyboardRequest(_ params: [String: JSONValue]) throws -> KeyboardRequest {
    guard let actionName = params["action"]?.string else {
        throw PlatformError.invalidParams("action is required")
    }
    let action: KeyboardRequest.Action
    switch actionName {
    case "type_text":
        action = .typeText
    case "key_press":
        action = .keyPress
    case "shortcut":
        action = .shortcut
    default:
        throw PlatformError.invalidParams("unknown action \(actionName)")
    }
    return KeyboardRequest(
        action: action,
        text: try optionalString(params, "text"),
        key: try optionalString(params, "key"),
        modifiers: try parseModifiers(params["modifiers"]),
        delayMS: try parseTypeDelay(params)
    )
}

func parseTypeDelay(_ params: [String: JSONValue]) throws -> Int {
    guard params["delay_ms"] != nil else { return 10 }
    guard let value = try optionalInt(params, "delay_ms"), (0...200).contains(value) else {
        throw PlatformError.invalidParams("delay_ms must be from 0 to 200")
    }
    return value
}

private func postTypedEvents(_ events: [CGEvent], delayMS: Int) throws {
    var index = 0
    while index < events.count {
        if KillSwitch.shared.currentValue() {
            throw PlatformError.failed(killSwitchError)
        }
        events[index].post(tap: .cghidEventTap)
        if index + 1 < events.count {
            events[index + 1].post(tap: .cghidEventTap)
        }
        index += 2
        if index < events.count, delayMS > 0 {
            try sleepTyping(delayMS)
        }
    }
}

private func sleepTyping(_ ms: Int) throws {
    var remaining = ms
    while remaining > 0 {
        if KillSwitch.shared.currentValue() {
            throw PlatformError.failed(killSwitchError)
        }
        let slice = min(remaining, 10)
        Thread.sleep(forTimeInterval: TimeInterval(slice) / 1000)
        remaining -= slice
    }
    if KillSwitch.shared.currentValue() {
        throw PlatformError.failed(killSwitchError)
    }
}

private func parseQuality(_ value: JSONValue?) throws -> Double {
    guard let value else { return 0.8 }
    let number: Double
    switch value {
    case .int(let raw) where (1...100).contains(raw):
        number = Double(raw) / 100
    case .double(let raw) where raw > 1 && raw <= 100:
        number = raw / 100
    case .double(let raw) where raw > 0 && raw <= 1:
        number = raw
    default:
        throw PlatformError.invalidParams("quality must be from 1 to 100")
    }
    return number
}

private func parseCrop(_ value: JSONValue?) throws -> CGRect? {
    guard let value else { return nil }
    guard let object = value.object else {
        throw PlatformError.invalidParams("crop must be an object")
    }
    guard let x = try requiredDouble(object, "x"),
          let y = try requiredDouble(object, "y"),
          let width = try requiredDouble(object, "width"),
          let height = try requiredDouble(object, "height") else {
        throw PlatformError.invalidParams("crop requires x, y, width, and height")
    }
    guard width > 0, height > 0 else {
        throw PlatformError.invalidParams("crop width and height must be positive")
    }
    return CGRect(x: x, y: y, width: width, height: height)
}

private func parseImageMapping(_ value: JSONValue?) throws -> ImageMapping? {
    guard let value else { return nil }
    guard let object = value.object else {
        throw PlatformError.invalidParams("from_image must be an object")
    }
    guard let width = try optionalPositiveInt(object, "image_width"),
          let height = try optionalPositiveInt(object, "image_height"),
          let bounds = object["logical_bounds"]?.object else {
        throw PlatformError.invalidParams("from_image requires image_width, image_height, and logical_bounds")
    }
    guard let x = try requiredDouble(bounds, "x"),
          let y = try requiredDouble(bounds, "y"),
          let logicalWidth = try requiredDouble(bounds, "width"),
          let logicalHeight = try requiredDouble(bounds, "height"),
          logicalWidth > 0, logicalHeight > 0 else {
        throw PlatformError.invalidParams("logical_bounds requires x, y, width, and height")
    }
    return ImageMapping(
        logicalBounds: CGRect(x: x, y: y, width: logicalWidth, height: logicalHeight),
        imageWidth: width,
        imageHeight: height
    )
}

private func parseButton(_ value: JSONValue?) throws -> MouseRequest.Button? {
    guard let value else { return nil }
    guard let name = value.string?.lowercased() else {
        throw PlatformError.invalidParams("button must be a string")
    }
    switch name {
    case "left":
        return .left
    case "right":
        return .right
    case "middle", "center":
        return .middle
    default:
        throw PlatformError.invalidParams("unknown button \(name)")
    }
}

private func parseModifiers(_ value: JSONValue?) throws -> CGEventFlags {
    guard let value else { return [] }
    let names: [String]
    switch value {
    case .string(let text):
        names = text.split(separator: "+").map { String($0) }
    case .array(let values):
        names = try values.map { item in
            guard let name = item.string else {
                throw PlatformError.invalidParams("modifiers must be strings")
            }
            return name
        }
    default:
        throw PlatformError.invalidParams("modifiers must be an array or string")
    }
    return try ModifierSet.parse(names)
}

private func mouseAction(_ name: String) -> MouseRequest.Action? {
    switch name {
    case "move": .move
    case "click": .click
    case "double_click": .doubleClick
    case "triple_click": .tripleClick
    case "right_click": .rightClick
    case "middle_click": .middleClick
    case "down": .down
    case "up": .up
    case "drag": .drag
    case "scroll": .scroll
    default: nil
    }
}

private func mouseActionName(_ action: MouseRequest.Action) -> String {
    switch action {
    case .move: "move"
    case .click: "click"
    case .doubleClick: "double_click"
    case .tripleClick: "triple_click"
    case .rightClick: "right_click"
    case .middleClick: "middle_click"
    case .down: "down"
    case .up: "up"
    case .drag: "drag"
    case .scroll: "scroll"
    }
}

private func keyboardActionName(_ action: KeyboardRequest.Action) -> String {
    switch action {
    case .typeText: "type_text"
    case .keyPress: "key_press"
    case .shortcut: "shortcut"
    }
}

private func windowJSON(_ window: WindowInfo) -> JSONValue {
    .object([
        "window_id": .int(Int(window.windowID)),
        "pid": .int(Int(window.pid)),
        "app_name": .string(window.appName),
        "bundle_id": .string(window.bundleID),
        "title": .string(window.title),
        "bounds": jsonRect(window.bounds),
        "layer": .int(window.layer),
        "is_on_screen": .bool(window.isOnScreen),
    ])
}

private func appFields(_ app: AppInfo) -> [String: JSONValue] {
    [
        "pid": .int(Int(app.pid)),
        "name": .string(app.name),
        "bundle_id": .string(app.bundleID),
        "is_active": .bool(app.isActive),
        "is_hidden": .bool(app.isHidden),
    ]
}

private func jsonRect(_ rect: CGRect) -> JSONValue {
    .object([
        "x": jsonNumber(Double(rect.origin.x)),
        "y": jsonNumber(Double(rect.origin.y)),
        "width": jsonNumber(Double(rect.size.width)),
        "height": jsonNumber(Double(rect.size.height)),
    ])
}

private func jsonNumber(_ value: Double) -> JSONValue {
    if value.isFinite, value.rounded() == value, value >= Double(Int.min), value <= Double(Int.max) {
        return .int(Int(value))
    }
    return .double(value)
}

private func commandTimeout(params: [String: JSONValue], invoke: Int?, defaultMS: Int, maxMS: Int) -> TimeInterval {
    let requested = params["timeout_ms"]?.int ?? invoke ?? defaultMS
    let clamped = min(max(requested, 1), maxMS)
    return TimeInterval(clamped) / 1000
}

func commandFailure(_ error: Error) -> CommandResult {
    if let platform = error as? PlatformError {
        return .failure(platform.message)
    }
    return .failure("failed: command failed")
}

func optionalString(_ params: [String: JSONValue], _ key: String) throws -> String? {
    guard let value = params[key] else { return nil }
    guard let string = value.string else {
        throw PlatformError.invalidParams("\(key) must be a string")
    }
    return string
}

func optionalDouble(_ params: [String: JSONValue], _ key: String) throws -> Double? {
    guard let value = params[key] else { return nil }
    switch value {
    case .int(let number):
        return Double(number)
    case .double(let number):
        return number
    default:
        throw PlatformError.invalidParams("\(key) must be a number")
    }
}

private func requiredDouble(_ params: [String: JSONValue], _ key: String) throws -> Double? {
    try optionalDouble(params, key)
}

func optionalBool(_ params: [String: JSONValue], _ key: String) throws -> Bool? {
    guard let value = params[key] else { return nil }
    guard let flag = value.bool else {
        throw PlatformError.invalidParams("\(key) must be a boolean")
    }
    return flag
}

func optionalInt(_ params: [String: JSONValue], _ key: String) throws -> Int? {
    guard let value = params[key] else { return nil }
    switch value {
    case .int(let number):
        return number
    case .double(let number) where number.rounded() == number && number >= Double(Int.min) && number <= Double(Int.max):
        return Int(number)
    default:
        throw PlatformError.invalidParams("\(key) must be an integer")
    }
}

func optionalPositiveInt(_ params: [String: JSONValue], _ key: String) throws -> Int? {
    guard let value = try optionalInt(params, key) else { return nil }
    guard value > 0 else {
        throw PlatformError.invalidParams("\(key) must be positive")
    }
    return value
}

private func optionalUInt(_ params: [String: JSONValue], _ key: String) throws -> UInt32? {
    guard let value = try optionalInt(params, key) else { return nil }
    guard value >= 0, value <= Int(UInt32.max) else {
        throw PlatformError.invalidParams("\(key) is out of range")
    }
    return UInt32(value)
}
