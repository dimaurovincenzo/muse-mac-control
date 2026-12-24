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
    var avgExecMS: Int
    var avgGapMS: Int
    var ptySessions: Int
    var capabilities: Int
    var permissions: [PermissionCardModel]
    var launchAtLogin: Bool
    var activity: [ActivityLineModel]
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published var messagesSelected = false
    @Published var visible = false
    @Published var showUpdateSheet = false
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
            avgExecMS: 4,
            avgGapMS: 1840,
            ptySessions: 1,
            capabilities: CommandRegistry.capabilityCount,
            permissions: permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: true, automation: .unknown)),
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
        live = LiveDashboard(runtime: runtime, openSetup: openSetup, deviceName: localMachineName())
        content = DashboardContent(
            state: .disconnected,
            deviceName: localMachineName(),
            killSwitch: false,
            uptime: "00:00",
            commands: 0,
            avgExecMS: 0,
            avgGapMS: 0,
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

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        if live == nil {
            var copy = content
            copy.permissions = permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: true, automation: .unknown))
            content = copy
            return
        }
        guard let live else { return }
        let status = live.runtime.cache.current()
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        let telemetry = CommandTelemetry.shared.summaryJSON()
        content = DashboardContent(
            state: status.state,
            deviceName: live.deviceName,
            killSwitch: KillSwitch.shared.isActive(),
            uptime: formatUptime(status.uptime()),
            commands: telemetry["total_commands"]?.int ?? status.commandsExecuted,
            avgExecMS: telemetry["avg_exec_ms"]?.int ?? 0,
            avgGapMS: telemetry["avg_gap_ms"]?.int ?? 0,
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

    func togglePause() {
        setKillSwitch(!content.killSwitch)
    }

    func signOut() {
        guard let live else { return }
        try? live.runtime.store.clear()
        Task {
            await live.runtime.supervisor.disconnect()
            refresh()
            live.openSetup()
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
}

private struct LiveDashboard {
    var runtime: AppRuntime
    var openSetup: @MainActor () -> Void
    var deviceName: String
}

struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var localization = LocalizationController.shared
    @ObservedObject var updater = OTAUpdater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            metrics
            telemetry
            permissions
            actions
            updatesCard
            activity
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: AppLocalization.didChangeNotification)) { _ in
            model.refresh()
        }
    }

    private var updatesCard: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(localization.t(.updates))
                    .font(.system(size: 13, weight: .semibold))
                Text("\(localization.t(.currentVersion)): v\(OTAUpdater.currentAppVersion().description)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("\(localization.t(.lastChecked)): \(lastCheckText)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(localization.t(.autoCheckUpdates), isOn: $updater.autoCheckEnabled)
                .toggleStyle(.switch)
            Button(localization.t(.checkForUpdates)) {
                Task {
                    await updater.checkForUpdates(userInitiated: true)
                    model.showUpdateSheet = true
                }
            }
            .disabled(updaterBusy)
        }
        .padding(12)
        .background(cardBackground)
    }

    private var lastCheckText: String {
        guard let date = updater.lastCheckedAt else { return localization.t(.neverChecked) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: localization.resolved == .italian ? "it_IT" : "en_US")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private var updaterBusy: Bool {
        switch updater.state {
        case .checking, .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppIconView(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(localization.t(.appName))
                    .font(.system(size: 20, weight: .semibold))
                Text(model.content.deviceName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            LanguagePicker()
            StatusPill(
                title: connectionTitle(model.content.state, killSwitch: model.content.killSwitch),
                color: connectionColor(model.content.killSwitch ? .killSwitchActive : model.content.state)
            )
            Toggle(localization.t(.killSwitch), isOn: Binding(
                get: { model.content.killSwitch },
                set: { model.setKillSwitch($0) }
            ))
            .toggleStyle(.switch)
            .tint(.red)
            .labelsHidden()
            Text(localization.t(.killSwitch))
                .font(.system(size: 12, weight: .semibold))
        }
    }

    private var metrics: some View {
        HStack(spacing: 10) {
            MetricCard(
                title: localization.t(.status),
                value: connectionTitle(model.content.state, killSwitch: model.content.killSwitch),
                caption: "\(localization.t(.uptime)) \(model.content.uptime)"
            )
            MetricCard(title: localization.t(.commands), value: "\(model.content.commands)", caption: localization.t(.telemetry))
            MetricCard(title: localization.t(.ptySessions), value: "\(model.content.ptySessions)", caption: localization.t(.active))
            MetricCard(title: localization.t(.capabilities), value: "\(model.content.capabilities)", caption: localization.t(.commandsExposed))
        }
    }

    private var telemetry: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(localization.t(.telemetry))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(model.content.commands)")
                    .font(.system(size: 18, weight: .semibold))
                Text(localization.t(.commands))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Divider().frame(height: 44)
            telemetryValue(title: localization.t(.avgExec), value: "\(model.content.avgExecMS) ms")
            telemetryValue(title: localization.t(.avgGap), value: "\(model.content.avgGapMS) ms")
            Spacer()
        }
        .padding(12)
        .background(cardBackground)
    }

    private func telemetryValue(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .semibold))
        }
        .frame(minWidth: 110, alignment: .leading)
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
                    Button(localization.t(.openSystemSettings)) { model.openSettings(card.id) }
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
            Button(localization.t(.reconnect)) { model.connect() }
            Button(localization.t(.disconnect)) { model.disconnect() }
            Button(model.content.killSwitch ? localization.t(.resume) : localization.t(.pause)) { model.togglePause() }
            Toggle(localization.t(.startAtLogin), isOn: Binding(
                get: { model.content.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            Spacer()
            Button(localization.t(.recheck)) { model.recheck() }
            Button(localization.t(.signOut)) { model.signOut() }
            Button(localization.t(.openSetup)) { model.openSetup() }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localization.t(.recentActivity))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(localization.t(.clear)) { model.clearActivity() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if model.content.activity.isEmpty {
                        Text(localization.t(.noActivity))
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
final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    let model: DashboardModel
    private var languageObserver: NSObjectProtocol?

    init(model: DashboardModel) {
        self.model = model
        let host = NSHostingController(rootView: ControlPanelView(dashboard: model))
        let window = NSWindow(contentViewController: host)
        window.title = AppLocalization.shared.string(.appName)
        window.setContentSize(NSSize(width: 920, height: 740))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = NSSize(width: 860, height: 600)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        languageObserver = NotificationCenter.default.addObserver(
            forName: AppLocalization.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.title = AppLocalization.shared.string(.appName)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        model.visible = true
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.visible = window?.occlusionState.contains(.visible) == true
    }

    func windowWillClose(_ notification: Notification) {
        model.visible = false
    }

    func presentUpdates() {
        present()
        Task { @MainActor in
            await OTAUpdater.shared.checkForUpdates(userInitiated: true)
            model.showUpdateSheet = true
        }
    }
}

struct OTAUpdateSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject var updater = OTAUpdater.shared
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localization.t(.updates))
                .font(.system(size: 18, weight: .semibold))
            versionRow
            notes
            statusLine
            if showsProgress {
                ProgressView(value: progressValue)
                Text(localization.t(.updateProgress))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(localization.t(.adHocPermissionNote))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(localization.t(.openOnGitHub)) { openGitHub() }
                    .disabled(release == nil)
                Spacer()
                Button(localization.t(.updateLater)) { isPresented = false }
                    .disabled(installing)
                Button(localization.t(.updateAndRestart)) {
                    guard let release else { return }
                    Task { await updater.downloadAndInstall(release) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(release == nil || installing)
            }
        }
        .padding(20)
        .frame(width: 520, height: 460)
    }

    private var release: OTAReleaseInfo? {
        switch updater.state {
        case .available(let info), .downloading(let info, _), .verifying(let info), .installing(let info):
            return info
        default:
            return nil
        }
    }

    private var versionRow: some View {
        HStack(spacing: 24) {
            labeled(localization.t(.installedVersion), "v\(OTAUpdater.currentAppVersion().description)")
            labeled(localization.t(.newVersion), release.map { "v\($0.version.description)" } ?? "—")
            Spacer()
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold))
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localization.t(.releaseNotes))
                .font(.system(size: 12, weight: .semibold))
            ScrollView {
                Text(release?.releaseNotes.isEmpty == false ? (release?.releaseNotes ?? "") : statusText)
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
            .background(cardBackground)
        }
    }

    private var statusLine: some View {
        Text(statusText)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
    }

    private var statusText: String {
        switch updater.state {
        case .checking: return localization.t(.checkingForUpdates)
        case .upToDate: return localization.t(.updateUpToDate)
        case .available(let info): return localization.format(.updateAvailableBanner, info.version.description)
        case .downloading: return localization.t(.downloadingUpdate)
        case .verifying: return localization.t(.verifyingUpdate)
        case .installing: return localization.t(.installingUpdate)
        case .failed(let message): return message
        case .idle: return localization.t(.checkForUpdates)
        }
    }

    private var showsProgress: Bool {
        switch updater.state {
        case .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    private var progressValue: Double {
        switch updater.state {
        case .downloading(_, let progress): return progress
        case .verifying: return 1
        case .installing: return 1
        default: return 0
        }
    }

    private var installing: Bool {
        switch updater.state {
        case .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    private func openGitHub() {
        let url = release?.htmlURL ?? URL(string: "https://github.com/dimaurovincenzo/muse-mac-control/releases/latest")
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }
}
