import AppKit
import Foundation
import MuseMacControlCore
import MuseMacControlPlatform

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let supervisor: ConnectionSupervisor
    private let store: CredentialStore
    private let cache: StatusCache
    private var latest = ConnectionStatus(state: .disconnected)
    var openControlPanelHandler: (@MainActor () -> Void)?
    var openOnboardingHandler: (@MainActor () -> Void)?

    init(supervisor: ConnectionSupervisor, store: CredentialStore, cache: StatusCache) {
        self.supervisor = supervisor
        self.store = store
        self.cache = cache
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        apply(cache.current())
        cache.setListener { [weak self] status in
            Task { @MainActor in
                self?.apply(status)
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        latest = cache.current()
        latest.activePTYSessions = activeTerminalSessionCount()
        rebuild(menu)
    }

    private func apply(_ status: ConnectionStatus) {
        latest = status
        let symbol: String
        let label: String
        switch status.state {
        case .connected:
            symbol = "checkmark.circle"
            label = "Connected"
        case .connecting, .reconnecting:
            symbol = "arrow.triangle.2.circlepath"
            label = status.state == .connecting ? "Connecting" : "Reconnecting"
        case .killSwitchActive:
            symbol = "hand.raised"
            label = "Kill switch"
        case .missingCredentials:
            symbol = "key"
            label = "Credentials missing"
        case .disconnected:
            symbol = "circle"
            label = "Disconnected"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = label
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = latest
        menu.addItem(disabled("State: \(title(status.state))"))
        menu.addItem(disabled("VM: \(status.vmID ?? "none")"))
        menu.addItem(disabled("Uptime: \(uptimeText(status))"))
        menu.addItem(disabled("Commands: \(status.commandsExecuted)"))
        menu.addItem(disabled("PTY sessions: \(status.activePTYSessions)"))
        menu.addItem(.separator())

        let kill = item("Kill Switch", action: #selector(toggleKillSwitch))
        kill.state = KillSwitch.shared.isActive() ? .on : .off
        menu.addItem(kill)
        menu.addItem(.separator())

        menu.addItem(disabled("Permissions"))
        let permissions = currentPermissions()
        menu.addItem(disabled("Screen Recording: \(permissions.screenRecording ? "granted" : "missing")"))
        menu.addItem(disabled("Accessibility: \(permissions.accessibility ? "granted" : "missing")"))
        menu.addItem(disabled("Automation: \(permissions.automation.rawValue)"))
        menu.addItem(item("Open Screen Recording Settings", action: #selector(openScreenRecording)))
        menu.addItem(item("Open Accessibility Settings", action: #selector(openAccessibility)))
        menu.addItem(item("Open Automation Settings", action: #selector(openAutomation)))
        menu.addItem(item("Recheck permissions", action: #selector(recheckPermissions)))
        menu.addItem(.separator())

        menu.addItem(item("Import muse-auth credentials...", action: #selector(importCredentials)))
        menu.addItem(item("Connect", action: #selector(connect)))
        menu.addItem(item("Disconnect", action: #selector(disconnect)))
        menu.addItem(.separator())

        let login = item("Launch at login", action: #selector(toggleLaunchAtLogin))
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        login.state = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label) ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(item("Open Control Panel…", action: #selector(openControlPanel)))
        menu.addItem(item("Open Setup / Onboarding…", action: #selector(openOnboarding)))
        menu.addItem(.separator())
        let quit = item("Quit MuseMacControl", action: #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func item(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func title(_ state: ConnectionState) -> String {
        switch state {
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .reconnecting: return "reconnecting"
        case .killSwitchActive: return "kill switch active"
        case .missingCredentials: return "missing credentials"
        }
    }

    private func uptimeText(_ status: ConnectionStatus) -> String {
        let seconds = Int(status.uptime())
        return "\(seconds)s"
    }

    @objc private func toggleKillSwitch() {
        let active = !KillSwitch.shared.isActive()
        Task {
            await supervisor.setKillSwitch(active: active)
        }
    }

    @objc private func connect() {
        Task { await supervisor.connect() }
    }

    @objc private func disconnect() {
        Task { await supervisor.disconnect() }
    }

    @objc private func importCredentials() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a muse-auth state JSON file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let store = store
        Task.detached {
            do {
                let report = try importAuthState(from: url, into: store)
                await MainActor.run { self.alert("Credentials", report.description) }
            } catch {
                await MainActor.run { self.alert("Import failed", String(describing: error)) }
            }
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        let installed = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label)
        Task.detached {
            do {
                if installed {
                    try uninstallLaunchAgent(dryRun: false)
                } else {
                    try installLaunchAgent(dryRun: false)
                }
            } catch {
                await MainActor.run { self.alert("Launch at login", String(describing: error)) }
            }
        }
    }

    @objc private func openScreenRecording() { open(SettingsURL.screenRecording) }
    @objc private func openAccessibility() { open(SettingsURL.accessibility) }
    @objc private func openAutomation() { open(SettingsURL.automation) }

    @objc private func recheckPermissions() {
        if let menu = statusItem.menu { menuWillOpen(menu) }
    }

    @objc private func openControlPanel() { openControlPanelHandler?() }
    @objc private func openOnboarding() { openOnboardingHandler?() }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func open(_ text: String) {
        guard let url = URL(string: text) else { return }
        NSWorkspace.shared.open(url)
    }

    private func alert(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
