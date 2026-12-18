import Foundation

public enum PreviewScreen: String, Sendable, Equatable, CaseIterable {
    case onboardingWelcome = "onboarding-welcome"
    case onboardingAuth = "onboarding-auth"
    case onboardingPermissions = "onboarding-permissions"
    case onboardingReady = "onboarding-ready"
    case dashboard
}

public enum CLICommand: Sendable, Equatable {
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
    case showOnboarding
    case preview(PreviewScreen, screenshot: String?, language: PreviewLanguage?)
    case sendImage(path: String, message: String?)
}

public enum CLIParseError: Error, Equatable {
    case usage
    case invalidPreview(String)
}

public func parseCLI(_ arguments: [String]) -> Result<CLICommand, CLIParseError> {
    var dryRun = false
    var command: CLICommand?
    var screenshot: String?
    var previewLanguage: PreviewLanguage?
    var message: String?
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
        case "--show-onboarding":
            if command != nil { return .failure(.usage) }
            command = .showOnboarding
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
        case "--preview-ui":
            if command != nil { return .failure(.usage) }
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return .failure(.usage) }
            let name = arguments[index]
            guard let screen = PreviewScreen(rawValue: name) else { return .failure(.invalidPreview(name)) }
            command = .preview(screen, screenshot: nil, language: nil)
        case "--screenshot-out":
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return .failure(.usage) }
            screenshot = arguments[index]
        case "--preview-language":
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return .failure(.usage) }
            guard let language = PreviewLanguage(rawValue: arguments[index]) else { return .failure(.usage) }
            previewLanguage = language
        case "--send-image":
            if command != nil { return .failure(.usage) }
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return .failure(.usage) }
            command = .sendImage(path: arguments[index], message: nil)
        case "--message":
            index += 1
            guard index < arguments.count else { return .failure(.usage) }
            message = arguments[index]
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
    if screenshot != nil || previewLanguage != nil {
        guard case .preview(let screen, _, _) = command else { return .failure(.usage) }
        return .success(.preview(screen, screenshot: screenshot, language: previewLanguage))
    }
    if let message {
        guard case .sendImage(let path, _) = command else { return .failure(.usage) }
        return .success(.sendImage(path: path, message: message))
    }
    return .success(command ?? .gui)
}

public func cliUsage() -> String {
    """
    MuseMacControl \(museMacControlVersion)

    Usage:
      MuseMacControl [--version | --health | --status | --check-permissions | --help]
      MuseMacControl --import-auth <path>
      MuseMacControl --install-launch-agent [--dry-run]
      MuseMacControl --uninstall-launch-agent [--dry-run]
      MuseMacControl --run-daemon
      MuseMacControl --headless
      MuseMacControl --show-onboarding
      MuseMacControl --preview-ui <screen> [--screenshot-out <path>] [--preview-language en|it|system]
      MuseMacControl --send-image <path> [--message <text>]

    --version              Print the version and exit.
    --health               Print device.health JSON and exit.
    --status               Print redacted credential presence, launch agent, telemetry, and permissions.
    --check-permissions    Print Screen Recording, Accessibility, and Automation. Exit 0.
    --import-auth <path>   Read a muse-auth state JSON file at this path and store it in the Keychain.
    --install-launch-agent Install a login item for this app bundle. --dry-run prints the plan only.
    --uninstall-launch-agent
                           Remove that login item. --dry-run does not change the system.
    --run-daemon           Headless connection loop. Exits on SIGTERM or SIGINT.
    --headless             Stay running with no menu and no connection loop.
    --show-onboarding      Start the menu-bar app and open Setup.
    --preview-ui <screen>  Open one screen with synthetic demo data. No Keychain and no network.
                           Screens: onboarding-welcome, onboarding-auth, onboarding-permissions,
                           onboarding-ready, dashboard.
    --screenshot-out <path>
                           With --preview-ui, write a 2x PNG of that screen and exit.
    --preview-language en|it|system
                           With --preview-ui, render that screen in English, Italian, or the current language.
    --send-image <path>    Post a JPEG, PNG, GIF, or WebP file to Muse chat and exit.
                           Uses Keychain credentials. --message adds optional chat text.
    --help                 Print this text.

    With no flag, the menu-bar app starts. The login item starts that same app with no arguments.
    """
}
