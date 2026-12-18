import CoreGraphics
import Foundation
import MuseProtocol

public struct AXSnapshotMeta: Sendable, Equatable {
    public var pid: Int32
    public var appName: String
    public var bundleID: String
    public var windowTitle: String?
    public var windowIndex: Int?
    public var windowRef: String?

    public init(
        pid: Int32,
        appName: String,
        bundleID: String,
        windowTitle: String? = nil,
        windowIndex: Int? = nil,
        windowRef: String? = nil
    ) {
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.windowIndex = windowIndex
        self.windowRef = windowRef
    }
}

struct AXSnapshotNode {
    var ref: String?
    var role: String?
    var subrole: String?
    var title: String?
    var description: String?
    var identifier: String?
    var value: String?
    var enabled: Bool?
    var focused: Bool?
    var frame: CGRect?
    var actions: [String]
    var children: [AXSnapshotNode]
}

enum AXInteractive {
    /// Kept even when they have no children. Structural roles stay only to hold a kept descendant.
    static let roles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXComboBox",
        "AXTextField", "AXTextArea", "AXSearchField",
        "AXCheckBox", "AXRadioButton", "AXSwitch", "AXToggle",
        "AXSlider", "AXIncrementor", "AXValueIndicator",
        "AXMenu", "AXMenuItem", "AXMenuBar", "AXMenuBarItem",
        "AXLink", "AXDisclosureTriangle", "AXTab", "AXColorWell", "AXDateTimeArea",
    ]

    static func keep(_ node: AXSnapshotNode) -> Bool {
        if let role = node.role, roles.contains(role) { return true }
        if node.role == "AXStaticText" || node.role == "AXHeading" {
            return hasText(node.title) || hasText(node.description) || hasText(node.value)
        }
        return false
    }

    private static func hasText(_ text: String?) -> Bool {
        guard let text else { return false }
        return !text.isEmpty
    }
}

public enum AXTreeEngine {
    /// `maxDepth` counts the root as level 1. Bytes are the UTF-8 size of `{"ok":true,"payload":...}`.
    /// Values above `AXLimits.byteCap` are clamped. Deepest nodes are dropped first.
    public static func snapshot(
        root: any AXNode,
        rootRef: String,
        meta: AXSnapshotMeta,
        maxDepth: Int,
        maxNodes: Int,
        maxBytes: Int,
        interactiveOnly: Bool,
        focusedOnly: Bool,
        focusSource: any AXNode,
        deadline: Date
    ) throws -> [String: JSONValue] {
        if let error = root.axAccessError() {
            throw AXErrors.platform(error, detail: "element")
        }
        let depth = min(max(maxDepth, 1), AXLimits.maxDepth)
        let nodes = min(max(maxNodes, 1), AXLimits.maxNodes)
        let bytes = AXLimits.clampBytes(maxBytes)
        if focusedOnly {
            return try focusedSnapshot(
                source: focusSource,
                scope: root,
                rootRef: rootRef,
                meta: meta,
                maxDepth: depth,
                maxNodes: nodes,
                maxBytes: bytes,
                deadline: deadline
            )
        }
        let state = WalkState(deadline: deadline, maxDepth: depth, maxNodes: nodes)
        guard case .node(let tree) = walk(root, ref: rootRef, depth: 1, state: state) else {
            throw PlatformError.accessibilityTimeout
        }
        if let failure = state.failure {
            throw failure
        }
        let filtered = interactiveOnly ? (filter(tree, isRoot: true) ?? tree) : tree
        return try fit(filtered, meta: meta, reason: state.reason, maxBytes: bytes)
    }

    private static func focusedSnapshot(
        source: any AXNode,
        scope: any AXNode,
        rootRef: String,
        meta: AXSnapshotMeta,
        maxDepth: Int,
        maxNodes: Int,
        maxBytes: Int,
        deadline: Date
    ) throws -> [String: JSONValue] {
        if Date() >= deadline { throw PlatformError.accessibilityTimeout }
        guard let focused = source.axFocusedChild() else {
            throw PlatformError.notFound("focused element")
        }
        if !scope.axMatches(source), !AXHierarchy.contains(focused, ancestor: scope) {
            throw PlatformError.notFound("focused element")
        }
        let ref = AXTargetResolver.findRef(
            of: focused,
            root: scope,
            rootRef: rootRef,
            deadline: deadline,
            maxDepth: maxDepth,
            maxNodes: maxNodes
        )
        var reason: String?
        if ref == nil, Date() >= deadline {
            reason = "timeout"
        }
        let node = read(focused, ref: ref)
        return try fit(node, meta: meta, reason: reason, maxBytes: maxBytes)
    }

    private static func walk(
        _ node: any AXNode,
        ref: String,
        depth: Int,
        state: WalkState
    ) -> WalkStep {
        if state.stack.contains(where: { $0.axMatches(node) }) { return .skip }
        if Date() >= state.deadline {
            state.reason = state.reason ?? "timeout"
            return .stop
        }
        if state.count >= state.maxNodes {
            state.reason = state.reason ?? "max_nodes"
            return .stop
        }
        state.count += 1
        state.stack.append(node)
        defer { state.stack.removeLast() }
        var built = read(node, ref: ref)
        if depth >= state.maxDepth {
            if node.axChildCount() > 0 {
                state.reason = state.reason ?? "max_depth"
            }
            return .node(built)
        }
        let page = node.axChildren(limit: AXLimits.childCap)
        if let error = page.error {
            if error == .apiDisabled {
                state.failure = .apiDisabled
            } else if error == .cannotComplete {
                state.reason = state.reason ?? "timeout"
            }
            return .node(built)
        }
        if page.hitCap {
            state.reason = state.reason ?? "max_nodes"
        }
        for (index, child) in page.children.enumerated() {
            let childRef = AXRef.child(parent: ref, role: child.axRole(), index: index)
            switch walk(child, ref: childRef, depth: depth + 1, state: state) {
            case .node(let snapshot):
                built.children.append(snapshot)
                if state.failure != nil { return .node(built) }
            case .stop:
                return .node(built)
            case .skip:
                continue
            }
        }
        return .node(built)
    }

    private static func read(_ node: any AXNode, ref: String?) -> AXSnapshotNode {
        AXSnapshotNode(
            ref: ref,
            role: node.axRole(),
            subrole: AXValues.clipped(node.axSubrole(), limit: AXLimits.textLimit),
            title: AXValues.clipped(node.axTitle(), limit: AXLimits.textLimit),
            description: AXValues.clipped(node.axDescription(), limit: AXLimits.textLimit),
            identifier: AXValues.clipped(node.axIdentifier(), limit: AXLimits.textLimit),
            value: AXValues.clipped(node.axValueText(), limit: AXLimits.valueLimit),
            enabled: node.axEnabled(),
            focused: node.axFocused(),
            frame: node.axFrame(),
            actions: node.axActions(),
            children: []
        )
    }

    /// Drops a structural node that is not interactive and has no kept descendant.
    /// The root stays. Sibling indexes inside refs are not rewritten.
    private static func filter(_ node: AXSnapshotNode, isRoot: Bool) -> AXSnapshotNode? {
        let children = node.children.compactMap { filter($0, isRoot: false) }
        if !isRoot, !AXInteractive.keep(node), children.isEmpty { return nil }
        var copy = node
        copy.children = children
        return copy
    }

    private static func fit(
        _ node: AXSnapshotNode,
        meta: AXSnapshotMeta,
        reason: String?,
        maxBytes: Int
    ) throws -> [String: JSONValue] {
        var tree = node
        var why = reason
        var previous = Int.max
        for _ in 0..<2_000 {
            let payload = makePayload(tree, meta: meta, reason: why)
            let size = encodedResultBytes(payload)
            if size <= maxBytes { return payload }
            if size >= previous {
                throw PlatformError.failed("result exceeds max_bytes")
            }
            previous = size
            let nodes = count(tree)
            let perNode = max(size / max(nodes, 1), 1)
            let drop = min(nodes - 1, max(1, (size - maxBytes) / perNode))
            if drop > 0, removeDeepest(&tree, count: drop) > 0 {
                why = why ?? "max_bytes"
                continue
            }
            if shrinkOne(&tree) {
                why = why ?? "max_bytes"
                continue
            }
            throw PlatformError.failed("result exceeds max_bytes")
        }
        throw PlatformError.failed("result exceeds max_bytes")
    }
}

/// UTF-8 size of the command result object, `{"ok":true,"payload":...}`.
func encodedResultBytes(_ payload: [String: JSONValue]) -> Int {
    let wrapped: [String: JSONValue] = [
        "ok": .bool(true),
        "payload": .object(payload),
    ]
    return (try? JSONValue.object(wrapped).jsonData().count) ?? Int.max
}

private enum WalkStep {
    case node(AXSnapshotNode)
    case stop
    case skip
}

private final class WalkState {
    var count = 0
    var reason: String?
    var failure: PlatformError?
    var stack: [any AXNode] = []
    let deadline: Date
    let maxDepth: Int
    let maxNodes: Int

    init(deadline: Date, maxDepth: Int, maxNodes: Int) {
        self.deadline = deadline
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
    }
}

private func makePayload(
    _ tree: AXSnapshotNode,
    meta: AXSnapshotMeta,
    reason: String?
) -> [String: JSONValue] {
    var payload: [String: JSONValue] = [
        "tree": nodeJSON(tree),
        "app": appJSON(meta),
        "node_count": .int(count(tree)),
        "truncated": .bool(reason != nil),
    ]
    if let window = windowJSON(meta) {
        payload["window"] = window
    }
    if let reason {
        payload["truncation_reason"] = .string(reason)
    }
    return payload
}

private func appJSON(_ meta: AXSnapshotMeta) -> JSONValue {
    var fields: [String: JSONValue] = ["pid": .int(Int(meta.pid))]
    if !meta.appName.isEmpty { fields["app_name"] = .string(meta.appName) }
    if !meta.bundleID.isEmpty { fields["bundle_id"] = .string(meta.bundleID) }
    return .object(fields)
}

private func windowJSON(_ meta: AXSnapshotMeta) -> JSONValue? {
    guard let index = meta.windowIndex, let ref = meta.windowRef else { return nil }
    var fields: [String: JSONValue] = [
        "index": .int(index),
        "ref": .string(ref),
    ]
    if let title = meta.windowTitle, !title.isEmpty {
        fields["title"] = .string(title)
    }
    return .object(fields)
}

private func nodeJSON(_ node: AXSnapshotNode) -> JSONValue {
    var fields: [String: JSONValue] = [:]
    if let ref = node.ref, !ref.isEmpty { fields["ref"] = .string(ref) }
    if let role = node.role, !role.isEmpty { fields["role"] = .string(role) }
    if let subrole = node.subrole, !subrole.isEmpty { fields["subrole"] = .string(subrole) }
    if let title = node.title, !title.isEmpty { fields["title"] = .string(title) }
    if let description = node.description, !description.isEmpty { fields["description"] = .string(description) }
    if let identifier = node.identifier, !identifier.isEmpty { fields["identifier"] = .string(identifier) }
    if let value = node.value, !value.isEmpty { fields["value"] = .string(value) }
    if let enabled = node.enabled { fields["enabled"] = .bool(enabled) }
    if let focused = node.focused { fields["focused"] = .bool(focused) }
    if let frame = node.frame { fields["frame"] = frameJSON(frame) }
    if !node.actions.isEmpty {
        fields["actions"] = .array(node.actions.map { .string($0) })
    }
    if !node.children.isEmpty {
        fields["children"] = .array(node.children.map(nodeJSON))
    }
    return .object(fields)
}

private func frameJSON(_ rect: CGRect) -> JSONValue {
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

private func count(_ node: AXSnapshotNode) -> Int {
    1 + node.children.reduce(0) { $0 + count($1) }
}

private func treeDepth(_ node: AXSnapshotNode) -> Int {
    node.children.map { 1 + treeDepth($0) }.max() ?? 0
}

/// Removes up to `count` deepest-then-last nodes. The root stays.
private func removeDeepest(_ node: inout AXSnapshotNode, count: Int) -> Int {
    var removed = 0
    while removed < count {
        guard removeDeepestLast(&node) else { break }
        removed += 1
    }
    return removed
}

private func removeDeepestLast(_ node: inout AXSnapshotNode) -> Bool {
    let depth = treeDepth(node)
    guard depth > 0 else { return false }
    return remove(at: depth, &node)
}

private func remove(at target: Int, _ node: inout AXSnapshotNode) -> Bool {
    guard target > 0 else { return false }
    for index in node.children.indices.reversed() {
        let childDepth = treeDepth(node.children[index])
        if childDepth + 1 < target { continue }
        if target == 1, childDepth == 0 {
            node.children.remove(at: index)
            return true
        }
        if remove(at: target - 1, &node.children[index]) {
            return true
        }
    }
    return false
}

private func shrinkOne(_ node: inout AXSnapshotNode) -> Bool {
    if treeDepth(node) == 0 {
        return clearField(&node)
    }
    for index in node.children.indices.reversed() {
        if shrinkOne(&node.children[index]) { return true }
    }
    return false
}

private func clearField(_ node: inout AXSnapshotNode) -> Bool {
    if node.value != nil { node.value = nil; return true }
    if node.title != nil { node.title = nil; return true }
    if node.description != nil { node.description = nil; return true }
    if node.identifier != nil { node.identifier = nil; return true }
    if node.subrole != nil { node.subrole = nil; return true }
    if !node.actions.isEmpty { node.actions = []; return true }
    if node.frame != nil { node.frame = nil; return true }
    return false
}
