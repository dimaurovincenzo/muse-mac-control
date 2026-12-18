import Foundation
import os

public enum SyncWaitError: Error, Equatable, Sendable {
    case timedOut
}

public enum MainThread {
    public static func call<T: Sendable>(
        _ body: @escaping @MainActor @Sendable () throws -> T
    ) throws -> T {
        if Thread.isMainThread {
            return try MainActor.assumeIsolated(body)
        }
        // Complete on the main queue, not with a cooperative-pool Task.
        // Sync tests and invokes can occupy every pool thread; a Task hop
        // would then wait until the 30s timeout.
        let box = OSAllocatedUnfairLock<Stored<T>?>(initialState: nil)
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            let stored: Stored<T>
            do {
                stored = .success(try invokeOnMainQueue(body))
            } catch let error as PlatformError {
                stored = .platform(error)
            } catch {
                stored = .message(error.localizedDescription)
            }
            box.withLock { $0 = stored }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 30) == .timedOut {
            throw PlatformError.timedOut
        }
        guard let stored = box.withLock({ $0 }) else {
            throw PlatformError.timedOut
        }
        return try stored.unwrapped()
    }
}

/// Runs async work from `CommandRegistry.run` without deadlocking the main thread.
public enum SyncWait {
    public static func value<T: Sendable>(
        timeout: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) throws -> T {
        let box = OSAllocatedUnfairLock<Stored<T>?>(initialState: nil)
        let semaphore = DispatchSemaphore(value: 0)
        let task = Task {
            let stored: Stored<T>
            do {
                stored = .success(try await operation())
            } catch let error as PlatformError {
                stored = .platform(error)
            } catch is SyncWaitError {
                stored = .timedOut
            } catch {
                stored = .message(error.localizedDescription)
            }
            box.withLock { $0 = stored }
            semaphore.signal()
        }

        if Thread.isMainThread {
            let deadline = Date().addingTimeInterval(timeout)
            while box.withLock({ $0 }) == nil {
                if Date() >= deadline {
                    task.cancel()
                    throw PlatformError.timedOut
                }
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
        } else if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            task.cancel()
            throw PlatformError.timedOut
        }

        guard let stored = box.withLock({ $0 }) else {
            throw PlatformError.timedOut
        }
        return try stored.unwrapped()
    }
}

private func invokeOnMainQueue<T: Sendable>(_ body: @MainActor () throws -> T) throws -> T {
    if Thread.isMainThread {
        return try MainActor.assumeIsolated(body)
    }
    // `dispatchMain()` can drain the main queue on a worker pthread.
    return try withoutActuallyEscaping(body) { escaping in
        try unsafeBitCast(escaping, to: (() throws -> T).self)()
    }
}

private enum Stored<T: Sendable>: Sendable {
    case success(T)
    case platform(PlatformError)
    case timedOut
    case message(String)

    func unwrapped() throws -> T {
        switch self {
        case .success(let value):
            return value
        case .platform(let error):
            throw error
        case .timedOut:
            throw PlatformError.timedOut
        case .message(let text):
            throw PlatformError.failed(text.isEmpty ? "command failed" : text)
        }
    }
}
