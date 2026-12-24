import AppKit
import Combine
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
    private var languageObserver: NSObjectProtocol?
    private var updateObserver: AnyCancellable?
    var openControlPanelHandler: (@MainActor () -> Void)?
    var openOnboardingHandler: (@MainActor () -> Void)?
    var openUpdateHandler: (@MainActor () -> Void)?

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
        installMainMenu()
        apply(cache.current())
        cache.setListener { [weak self] status in
            Task { @MainActor in
                self?.apply(status)
            }
        }
        languageObserver = NotificationCenter.default.addObserver(
            forName: AppLocalization.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.installMainMenu()
                self.apply(self.latest)
                if let menu = self.statusItem.menu { self.rebuild(menu) }
            }
        }
        updateObserver = OTAUpdater.shared.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                guard let self, let menu = self.statusItem.menu else { return }
                self.rebuild(menu)
            }
        }
    }

    private func installMainMenu() {
        let loc = AppLocalization.shared
        let main = NSMenu()
        let app = NSMenu(title: loc.string(.appName))
        main.addItem(withTitle: app.title, action: nil, keyEquivalent: "").submenu = app
        app.addItem(item(loc.string(.openControlPanel), action: #selector(openControlPanel)))
        app.addItem(withTitle: loc.string(.closeWindow), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(.separator())
        app.addItem(withTitle: loc.string(.quit), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = NSMenu(title: loc.string(.editMenu))
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: loc.string(.undoEdit), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: loc.string(.redoEdit), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: loc.string(.cutText), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: loc.string(.copyCode), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: loc.string(.pasteText), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: loc.string(.selectAllText), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }

    func menuWillOpen(_ menu: NSMenu) {
        latest = cache.current()
        latest.activePTYSessions = activeTerminalSessionCount()
        rebuild(menu)
    }

    private func apply(_ status: ConnectionStatus) {
        latest = status
        let loc = AppLocalization.shared
        let symbol: String
        let label: String
        switch status.state {
        case .connected:
            symbol = "checkmark.circle"
            label = loc.string(.connected)
        case .connecting, .reconnecting:
            symbol = "arrow.triangle.2.circlepath"
            label = status.state == .connecting ? loc.string(.connecting) : loc.string(.reconnecting)
        case .killSwitchActive:
            symbol = "hand.raised"
            label = loc.string(.paused)
        case .missingCredentials:
            symbol = "key"
            label = loc.string(.credentialsMissingBadge)
        case .disconnected:
            symbol = "circle"
            label = loc.string(.disconnected)
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = label
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = latest
        let loc = AppLocalization.shared
        menu.addItem(disabled("\(loc.string(.state)): \(title(status.state))"))
        menu.addItem(disabled("\(loc.string(.vm)): \(status.vmID ?? loc.string(.none))"))
        menu.addItem(disabled("\(loc.string(.uptime)): \(uptimeText(status))"))
        menu.addItem(disabled("\(loc.string(.commands)): \(status.commandsExecuted)"))
        menu.addItem(disabled("\(loc.string(.ptySessions)): \(status.activePTYSessions)"))
        if MessagingSettings.messagingEnabled {
            let count = MessagingStoreFiles.enabledAccounts().count
            menu.addItem(disabled(loc.format(.messagingActiveAccounts, count)))
        }
        menu.addItem(.separator())

        let kill = item(loc.string(.killSwitch), action: #selector(toggleKillSwitch))
        kill.state = KillSwitch.shared.isActive() ? .on : .off
        menu.addItem(kill)
        menu.addItem(.separator())

        menu.addItem(disabled(loc.string(.permissions)))
        let permissions = currentPermissions()
        menu.addItem(disabled("\(loc.string(.screenRecording)): \(permissions.screenRecording ? loc.string(.granted) : loc.string(.missing))"))
        menu.addItem(disabled("\(loc.string(.accessibility)): \(permissions.accessibility ? loc.string(.granted) : loc.string(.missing))"))
        menu.addItem(disabled("\(loc.string(.automation)): \(automationMenuValue(permissions.automation))"))
        menu.addItem(item(loc.string(.openScreenRecordingSettings), action: #selector(openScreenRecording)))
        menu.addItem(item(loc.string(.openAccessibilitySettings), action: #selector(openAccessibility)))
        menu.addItem(item(loc.string(.openAutomationSettings), action: #selector(openAutomation)))
        menu.addItem(item(loc.string(.recheckPermissions), action: #selector(recheckPermissions)))
        menu.addItem(.separator())

        menu.addItem(item(loc.string(.importCredentials), action: #selector(importCredentials)))
        let connectItem = item(loc.string(status.state == .connected ? .reconnect : .connect), action: #selector(connect))
        connectItem.isEnabled = !KillSwitch.shared.isActive() && [.connected, .disconnected].contains(status.state)
        menu.addItem(connectItem)
        let disconnectItem = item(loc.string(.disconnect), action: #selector(disconnect))
        disconnectItem.isEnabled = !KillSwitch.shared.isActive() && status.state.canDisconnect
        menu.addItem(disconnectItem)
        menu.addItem(.separator())

        let login = item(loc.string(.launchAtLogin), action: #selector(toggleLaunchAtLogin))
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        login.state = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label) ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(item(loc.string(.openControlPanel), action: #selector(openControlPanel)))
        menu.addItem(item(loc.string(.openSetupMenu), action: #selector(openOnboarding)))
        menu.addItem(item(updateMenuTitle(), action: #selector(checkForUpdates)))
        menu.addItem(languageMenu())
        menu.addItem(.separator())
        let quit = item(loc.string(.quit), action: #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func languageMenu() -> NSMenuItem {
        let loc = AppLocalization.shared
        let root = NSMenuItem(title: loc.string(.language), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let current = loc.language
        submenu.addItem(languageItem(loc.string(.languageSystem), language: .system, current: current))
        submenu.addItem(languageItem(loc.string(.languageEnglish), language: .english, current: current))
        submenu.addItem(languageItem(loc.string(.languageItalian), language: .italian, current: current))
        root.submenu = submenu
        return root
    }

    private func languageItem(_ title: String, language: AppLanguage, current: AppLanguage) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selectLanguage(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = language.rawValue
        item.state = current == language ? .on : .off
        return item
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
        let loc = AppLocalization.shared
        switch state {
        case .disconnected: return loc.string(.disconnected)
        case .connecting: return loc.string(.connecting)
        case .connected: return loc.string(.connected)
        case .reconnecting: return loc.string(.reconnecting)
        case .killSwitchActive: return loc.string(.paused)
        case .missingCredentials: return loc.string(.credentialsMissingBadge)
        }
    }

    private func automationMenuValue(_ state: AutomationPermissionState) -> String {
        let loc = AppLocalization.shared
        switch state {
        case .granted: return loc.string(.granted)
        case .missing: return loc.string(.missing)
        case .unknown: return loc.string(.onDemand)
        }
    }

    private func uptimeText(_ status: ConnectionStatus) -> String {
        formatUptime(status.uptime())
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

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let language = AppLanguage(rawValue: raw) else { return }
        LocalizationController.shared.set(language)
    }

    @objc private func importCredentials() {
        let loc = AppLocalization.shared
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = loc.string(.chooseJSON)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let store = store
        let supervisor = supervisor
        Task.detached {
            do {
                let report = try importAuthState(from: url, into: store)
                await supervisor.credentialsDidChange()
                await MainActor.run { self.alert(AppLocalization.shared.string(.credentials), localizedImportSummary(report)) }
            } catch {
                await MainActor.run { self.alert(AppLocalization.shared.string(.credentials), AppLocalization.shared.string(.importFailed)) }
            }
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        let installed = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label)
        Task {
            do {
                try await updateLoginItem(!installed)
            } catch {
                alert(AppLocalization.shared.string(.launchAtLogin), AppLocalization.shared.string(.launchAtLoginFailed))
            }
        }
    }

    @objc private func openScreenRecording() { open(SettingsURL.screenRecording) }
    @objc private func openAccessibility() { open(SettingsURL.accessibility) }
    @objc private func openAutomation() { open(SettingsURL.automation) }

    @objc private func recheckPermissions() {
        let loc = AppLocalization.shared
        let report = permissionCards(from: currentPermissions())
            .map { $0.title + " · " + $0.pill }
            .joined(separator: "\n")
        alert(loc.string(.permissions), report)
    }

    @objc private func openControlPanel() { openControlPanelHandler?() }
    @objc private func openOnboarding() { openOnboardingHandler?() }

    @objc private func checkForUpdates() {
        openUpdateHandler?()
    }

    private func updateMenuTitle() -> String {
        let loc = AppLocalization.shared
        if case .available(let release) = OTAUpdater.shared.state {
            return loc.format(.updateAvailableMenu, release.version.description)
        }
        return loc.string(.checkForUpdates)
    }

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
        alert.addButton(withTitle: AppLocalization.shared.string(.ok))
        alert.runModal()
    }
}
