import ApplicationServices
import CoreGraphics
import Foundation
import MuseProtocol
import Testing
@testable import MuseMacControlCore
@testable import MuseMacControlPlatform

struct AccessibilityTests {
    @Test func serializationOmitsEmptyFieldsAndTruncatesValues() throws {
        let button = MockAXNode(
            role: "AXButton",
            subrole: "AXCloseButton",
            title: "Close",
            valueText: String(repeating: "v", count: 300),
            enabled: false,
            focused: false,
            frame: CGRect(x: 1.5, y: 2, width: 10, height: 4),
            actions: ["AXPress"]
        )
        let bare = MockAXNode(role: "AXGroup")
        let window = MockAXNode(role: "AXWindow", children: [button, bare])
        let payload = try takeSnapshot(window, rootRef: "w0", maxDepth: 6, maxNodes: 20, maxBytes: 20_000)
        #expect(payload["truncated"] == .bool(false))
        #expect(payload["truncation_reason"] == nil)
        #expect(payload["node_count"] == .int(3))
        #expect(payload["app"]?.object?["pid"] == .int(1))
        #expect(payload["app"]?.object?["app_name"] == .string("Mock"))

        let tree = try object(payload["tree"])
        #expect(tree["ref"] == .string("w0"))
        #expect(tree["role"] == .string("AXWindow"))
        #expect(tree["title"] == nil)
        let children = try array(tree["children"])
        #expect(children.count == 2)

        let encodedButton = try object(children[0])
        #expect(encodedButton["ref"] == .string("w0/b0"))
        #expect(encodedButton["subrole"] == .string("AXCloseButton"))
        #expect(encodedButton["title"] == .string("Close"))
        #expect(encodedButton["value"]?.string?.count == 256)
        #expect(encodedButton["value"]?.string == String(repeating: "v", count: 256))
        #expect(encodedButton["enabled"] == .bool(false))
        #expect(encodedButton["focused"] == .bool(false))
        #expect(encodedButton["description"] == nil)
        #expect(encodedButton["identifier"] == nil)
        #expect(encodedButton["frame"]?.object?["x"] == .double(1.5))
        #expect(encodedButton["frame"]?.object?["y"] == .int(2))
        #expect(encodedButton["actions"] == .array([.string("AXPress")]))
        #expect(encodedButton["children"] == nil)

        let encodedBare = try object(children[1])
        #expect(encodedBare["ref"] == .string("w0/g1"))
        #expect(encodedBare["role"] == .string("AXGroup"))
        #expect(encodedBare["title"] == nil)
        #expect(encodedBare["value"] == nil)
        #expect(encodedBare["enabled"] == nil)
        #expect(encodedBare["focused"] == nil)
        #expect(encodedBare["frame"] == nil)
        #expect(encodedBare["actions"] == nil)
        #expect(encodedBare["children"] == nil)
        #expect(countJSON(payload["tree"] ?? .null) == 3)
    }

    @Test func interactiveOnlyPrunesEmptyContainersWithoutRenumbering() throws {
        let emptyGroup = MockAXNode(role: "AXGroup")
        let emptyText = MockAXNode(role: "AXStaticText", title: "")
        let hello = MockAXNode(role: "AXStaticText", title: "Hello")
        let go = MockAXNode(role: "AXButton", title: "Go")
        let keptGroup = MockAXNode(role: "AXGroup", children: [go, emptyText, hello])
        let stop = MockAXNode(role: "AXButton", title: "Stop")
        let window = MockAXNode(role: "AXWindow", title: "Doc", children: [emptyGroup, keptGroup, stop])

        let payload = try takeSnapshot(window, rootRef: "w0", interactiveOnly: true)
        let tree = try object(payload["tree"])
        let children = try array(tree["children"])
        #expect(children.count == 2)
        let group = try object(children[0])
        #expect(group["ref"] == .string("w0/g1"))
        let nested = try array(group["children"])
        #expect(nested.count == 2)
        #expect(try object(nested[0])["ref"] == .string("w0/g1/b0"))
        #expect(try object(nested[1])["ref"] == .string("w0/g1/s2"))
        #expect(try object(nested[1])["title"] == .string("Hello"))
        #expect(try object(children[1])["ref"] == .string("w0/b2"))
        #expect(payload["node_count"] == .int(5))
    }

    @Test func budgetsDropDeepestNodesAndClampBytes() throws {
        #expect(AXLimits.byteCap < 220_000)
        #expect(AXLimits.byteCap < MuseLimits.linkControlMaxOutboundBytes)
        let parsed = try parseUITreeRequest(["max_bytes": .int(500_000)], timeoutMS: nil)
        #expect(parsed.maxBytes == AXLimits.byteCap)

        let deep = makeDepth(levels: 4, breadth: 3)
        let depthPayload = try takeSnapshot(deep, rootRef: "w0", maxDepth: 2, maxNodes: 600, maxBytes: 200_000)
        #expect(depthPayload["truncated"] == .bool(true))
        #expect(depthPayload["truncation_reason"] == .string("max_depth"))
        #expect(depthPayload["node_count"] == .int(4))
        let depthChildren = try array(try object(depthPayload["tree"])["children"])
        #expect(depthChildren.count == 3)
        #expect(try object(depthChildren[0])["children"] == nil)

        let wide = makeDepth(levels: 4, breadth: 3)
        let nodePayload = try takeSnapshot(wide, rootRef: "w0", maxDepth: 12, maxNodes: 15, maxBytes: 200_000)
        #expect(nodePayload["truncated"] == .bool(true))
        #expect(nodePayload["truncation_reason"] == .string("max_nodes"))
        #expect(nodePayload["node_count"] == .int(15))
        #expect(countJSON(nodePayload["tree"] ?? .null) == 15)

        let fat = makeFatTree(count: 400, title: String(repeating: "q", count: 500))
        #expect(mockCount(fat) == 400)
        let tight = try takeSnapshot(fat, rootRef: "w0", maxDepth: 12, maxNodes: 600, maxBytes: 8_000)
        let tightBytes = try resultBytes(tight)
        #expect(tightBytes <= 8_000)
        #expect(tightBytes < MuseLimits.linkControlMaxOutboundBytes)
        #expect(tight["truncated"] == .bool(true))
        #expect(tight["truncation_reason"] == .string("max_bytes"))
        #expect((tight["node_count"]?.int ?? 0) >= 1)
        #expect((tight["node_count"]?.int ?? 400) < 400)
        #expect(try object(tight["tree"])["ref"] == .string("w0"))

        let clamped = try takeSnapshot(fat, rootRef: "w0", maxDepth: 12, maxNodes: 600, maxBytes: 500_000)
        let clampedBytes = try resultBytes(clamped)
        #expect(clampedBytes <= AXLimits.byteCap)
        #expect(clampedBytes <= 500_000)
        #expect(clampedBytes < MuseLimits.linkControlMaxOutboundBytes)
        #expect(clamped["truncated"] == .bool(true))
        #expect(clamped["truncation_reason"] == .string("max_bytes"))
        #expect((clamped["node_count"]?.int ?? 0) <= 600)
    }

    @Test func refsRoundTripAndRejectStaleOrInvalidPaths() throws {
        let sample = sampleApp()
        let payload = try takeSnapshot(sample.app, rootRef: AXRef.application, maxDepth: 8, maxNodes: 50, maxBytes: 50_000)
        let button = findRef("w0/c2/b1", in: payload["tree"] ?? .null)
        #expect(button?["title"] == .string("Go"))

        let resolved = try AXTargetResolver.resolve(
            ref: "w0/c2/b1",
            app: sample.app,
            window: nil,
            deadline: later
        )
        #expect(resolved.axMatches(sample.button))

        let scoped = try AXTargetResolver.resolve(
            ref: "w0/c2/b1",
            app: sample.app,
            window: sample.window,
            deadline: later
        )
        #expect(scoped.axMatches(sample.button))

        expectError("not_found: ref w0/c2/b1") {
            _ = try AXTargetResolver.resolve(
                ref: "w0/c2/b1",
                app: sample.app,
                window: sample.otherWindow,
                deadline: later
            )
        }

        sample.button.role = "AXCheckBox"
        expectError("stale_ref: w0/c2/b1") {
            _ = try AXTargetResolver.resolve(ref: "w0/c2/b1", app: sample.app, window: nil, deadline: later)
        }
        sample.button.role = "AXButton"
        expectError("not_found: ref w0/c2/b9") {
            _ = try AXTargetResolver.resolve(ref: "w0/c2/b9", app: sample.app, window: nil, deadline: later)
        }
        expectError("invalid_params: ref is invalid") {
            _ = try AXRef.parse("not a ref")
        }
        expectError("invalid_params: ref is invalid") {
            _ = try AXRef.parse("w00")
        }

        let menu = MockAXNode(role: "AXMenuBar")
        let titled = MockAXNode(role: "AXWindow", title: "Editor")
        let palette = MockAXNode(role: "AXWindow", title: "Palette")
        let host = MockAXNode(role: "AXApplication", children: [menu, titled, palette])
        let first = try AXWindowSelector.select(app: host, title: nil, index: 0)
        #expect(first?.ref == "w1")
        #expect(first?.windowIndex == 0)
        let byTitle = try AXWindowSelector.select(app: host, title: "EDIT", index: nil)
        #expect(byTitle?.node.axMatches(titled) == true)
        expectError("not_found: window") {
            _ = try AXWindowSelector.select(app: host, title: "missing", index: nil)
        }

        expectError("timeout: accessibility request exceeded the deadline") {
            _ = try takeSnapshot(sample.app, deadline: Date().addingTimeInterval(-1))
        }
    }

    @Test func queryAndFocusedResolveOnTheMock() throws {
        let save = MockAXNode(role: "AXButton", title: "Save", identifier: "save-1", actions: ["AXPress"])
        let draft = MockAXNode(role: "AXButton", title: "Save draft", identifier: "save-2", actions: ["AXPress"])
        let label = MockAXNode(role: "AXStaticText", title: "Save")
        let box = MockAXNode(
            role: "AXCheckBox",
            title: "Save",
            focused: true,
            actions: ["AXPress"]
        )
        let editor = MockAXNode(role: "AXWindow", title: "Editor", children: [save, draft, label, box])
        let outside = MockAXNode(role: "AXButton", title: "Save", identifier: "outside", actions: ["AXPress"])
        let palette = MockAXNode(role: "AXWindow", title: "Palette", children: [outside])
        let app = MockAXNode(role: "AXApplication", children: [editor, palette])

        let exact = try AXTargetResolver.query(AXQuery(role: "AXButton", title: "Save", titleContains: nil, identifier: nil, index: 0), root: app, rootRef: "app", deadline: later)
        #expect(exact.node.axMatches(save))
        #expect(exact.ref == "w0/b0")

        let contains = try AXTargetResolver.query(AXQuery(role: nil, title: nil, titleContains: "SAVE", identifier: nil, index: 1), root: app, rootRef: "app", deadline: later)
        #expect(contains.node.axMatches(draft))

        let identified = try AXTargetResolver.query(AXQuery(role: nil, title: nil, titleContains: nil, identifier: "save-2", index: 0), root: app, rootRef: "app", deadline: later)
        #expect(identified.node.axMatches(draft))
        #expect(identified.ref == "w0/b1")

        let focused = try AXTargetResolver.focused(app: app, scope: app, rootRef: "app", deadline: later)
        #expect(focused.node.axMatches(box))
        #expect(focused.ref == "w0/k3")

        let scoped = try AXTargetResolver.query(AXQuery(role: "AXButton", title: "Save", titleContains: nil, identifier: nil, index: 0), root: editor, rootRef: "w0", deadline: later)
        #expect(scoped.node.axMatches(save))
        expectError("not_found: query") {
            _ = try AXTargetResolver.query(
                AXQuery(role: "AXButton", title: "Save", titleContains: nil, identifier: nil, index: 1),
                root: editor,
                rootRef: "w0",
                deadline: later
            )
        }
        expectError("not_found: query") {
            _ = try AXTargetResolver.query(
                AXQuery(role: "AXButton", title: "save", titleContains: nil, identifier: nil, index: 0),
                root: app,
                rootRef: "app",
                deadline: later
            )
        }
        expectError("not_found: focused element") {
            _ = try AXTargetResolver.focused(app: app, scope: palette, rootRef: "w1", deadline: later)
        }

        let focusedPayload = try takeSnapshot(app, focusedOnly: true)
        #expect(focusedPayload["node_count"] == .int(1))
        #expect(try object(focusedPayload["tree"])["ref"] == .string("w0/k3"))
        #expect(try object(focusedPayload["tree"])["role"] == .string("AXCheckBox"))
        #expect(try object(focusedPayload["tree"])["children"] == nil)
    }

    @Test func actionMappingParametersAndAXErrors() throws {
        #expect(AXUIAction.press.systemAction == "AXPress")
        #expect(AXUIAction.raise.systemAction == "AXRaise")
        #expect(AXUIAction.confirm.systemAction == "AXConfirm")
        #expect(AXUIAction.cancel.systemAction == "AXCancel")
        #expect(AXUIAction.showMenu.systemAction == "AXShowMenu")
        #expect(AXUIAction.perform("AXIncrement").systemAction == "AXIncrement")
        #expect(AXUIAction.focus.systemAttribute == AXAttr.focused)
        #expect(AXUIAction.setValue(.string("a")).systemAttribute == AXAttr.value)
        #expect(AXUIAction.moveWindow(x: 1, y: 2).systemAttribute == AXAttr.position)
        #expect(AXUIAction.resizeWindow(width: 3, height: 4).systemAttribute == AXAttr.size)

        let window = MockAXNode(
            role: "AXWindow",
            title: "Editor",
            frame: CGRect(x: 0, y: 0, width: 20, height: 10),
            actions: ["AXRaise"]
        )
        let button = MockAXNode(
            role: "AXButton",
            title: "Save",
            frame: CGRect(x: 3, y: 4, width: 5, height: 6),
            actions: ["AXPress", "AXRaise", "AXConfirm", "AXCancel", "AXShowMenu", "AXIncrement"]
        )
        window.children = [button]

        let pressed: [String: JSONValue] = try AXActionEngine.perform(.press, on: button, ref: "w0/b0")
        #expect(button.performed == ["AXPress"])
        #expect(pressed["ok"] == JSONValue.bool(true))
        #expect(pressed["action"] == JSONValue.string("press"))
        #expect(pressed["target_role"] == JSONValue.string("AXButton"))
        #expect(pressed["target_title"] == JSONValue.string("Save"))
        #expect(pressed["ref"] == JSONValue.string("w0/b0"))
        #expect(pressed["frame"]?.object?["x"] == JSONValue.int(3))

        _ = try AXActionEngine.perform(.raise, on: button, ref: nil)
        _ = try AXActionEngine.perform(.confirm, on: button, ref: nil)
        _ = try AXActionEngine.perform(.cancel, on: button, ref: nil)
        _ = try AXActionEngine.perform(.showMenu, on: button, ref: nil)
        _ = try AXActionEngine.perform(.perform("AXIncrement"), on: button, ref: nil)
        #expect(button.performed == ["AXPress", "AXRaise", "AXConfirm", "AXCancel", "AXShowMenu", "AXIncrement"])

        _ = try AXActionEngine.perform(.focus, on: button, ref: "w0/b0")
        #expect(button.focused == true)
        #expect(window.performed == ["AXRaise"])

        _ = try AXActionEngine.perform(.setValue(.string("hi")), on: button, ref: nil)
        _ = try AXActionEngine.perform(.setValue(.bool(true)), on: button, ref: nil)
        _ = try AXActionEngine.perform(.setValue(.number(1.5)), on: button, ref: nil)
        #expect(button.writes.map { $0.attribute } == [AXAttr.focused, AXAttr.value, AXAttr.value, AXAttr.value])
        #expect(button.writes[1].value == AXAttributeValue.string("hi"))
        #expect(button.writes[2].value == AXAttributeValue.bool(true))
        #expect(button.writes[3].value == AXAttributeValue.number(1.5))

        _ = try AXActionEngine.perform(.moveWindow(x: 12, y: -4), on: button, ref: nil)
        _ = try AXActionEngine.perform(.resizeWindow(width: 80, height: 30), on: button, ref: nil)
        #expect(window.frame == CGRect(x: 12, y: -4, width: 80, height: 30))

        button.actions = ["AXPress"]
        expectError("action_unsupported: AXDecrement") {
            _ = try AXActionEngine.perform(.perform("AXDecrement"), on: button, ref: nil)
        }
        button.settable = []
        expectError("attribute_unsupported: AXValue") {
            _ = try AXActionEngine.perform(.setValue(.string("x")), on: button, ref: nil)
        }
        button.actions = ["AXPress"]
        button.actionErrors["AXPress"] = AXError.cannotComplete
        expectError("cannot_complete: AXPress") {
            _ = try AXActionEngine.perform(.press, on: button, ref: nil)
        }

        let mapped: [(AXError, String)] = [
            (.failure, "failed: demo"),
            (.illegalArgument, "illegal_argument: demo"),
            (.invalidUIElement, "invalid_element: demo"),
            (.invalidUIElementObserver, "invalid_element: observer demo"),
            (.cannotComplete, "cannot_complete: demo"),
            (.attributeUnsupported, "attribute_unsupported: demo"),
            (.actionUnsupported, "action_unsupported: demo"),
            (.notificationUnsupported, "notification_unsupported: demo"),
            (.notImplemented, "not_implemented: demo"),
            (.notificationAlreadyRegistered, "notification_already_registered: demo"),
            (.notificationNotRegistered, "notification_not_registered: demo"),
            (.apiDisabled, "api_disabled: permission_denied: accessibility"),
            (.noValue, "no_value: demo"),
            (.parameterizedAttributeUnsupported, "parameterized_attribute_unsupported: demo"),
            (.notEnoughPrecision, "not_enough_precision: demo"),
        ]
        for (code, message) in mapped {
            #expect(AXErrors.platform(code, detail: "demo").message == message)
        }
        if let unknown = AXError(rawValue: -1) {
            #expect(AXErrors.platform(unknown, detail: "demo").message == "failed: ax error -1")
        } else {
            Issue.record("AXError rejected an unknown raw value")
        }
    }

    @Test func commandValidationAndRegistration() throws {
        let specs = CommandRegistry.specs()
        #expect(specs["ui.tree"] != nil)
        #expect(specs["ui.action"] != nil)
        let device = macDeviceDescription(nodeID: "mac-test", displayName: "Test Mac")
        #expect(device.platform == "macos")
        #expect(device.deviceFamily == "mac")
        #expect(device.commandsV2["ui.tree"] == specs["ui.tree"])
        #expect(device.commandsV2["ui.action"] == specs["ui.action"])

        #expect(run("ui.tree", ["max_depth": .int(13)]) == "invalid_params: max_depth must be from 1 to 12")
        #expect(run("ui.tree", ["max_depth": .string("6")]) == "invalid_params: max_depth must be an integer")
        #expect(run("ui.tree", ["max_nodes": .int(0)]) == "invalid_params: max_nodes must be from 1 to 600")
        #expect(run("ui.tree", ["max_nodes": .int(601)]) == "invalid_params: max_nodes must be from 1 to 600")
        #expect(run("ui.tree", ["max_bytes": .int(0)]) == "invalid_params: max_bytes must be a positive integer")
        #expect(run("ui.tree", ["max_bytes": .string("10")]) == "invalid_params: max_bytes must be an integer")
        #expect(run("ui.tree", ["interactive_only": .string("yes")]) == "invalid_params: interactive_only must be a boolean")
        #expect(run("ui.tree", ["timeout_ms": .int(0)]) == "invalid_params: timeout_ms must be from 1 to 30000")
        #expect(run("ui.tree", ["pid": .int(1), "bundle_id": .string("com.apple.finder")]) == "invalid_params: conflicting app selectors")
        #expect(run("ui.tree", ["window_title": .string("Doc"), "window_index": .int(0)]) == "invalid_params: conflicting window selectors")
        #expect(run("ui.tree", ["window_index": .int(-1)]) == "invalid_params: window_index must be from 0 to 1023")

        #expect(run("ui.action", ["action": .string("explode")]) == "invalid_params: unknown action explode")
        #expect(run("ui.action", [:]) == "invalid_params: action is required")
        #expect(run("ui.action", ["action": .string("press")]) == "invalid_params: ref, query, or focused is required")
        #expect(run("ui.action", ["action": .string("press"), "ref": .string("w0"), "focused": .bool(true)]) == "invalid_params: conflicting target selectors")
        #expect(run("ui.action", ["action": .string("press"), "ref": .string("not a ref")]) == "invalid_params: ref is invalid")
        #expect(run("ui.action", ["action": .string("press"), "focused": .bool(false)]) == "invalid_params: focused must be true")
        #expect(run("ui.action", ["action": .string("press"), "pid": .int(1), "app_name": .string("Finder"), "ref": .string("w0")]) == "invalid_params: conflicting app selectors")
        #expect(run("ui.action", ["action": .string("set_value"), "ref": .string("w0"), "value": .object([:])]) == "invalid_params: value must be a string, number, or bool")
        #expect(run("ui.action", ["action": .string("set_value"), "ref": .string("w0")]) == "invalid_params: value is required")
        #expect(run("ui.action", ["action": .string("move_window"), "ref": .string("w0"), "x": .int(1)]) == "invalid_params: x and y are required")
        #expect(run("ui.action", ["action": .string("move_window"), "ref": .string("w0"), "x": .string("1"), "y": .int(2)]) == "invalid_params: x must be a number")
        #expect(run("ui.action", ["action": .string("resize_window"), "ref": .string("w0"), "width": .int(0), "height": .int(10)]) == "invalid_params: width and height must be positive")
        #expect(run("ui.action", ["action": .string("perform"), "ref": .string("w0")]) == "invalid_params: name is required")
        #expect(run("ui.action", ["action": .string("perform"), "ref": .string("w0"), "name": .string("press")]) == "invalid_params: name must be an AX action")
        #expect(run("ui.action", ["action": .string("press"), "query": .string("AXButton")]) == "invalid_params: query must be an object")
        #expect(run("ui.action", ["action": .string("press"), "query": .object(["index": .int(0)])]) == "invalid_params: query needs role, title, title_contains, or identifier")

        let unknown = CommandRegistry.run(command: "nope", params: [:], timeoutMS: nil)
        #expect(unknown.ok == false)
        #expect(unknown.error == "unsupported command: nope")
    }

    @Test func liveReadOnlyTreeChecksPermissionOrStructure() throws {
        let params: [String: JSONValue] = [
            "bundle_id": .string("com.apple.finder"),
            "max_depth": .int(3),
            "max_nodes": .int(30),
            "max_bytes": .int(20_000),
            "timeout_ms": .int(8_000),
        ]
        var result = CommandRegistry.run(command: "ui.tree", params: params, timeoutMS: 8_000)
        if AccessibilityPermission.isGranted() {
            if result.error == "not_found: application" {
                result = CommandRegistry.run(
                    command: "ui.tree",
                    params: [
                        "max_depth": .int(3),
                        "max_nodes": .int(30),
                        "max_bytes": .int(20_000),
                        "timeout_ms": .int(8_000),
                    ],
                    timeoutMS: 8_000
                )
            }
            #expect(result.ok, "\(result.error ?? "")")
            #expect((result.payload["node_count"]?.int ?? 0) >= 1)
            #expect((result.payload["node_count"]?.int ?? 99) <= 30)
            #expect(result.payload["truncated"]?.bool != nil)
            #expect(result.payload["tree"]?.object?["role"]?.string?.isEmpty == false)
            #expect((result.payload["app"]?.object?["pid"]?.int ?? 0) > 0)
            let bytes = try resultBytes(result.payload)
            #expect(bytes <= 20_000)
            #expect(bytes < MuseLimits.linkControlMaxOutboundBytes)
        } else {
            #expect(result.error == "permission_denied: accessibility")
        }
    }
}

private let later = Date().addingTimeInterval(5)

private func takeSnapshot(
    _ root: MockAXNode,
    rootRef: String = AXRef.application,
    maxDepth: Int = 12,
    maxNodes: Int = 600,
    maxBytes: Int = 180_000,
    interactiveOnly: Bool = false,
    focusedOnly: Bool = false,
    deadline: Date = later
) throws -> [String: JSONValue] {
    try AXTreeEngine.snapshot(
        root: root,
        rootRef: rootRef,
        meta: AXSnapshotMeta(pid: 1, appName: "Mock", bundleID: "test.mock"),
        maxDepth: maxDepth,
        maxNodes: maxNodes,
        maxBytes: maxBytes,
        interactiveOnly: interactiveOnly,
        focusedOnly: focusedOnly,
        focusSource: root,
        deadline: deadline
    )
}

private func sampleApp() -> (app: MockAXNode, window: MockAXNode, otherWindow: MockAXNode, button: MockAXNode) {
    let button = MockAXNode(role: "AXButton", title: "Go", actions: ["AXPress"])
    let layout = MockAXNode(role: "AXLayoutArea", children: [
        MockAXNode(role: "AXButton", title: "Skip"),
        button,
    ])
    let window = MockAXNode(role: "AXWindow", title: "Main", children: [
        MockAXNode(role: "AXLayoutArea"),
        MockAXNode(role: "AXLayoutArea"),
        layout,
    ])
    let otherWindow = MockAXNode(role: "AXWindow", title: "Side", children: [
        MockAXNode(role: "AXButton", title: "Other"),
    ])
    let app = MockAXNode(role: "AXApplication", children: [window, otherWindow])
    return (app, window, otherWindow, button)
}

private func makeDepth(levels: Int, breadth: Int) -> MockAXNode {
    func node(_ level: Int) -> MockAXNode {
        if level == 0 { return MockAXNode(role: "AXGroup", title: "n") }
        return MockAXNode(role: "AXGroup", title: "n", children: (0..<breadth).map { _ in node(level - 1) })
    }
    return node(levels)
}

private func makeFatTree(count: Int, title: String) -> MockAXNode {
    let root = MockAXNode(role: "AXWindow", title: title)
    var remaining = count - 1
    func fill(_ node: MockAXNode, depth: Int) {
        guard remaining > 0, depth < 8 else { return }
        var kids: [MockAXNode] = []
        for _ in 0..<4 {
            guard remaining > 0 else { break }
            remaining -= 1
            kids.append(MockAXNode(role: "AXGroup", title: title))
        }
        node.children = kids
        for kid in kids {
            fill(kid, depth: depth + 1)
        }
    }
    fill(root, depth: 1)
    return root
}

private func mockCount(_ node: MockAXNode) -> Int {
    1 + node.children.reduce(0) { $0 + mockCount($1) }
}

private func resultBytes(_ payload: [String: JSONValue]) throws -> Int {
    try JSONValue.object(CommandResult.success(payload).jsonObject()).jsonData().count
}

private func object(_ value: JSONValue?) throws -> [String: JSONValue] {
    guard let object = value?.object else {
        Issue.record("expected object")
        return [:]
    }
    return object
}

private func array(_ value: JSONValue?) throws -> [JSONValue] {
    guard let array = value?.arrayValue else {
        Issue.record("expected array")
        return []
    }
    return array
}

private func countJSON(_ value: JSONValue) -> Int {
    guard let object = value.object else { return 0 }
    let children = object["children"]?.arrayValue ?? []
    return 1 + children.reduce(0) { $0 + countJSON($1) }
}

private func findRef(_ ref: String, in value: JSONValue) -> [String: JSONValue]? {
    guard let object = value.object else { return nil }
    if object["ref"]?.string == ref { return object }
    for child in object["children"]?.arrayValue ?? [] {
        if let found = findRef(ref, in: child) { return found }
    }
    return nil
}

private func expectError(_ message: String, _ body: () throws -> Void) {
    do {
        try body()
        Issue.record("expected \(message)")
    } catch let error as PlatformError {
        #expect(error.message == message)
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

private func run(_ command: String, _ params: [String: JSONValue]) -> String? {
    CommandRegistry.run(command: command, params: params, timeoutMS: nil).error
}
