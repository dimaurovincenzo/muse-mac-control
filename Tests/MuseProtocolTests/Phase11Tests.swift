import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseMacControlPlatform
@testable import MuseProtocol

struct Phase11Tests {
    @Test func typeTextDelayBounds() throws {
        #expect(try parseTypeDelay([:]) == 10)
        #expect(try parseTypeDelay(["delay_ms": .int(0)]) == 0)
        #expect(try parseTypeDelay(["delay_ms": .int(200)]) == 200)
        #expect(throws: PlatformError.self) {
            try parseTypeDelay(["delay_ms": .int(-1)])
        }
        #expect(throws: PlatformError.self) {
            try parseTypeDelay(["delay_ms": .int(201)])
        }
        let parsed = try parseKeyboardRequest([
            "action": .string("type_text"),
            "text": .string("25+17="),
            "delay_ms": .int(0),
        ])
        #expect(parsed.delayMS == 0)
        let rejected = CommandRegistry.run(
            command: "input.keyboard",
            params: [
                "action": .string("type_text"),
                "text": .string("25+17="),
                "delay_ms": .int(201),
            ],
            timeoutMS: nil
        )
        #expect(rejected.error == "invalid_params: delay_ms must be from 0 to 200")
    }

    @Test func batchCaptureAfterAcceptsBooleanAndFlatTuning() {
        let batch = CommandRegistry.specs()["action.batch"]?.object
        let optional = batch?["optional"]?.object ?? [:]
        #expect(optional["capture_after"]?.object?["type"] == .string("boolean"))
        #expect(optional["ui_tree_after"]?.object?["type"] == .string("boolean"))
        #expect(optional["capture_format"]?.object?["type"] == .string("string"))
        #expect(optional["capture_display"]?.object?["type"] == .string("integer"))
        #expect(optional["capture_window_id"]?.object?["type"] == .string("integer"))
        #expect(optional["capture_max_bytes"]?.object?["type"] == .string("integer"))
        #expect(optional["ui_tree_pid"]?.object?["type"] == .string("integer"))
        #expect(optional["ui_tree_max_depth"]?.object?["type"] == .string("integer"))

        let flagged = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([.object(["command": .string("app.list")])]),
                "capture_after": .bool(true),
                "capture_format": .string("jpeg"),
                "ui_tree_after": .bool(false),
            ],
            timeoutMS: 15_000
        )
        #expect(flagged.ok, "\(flagged.error ?? "")")
        #expect(flagged.payload["screenshot"] != nil)
        #expect(flagged.payload["ui_tree"] == nil)

        let asString = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([.object(["command": .string("app.list")])]),
                "capture_after": .string("true"),
            ],
            timeoutMS: 15_000
        )
        #expect(asString.ok, "\(asString.error ?? "")")
        #expect(asString.payload["screenshot"] != nil)

        let asObject = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([.object(["command": .string("app.list")])]),
                "capture_after": .object(["format": .string("jpeg")]),
                "ui_tree_after": .object(["max_depth": .int(1)]),
            ],
            timeoutMS: 15_000
        )
        #expect(asObject.ok, "\(asObject.error ?? "")")
        #expect(asObject.payload["screenshot"] != nil)
        #expect(asObject.payload["ui_tree"] != nil)
    }

    @Test func commandsV2SchemasUsePrimitiveTypes() {
        let allowed: Set<String> = ["string", "integer", "number", "boolean", "array", "object"]
        let specs = CommandRegistry.specs()
        #expect(specs.count == 23)
        #expect(specs["device.guide"] != nil)
        for (name, specValue) in specs {
            guard let spec = specValue.object else {
                Issue.record("\(name) spec is not an object")
                continue
            }
            #expect((spec["description"]?.string ?? "").isEmpty == false, "\(name) description")
            guard let required = spec["required"]?.object, let optional = spec["optional"]?.object else {
                Issue.record("\(name) missing required/optional")
                continue
            }
            for (field, value) in required.merging(optional, uniquingKeysWith: { current, _ in current }) {
                let type = value.object?["type"]?.string ?? ""
                #expect(allowed.contains(type), "\(name).\(field) type \(type)")
                #expect((value.object?["description"]?.string ?? "").isEmpty == false, "\(name).\(field) description")
            }
        }
        let keyboard = specs["input.keyboard"]?.object?["optional"]?.object
        #expect(keyboard?["delay_ms"]?.object?["type"] == .string("integer"))
        let batch = specs["action.batch"]?.object?["optional"]?.object
        #expect(batch?["capture_after"]?.object?["type"] == .string("boolean"))
        #expect(batch?["ui_tree_after"]?.object?["type"] == .string("boolean"))
    }

    @Test func deviceGuideReturnsMarkdownWithinLimit() throws {
        let spec = try #require(CommandRegistry.specs()["device.guide"]?.object)
        #expect(spec["required"]?.object?.isEmpty == true)
        #expect(spec["optional"]?.object?.isEmpty == true)
        let result = CommandRegistry.run(command: "device.guide", params: [:], timeoutMS: nil)
        #expect(result.ok)
        #expect(result.payload["format"] == .string("markdown"))
        let guide = try #require(result.payload["guide"]?.string)
        #expect(guide.hasPrefix("# "))
        #expect(guide.contains("action.batch"))
        #expect(guide.contains("capture_after"))
        #expect(guide.contains("ui.tree"))
        #expect(guide.contains("screen.send_to_chat"))
        #expect(guide.contains("screen.capture"))
        #expect(guide.contains("256 KiB"))
        #expect(guide.contains("30"))
        #expect(guide.contains("Kill Switch"))
        #expect(guide.contains("Pause"))
        #expect(guide.contains("Control Panel"))
        #expect(guide.contains("no global hotkey"))
        #expect(guide.contains("kill_switch_active"))
        #expect(!guide.contains("Cmd+Option+Ctrl+Esc"))
        let bytes = guide.utf8.count
        #expect(bytes > 0)
        #expect(bytes <= 4096)
        #expect(DeviceGuide.markdown.utf8.count == bytes)
        #expect(CommandRegistry.capabilityCount == 23)
    }
}
