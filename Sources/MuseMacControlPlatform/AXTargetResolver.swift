import Foundation

/// Ref format, rooted at the application.
///
/// `app` is the application itself. Every other ref is `segment ("/" segment)*`.
/// A segment is a role code plus the 0-based index of that element in its parent's
/// `AXChildren` order. Codes are case-sensitive. `w0/c2/b1` is child 0 (a window),
/// its child 2 (a role with code `c`), its child 1 (a button).
/// Window-scoped snapshots keep those same indexes: a window that is child 1 is `w1`,
/// not `w0`. `window_index` counts `AXWindow` children only and is not the ref index.
public enum AXRef {
    public static let application = "app"

    public static func code(for role: String?) -> String {
        switch role {
        case "AXWindow": "w"
        case "AXButton", "AXMenuButton": "b"
        case "AXCheckBox": "k"
        case "AXRadioButton": "r"
        case "AXPopUpButton": "p"
        case "AXComboBox": "cb"
        case "AXTextField": "t"
        case "AXTextArea": "ta"
        case "AXSearchField": "sf"
        case "AXStaticText": "s"
        case "AXHeading": "h"
        case "AXLink": "l"
        case "AXMenu": "m"
        case "AXMenuItem": "mi"
        case "AXMenuBar": "mb"
        case "AXMenuBarItem": "mbi"
        case "AXSlider": "sl"
        case "AXIncrementor": "inc"
        case "AXValueIndicator": "vi"
        case "AXGroup": "g"
        case "AXScrollArea": "sc"
        case "AXList": "li"
        case "AXOutline": "o"
        case "AXTable": "tbl"
        case "AXRow": "rw"
        case "AXCell": "ce"
        case "AXImage": "i"
        case "AXToolbar": "tb"
        case "AXSheet": "sh"
        case "AXDialog": "d"
        case "AXWebArea": "web"
        case "AXDisclosureTriangle": "dt"
        case "AXTab": "tab"
        case "AXSwitch": "sw"
        case "AXToggle": "tg"
        case "AXColorWell": "cw"
        default: "c"
        }
    }

    public static func segment(role: String?, index: Int) -> String {
        "\(code(for: role))\(index)"
    }

    public static func child(parent: String, role: String?, index: Int) -> String {
        let piece = segment(role: role, index: index)
        if parent == application || parent.isEmpty { return piece }
        return "\(parent)/\(piece)"
    }

    public static func parse(_ ref: String) throws -> [(code: String, index: Int)] {
        if ref == application { return [] }
        guard ref.count <= 1_024, isToken(ref) else {
            throw PlatformError.invalidParams("ref is invalid")
        }
        let parts = ref.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else {
            throw PlatformError.invalidParams("ref is invalid")
        }
        return try parts.map { part in
            guard let piece = split(String(part)) else {
                throw PlatformError.invalidParams("ref is invalid")
            }
            return piece
        }
    }

    private static func isToken(_ ref: String) -> Bool {
        ref.unicodeScalars.allSatisfy { scalar in
            scalar == "/"
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    private static func split(_ part: String) -> (code: String, index: Int)? {
        guard let firstDigit = part.firstIndex(where: { $0.isNumber }) else { return nil }
        let code = String(part[..<firstDigit])
        let digits = String(part[firstDigit...])
        guard !code.isEmpty, code.allSatisfy({ $0.isLetter }), !digits.isEmpty else { return nil }
        if digits.count > 1, digits.first == "0" { return nil }
        guard let index = Int(digits), index >= 0 else { return nil }
        return (code, index)
    }
}

public struct AXQuery: Equatable, Sendable {
    public var role: String?
    public var title: String?
    public var titleContains: String?
    public var identifier: String?
    public var index: Int

    public init(role: String?, title: String?, titleContains: String?, identifier: String?, index: Int) {
        self.role = role
        self.title = title
        self.titleContains = titleContains
        self.identifier = identifier
        self.index = index
    }
}

public struct AXResolvedTarget {
    public var node: any AXNode
    public var ref: String?

    public init(node: any AXNode, ref: String?) {
        self.node = node
        self.ref = ref
    }
}

public enum AXTargetResolver {
    /// Walks `AXChildren` from the application. A selected window must be the first segment.
    /// A role-code mismatch at a live index is `stale_ref`. A missing index is `not_found`.
    public static func resolve(
        ref: String,
        app: any AXNode,
        window: (any AXNode)?,
        deadline: Date
    ) throws -> any AXNode {
        let segments = try AXRef.parse(ref)
        if segments.isEmpty {
            if window != nil { throw PlatformError.notFound("ref \(ref)") }
            return app
        }
        var node = app
        for (offset, segment) in segments.enumerated() {
            if Date() >= deadline { throw PlatformError.accessibilityTimeout }
            if segment.index >= AXLimits.childCap {
                throw PlatformError.notFound("ref \(ref)")
            }
            let page = node.axChildren(limit: segment.index + 1)
            if let error = page.error {
                throw AXErrors.platform(error, detail: ref)
            }
            guard segment.index < page.children.count else {
                throw PlatformError.notFound("ref \(ref)")
            }
            let child = page.children[segment.index]
            guard AXRef.code(for: child.axRole()) == segment.code else {
                throw PlatformError.staleRef(ref)
            }
            if offset == 0, let window, !child.axMatches(window) {
                throw PlatformError.notFound("ref \(ref)")
            }
            node = child
        }
        return node
    }

    public static func query(
        _ query: AXQuery,
        root: any AXNode,
        rootRef: String,
        deadline: Date,
        maxDepth: Int = AXLimits.maxDepth,
        maxNodes: Int = AXLimits.maxNodes
    ) throws -> AXResolvedTarget {
        var seen = 0
        var matchIndex = 0
        var stop = false

        func walk(_ node: any AXNode, ref: String, depth: Int) throws -> AXResolvedTarget? {
            if stop { return nil }
            if Date() >= deadline { throw PlatformError.accessibilityTimeout }
            seen += 1
            if seen > maxNodes {
                stop = true
                return nil
            }
            if matches(node, query) {
                if matchIndex == query.index {
                    return AXResolvedTarget(node: node, ref: ref)
                }
                matchIndex += 1
            }
            if depth >= maxDepth { return nil }
            let page = node.axChildren(limit: AXLimits.childCap)
            if let error = page.error {
                throw AXErrors.platform(error, detail: "query")
            }
            for (index, child) in page.children.enumerated() {
                let childRef = AXRef.child(parent: ref, role: child.axRole(), index: index)
                if let found = try walk(child, ref: childRef, depth: depth + 1) {
                    return found
                }
                if stop { return nil }
            }
            return nil
        }

        guard let found = try walk(root, ref: rootRef, depth: 1) else {
            throw PlatformError.notFound("query")
        }
        return found
    }

    public static func focused(
        app: any AXNode,
        scope: any AXNode,
        rootRef: String,
        deadline: Date,
        maxDepth: Int = AXLimits.maxDepth,
        maxNodes: Int = AXLimits.maxNodes
    ) throws -> AXResolvedTarget {
        if Date() >= deadline { throw PlatformError.accessibilityTimeout }
        guard let focused = app.axFocusedChild() else {
            throw PlatformError.notFound("focused element")
        }
        if !scope.axMatches(app), !AXHierarchy.contains(focused, ancestor: scope) {
            throw PlatformError.notFound("focused element")
        }
        let ref = findRef(
            of: focused,
            root: scope,
            rootRef: rootRef,
            deadline: deadline,
            maxDepth: maxDepth,
            maxNodes: maxNodes
        )
        return AXResolvedTarget(node: focused, ref: ref)
    }

    public static func findRef(
        of target: any AXNode,
        root: any AXNode,
        rootRef: String,
        deadline: Date,
        maxDepth: Int,
        maxNodes: Int
    ) -> String? {
        var seen = 0
        func walk(_ node: any AXNode, ref: String, depth: Int) -> String? {
            if Date() >= deadline { return nil }
            seen += 1
            if seen > maxNodes { return nil }
            if node.axMatches(target) { return ref }
            if depth >= maxDepth { return nil }
            let page = node.axChildren(limit: AXLimits.childCap)
            guard page.error == nil else { return nil }
            for (index, child) in page.children.enumerated() {
                let childRef = AXRef.child(parent: ref, role: child.axRole(), index: index)
                if let found = walk(child, ref: childRef, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }
        return walk(root, ref: rootRef, depth: 1)
    }

    private static func matches(_ node: any AXNode, _ query: AXQuery) -> Bool {
        if let role = query.role, node.axRole() != role { return false }
        if let title = query.title, node.axTitle() != title { return false }
        if let needle = query.titleContains {
            guard let title = node.axTitle(),
                  title.range(of: needle, options: .caseInsensitive) != nil else {
                return false
            }
        }
        if let identifier = query.identifier, node.axIdentifier() != identifier { return false }
        return true
    }
}
