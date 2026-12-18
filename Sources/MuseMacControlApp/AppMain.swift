import AppKit
import Darwin
import Foundation
import MuseMacControlCore
import MuseMacControlPlatform
import MuseProtocol

@MainActor
enum GUILaunch {
    static var openOnboarding = false
}

@main
@MainActor
enum MuseMacControlMain {
    static func main() {
        switch parseCLI(Array(CommandLine.arguments.dropFirst())) {
        case .failure(let error):
            if case .invalidPreview(let name) = error {
                fputs("unknown preview screen: \(name)\n", stderr)
            }
            fputs(cliUsage() + "\n", stderr)
            exit(2)
        case .success(let command):
            switch command {
            case .gui:
                launchGUI()
            case .version:
                print(museMacControlVersion)
            case .health:
                let text = (try? JSONValue.object(deviceHealth()).jsonText(pretty: true)) ?? "{}"
                print(text)
            case .status:
                printStatus(store: liveStore())
            case .checkPermissions:
                printPermissionReport()
            case .help:
                print(cliUsage())
            case .headless:
                print("MuseMacControl \(museMacControlVersion) headless")
                dispatchMain()
            case .runDaemon:
                runDaemon()
            case .importAuth(let path):
                exit(importAuthCLI(path: path, store: liveStore()))
            case .installLaunchAgent(let dryRun):
                do {
                    try installLaunchAgent(dryRun: dryRun)
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(1)
                }
            case .uninstallLaunchAgent(let dryRun):
                do {
                    try uninstallLaunchAgent(dryRun: dryRun)
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(1)
                }
            case .showOnboarding:
                GUILaunch.openOnboarding = true
                launchGUI()
            case .preview(let screen, let screenshot):
                runPreview(screen: screen, screenshotPath: screenshot)
            }
        }
    }

    private static let delegate = AppDelegate()

    private static func launchGUI() {
        KillSwitch.shared.use(UserDefaultsKillSwitchStore())
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func runDaemon() {
        KillSwitch.shared.use(UserDefaultsKillSwitchStore())
        let runtime = AppRuntime()
        let gate = ShutdownGate()
        installTerminationSignals {
            guard gate.begin() else { return }
            Task.detached {
                RedactingLogger(sink: StandardErrorLog()).info("shutting down")
                _ = await finishShutdown(timeout: .milliseconds(1500)) {
                    await runtime.shutdown()
                }
                Darwin.exit(0)
            }
        }
        Task {
            await runtime.monitor.start()
            await runtime.supervisor.connect()
        }
        dispatchMain()
    }

    private static func runPreview(screen: PreviewScreen, screenshotPath: String?) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let screenshotPath {
            app.appearance = NSAppearance(named: .aqua)
            do {
                try writePreviewPNG(screen: screen, to: screenshotPath)
                Darwin.exit(0)
            } catch {
                fputs("screenshot failed\n", stderr)
                Darwin.exit(1)
            }
        }
        let controller = previewWindow(screen: screen)
        controller.showWindow(nil)
        controller.window?.center()
        app.activate(ignoringOtherApps: true)
        app.run()
        Darwin.exit(0)
    }
}

final class AppRuntime: @unchecked Sendable {
    let store: CredentialStore
    let cache = StatusCache()
    let supervisor: ConnectionSupervisor
    let monitor: LifecycleMonitor
    var activity: ActivityLog { supervisor.activity }

    init() {
        let store = liveStore()
        self.store = store
        let supervisor = ConnectionSupervisor(store: store, api: MuseAPIClient(), cache: cache)
        self.supervisor = supervisor
        monitor = LifecycleMonitor(
            sleep: WorkspaceSleepSource(),
            network: PathMonitorSource(),
            link: supervisor
        )
    }

    func shutdown() async {
        await supervisor.stopConnecting()
        await monitor.stop()
        await supervisor.disconnect()
        closeAllTerminalSessions()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: AppRuntime?
    private var menu: MenuBarController?
    private var onboarding: OnboardingWindowController?
    private var dashboard: DashboardWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let runtime = AppRuntime()
        self.runtime = runtime
        let menu = MenuBarController(supervisor: runtime.supervisor, store: runtime.store, cache: runtime.cache)
        menu.openControlPanelHandler = { [weak self] in self?.openDashboard() }
        menu.openOnboardingHandler = { [weak self] in self?.openOnboarding() }
        self.menu = menu
        Task {
            await runtime.monitor.start()
            await runtime.supervisor.connect()
        }
        let permissions = currentPermissions()
        let hasCredentials = runtime.store.load()?.hasDeviceTokens == true
        if GUILaunch.openOnboarding || OnboardingStateMachine.shouldAutoOpen(
            hasCredentials: hasCredentials,
            screenRecording: permissions.screenRecording,
            accessibility: permissions.accessibility
        ) {
            openOnboarding()
        }
        installTerminationSignals {
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let runtime = runtime
        let group = DispatchGroup()
        group.enter()
        Task.detached {
            await runtime?.shutdown()
            group.leave()
        }
        _ = group.wait(timeout: .now() + 2)
    }

    private func openOnboarding() {
        guard let runtime else { return }
        if onboarding == nil {
            let model = OnboardingModel(store: runtime.store, supervisor: runtime.supervisor) { [weak self] in
                self?.finishOnboarding()
            }
            onboarding = OnboardingWindowController(model: model)
        }
        onboarding?.present()
    }

    private func openDashboard() {
        guard let runtime else { return }
        if dashboard == nil {
            let model = DashboardModel(runtime: runtime) { [weak self] in
                self?.openOnboarding()
            }
            dashboard = DashboardWindowController(model: model)
        }
        dashboard?.present()
    }

    private func finishOnboarding() {
        guard let runtime else { return }
        Task { await runtime.supervisor.connect() }
        openDashboard()
        onboarding?.close()
    }
}

private func liveStore() -> CredentialStore {
    let service = Bundle.main.bundleIdentifier ?? museMacControlBundleID
    return CredentialStore(backend: KeychainCredentialBackend(service: service))
}
