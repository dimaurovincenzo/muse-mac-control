import Darwin
import Foundation

public enum MessagingWorkerStatus: String, Sendable, Equatable {
    case stopped
    case starting
    case running
    case pairing
    case error
}

public struct MessagingRuntimeTools: Sendable, Equatable {
    public var ffmpeg: String?

    public init(ffmpeg: String? = nil) {
        self.ffmpeg = ffmpeg
    }
}

public struct MessagingWorkerSnapshot: Sendable, Equatable {
    public var accountID: String
    public var platform: MessagingPlatform
    public var status: MessagingWorkerStatus
    public var pid: Int32?
    public var lastError: String?
}

/// WhatsApp runs as a bundled helper process. Telegram runs in-process via TDLib.
public final class MessagingSupervisor: @unchecked Sendable {
    public static let shared = MessagingSupervisor()

    private let lock = NSLock()
    private var workers: [String: Worker] = [:]
    private var pairingIDs: Set<String> = []
    private var monitor: DispatchSourceTimer?
    private var stopped = true
    private var connection: ConnectionSupervisor?
    private var pendingForwards: [String: PendingForward] = [:]
    private var seenMessageKeys: [String] = []
    private var seenMessageSet: Set<String> = []

    public init() {}

    public func attachConnection(_ supervisor: ConnectionSupervisor) {
        lock.lock()
        connection = supervisor
        lock.unlock()
    }

    /// Routes one live incoming message to Muse when forwarding is enabled for that account.
    public func handleIncoming(_ incoming: MessagingIncomingMessage) {
        guard MessagingSettings.messagingEnabled, !KillSwitch.shared.isActive() else { return }
        guard let account = try? MessagingStoreFiles.account(id: incoming.accountID),
              account.enabled, account.museForwardingEnabled else { return }
        let text = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !incoming.chatID.isEmpty, !text.isEmpty else { return }
        let dedup = "\(incoming.accountID)|\(incoming.chatID)|\(incoming.msgID.isEmpty ? text : incoming.msgID)"
        lock.lock()
        if seenMessageSet.contains(dedup) {
            lock.unlock()
            return
        }
        seenMessageSet.insert(dedup)
        seenMessageKeys.append(dedup)
        if seenMessageKeys.count > 256 {
            let dropped = seenMessageKeys.removeFirst()
            seenMessageSet.remove(dropped)
        }
        let key = "\(incoming.accountID)|\(incoming.chatID)"
        let line = Self.envelope(account: account, incoming: incoming, text: text)
        if var pending = pendingForwards[key] {
            pending.lines.append(line)
            pending.account = account
            pending.chatID = incoming.chatID
            pending.chatName = incoming.chatName
            pendingForwards[key] = pending
            lock.unlock()
            return
        }
        pendingForwards[key] = PendingForward(
            account: account,
            chatID: incoming.chatID,
            chatName: incoming.chatName,
            lines: [line]
        )
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.flushForward(key)
        }
    }

    public static func detectTools() -> MessagingRuntimeTools {
        MessagingRuntimeTools(ffmpeg: findExecutable("ffmpeg"))
    }

    /// Bundled helper first, then a local build used by `swift test` and CLI runs.
    public static func whatsappBridgePath() -> String? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["MUSE_WA_BRIDGE"], !env.isEmpty,
           fm.isExecutableFile(atPath: env) {
            return env
        }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/muse-wa-bridge").path
        if fm.isExecutableFile(atPath: bundled) { return bundled }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        for _ in 0..<10 {
            let candidates = [
                dir.appendingPathComponent("NativeHelpers/muse-wa-bridge/muse-wa-bridge"),
                dir.appendingPathComponent(".build/debug/muse-wa-bridge"),
                dir.appendingPathComponent(".build/release/muse-wa-bridge"),
                dir.appendingPathComponent("muse-wa-bridge"),
            ]
            for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
            dir.deleteLastPathComponent()
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for relative in [
            "NativeHelpers/muse-wa-bridge/muse-wa-bridge",
            ".build/debug/muse-wa-bridge",
            ".build/release/muse-wa-bridge",
        ] {
            let path = cwd.appendingPathComponent(relative).path
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// Starts workers only when Messaging is enabled, accounts exist, and the kill switch is off.
    public func startIfEnabled() {
        lock.lock()
        defer { lock.unlock() }
        guard MessagingSettings.messagingEnabled else {
            stopAllLocked()
            return
        }
        if KillSwitch.shared.isActive() {
            stopAllLocked()
            return
        }
        let accounts = MessagingStoreFiles.enabledAccounts().filter { !pairingIDs.contains($0.id) }
        guard !accounts.isEmpty else {
            for id in Array(workers.keys) where !pairingIDs.contains(id) {
                stopWorkerLocked(id)
            }
            if pairingIDs.isEmpty { stopAllLocked() }
            return
        }
        stopped = false
        let wanted = Set(accounts.map(\.id))
        for id in workers.keys where !wanted.contains(id) && !pairingIDs.contains(id) {
            stopWorkerLocked(id)
        }
        for account in accounts {
            if workers[account.id] == nil {
                startWorkerLocked(account)
            }
        }
        startMonitorLocked()
    }

    public func stopAll() {
        lock.lock()
        defer { lock.unlock() }
        stopAllLocked()
    }

    public func snapshots() -> [MessagingWorkerSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        var rows = workers.values.map {
            MessagingWorkerSnapshot(
                accountID: $0.account.id,
                platform: $0.account.platform,
                status: pairingIDs.contains($0.account.id) ? .pairing : $0.status,
                pid: $0.process?.processIdentifier,
                lastError: $0.lastError
            )
        }
        let known = Set(rows.map(\.accountID))
        for id in pairingIDs where !known.contains(id) {
            if let account = try? MessagingStoreFiles.account(id: id) {
                rows.append(MessagingWorkerSnapshot(
                    accountID: id,
                    platform: account.platform,
                    status: .pairing,
                    pid: nil,
                    lastError: nil
                ))
            }
        }
        return rows.sorted { $0.accountID < $1.accountID }
    }

    public func status(for accountID: String) -> MessagingWorkerStatus {
        lock.lock()
        defer { lock.unlock() }
        if pairingIDs.contains(accountID) { return .pairing }
        return workers[accountID]?.status ?? .stopped
    }

    public func startAccount(_ accountID: String) throws {
        var config = MessagingStoreFiles.loadConfig()
        guard let index = config.accounts.firstIndex(where: { $0.id == accountID }) else {
            throw MessagingConfigError.unknownAccount(accountID)
        }
        config.accounts[index].enabled = true
        try MessagingStoreFiles.saveConfig(config)
        // Explicit retry replaces an inactive worker instead of leaving it in the registry.
        lock.withLock {
            if let worker = workers[accountID], worker.status == .error || worker.status == .stopped {
                stopWorkerLocked(accountID)
            }
        }
        startIfEnabled()
    }

    public func stopAccount(_ accountID: String) throws {
        var config = MessagingStoreFiles.loadConfig()
        guard let index = config.accounts.firstIndex(where: { $0.id == accountID }) else {
            throw MessagingConfigError.unknownAccount(accountID)
        }
        config.accounts[index].enabled = false
        try MessagingStoreFiles.saveConfig(config)
        lock.lock()
        pairingIDs.remove(accountID)
        stopWorkerLocked(accountID)
        lock.unlock()
    }

    public func removeAccount(_ accountID: String) throws {
        try stopAccount(accountID)
        var config = MessagingStoreFiles.loadConfig()
        config.accounts.removeAll { $0.id == accountID }
        try MessagingStoreFiles.saveConfig(config)
        MessagingStoreFiles.deleteTelegramCredentials(accountID: accountID)
        NativeTelegramManager.shared.stopAccount(accountID)
    }

    public func beginPairing(_ accountID: String) {
        lock.lock()
        pairingIDs.insert(accountID)
        stopWorkerLocked(accountID)
        lock.unlock()
    }

    public func endPairing(_ accountID: String, startListener: Bool) {
        lock.lock()
        pairingIDs.remove(accountID)
        lock.unlock()
        if startListener {
            try? startAccount(accountID)
        }
    }

    private func startMonitorLocked() {
        guard monitor == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        monitor = timer
    }

    private func tick() {
        lock.lock()
        defer { lock.unlock() }
        if stopped { return }
        if KillSwitch.shared.isActive() || !MessagingSettings.messagingEnabled {
            stopAllLocked()
            return
        }
        for (id, worker) in workers {
            if worker.account.platform == .telegram {
                let status = NativeTelegramManager.shared.workerStatus(accountID: id)
                workers[id]?.status = status
                workers[id]?.lastError = NativeTelegramManager.shared.lastError(accountID: id)
                if status == .error {
                    let delay = min(worker.backoff, 120)
                    workers[id]?.backoff = min(worker.backoff * 2, 120)
                    let account = worker.account
                    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                        self?.restartIfNeeded(account)
                    }
                } else if status == .running {
                    workers[id]?.backoff = 2
                }
                continue
            }
            guard let process = worker.process else { continue }
            if process.isRunning {
                workers[id]?.status = worker.status == .starting ? .running : worker.status
                if worker.status == .starting { workers[id]?.status = .running }
                continue
            }
            let code = process.terminationStatus
            if code == 3 {
                workers[id]?.status = .pairing
                workers[id]?.lastError = "needs re-auth"
                workers[id]?.process = nil
                continue
            }
            workers[id]?.status = .error
            workers[id]?.lastError = "exited \(code)"
            workers[id]?.process = nil
            let delay = min(worker.backoff, 120)
            workers[id]?.backoff = min(worker.backoff * 2, 120)
            let account = worker.account
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                self?.restartIfNeeded(account)
            }
        }
    }

    private func restartIfNeeded(_ account: MessagingAccount) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, MessagingSettings.messagingEnabled, !KillSwitch.shared.isActive() else { return }
        // A scheduled retry must not resurrect an account stopped or removed in the panel.
        guard !pairingIDs.contains(account.id), let worker = workers[account.id],
              worker.status == .error, worker.process == nil else { return }
        startWorkerLocked(worker.account)
    }

    private func startWorkerLocked(_ account: MessagingAccount) {
        var worker = workers[account.id] ?? Worker(account: account)
        worker.status = .starting
        worker.lastError = nil
        do {
            if account.platform == .telegram {
                try NativeTelegramManager.shared.startAccount(account)
                worker.process = nil
                worker.status = NativeTelegramManager.shared.workerStatus(accountID: account.id)
                if worker.status == .stopped { worker.status = .starting }
            } else {
                let spawned = try spawnWhatsApp(account)
                worker.process = spawned.process
                worker.stdout = spawned.stdout
                worker.stdoutBuffer = ""
                worker.status = .running
                attachWhatsAppOutput(accountID: account.id, pipe: spawned.stdout)
            }
            worker.backoff = 2
        } catch {
            worker.status = .error
            worker.lastError = error.localizedDescription
            worker.process = nil
        }
        workers[account.id] = worker
    }

    private func spawnWhatsApp(_ account: MessagingAccount) throws -> (process: Process, stdout: Pipe) {
        let dir = try MessagingStoreFiles.accountDir(id: account.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700,
        ])
        guard let bridge = Self.whatsappBridgePath() else {
            throw MessagingConfigError.io("muse-wa-bridge is not installed")
        }
        let process = Process()
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath()
        process.executableURL = URL(fileURLWithPath: bridge)
        process.arguments = ["listen"]
        env["WA_DATA_DIR"] = dir.path
        env["WA_MEDIA_ALLOW_DIR"] = dir.path
        process.environment = env
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, stdout)
    }

    private func attachWhatsAppOutput(accountID: String, pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self?.consumeWhatsAppOutput(accountID: accountID, chunk: text)
        }
    }

    private func consumeWhatsAppOutput(accountID: String, chunk: String) {
        lock.lock()
        workers[accountID]?.stdoutBuffer += chunk
        let buffer = workers[accountID]?.stdoutBuffer ?? ""
        let parts = buffer.split(separator: "\n", omittingEmptySubsequences: false)
        let complete = buffer.hasSuffix("\n") ? parts : parts.dropLast()
        workers[accountID]?.stdoutBuffer = buffer.hasSuffix("\n") ? "" : String(parts.last ?? "")
        lock.unlock()
        for line in complete {
            guard let incoming = Self.parseIncomingJSON(String(line), fallbackAccountID: accountID) else { continue }
            handleIncoming(incoming)
        }
    }

    private func flushForward(_ key: String) {
        lock.lock()
        let pending = pendingForwards.removeValue(forKey: key)
        let supervisor = connection
        lock.unlock()
        guard let pending, MessagingSettings.messagingEnabled, !KillSwitch.shared.isActive() else { return }
        guard let account = try? MessagingStoreFiles.account(id: pending.account.id),
              account.enabled, account.museForwardingEnabled else { return }
        var message = pending.lines.joined(separator: "\n")
        if message.count > 3500 { message = String(message.prefix(3500)) }
        let sessionID = MuseChatRouter.sessionID(
            for: account,
            chatID: pending.chatID,
            contactName: pending.chatName
        )
        Task {
            await supervisor?.sendIncomingChatToMuse(message: message, sessionID: sessionID)
        }
    }

    static func parseIncomingJSON(_ line: String, fallbackAccountID: String) -> MessagingIncomingMessage? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "incoming_message" else {
            return nil
        }
        let accountID = (obj["account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackAccountID
        let chatID = obj["chat_id"] as? String ?? ""
        let text = obj["text"] as? String ?? ""
        guard !accountID.isEmpty, !chatID.isEmpty, !text.isEmpty else { return nil }
        return MessagingIncomingMessage(
            accountID: accountID,
            chatID: chatID,
            chatName: obj["chat_name"] as? String ?? "",
            sender: obj["sender"] as? String ?? "",
            text: text,
            msgID: obj["msg_id"] as? String ?? ""
        )
    }

    static func envelope(account: MessagingAccount, incoming: MessagingIncomingMessage, text: String) -> String {
        let platform = account.platform == .whatsapp ? "WhatsApp" : "Telegram"
        let label = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountLabel = label.isEmpty ? platform : label
        let chat = incoming.chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatLabel = chat.isEmpty ? incoming.chatID : chat
        let sender = incoming.sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let senderLabel = sender.isEmpty ? chatLabel : sender
        return "[\(platform) · \(accountLabel) · \(chatLabel)] \(senderLabel): \(text)"
    }

    private func stopAllLocked() {
        stopped = true
        monitor?.cancel()
        monitor = nil
        pairingIDs.removeAll()
        for id in Array(workers.keys) {
            stopWorkerLocked(id)
        }
        workers.removeAll()
        NativeTelegramManager.shared.stopAll()
    }

    private func stopWorkerLocked(_ id: String) {
        guard var worker = workers[id] else { return }
        if worker.account.platform == .telegram {
            NativeTelegramManager.shared.stopAccount(id)
        }
        if let pipe = worker.stdout {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        worker.stdout = nil
        worker.stdoutBuffer = ""
        if let process = worker.process, process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
            process.waitUntilExit()
        }
        worker.process = nil
        worker.status = .stopped
        workers[id] = worker
        workers[id] = nil
    }

    private struct Worker {
        var account: MessagingAccount
        var process: Process?
        var stdout: Pipe?
        var stdoutBuffer: String = ""
        var status: MessagingWorkerStatus = .stopped
        var lastError: String?
        var backoff: Int = 2
    }

    private struct PendingForward {
        var account: MessagingAccount
        var chatID: String
        var chatName: String
        var lines: [String]
    }
}

public struct MessagingIncomingMessage: Sendable, Equatable {
    public var accountID: String
    public var chatID: String
    public var chatName: String
    public var sender: String
    public var text: String
    public var msgID: String

    public init(
        accountID: String,
        chatID: String,
        chatName: String = "",
        sender: String = "",
        text: String,
        msgID: String = ""
    ) {
        self.accountID = accountID
        self.chatID = chatID
        self.chatName = chatName
        self.sender = sender
        self.text = text
        self.msgID = msgID
    }
}

func searchPath() -> String {
    "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
}

func findExecutable(_ name: String) -> String? {
    for dir in searchPath().split(separator: ":") {
        let path = "\(dir)/\(name)"
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
}
