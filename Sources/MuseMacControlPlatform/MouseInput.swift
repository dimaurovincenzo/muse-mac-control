import CoreGraphics
import Foundation

public struct MouseRequest: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable {
        case move
        case click
        case doubleClick
        case tripleClick
        case rightClick
        case middleClick
        case down
        case up
        case drag
        case scroll
    }

    public enum Button: Sendable, Equatable {
        case left
        case right
        case middle
    }

    public enum ScrollUnit: String, Sendable, Equatable {
        case pixel
        case line
    }

    public var action: Action
    public var x: Double?
    public var y: Double?
    public var fromX: Double?
    public var fromY: Double?
    public var toX: Double?
    public var toY: Double?
    public var deltaX: Int
    public var deltaY: Int
    public var scrollUnit: ScrollUnit
    public var button: Button?
    public var modifiers: CGEventFlags
    public var imageMapping: ImageMapping?

    public init(
        action: Action,
        x: Double? = nil,
        y: Double? = nil,
        fromX: Double? = nil,
        fromY: Double? = nil,
        toX: Double? = nil,
        toY: Double? = nil,
        deltaX: Int = 0,
        deltaY: Int = 0,
        scrollUnit: ScrollUnit = .line,
        button: Button? = nil,
        modifiers: CGEventFlags = [],
        imageMapping: ImageMapping? = nil
    ) {
        self.action = action
        self.x = x
        self.y = y
        self.fromX = fromX
        self.fromY = fromY
        self.toX = toX
        self.toY = toY
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.scrollUnit = scrollUnit
        self.button = button
        self.modifiers = modifiers
        self.imageMapping = imageMapping
    }
}

public struct MouseStep: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case move
        case down(clickState: Int64)
        case up(clickState: Int64)
        case drag
        case scroll(deltaX: Int, deltaY: Int, unit: MouseRequest.ScrollUnit)
    }

    public var kind: Kind
    public var position: CGPoint?
    public var button: MouseRequest.Button
    public var flags: CGEventFlags

    public init(kind: Kind, position: CGPoint?, button: MouseRequest.Button, flags: CGEventFlags) {
        self.kind = kind
        self.position = position
        self.button = button
        self.flags = flags
    }
}

public enum MouseInput {
    public static func plan(_ request: MouseRequest) throws -> [MouseStep] {
        let button = resolvedButton(request)
        let flags = request.modifiers
        switch request.action {
        case .move, .click, .doubleClick, .tripleClick, .rightClick, .middleClick, .down, .up:
            let point = try requiredPoint(x: request.x, y: request.y, mapping: request.imageMapping)
            return pointSteps(action: request.action, point: point, button: button, flags: flags)
        case .drag:
            let from = try requiredPoint(x: request.fromX, y: request.fromY, mapping: request.imageMapping, label: "from_x and from_y")
            let to = try requiredPoint(x: request.toX, y: request.toY, mapping: request.imageMapping, label: "to_x and to_y")
            return dragSteps(from: from, to: to, button: button, flags: flags)
        case .scroll:
            if request.deltaX == 0, request.deltaY == 0 {
                throw PlatformError.invalidParams("delta_x or delta_y is required")
            }
            var steps: [MouseStep] = []
            if let x = request.x, let y = request.y {
                let point = try quartzPoint(x: x, y: y, mapping: request.imageMapping)
                steps.append(MouseStep(kind: .move, position: point, button: button, flags: flags))
            } else if request.x != nil || request.y != nil {
                throw PlatformError.invalidParams("x and y are required together")
            }
            let position = steps.last?.position
            steps.append(
                MouseStep(
                    kind: .scroll(deltaX: request.deltaX, deltaY: request.deltaY, unit: request.scrollUnit),
                    position: position,
                    button: button,
                    flags: flags
                )
            )
            return steps
        }
    }

    /// Builds events. Does not post them.
    public static func makeEvents(_ steps: [MouseStep]) -> [CGEvent] {
        steps.compactMap(makeEvent)
    }

    public static func post(_ events: [CGEvent]) {
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }
}

private func resolvedButton(_ request: MouseRequest) -> MouseRequest.Button {
    switch request.action {
    case .rightClick:
        return .right
    case .middleClick:
        return .middle
    default:
        return request.button ?? .left
    }
}

private func requiredPoint(
    x: Double?,
    y: Double?,
    mapping: ImageMapping?,
    label: String = "x and y"
) throws -> CGPoint {
    guard let x, let y else {
        throw PlatformError.invalidParams("\(label) are required")
    }
    return try quartzPoint(x: x, y: y, mapping: mapping)
}

private func quartzPoint(x: Double, y: Double, mapping: ImageMapping?) throws -> CGPoint {
    let point = CGPoint(x: x, y: y)
    guard let mapping else { return point }
    guard mapping.imageWidth > 0, mapping.imageHeight > 0,
          mapping.logicalBounds.width > 0, mapping.logicalBounds.height > 0 else {
        throw PlatformError.invalidParams("from_image bounds are invalid")
    }
    return CoordinateMapper.quartzPoint(fromImage: point, mapping: mapping)
}

private func pointSteps(
    action: MouseRequest.Action,
    point: CGPoint,
    button: MouseRequest.Button,
    flags: CGEventFlags
) -> [MouseStep] {
    var steps = [MouseStep(kind: .move, position: point, button: button, flags: flags)]
    let clicks: Int64
    switch action {
    case .move:
        return steps
    case .down:
        steps.append(MouseStep(kind: .down(clickState: 1), position: point, button: button, flags: flags))
        return steps
    case .up:
        steps.append(MouseStep(kind: .up(clickState: 1), position: point, button: button, flags: flags))
        return steps
    case .doubleClick:
        clicks = 2
    case .tripleClick:
        clicks = 3
    default:
        clicks = 1
    }
    for click in 1...clicks {
        steps.append(MouseStep(kind: .down(clickState: click), position: point, button: button, flags: flags))
        steps.append(MouseStep(kind: .up(clickState: click), position: point, button: button, flags: flags))
    }
    return steps
}

private func dragSteps(
    from: CGPoint,
    to: CGPoint,
    button: MouseRequest.Button,
    flags: CGEventFlags
) -> [MouseStep] {
    // ponytail: linear steps, capped at 50. A timed event source would be the upgrade for human-looking drags.
    let distance = hypot(to.x - from.x, to.y - from.y)
    let segments = min(50, max(1, Int((distance / 12).rounded(.up))))
    var steps = [
        MouseStep(kind: .move, position: from, button: button, flags: flags),
        MouseStep(kind: .down(clickState: 1), position: from, button: button, flags: flags),
    ]
    if segments == 1 {
        steps.append(MouseStep(kind: .drag, position: to, button: button, flags: flags))
    } else {
        for index in 1...segments {
            let t = CGFloat(index) / CGFloat(segments)
            let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            steps.append(MouseStep(kind: .drag, position: point, button: button, flags: flags))
        }
    }
    steps.append(MouseStep(kind: .up(clickState: 1), position: to, button: button, flags: flags))
    return steps
}

private func makeEvent(_ step: MouseStep) -> CGEvent? {
    switch step.kind {
    case .scroll(let deltaX, let deltaY, let unit):
        let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: unit == .pixel ? .pixel : .line,
            wheelCount: 2,
            wheel1: Int32(clamping: deltaY),
            wheel2: Int32(clamping: deltaX),
            wheel3: 0
        )
        guard let event else { return nil }
        if unit == .pixel {
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(deltaY))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(deltaX))
        }
        apply(step, to: event)
        return event
    case .move:
        return mouseEvent(type: .mouseMoved, step: step)
    case .down(let clickState):
        guard let event = mouseEvent(type: downType(step.button), step: step) else { return nil }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        return event
    case .up(let clickState):
        guard let event = mouseEvent(type: upType(step.button), step: step) else { return nil }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        return event
    case .drag:
        guard let event = mouseEvent(type: dragType(step.button), step: step) else { return nil }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        return event
    }
}

private func mouseEvent(type: CGEventType, step: MouseStep) -> CGEvent? {
    let position = step.position ?? .zero
    guard let event = CGEvent(
        mouseEventSource: nil,
        mouseType: type,
        mouseCursorPosition: position,
        mouseButton: cgButton(step.button)
    ) else {
        return nil
    }
    apply(step, to: event)
    event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber(step.button)))
    return event
}

private func apply(_ step: MouseStep, to event: CGEvent) {
    event.flags = step.flags
    if let position = step.position {
        event.location = position
    }
}

private func cgButton(_ button: MouseRequest.Button) -> CGMouseButton {
    switch button {
    case .left: .left
    case .right: .right
    case .middle: .center
    }
}

private func buttonNumber(_ button: MouseRequest.Button) -> Int {
    switch button {
    case .left: 0
    case .right: 1
    case .middle: 2
    }
}

private func downType(_ button: MouseRequest.Button) -> CGEventType {
    switch button {
    case .left: .leftMouseDown
    case .right: .rightMouseDown
    case .middle: .otherMouseDown
    }
}

private func upType(_ button: MouseRequest.Button) -> CGEventType {
    switch button {
    case .left: .leftMouseUp
    case .right: .rightMouseUp
    case .middle: .otherMouseUp
    }
}

private func dragType(_ button: MouseRequest.Button) -> CGEventType {
    switch button {
    case .left: .leftMouseDragged
    case .right: .rightMouseDragged
    case .middle: .otherMouseDragged
    }
}
