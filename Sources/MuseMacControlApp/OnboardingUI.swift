import AppKit
import SwiftUI
import MuseMacControlCore
import MuseMacControlPlatform
import MuseProtocol

enum SignInStage: Equatable {
    case entry
    case code
    case account
    case twoFactor
    case mint
}

@MainActor
final class OnboardingModel: ObservableObject {
    @Published var machine: OnboardingStateMachine
    @Published var permissions: [PermissionCardModel]
    @Published var contact = ""
    @Published var region = ""
    @Published var code = ""
    @Published var factorCode = ""
    @Published var sdkToken = ""
    @Published var nodeID = ""
    @Published var banner = ""
    @Published var connectionSummary = ""
    @Published var launchAtLogin = false
    @Published var busy = false
    @Published var stage: SignInStage = .entry
    @Published var gallery = false
    @Published var deviceTokenPresent = false
    @Published var sdkTokenPresent = false
    @Published var accounts: [AccountChoice] = []
    @Published var methods: [TwoFactorMethod] = []
    @Published var selectedMethodID = ""

    let isPreview: Bool
    private let live: LiveOnboarding?
    private var phoneDeviceID = ""
    private var flow: AuthFlow?
    private var authState: String?
    private var selectionState = ""
    private var twoFactorState = ""
    private var sessionAccessToken: String?

    init(preview screen: PreviewScreen) {
        isPreview = true
        live = nil
        switch screen {
        case .onboardingWelcome:
            machine = OnboardingStateMachine(hasCredentials: false, screenRecording: false, accessibility: false)
            permissions = permissionCards(from: PermissionSnapshot(screenRecording: false, accessibility: false, automation: .unknown))
        case .onboardingAuth:
            var state = OnboardingStateMachine(hasCredentials: false, screenRecording: false, accessibility: false)
            state.advance()
            machine = state
            gallery = true
            contact = "demo@example.com"
            region = "US"
            nodeID = "homelink-a1b2c3"
            permissions = permissionCards(from: PermissionSnapshot(screenRecording: false, accessibility: false, automation: .unknown))
        case .onboardingPermissions:
            machine = OnboardingStateMachine(hasCredentials: true, screenRecording: true, accessibility: false)
            permissions = [
                PermissionCardModel(id: "screen", title: "Screen Recording", detail: "Required for visual control", pill: "Granted", tone: .good),
                PermissionCardModel(id: "accessibility", title: "Accessibility", detail: "Required for input and UI inspection", pill: "Action Needed", tone: .warn),
                PermissionCardModel(id: "automation", title: "Automation", detail: "Optional. Requested on demand by macOS", pill: "On Demand", tone: .neutral),
            ]
        case .onboardingReady, .dashboard:
            machine = OnboardingStateMachine(hasCredentials: true, screenRecording: true, accessibility: true)
            deviceTokenPresent = true
            sdkTokenPresent = true
            connectionSummary = "Found 1 virtual machine."
            permissions = [
                PermissionCardModel(id: "screen", title: "Screen Recording", detail: "Required for visual control", pill: "Granted", tone: .good),
                PermissionCardModel(id: "accessibility", title: "Accessibility", detail: "Required for input and UI inspection", pill: "Granted", tone: .good),
                PermissionCardModel(id: "automation", title: "Automation", detail: "Optional. Requested on demand by macOS", pill: "On Demand", tone: .neutral),
            ]
        }
    }

    init(store: CredentialStore, supervisor: ConnectionSupervisor, onFinish: @escaping @MainActor () -> Void) {
        isPreview = false
        let loaded = store.load()
        let snapshot = currentPermissions()
        let hasTokens = loaded?.hasDeviceTokens == true
        machine = OnboardingStateMachine(
            hasCredentials: hasTokens,
            screenRecording: snapshot.screenRecording,
            accessibility: snapshot.accessibility
        )
        permissions = permissionCards(from: snapshot)
        deviceTokenPresent = !(loaded?.accessToken ?? "").isEmpty
        sdkTokenPresent = !(loaded?.sdkToken ?? "").isEmpty
        nodeID = GadgetNodeID.make()
        phoneDeviceID = UUID().uuidString
        let label = Bundle.main.bundleIdentifier ?? museMacControlBundleID
        launchAtLogin = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: label)
        live = LiveOnboarding(
            store: store,
            supervisor: supervisor,
            client: MuseAuthClient(transport: URLSessionAuthTransport()),
            api: MuseAPIClient(),
            onFinish: onFinish
        )
    }

    func updateMachine(_ body: (inout OnboardingStateMachine) -> Void) {
        var copy = machine
        body(&copy)
        machine = copy
    }

    func refreshPermissions() {
        guard !isPreview else { return }
        permissions = permissionCards(from: currentPermissions())
    }

    func openSettings(_ id: String) {
        guard !isPreview else { return }
        let text: String
        switch id {
        case "screen": text = SettingsURL.screenRecording
        case "accessibility": text = SettingsURL.accessibility
        default: text = SettingsURL.automation
        }
        guard let url = URL(string: text) else { return }
        NSWorkspace.shared.open(url)
    }

    func sendCode() async {
        guard let live else {
            banner = "Preview only. No network and no Keychain."
            return
        }
        let address = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            banner = "Enter an email address or phone number."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let started = try await live.client.start(phoneDeviceID: phoneDeviceID, idForAYMH: nil)
            flow = started
            _ = try await live.client.loginOptions(flow: started)
            let state = try await live.client.sendOTP(
                flow: started,
                contactPoint: address,
                region: region,
                previousAuthState: authState
            )
            authState = state
            stage = .code
            banner = "Verification code sent."
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func confirmCode() async {
        guard let live, let flow, let authState else { return }
        busy = true
        defer { busy = false }
        do {
            let outcome = try await live.client.confirmOTP(flow: flow, authState: authState, code: code)
            apply(outcome)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func select(accountRef: String) async {
        guard let live, let flow else { return }
        busy = true
        defer { busy = false }
        do {
            let outcome = try await live.client.selectAccount(
                flow: flow,
                selectionState: selectionState,
                accountRef: accountRef
            )
            apply(outcome)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func sendFactor(methodID: String) async {
        guard let live, let flow else { return }
        selectedMethodID = methodID
        busy = true
        defer { busy = false }
        do {
            try await live.client.sendTwoFactorCode(flow: flow, twoFactorState: twoFactorState, methodID: methodID)
            banner = "Two-factor code sent."
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func confirmFactor(methodID: String) async {
        guard let live, let flow else { return }
        busy = true
        defer { busy = false }
        do {
            let outcome = try await live.client.confirmTwoFactor(
                flow: flow,
                twoFactorState: twoFactorState,
                methodID: methodID,
                code: factorCode
            )
            apply(outcome)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func mint() async {
        guard let live else {
            banner = "Preview only. No network and no Keychain."
            return
        }
        guard let session = sessionAccessToken else {
            banner = "Sign in before minting a device token."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let node = nodeID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let tokens = try await live.client.mintDeviceToken(
                sessionAccessToken: session,
                sdkToken: sdkToken.trimmingCharacters(in: .whitespacesAndNewlines),
                gadgetNodeID: node
            )
            try saveMintedCredentials(tokens, deviceID: node, sdkToken: sdkToken.trimmingCharacters(in: .whitespacesAndNewlines), to: live.store)
            deviceTokenPresent = true
            sdkTokenPresent = true
            updateMachine { $0.noteCredentialsSaved() }
            banner = "Device token saved to the Keychain."
            sessionAccessToken = nil
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func importJSON() {
        guard let live else {
            banner = "Preview only. No network and no Keychain."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a muse-auth state JSON file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let report = try importAuthState(from: url, into: live.store)
            let loaded = live.store.load()
            deviceTokenPresent = !(loaded?.accessToken ?? "").isEmpty
            sdkTokenPresent = !(loaded?.sdkToken ?? "").isEmpty
            updateMachine { $0.noteCredentialsSaved() }
            banner = report.description
        } catch let error as AuthImportError {
            banner = error.description
        } catch {
            banner = "Import failed."
        }
    }

    func clearCredentials() {
        guard let live else { return }
        do {
            try live.store.clear()
            deviceTokenPresent = false
            sdkTokenPresent = false
            sessionAccessToken = nil
            flow = nil
            updateMachine { $0.noteClearedCredentials() }
            stage = .entry
            banner = "Credentials cleared."
        } catch {
            banner = "Credentials could not be cleared."
        }
    }

    func useAnotherAccount() {
        updateMachine { $0.showAnotherAccount() }
        stage = .entry
        sessionAccessToken = nil
        banner = ""
    }

    func testConnection() async {
        guard let live else { return }
        let loaded = live.store.load()
        let has = loaded?.hasDeviceTokens == true
        guard has, let token = loaded?.accessToken else {
            connectionSummary = ConnectionCheck.summary(hasCredentials: false, status: nil, virtualMachines: 0)
            return
        }
        let listed = await live.api.fetchVMs(accessToken: token)
        connectionSummary = ConnectionCheck.summary(
            hasCredentials: true,
            status: listed.status,
            virtualMachines: listed.value.count
        )
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if isPreview {
            launchAtLogin = enabled
            return
        }
        guard live != nil else { return }
        do {
            if enabled {
                try installLaunchAgent(dryRun: false)
            } else {
                try uninstallLaunchAgent(dryRun: false)
            }
            launchAtLogin = enabled
        } catch {
            banner = "Launch at login could not be updated."
        }
    }

    func finish() {
        guard !isPreview else { return }
        live?.onFinish()
    }

    private func apply(_ outcome: AuthOutcome) {
        switch outcome {
        case .authenticated(let access, _, _, _):
            sessionAccessToken = access
            stage = .mint
            banner = "Signed in. Mint a device token to finish."
        case .accountSelectionRequired(let state, let choices):
            selectionState = state
            accounts = choices
            stage = .account
            banner = "Choose an account."
        case .twoFactorRequired(let state, let offered):
            twoFactorState = state
            methods = offered
            selectedMethodID = offered.first?.methodID ?? ""
            stage = .twoFactor
            banner = "Two-factor authentication is required."
        case .checkpointRequired:
            banner = "Checkpoint required. Finish that step in the Muse app. Nothing was saved."
        case .registrationCompletionRequired:
            banner = "Registration is incomplete. Finish it in the Muse app. Nothing was saved."
        case .additionalStepRequired:
            banner = "An additional sign-in step is required. Nothing was saved."
        }
    }
}

private struct LiveOnboarding {
    var store: CredentialStore
    var supervisor: ConnectionSupervisor
    var client: MuseAuthClient
    var api: MuseAPIClient
    var onFinish: @MainActor () -> Void
}

private func safeAuthMessage(_ error: Error) -> String {
    if let error = error as? MuseAuthError { return error.description }
    return "Sign-in failed."
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 220)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        if !model.banner.isEmpty {
                            Text(model.banner)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        stepBody
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                bottomBar
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MuseMacControl")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Setup")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { step in
                    stepRow(step)
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func stepRow(_ step: OnboardingStep) -> some View {
        let current = model.machine.step.rawValue
        let active = step.rawValue == current
        return HStack(spacing: 10) {
            Text("\(step.rawValue)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .frame(width: 22, height: 22)
                .background(active ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.45), in: Circle())
            Text(stepTitle(step))
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(step.rawValue > current ? Color.secondary : Color.primary)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Step \(model.machine.step.rawValue) of 4")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(stepTitle(model.machine.step))
                .font(.system(size: 22, weight: .semibold))
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch model.machine.step {
        case .welcome:
            welcome
        case .signIn:
            signIn
        case .permissions:
            permissions
        case .ready:
            ready
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            infoCard(
                symbol: "macwindow.on.rectangle",
                title: "Native control",
                body: "ScreenCaptureKit, Accessibility, CGEvent, and persistent PTY sessions on this Mac."
            )
            infoCard(
                symbol: "key.fill",
                title: "Keychain only",
                body: "Device tokens stay in the Keychain. Logs and status show present or absent, never the secret."
            )
            infoCard(
                symbol: "hand.raised.fill",
                title: "Instant kill switch",
                body: "One toggle disconnects the link and closes open terminal sessions."
            )
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.machine.showsSignedInBanner && !model.gallery {
                signedInBanner
            } else if model.gallery {
                galleryForm
            } else {
                stagedForm
            }
        }
    }

    private var signedInBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Already Signed In")
                .font(.headline)
            Text(model.deviceTokenPresent ? "Device token present" : "Device token absent")
            Text(model.sdkTokenPresent ? "SDK token present" : "SDK token absent")
            HStack {
                Button("Sign In with Another Account") { model.useAnotherAccount() }
                Button("Clear Credentials") { model.clearCredentials() }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var galleryForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField("Email or phone", text: $model.contact, prompt: "demo@example.com")
            labeledField("Region", text: $model.region, prompt: "US")
            Button("Send Code") { Task { await model.sendCode() } }
                .disabled(model.busy)
            labeledSecure("Verification code", text: $model.code, prompt: "6-digit code")
            labeledSecure("Gadget SDK token", text: $model.sdkToken, prompt: "mgst_…")
            labeledField("Node ID", text: $model.nodeID, prompt: "homelink-a1b2c3")
            Button("Mint & Save to Keychain") { Task { await model.mint() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
            Button("Import from muse-auth JSON…") { model.importJSON() }
        }
    }

    @ViewBuilder
    private var stagedForm: some View {
        switch model.stage {
        case .entry:
            labeledField("Email or phone", text: $model.contact, prompt: "name@example.com")
            labeledField("Region (optional)", text: $model.region, prompt: "US")
            HStack {
                Button("Send Code") { Task { await model.sendCode() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                Button("Import from muse-auth JSON…") { model.importJSON() }
            }
        case .code:
            labeledSecure("Verification code", text: $model.code, prompt: "6-digit code")
            Button("Confirm Code") { Task { await model.confirmCode() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
        case .account:
            ForEach(model.accounts, id: \.accountRef) { account in
                Button(account.displayName) { Task { await model.select(accountRef: account.accountRef) } }
            }
        case .twoFactor:
            ForEach(model.methods, id: \.methodID) { method in
                HStack {
                    Text(method.label.isEmpty ? method.methodType : method.label)
                    Spacer()
                    if method.methodType == "SMS" {
                        Button("Send Code") { Task { await model.sendFactor(methodID: method.methodID) } }
                            .disabled(model.busy)
                    }
                }
            }
            labeledSecure("Two-factor code", text: $model.factorCode, prompt: "Code")
            if !model.selectedMethodID.isEmpty {
                Button("Confirm") { Task { await model.confirmFactor(methodID: model.selectedMethodID) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
            }
        case .mint:
            labeledSecure("Gadget SDK token", text: $model.sdkToken, prompt: "mgst_…")
            labeledField("Node ID", text: $model.nodeID, prompt: "homelink-a1b2c3")
            Button("Mint & Save to Keychain") { Task { await model.mint() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.permissions) { card in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title).font(.system(size: 14, weight: .semibold))
                        Text(card.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TonePill(title: card.pill, tone: card.tone)
                    Button("Open System Settings") { model.openSettings(card.id) }
                }
                .padding(12)
                .background(cardBackground)
            }
            Button("Re-check Permissions") { model.refreshPermissions() }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Check the device token, then connect.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Test Connection") { Task { await model.testConnection() } }
                Spacer()
                Toggle("Start at Login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
            }
            if !model.connectionSummary.isEmpty {
                Text(model.connectionSummary)
                    .font(.callout)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardBackground)
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            if model.machine.step != .welcome {
                Button("Back") { model.updateMachine { $0.back() } }
            }
            Spacer()
            if let title = primaryTitle {
                Button(title) { primaryAction() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var primaryTitle: String? {
        switch model.machine.step {
        case .welcome: return "Continue"
        case .signIn: return model.machine.showsSignedInBanner && !model.gallery ? "Continue" : nil
        case .permissions: return "Continue"
        case .ready: return "Finish & Connect"
        }
    }

    private func primaryAction() {
        switch model.machine.step {
        case .welcome, .permissions:
            model.updateMachine { $0.advance() }
        case .signIn:
            model.updateMachine { $0.continueSignedIn() }
        case .ready:
            model.finish()
        }
    }

    private func labeledField(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func labeledSecure(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            SecureField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func infoCard(symbol: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(body).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func stepTitle(_ step: OnboardingStep) -> String {
        switch step {
        case .welcome: return "Welcome"
        case .signIn: return "Muse Sign-In"
        case .permissions: return "macOS Permissions"
        case .ready: return "Connect & Ready"
        }
    }
}

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    let model: OnboardingModel

    init(model: OnboardingModel) {
        self.model = model
        let host = NSHostingController(rootView: OnboardingView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "MuseMacControl Setup"
        window.setContentSize(NSSize(width: 760, height: 560))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refreshPermissions()
    }
}
