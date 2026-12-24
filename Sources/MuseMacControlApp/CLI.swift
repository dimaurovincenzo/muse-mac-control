import Darwin
import Foundation
import MuseMacControlCore
import MuseMacControlPlatform
import MuseProtocol

func sendImageCLIBlocking(path: String, message: String?, store: CredentialStore) -> Int32 {
    let box = SendImageExitBox()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        box.code = await sendImageCLI(path: path, message: message, store: store)
        semaphore.signal()
    }
    semaphore.wait()
    return box.code
}

private final class SendImageExitBox: @unchecked Sendable {
    var code: Int32 = 1
}

func printPermissionReport() {
    let report = currentPermissions()
    print("screen_recording: \(report.screenRecording ? "granted" : "missing")")
    print("accessibility: \(report.accessibility ? "granted" : "missing")")
    print("automation: \(report.automation.rawValue)")
}

func printStatus(store: CredentialStore) {
    if store.load() == nil {
        print("credentials: absent")
    } else {
        print("credentials:")
        for line in store.redactedSummary().split(separator: "\n") {
            print("  \(line)")
        }
    }
    let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
    let installed = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label)
    print("launch_agent: \(installed ? "installed" : "not installed")")
    print("telemetry: \(CommandTelemetry.shared.compactSummary())")
    printPermissionReport()
}

func importAuthCLI(path: String, store: CredentialStore) -> Int32 {
    do {
        let report = try importAuthState(from: URL(fileURLWithPath: path), into: store)
        print(report.description)
        return 0
    } catch {
        fputs("\(error)\n", stderr)
        return 1
    }
}

func launchAgentsDirectory() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("LaunchAgents", isDirectory: true)
}

func bundledExecutablePath() -> String {
    if let path = Bundle.main.executablePath, path.hasPrefix("/") { return path }
    let argument = CommandLine.arguments[0]
    if argument.hasPrefix("/") { return argument }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(argument).path
}

func currentBundleIdentifier() -> String {
    Bundle.main.bundleIdentifier ?? museMacControlBundleID
}

enum LaunchAgentCommandError: Error, CustomStringConvertible {
    case launchctl(Int32)

    var description: String {
        switch self {
        case .launchctl(let status):
            return "launchctl failed (\(status))"
        }
    }
}

func updateLoginItem(_ enabled: Bool) async throws {
    try await Task.detached(priority: .userInitiated) {
        if enabled {
            try installLaunchAgent(dryRun: false)
        } else {
            try uninstallLaunchAgent(dryRun: false)
        }
    }.value
}

func installLaunchAgent(dryRun: Bool) throws {
    let label = currentBundleIdentifier()
    let executable = bundledExecutablePath()
    let directory = launchAgentsDirectory()
    let data = try LaunchAgentPlist.make(label: label, executable: executable)
    let destination = LaunchAgentFiles.url(directory: directory, label: label)
    if dryRun {
        print("dry-run: would write \(destination.path)")
        print("dry-run: launchctl bootstrap not called")
        return
    }
    try LaunchAgentFiles.install(data, directory: directory, label: label)
    do {
        try runLaunchctl(["bootstrap", "gui/\(getuid())", destination.path])
    } catch {
        try? LaunchAgentFiles.remove(directory: directory, label: label)
        throw error
    }
    print("launch agent installed")
}

func uninstallLaunchAgent(dryRun: Bool) throws {
    let label = currentBundleIdentifier()
    let directory = launchAgentsDirectory()
    let destination = LaunchAgentFiles.url(directory: directory, label: label)
    if dryRun {
        print("dry-run: would remove \(destination.path)")
        print("dry-run: launchctl bootout not called")
        return
    }
    _ = try? runLaunchctl(["bootout", "gui/\(getuid())", destination.path])
    try LaunchAgentFiles.remove(directory: directory, label: label)
    print("launch agent removed")
}

private func runLaunchctl(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw LaunchAgentCommandError.launchctl(process.terminationStatus)
    }
}
