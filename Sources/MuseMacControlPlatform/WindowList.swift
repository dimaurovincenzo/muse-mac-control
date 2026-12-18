import AppKit
import CoreGraphics
import Foundation

public struct WindowInfo: Sendable, Equatable {
    public var windowID: UInt32
    public var pid: Int32
    public var appName: String
    public var bundleID: String
    public var title: String
    public var bounds: CGRect
    public var layer: Int
    public var isOnScreen: Bool

    public init(
        windowID: UInt32,
        pid: Int32,
        appName: String,
        bundleID: String,
        title: String,
        bounds: CGRect,
        layer: Int,
        isOnScreen: Bool
    ) {
        self.windowID = windowID
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.title = title
        self.bounds = bounds
        self.layer = layer
        self.isOnScreen = isOnScreen
    }
}

public enum WindowList {
    /// Front to back. Titles may be empty when Screen Recording is not granted.
    public static func current(appName: String? = nil, bundleID: String? = nil) -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let apps = runningAppsByPID()
        var windows: [WindowInfo] = []
        for item in raw {
            guard let window = parse(item, apps: apps) else { continue }
            if let appName, window.appName.compare(appName, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
                continue
            }
            if let bundleID, window.bundleID.caseInsensitiveCompare(bundleID) != .orderedSame {
                continue
            }
            windows.append(window)
        }
        return windows
    }

    public static func quartzBounds(windowID: UInt32) -> CGRect? {
        guard let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]] else {
            return nil
        }
        for item in raw {
            guard number(item[kCGWindowNumber as String])?.uint32Value == windowID else { continue }
            return bounds(item[kCGWindowBounds as String])
        }
        return nil
    }
}

private func runningAppsByPID() -> [Int32: (name: String, bundleID: String)] {
    var map: [Int32: (name: String, bundleID: String)] = [:]
    for app in NSWorkspace.shared.runningApplications {
        map[app.processIdentifier] = (app.localizedName ?? "", app.bundleIdentifier ?? "")
    }
    return map
}

private func parse(_ item: [String: Any], apps: [Int32: (name: String, bundleID: String)]) -> WindowInfo? {
    guard let windowID = number(item[kCGWindowNumber as String])?.uint32Value else { return nil }
    let pid = number(item[kCGWindowOwnerPID as String])?.int32Value ?? 0
    let owner = item[kCGWindowOwnerName as String] as? String ?? ""
    let known = apps[pid]
    let appName = {
        if let name = known?.name, !name.isEmpty { return name }
        return owner
    }()
    let frame = bounds(item[kCGWindowBounds as String]) ?? .zero
    let layer = number(item[kCGWindowLayer as String])?.intValue ?? 0
    let onScreen = (item[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
    return WindowInfo(
        windowID: windowID,
        pid: pid,
        appName: appName,
        bundleID: known?.bundleID ?? "",
        title: item[kCGWindowName as String] as? String ?? "",
        bounds: frame,
        layer: layer,
        isOnScreen: onScreen
    )
}

private func bounds(_ value: Any?) -> CGRect? {
    guard let dict = value as? [String: Any] else { return nil }
    guard let x = number(dict["X"])?.doubleValue,
          let y = number(dict["Y"])?.doubleValue,
          let width = number(dict["Width"])?.doubleValue,
          let height = number(dict["Height"])?.doubleValue else {
        return nil
    }
    return CGRect(x: x, y: y, width: width, height: height)
}

private func number(_ value: Any?) -> NSNumber? {
    value as? NSNumber
}
