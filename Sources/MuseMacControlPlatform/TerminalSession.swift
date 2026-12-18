import Darwin
import Foundation

enum TerminalTuning {
    static let maxSessions = 16
    static let ringBytes = 1_048_576
    static let maxReadBytes = 96_000
    static let defaultReadBytes = 65_536
    static let maxWaitMS = 5_000
    static let maxWriteBytes = 1_048_576
    static let closeGrace: TimeInterval = 0.5
    static let maxDimension = 1024
    // ponytail: fds at or above this are not closed in the child. Upgrade with closefrom(3).
    static let maxInheritedFD: rlim_t = 8192
    // ponytail: a shell that forks more than this many descendants can leave extras behind.
    static let maxDescendants = 256
}

struct TerminalRing {
    let capacity: Int
    private(set) var produced = 0
    private var storage: [UInt8]
    private var head = 0
    private var count = 0

    var buffered: Int { count }
    var oldest: Int { produced - count }

    init(capacity: Int) {
        let size = max(capacity, 1)
        self.capacity = size
        storage = [UInt8](repeating: 0, count: size)
    }

    mutating func append(_ bytes: [UInt8]) {
        let incoming = bytes.count
        guard incoming > 0 else { return }
        if incoming >= capacity {
            var index = 0
            for byte in bytes.suffix(capacity) {
                storage[index] = byte
                index += 1
            }
            head = 0
            count = capacity
            produced += incoming
            return
        }
        let overflow = count + incoming - capacity
        if overflow > 0 {
            head = (head + overflow) % capacity
            count -= overflow
        }
        var dest = (head + count) % capacity
        for byte in bytes {
            storage[dest] = byte
            dest += 1
            if dest == capacity { dest = 0 }
        }
        count += incoming
        produced += incoming
    }

    func copy(from cursor: Int, maxBytes: Int) -> (data: Data, next: Int, dropped: Int) {
        if cursor >= produced {
            return (Data(), cursor, 0)
        }
        var dropped = 0
        var start = cursor
        if start < oldest {
            dropped = oldest - start
            start = oldest
        }
        let available = produced - start
        let amount = min(max(maxBytes, 0), available)
        if amount == 0 {
            return (Data(), start, dropped)
        }
        let index = (head + (start - oldest)) % capacity
        var data = Data(count: amount)
        for offset in 0..<amount {
            data[offset] = storage[(index + offset) % capacity]
        }
        return (data, start + amount, dropped)
    }
}

private struct UTF8Split {
    var text: String?
    var base64: String?
    var consumed: Int
}

private func splitUTF8(_ data: Data, moreBuffered: Bool, eof: Bool) -> UTF8Split {
    if data.isEmpty {
        return UTF8Split(text: "", base64: nil, consumed: 0)
    }
    let bytes = [UInt8](data)
    var index = 0
    var validEnd = 0
    var invalid = false
    while index < bytes.count {
        let length = utf8SequenceLength(bytes[index])
        if length == 0 {
            invalid = true
            break
        }
        if index + length > bytes.count {
            if !moreBuffered && eof {
                invalid = true
            }
            break
        }
        if !utf8SequenceValid(bytes, at: index, length: length) {
            invalid = true
            break
        }
        index += length
        validEnd = index
    }
    if invalid {
        return UTF8Split(text: nil, base64: data.base64EncodedString(), consumed: data.count)
    }
    if validEnd == 0 {
        return UTF8Split(text: "", base64: nil, consumed: 0)
    }
    let text = String(decoding: data.prefix(validEnd), as: UTF8.self)
    return UTF8Split(text: text, base64: nil, consumed: validEnd)
}

private func utf8SequenceLength(_ byte: UInt8) -> Int {
    if byte & 0x80 == 0 { return 1 }
    if byte & 0xE0 == 0xC0 { return 2 }
    if byte & 0xF0 == 0xE0 { return 3 }
    if byte & 0xF8 == 0xF0 { return 4 }
    return 0
}

private func utf8SequenceValid(_ bytes: [UInt8], at index: Int, length: Int) -> Bool {
    if length == 1 { return true }
    let first = bytes[index]
    if length == 2, first < 0xC2 { return false }
    if length == 3 {
        let second = bytes[index + 1]
        if first == 0xE0, second < 0xA0 { return false }
        if first == 0xED, second >= 0xA0 { return false }
    }
    if length == 4 {
        let second = bytes[index + 1]
        if first == 0xF0, second < 0x90 { return false }
        if first > 0xF4 || (first == 0xF4 && second >= 0x90) { return false }
    }
    for offset in 1..<length where bytes[index + offset] & 0xC0 != 0x80 {
        return false
    }
    return true
}

public struct TerminalOpenInfo: Sendable {
    public let sessionID: String
    public let pid: Int
    public let shell: String
    public let cwd: String
    public let cols: Int
    public let rows: Int
}

public struct TerminalReadInfo: Sendable {
    public let text: String?
    public let base64: String?
    public let nextCursor: Int
    public let droppedBytes: Int
    public let eof: Bool
    public let running: Bool
    public let exitCode: Int?
}

public struct TerminalCloseInfo: Sendable {
    public let sessionID: String
    public let pid: Int
    public let signaled: String
    public let killed: Bool
    public let exitCode: Int?
}

public struct TerminalListItem: Sendable {
    public let sessionID: String
    public let pid: Int
    public let running: Bool
    public let exitCode: Int?
    public let cols: Int
    public let rows: Int
    public let bufferedBytes: Int
    public let nextCursor: Int
}

public enum TerminalControl {
    public static func open(
        shell: String,
        args: [String],
        cwd: String,
        environment: [String: String],
        cols: Int,
        rows: Int
    ) throws -> TerminalOpenInfo {
        try TerminalSessions.shared.open(
            shell: shell,
            args: args,
            cwd: cwd,
            environment: environment,
            cols: cols,
            rows: rows
        )
    }

    public static func write(sessionID: String, data: Data) throws -> Int {
        try TerminalSessions.shared.session(sessionID).write(data)
    }

    public static func read(sessionID: String, cursor: Int?, maxBytes: Int, waitMS: Int) throws -> TerminalReadInfo {
        try TerminalSessions.shared.session(sessionID).read(cursor: cursor, maxBytes: maxBytes, waitMS: waitMS)
    }

    public static func resize(sessionID: String, cols: Int, rows: Int) throws {
        try TerminalSessions.shared.session(sessionID).resize(cols: cols, rows: rows)
    }

    public static func signal(sessionID: String, signal: Int32) throws -> Int32 {
        try TerminalSessions.shared.session(sessionID).signalForeground(signal)
    }

    public static func close(sessionID: String) throws -> TerminalCloseInfo {
        try TerminalSessions.shared.close(sessionID)
    }

    public static func list() -> [TerminalListItem] {
        TerminalSessions.shared.list()
    }

    public static func closeAll() {
        TerminalSessions.shared.closeAll()
    }
}

final class TerminalSessions: @unchecked Sendable {
    static let shared = TerminalSessions()

    private let lock = NSLock()
    private var sessions: [String: TerminalSession] = [:]
    private var order: [String] = []
    private var ringCapacity = TerminalTuning.ringBytes

    private init() {
        atexit(museMacControlCloseTerminals)
    }

    func setRingCapacityForTesting(_ bytes: Int) {
        lock.lock()
        ringCapacity = max(bytes, 1)
        lock.unlock()
    }

    func ringCapacityForTesting() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return ringCapacity
    }

    func open(
        shell: String,
        args: [String],
        cwd: String,
        environment: [String: String],
        cols: Int,
        rows: Int
    ) throws -> TerminalOpenInfo {
        lock.lock()
        let full = sessions.count >= TerminalTuning.maxSessions
        let capacity = ringCapacity
        lock.unlock()
        if full {
            throw PlatformError.sessionLimit("at most \(TerminalTuning.maxSessions) open sessions")
        }
        let session = try TerminalSession.spawn(
            shell: shell,
            args: args,
            cwd: cwd,
            environment: environment,
            cols: cols,
            rows: rows,
            ringCapacity: capacity
        )
        lock.lock()
        if sessions.count >= TerminalTuning.maxSessions {
            lock.unlock()
            _ = session.terminate()
            throw PlatformError.sessionLimit("at most \(TerminalTuning.maxSessions) open sessions")
        }
        sessions[session.id] = session
        order.append(session.id)
        lock.unlock()
        return TerminalOpenInfo(
            sessionID: session.id,
            pid: Int(session.pid),
            shell: shell,
            cwd: cwd,
            cols: cols,
            rows: rows
        )
    }

    func session(_ id: String) throws -> TerminalSession {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[id] else {
            throw PlatformError.notFound("session")
        }
        return session
    }

    func close(_ id: String) throws -> TerminalCloseInfo {
        lock.lock()
        guard let session = sessions.removeValue(forKey: id) else {
            lock.unlock()
            throw PlatformError.notFound("session")
        }
        order.removeAll { $0 == id }
        lock.unlock()
        let info = session.terminate()
        return TerminalCloseInfo(
            sessionID: id,
            pid: Int(session.pid),
            signaled: info.signaled,
            killed: info.killed,
            exitCode: info.exitCode
        )
    }

    func list() -> [TerminalListItem] {
        lock.lock()
        let values = order.compactMap { sessions[$0] }
        lock.unlock()
        return values.map { $0.snapshot() }
    }

    func closeAll() {
        lock.lock()
        let values = order.compactMap { sessions[$0] }
        sessions.removeAll()
        order.removeAll()
        lock.unlock()
        for session in values {
            _ = session.terminate()
        }
    }
}

@_cdecl("museMacControlCloseTerminals")
private func museMacControlCloseTerminals() {
    TerminalSessions.shared.closeAll()
}

final class TerminalSession: NSObject, @unchecked Sendable {
    let id: String
    let pid: pid_t
    private var master: Int32
    private var cols: Int
    private var rows: Int
    private var ring: TerminalRing
    private var readCursor = 0
    private var exitCode: Int?
    private var readerEOF = false
    private var closed = false
    private let state = NSCondition()
    private let readerDone = DispatchSemaphore(value: 0)
    private var readerStarted = false

    private init(id: String, pid: pid_t, master: Int32, cols: Int, rows: Int, ringCapacity: Int) {
        self.id = id
        self.pid = pid
        self.master = master
        self.cols = cols
        self.rows = rows
        self.ring = TerminalRing(capacity: ringCapacity)
        super.init()
    }

    static func spawn(
        shell: String,
        args: [String],
        cwd: String,
        environment: [String: String],
        cols: Int,
        rows: Int,
        ringCapacity: Int
    ) throws -> TerminalSession {
        let envStrings = try environmentLines(environment)
        let pty = try allocatePTY(cols: cols, rows: rows)
        let pid: pid_t
        do {
            pid = try forkShell(shell: shell, args: args, cwd: cwd, environment: envStrings, master: pty.master, slave: pty.slave)
        } catch {
            _ = Darwin.close(pty.master)
            _ = Darwin.close(pty.slave)
            throw error
        }
        if Darwin.close(pty.slave) != 0 && errno != EBADF {
            let code = errno
            _ = Darwin.close(pty.master)
            _ = kill(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
            throw PlatformError.failed("close slave: \(posixText(code))")
        }
        let session = TerminalSession(
            id: UUID().uuidString.lowercased(),
            pid: pid,
            master: pty.master,
            cols: cols,
            rows: rows,
            ringCapacity: ringCapacity
        )
        session.startReader()
        return session
    }

    func write(_ data: Data) throws -> Int {
        guard !data.isEmpty else { return 0 }
        var written = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while written < data.count {
                let fd = currentMaster()
                if fd < 0 { throw PlatformError.failed("pty is closed") }
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                    continue
                }
                let code = errno
                if n < 0 && code == EINTR { continue }
                if n < 0 && (code == EAGAIN || code == EWOULDBLOCK) {
                    if !waitFor(fd, events: POLLOUT, timeoutMS: 1_000) {
                        throw PlatformError.failed("pty write timed out")
                    }
                    continue
                }
                throw PlatformError.failed("pty write: \(posixText(code))")
            }
        }
        return written
    }

    func read(cursor: Int?, maxBytes: Int, waitMS: Int) -> TerminalReadInfo {
        _ = reapIfExited()
        state.lock()
        let start = cursor ?? readCursor
        if waitMS > 0 {
            let deadline = Date().addingTimeInterval(TimeInterval(waitMS) / 1000)
            while ring.produced <= start && !readerEOF && Date() < deadline {
                _ = state.wait(until: deadline)
            }
        }
        let copied = ring.copy(from: start, maxBytes: maxBytes)
        let split = splitUTF8(copied.data, moreBuffered: copied.next < ring.produced, eof: readerEOF)
        let next = copied.next - (copied.data.count - split.consumed)
        readCursor = next
        let info = TerminalReadInfo(
            text: split.text,
            base64: split.base64,
            nextCursor: next,
            droppedBytes: copied.dropped,
            eof: readerEOF && next >= ring.produced,
            running: exitCode == nil,
            exitCode: exitCode
        )
        state.unlock()
        return info
    }

    func resize(cols: Int, rows: Int) throws {
        let fd = currentMaster()
        if fd < 0 { throw PlatformError.failed("pty is closed") }
        var size = winsize()
        size.ws_row = UInt16(rows)
        size.ws_col = UInt16(cols)
        size.ws_xpixel = 0
        size.ws_ypixel = 0
        let rc = withUnsafeMutablePointer(to: &size) {
            ioctl(fd, TIOCSWINSZ, UnsafeMutableRawPointer($0))
        }
        if rc != 0 {
            throw PlatformError.failed("resize: \(posixText(errno))")
        }
        state.lock()
        self.cols = cols
        self.rows = rows
        state.unlock()
        let group = foregroundGroup(fd)
        if group > 1 {
            _ = kill(-group, SIGWINCH)
        }
    }

    func signalForeground(_ signal: Int32) throws -> Int32 {
        state.lock()
        let running = exitCode == nil
        state.unlock()
        if !running { throw PlatformError.failed("session is not running") }
        let fd = currentMaster()
        if fd < 0 { throw PlatformError.failed("pty is closed") }
        let group = foregroundGroup(fd)
        if group <= 1 { throw PlatformError.failed("no foreground process group") }
        if kill(-group, signal) != 0 {
            throw PlatformError.failed("signal: \(posixText(errno))")
        }
        return group
    }

    func snapshot() -> TerminalListItem {
        _ = reapIfExited()
        state.lock()
        defer { state.unlock() }
        return TerminalListItem(
            sessionID: id,
            pid: Int(pid),
            running: exitCode == nil,
            exitCode: exitCode,
            cols: cols,
            rows: rows,
            bufferedBytes: ring.buffered,
            nextCursor: ring.produced
        )
    }

    struct StopInfo {
        var signaled: String
        var killed: Bool
        var exitCode: Int?
    }

    func terminate() -> StopInfo {
        var signaled = "none"
        var killed = false
        if reapIfExited() == nil {
            signalTree(SIGHUP)
            signaled = "SIGHUP"
            if !waitForExit(TerminalTuning.closeGrace) {
                signalTree(SIGTERM)
                signaled = "SIGTERM"
                if !waitForExit(TerminalTuning.closeGrace) {
                    signalTree(SIGKILL)
                    signaled = "SIGKILL"
                    killed = true
                    _ = waitForExit(TerminalTuning.closeGrace)
                }
            }
        }
        state.lock()
        closed = true
        state.broadcast()
        state.unlock()
        if readerStarted {
            _ = readerDone.wait(timeout: .now() + 2)
        }
        if let fd = takeMaster() {
            _ = Darwin.close(fd)
        }
        if exitCode == nil {
            var status: Int32 = 0
            while true {
                let result = waitpid(pid, &status, 0)
                if result == pid {
                    storeExit(decodeStatus(status))
                    break
                }
                if result < 0 && errno != EINTR { break }
            }
        }
        return StopInfo(signaled: signaled, killed: killed, exitCode: exitCode)
    }

    private func startReader() {
        readerStarted = true
        let thread = Thread(target: self, selector: #selector(readLoop), object: nil)
        thread.name = "pty-reader"
        thread.start()
    }

    @objc private func readLoop() {
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            state.lock()
            let stop = closed
            let fd = master
            state.unlock()
            if stop || fd < 0 { break }
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if n > 0 {
                state.lock()
                ring.append(Array(buffer.prefix(n)))
                state.broadcast()
                state.unlock()
                continue
            }
            let code = errno
            // macOS reports POLLHUP on a live PTY master, so that bit is not EOF.
            // A closed slave is EIO or a zero read. After the child has exited,
            // O_NONBLOCK reads can stay EAGAIN, so the loop also reaps.
            if n == 0 || (n < 0 && code == EIO) { break }
            if n < 0 && (code == EINTR || code == EAGAIN || code == EWOULDBLOCK) {
                var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&item, 1, 50)
                if (item.revents & Int16(POLLIN)) != 0 { continue }
                if reapIfExited() != nil { break }
                continue
            }
            break
        }
        _ = reapIfExited()
        state.lock()
        readerEOF = true
        state.broadcast()
        state.unlock()
        readerDone.signal()
    }

    private func currentMaster() -> Int32 {
        state.lock()
        defer { state.unlock() }
        return master
    }

    private func takeMaster() -> Int32? {
        state.lock()
        defer { state.unlock() }
        let fd = master
        master = -1
        return fd >= 0 ? fd : nil
    }

    private func foregroundGroup(_ fd: Int32) -> pid_t {
        let foreground = tcgetpgrp(fd)
        if foreground > 1 { return foreground }
        return pid
    }

    private func signalTree(_ sig: Int32) {
        let fd = currentMaster()
        var groups = Set<pid_t>([pid])
        if fd >= 0 {
            let foreground = tcgetpgrp(fd)
            if foreground > 1 { groups.insert(foreground) }
        }
        let selfPID = getpid()
        for group in groups where group > 1 && group != selfPID {
            _ = kill(-group, sig)
        }
        for child in descendantPIDs(of: pid) where child > 1 && child != selfPID {
            _ = kill(child, sig)
        }
    }

    private func waitForExit(_ timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if reapIfExited() != nil { return true }
            usleep(20_000)
        }
        return reapIfExited() != nil
    }

    @discardableResult
    private func reapIfExited() -> Int? {
        state.lock()
        defer { state.unlock() }
        if let exitCode { return exitCode }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            exitCode = decodeStatus(status)
            state.broadcast()
        }
        return exitCode
    }

    private func storeExit(_ code: Int) {
        state.lock()
        if exitCode == nil { exitCode = code }
        state.broadcast()
        state.unlock()
    }
}

private func allocatePTY(cols: Int, rows: Int) throws -> (master: Int32, slave: Int32) {
    let master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC)
    if master < 0 {
        throw PlatformError.failed("posix_openpt: \(posixText(errno))")
    }
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    if grantpt(master) != 0 || unlockpt(master) != 0 {
        let code = errno
        _ = Darwin.close(master)
        throw PlatformError.failed("grantpt: \(posixText(code))")
    }
    var name = [CChar](repeating: 0, count: 1024)
    let named = name.withUnsafeMutableBufferPointer { buf -> Int32 in
        ptsname_r(master, buf.baseAddress, buf.count)
    }
    if named != 0 {
        let code = named
        _ = Darwin.close(master)
        throw PlatformError.failed("ptsname: \(posixText(code))")
    }
    let slave = name.withUnsafeBufferPointer { buf -> Int32 in
        guard let base = buf.baseAddress else { return -1 }
        return Darwin.open(base, O_RDWR | O_NOCTTY | O_CLOEXEC)
    }
    if slave < 0 {
        let code = errno
        _ = Darwin.close(master)
        throw PlatformError.failed("open slave: \(posixText(code))")
    }
    _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
    let flags = fcntl(master, F_GETFL)
    if flags >= 0 {
        _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
    }
    var size = winsize()
    size.ws_row = UInt16(rows)
    size.ws_col = UInt16(cols)
    size.ws_xpixel = 0
    size.ws_ypixel = 0
    _ = withUnsafeMutablePointer(to: &size) {
        ioctl(master, TIOCSWINSZ, UnsafeMutableRawPointer($0))
    }
    return (master, slave)
}

private func forkShell(
    shell: String,
    args: [String],
    cwd: String,
    environment: [String],
    master: Int32,
    slave: Int32
) throws -> pid_t {
    guard let shellC = strdup(shell), let cwdC = strdup(cwd) else {
        throw PlatformError.failed("out of memory")
    }
    let argvValues = [shell] + args
    let argv = try cStringVector(argvValues)
    let envp = try cStringVector(environment)
    var limit = rlimit()
    let maxFD: Int32
    if getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur > 0, limit.rlim_cur <= TerminalTuning.maxInheritedFD {
        maxFD = Int32(limit.rlim_cur)
    } else {
        maxFD = Int32(TerminalTuning.maxInheritedFD)
    }
    let pid = startChild(shellC: shellC, cwdC: cwdC, argv: argv, envp: envp, master: master, slave: slave, maxFD: maxFD)
    free(shellC)
    free(cwdC)
    freeCStringVector(argv, count: argvValues.count)
    freeCStringVector(envp, count: environment.count)
    if pid < 0 {
        throw PlatformError.failed("fork: \(posixText(errno))")
    }
    return pid
}

@_silgen_name("fork")
private func museFork() -> Int32

private func startChild(
    shellC: UnsafeMutablePointer<CChar>,
    cwdC: UnsafeMutablePointer<CChar>,
    argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    envp: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    master: Int32,
    slave: Int32,
    maxFD: Int32
) -> pid_t {
    let pid = museFork()
    if pid == 0 {
        execChild(slave: slave, master: master, cwd: cwdC, shell: shellC, argv: argv, envp: envp, maxFD: maxFD)
    }
    return pid
}

private func execChild(
    slave: Int32,
    master: Int32,
    cwd: UnsafePointer<CChar>,
    shell: UnsafePointer<CChar>,
    argv: UnsafePointer<UnsafeMutablePointer<CChar>?>,
    envp: UnsafePointer<UnsafeMutablePointer<CChar>?>,
    maxFD: Int32
) -> Never {
    _ = setsid()
    _ = ioctl(slave, TIOCSCTTY, 0)
    _ = dup2(slave, STDIN_FILENO)
    _ = dup2(slave, STDOUT_FILENO)
    _ = dup2(slave, STDERR_FILENO)
    if slave > STDERR_FILENO { _ = Darwin.close(slave) }
    if master > STDERR_FILENO && master != slave { _ = Darwin.close(master) }
    var fd = STDERR_FILENO + 1
    while fd < maxFD {
        _ = Darwin.close(fd)
        fd += 1
    }
    resetChildSignals()
    if chdir(cwd) != 0 { _exit(127) }
    _ = execve(shell, argv, envp)
    _exit(127)
}

private func resetChildSignals() {
    let signals = [SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGTSTP, SIGTTIN, SIGTTOU, SIGCHLD, SIGWINCH, SIGPIPE]
    for sig in signals {
        _ = signal(sig, SIG_DFL)
    }
    var mask = sigset_t()
    sigfillset(&mask)
    _ = sigprocmask(SIG_UNBLOCK, &mask, nil)
}

private func environmentLines(_ overrides: [String: String]) throws -> [String] {
    var env = ProcessInfo.processInfo.environment
    env["TERM"] = "xterm-256color"
    if (env["LANG"] ?? "").isEmpty { env["LANG"] = "en_US.UTF-8" }
    if (env["PATH"] ?? "").isEmpty { env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
    for (key, value) in overrides {
        guard !key.isEmpty, !key.contains("="), !key.contains("\0"), !value.contains("\0") else {
            throw PlatformError.invalidParams("env keys and values must not contain NUL, and keys must not contain '='")
        }
        env[key] = value
    }
    return env.compactMap { key, value in
        guard !key.isEmpty, !key.contains("="), !key.contains("\0"), !value.contains("\0") else { return nil }
        return "\(key)=\(value)"
    }
}

private func cStringVector(_ values: [String]) throws -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
    let vector = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: values.count + 1)
    for index in 0..<values.count {
        guard let copy = strdup(values[index]) else {
            for done in 0..<index { free(vector[done]) }
            vector.deallocate()
            throw PlatformError.failed("out of memory")
        }
        vector[index] = copy
    }
    vector[values.count] = nil
    return vector
}

private func freeCStringVector(_ vector: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, count: Int) {
    for index in 0..<count {
        free(vector[index])
    }
    vector.deallocate()
}

private func descendantPIDs(of root: pid_t) -> [pid_t] {
    var result: [pid_t] = []
    var queue = [root]
    var seen: Set<pid_t> = [root]
    while !queue.isEmpty && result.count < TerminalTuning.maxDescendants {
        let parent = queue.removeFirst()
        for child in directChildren(parent) where !seen.contains(child) {
            seen.insert(child)
            result.append(child)
            queue.append(child)
            if result.count >= TerminalTuning.maxDescendants { break }
        }
    }
    return result
}

private func directChildren(_ parent: pid_t) -> [pid_t] {
    // proc_listchildpids returns a pid count. A NULL buffer does not report that
    // count, so the buffer is a fixed cap. ponytail: 64 direct children; the walk
    // already stops at TerminalTuning.maxDescendants.
    var buffer = [pid_t](repeating: 0, count: 64)
    let written = buffer.withUnsafeMutableBytes { raw -> Int32 in
        guard let base = raw.baseAddress else { return -1 }
        return proc_listchildpids(parent, base, Int32(raw.count))
    }
    if written <= 0 { return [] }
    return Array(buffer.prefix(min(buffer.count, Int(written)))).filter { $0 > 0 }
}

private func waitFor(_ fd: Int32, events: Int32, timeoutMS: Int32) -> Bool {
    var item = pollfd(fd: fd, events: Int16(events), revents: 0)
    let result = poll(&item, 1, timeoutMS)
    return result > 0
}

private func decodeStatus(_ status: Int32) -> Int {
    if status & 0x7F == 0 {
        return Int((status >> 8) & 0xFF)
    }
    return 128 + Int(status & 0x7F)
}

private func posixText(_ code: Int32) -> String {
    String(cString: strerror(code))
}
