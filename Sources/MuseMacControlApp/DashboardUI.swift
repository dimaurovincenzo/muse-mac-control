import AppKit
import SwiftUI
import MuseMacControlCore
import MuseMacControlPlatform

struct DashboardContent: Equatable {
    var state: ConnectionState
    var deviceName: String
    var killSwitch: Bool
    var uptime: String
    var commands: Int
    var ptySessions: Int
    var capabilities: Int
    var permissions: [PermissionCardModel]
    var launchAtLogin: Bool
    var activity: [ActivityLineModel]
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published private(set) var content: DashboardContent
    private let live: LiveDashboard?
    private var timer: Timer?
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func preview() -> DashboardModel {
        DashboardModel(content: DashboardContent(
            state: .connected,
            deviceName: "Demo Mac",
            killSwitch: false,
            uptime: "12:40",
            commands: 18,
            ptySessions: 1,
            capabilities: CommandRegistry.capabilityCount,
            permissions: [
                PermissionCardModel(id: "screen", title: "Screen Recording", detail: "Required for visual control", pill: "Granted", tone: .good),
                PermissionCardModel(id: "accessibility", title: "Accessibility", detail: "Required for input and UI inspection", pill: "Granted", tone: .good),
                PermissionCardModel(id: "automation", title: "Automation", detail: "Optional. Requested on demand by macOS", pill: "On Demand", tone: .neutral),
            ],
            launchAtLogin: false,
            activity: [
                ActivityLineModel(id: 1, time: "12:00:01", level: "info", category: "connection", message: "phase connecting"),
                ActivityLineModel(id: 2, time: "12:00:02", level: "info", category: "connection", message: "virtual machines: 1"),
                ActivityLineModel(id: 3, time: "12:00:02", level: "info", category: "connection", message: "phase connected"),
                ActivityLineModel(id: 4, time: "12:00:05", level: "info", category: "command", message: "device.health ok"),
                ActivityLineModel(id: 5, time: "12:00:09", level: "info", category: "command", message: "screen.capture ok"),
            ]
        ))
    }

    init(runtime: AppRuntime, openSetup: @escaping @MainActor () -> Void) {
        live = LiveDashboard(runtime: runtime, openSetup: openSetup, deviceName: Self.localDeviceName())
        content = DashboardContent(
            state: .disconnected,
            deviceName: Self.localDeviceName(),
            killSwitch: false,
            uptime: "00:00",
            commands: 0,
            ptySessions: 0,
            capabilities: CommandRegistry.capabilityCount,
            permissions: [],
            launchAtLogin: false,
            activity: []
        )
        refresh()
    }

    private init(content: DashboardContent) {
        self.content = content
        self.live = nil
    }

    func start() {
        guard live != nil, timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard let live else { return }
        let status = live.runtime.cache.current()
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        content = DashboardContent(
            state: status.state,
            deviceName: live.deviceName,
            killSwitch: KillSwitch.shared.isActive(),
            uptime: formatUptime(status.uptime()),
            commands: status.commandsExecuted,
            ptySessions: activeTerminalSessionCount(),
            capabilities: CommandRegistry.capabilityCount,
            permissions: permissionCards(from: currentPermissions()),
            launchAtLogin: LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label),
            activity: live.runtime.activity.snapshot().map { entry in
                ActivityLineModel(
                    id: Int(entry.id),
                    time: clock.string(from: entry.timestamp),
                    level: entry.level.rawValue,
                    category: entry.category,
                    message: entry.message
                )
            }
        )
    }

    func setKillSwitch(_ active: Bool) {
        guard let live else { return }
        Task {
            await live.runtime.supervisor.setKillSwitch(active: active)
            refresh()
        }
    }

    func connect() {
        guard let live else { return }
        Task {
            await live.runtime.supervisor.connect()
            refresh()
        }
    }

    func disconnect() {
        guard let live else { return }
        Task {
            await live.runtime.supervisor.disconnect()
            refresh()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard live != nil else { return }
        do {
            if enabled {
                try installLaunchAgent(dryRun: false)
            } else {
                try uninstallLaunchAgent(dryRun: false)
            }
            refresh()
        } catch {
            return
        }
    }

    func openSetup() {
        live?.openSetup()
    }

    func openSettings(_ id: String) {
        guard live != nil else { return }
        let text: String
        switch id {
        case "screen": text = SettingsURL.screenRecording
        case "accessibility": text = SettingsURL.accessibility
        default: text = SettingsURL.automation
        }
        guard let url = URL(string: text) else { return }
        NSWorkspace.shared.open(url)
    }

    func recheck() { refresh() }

    func clearActivity() {
        guard let live else { return }
        live.runtime.activity.clear()
        refresh()
    }

    private static func localDeviceName() -> String {
        let name = Host.current().localizedName ?? ""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mac" : trimmed
    }
}

private struct LiveDashboard {
    var runtime: AppRuntime
    var openSetup: @MainActor () -> Void
    var deviceName: String
}

struct DashboardView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            metrics
            permissions
            actions
            activity
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("MuseMacControl")
                    .font(.system(size: 20, weight: .semibold))
                Text(model.content.deviceName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StatusPill(title: connectionTitle(model.content.state), color: connectionColor(model.content.state))
            Toggle("Kill Switch", isOn: Binding(
                get: { model.content.killSwitch },
                set: { model.setKillSwitch($0) }
            ))
            .toggleStyle(.switch)
            .tint(.red)
            .labelsHidden()
            Text("Kill Switch")
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private var metrics: some View {
        HStack(spacing: 10) {
            MetricCard(title: "Status", value: connectionTitle(model.content.state), caption: "Uptime \(model.content.uptime)")
            MetricCard(title: "Commands", value: "\(model.content.commands)", caption: "Executed")
            MetricCard(title: "PTY Sessions", value: "\(model.content.ptySessions)", caption: "Active")
            MetricCard(title: "Capabilities", value: "\(model.content.capabilities)", caption: "Commands exposed")
        }
    }

    private var permissions: some View {
        HStack(spacing: 10) {
            ForEach(model.content.permissions) { card in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(card.title).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        TonePill(title: card.pill, tone: card.tone)
                    }
                    Button("Open Settings") { model.openSettings(card.id) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Connect") { model.connect() }
            Button("Disconnect") { model.disconnect() }
            Toggle("Start at Login", isOn: Binding(
                get: { model.content.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            Spacer()
            Button("Re-check") { model.recheck() }
            Button("Open Setup") { model.openSetup() }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent Activity")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Clear") { model.clearActivity() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if model.content.activity.isEmpty {
                        Text("No activity yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                    ForEach(model.content.activity) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.time)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 64, alignment: .leading)
                            Text(line.level.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(line.level == "error" ? Color.red : Color.accentColor)
                                .frame(width: 44, alignment: .leading)
                            Text(line.message)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(cardBackground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
final class DashboardWindowController: NSWindowController {
    let model: DashboardModel

    init(model: DashboardModel) {
        self.model = model
        let host = NSHostingController(rootView: DashboardView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "MuseMacControl"
        window.setContentSize(NSSize(width: 820, height: 620))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        model.start()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
