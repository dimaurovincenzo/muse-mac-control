import Foundation

/// A proposal for a local, foreground decision. No credential, authorization
/// reference or privileged terminal is held by the app between requests.
public final class LocalAdminReview: @unchecked Sendable {
    public static let shared = LocalAdminReview()

    private let lock = NSLock()
    private var cache: StatusCache?
    private var pending: Process?

    var isBusy: Bool { lock.withLock { pending != nil } }

    public func attachGUI(_ cache: StatusCache) {
        lock.withLock { self.cache = cache }
    }

    public func detachGUI() {
        let process = lock.withLock {
            cache = nil
            return pending
        }
        if let process, process.isRunning { process.terminate() }
    }

    static func canDisplay(_ command: String) -> Bool {
        !command.isEmpty && command.utf8.count <= 160 &&
            command.utf8.allSatisfy { (32...126).contains($0) } &&
            command == command.trimmingCharacters(in: .whitespaces)
    }

    func request(_ command: String, timeout: TimeInterval) -> CommandResult {
        guard Self.canDisplay(command), !KillSwitch.shared.isActive() else {
            return .failure("admin_request_invalid")
        }
        let process = Process()
        guard let status = lock.withLock({ () -> ConnectionStatus? in
            guard pending == nil, let status = cache?.current(),
                  status.state == .connected, status.connectedSince != nil else { return nil }
            pending = process
            return status
        }) else { return .failure("admin_unavailable: requires a connected Mac GUI") }
        defer { lock.withLock { pending = nil } }

        let started = ContinuousClock.now
        let deadline = started + .seconds(min(timeout, 120))
        func active() -> Bool {
            let current = lock.withLock { cache?.current() }
            return current?.state == .connected && current?.connectedSince == status.connectedSince
                && current?.vmID == status.vmID && !KillSwitch.shared.isActive() && .now < deadline
        }

        // Each review uses a new process. Pass the script over stdin, never in
        // argv or a file. Only macOS presents the authentication challenge.
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard active() else { return .failure("admin_request_expired") }
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(Self.reviewScript(command).utf8))
            try input.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
            return .failure("admin_review_unavailable")
        }

        let reader = DispatchQueue.global(qos: .utility)
        let captured = AdminOutput()
        let done = DispatchSemaphore(value: 0)
        reader.async {
            captured.store(readCapped(output.fileHandleForReading))
            done.signal()
        }
        while process.isRunning {
            if !active() {
                process.terminate()
                return .failure("admin_request_expired: verify the outcome locally before retrying")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard active(), process.terminationStatus == 0,
              done.wait(timeout: .now() + 1) == .success else {
            return .failure("admin_declined_or_failed: do not retry automatically")
        }
        let result = clipCommandOutput(captured.value)
        let elapsed = (ContinuousClock.now - started).components
        return .success([
            "stdout": .string(result.text), "stderr": .string(""),
            "exit_code": .int(0), "timed_out": .bool(false),
            "truncated": .bool(result.truncated),
            "duration_ms": .int(Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)),
        ])
    }

    static func reviewScript(_ command: String) -> String {
        let loc = AppLocalization.shared
        func literal(_ text: String) -> String {
            let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"" + escaped + "\""
        }
        return """
        set proposal to \(literal(command))
        set denyLabel to \(literal(loc.string(.cancel)))
        set allowLabel to \(literal(loc.string(.adminAuthenticate)))
        set reviewText to \(literal(loc.string(.adminReview))) & return & return & proposal
        set decision to display dialog reviewText with title "MuseMacControl" buttons {denyLabel, allowLabel} default button 1 cancel button 1 with icon caution giving up after 60
        if gave up of decision or button returned of decision is not allowLabel then error number -128
        set authText to "MuseMacControl · root" & return & proposal
        return do shell script proposal with prompt authText with administrator privileges
        """
    }
}

private final class AdminOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func store(_ output: Data) { lock.withLock { data = output } }
    var value: Data { lock.withLock { data } }
}
