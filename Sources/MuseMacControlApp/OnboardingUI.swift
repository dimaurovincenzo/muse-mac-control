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
    @Published var confirmClear = false
    private var lastConnection: (hasCredentials: Bool, status: Int?, count: Int)?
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
    private var previewVirtualMachines = 0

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
            permissions = permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: false, automation: .unknown))
        case .onboardingReady, .dashboard:
            machine = OnboardingStateMachine(hasCredentials: true, screenRecording: true, accessibility: true)
            deviceTokenPresent = true
            sdkTokenPresent = true
            previewVirtualMachines = 1
            connectionSummary = localizedConnectionSummary(hasCredentials: true, status: 200, virtualMachines: 1)
            permissions = permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: true, automation: .unknown))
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

    func refreshLocalizedContent() {
        if isPreview {
            switch machine.step {
            case .welcome:
                permissions = permissionCards(from: PermissionSnapshot(screenRecording: false, accessibility: false, automation: .unknown))
            case .signIn:
                permissions = permissionCards(from: PermissionSnapshot(screenRecording: false, accessibility: false, automation: .unknown))
            case .permissions:
                permissions = permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: false, automation: .unknown))
            case .ready:
                permissions = permissionCards(from: PermissionSnapshot(screenRecording: true, accessibility: true, automation: .unknown))
                if previewVirtualMachines > 0 {
                    connectionSummary = localizedConnectionSummary(
                        hasCredentials: true,
                        status: 200,
                        virtualMachines: previewVirtualMachines
                    )
                }
            }
            return
        }
        refreshPermissions()
        if let result = lastConnection {
            connectionSummary = localizedConnectionSummary(
                hasCredentials: result.hasCredentials, status: result.status, virtualMachines: result.count
            )
        }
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

    func reconcileAccount() {
        guard let live, !busy else { return }
        launchAtLogin = LaunchAgentFiles.isInstalled(directory: launchAgentsDirectory(), label: currentBundleIdentifier())
        let loaded = live.store.load()
        let signedIn = loaded?.hasDeviceTokens == true
        sdkTokenPresent = !(loaded?.sdkToken ?? "").isEmpty
        deviceTokenPresent = !(loaded?.accessToken ?? "").isEmpty
        guard signedIn != machine.hasCredentials else { return }
        resetSignIn()
        contact = ""
        if signedIn {
            updateMachine { $0.noteCredentialsSaved(); $0.step = .signIn }
        } else {
            updateMachine { $0.noteClearedCredentials() }
        }
    }

    private func resetSignIn() {
        stage = .entry
        code = ""
        factorCode = ""
        sdkToken = ""
        banner = ""
        connectionSummary = ""
        lastConnection = nil
        flow = nil
        authState = nil
        sessionAccessToken = nil
        selectionState = ""
        twoFactorState = ""
        selectedMethodID = ""
        methods = []
        accounts = []
    }

    func goBack() {
        guard !busy else { return }
        banner = ""
        if machine.step == .signIn && !machine.showsSignedInBanner && stage != .entry {
            resetSignIn()
        } else if machine.step == .signIn && machine.replacingAccount && machine.hasCredentials {
            resetSignIn()
            updateMachine { $0.replacingAccount = false }
        } else {
            updateMachine { $0.back() }
        }
    }

    func sendCode() async {
        guard !busy else { return }
        let loc = AppLocalization.shared
        guard let live else {
            banner = loc.string(.previewOnly)
            return
        }
        let address = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            banner = loc.string(.enterEmailOrPhone)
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
            banner = loc.string(.verificationCodeSent)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func confirmCode() async {
        guard !busy else { return }
        guard let live, let flow, let authState else { return }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            banner = AppLocalization.shared.string(.invalidCode)
            return
        }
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
        guard !busy else { return }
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
        guard !busy else { return }
        guard let live, let flow else { return }
        selectedMethodID = methodID
        busy = true
        defer { busy = false }
        do {
            try await live.client.sendTwoFactorCode(flow: flow, twoFactorState: twoFactorState, methodID: methodID)
            banner = AppLocalization.shared.string(.twoFactorCodeSent)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func confirmFactor(methodID: String) async {
        guard !busy else { return }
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
        guard !busy else { return }
        let loc = AppLocalization.shared
        guard let live else {
            banner = loc.string(.previewOnly)
            return
        }
        guard let session = sessionAccessToken else {
            banner = loc.string(.signInBeforeMint)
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
            resetSignIn()
            updateMachine { $0.noteCredentialsSaved() }
            await live.supervisor.credentialsDidChange()
            banner = loc.string(.deviceTokenSaved)
        } catch {
            banner = safeAuthMessage(error)
        }
    }

    func importJSON() {
        let loc = AppLocalization.shared
        guard let live else {
            banner = loc.string(.previewOnly)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = loc.string(.chooseJSON)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let report = try importAuthState(from: url, into: live.store)
            let loaded = live.store.load()
            deviceTokenPresent = !(loaded?.accessToken ?? "").isEmpty
            sdkTokenPresent = !(loaded?.sdkToken ?? "").isEmpty
            resetSignIn()
            updateMachine { $0.noteCredentialsSaved() }
            Task { await live.supervisor.credentialsDidChange() }
            banner = localizedImportSummary(report)
        } catch {
            banner = loc.string(.importFailed)
        }
    }

    func clearCredentials() {
        guard let live else { return }
        do {
            try live.store.clear()
            deviceTokenPresent = false
            sdkTokenPresent = false
            resetSignIn()
            contact = ""
            updateMachine { $0.noteClearedCredentials() }
            Task {
                await live.supervisor.disconnect()
                await live.supervisor.credentialsDidChange()
            }
            banner = AppLocalization.shared.string(.credentialsCleared)
        } catch {
            banner = AppLocalization.shared.string(.credentialsCouldNotClear)
        }
    }

    func useAnotherAccount() {
        updateMachine { $0.showAnotherAccount() }
        resetSignIn()
        contact = ""
    }

    func testConnection() async {
        guard let live, !busy else { return }
        busy = true
        defer { busy = false }
        connectionSummary = ""
        lastConnection = nil
        let loaded = live.store.load()
        let has = loaded?.hasDeviceTokens == true
        guard has, let token = loaded?.accessToken else {
            lastConnection = (false, nil, 0)
            connectionSummary = localizedConnectionSummary(hasCredentials: false, status: nil, virtualMachines: 0)
            return
        }
        let listed = await live.api.fetchVMs(accessToken: token)
        lastConnection = (true, listed.status, listed.value.count)
        connectionSummary = localizedConnectionSummary(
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
        guard live != nil, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await updateLoginItem(enabled)
                launchAtLogin = enabled
                banner = ""
            } catch {
                banner = AppLocalization.shared.string(.launchAtLoginFailed)
            }
        }
    }

    func finish() {
        guard !isPreview else { return }
        live?.onFinish()
    }

    private func apply(_ outcome: AuthOutcome) {
        let loc = AppLocalization.shared
        code = ""
        factorCode = ""
        switch outcome {
        case .authenticated(let access, _, _, _):
            sessionAccessToken = access
            stage = .mint
            banner = loc.string(.signedInMint)
        case .accountSelectionRequired(let state, let choices):
            selectionState = state
            accounts = choices
            stage = .account
            banner = loc.string(.chooseAccount)
        case .twoFactorRequired(let state, let offered):
            twoFactorState = state
            methods = offered
            selectedMethodID = offered.first?.methodID ?? ""
            stage = .twoFactor
            banner = loc.string(.twoFactorRequired)
        case .checkpointRequired:
            banner = loc.string(.checkpointRequired)
        case .registrationCompletionRequired:
            banner = loc.string(.registrationIncomplete)
        case .additionalStepRequired:
            banner = loc.string(.additionalStepRequired)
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
    return AppLocalization.shared.string(.signInFailed)
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 236)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if !model.banner.isEmpty {
                            Text(model.banner)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        stepBody.disabled(model.busy)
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
        .alert(localization.t(.clearCredentials), isPresented: $model.confirmClear) {
            Button(localization.t(.cancel), role: .cancel) {}
            Button(localization.t(.clearCredentials), role: .destructive) { model.clearCredentials() }
        } message: { Text(localization.t(.signOutMessage)) }
        .onReceive(NotificationCenter.default.publisher(for: AppLocalization.didChangeNotification)) { _ in
            model.refreshLocalizedContent()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                AppIconView(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(localization.t(.appName))
                        .font(.system(size: 13, weight: .semibold))
                    Text(localization.t(.setup))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            LanguagePicker()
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
                .lineLimit(2)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            if model.machine.step == .welcome {
                AppIconView(size: 56)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(localization.format(.stepOf, model.machine.step.rawValue, OnboardingStep.allCases.count))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(stepTitle(model.machine.step))
                    .font(.system(size: 22, weight: .semibold))
            }
            Spacer()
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
                title: localization.t(.nativeControl),
                body: localization.t(.nativeControlBody)
            )
            infoCard(
                symbol: "key.fill",
                title: localization.t(.keychainOnly),
                body: localization.t(.keychainOnlyBody)
            )
            infoCard(
                symbol: "hand.raised.fill",
                title: localization.t(.instantKillSwitch),
                body: localization.t(.instantKillSwitchBody)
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
            Text(localization.t(.alreadySignedIn))
                .font(.headline)
            Text(model.deviceTokenPresent ? localization.t(.deviceTokenPresent) : localization.t(.deviceTokenAbsent))
            Text(model.sdkTokenPresent ? localization.t(.sdkTokenPresent) : localization.t(.sdkTokenAbsent))
            HStack {
                Button(localization.t(.signInAnotherAccount)) { model.useAnotherAccount() }
                Button(localization.t(.clearCredentials)) { model.confirmClear = true }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var galleryForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField(localization.t(.emailOrPhone), text: $model.contact, prompt: "demo@example.com")
            labeledField(localization.t(.region), text: $model.region, prompt: "US")
            Button(localization.t(.sendCode)) { Task { await model.sendCode() } }
                .disabled(model.busy)
            labeledSecure(localization.t(.verificationCode), text: $model.code, prompt: localization.t(.sixDigitCode))
            labeledSecure(localization.t(.gadgetSDKToken), text: $model.sdkToken, prompt: "mgst_…")
            labeledField(localization.t(.nodeID), text: $model.nodeID, prompt: "homelink-a1b2c3")
            Button(localization.t(.mintAndSave)) { Task { await model.mint() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
            Button(localization.t(.importJSON)) { model.importJSON() }
        }
    }

    @ViewBuilder
    private var stagedForm: some View {
        switch model.stage {
        case .entry:
            labeledField(localization.t(.emailOrPhone), text: $model.contact, prompt: localization.t(.emailPlaceholder))
            labeledField(localization.t(.regionOptional), text: $model.region, prompt: "US")
            HStack {
                Button(localization.t(.sendCode)) { Task { await model.sendCode() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                Button(localization.t(.importJSON)) { model.importJSON() }
            }
        case .code:
            labeledSecure(localization.t(.verificationCode), text: $model.code, prompt: localization.t(.sixDigitCode))
            Button(localization.t(.confirmCode)) { Task { await model.confirmCode() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case .account:
            ForEach(model.accounts, id: \.accountRef) { account in
                Button(account.displayName) { Task { await model.select(accountRef: account.accountRef) } }
            }
        case .twoFactor:
            Picker(localization.t(.chooseFactor), selection: $model.selectedMethodID) {
                ForEach(model.methods, id: \.methodID) { method in
                    Text(method.label.isEmpty ? method.methodType : method.label).tag(method.methodID)
                }
            }
            .onChange(of: model.selectedMethodID) { _, _ in
                model.factorCode = ""
                model.banner = ""
            }
            if model.methods.first(where: { $0.methodID == model.selectedMethodID })?.methodType == "SMS" {
                Button(localization.t(.sendCode)) {
                    Task { await model.sendFactor(methodID: model.selectedMethodID) }
                }
            }
            labeledSecure(localization.t(.twoFactorCode), text: $model.factorCode, prompt: localization.t(.code))
            if !model.selectedMethodID.isEmpty {
                Button(localization.t(.confirm)) { Task { await model.confirmFactor(methodID: model.selectedMethodID) } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.factorCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        case .mint:
            labeledSecure(localization.t(.gadgetSDKToken), text: $model.sdkToken, prompt: "mgst_…")
            labeledField(localization.t(.nodeID), text: $model.nodeID, prompt: "homelink-a1b2c3")
            Button(localization.t(.mintAndSave)) { Task { await model.mint() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.sdkToken.isEmpty || model.nodeID.isEmpty)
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
                    Button(localization.t(.openSystemSettings)) { model.openSettings(card.id) }
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(12)
                .background(cardBackground)
            }
            Button(localization.t(.recheckPermissions)) { model.refreshPermissions() }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localization.t(.checkTokenThenConnect))
                .foregroundStyle(.secondary)
            HStack {
                Button(localization.t(.testConnection)) { Task { await model.testConnection() } }
                Spacer()
                Toggle(localization.t(.startAtLogin), isOn: Binding(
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
                Button(localization.t(.back)) { model.goBack() }
                    .disabled(model.busy)
            }
            Spacer()
            if model.busy { ProgressView().controlSize(.small) }
            if let title = primaryTitle {
                Button(title) { primaryAction() }
                    .disabled(model.busy)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var primaryTitle: String? {
        switch model.machine.step {
        case .welcome: return localization.t(.continueAction)
        case .signIn: return model.machine.showsSignedInBanner && !model.gallery ? localization.t(.continueAction) : nil
        case .permissions: return localization.t(.continueAction)
        case .ready: return localization.t(.finishAndConnect)
        }
    }

    private func primaryAction() {
        model.banner = ""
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
        case .welcome: return localization.t(.welcome)
        case .signIn: return localization.t(.signIn)
        case .permissions: return localization.t(.permissions)
        case .ready: return localization.t(.ready)
        }
    }
}

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    let model: OnboardingModel
    private var languageObserver: NSObjectProtocol?

    init(model: OnboardingModel) {
        self.model = model
        let host = NSHostingController(rootView: OnboardingView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = AppLocalization.shared.string(.setupWindowTitle)
        window.setContentSize(NSSize(width: 920, height: 600))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        languageObserver = NotificationCenter.default.addObserver(
            forName: AppLocalization.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.title = AppLocalization.shared.string(.setupWindowTitle)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        model.reconcileAccount()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refreshPermissions()
        model.reconcileAccount()
    }
}
