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

    public init() {}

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
        guard !pairingIDs.contains(account.id) else { return }
        if account.platform == .telegram {
            guard workers[account.id]?.status == .error else { return }
            startWorkerLocked(account)
            return
        }
        guard workers[account.id]?.process == nil, workers[account.id]?.status != .pairing else { return }
        startWorkerLocked(account)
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
                let process = try spawnWhatsApp(account)
                worker.process = process
                worker.status = .running
            }
            worker.backoff = 2
        } catch {
            worker.status = .error
            worker.lastError = error.localizedDescription
            worker.process = nil
        }
        workers[account.id] = worker
    }

    private func spawnWhatsApp(_ account: MessagingAccount) throws -> Process {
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
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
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
        var status: MessagingWorkerStatus = .stopped
        var lastError: String?
        var backoff: Int = 2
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
