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

enum TelegramLoginStep: Equatable {
    case details
    case otp
    case password
    case done
}

@MainActor
final class MessagingPanelModel: ObservableObject {
    @Published var enabled = MessagingSettings.messagingEnabled
    @Published var killSwitch = KillSwitch.shared.isActive()
    @Published var health = MessagingRuntimeSupport.health()
    @Published var accounts: [MessagingAccountRow] = []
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
    @Published var sheetBusy = false
    @Published var sheetStatus = ""

    private var timer: Timer?
    private var pairProcess: Process?
    private var pairOutput = ""
    private var qrWatch: Timer?

    func start() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopTimers() {
        timer?.invalidate()
        timer = nil
        stopPairWatch()
    }

    func refresh() {
        enabled = MessagingSettings.messagingEnabled
        killSwitch = KillSwitch.shared.isActive()
        health = MessagingRuntimeSupport.health()
        let snaps = Dictionary(uniqueKeysWithValues: MessagingSupervisor.shared.snapshots().map { ($0.accountID, $0) })
        accounts = MessagingStoreFiles.loadConfig().accounts.map { account in
            let snap = snaps[account.id]
            return MessagingAccountRow(
                id: account.id,
                platform: account.platform,
                label: account.label.isEmpty ? account.id : account.label,
                enabled: account.enabled,
                status: snap?.status ?? .stopped,
                lastError: snap?.lastError
            )
        }
        if enabled, !killSwitch {
            MessagingSupervisor.shared.startIfEnabled()
        }
    }

    func setEnabled(_ on: Bool) {
        MessagingSettings.messagingEnabled = on
        if on {
            if KillSwitch.shared.isActive() {
                MessagingSupervisor.shared.stopAll()
            } else {
                MessagingSupervisor.shared.startIfEnabled()
            }
        } else {
            MessagingSupervisor.shared.stopAll()
        }
        refresh()
    }

    func startAccount(_ id: String) {
        try? MessagingSupervisor.shared.startAccount(id)
        refresh()
    }

    func stopAccount(_ id: String) {
        try? MessagingSupervisor.shared.stopAccount(id)
        refresh()
    }

    func removeAccount(_ id: String) {
        try? MessagingSupervisor.shared.removeAccount(id)
        refresh()
    }

    func openWhatsApp(existingID: String? = nil) {
        resetDraft()
        if let existingID, let account = try? MessagingStoreFiles.account(id: existingID) {
            draftID = account.id
            draftLabel = account.label
        }
        sheet = .whatsapp(existingID: existingID)
    }

    func openTelegram(existingID: String? = nil) {
        resetDraft()
        telegramStep = .details
        if let existingID, let account = try? MessagingStoreFiles.account(id: existingID) {
            draftID = account.id
            draftLabel = account.label
            if let creds = MessagingStoreFiles.telegramCredentials(accountID: existingID) {
                draftAPIID = creds.id
                draftAPIHash = creds.hash
            }
        }
        sheet = .telegram(existingID: existingID)
    }

    func closeSheet() {
        stopPairWatch()
        if case .whatsapp = sheet, !draftID.isEmpty {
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
        do {
            try persistDraft(platform: .whatsapp, enabled: false)
            MessagingSupervisor.shared.beginPairing(draftID)
            let process = try MessagingRuntimeSupport.startWhatsAppPair(
                accountID: draftID,
                phone: draftPhone.isEmpty ? nil : draftPhone
            )
            pairProcess = process
            pairOutput = ""
            sheetBusy = true
            watchPairOutput(process)
            startQRWatch()
        } catch {
            sheetStatus = String(describing: error)
        }
    }

    func sendTelegramCode() {
        sheetStatus = ""
        do {
            try persistDraft(platform: .telegram, enabled: false)
            try MessagingStoreFiles.saveTelegramCredentials(
                accountID: draftID,
                apiID: draftAPIID.trimmingCharacters(in: .whitespacesAndNewlines),
                apiHash: draftAPIHash.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            MessagingSupervisor.shared.beginPairing(draftID)
            sheetBusy = true
            let id = draftID
            let phone = draftPhone
            Task.detached {
                do {
                    let state = try await NativeTelegramManager.shared.startLogin(accountID: id, phoneNumber: phone)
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
            sheetStatus = hint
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
        sheetStatus = AppLocalization.shared.string(.telegramLoginComplete)
        MessagingSupervisor.shared.endPairing(draftID, startListener: MessagingSettings.messagingEnabled && !KillSwitch.shared.isActive())
        refresh()
    }

    private func persistDraft(platform: MessagingPlatform, enabled: Bool) throws {
        let id = draftID.trimmingCharacters(in: .whitespacesAndNewlines)
        try MessagingStoreFiles.validateAccountID(id)
        draftID = id
        var config = MessagingStoreFiles.loadConfig()
        if let index = config.accounts.firstIndex(where: { $0.id == id }) {
            config.accounts[index].label = draftLabel
            config.accounts[index].platform = platform
            config.accounts[index].enabled = enabled
            if platform == .telegram { config.accounts[index].sessionName = "account" }
        } else {
            config.accounts.append(MessagingAccount(
                id: id,
                platform: platform,
                label: draftLabel,
                enabled: enabled,
                sessionName: platform == .telegram ? "account" : nil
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
    }

    private func watchPairOutput(_ process: Process) {
        guard let pipe = process.standardOutput as? Pipe else { return }
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                guard let self else { return }
                self.pairOutput += text
                self.consumePairOutput()
            }
        }
        process.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                self?.finishWhatsAppPair(exitCode: proc.terminationStatus)
            }
        }
    }

    private func consumePairOutput() {
        for line in pairOutput.split(whereSeparator: \.isNewline) {
            guard let event = MessagingRuntimeSupport.parseWhatsAppPairEvent(String(line)) else { continue }
            switch event["type"] {
            case "qr":
                if let code = event["code"], let image = Self.qrImage(from: code) {
                    qrImage = image
                    pairingCode = ""
                    sheetStatus = AppLocalization.shared.string(.scanWhatsAppQR)
                }
            case "pair_code":
                if let code = event["code"] {
                    pairingCode = code
                    qrImage = nil
                    sheetStatus = ""
                }
            case "paired":
                sheetStatus = AppLocalization.shared.string(.workerRunning)
            case "error":
                sheetStatus = event["message"] ?? String(line)
            default:
                break
            }
        }
        if pairingCode.isEmpty, let code = MessagingRuntimeSupport.parseWhatsAppPairingCode(pairOutput) {
            pairingCode = code
        }
    }

    private func startQRWatch() {
        qrWatch?.invalidate()
        qrWatch = nil
    }

    private static func qrImage(from payload: String) -> NSImage? {
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter?.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private func finishWhatsAppPair(exitCode: Int32) {
        stopPairWatch()
        sheetBusy = false
        if exitCode == 0 || MessagingRuntimeSupport.whatsappLooksPaired(accountID: draftID) {
            MessagingSupervisor.shared.endPairing(
                draftID,
                startListener: MessagingSettings.messagingEnabled && !KillSwitch.shared.isActive()
            )
            sheetStatus = AppLocalization.shared.string(.workerRunning)
            qrImage = nil
        } else {
            MessagingSupervisor.shared.endPairing(draftID, startListener: false)
            sheetStatus = pairOutput.isEmpty ? "pair exited \(exitCode)" : pairOutput
        }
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
    }
}

struct ControlPanelView: View {
    @ObservedObject var dashboard: DashboardModel
    @StateObject private var messaging = MessagingPanelModel()
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        TabView {
            DashboardView(model: dashboard)
                .tabItem { Label(localization.t(.overview), systemImage: "gauge") }
            MessagingPanelView(model: messaging)
                .tabItem { Label(localization.t(.messaging), systemImage: "message") }
        }
        .onAppear { messaging.start() }
        .onDisappear { messaging.stopTimers() }
    }
}

struct MessagingPanelView: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            healthBanner
            accountList
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .whatsapp:
                WhatsAppPairSheet(model: model)
            case .telegram:
                TelegramLoginSheet(model: model)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppLocalization.didChangeNotification)) { _ in
            model.refresh()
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
            HStack {
                Text(localization.t(.runtimeHealth))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            HStack(spacing: 8) {
                toolPill(localization.t(.whatsappRuntime), model.health.whatsappBridgeReady)
                toolPill(localization.t(.telegramRuntime), model.health.telegramEngineReady)
                toolPill(localization.t(.mediaEngine), model.health.mediaEngineReady)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localization.t(.messagingAccounts))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(localization.t(.addWhatsAppAccount)) { model.openWhatsApp() }
                    .disabled(!model.enabled)
                Button(localization.t(.addTelegramAccount)) { model.openTelegram() }
                    .disabled(!model.enabled)
            }
            if model.accounts.isEmpty {
                Text(localization.t(.noMessagingAccounts))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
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

    private func accountRow(_ row: MessagingAccountRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.platform == .whatsapp ? "phone.fill" : "paperplane.fill")
                .foregroundStyle(row.platform == .whatsapp ? Color.green : Color.blue)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label).font(.system(size: 13, weight: .semibold))
                Text("\(row.platform == .whatsapp ? localization.t(.whatsapp) : localization.t(.telegram)) · \(row.id)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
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
            Button(localization.t(.messagingPair)) {
                if row.platform == .whatsapp {
                    model.openWhatsApp(existingID: row.id)
                } else {
                    model.openTelegram(existingID: row.id)
                }
            }
            .disabled(!model.enabled)
            Button(localization.t(.messagingRemove)) { model.removeAccount(row.id) }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

struct WhatsAppPairSheet: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.addWhatsAppAccount))
                .font(.system(size: 16, weight: .semibold))
            TextField(localization.t(.accountID), text: $model.draftID)
            TextField(localization.t(.accountLabel), text: $model.draftLabel)
            TextField(localization.t(.phoneOptional), text: $model.draftPhone)
            if let image = model.qrImage {
                Text(localization.t(.scanWhatsAppQR))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
            }
            if !model.pairingCode.isEmpty {
                Text("\(localization.t(.pairingCode)): \(model.pairingCode)")
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
            }
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Button(localization.t(.cancel)) { model.closeSheet() }
                Spacer()
                Button(localization.t(.messagingPair)) { model.beginWhatsAppPair() }
                    .disabled(model.sheetBusy || model.draftID.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct TelegramLoginSheet: View {
    @ObservedObject var model: MessagingPanelModel
    @ObservedObject var localization = LocalizationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localization.t(.addTelegramAccount))
                .font(.system(size: 16, weight: .semibold))
            if model.telegramStep == .details {
                TextField(localization.t(.accountID), text: $model.draftID)
                TextField(localization.t(.accountLabel), text: $model.draftLabel)
                TextField(localization.t(.telegramAPIID), text: $model.draftAPIID)
                SecureField(localization.t(.telegramAPIHash), text: $model.draftAPIHash)
                TextField(localization.t(.phoneNumber), text: $model.draftPhone)
            }
            if model.telegramStep == .otp {
                TextField(localization.t(.telegramEnterOTP), text: $model.draftOTP)
            }
            if model.telegramStep == .password {
                SecureField(localization.t(.telegramPassword), text: $model.draftPassword)
            }
            if !model.sheetStatus.isEmpty {
                Text(model.sheetStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Button(localization.t(.cancel)) { model.closeSheet() }
                Spacer()
                switch model.telegramStep {
                case .details:
                    Button(localization.t(.telegramSendCode)) { model.sendTelegramCode() }
                        .disabled(model.sheetBusy || model.draftID.isEmpty || model.draftAPIID.isEmpty || model.draftAPIHash.isEmpty || model.draftPhone.isEmpty)
                case .otp:
                    Button(localization.t(.confirmCode)) { model.verifyTelegramOTP() }
                        .disabled(model.sheetBusy || model.draftOTP.isEmpty)
                case .password:
                    Button(localization.t(.confirm)) { model.submitTelegramPassword() }
                        .disabled(model.sheetBusy || model.draftPassword.isEmpty)
                case .done:
                    Button(localization.t(.ok)) { model.closeSheet() }
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
