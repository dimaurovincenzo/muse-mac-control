import Foundation
import MuseMacControlPlatform
import MuseProtocol

enum ActionBatch {
    static let maxSteps = 30
    static let maxDelayMS = 5_000
    static let maxTotalDelayMS = 15_000
    static let defaultTimeoutMS = 120_000
    static let maxTimeoutMS = 180_000
    static let allowedCommands: Set<String> = [
        "app.activate", "app.launch", "input.mouse", "input.keyboard",
        "ui.action", "window.list", "app.list", "ui.tree", "wait",
    ]

    static func spec() -> JSONValue {
        .object([
            "description": .string(
                "Run 1 to 30 UI steps in one invoke. Allowed commands: app.activate, app.launch, input.mouse, input.keyboard, ui.action, window.list, app.list, ui.tree, wait."
            ),
            "required": .object([
                "steps": field("array", "Step objects with command, optional params, and optional delay_ms."),
            ]),
            "optional": .object([
                "stop_on_error": field("boolean", "Stop at the first failed step. Default true."),
                "capture_after": field("boolean", "Run screen.capture after the steps."),
                "ui_tree_after": field("boolean", "Run ui.tree after the steps."),
                "capture_format": field("string", "jpeg, png, or webp for the post-batch capture."),
                "capture_display": field("integer", "Display id for the post-batch capture."),
                "capture_window_id": field("integer", "Window id for the post-batch capture."),
                "capture_max_bytes": field("integer", "Encoded byte cap for the post-batch capture."),
                "ui_tree_pid": field("integer", "Process id for the post-batch ui.tree."),
                "ui_tree_max_depth": field("integer", "max_depth for the post-batch ui.tree."),
                "timeout_ms": field("integer", "Batch deadline. Default 120000, max 180000."),
            ]),
            "timeout_ms": .int(maxTimeoutMS),
        ])
    }

    static func run(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
        do {
            let plan = try parse(params, invokeTimeout: timeoutMS)
            return try execute(plan)
        } catch let error as PlatformError {
            if case .failed(let detail) = error, detail == killSwitchError {
                return .failure(killSwitchError)
            }
            return commandFailure(error)
        } catch {
            return commandFailure(error)
        }
    }

    /// Shrinks a batch result until its `link.result` JSON stays inside the 256 KiB cap.
    static func fit(_ result: CommandResult) -> CommandResult {
        guard result.ok else { return result }
        var payload = result.payload
        if OutboundBudget.fits(.success(payload), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return .success(payload)
        }
        payload = trimIntermediate(payload)
        if OutboundBudget.fits(.success(payload), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return .success(payload)
        }
        payload = shrinkScreenshot(payload)
        if OutboundBudget.fits(.success(payload), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return .success(payload)
        }
        payload = shrinkTree(payload)
        if OutboundBudget.fits(.success(payload), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return .success(payload)
        }
        if payload["screenshot"] != nil {
            payload["screenshot"] = .object(["error": .string("omitted to stay under 256 KiB")])
        }
        if payload["ui_tree"] != nil {
            payload["ui_tree"] = .object(["error": .string("omitted to stay under 256 KiB")])
        }
        if OutboundBudget.fits(.success(payload), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return .success(payload)
        }
        payload["results"] = .array([])
        payload["trimmed"] = .bool(true)
        return OutboundBudget.enforce(.success(payload))
    }
}

private struct BatchStep {
    var command: String
    var params: [String: JSONValue]
    var delayMS: Int
}

private struct BatchPlan {
    var steps: [BatchStep]
    var stopOnError: Bool
    var captureAfter: [String: JSONValue]?
    var uiTreeAfter: [String: JSONValue]?
    var timeout: TimeInterval
}

private func parse(_ params: [String: JSONValue], invokeTimeout: Int?) throws -> BatchPlan {
    guard let rawSteps = params["steps"] else {
        throw PlatformError.illegalArgument("steps is required")
    }
    guard let steps = rawSteps.arrayValue else {
        throw PlatformError.illegalArgument("steps must be an array")
    }
    guard (1...ActionBatch.maxSteps).contains(steps.count) else {
        throw PlatformError.illegalArgument("steps must contain 1 to \(ActionBatch.maxSteps) items")
    }
    var parsed: [BatchStep] = []
    var totalDelay = 0
    for (index, value) in steps.enumerated() {
        guard let object = value.object else {
            throw PlatformError.illegalArgument("step \(index) must be an object")
        }
        guard let command = object["command"]?.string, !command.isEmpty else {
            throw PlatformError.illegalArgument("step \(index) command is required")
        }
        guard ActionBatch.allowedCommands.contains(command) else {
            throw PlatformError.illegalArgument("step \(index) command \(command) is not allowed")
        }
        let stepParams: [String: JSONValue]
        if let raw = object["params"] {
            guard let nested = raw.object else {
                throw PlatformError.illegalArgument("step \(index) params must be an object")
            }
            stepParams = nested
        } else {
            stepParams = [:]
        }
        let delay = try parseDelay(object, params: stepParams, command: command, index: index)
        totalDelay += delay
        if totalDelay > ActionBatch.maxTotalDelayMS {
            throw PlatformError.illegalArgument("total wait exceeds \(ActionBatch.maxTotalDelayMS) ms")
        }
        parsed.append(BatchStep(command: command, params: stepParams, delayMS: delay))
    }
    let stop = try optionalBool(params, "stop_on_error") ?? true
    return BatchPlan(
        steps: parsed,
        stopOnError: stop,
        captureAfter: try parseCaptureAfter(params),
        uiTreeAfter: try parseUITreeAfter(params),
        timeout: batchTimeout(params: params, invoke: invokeTimeout)
    )
}

private func parseDelay(
    _ step: [String: JSONValue],
    params: [String: JSONValue],
    command: String,
    index: Int
) throws -> Int {
    let raw = step["delay_ms"] ?? (command == "wait" ? params["delay_ms"] : nil)
    guard let raw else { return 0 }
    let value: Int
    switch raw {
    case .int(let number):
        value = number
    case .double(let number) where number.rounded() == number:
        value = Int(number)
    default:
        throw PlatformError.illegalArgument("step \(index) delay_ms must be an integer")
    }
    guard (0...ActionBatch.maxDelayMS).contains(value) else {
        throw PlatformError.illegalArgument("step \(index) delay_ms must be from 0 to \(ActionBatch.maxDelayMS)")
    }
    return value
}

private func parseCaptureAfter(_ params: [String: JSONValue]) throws -> [String: JSONValue]? {
    guard let enabled = try parseAfterFlag(params["capture_after"], name: "capture_after") else {
        return nil
    }
    var object = enabled.object ?? [:]
    if object["display_id"] == nil, let display = object["display"] {
        object["display_id"] = display
        object.removeValue(forKey: "display")
    }
    if object["format"] == nil, let format = try optionalString(params, "capture_format") {
        object["format"] = .string(format)
    }
    if object["display_id"] == nil, let display = try optionalInt(params, "capture_display") {
        object["display_id"] = .int(display)
    }
    if object["window_id"] == nil, let window = try optionalInt(params, "capture_window_id") {
        object["window_id"] = .int(window)
    }
    if object["max_bytes"] == nil, params["capture_max_bytes"] != nil {
        guard let bytes = try optionalInt(params, "capture_max_bytes"), bytes > 0 else {
            throw PlatformError.illegalArgument("capture_max_bytes must be a positive integer")
        }
        object["max_bytes"] = .int(bytes)
    }
    if let maxBytes = object["max_bytes"] {
        guard case .int(let bytes) = maxBytes, bytes > 0 else {
            throw PlatformError.illegalArgument("capture_after max_bytes must be a positive integer")
        }
    }
    return object
}

private func parseUITreeAfter(_ params: [String: JSONValue]) throws -> [String: JSONValue]? {
    guard let enabled = try parseAfterFlag(params["ui_tree_after"], name: "ui_tree_after") else {
        return nil
    }
    var object = enabled.object ?? [:]
    if object["pid"] == nil, let pid = try optionalInt(params, "ui_tree_pid") {
        object["pid"] = .int(pid)
    }
    if object["max_depth"] == nil, let depth = try optionalInt(params, "ui_tree_max_depth") {
        object["max_depth"] = .int(depth)
    }
    return object
}

private struct AfterFlag {
    var object: [String: JSONValue]?
}

private func parseAfterFlag(_ value: JSONValue?, name: String) throws -> AfterFlag? {
    guard let value else { return nil }
    if let flag = value.bool {
        return flag ? AfterFlag(object: nil) : nil
    }
    if let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        if text == "true" { return AfterFlag(object: nil) }
        if text == "false" { return nil }
    }
    if let object = value.object {
        return AfterFlag(object: object)
    }
    throw PlatformError.illegalArgument("\(name) must be a boolean")
}

private func batchTimeout(params: [String: JSONValue], invoke: Int?) -> TimeInterval {
    let requested = params["timeout_ms"]?.int ?? invoke ?? ActionBatch.defaultTimeoutMS
    let clamped = min(max(requested, 1), ActionBatch.maxTimeoutMS)
    return TimeInterval(clamped) / 1000
}

private func execute(_ plan: BatchPlan) throws -> CommandResult {
    let started = Date()
    let deadline = started.addingTimeInterval(plan.timeout)
    var results: [JSONValue] = []
    var stoppedOnError = false
    for (index, step) in plan.steps.enumerated() {
        try checkGate(deadline: deadline)
        let stepStarted = Date()
        let outcome = try runStep(step, remaining: remainingMS(until: deadline), deadline: deadline)
        if step.delayMS > 0, step.command != "wait" {
            try sleepMS(step.delayMS, deadline: deadline)
        }
        let ms = max(0, Int((Date().timeIntervalSince(stepStarted) * 1000).rounded()))
        results.append(.object(stepRecord(index: index, command: step.command, outcome: outcome, ms: ms)))
        if !outcome.ok, plan.stopOnError {
            stoppedOnError = true
            break
        }
    }
    var payload: [String: JSONValue] = [
        "steps_executed": .int(results.count),
        "steps_total": .int(plan.steps.count),
        "total_ms": .int(max(0, Int((Date().timeIntervalSince(started) * 1000).rounded()))),
        "stopped_on_error": .bool(stoppedOnError),
        "results": .array(results),
    ]
    if let capture = plan.captureAfter {
        try checkGate(deadline: deadline)
        payload["screenshot"] = postCapture(capture, remaining: remainingMS(until: deadline))
    }
    if let tree = plan.uiTreeAfter {
        try checkGate(deadline: deadline)
        payload["ui_tree"] = postTree(tree, remaining: remainingMS(until: deadline))
    }
    payload["total_ms"] = .int(max(0, Int((Date().timeIntervalSince(started) * 1000).rounded())))
    return ActionBatch.fit(.success(payload))
}

private enum StepOutcome {
    case success([String: JSONValue])
    case failure(String)

    var ok: Bool {
        if case .success = self { return true }
        return false
    }
}

private func runStep(_ step: BatchStep, remaining: Int, deadline: Date) throws -> StepOutcome {
    if step.command == "wait" {
        try sleepMS(step.delayMS, deadline: deadline)
        return .success(["waited_ms": .int(step.delayMS)])
    }
    let result = CommandRegistry.execute(
        command: step.command,
        params: step.params,
        timeoutMS: remaining,
        chatSession: nil
    )
    if result.ok {
        return .success(result.payload)
    }
    return .failure(result.error ?? "command failed")
}

private func stepRecord(index: Int, command: String, outcome: StepOutcome, ms: Int) -> [String: JSONValue] {
    var record: [String: JSONValue] = [
        "index": .int(index),
        "command": .string(command),
        "ok": .bool(outcome.ok),
        "ms": .int(ms),
    ]
    switch outcome {
    case .success(let payload):
        record["payload"] = .object(payload)
    case .failure(let message):
        record["error"] = .string(message)
    }
    return record
}

private func postCapture(_ params: [String: JSONValue], remaining: Int) -> JSONValue {
    var captureParams = params
    if captureParams["format"] == nil {
        captureParams["format"] = .string("jpeg")
    }
    let result = CommandRegistry.execute(
        command: "screen.capture",
        params: captureParams,
        timeoutMS: remaining,
        chatSession: nil
    )
    if result.ok {
        return .object(result.payload)
    }
    return .object(["error": .string(result.error ?? "screen.capture failed")])
}

private func postTree(_ params: [String: JSONValue], remaining: Int) -> JSONValue {
    let result = CommandRegistry.execute(
        command: "ui.tree",
        params: params,
        timeoutMS: remaining,
        chatSession: nil
    )
    if result.ok {
        return .object(result.payload)
    }
    return .object(["error": .string(result.error ?? "ui.tree failed")])
}

private func checkGate(deadline: Date) throws {
    if KillSwitch.shared.currentValue() {
        throw PlatformError.failed(killSwitchError)
    }
    if Date() >= deadline {
        throw PlatformError.timedOut
    }
}

private func remainingMS(until deadline: Date) -> Int {
    max(1, Int((deadline.timeIntervalSinceNow * 1000).rounded()))
}

private func sleepMS(_ ms: Int, deadline: Date) throws {
    var remaining = ms
    while remaining > 0 {
        try checkGate(deadline: deadline)
        let slice = min(remaining, 25)
        Thread.sleep(forTimeInterval: TimeInterval(slice) / 1000)
        remaining -= slice
    }
    try checkGate(deadline: deadline)
}

private func trimIntermediate(_ payload: [String: JSONValue]) -> [String: JSONValue] {
    guard let results = payload["results"]?.arrayValue else { return payload }
    var copy = payload
    copy["results"] = .array(results.map { item in
        guard var record = item.object else { return item }
        if record["payload"] != nil {
            record["payload"] = .object(["trimmed": .bool(true)])
        }
        return .object(record)
    })
    return copy
}

private func shrinkScreenshot(_ payload: [String: JSONValue]) -> [String: JSONValue] {
    guard var shot = payload["screenshot"]?.object, shot["image_base64"] != nil else { return payload }
    var copy = payload
    if let encoded = shot["image_base64"]?.string, encoded.count > 8_000 {
        shot["image_base64"] = .string(String(encoded.prefix(8_000)))
        shot["truncated"] = .bool(true)
        copy["screenshot"] = .object(shot)
        if OutboundBudget.fits(.success(copy), budget: MuseLimits.linkControlMaxOutboundBytes) {
            return copy
        }
    }
    copy["screenshot"] = .object(["error": .string("omitted to stay under 256 KiB")])
    return copy
}

private func shrinkTree(_ payload: [String: JSONValue]) -> [String: JSONValue] {
    guard payload["ui_tree"] != nil else { return payload }
    var copy = payload
    copy["ui_tree"] = .object(["truncated": .bool(true), "error": .string("omitted to stay under 256 KiB")])
    return copy
}
