import AppKit
import CoreImage
import SwiftUI
import MuseMacControlCore

struct MessagingAccountRow: Identifiable, Equatable {
    var id: String
    var platform: MessagingPlatform
    var label: String
    var enabled: Bool
    var status: MessagingWorkerStatus
    var lastError: String?
    var museForwardingEnabled: Bool
    var museRoutingMode: MuseChatRoutingMode
    var museSubchatSlug: String
}

enum MessagingSheet: Identifiable, Equatable {
    case whatsapp(existingID: String?)
    case telegram(existingID: String?)

    var id: String {
        switch self {
        case .whatsapp(let existingID): return "wa-\(existingID ?? "new")"
        case .telegram(let existingID): return "tg-\(existingID ?? "new")"
        }
    }
}

enum WhatsAppWizardStep: Equatable {
    case setup
    case link
    case done
}

enum WhatsAppLinkMethod: Equatable {
    case qr
    case code
}

enum TelegramLoginStep: Equatable {
    case details
    case otp
    case password
    case done
}

@MainActor
final class MessagingPanelModel: ObservableObject {
    @Published private(set) var enabled = MessagingSettings.messagingEnabled
    @Published private(set) var killSwitch = KillSwitch.shared.isActive()
    @Published private(set) var health = MessagingRuntimeSupport.health()
    @Published private(set) var accounts: [MessagingAccountRow] = []
    @Published private(set) var changing = false
    @Published var banner = ""
    @Published var sheet: MessagingSheet?

    @Published var draftID = ""
    @Published var draftLabel = ""
    @Published var draftPhone = ""
    @Published var draftAPIID = ""
    @Published var draftAPIHash = ""
    @Published var draftOTP = ""
    @Published var draftPassword = ""
    @Published var pairingCode = ""
    @Published var qrImage: NSImage?
    @Published var telegramStep: TelegramLoginStep = .details
    @Published var whatsAppStep: WhatsAppWizardStep = .setup
    @Published var whatsAppMethod: WhatsAppLinkMethod = .qr
    @Published var sheetBusy = false
    @Published var sheetStatus = ""
    @Published var codeCopied = false
    @Published var canReuseTelegramAPI = false
    @Published var telegramPasswordHint = ""
    @Published var pendingRemove: MessagingAccountRow?
    @Published var draftForwardToMuse = true
    @Published var draftRoutingMode: MuseChatRoutingMode = .mainChat
    @Published var draftSubchatSlug = ""

    private var revision = 0
    private var pairProcess: Process?
    private var pairOutput = ""
    private var qrWatch: Timer?

    // A single serial poll, cancelled when the tab or window is hidden.
    // Reading status must never start a listener or wait for its lock on AppKit.
    func observeAccounts() async {
        let tools = MessagingRuntimeSupport.health()
        if health != tools { health = tools }
        while !Task.isCancelled {
            await readStatus()
            do { try await Task.sleep(for: .seconds(2)) } catch { break }
        }
    }

    private func refresh() {
        revision &+= 1
        Task { await readStatus() }
    }

    private func readStatus() async {
        let requested = revision
        let rows = await Self.loadRows()
        guard !Task.isCancelled, requested == revision else { return }
        let on = MessagingSettings.messagingEnabled
        let paused = KillSwitch.shared.isActive()
        if enabled != on { enabled = on }
        if killSwitch != paused { killSwitch = paused }
        if accounts != rows { accounts = rows }
    }

    nonisolated private static func loadRows() async -> [MessagingAccountRow] {
        let snaps = Dictionary(uniqueKeysWithValues: MessagingSupervisor.shared.snapshots().map { ($0.accountID, $0) })
        return MessagingStoreFiles.loadConfig().accounts.map { account in
            let snap = snaps[account.id]
            return MessagingAccountRow(
                id: account.id,
                platform: account.platform,
                label: account.label.isEmpty ? (account.platform == .whatsapp ? "WhatsApp" : "Telegram") : account.label,
                enabled: account.enabled,
                status: snap?.status ?? .stopped,
                lastError: snap?.lastError,
                museForwardingEnabled: account.museForwardingEnabled,
                museRoutingMode: account.museRoutingMode,
                museSubchatSlug: account.museSubchatSlug ?? ""
            )
        }
    }

    private func change(_ operation: @escaping @Sendable () throws -> Void) {
        guard !changing else { return }
        changing = true
        revision &+= 1
        Task {
            do {
                try await Task.detached(priority: .userInitiated, operation: operation).value
                banner = ""
            } catch {
                banner = error.localizedDescription
            }
            await readStatus()
            changing = false
        }
    }

    func setEnabled(_ on: Bool) {
        change {
            MessagingSettings.messagingEnabled = on
            MessagingSupervisor.shared.startIfEnabled()
        }
    }

    func startAccount(_ id: String) {
        change { try MessagingSupervisor.shared.startAccount(id) }
    }

    func stopAccount(_ id: String) {
        change { try MessagingSupervisor.shared.stopAccount(id) }
    }

    func removeAccount(_ id: String) {
        pendingRemove = nil
        change { try MessagingSupervisor.shared.removeAccount(id) }
    }

    func openWhatsApp(existingID: String? = nil) {
        resetDraft()
        if let existingID, let account = try? MessagingStoreFiles.account(id: existingID) {
            draftID = account.id
            draftLabel = account.label.isEmpty ? AppLocalization.shared.string(.whatsapp) : account.label
            loadDraftRouting(account)
        } else {
            draftLabel = MessagingAccountIDs.defaultLabel(
                platform: .whatsapp,
                existing: MessagingStoreFiles.loadConfig().accounts,
                platformName: AppLocalization.shared.string(.whatsapp)
            )
        }
        whatsAppStep = .setup
        whatsAppMethod = .qr
        sheet = .whatsapp(existingID: existingID)
    }

    func openTelegram(existingID: String? = nil) {
        resetDraft()
        telegramStep = .details
        if let existingID, let account = try? MessagingStoreFiles.account(id: existingID) {
            draftID = account.id
            draftLabel = account.label.isEmpty ? AppLocalization.shared.string(.telegram) : account.label
            loadDraftRouting(account)
            if let creds = MessagingStoreFiles.telegramCredentials(accountID: existingID) {
                draftAPIID = creds.id
                draftAPIHash = creds.hash
            }
        } else {
            draftLabel = MessagingAccountIDs.defaultLabel(
                platform: .telegram,
                existing: MessagingStoreFiles.loadConfig().accounts,
                platformName: AppLocalization.shared.string(.telegram)
            )
        }
        canReuseTelegramAPI = MessagingStoreFiles.anyTelegramCredentials(excluding: existingID) != nil
        sheet = .telegram(existingID: existingID)
    }

    func closeSheet() {
        stopPairWatch()
        if case .whatsapp = sheet, !draftID.isEmpty, whatsAppStep != .done {
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        }
        if case .telegram = sheet, !draftID.isEmpty, telegramStep != .done {
            NativeTelegramManager.shared.stopAccount(draftID)
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        }
        sheet = nil
        sheetBusy = false
        refresh()
    }

    func beginWhatsAppPair() {
        sheetStatus = ""
        pairingCode = ""
        qrImage = nil
        codeCopied = false
        let loc = AppLocalization.shared
        let name = draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            sheetStatus = loc.string(.accountNameRequired)
            return
        }
        draftLabel = name
        if whatsAppMethod == .code {
            let phone = normalizedPhone(draftPhone)
            guard !phone.isEmpty else {
                sheetStatus = loc.string(.phoneRequired)
                return
            }
            draftPhone = phone
        }
        do {
            assignDraftID(platform: .whatsapp)
            try persistDraft(platform: .whatsapp, enabled: false)
            MessagingSupervisor.shared.beginPairing(draftID)
            let phone = whatsAppMethod == .code ? draftPhone : nil
            let process = try MessagingRuntimeSupport.startWhatsAppPair(accountID: draftID, phone: phone)
            pairProcess = process
            pairOutput = ""
            sheetBusy = true
            whatsAppStep = .link
            watchPairOutput(process)
            startQRWatch()
        } catch {
            sheetStatus = String(describing: error)
        }
    }

    func retryWhatsAppPair() {
        stopPairWatch()
        if !draftID.isEmpty {
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        }
        beginWhatsAppPair()
    }

    func backWhatsAppSetup() {
        stopPairWatch()
        if !draftID.isEmpty {
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        }
        pairingCode = ""
        qrImage = nil
        sheetBusy = false
        sheetStatus = ""
        whatsAppStep = .setup
    }

    func copyPairingCode() {
        guard !pairingCode.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairingCode, forType: .string)
        codeCopied = true
    }

    func reuseSavedTelegramAPI() {
        guard let creds = MessagingStoreFiles.anyTelegramCredentials(excluding: draftID.isEmpty ? nil : draftID) else { return }
        draftAPIID = creds.id
        draftAPIHash = creds.hash
        sheetStatus = ""
    }

    func sendTelegramCode() {
        sheetStatus = ""
        let loc = AppLocalization.shared
        let name = draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            sheetStatus = loc.string(.accountNameRequired)
            return
        }
        draftLabel = name
        let phone = normalizedPhone(draftPhone)
        guard phone.hasPrefix("+"), phone.dropFirst().allSatisfy(\.isNumber), phone.count >= 8 else {
            sheetStatus = loc.string(.phoneMustStartPlus)
            return
        }
        draftPhone = phone
        let apiID = draftAPIID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiID.isEmpty, apiID.allSatisfy(\.isNumber) else {
            sheetStatus = loc.string(.apiIDInvalid)
            return
        }
        draftAPIID = apiID
        let apiHash = draftAPIHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        guard apiHash.count == 32, apiHash.unicodeScalars.allSatisfy({ hex.contains($0) }) else {
            sheetStatus = loc.string(.apiHashInvalid)
            return
        }
        draftAPIHash = apiHash
        do {
            assignDraftID(platform: .telegram)
            try persistDraft(platform: .telegram, enabled: false)
            try MessagingStoreFiles.saveTelegramCredentials(
                accountID: draftID,
                apiID: draftAPIID,
                apiHash: draftAPIHash
            )
            MessagingSupervisor.shared.beginPairing(draftID)
            sheetBusy = true
            let id = draftID
            let phoneNumber = draftPhone
            Task.detached {
                do {
                    let state = try await NativeTelegramManager.shared.startLogin(accountID: id, phoneNumber: phoneNumber)
                    await MainActor.run {
                        self.sheetBusy = false
                        self.applyTelegramLoginState(state, accountID: id)
                    }
                } catch {
                    await MainActor.run {
                        self.sheetBusy = false
                        self.sheetStatus = String(describing: error)
                        NativeTelegramManager.shared.stopAccount(id)
                        MessagingSupervisor.shared.endPairing(id, startListener: false)
                    }
                }
            }
        } catch {
            sheetStatus = String(describing: error)
        }
    }

    func backTelegramDetails() {
        if !draftID.isEmpty {
            NativeTelegramManager.shared.stopAccount(draftID)
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        }
        draftOTP = ""
        sheetBusy = false
        sheetStatus = ""
        telegramStep = .details
    }

    func verifyTelegramOTP() {
        sheetBusy = true
        sheetStatus = ""
        let id = draftID
        let otp = draftOTP
        Task.detached {
            do {
                let state = try await NativeTelegramManager.shared.submitLoginCode(accountID: id, code: otp)
                await MainActor.run {
                    self.sheetBusy = false
                    self.applyTelegramLoginState(state, accountID: id)
                }
            } catch {
                await MainActor.run {
                    self.sheetBusy = false
                    self.sheetStatus = String(describing: error)
                }
            }
        }
    }

    func submitTelegramPassword() {
        sheetBusy = true
        sheetStatus = ""
        let id = draftID
        let password = draftPassword
        Task.detached {
            do {
                let state = try await NativeTelegramManager.shared.submitLoginPassword(accountID: id, password: password)
                await MainActor.run {
                    self.sheetBusy = false
                    self.draftPassword = ""
                    self.applyTelegramLoginState(state, accountID: id)
                }
            } catch {
                await MainActor.run {
                    self.sheetBusy = false
                    self.draftPassword = ""
                    self.sheetStatus = String(describing: error)
                }
            }
        }
    }

    private func applyTelegramLoginState(_ state: NativeTelegramLoginState, accountID: String) {
        switch state {
        case .ready:
            finishTelegramLogin()
        case .waitingCode:
            telegramStep = .otp
            sheetStatus = ""
        case .waitingPassword(let hint):
            telegramStep = .password
            telegramPasswordHint = hint
            sheetStatus = ""
        case .waitingPhoneNumber:
            sheetStatus = AppLocalization.shared.string(.telegramSendCode)
        case .error(let message):
            sheetStatus = message
            NativeTelegramManager.shared.stopAccount(accountID)
            MessagingSupervisor.shared.endPairing(accountID, startListener: false)
        case .idle:
            sheetStatus = AppLocalization.shared.string(.workerStarting)
        }
    }

    private func finishTelegramLogin() {
        telegramStep = .done
        sheetStatus = ""
        MessagingSupervisor.shared.endPairing(draftID, startListener: MessagingSettings.messagingEnabled && !KillSwitch.shared.isActive())
        refresh()
    }

    private func assignDraftID(platform: MessagingPlatform) {
        if !draftID.isEmpty { return }
        let existing = MessagingStoreFiles.loadConfig().accounts.map(\.id)
        draftID = MessagingAccountIDs.makeID(platform: platform, label: draftLabel, existingIDs: existing)
    }

    private func persistDraft(platform: MessagingPlatform, enabled: Bool) throws {
        let id = draftID.trimmingCharacters(in: .whitespacesAndNewlines)
        try MessagingStoreFiles.validateAccountID(id)
        draftID = id
        var config = MessagingStoreFiles.loadConfig()
        let slug = sanitizedDraftSlug()
        if let index = config.accounts.firstIndex(where: { $0.id == id }) {
            config.accounts[index].label = draftLabel
            config.accounts[index].platform = platform
            config.accounts[index].enabled = enabled
            config.accounts[index].museForwardingEnabled = draftForwardToMuse
            config.accounts[index].museRoutingMode = draftRoutingMode
            config.accounts[index].museSubchatSlug = slug
            if platform == .telegram { config.accounts[index].sessionName = "account" }
        } else {
            config.accounts.append(MessagingAccount(
                id: id,
                platform: platform,
                label: draftLabel,
                enabled: enabled,
                sessionName: platform == .telegram ? "account" : nil,
                museForwardingEnabled: draftForwardToMuse,
                museRoutingMode: draftRoutingMode,
                museSubchatSlug: slug
            ))
        }
        try MessagingStoreFiles.saveConfig(config)
        try MessagingStoreFiles.ensureBaseDir()
        _ = try MessagingStoreFiles.accountDir(id: id)
    }

    private func resetDraft() {
        draftID = ""
        draftLabel = ""
        draftPhone = ""
        draftAPIID = ""
        draftAPIHash = ""
        draftOTP = ""
        draftPassword = ""
        pairingCode = ""
        qrImage = nil
        sheetStatus = ""
        sheetBusy = false
        telegramStep = .details
        whatsAppStep = .setup
        whatsAppMethod = .qr
        codeCopied = false
        canReuseTelegramAPI = false
        telegramPasswordHint = ""
        draftForwardToMuse = true
        draftRoutingMode = .mainChat
        draftSubchatSlug = ""
    }

    func updateAccountRouting(
        id: String,
        forwarding: Bool? = nil,
        mode: MuseChatRoutingMode? = nil,
        slug: String? = nil
    ) {
        var config = MessagingStoreFiles.loadConfig()
        guard let index = config.accounts.firstIndex(where: { $0.id == id }) else { return }
        if let forwarding { config.accounts[index].museForwardingEnabled = forwarding }
        if let mode { config.accounts[index].museRoutingMode = mode }
        if let slug {
            let cleaned = MuseChatRouter.safeSlug(slug)
            config.accounts[index].museSubchatSlug = cleaned.isEmpty ? nil : cleaned
        }
        try? MessagingStoreFiles.saveConfig(config)
        refresh()
    }

    private func loadDraftRouting(_ account: MessagingAccount) {
        draftForwardToMuse = account.museForwardingEnabled
        draftRoutingMode = account.museRoutingMode
        draftSubchatSlug = account.museSubchatSlug ?? ""
    }

    private func sanitizedDraftSlug() -> String? {
        let cleaned = MuseChatRouter.safeSlug(draftSubchatSlug)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func watchPairOutput(_ process: Process) {
        guard let pipe = process.standardOutput as? Pipe else { return }
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                guard let self, self.pairProcess === process else { return }
                self.pairOutput += text
                self.consumePairOutput()
            }
        }
        process.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard self?.pairProcess === proc else { return }
                self?.finishWhatsAppPair(exitCode: proc.terminationStatus)
            }
        }
    }

    private func consumePairOutput() {
        // Consume complete lines once, keeping only the unfinished event.
        while let end = pairOutput.firstIndex(where: \.isNewline) {
            let line = String(pairOutput[..<end])
            pairOutput.removeSubrange(...end)
            guard let event = MessagingRuntimeSupport.parseWhatsAppPairEvent(line) else {
                if let code = MessagingRuntimeSupport.parseWhatsAppPairingCode(line) { pairingCode = code }
                continue
            }
            switch event["type"] {
            case "qr":
                if let code = event["code"], let image = Self.qrImage(from: code) {
                    qrImage = image
                    pairingCode = ""
                    sheetStatus = ""
                }
            case "pair_code":
                if let code = event["code"] {
                    pairingCode = code
                    qrImage = nil
                    sheetStatus = ""
                }
            case "paired":
                completeWhatsAppPairIfReady(force: true)
                return
            case "error":
                sheetStatus = AppLocalization.shared.string(.pairFailed)
            default:
                break
            }
        }
        if pairOutput.utf8.count > 65536 { pairOutput = "" }
        completeWhatsAppPairIfReady()
    }

    private func startQRWatch() {
        qrWatch?.invalidate()
        qrWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.completeWhatsAppPairIfReady() }
        }
    }

    private static func qrImage(from payload: String) -> NSImage? {
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter?.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private func completeWhatsAppPairIfReady(force: Bool = false) {
        guard whatsAppStep == .link, !draftID.isEmpty else { return }
        guard force || MessagingRuntimeSupport.whatsappLooksPaired(accountID: draftID) else { return }
        stopPairWatch()
        sheetBusy = false
        MessagingSupervisor.shared.endPairing(
            draftID,
            startListener: MessagingSettings.messagingEnabled && !KillSwitch.shared.isActive()
        )
        qrImage = nil
        sheetStatus = ""
        whatsAppStep = .done
        refresh()
    }

    private func finishWhatsAppPair(exitCode: Int32) {
        if whatsAppStep == .done { return }
        if MessagingRuntimeSupport.whatsappLooksPaired(accountID: draftID) || exitCode == 0 {
            completeWhatsAppPairIfReady(force: true)
            return
        }
        stopPairWatch()
        sheetBusy = false
        MessagingSupervisor.shared.endPairing(draftID, startListener: false)
        sheetStatus = AppLocalization.shared.string(.pairFailed)
        refresh()
    }

    private func stopPairWatch() {
        qrWatch?.invalidate()
        qrWatch = nil
        if let pipe = pairProcess?.standardOutput as? Pipe {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        if let process = pairProcess, process.isRunning {
            process.terminate()
        }
        pairProcess = nil
        pairOutput = ""
    }
}

private func normalizedPhone(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.filter(\.isNumber)
    if trimmed.hasPrefix("+") { return digits.isEmpty ? "" : "+\(digits)" }
    return digits
}

struct ControlPanelView: View {
    @ObservedObject var dashboard: DashboardModel
    @ObservedObject var localization = LocalizationController.shared
    @ObservedObject var updater = OTAUpdater.shared

    var body: some View {
        VStack(spacing: 0) {
            if case .available(let release) = updater.state {
                HStack(spacing: 10) {
                    Text(localization.format(.updateAvailableBanner, release.version.description))
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(localization.t(.viewDetails)) { dashboard.showUpdateSheet = true }
                    Button(localization.t(.updateAction)) { dashboard.showUpdateSheet = true }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10))
            }
            TabView(selection: $dashboard.messagesSelected) {
                DashboardView(model: dashboard)
                    .tabItem { Label(localization.t(.overview), systemImage: "gauge") }
                    .tag(false)
                MessagingPanelView(active: dashboard.messagesSelected && dashboard.visible)
                    .tag(true)
                    .tabItem { Label(localization.t(.messaging), systemImage: "message") }
            }
        }
        .onChange(of: dashboard.visible && !dashboard.messagesSelected, initial: true) { _, visible in
            if visible { dashboard.start() } else { dashboard.stop() }
        }
        .sheet(isPresented: $dashboard.showUpdateSheet) {
            OTAUpdateSheet(isPresented: $dashboard.showUpdateSheet)
        }
    }
}

struct MessagingPanelView: View {
    let active: Bool
    @StateObject private var model = MessagingPanelModel()
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            healthBanner
            if !model.banner.isEmpty {
                Text(model.banner).foregroundStyle(.red).lineLimit(2)
            }
            accountList
        }
        .disabled(model.changing)
        .task(id: active) {
            if active { await model.observeAccounts() }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .whatsapp:
                WhatsAppWizardSheet(model: model)
            case .telegram:
                TelegramWizardSheet(model: model)
            }
        }
        .alert(
            localization.t(.removeAccountTitle),
            isPresented: Binding(
                get: { model.pendingRemove != nil },
                set: { if !$0 { model.pendingRemove = nil } }
            )
        ) {
            Button(localization.t(.messagingRemove), role: .destructive) {
                if let id = model.pendingRemove?.id {
                    model.removeAccount(id)
                }
            }
            Button(localization.t(.cancel), role: .cancel) {
                model.pendingRemove = nil
            }
        } message: {
            Text(localization.format(.removeAccountMessage, model.pendingRemove?.label ?? ""))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localization.t(.messaging))
                    .font(.system(size: 20, weight: .semibold))
                Spacer()
                LanguagePicker()
                Toggle(localization.t(.enableMessaging), isOn: Binding(
                    get: { model.enabled },
                    set: { model.setEnabled($0) }
                ))
                .toggleStyle(.switch)
            }
            if !model.enabled {
                Text(localization.t(.messagingDisabledHint))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if model.killSwitch {
                Text(localization.t(.messagingKillSwitchNotice))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.78, green: 0.18, blue: 0.18))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var healthBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                toolPill(localization.t(.whatsappRuntime), model.health.whatsappBridgeReady)
                toolPill(localization.t(.telegramRuntime), model.health.telegramEngineReady)
                toolPill(localization.t(.mediaEngine), model.health.mediaEngineReady)
                Spacer()
            }
            Text(localization.t(.installDependenciesHint))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(cardBackground)
    }

    private func toolPill(_ name: String, _ ok: Bool) -> some View {
        TonePill(title: "\(name): \(ok ? localization.t(.installed) : localization.t(.missing))", tone: ok ? .good : .warn)
    }

    private var accountList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(localization.t(.messagingAccounts))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !model.accounts.isEmpty {
                    Button(localization.t(.connectWhatsApp)) { model.openWhatsApp() }
                        .disabled(!model.enabled)
                    Button(localization.t(.connectTelegram)) { model.openTelegram() }
                        .disabled(!model.enabled)
                }
            }
            if model.accounts.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.accounts) { row in
                            accountRow(row)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardBackground)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.noMessagingAccounts))
                .font(.system(size: 15, weight: .semibold))
            Text(localization.t(.messagingEmptyBody))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(localization.t(.connectWhatsApp)) { model.openWhatsApp() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.enabled)
                Button(localization.t(.connectTelegram)) { model.openTelegram() }
                    .disabled(!model.enabled)
            }
        }
        .padding(.vertical, 12)
    }

    private func accountRow(_ row: MessagingAccountRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: row.platform == .whatsapp ? "phone.fill" : "paperplane.fill")
                    .foregroundStyle(row.platform == .whatsapp ? Color.green : Color.blue)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.label).font(.system(size: 13, weight: .semibold)).lineLimit(1).help(row.label)
                    HStack(spacing: 6) {
                        TonePill(
                            title: row.platform == .whatsapp ? localization.t(.whatsapp) : localization.t(.telegram),
                            tone: .neutral
                        )
                        TonePill(title: routingBadge(row), tone: row.museForwardingEnabled ? .neutral : .warn)
                            .lineLimit(1).help(routingBadge(row))
                    }
                }
                Spacer()
                TonePill(title: statusTitle(row.status), tone: statusTone(row.status))
                Button(row.status == .running || row.status == .starting ? localization.t(.messagingStop) : localization.t(.messagingStart)) {
                    if row.status == .running || row.status == .starting {
                        model.stopAccount(row.id)
                    } else {
                        model.startAccount(row.id)
                    }
                }
                .disabled(!model.enabled || model.killSwitch)
                Button(localization.t(.messagingRelink)) {
                    if row.platform == .whatsapp {
                        model.openWhatsApp(existingID: row.id)
                    } else {
                        model.openTelegram(existingID: row.id)
                    }
                }
                .disabled(!model.enabled)
                Button(localization.t(.messagingRemove)) { model.pendingRemove = row }
            }
            HStack(spacing: 10) {
                Toggle(localization.t(.museForwardToMuse), isOn: Binding(
                    get: { row.museForwardingEnabled },
                    set: { model.updateAccountRouting(id: row.id, forwarding: $0) }
                ))
                .toggleStyle(.switch)
                .font(.system(size: 11))
                Spacer()
                Picker(localization.t(.museRoutingChange), selection: Binding(
                    get: { row.museRoutingMode },
                    set: { model.updateAccountRouting(id: row.id, mode: $0) }
                )) {
                    Text(localization.t(.museRoutingMainChat)).tag(MuseChatRoutingMode.mainChat)
                    Text(localization.t(.museRoutingAccountSubchat)).tag(MuseChatRoutingMode.accountSubchat)
                    Text(localization.t(.museRoutingContactSubchat)).tag(MuseChatRoutingMode.contactSubchat)
                }
                .labelsHidden()
                .frame(maxWidth: 240)
            }
            if row.museRoutingMode == .accountSubchat {
                TextField(localization.t(.museSubchatName), text: Binding(
                    get: { row.museSubchatSlug },
                    set: { model.updateAccountRouting(id: row.id, slug: $0) }
                ))
                .font(.system(size: 12))
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func routingBadge(_ row: MessagingAccountRow) -> String {
        if !row.museForwardingEnabled { return localization.t(.museForwardingOff) }
        switch row.museRoutingMode {
        case .mainChat:
            return localization.t(.museRoutingBadgeMain)
        case .accountSubchat:
            let account = MessagingAccount(
                id: row.id,
                platform: row.platform,
                museRoutingMode: .accountSubchat,
                museSubchatSlug: row.museSubchatSlug.isEmpty ? nil : row.museSubchatSlug
            )
            let slug = MuseChatRouter.sessionID(for: account, chatID: "", contactName: nil) ?? "msg-\(row.id)"
            return localization.format(.museRoutingBadgeAccount, slug)
        case .contactSubchat:
            return localization.t(.museRoutingBadgeContact)
        }
    }

    private func statusTitle(_ status: MessagingWorkerStatus) -> String {
        switch status {
        case .running: return localization.t(.workerRunning)
        case .starting: return localization.t(.workerStarting)
        case .pairing: return localization.t(.workerPairing)
        case .stopped: return localization.t(.workerStopped)
        case .error: return localization.t(.workerError)
        }
    }

    private func statusTone(_ status: MessagingWorkerStatus) -> PillTone {
        switch status {
        case .running: return .good
        case .starting, .pairing: return .neutral
        case .stopped: return .neutral
        case .error: return .warn
        }
    }
}

private struct WizardContent<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content().padding(4) }
        }
        .frame(maxHeight: 470)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct WhatsAppWizardSheet: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localization.t(.connectWhatsApp).replacingOccurrences(of: "+ ", with: ""))
                .font(.system(size: 16, weight: .semibold))
            WizardStepIndicator(current: whatsAppIndex, total: 3)
            WizardContent {
                switch model.whatsAppStep {
                case .setup: setupStep
                case .link: linkStep
                case .done: doneStep
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var whatsAppIndex: Int {
        switch model.whatsAppStep {
        case .setup: return 1
        case .link: return 2
        case .done: return 3
        }
    }

    private var setupStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(localization.t(.accountName), text: $model.draftLabel)
            Text(localization.t(.whatsAppLinkMethod))
                .font(.system(size: 12, weight: .semibold))
            Picker(localization.t(.whatsAppLinkMethod), selection: $model.whatsAppMethod) {
                Text(localization.t(.whatsAppQRRecommended)).tag(WhatsAppLinkMethod.qr)
                Text(localization.t(.whatsAppEightCharCode)).tag(WhatsAppLinkMethod.code)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if model.whatsAppMethod == .code {
                TextField(localization.t(.phoneNumber), text: $model.draftPhone)
                Text(localization.t(.phoneFormatHint))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(localization.t(.whatsAppLinkedDevicesNote))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            MuseRoutingPicker(model: model)
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(localization.t(.cancel)) { model.closeSheet() }
                Spacer()
                Button(model.whatsAppMethod == .qr ? localization.t(.nextGenerateQR) : localization.t(.nextGetEightCharCode)) {
                    model.beginWhatsAppPair()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.sheetBusy)
            }
        }
    }

    private var linkStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.whatsAppLinkTitle))
                .font(.system(size: 14, weight: .semibold))
            if model.whatsAppMethod == .qr, let image = model.qrImage {
                HStack {
                    Spacer()
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .padding(16)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Spacer()
                }
            }
            if model.whatsAppMethod == .code, !model.pairingCode.isEmpty {
                HStack {
                    Text(model.pairingCode)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button(model.codeCopied ? localization.t(.codeCopied) : localization.t(.copyCode)) {
                        model.copyPairingCode()
                    }
                }
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 6) {
                numbered(1, localization.t(.whatsAppInstrOpen))
                numbered(2, localization.t(.whatsAppInstrLinkedDevices))
                numbered(3, model.whatsAppMethod == .qr ? localization.t(.whatsAppInstrScanQR) : localization.t(.whatsAppInstrEnterCode))
            }
            HStack(spacing: 8) {
                if model.sheetBusy {
                    ProgressView().controlSize(.small)
                }
                Text(model.sheetStatus.isEmpty ? localization.t(.waitingPhoneConfirm) : model.sheetStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Button(localization.t(.back)) { model.backWhatsAppSetup() }
                Spacer()
                Button(localization.t(.retryRegenerate)) { model.retryWhatsAppPair() }
                    .disabled(model.sheetBusy && model.qrImage == nil && model.pairingCode.isEmpty)
            }
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 22))
                Text(localization.t(.whatsAppConnectedTitle))
                    .font(.system(size: 15, weight: .semibold))
            }
            Text(localization.format(.whatsAppConnectedBody, model.draftLabel))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(localization.t(.done)) { model.closeSheet() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct TelegramWizardSheet: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localization.t(.connectTelegram).replacingOccurrences(of: "+ ", with: ""))
                .font(.system(size: 16, weight: .semibold))
            WizardStepIndicator(current: telegramIndex, total: 4)
            WizardContent {
                switch model.telegramStep {
                case .details: detailsStep
                case .otp: otpStep
                case .password: passwordStep
                case .done: doneStep
                }
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var telegramIndex: Int {
        switch model.telegramStep {
        case .details: return 1
        case .otp: return 2
        case .password: return 3
        case .done: return 4
        }
    }

    private var detailsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localization.t(.telegramSetupTitle))
                .font(.system(size: 13, weight: .semibold))
            TextField(localization.t(.accountName), text: $model.draftLabel)
            TextField(localization.t(.phoneNumber), text: $model.draftPhone)
            Text(localization.t(.phoneFormatHint))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                numbered(1, localization.t(.telegramAPIStepOpen))
                Button(localization.t(.openMyTelegram)) {
                    NSWorkspace.shared.open(URL(string: "https://my.telegram.org")!)
                }
                numbered(2, localization.t(.telegramAPIStepSignIn))
                numbered(3, localization.t(.telegramAPIStepCopy))
            }
            if model.canReuseTelegramAPI {
                Button(localization.t(.reuseSavedAPI)) { model.reuseSavedTelegramAPI() }
            }
            TextField(localization.t(.telegramAPIID), text: $model.draftAPIID)
            SecureField(localization.t(.telegramAPIHash), text: $model.draftAPIHash)
            MuseRoutingPicker(model: model)
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(localization.t(.cancel)) { model.closeSheet() }
                Spacer()
                Button(localization.t(.sendVerificationCode)) { model.sendTelegramCode() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.sheetBusy)
            }
        }
    }

    private var otpStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.telegramOTPInstruction))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(localization.t(.telegramEnterOTP), text: $model.draftOTP)
            if model.sheetBusy {
                ProgressView().controlSize(.small)
            }
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(localization.t(.back)) { model.backTelegramDetails() }
                Spacer()
                Button(localization.t(.verifyCode)) { model.verifyTelegramOTP() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.sheetBusy || model.draftOTP.isEmpty)
            }
        }
    }

    private var passwordStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.telegramPasswordInstruction))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if !model.telegramPasswordHint.isEmpty {
                Text(localization.format(.telegramPasswordHint, model.telegramPasswordHint))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            SecureField(localization.t(.telegramPassword), text: $model.draftPassword)
            if model.sheetBusy {
                ProgressView().controlSize(.small)
            }
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(localization.t(.cancel)) { model.closeSheet() }
                Spacer()
                Button(localization.t(.verifyPassword)) { model.submitTelegramPassword() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.sheetBusy || model.draftPassword.isEmpty)
            }
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 22))
                Text(localization.t(.telegramConnectedTitle))
                    .font(.system(size: 15, weight: .semibold))
            }
            Text(localization.format(.telegramConnectedBody, model.draftLabel))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(localization.t(.done)) { model.closeSheet() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct MuseRoutingPicker: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(localization.t(.museForwardToMuse), isOn: $model.draftForwardToMuse)
                .toggleStyle(.switch)
            Text(localization.t(.museRoutingTitle))
                .font(.system(size: 12, weight: .semibold))
            Picker(localization.t(.museRoutingTitle), selection: $model.draftRoutingMode) {
                Text(localization.t(.museRoutingMainChat)).tag(MuseChatRoutingMode.mainChat)
                Text(localization.t(.museRoutingAccountSubchat)).tag(MuseChatRoutingMode.accountSubchat)
                Text(localization.t(.museRoutingContactSubchat)).tag(MuseChatRoutingMode.contactSubchat)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(routingHint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.draftRoutingMode == .accountSubchat {
                TextField(localization.t(.museSubchatName), text: $model.draftSubchatSlug)
                Text(localization.t(.museSubchatNameHint))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var routingHint: String {
        switch model.draftRoutingMode {
        case .mainChat: return localization.t(.museRoutingMainChatHint)
        case .accountSubchat: return localization.t(.museRoutingAccountSubchatHint)
        case .contactSubchat: return localization.t(.museRoutingContactSubchatHint)
        }
    }
}

private struct WizardStepIndicator: View {
    var current: Int
    var total: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...total, id: \.self) { step in
                Text("\(step)")
                    .font(.system(size: 12, weight: step == current ? .semibold : .regular))
                    .foregroundStyle(step == current ? Color.primary : Color.secondary)
                if step < total {
                    Text("·")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private func numbered(_ index: Int, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
        Text("\(index).")
            .font(.system(size: 12, weight: .semibold))
            .frame(width: 16, alignment: .trailing)
        Text(text)
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
    }
}
