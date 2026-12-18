import AppKit
import Darwin
import Foundation
import MuseMacControlCore
import Network

final class WorkspaceSleepSource: SleepWakeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (SleepWakeEvent) async -> Void)?
    private var tokens: [NSObjectProtocol] = []

    func setHandler(_ handler: @escaping @Sendable (SleepWakeEvent) async -> Void) {
        lock.lock()
        self.handler = handler
        lock.unlock()
        let center = NSWorkspace.shared.notificationCenter
        let sleepToken = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.deliver(.sleep)
        }
        let wakeToken = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.deliver(.wake)
        }
        lock.lock()
        tokens.append(contentsOf: [sleepToken, wakeToken])
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let tokens = tokens
        self.tokens = []
        handler = nil
        lock.unlock()
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens {
            center.removeObserver(token)
        }
    }

    private func deliver(_ event: SleepWakeEvent) {
        lock.lock()
        let handler = handler
        lock.unlock()
        guard let handler else { return }
        Task { await handler(event) }
    }
}

final class PathMonitorSource: NetworkPathSource, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.musemaccontrol.network")
    private let lock = NSLock()
    private var handler: (@Sendable (NetworkPathSnapshot) async -> Void)?
    private var monitor: NWPathMonitor?

    func setHandler(_ handler: @escaping @Sendable (NetworkPathSnapshot) async -> Void) {
        lock.lock()
        self.handler = handler
        monitor?.cancel()
        let monitor = NWPathMonitor()
        self.monitor = monitor
        lock.unlock()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            let handler = self.handler
            self.lock.unlock()
            let snapshot = NetworkPathSnapshot(
                satisfied: path.status == .satisfied,
                interfaces: path.availableInterfaces.map(\.name)
            )
            guard let handler else { return }
            Task { await handler(snapshot) }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        lock.lock()
        let monitor = monitor
        self.monitor = nil
        handler = nil
        lock.unlock()
        monitor?.cancel()
    }
}

private let retainedSignalSources = SignalSourceBox()

private final class SignalSourceBox: @unchecked Sendable {
    let lock = NSLock()
    var sources: [any DispatchSourceProtocol] = []
}

func installTerminationSignals(_ body: @escaping @Sendable () -> Void) {
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let queue = DispatchQueue(label: "io.musemaccontrol.signals")
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
    term.setEventHandler(handler: body)
    interrupt.setEventHandler(handler: body)
    term.resume()
    interrupt.resume()
    retainedSignalSources.lock.lock()
    retainedSignalSources.sources.append(term)
    retainedSignalSources.sources.append(interrupt)
    retainedSignalSources.lock.unlock()
}

enum SettingsURL {
    static let screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    static let accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    static let automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
}
