import AppKit
import Foundation
import MuseMacControlCore
import MuseProtocol

@main
@MainActor
enum MuseMacControlMain {
    static func main() {
        switch parseCLI(Array(CommandLine.arguments.dropFirst())) {
        case .failure:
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
        installTerminationSignals {
            Task.detached {
                await runtime.shutdown()
                exit(0)
            }
        }
        Task {
            await runtime.monitor.start()
            await runtime.supervisor.connect()
        }
        dispatchMain()
    }
}

final class AppRuntime: @unchecked Sendable {
    let store: CredentialStore
    let cache = StatusCache()
    let supervisor: ConnectionSupervisor
    let monitor: LifecycleMonitor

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
        await supervisor.disconnect()
        closeAllTerminalSessions()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: AppRuntime?
    private var menu: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let runtime = AppRuntime()
        self.runtime = runtime
        menu = MenuBarController(supervisor: runtime.supervisor, store: runtime.store, cache: runtime.cache)
        Task {
            await runtime.monitor.start()
            await runtime.supervisor.connect()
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
}

private func liveStore() -> CredentialStore {
    let service = Bundle.main.bundleIdentifier ?? museMacControlBundleID
    return CredentialStore(backend: KeychainCredentialBackend(service: service))
}
