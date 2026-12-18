import Foundation

public struct ActivityEntry: Sendable, Equatable, Identifiable {
    public var id: UInt64
    public var timestamp: Date
    public var level: LogLevel
    public var category: String
    public var message: String

    public init(id: UInt64, timestamp: Date, level: LogLevel, category: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

/// Bounded in-memory log. Every message is passed through `Redaction.redact`.
/// ponytail: ring drops the oldest entries past `capacity` (default 100). Raise the capacity if the panel needs a longer history.
public final class ActivityLog: @unchecked Sendable {
    public let capacity: Int
    private let lock = NSLock()
    private var entries: [ActivityEntry] = []
    private var nextID: UInt64 = 1
    private let secrets: @Sendable () -> [String]

    public init(capacity: Int = 100, secrets: @escaping @Sendable () -> [String] = { [] }) {
        self.capacity = max(1, capacity)
        self.secrets = secrets
    }

    public func append(
        level: LogLevel,
        category: String,
        message: String,
        timestamp: Date = Date()
    ) {
        let clean = Redaction.redact(message, secrets: secrets())
        lock.lock()
        let entry = ActivityEntry(
            id: nextID,
            timestamp: timestamp,
            level: level,
            category: category,
            message: clean
        )
        nextID += 1
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        lock.unlock()
    }

    public func snapshot() -> [ActivityEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

public func redactedCommandSummary(name: String, ok: Bool, secrets: [String]) -> String {
    var text = Redaction.redact(name, secrets: secrets)
    text = text.replacingOccurrences(of: "\n", with: " ")
    if text.count > 64 {
        text = String(text.prefix(64))
    }
    return "\(text) \(ok ? "ok" : "error")"
}

func logCommand(
    _ name: String,
    ok: Bool,
    logger: RedactingLogger,
    activity: ActivityLog,
    secrets: [String],
    execMS: Int = 0,
    gapMS: Int = 0
) {
    let summary = "\(redactedCommandSummary(name: name, ok: ok, secrets: secrets)) (exec=\(execMS)ms, gap=\(gapMS)ms)"
    logger.info("command: \(summary)")
    activity.append(level: .info, category: "command", message: summary)
}
