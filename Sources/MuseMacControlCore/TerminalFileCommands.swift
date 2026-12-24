import Darwin
import Foundation
import MuseMacControlPlatform
import MuseProtocol

func terminalAndFileCommandSpecs() -> [String: JSONValue] {
    [
        "terminal.open": .object([
            "description": .string(
                "Open a persistent PTY session. The child is a new session leader. At most 16 sessions."
            ),
            "required": .object([:]),
            "optional": .object([
                "shell": field("string", "Absolute shell path. Default: $SHELL, or /bin/zsh."),
                "args": field("array", "Arguments after the shell path. Default [\"-l\"]."),
                "cwd": field("string", "Working directory. Default: the current user's home."),
                "env": field("object", "String environment overrides merged over the process environment."),
                "cols": field("integer", "Columns. Default 120. Range 1...1024."),
                "rows": field("integer", "Rows. Default 40. Range 1...1024."),
            ]),
        ]),
        "terminal.write": .object([
            "description": .string("Write UTF-8 text or base64 bytes to a PTY session. Partial writes are retried."),
            "required": .object([
                "session_id": field("string", "Session from terminal.open."),
            ]),
            "optional": .object([
                "data": field("string", "UTF-8 input. Do not combine with data_base64."),
                "data_base64": field("string", "Raw input, base64-encoded. At most 1 MiB decoded."),
            ]),
        ]),
        "terminal.read": .object([
            "description": .string(
                "Read PTY output from a monotonic byte cursor. At most 96000 bytes. Omitted cursor continues from the previous next_cursor. Control-heavy output is returned as data_base64 when a JSON string would exceed the outbound budget, and next_cursor advances only by the bytes returned."
            ),
            "required": .object([
                "session_id": field("string", "Session from terminal.open."),
            ]),
            "optional": .object([
                "cursor": field("integer", "Byte offset. Default: the last next_cursor for this session, or 0."),
                "max_bytes": field("integer", "Max bytes. Default 65536, clamped to 96000."),
                "wait_ms": field("integer", "Wait for output after cursor. Default 0, clamped to 5000."),
            ]),
        ]),
        "terminal.resize": .object([
            "description": .string("Set the PTY window size and send SIGWINCH to the foreground process group."),
            "required": .object([
                "session_id": field("string", "Session from terminal.open."),
                "cols": field("integer", "Columns, 1...1024."),
                "rows": field("integer", "Rows, 1...1024."),
            ]),
            "optional": .object([:]),
        ]),
        "terminal.signal": .object([
            "description": .string(
                "Signal the PTY foreground process group (tcgetpgrp), or the shell process group if that call fails."
            ),
            "required": .object([
                "session_id": field("string", "Session from terminal.open."),
                "signal": field("string", "SIGINT, SIGTERM, SIGKILL, SIGHUP, SIGTSTP, or SIGCONT."),
            ]),
            "optional": .object([:]),
        ]),
        "terminal.close": .object([
            "description": .string(
                "SIGHUP the session, then SIGTERM, then SIGKILL, waiting 500 ms between each, close the PTY, and reap the shell."
            ),
            "required": .object([
                "session_id": field("string", "Session from terminal.open."),
            ]),
            "optional": .object([:]),
        ]),
        "terminal.list": .object([
            "description": .string("List open sessions, including shells that have exited and have not been closed."),
            "required": .object([:]),
            "optional": .object([:]),
        ]),
        "file.read": .object([
            "description": .string(
                "Read up to 64 KiB of a file, base64-encoded. Call again with next_offset until eof. sha256 covers the chunk."
            ),
            "required": .object([
                "path": field("string", "Absolute path."),
            ]),
            "optional": .object([
                "offset": field("integer", "Byte offset. Default 0."),
                "limit": field("integer", "Max bytes, up to 65536. Alias: max_bytes."),
                "max_bytes": field("integer", "Alias of limit."),
            ]),
        ]),
        "file.write": .object([
            "description": .string(
                "Write a file in chunks of up to 64 KiB. Start at offset 0. The file is replaced atomically on the final chunk."
            ),
            "required": .object([
                "path": field("string", "Absolute destination path."),
                "data_b64": field("string", "This chunk, base64-encoded. Alias: data_base64."),
            ]),
            "optional": .object([
                "data_base64": field("string", "Alias of data_b64."),
                "offset": field("integer", "Byte offset of this chunk. Default 0."),
                "final": field("boolean", "True on the last chunk. Omitted at offset 0 means a single final write."),
                "sha256": field("string", "Hex SHA-256 of the whole file, checked on the final chunk. Alias: expected_sha256."),
                "expected_sha256": field("string", "Alias of sha256."),
                "create_parents": field("boolean", "Create missing parent directories. Alias: create_dirs. Default false."),
                "create_dirs": field("boolean", "Alias of create_parents."),
                "overwrite": field("boolean", "Replace an existing file. Default true."),
                "mode": field("integer", "Permission bits. Handler also accepts an octal string such as \"644\"."),
            ]),
        ]),
    ]
}

func runTerminalCommand(command: String, params: [String: JSONValue]) -> CommandResult {
    do {
        switch command {
        case "terminal.open":
            return try openTerminal(params)
        case "terminal.write":
            return try writeTerminal(params)
        case "terminal.read":
            return try readTerminal(params)
        case "terminal.resize":
            return try resizeTerminal(params)
        case "terminal.signal":
            return try signalTerminal(params)
        case "terminal.close":
            return try closeTerminal(params)
        case "terminal.list":
            return listTerminals()
        default:
            return .failure("unsupported command: \(command)")
        }
    } catch {
        return commandFailure(error)
    }
}

func runFileCommand(command: String, params: [String: JSONValue]) -> CommandResult {
    do {
        switch command {
        case "file.read":
            return try readFile(params)
        case "file.write":
            return try writeFile(params)
        default:
            return .failure("unsupported command: \(command)")
        }
    } catch {
        return commandFailure(error)
    }
}

public func closeAllTerminalSessions() {
    TerminalControl.closeAll()
}

private func openTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let shell = try resolveShell(params)
    let args = try optionalStringArray(params, "args") ?? ["-l"]
    for arg in args where arg.contains("\0") {
        throw PlatformError.invalidParams("args must not contain NUL")
    }
    let cwd = try resolveCWD(params)
    var env = try optionalStringMap(params, "env") ?? [:]
    if env["PATH"] == nil {
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let extra = inherited.split(separator: ":").filter { !macCommandPath.split(separator: ":").contains($0) }
        env["PATH"] = ([macCommandPath] + extra.map(String.init)).joined(separator: ":")
    }
    let cols = try dimension(params, "cols", default: 120)
    let rows = try dimension(params, "rows", default: 40)
    let opened = try TerminalControl.open(
        shell: shell,
        args: args,
        cwd: cwd,
        environment: env,
        cols: cols,
        rows: rows
    )
    return .success([
        "session_id": .string(opened.sessionID),
        "pid": .int(opened.pid),
        "shell": .string(opened.shell),
        "cwd": .string(opened.cwd),
        "cols": .int(opened.cols),
        "rows": .int(opened.rows),
    ])
}

private func writeTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let id = try requiredSessionID(params)
    let data = try terminalInput(params)
    let written = try TerminalControl.write(sessionID: id, data: data)
    return .success([
        "session_id": .string(id),
        "bytes_written": .int(written),
    ])
}

private func readTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let id = try requiredSessionID(params)
    let cursor = try optionalInt(params, "cursor")
    if let cursor, cursor < 0 {
        throw PlatformError.invalidParams("cursor must be >= 0")
    }
    let maxBytes = try cappedBytes(params, key: "max_bytes", default: 65_536, cap: 96_000)
    let waitMS = try waitMilliseconds(params)
    let read = try TerminalControl.read(sessionID: id, cursor: cursor, maxBytes: maxBytes, waitMS: waitMS)
    let result = terminalResult(id: id, read: read)
    if OutboundBudget.fits(result) { return result }
    let bytes = terminalBytes(read)
    guard !bytes.isEmpty else { return OutboundBudget.enforce(result) }
    let start = read.nextCursor - bytes.count
    let fitted = OutboundBudget.fitDataField(bytes: bytes) { prefix, useBase64 in
        terminalChunkResult(
            id: id,
            bytes: prefix,
            base64: useBase64,
            nextCursor: start + prefix.count,
            dropped: read.droppedBytes,
            eof: read.eof && prefix.count == bytes.count,
            running: read.running,
            exitCode: read.exitCode
        )
    }
    if fitted.consumed == 0 {
        _ = try TerminalControl.read(sessionID: id, cursor: start, maxBytes: 0, waitMS: 0)
        return .failure("result exceeds 256 KiB outbound cap")
    }
    if fitted.consumed == bytes.count {
        return terminalChunkResult(
            id: id,
            bytes: bytes,
            base64: fitted.base64,
            nextCursor: read.nextCursor,
            dropped: read.droppedBytes,
            eof: read.eof,
            running: read.running,
            exitCode: read.exitCode
        )
    }
    let again = try TerminalControl.read(sessionID: id, cursor: start, maxBytes: fitted.consumed, waitMS: 0)
    let againBytes = terminalBytes(again)
    let rebuilt = terminalChunkResult(
        id: id,
        bytes: againBytes,
        base64: fitted.base64 || again.text == nil,
        nextCursor: again.nextCursor,
        dropped: again.droppedBytes,
        eof: again.eof,
        running: again.running,
        exitCode: again.exitCode
    )
    if OutboundBudget.fits(rebuilt) { return rebuilt }
    let encoded = terminalChunkResult(
        id: id,
        bytes: againBytes,
        base64: true,
        nextCursor: again.nextCursor,
        dropped: again.droppedBytes,
        eof: again.eof,
        running: again.running,
        exitCode: again.exitCode
    )
    if OutboundBudget.fits(encoded) { return encoded }
    return .failure("result exceeds 256 KiB outbound cap")
}

private func terminalResult(id: String, read: TerminalReadInfo) -> CommandResult {
    var payload: [String: JSONValue] = [
        "session_id": .string(id),
        "next_cursor": .int(read.nextCursor),
        "dropped_bytes": .int(read.droppedBytes),
        "eof": .bool(read.eof),
        "running": .bool(read.running),
        "exit_code": read.exitCode.map { .int($0) } ?? .null,
    ]
    if let text = read.text {
        payload["data"] = .string(text)
    }
    if let base64 = read.base64 {
        payload["data_base64"] = .string(base64)
        payload["encoding"] = .string("base64")
    }
    return .success(payload)
}

private func terminalChunkResult(
    id: String,
    bytes: Data,
    base64: Bool,
    nextCursor: Int,
    dropped: Int,
    eof: Bool,
    running: Bool,
    exitCode: Int?
) -> CommandResult {
    var payload: [String: JSONValue] = [
        "session_id": .string(id),
        "next_cursor": .int(nextCursor),
        "dropped_bytes": .int(dropped),
        "eof": .bool(eof),
        "running": .bool(running),
        "exit_code": exitCode.map { .int($0) } ?? .null,
    ]
    if base64 {
        payload["data_base64"] = .string(bytes.base64EncodedString())
        payload["encoding"] = .string("base64")
    } else if let text = String(data: bytes, encoding: .utf8) {
        payload["data"] = .string(text)
    } else {
        payload["data_base64"] = .string(bytes.base64EncodedString())
        payload["encoding"] = .string("base64")
    }
    return .success(payload)
}

private func terminalBytes(_ read: TerminalReadInfo) -> Data {
    if let text = read.text { return Data(text.utf8) }
    if let encoded = read.base64, let data = Data(base64Encoded: encoded) { return data }
    return Data()
}

private func resizeTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let id = try requiredSessionID(params)
    guard params["cols"] != nil, params["rows"] != nil else {
        throw PlatformError.invalidParams("cols and rows are required")
    }
    let cols = try dimension(params, "cols", default: 0)
    let rows = try dimension(params, "rows", default: 0)
    try TerminalControl.resize(sessionID: id, cols: cols, rows: rows)
    return .success([
        "session_id": .string(id),
        "cols": .int(cols),
        "rows": .int(rows),
    ])
}

private func signalTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let id = try requiredSessionID(params)
    guard let name = try optionalString(params, "signal") else {
        throw PlatformError.invalidParams("signal is required")
    }
    guard let signal = terminalSignals[name] else {
        throw PlatformError.invalidParams("signal must be SIGINT, SIGTERM, SIGKILL, SIGHUP, SIGTSTP, or SIGCONT")
    }
    let group = try TerminalControl.signal(sessionID: id, signal: signal)
    return .success([
        "session_id": .string(id),
        "signal": .string(name),
        "pgid": .int(Int(group)),
    ])
}

private func closeTerminal(_ params: [String: JSONValue]) throws -> CommandResult {
    let id = try requiredSessionID(params)
    let closed = try TerminalControl.close(sessionID: id)
    return .success([
        "session_id": .string(closed.sessionID),
        "pid": .int(closed.pid),
        "signaled": .string(closed.signaled),
        "killed": .bool(closed.killed),
        "exit_code": closed.exitCode.map { .int($0) } ?? .null,
        "closed": .bool(true),
    ])
}

private func listTerminals() -> CommandResult {
    let sessions = TerminalControl.list().map { item -> JSONValue in
        .object([
            "session_id": .string(item.sessionID),
            "pid": .int(item.pid),
            "running": .bool(item.running),
            "exit_code": item.exitCode.map { .int($0) } ?? .null,
            "cols": .int(item.cols),
            "rows": .int(item.rows),
            "buffered_bytes": .int(item.bufferedBytes),
            "next_cursor": .int(item.nextCursor),
        ])
    }
    return .success(["sessions": .array(sessions)])
}

private func readFile(_ params: [String: JSONValue]) throws -> CommandResult {
    guard let path = try optionalString(params, "path") else {
        throw PlatformError.invalidParams("path is required")
    }
    let offset = try optionalInt(params, "offset") ?? 0
    guard offset >= 0 else {
        throw PlatformError.invalidParams("offset must be >= 0")
    }
    let limit = try readLimit(params)
    let read = try FileControl.read(path: path, offset: offset, limit: limit)
    let encoded = read.data.base64EncodedString()
    return .success([
        "path": .string(read.path),
        "size": .int(read.size),
        "total_size": .int(read.size),
        "offset": .int(read.offset),
        "next_offset": .int(read.nextOffset),
        "eof": .bool(read.eof),
        "bytes_read": .int(read.data.count),
        "data_b64": .string(encoded),
        "data_base64": .string(encoded),
        "sha256": .string(read.sha256),
    ])
}

private func writeFile(_ params: [String: JSONValue]) throws -> CommandResult {
    guard let path = try optionalString(params, "path") else {
        throw PlatformError.invalidParams("path is required")
    }
    let offset = try optionalInt(params, "offset") ?? 0
    guard offset >= 0 else {
        throw PlatformError.invalidParams("offset must be >= 0")
    }
    let data = try decodeChunk(params)
    let explicitFinal = try optionalBool(params, "final")
    let isFinal = explicitFinal ?? (offset == 0)
    let digest = try digestAlias(params)
    let createParents = try parentAlias(params)
    let overwrite = try optionalBool(params, "overwrite") ?? true
    let mode = try optionalMode(params, "mode")
    let wrote = try FileControl.write(
        path: path,
        data: data,
        offset: offset,
        isFinal: isFinal,
        sha256: digest,
        createParents: createParents,
        overwrite: overwrite,
        mode: mode
    )
    if wrote.complete {
        return .success([
            "path": .string(wrote.path),
            "size": .int(wrote.received),
            "sha256": .string(wrote.sha256 ?? ""),
            "complete": .bool(true),
        ])
    }
    return .success([
        "path": .string(wrote.path),
        "received": .int(wrote.received),
        "complete": .bool(false),
    ])
}

private let terminalSignals: [String: Int32] = [
    "SIGINT": SIGINT,
    "SIGTERM": SIGTERM,
    "SIGKILL": SIGKILL,
    "SIGHUP": SIGHUP,
    "SIGTSTP": SIGTSTP,
    "SIGCONT": SIGCONT,
]

private func resolveShell(_ params: [String: JSONValue]) throws -> String {
    let requested = try optionalString(params, "shell")
    let fallback = ProcessInfo.processInfo.environment["SHELL"]
    let shell = requested ?? ((fallback?.hasPrefix("/") == true) ? fallback! : nil) ?? "/bin/zsh"
    guard shell.hasPrefix("/"), !shell.contains("\0") else {
        throw PlatformError.invalidParams("shell must be an absolute path")
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: shell, isDirectory: &isDirectory), !isDirectory.boolValue else {
        throw PlatformError.notFound("shell")
    }
    guard FileManager.default.isExecutableFile(atPath: shell) else {
        throw PlatformError.failed("shell is not executable")
    }
    return shell
}

private func resolveCWD(_ params: [String: JSONValue]) throws -> String {
    let cwd = try optionalString(params, "cwd") ?? FileManager.default.homeDirectoryForCurrentUser.path
    guard !cwd.isEmpty, !cwd.contains("\0") else {
        throw PlatformError.invalidParams("cwd must be a directory path")
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw PlatformError.invalidParams("cwd is not a directory")
    }
    return cwd
}

private func requiredSessionID(_ params: [String: JSONValue]) throws -> String {
    guard let id = try optionalString(params, "session_id"), !id.isEmpty else {
        throw PlatformError.invalidParams("session_id is required")
    }
    return id
}

private func dimension(_ params: [String: JSONValue], _ key: String, default fallback: Int) throws -> Int {
    let value = try optionalInt(params, key) ?? fallback
    guard (1...1024).contains(value) else {
        throw PlatformError.invalidParams("\(key) must be from 1 to 1024")
    }
    return value
}

private func cappedBytes(_ params: [String: JSONValue], key: String, default fallback: Int, cap: Int) throws -> Int {
    guard let value = try optionalInt(params, key) else { return fallback }
    guard value > 0 else {
        throw PlatformError.invalidParams("\(key) must be positive")
    }
    return min(value, cap)
}

private func waitMilliseconds(_ params: [String: JSONValue]) throws -> Int {
    guard let value = try optionalInt(params, "wait_ms") else { return 0 }
    guard value >= 0 else {
        throw PlatformError.invalidParams("wait_ms must be >= 0")
    }
    return min(value, 5_000)
}

private func terminalInput(_ params: [String: JSONValue]) throws -> Data {
    let text = try optionalString(params, "data")
    let encoded = try optionalString(params, "data_base64")
    switch (text, encoded) {
    case (nil, nil):
        throw PlatformError.invalidParams("data or data_base64 is required")
    case let (text?, nil):
        let data = Data(text.utf8)
        guard data.count <= 1_048_576 else {
            throw PlatformError.invalidParams("data is larger than 1048576 bytes")
        }
        return data
    case let (nil, encoded?):
        let data = try decodeBase64(encoded)
        guard data.count <= 1_048_576 else {
            throw PlatformError.invalidParams("data is larger than 1048576 bytes")
        }
        return data
    default:
        throw PlatformError.invalidParams("data and data_base64 are mutually exclusive")
    }
}

private func readLimit(_ params: [String: JSONValue]) throws -> Int {
    let limit = try optionalPositiveInt(params, "limit")
    let maxBytes = try optionalPositiveInt(params, "max_bytes")
    let requested: Int
    switch (limit, maxBytes) {
    case let (limit?, maxBytes?):
        requested = min(limit, maxBytes)
    case let (limit?, nil):
        requested = limit
    case let (nil, maxBytes?):
        requested = maxBytes
    default:
        requested = 65_536
    }
    return min(requested, 65_536)
}

private func decodeChunk(_ params: [String: JSONValue]) throws -> Data {
    let primary = try optionalString(params, "data_b64")
    let alias = try optionalString(params, "data_base64")
    let encoded: String
    switch (primary, alias) {
    case (nil, nil):
        throw PlatformError.invalidParams("data_b64 is required")
    case let (primary?, alias?) where primary != alias:
        throw PlatformError.invalidParams("data_b64 and data_base64 do not match")
    case let (primary?, _):
        encoded = primary
    case let (_, alias?):
        encoded = alias
    }
    if encoded.count > 88_000 {
        throw PlatformError.invalidParams("chunk larger than 65536 bytes")
    }
    let data = try decodeBase64(encoded)
    guard data.count <= 65_536 else {
        throw PlatformError.invalidParams("chunk larger than 65536 bytes")
    }
    return data
}

private func decodeBase64(_ text: String) throws -> Data {
    if text.isEmpty { return Data() }
    let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
    guard text.count.isMultiple(of: 4), text.allSatisfy({ alphabet.contains($0) }) else {
        throw PlatformError.invalidParams("data_b64 is not valid base64")
    }
    guard let data = Data(base64Encoded: text) else {
        throw PlatformError.invalidParams("data_b64 is not valid base64")
    }
    return data
}

private func digestAlias(_ params: [String: JSONValue]) throws -> String? {
    let primary = try optionalString(params, "sha256")
    let alias = try optionalString(params, "expected_sha256")
    switch (primary, alias) {
    case let (primary?, alias?) where primary.lowercased() != alias.lowercased():
        throw PlatformError.invalidParams("sha256 and expected_sha256 do not match")
    case let (primary?, _):
        return primary
    case let (_, alias?):
        return alias
    default:
        return nil
    }
}

private func parentAlias(_ params: [String: JSONValue]) throws -> Bool {
    let parents = try optionalBool(params, "create_parents")
    let dirs = try optionalBool(params, "create_dirs")
    if let parents, let dirs, parents != dirs {
        throw PlatformError.invalidParams("create_parents and create_dirs do not match")
    }
    return parents ?? dirs ?? false
}

private func optionalMode(_ params: [String: JSONValue], _ key: String) throws -> Int? {
    guard let value = params[key] else { return nil }
    switch value {
    case .int(let mode):
        guard (0...0o777).contains(mode) else {
            throw PlatformError.invalidParams("mode must be a permission mask from 0 to 0777")
        }
        return mode
    case .string(let text):
        guard !text.isEmpty, text.allSatisfy({ ("0"..."7").contains($0) }), let mode = Int(text, radix: 8), (0...0o777).contains(mode) else {
            throw PlatformError.invalidParams("mode must be an octal permission string")
        }
        return mode
    default:
        throw PlatformError.invalidParams("mode must be an integer or an octal string")
    }
}

private func optionalStringArray(_ params: [String: JSONValue], _ key: String) throws -> [String]? {
    guard let value = params[key] else { return nil }
    guard let array = value.arrayValue else {
        throw PlatformError.invalidParams("\(key) must be an array of strings")
    }
    return try array.map { item in
        guard let string = item.string else {
            throw PlatformError.invalidParams("\(key) must be an array of strings")
        }
        return string
    }
}

private func optionalStringMap(_ params: [String: JSONValue], _ key: String) throws -> [String: String]? {
    guard let value = params[key] else { return nil }
    guard let object = value.object else {
        throw PlatformError.invalidParams("\(key) must be an object of strings")
    }
    var result: [String: String] = [:]
    for (name, item) in object {
        guard let string = item.string else {
            throw PlatformError.invalidParams("\(key) values must be strings")
        }
        result[name] = string
    }
    return result
}
