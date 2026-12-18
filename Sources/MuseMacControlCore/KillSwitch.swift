import Foundation

public let killSwitchError = "kill_switch_active: remote control is disabled"

public protocol KillSwitchStore: Sendable {
    func load() -> Bool
    func save(_ active: Bool)
}

public final class MemoryKillSwitchStore: KillSwitchStore, @unchecked Sendable {
    private let lock = NSLock()
    private var active = false

    public init(active: Bool = false) {
        self.active = active
    }

    public func load() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public func save(_ active: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.active = active
    }
}

public final class UserDefaultsKillSwitchStore: KillSwitchStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "killSwitchActive") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return defaults.bool(forKey: key)
    }

    public func save(_ active: Bool) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(active, forKey: key)
    }
}

public final class KillSwitch: @unchecked Sendable {
    public static let shared = KillSwitch()

    private let lock = NSRecursiveLock()
    private var store: any KillSwitchStore = MemoryKillSwitchStore()

    public init() {}

    public func use(_ store: any KillSwitchStore) {
        lock.lock()
        defer { lock.unlock() }
        self.store = store
    }

    public func isActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return store.load()
    }

    /// Reads the store without the `whileActive` gate so a wait loop can observe the switch.
    public func currentValue() -> Bool {
        store.load()
    }

    public func setActive(_ active: Bool) {
        lock.lock()
        defer { lock.unlock() }
        store.save(active)
    }

    /// Holds the gate so other command threads wait, then restores the previous value.
    public func whileActive<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        let previous = store.load()
        store.save(true)
        defer {
            store.save(previous)
            lock.unlock()
        }
        return try body()
    }
}
