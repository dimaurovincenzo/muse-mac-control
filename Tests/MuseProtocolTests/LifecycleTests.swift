import Foundation
import Testing
@testable import MuseMacControlCore

struct LifecycleTests {
    @Test func sleepWakeAndNetworkDriveTheLink() async {
        let sleep = ScriptedSleep()
        let network = ScriptedNetwork()
        let link = MockLink()
        let monitor = LifecycleMonitor(sleep: sleep, network: network, link: link)
        await monitor.start()

        await sleep.emit(.sleep)
        await sleep.emit(.sleep)
        await sleep.emit(.wake)
        await sleep.emit(.wake)

        await network.emit(NetworkPathSnapshot(satisfied: false, interfaces: ["en0"]))
        await network.emit(NetworkPathSnapshot(satisfied: false, interfaces: ["en0"]))
        await network.emit(NetworkPathSnapshot(satisfied: true, interfaces: ["en0"]))
        await network.emit(NetworkPathSnapshot(satisfied: true, interfaces: ["en1", "en0"]))

        let events = await link.events
        #expect(events == [
            "suspend",
            "token",
            "reconnect",
            "offline",
            "reconnect",
            "reconnect",
        ])
    }

    @Test func stopDetachesSleepAndNetworkSources() async {
        let sleep = ScriptedSleep()
        let network = ScriptedNetwork()
        let link = MockLink()
        let monitor = LifecycleMonitor(sleep: sleep, network: network, link: link)
        await monitor.start()
        await monitor.stop()
        await sleep.emit(.wake)
        await network.emit(NetworkPathSnapshot(satisfied: false, interfaces: ["en0"]))
        let events = await link.events
        #expect(events.isEmpty)
        #expect(sleep.stopped)
        #expect(network.stopped)
    }
}

private final class ScriptedSleep: SleepWakeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (SleepWakeEvent) async -> Void)?
    private(set) var stopped = false

    func setHandler(_ handler: @escaping @Sendable (SleepWakeEvent) async -> Void) {
        lock.lock()
        self.handler = handler
        stopped = false
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        stopped = true
        lock.unlock()
    }

    func emit(_ event: SleepWakeEvent) async {
        await handlerSnapshot()?(event)
    }

    private func handlerSnapshot() -> (@Sendable (SleepWakeEvent) async -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }
}

private final class ScriptedNetwork: NetworkPathSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (NetworkPathSnapshot) async -> Void)?
    private(set) var stopped = false

    func setHandler(_ handler: @escaping @Sendable (NetworkPathSnapshot) async -> Void) {
        lock.lock()
        self.handler = handler
        stopped = false
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        stopped = true
        lock.unlock()
    }

    func emit(_ path: NetworkPathSnapshot) async {
        await handlerSnapshot()?(path)
    }

    private func handlerSnapshot() -> (@Sendable (NetworkPathSnapshot) async -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }
}

private actor MockLink: LinkControlling {
    private(set) var events: [String] = []

    func suspendForSleep() { events.append("suspend") }
    func markOffline() { events.append("offline") }
    func ensureFreshToken() { events.append("token") }
    func reconnectWithBackoffReset() { events.append("reconnect") }
}
