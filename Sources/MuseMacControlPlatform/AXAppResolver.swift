import ApplicationServices
import Foundation
import MuseProtocol

public struct AXTreeRequest: Sendable, Equatable {
    public var pid: Int32?
    public var bundleID: String?
    public var appName: String?
    public var windowTitle: String?
    public var windowIndex: Int?
    public var maxDepth: Int
    public var maxNodes: Int
    public var maxBytes: Int
    public var interactiveOnly: Bool
    public var focusedOnly: Bool
    public var timeout: TimeInterval

    public init(
        pid: Int32?,
        bundleID: String?,
        appName: String?,
        windowTitle: String?,
        windowIndex: Int?,
        maxDepth: Int,
        maxNodes: Int,
        maxBytes: Int,
        interactiveOnly: Bool,
        focusedOnly: Bool,
        timeout: TimeInterval
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.windowIndex = windowIndex
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
        self.maxBytes = maxBytes
        self.interactiveOnly = interactiveOnly
        self.focusedOnly = focusedOnly
        self.timeout = timeout
    }
}

public enum AXTargetSpec: Sendable, Equatable {
    case ref(String)
    case query(AXQuery)
    case focused
}

public struct AXActionRequest: Sendable, Equatable {
    public var pid: Int32?
    public var bundleID: String?
    public var appName: String?
    public var windowTitle: String?
    public var windowIndex: Int?
    public var target: AXTargetSpec
    public var action: AXUIAction
    public var timeout: TimeInterval

    public init(
        pid: Int32?,
        bundleID: String?,
        appName: String?,
        windowTitle: String?,
        windowIndex: Int?,
        target: AXTargetSpec,
        action: AXUIAction,
        timeout: TimeInterval
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.windowIndex = windowIndex
        self.target = target
        self.action = action
        self.timeout = timeout
    }
}

struct AXWindowMatch {
    var node: any AXNode
    var childIndex: Int
    var windowIndex: Int
    var ref: String
    var title: String
}

enum AXWindowSelector {
    /// `index` counts `AXWindow` children in `AXChildren` order. The ref uses the sibling index.
    static func select(app: any AXNode, title: String?, index: Int?) throws -> AXWindowMatch? {
        if title == nil, index == nil { return nil }
        let page = app.axChildren(limit: AXLimits.childCap)
        if let error = page.error {
            throw AXErrors.platform(error, detail: "windows")
        }
        var windowIndex = 0
        for (childIndex, child) in page.children.enumerated() {
            guard child.axRole() == "AXWindow" else { continue }
            let windowTitle = child.axTitle() ?? ""
            let indexMatch = index == windowIndex
            let titleMatch = title.map { needle in
                windowTitle.range(of: needle, options: .caseInsensitive) != nil
            } ?? false
            if (index != nil && indexMatch) || (index == nil && titleMatch) {
                return AXWindowMatch(
                    node: child,
                    childIndex: childIndex,
                    windowIndex: windowIndex,
                    ref: AXRef.segment(role: child.axRole(), index: childIndex),
                    title: windowTitle
                )
            }
            windowIndex += 1
        }
        throw PlatformError.notFound("window")
    }
}

@MainActor
enum AXAppResolver {
    static func application(pid: Int32?, bundleID: String?, appName: String?) throws -> AppInfo {
        if pid == nil, (bundleID ?? "").isEmpty, (appName ?? "").isEmpty {
            guard let front = AppControl.frontmost() else {
                throw PlatformError.notFound("application")
            }
            return front
        }
        guard let app = AppControl.lookup(pid: pid, bundleID: bundleID, name: appName) else {
            throw PlatformError.notFound("application")
        }
        return app
    }
}

public enum AXCommands {
    public static func tree(_ request: AXTreeRequest) throws -> [String: JSONValue] {
        let info = try MainThread.call {
            try AXAppResolver.application(
                pid: request.pid,
                bundleID: request.bundleID,
                appName: request.appName
            )
        }
        let timeout = AXLimits.messagingTimeout(for: request.timeout)
        return try OffMain.run {
            let app = SystemAXNode(
                element: AXUIElementCreateApplication(info.pid),
                messagingTimeout: timeout
            )
            return try snapshot(app: app, info: info, request: request)
        }
    }

    public static func action(_ request: AXActionRequest) throws -> [String: JSONValue] {
        let info = try MainThread.call {
            try AXAppResolver.application(
                pid: request.pid,
                bundleID: request.bundleID,
                appName: request.appName
            )
        }
        let timeout = AXLimits.messagingTimeout(for: request.timeout)
        return try OffMain.run {
            let app = SystemAXNode(
                element: AXUIElementCreateApplication(info.pid),
                messagingTimeout: timeout
            )
            return try perform(app: app, request: request)
        }
    }
}

private func snapshot(app: SystemAXNode, info: AppInfo, request: AXTreeRequest) throws -> [String: JSONValue] {
    if let error = app.axAccessError() {
        throw AXErrors.platform(error, detail: "application")
    }
    let match = try AXWindowSelector.select(
        app: app,
        title: request.windowTitle,
        index: request.windowIndex
    )
    let root: any AXNode = match?.node ?? app
    let rootRef = match?.ref ?? AXRef.application
    let meta = AXSnapshotMeta(
        pid: info.pid,
        appName: info.name,
        bundleID: info.bundleID,
        windowTitle: match?.title,
        windowIndex: match?.windowIndex,
        windowRef: match?.ref
    )
    return try AXTreeEngine.snapshot(
        root: root,
        rootRef: rootRef,
        meta: meta,
        maxDepth: request.maxDepth,
        maxNodes: request.maxNodes,
        maxBytes: request.maxBytes,
        interactiveOnly: request.interactiveOnly,
        focusedOnly: request.focusedOnly,
        focusSource: app,
        deadline: Date().addingTimeInterval(request.timeout)
    )
}

private func perform(app: SystemAXNode, request: AXActionRequest) throws -> [String: JSONValue] {
    if let error = app.axAccessError() {
        throw AXErrors.platform(error, detail: "application")
    }
    let match = try AXWindowSelector.select(
        app: app,
        title: request.windowTitle,
        index: request.windowIndex
    )
    let root: any AXNode = match?.node ?? app
    let rootRef = match?.ref ?? AXRef.application
    let deadline = Date().addingTimeInterval(request.timeout)
    let resolved: AXResolvedTarget
    switch request.target {
    case .ref(let ref):
        let node = try AXTargetResolver.resolve(ref: ref, app: app, window: match?.node, deadline: deadline)
        resolved = AXResolvedTarget(node: node, ref: ref)
    case .query(let query):
        resolved = try AXTargetResolver.query(query, root: root, rootRef: rootRef, deadline: deadline)
    case .focused:
        resolved = try AXTargetResolver.focused(app: app, scope: root, rootRef: rootRef, deadline: deadline)
    }
    return try AXActionEngine.perform(request.action, on: resolved.node, ref: resolved.ref)
}

enum OffMain {
    static func run<T: Sendable>(_ body: () throws -> T) throws -> T {
        if !Thread.isMainThread {
            return try body()
        }
        return try DispatchQueue.global(qos: .userInitiated).sync(execute: body)
    }
}
