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
        // Hop through the MainActor executor. `DispatchQueue.main.sync` plus
        // `assumeIsolated` traps when the main queue is not the main pthread.
        return try SyncWait.value(timeout: 30) {
            try await MainActor.run(body: body)
        }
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
