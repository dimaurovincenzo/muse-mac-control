import Foundation

/// First signal wins. Later signals are ignored so shutdown cannot start twice.
public final class ShutdownGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false

    public init() {}

    public func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if started { return false }
        started = true
        return true
    }
}

private final class ShutdownResume: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

/// Runs `operation`, then returns 0. If it is still running after `timeout`, returns 0 anyway.
/// ponytail: the failsafe does not wait for a socket read that ignores cancellation. The upgrade is to plumb cancellation into URLSession and the websocket.
public func finishShutdown(
    timeout: Duration = .milliseconds(1500),
    operation: @escaping @Sendable () async -> Void
) async -> Int32 {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let box = ShutdownResume(continuation)
        let pair = ShutdownTasks()
        pair.work = Task {
            await operation()
            pair.sleeper?.cancel()
            box.resume()
        }
        pair.sleeper = Task {
            try? await Task.sleep(for: timeout)
            pair.work?.cancel()
            box.resume()
        }
    }
    return 0
}

private final class ShutdownTasks: @unchecked Sendable {
    var work: Task<Void, Never>?
    var sleeper: Task<Void, Never>?
}

/// Logs `shutting down`, runs `operation`, and returns 0 even if `operation` exceeds `timeout`.
public func runBoundedShutdown(
    timeout: Duration = .milliseconds(1500),
    log: (@Sendable (String) -> Void)? = nil,
    operation: @escaping @Sendable () async -> Void
) async -> Int32 {
    let log = log ?? { message in
        RedactingLogger(sink: StandardErrorLog()).info(message)
    }
    log("shutting down")
    return await finishShutdown(timeout: timeout, operation: operation)
}

/// First caller runs `runBoundedShutdown`. Later callers return nil and do not run `operation`.
public func beginProcessShutdown(
    gate: ShutdownGate,
    timeout: Duration = .milliseconds(1500),
    log: (@Sendable (String) -> Void)? = nil,
    operation: @escaping @Sendable () async -> Void
) async -> Int32? {
    guard gate.begin() else { return nil }
    return await runBoundedShutdown(timeout: timeout, log: log, operation: operation)
}
