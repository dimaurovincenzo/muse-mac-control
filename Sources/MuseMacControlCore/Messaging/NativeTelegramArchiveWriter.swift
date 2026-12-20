import Foundation
import SQLite3

/// Writable WAL archive matching the Telegram `messages.db` schema read by `MessagingSQLiteStore`.
public final class NativeTelegramArchiveWriter: @unchecked Sendable {
    private var db: OpaquePointer?
    public let path: String
    private let lock = NSLock()

    public init(path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw MessagingSQLiteError.openFailed(message)
        }
        sqlite3_busy_timeout(handle, 30_000)
        self.db = handle
        try exec("PRAGMA journal_mode=WAL")
        try exec("""
            CREATE TABLE IF NOT EXISTS messages(
              id INTEGER PRIMARY KEY,
              msg_id TEXT NOT NULL, chat_id TEXT NOT NULL, chat_name TEXT,
              sender_id TEXT, sender_name TEXT, outgoing INTEGER NOT NULL DEFAULT 0,
              text TEXT, media TEXT, date TEXT NOT NULL,
              reviewed INTEGER NOT NULL DEFAULT 0, thread_id TEXT,
              UNIQUE(chat_id, msg_id));
            """)
        try exec("CREATE INDEX IF NOT EXISTS idx_msg_date ON messages(date)")
        try exec("CREATE INDEX IF NOT EXISTS idx_msg_thread ON messages(chat_id, thread_id)")
        try exec("""
            CREATE TABLE IF NOT EXISTS sends(
              id INTEGER PRIMARY KEY, chat_id TEXT, text TEXT, date TEXT, result TEXT);
            """)
        try exec("""
            CREATE TABLE IF NOT EXISTS contacts(
              id TEXT PRIMARY KEY, name TEXT);
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func upsertMessage(
        msgID: String,
        chatID: String,
        chatName: String?,
        senderID: String?,
        senderName: String?,
        outgoing: Bool,
        text: String,
        media: String?,
        date: String,
        threadID: String?
    ) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let existed = try scalar(
            "SELECT 1 FROM messages WHERE chat_id=? AND msg_id=?",
            [.text(chatID), .text(msgID)]
        ) != nil
        try run(
            """
            INSERT INTO messages
              (msg_id, chat_id, chat_name, sender_id, sender_name, outgoing, text, media, date, reviewed, thread_id)
              VALUES (?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(chat_id, msg_id) DO UPDATE SET
              chat_name = COALESCE(excluded.chat_name, messages.chat_name),
              sender_id = COALESCE(excluded.sender_id, messages.sender_id),
              sender_name = COALESCE(excluded.sender_name, messages.sender_name),
              outgoing = excluded.outgoing,
              text = excluded.text,
              media = excluded.media,
              date = excluded.date,
              thread_id = COALESCE(excluded.thread_id, messages.thread_id)
            """,
            [
                .text(msgID), .text(chatID), chatName.map(Bind.text) ?? .null, senderID.map(Bind.text) ?? .null,
                senderName.map(Bind.text) ?? .null, .int(outgoing ? 1 : 0), .text(text),
                media.map(Bind.text) ?? .null, .text(date), .int(outgoing ? 1 : 0),
                threadID.map(Bind.text) ?? .null,
            ]
        )
        return !existed
    }

    public func updateMessageContent(chatID: String, msgID: String, text: String, media: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        try run(
            "UPDATE messages SET text=?, media=? WHERE chat_id=? AND msg_id=?",
            [.text(text), media.map(Bind.text) ?? .null, .text(chatID), .text(msgID)]
        )
    }

    public func deleteMessages(chatID: String, msgIDs: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        for msgID in msgIDs {
            try run("DELETE FROM messages WHERE chat_id=? AND msg_id=?", [.text(chatID), .text(msgID)])
        }
    }

    public func updateChatName(chatID: String, name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try run("UPDATE messages SET chat_name=? WHERE chat_id=?", [.text(name), .text(chatID)])
    }

    public func upsertContact(id: String, name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try run(
            "INSERT INTO contacts(id, name) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name",
            [.text(id), .text(name)]
        )
    }

    public func logSend(chatID: String, text: String, result: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try run(
            "INSERT INTO sends(chat_id, text, date, result) VALUES(?,?,?,?)",
            [.text(chatID), .text(text), .text(ISO8601DateFormatter().string(from: Date())), .text(result)]
        )
    }

    private enum Bind {
        case text(String)
        case int(Int)
        case null
    }

    private func exec(_ sql: String) throws {
        guard let db else { throw MessagingSQLiteError.openFailed("closed") }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw MessagingSQLiteError.queryFailed(message)
        }
    }

    private func run(_ sql: String, _ binds: [Bind]) throws {
        guard let db else { throw MessagingSQLiteError.openFailed("closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, binds)
        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func scalar(_ sql: String, _ binds: [Bind]) throws -> Int? {
        guard let db else { throw MessagingSQLiteError.openFailed("closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, binds)
        let step = sqlite3_step(stmt)
        if step == SQLITE_ROW { return Int(sqlite3_column_int64(stmt, 0)) }
        if step == SQLITE_DONE { return nil }
        throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
    }

    private func bind(_ stmt: OpaquePointer, _ binds: [Bind]) throws {
        for (index, bind) in binds.enumerated() {
            let i = Int32(index + 1)
            switch bind {
            case .text(let value):
                sqlite3_bind_text(stmt, i, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .int(let value):
                sqlite3_bind_int64(stmt, i, Int64(value))
            case .null:
                sqlite3_bind_null(stmt, i)
            }
        }
    }
}
