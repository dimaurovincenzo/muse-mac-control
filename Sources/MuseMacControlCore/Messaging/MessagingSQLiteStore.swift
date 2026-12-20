import Foundation
import SQLite3

public enum MessagingSQLiteError: Error, Equatable, CustomStringConvertible {
    case missingDatabase
    case openFailed(String)
    case queryFailed(String)

    public var description: String {
        switch self {
        case .missingDatabase:
            return "messages.db is missing"
        case .openFailed(let message):
            return "sqlite open failed: \(message)"
        case .queryFailed(let message):
            return "sqlite query failed: \(message)"
        }
    }
}

/// Read-only WAL reader for listener `messages.db` files.
public final class MessagingSQLiteStore: @unchecked Sendable {
    private var db: OpaquePointer?
    public let path: String
    public let platform: MessagingPlatform

    public init(path: String, platform: MessagingPlatform) throws {
        self.path = path
        self.platform = platform
        guard FileManager.default.fileExists(atPath: path) else {
            throw MessagingSQLiteError.missingDatabase
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw MessagingSQLiteError.openFailed(message)
        }
        sqlite3_busy_timeout(handle, 30_000)
        self.db = handle
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public static func open(account: MessagingAccount, baseDir: URL = MessagingSettings.baseDir()) throws -> MessagingSQLiteStore {
        let dir = try MessagingStoreFiles.accountDir(id: account.id, baseDir: baseDir)
        let db = dir.appendingPathComponent("messages.db").path
        return try MessagingSQLiteStore(path: db, platform: account.platform)
    }

    public func listChats(limit: Int = 50, query: String? = nil) throws -> [[String: Any]] {
        let lim = clamp(limit, 50, 1, 100)
        if platform == .whatsapp, tableExists("chat_list") {
            if let query, !query.isEmpty {
                let like = "%\(escapeLike(query))%"
                return try rows(
                    """
                    SELECT jid AS chat_id, name AS chat_name, is_group, last_ts, unread, participants
                    FROM chat_list WHERE name LIKE ? ESCAPE '\\' OR jid LIKE ? ESCAPE '\\'
                    ORDER BY COALESCE(last_ts,0) DESC LIMIT ?
                    """,
                    [.text(like), .text(like), .int(lim)]
                )
            }
            return try rows(
                """
                SELECT jid AS chat_id, name AS chat_name, is_group, last_ts, unread, participants
                FROM chat_list ORDER BY COALESCE(last_ts,0) DESC LIMIT ?
                """,
                [.int(lim)]
            )
        }
        if let query, !query.isEmpty {
            let like = "%\(escapeLike(query))%"
            return try rows(
                """
                SELECT chat_id, MAX(chat_name) AS chat_name, MAX(date) AS last_date, COUNT(*) AS msg_count
                FROM messages WHERE chat_name LIKE ? ESCAPE '\\' OR chat_id LIKE ? ESCAPE '\\'
                GROUP BY chat_id ORDER BY last_date DESC LIMIT ?
                """,
                [.text(like), .text(like), .int(lim)]
            )
        }
        return try rows(
            """
            SELECT chat_id, MAX(chat_name) AS chat_name, MAX(date) AS last_date, COUNT(*) AS msg_count
            FROM messages GROUP BY chat_id ORDER BY last_date DESC LIMIT ?
            """,
            [.int(lim)]
        )
    }

    public func getMessages(chatID: String, limit: Int = 50, before: String? = nil, threadID: Int? = nil) throws -> [[String: Any]] {
        let lim = clamp(limit, 50, 1, 200)
        var sql = """
            SELECT msg_id, chat_id, chat_name, sender_id, sender_name, outgoing, text, media, date
            \(aiTextSelect()) \(threadSelect())
            FROM messages WHERE chat_id = ?
            """
        var binds: [Bind] = [.text(chatID)]
        if let before, !before.isEmpty {
            sql += " AND date < ?"
            binds.append(.text(before))
        }
        if let threadID {
            guard hasColumn("messages", "thread_id") else {
                throw MessagingSQLiteError.queryFailed("thread_id not available yet for this account")
            }
            sql += " AND thread_id = ?"
            binds.append(.text(String(threadID)))
        }
        sql += " ORDER BY date DESC LIMIT ?"
        binds.append(.int(lim))
        return try rows(sql, binds)
    }

    public func searchMessages(query: String, limit: Int = 20) throws -> [[String: Any]] {
        let lim = clamp(limit, 20, 1, 100)
        let like = "%\(escapeLike(query))%"
        return try rows(
            """
            SELECT msg_id, chat_id, chat_name, sender_id, sender_name, outgoing, text, media, date
            \(aiTextSelect()) \(threadSelect())
            FROM messages WHERE text LIKE ? ESCAPE '\\' ORDER BY date DESC LIMIT ?
            """,
            [.text(like), .int(lim)]
        )
    }

    public func resolveContact(query: String?, phone: String?) throws -> [String: Any] {
        let hasQuery = !(query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPhone = !(phone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasQuery != hasPhone else {
            throw MessagingSQLiteError.queryFailed("pass exactly one of query or phone")
        }
        if hasPhone {
            guard platform == .whatsapp else {
                throw MessagingSQLiteError.queryFailed("phone resolution is WhatsApp-only")
            }
            let digits = try normalizePhone(phone ?? "")
            let jid = "\(digits)@s.whatsapp.net"
            var name: String?
            var known = false
            var isGroup = false
            if tableExists("chat_list"), let chat = try rows("SELECT jid, name, is_group FROM chat_list WHERE jid = ?", [.text(jid)]).first {
                known = true
                name = chat["name"] as? String
                isGroup = (chat["is_group"] as? Int) == 1
            } else if tableExists("contacts"), let contact = try rows("SELECT jid, name FROM contacts WHERE jid = ?", [.text(jid)]).first {
                known = true
                name = contact["name"] as? String
            } else if tableExists("address_book"), let book = try rows("SELECT jid, name FROM address_book WHERE jid = ?", [.text(jid)]).first {
                known = true
                name = book["name"] as? String
            }
            return [
                "chat_id": jid,
                "phone_masked": maskPhone(digits),
                "known": known,
                "name": name as Any,
                "is_group": isGroup,
            ]
        }
        let like = "%\(escapeLike((query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))%"
        var candidates: [[String: Any]] = []
        var seen = Set<String>()
        func add(_ row: [String: Any]) {
            guard let id = row["chat_id"] as? String, !seen.contains(id) else { return }
            seen.insert(id)
            candidates.append(row)
        }
        if platform == .whatsapp {
            if tableExists("chat_list") {
                for row in try rows(
                    "SELECT jid, name, is_group, last_ts FROM chat_list WHERE name LIKE ? ESCAPE '\\' ORDER BY COALESCE(last_ts,0) DESC LIMIT 20",
                    [.text(like)]
                ) {
                    let jid = row["jid"] as? String ?? ""
                    let group = (row["is_group"] as? Int) == 1
                    add([
                        "chat_id": jid,
                        "name": row["name"] as Any,
                        "is_group": group,
                        "last_ts": row["last_ts"] as Any,
                        "phone_masked": group ? NSNull() : maskPhone(jid.split(separator: "@").first.map(String.init) ?? ""),
                        "source": "chat",
                    ])
                }
            }
            for (table, source) in [("contacts", "contact"), ("address_book", "address_book")] where tableExists(table) {
                for row in try rows("SELECT jid, name FROM \(table) WHERE name LIKE ? ESCAPE '\\' LIMIT 20", [.text(like)]) {
                    let jid = row["jid"] as? String ?? ""
                    let group = jid.hasSuffix("@g.us")
                    add([
                        "chat_id": jid,
                        "name": row["name"] as Any,
                        "is_group": group,
                        "phone_masked": group ? NSNull() : maskPhone(jid.split(separator: "@").first.map(String.init) ?? ""),
                        "source": source,
                    ])
                }
            }
        } else {
            for row in try rows(
                """
                SELECT chat_id, MAX(chat_name) AS name, MAX(date) AS last_date, COUNT(*) AS msg_count
                FROM messages WHERE chat_name LIKE ? ESCAPE '\\' GROUP BY chat_id ORDER BY last_date DESC LIMIT 20
                """,
                [.text(like)]
            ) {
                add([
                    "chat_id": row["chat_id"] as Any,
                    "name": row["name"] as Any,
                    "msg_count": row["msg_count"] as Any,
                    "last_date": row["last_date"] as Any,
                    "source": "chat",
                ])
            }
        }
        let sliced = Array(candidates.prefix(10))
        return [
            "candidates": sliced,
            "ambiguous": sliced.count > 1,
        ]
    }

    public func mediaFile(msgID: String) throws -> [String: Any]? {
        guard tableExists("media_files") else { return nil }
        return try rows(
            "SELECT chat_id, msg_id, kind, mime, size, path, status FROM media_files WHERE msg_id = ?",
            [.text(msgID)]
        ).first
    }

    public func message(chatID: String?, msgID: String) throws -> [String: Any]? {
        if let chatID {
            return try rows(
                "SELECT msg_id, chat_id, media, text FROM messages WHERE chat_id = ? AND msg_id = ?",
                [.text(chatID), .text(msgID)]
            ).first
        }
        return try rows(
            "SELECT msg_id, chat_id, media, text FROM messages WHERE msg_id = ?",
            [.text(msgID)]
        ).first
    }

    public func pendingMedia(chatID: String, limit: Int, order: String) throws -> [String] {
        let dir = order == "oldest" ? "ASC" : "DESC"
        if platform == .whatsapp, tableExists("media_files") {
            let ai = hasColumn("media_files", "ai_status")
            let sql: String
            if ai {
                sql = """
                    SELECT msg_id FROM media_files WHERE status='ok'
                    AND kind IN ('voice','image','document') AND chat_id=?
                    AND (ai_status IS NULL OR (ai_status='error' AND IFNULL(ai_retries,0) < 3))
                    ORDER BY updated \(dir) LIMIT ?
                    """
            } else {
                sql = """
                    SELECT msg_id FROM media_files WHERE status='ok'
                    AND kind IN ('voice','image','document') AND chat_id=?
                    ORDER BY updated \(dir) LIMIT ?
                    """
            }
            return try rows(sql, [.text(chatID), .int(limit)]).compactMap { $0["msg_id"] as? String }
        }
        return try rows(
            """
            SELECT msg_id FROM messages
            WHERE chat_id = ? AND media IS NOT NULL AND media <> ''
            ORDER BY date \(dir) LIMIT ?
            """,
            [.text(chatID), .int(limit)]
        ).compactMap { $0["msg_id"] as? String }
    }

    private func aiTextSelect() -> String {
        hasColumn("messages", "ai_text") ? ", ai_text" : ", NULL AS ai_text"
    }

    private func threadSelect() -> String {
        hasColumn("messages", "thread_id") ? ", CAST(thread_id AS INTEGER) AS thread_id" : ", NULL AS thread_id"
    }

    private func tableExists(_ name: String) -> Bool {
        (try? rows("SELECT 1 AS ok FROM sqlite_master WHERE type='table' AND name=?", [.text(name)]))?.isEmpty == false
    }

    private func hasColumn(_ table: String, _ column: String) -> Bool {
        guard tableExists(table) else { return false }
        let cols = (try? rows("PRAGMA table_info(\(table))", [])) ?? []
        return cols.contains { ($0["name"] as? String) == column }
    }

    private enum Bind {
        case text(String)
        case int(Int)
    }

    private func rows(_ sql: String, _ binds: [Bind]) throws -> [[String: Any]] {
        guard let db else { throw MessagingSQLiteError.openFailed("closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (index, bind) in binds.enumerated() {
            let i = Int32(index + 1)
            switch bind {
            case .text(let value):
                sqlite3_bind_text(stmt, i, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .int(let value):
                sqlite3_bind_int64(stmt, i, Int64(value))
            }
        }
        var out: [[String: Any]] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw MessagingSQLiteError.queryFailed(String(cString: sqlite3_errmsg(db)))
            }
            var row: [String: Any] = [:]
            let count = sqlite3_column_count(stmt)
            for i in 0..<count {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER:
                    row[name] = Int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT:
                    row[name] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT:
                    row[name] = String(cString: sqlite3_column_text(stmt, i))
                case SQLITE_NULL:
                    row[name] = NSNull()
                default:
                    if let bytes = sqlite3_column_blob(stmt, i) {
                        let n = Int(sqlite3_column_bytes(stmt, i))
                        row[name] = Data(bytes: bytes, count: n)
                    } else {
                        row[name] = NSNull()
                    }
                }
            }
            out.append(row)
        }
        return out
    }
}

func clamp(_ value: Int, _ fallback: Int, _ min: Int, _ max: Int) -> Int {
    if value == 0 { return fallback }
    return Swift.min(max, Swift.max(min, value))
}

func escapeLike(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_")
}

func maskPhone(_ digits: String) -> String {
    let d = digits.filter(\.isNumber)
    return d.count <= 3 ? "***" : "***" + d.suffix(3)
}

func normalizePhone(_ raw: String) throws -> String {
    var d = raw.replacingOccurrences(of: " ", with: "")
        .replacingOccurrences(of: "(", with: "")
        .replacingOccurrences(of: ")", with: "")
        .replacingOccurrences(of: ".", with: "")
        .replacingOccurrences(of: "-", with: "")
    if d.hasPrefix("+") { d.removeFirst() }
    else if d.hasPrefix("00") { d.removeFirst(); d.removeFirst() }
    guard d.allSatisfy(\.isNumber) else {
        throw MessagingSQLiteError.queryFailed("phone must be digits in international format")
    }
    if d.hasPrefix("0") {
        throw MessagingSQLiteError.queryFailed("phone looks national: pass international format with country code")
    }
    guard (8...15).contains(d.count) else {
        throw MessagingSQLiteError.queryFailed("phone length must be 8-15 digits")
    }
    return d
}
