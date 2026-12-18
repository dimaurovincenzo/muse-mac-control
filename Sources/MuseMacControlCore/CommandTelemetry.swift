import Foundation
import MuseProtocol

public struct TelemetryEntry: Sendable, Equatable {
    public var command: String
    public var ok: Bool
    public var execMS: Int
    public var sincePrevMS: Int
    public var timestamp: Date

    public init(command: String, ok: Bool, execMS: Int, sincePrevMS: Int, timestamp: Date) {
        self.command = command
        self.ok = ok
        self.execMS = execMS
        self.sincePrevMS = sincePrevMS
        self.timestamp = timestamp
    }

    public func jsonObject() -> [String: JSONValue] {
        [
            "command": .string(command),
            "ok": .bool(ok),
            "exec_ms": .int(execMS),
            "since_prev_ms": .int(sincePrevMS),
        ]
    }
}

/// Ring of recent command timings. Stores the command name, ok/error, durations, and a UTC timestamp.
/// Params, paths, typed text, and file contents are never recorded.
public final class CommandTelemetry: @unchecked Sendable {
    public static let shared = CommandTelemetry()
    public static let capacity = 200
    public static let lastCommandCount = 10

    private let lock = NSLock()
    private let limit: Int
    private var entries: [TelemetryEntry] = []
    private var total = 0
    private var lastFinished: ContinuousClock.Instant?

    public init(capacity: Int = CommandTelemetry.capacity) {
        self.limit = max(1, capacity)
    }

    public func begin() -> ContinuousClock.Instant {
        ContinuousClock.now
    }

    @discardableResult
    public func finish(
        command: String,
        ok: Bool,
        started: ContinuousClock.Instant,
        finished: ContinuousClock.Instant = ContinuousClock.now,
        timestamp: Date = Date()
    ) -> TelemetryEntry {
        let execMS = milliseconds(finished - started)
        lock.lock()
        let gap: Int
        if let lastFinished {
            gap = milliseconds(started - lastFinished)
        } else {
            gap = 0
        }
        lastFinished = finished
        let entry = TelemetryEntry(
            command: sanitizedName(command),
            ok: ok,
            execMS: execMS,
            sincePrevMS: gap,
            timestamp: timestamp
        )
        entries.append(entry)
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
        total += 1
        lock.unlock()
        return entry
    }

    public func snapshot() -> [TelemetryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func totalCommands() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return total
    }

    public func reset() {
        lock.lock()
        entries.removeAll()
        total = 0
        lastFinished = nil
        lock.unlock()
    }

    public func summaryJSON() -> [String: JSONValue] {
        lock.lock()
        let recent = entries
        let total = total
        lock.unlock()
        let count = recent.count
        let avgExec = average(recent.map(\.execMS))
        let avgGap = average(recent.map(\.sincePrevMS))
        let last = recent.suffix(Self.lastCommandCount).map { JSONValue.object($0.jsonObject()) }
        return [
            "total_commands": .int(total),
            "recent_count": .int(count),
            "avg_exec_ms": .int(avgExec),
            "avg_gap_ms": .int(avgGap),
            "last_commands": .array(Array(last)),
        ]
    }

    public func compactSummary() -> String {
        let json = summaryJSON()
        let total = json["total_commands"]?.int ?? 0
        let avgExec = json["avg_exec_ms"]?.int ?? 0
        let avgGap = json["avg_gap_ms"]?.int ?? 0
        return "\(total) commands, avg exec \(avgExec)ms, avg gap \(avgGap)ms"
    }
}

func milliseconds(_ duration: Duration) -> Int {
    let components = duration.components
    let ms = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    if ms < 0 { return 0 }
    if ms > Int64(Int.max) { return Int.max }
    return Int(ms)
}

private func average(_ values: [Int]) -> Int {
    guard !values.isEmpty else { return 0 }
    let sum = values.reduce(0, +)
    return Int((Double(sum) / Double(values.count)).rounded())
}

private func sanitizedName(_ name: String) -> String {
    var text = name.replacingOccurrences(of: "\n", with: " ")
    if text.count > 64 {
        text = String(text.prefix(64))
    }
    return text
}
