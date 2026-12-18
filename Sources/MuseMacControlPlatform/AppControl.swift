import AppKit
import Foundation

public struct AppInfo: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var bundleID: String
    public var isActive: Bool
    public var isHidden: Bool
    public var path: String

    public init(pid: Int32, name: String, bundleID: String, isActive: Bool, isHidden: Bool, path: String) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.isActive = isActive
        self.isHidden = isHidden
        self.path = path
    }
}

public enum AppControl {
    @MainActor
    public static func list() -> [AppInfo] {
        NSWorkspace.shared.runningApplications.map(info)
    }

    @MainActor
    public static func frontmost() -> AppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return info(app)
    }

    @MainActor
    public static func lookup(pid: Int32?, bundleID: String?, name: String?) -> AppInfo? {
        guard let app = find(pid: pid, bundleID: bundleID, name: name) else { return nil }
        return info(app)
    }

    @MainActor
    public static func resolve(bundleID: String?, name: String?, path: String?) throws -> URL {
        if let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw PlatformError.notFound("application")
            }
            return url
        }
        if let bundleID, !bundleID.isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw PlatformError.notFound("application")
            }
            return url
        }
        if let name, !name.isEmpty {
            guard let url = urlForAppName(name) else {
                throw PlatformError.notFound("application")
            }
            return url
        }
        throw PlatformError.invalidParams("bundle_id, app_name, or path is required")
    }

    @MainActor
    public static func launch(_ url: URL) async throws -> AppInfo {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return info(app)
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.failed("could not launch application")
        }
    }

    @MainActor
    public static func activate(pid: Int32?, bundleID: String?, name: String?) throws -> AppInfo {
        guard let app = find(pid: pid, bundleID: bundleID, name: name) else {
            throw PlatformError.notFound("application")
        }
        guard app.activate(from: .current, options: [.activateAllWindows]) else {
            throw PlatformError.failed("could not activate application")
        }
        return info(app)
    }
}

@MainActor
private func find(pid: Int32?, bundleID: String?, name: String?) -> NSRunningApplication? {
    if let pid {
        return NSRunningApplication(processIdentifier: pid)
    }
    let apps = NSWorkspace.shared.runningApplications
    if let bundleID, !bundleID.isEmpty {
        return apps.first { $0.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
    if let name, !name.isEmpty {
        return apps.first { ($0.localizedName ?? "").compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }
    return nil
}

@MainActor
private func info(_ app: NSRunningApplication) -> AppInfo {
    AppInfo(
        pid: app.processIdentifier,
        name: app.localizedName ?? "",
        bundleID: app.bundleIdentifier ?? "",
        isActive: app.isActive,
        isHidden: app.isHidden,
        path: app.bundleURL?.path ?? ""
    )
}

@MainActor
private func urlForAppName(_ name: String) -> URL? {
    let target = name.hasSuffix(".app") ? name : name + ".app"
    if let running = NSWorkspace.shared.runningApplications.first(where: { app in
        let appName = app.localizedName ?? ""
        let bundleName = app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
        return appName.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            || bundleName.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            || app.bundleURL?.lastPathComponent.compare(target, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }), let url = running.bundleURL {
        return url
    }
    // ponytail: two-level scan of the standard application folders. Launch Services by display name would cover deeper nests.
    var roots = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true),
    ]
    roots.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true))
    let fileManager = FileManager.default
    for root in roots {
        let direct = root.appendingPathComponent(target)
        if fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            continue
        }
        for child in children {
            if child.lastPathComponent.compare(target, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
                return child
            }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            let nested = child.appendingPathComponent(target)
            if fileManager.fileExists(atPath: nested.path) {
                return nested
            }
        }
    }
    return nil
}
