import Darwin
import Foundation
import MuseProtocol

// Keep the same search order as muse-desktop-bridge, even on a Finder launch.
let macCommandPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

private let defaultTimeoutMS = 120_000
private let maxTimeoutMS = 600_000

public func systemRun(params: [String: JSONValue], timeoutMS: Int?) -> CommandResult {
    guard let command = params["command"]?.string, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .failure("command is required")
    }
    let timeout = resolveTimeout(params: params["timeout_ms"]?.int, invoke: timeoutMS)
    if let requested = params["as_admin"] {
        guard let admin = requested.bool else { return .failure("invalid_params: as_admin must be boolean") }
        if admin {
            guard params.keys.allSatisfy({ ["command", "as_admin", "timeout_ms"].contains($0) }),
                  LocalAdminReview.canDisplay(command) else {
                return .failure("invalid_params: provide one visible command up to 160 bytes, without cwd or credentials")
            }
            return LocalAdminReview.shared.request(command, timeout: timeout)
        }
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let cwd = params["cwd"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? home
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
        return .failure("working directory is not available")
    }

    let started = DispatchTime.now().uptimeNanoseconds
    let user = NSUserName()
    let env = [
        "HOME=\(home)",
        "USER=\(user)",
        "LOGNAME=\(user)",
        "PATH=\(macCommandPath)",
        "LANG=C.UTF-8",
        "TMPDIR=\(FileManager.default.temporaryDirectory.path)",
    ]

    do {
        let finished = try spawnBash(command: command, cwd: cwd, environment: env, timeout: timeout)
        let stdout = clipCommandOutput(finished.stdout)
        let stderr = clipCommandOutput(finished.stderr)
        let duration = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
        return .success([
            "stdout": .string(stdout.text),
            "stderr": .string(stderr.text),
            "exit_code": .int(finished.exitCode),
            "timed_out": .bool(finished.timedOut),
            "truncated": .bool(stdout.truncated || stderr.truncated),
            "duration_ms": .int(duration),
        ])
    } catch {
        return .failure("could not start command: \(error.localizedDescription)")
    }
}

func clipCommandOutput(_ data: Data) -> (text: String, truncated: Bool) {
    let truncated = data.count > maxCommandOutputBytes
    let slice = truncated ? data.prefix(maxCommandOutputBytes) : data[...]
    return (String(decoding: slice, as: UTF8.self), truncated)
}

private func resolveTimeout(params: Int?, invoke: Int?) -> TimeInterval {
    let requested: Int
    if let params, params > 0 {
        requested = params
    } else if let invoke, invoke > 0 {
        requested = invoke
    } else {
        requested = defaultTimeoutMS
    }
    return TimeInterval(min(requested, maxTimeoutMS)) / 1000
}

private struct FinishedProcess {
    var stdout: Data
    var stderr: Data
    var exitCode: Int
    var timedOut: Bool
}

private func spawnBash(command: String, cwd: String, environment: [String], timeout: TimeInterval) throws -> FinishedProcess {
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    let outRead = stdoutPipe.fileHandleForReading.fileDescriptor
    let outWrite = stdoutPipe.fileHandleForWriting.fileDescriptor
    let errRead = stderrPipe.fileHandleForReading.fileDescriptor
    let errWrite = stderrPipe.fileHandleForWriting.fileDescriptor

    var actions: posix_spawn_file_actions_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else {
        throw SpawnError(errno)
    }
    defer { posix_spawn_file_actions_destroy(&actions) }

    var attr: posix_spawnattr_t?
    guard posix_spawnattr_init(&attr) == 0 else { throw SpawnError(errno) }
    defer { posix_spawnattr_destroy(&attr) }
    guard posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID)) == 0 else { throw SpawnError(errno) }

    // `_np` is declared on the macOS 14/15 SDK. The unsuffixed symbol is not,
    // and `#available` still type-checks both branches. Bind `_np` directly so
    // newer SDKs do not warn about the header deprecation.
    let chdirResult = cwd.withCString { spawnFileActionsAddChdir(&actions, $0) }
    guard chdirResult == 0 else { throw SpawnError(chdirResult) }
    guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 else {
        throw SpawnError(errno)
    }
    if outWrite != STDOUT_FILENO {
        guard posix_spawn_file_actions_adddup2(&actions, outWrite, STDOUT_FILENO) == 0 else { throw SpawnError(errno) }
    }
    if errWrite != STDERR_FILENO {
        guard posix_spawn_file_actions_adddup2(&actions, errWrite, STDERR_FILENO) == 0 else { throw SpawnError(errno) }
    }
    for fd in [outRead, outWrite, errRead, errWrite] where fd > STDERR_FILENO {
        guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { throw SpawnError(errno) }
    }

    var pid: pid_t = 0
    let spawnResult = withCStringArray(["/bin/bash", "-c", command]) { argv in
        withCStringArray(environment) { envp in
            posix_spawn(&pid, "/bin/bash", &actions, &attr, argv, envp)
        }
    }
    guard spawnResult == 0 else { throw SpawnError(spawnResult) }

    stdoutPipe.fileHandleForWriting.closeFile()
    stderrPipe.fileHandleForWriting.closeFile()

    let output = LockedCapture()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        output.stdout = readCapped(stdoutPipe.fileHandleForReading)
        group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        output.stderr = readCapped(stderrPipe.fileHandleForReading)
        group.leave()
    }

    let deadline = Date().addingTimeInterval(timeout)
    var status: Int32 = 0
    var timedOut = false
    while true {
        let waited = waitpid(pid, &status, WNOHANG)
        if waited == pid { break }
        if waited < 0 && errno != EINTR {
            break
        }
        if Date() >= deadline {
            timedOut = true
            killpg(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            break
        }
        usleep(20_000)
    }
    group.wait()
    return FinishedProcess(
        stdout: output.stdout,
        stderr: output.stderr,
        exitCode: exitCode(status),
        timedOut: timedOut
    )
}

private func exitCode(_ status: Int32) -> Int {
    let signal = status & 0x7F
    if signal == 0 {
        return Int((status >> 8) & 0xFF)
    }
    return -Int(signal)
}

func readCapped(_ handle: FileHandle) -> Data {
    let cap = maxCommandOutputBytes + 1
    var kept = Data()
    while kept.count <= maxCommandOutputBytes {
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: 65_536) ?? Data()
        } catch {
            break
        }
        if chunk.isEmpty { break }
        let room = cap - kept.count
        if chunk.count <= room {
            kept.append(chunk)
        } else {
            kept.append(chunk.prefix(room))
            // Drain the rest so the child is not stuck on a full pipe, but keep only the cap.
            while let extra = try? handle.read(upToCount: 65_536), !extra.isEmpty {}
            break
        }
    }
    return kept
}

private final class LockedCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storedStdout = Data()
    private var storedStderr = Data()

    var stdout: Data {
        get { lock.lock(); defer { lock.unlock() }; return storedStdout }
        set { lock.lock(); storedStdout = newValue; lock.unlock() }
    }

    var stderr: Data {
        get { lock.lock(); defer { lock.unlock() }; return storedStderr }
        set { lock.lock(); storedStderr = newValue; lock.unlock() }
    }
}

@_silgen_name("posix_spawn_file_actions_addchdir_np")
private func spawnFileActionsAddChdir(
    _ actions: UnsafeMutablePointer<posix_spawn_file_actions_t?>,
    _ path: UnsafePointer<CChar>
) -> Int32

private struct SpawnError: LocalizedError {
    var code: Int32
    init(_ code: Int32) { self.code = code }
    var errorDescription: String? { String(cString: strerror(code)) }
}

private func withCStringArray<R>(
    _ values: [String],
    _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
) -> R {
    let pointers = values.map { strdup($0) }
    var terminated = pointers
    terminated.append(nil)
    defer { pointers.forEach { free($0) } }
    return terminated.withUnsafeBufferPointer { buffer in
        body(buffer.baseAddress!)
    }
}
