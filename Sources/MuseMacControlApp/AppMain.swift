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
                runMainLoop()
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
            case .preview(let screen, let screenshot, let language):
                AppLocalization.shared.applyPreviewLanguage(language)
                runPreview(screen: screen, screenshotPath: screenshot)
            case .sendImage(let path, let message):
                exit(sendImageCLIBlocking(path: path, message: message, store: liveStore()))
            }
        }
    }

    private static let delegate = AppDelegate()

    private static func launchGUI() {
        KillSwitch.shared.use(UserDefaultsKillSwitchStore())
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    private static func runDaemon() {
        KillSwitch.shared.use(UserDefaultsKillSwitchStore())
        let runtime = AppRuntime()
        installProcessShutdown(gate: ShutdownGate()) {
            await runtime.shutdown()
        }
        MessagingSupervisor.shared.startIfEnabled()
        Task {
            await runtime.monitor.start()
            await runtime.supervisor.connect()
        }
        runMainLoop()
    }

    /// Keeps the real main pthread alive so MainActor and AppKit share it.
    /// `dispatchMain()` ends that thread and runs the main queue on workers.
    private static func runMainLoop() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        RunLoop.main.run()
        Darwin.exit(0)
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
        MessagingSupervisor.shared.attachConnection(supervisor)
        monitor = LifecycleMonitor(
            sleep: WorkspaceSleepSource(),
            network: PathMonitorSource(),
            link: supervisor
        )
    }

    func shutdown() async {
        LocalAdminReview.shared.detachGUI()
        await supervisor.stopConnecting()
        await monitor.stop()
        await supervisor.disconnect()
        closeAllTerminalSessions()
        MessagingSupervisor.shared.stopAll()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: AppRuntime?
    private let shutdownGate = ShutdownGate()
    private var menu: MenuBarController?
    private var onboarding: OnboardingWindowController?
    private var dashboard: DashboardWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime()
        self.runtime = runtime
        LocalAdminReview.shared.attachGUI(runtime.cache)
        let menu = MenuBarController(supervisor: runtime.supervisor, store: runtime.store, cache: runtime.cache)
        menu.openControlPanelHandler = { [weak self] in self?.openDashboard() }
        menu.openOnboardingHandler = { [weak self] in self?.openOnboarding() }
        menu.openUpdateHandler = { [weak self] in self?.openUpdates() }
        self.menu = menu
        OTAUpdater.shared.startBackgroundChecks()
        installProcessShutdown(gate: shutdownGate) {
            await runtime.shutdown()
        }
        MessagingSupervisor.shared.startIfEnabled()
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
        } else {
            openDashboard()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = onboarding?.window, window.isVisible || window.isMiniaturized {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openDashboard()
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard shutdownGate.begin() else { return .terminateLater }
        let runtime = runtime
        Task {
            _ = await runBoundedShutdown {
                await runtime?.shutdown()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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

    private func openUpdates() {
        openDashboard()
        dashboard?.presentUpdates()
    }

    private func finishOnboarding() {
        guard let runtime else { return }
        Task { await runtime.supervisor.connect() }
        openDashboard()
        onboarding?.close()
    }
}

private func installProcessShutdown(
    gate: ShutdownGate,
    operation: @escaping @Sendable () async -> Void
) {
    installTerminationSignals {
        Task.detached {
            guard await beginProcessShutdown(gate: gate, operation: operation) != nil else { return }
            Darwin.exit(0)
        }
    }
}

private func liveStore() -> CredentialStore {
    let service = Bundle.main.bundleIdentifier ?? museMacControlBundleID
    return CredentialStore(backend: KeychainCredentialBackend(service: service))
}
