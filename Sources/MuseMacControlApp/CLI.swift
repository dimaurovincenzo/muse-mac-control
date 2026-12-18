import Darwin
import Foundation
import MuseMacControlCore
import MuseMacControlPlatform
import MuseProtocol

enum CLICommand: Equatable {
    case gui
    case version
    case health
    case status
    case checkPermissions
    case help
    case headless
    case runDaemon
    case importAuth(String)
    case installLaunchAgent(dryRun: Bool)
    case uninstallLaunchAgent(dryRun: Bool)
}

enum CLIParseError: Error, Equatable {
    case usage
}

func parseCLI(_ arguments: [String]) -> Result<CLICommand, CLIParseError> {
    var dryRun = false
    var command: CLICommand?
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "--dry-run":
            dryRun = true
        case "--version":
            if command != nil { return .failure(.usage) }
            command = .version
        case "--health":
            if command != nil { return .failure(.usage) }
            command = .health
        case "--status":
            if command != nil { return .failure(.usage) }
            command = .status
        case "--check-permissions":
            if command != nil { return .failure(.usage) }
            command = .checkPermissions
        case "--help", "-h":
            if command != nil { return .failure(.usage) }
            command = .help
        case "--headless":
            if command != nil { return .failure(.usage) }
            command = .headless
        case "--run-daemon":
            if command != nil { return .failure(.usage) }
            command = .runDaemon
        case "--import-auth":
            if command != nil { return .failure(.usage) }
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return .failure(.usage) }
            command = .importAuth(arguments[index])
        case "--install-launch-agent":
            if command != nil { return .failure(.usage) }
            command = .installLaunchAgent(dryRun: false)
        case "--uninstall-launch-agent":
            if command != nil { return .failure(.usage) }
            command = .uninstallLaunchAgent(dryRun: false)
        default:
            return .failure(.usage)
        }
        index += 1
    }
    if dryRun {
        switch command {
        case .installLaunchAgent:
            return .success(.installLaunchAgent(dryRun: true))
        case .uninstallLaunchAgent:
            return .success(.uninstallLaunchAgent(dryRun: true))
        default:
            return .failure(.usage)
        }
    }
    return .success(command ?? .gui)
}

func cliUsage() -> String {
    """
    MuseMacControl \(museMacControlVersion)

    Usage:
      MuseMacControl [--version | --health | --status | --check-permissions | --help]
      MuseMacControl --import-auth <path>
      MuseMacControl --install-launch-agent [--dry-run]
      MuseMacControl --uninstall-launch-agent [--dry-run]
      MuseMacControl --run-daemon
      MuseMacControl --headless

    --version              Print the version and exit.
    --health               Print device.health JSON and exit.
    --status               Print redacted credential presence, launch agent, and permissions.
    --check-permissions    Print Screen Recording, Accessibility, and Automation. Exit 0.
    --import-auth <path>   Read a muse-auth state JSON file at this path and store it in the Keychain.
    --install-launch-agent Install a login item for this app bundle. --dry-run prints the plan only.
    --uninstall-launch-agent
                           Remove that login item. --dry-run does not change the system.
    --run-daemon           Headless connection loop. Exits on SIGTERM or SIGINT.
    --headless             Stay running with no menu and no connection loop.
    --help                 Print this text.

    With no flag, the menu-bar app starts. The login item starts that same app with no arguments.
    """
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
