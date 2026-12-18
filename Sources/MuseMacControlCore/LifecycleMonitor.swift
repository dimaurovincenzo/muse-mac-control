import Foundation

public enum SleepWakeEvent: Sendable, Equatable {
    case sleep
    case wake
}

public struct NetworkPathSnapshot: Sendable, Equatable {
    public var satisfied: Bool
    public var interfaces: [String]

    public init(satisfied: Bool, interfaces: [String]) {
        self.satisfied = satisfied
        self.interfaces = interfaces.sorted()
    }
}

public protocol SleepWakeSource: Sendable {
    func setHandler(_ handler: @escaping @Sendable (SleepWakeEvent) async -> Void)
    func stop()
}

public protocol NetworkPathSource: Sendable {
    func setHandler(_ handler: @escaping @Sendable (NetworkPathSnapshot) async -> Void)
    func stop()
}

public protocol LinkControlling: Sendable {
    func suspendForSleep() async
    func markOffline() async
    func ensureFreshToken() async
    /// Close the current link and connect again with reconnect backoff reset to its base.
    func reconnectWithBackoffReset() async
}

public actor LifecycleMonitor {
    private let sleep: any SleepWakeSource
    private let network: any NetworkPathSource
    private let link: any LinkControlling
    private var started = false
    private var lastSleep: SleepWakeEvent?
    private var lastPath: NetworkPathSnapshot?

    public init(sleep: any SleepWakeSource, network: any NetworkPathSource, link: any LinkControlling) {
        self.sleep = sleep
        self.network = network
        self.link = link
    }

    public func start() {
        guard !started else { return }
        started = true
        sleep.setHandler { [self] event in
            await self.handleSleep(event)
        }
        network.setHandler { [self] path in
            await self.handlePath(path)
        }
    }

    public func stop() {
        guard started else { return }
        started = false
        sleep.stop()
        network.stop()
    }

    private func handleSleep(_ event: SleepWakeEvent) async {
        if lastSleep == event { return }
        lastSleep = event
        switch event {
        case .sleep:
            await link.suspendForSleep()
        case .wake:
            await link.ensureFreshToken()
            await link.reconnectWithBackoffReset()
        }
    }

    private func handlePath(_ path: NetworkPathSnapshot) async {
        let path = NetworkPathSnapshot(satisfied: path.satisfied, interfaces: path.interfaces)
        if lastPath == path { return }
        let previous = lastPath
        lastPath = path
        if !path.satisfied {
            await link.markOffline()
            return
        }
        guard let previous else { return }
        let restored = !previous.satisfied && path.satisfied
        let interfacesChanged = previous.interfaces != path.interfaces
        if restored || interfacesChanged {
            await link.reconnectWithBackoffReset()
        }
    }
}
