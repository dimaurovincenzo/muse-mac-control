import CryptoKit
import Darwin
import Foundation

public struct FileReadOutcome: Sendable {
    public let path: String
    public let size: Int
    public let offset: Int
    public let nextOffset: Int
    public let eof: Bool
    public let data: Data
    public let sha256: String
}

public struct FileWriteOutcome: Sendable {
    public let path: String
    public let received: Int
    public let complete: Bool
    public let sha256: String?
}

enum FileLimits {
    static let maxChunkBytes = 65_536
}

public enum FileControl {
    public static func read(path: String, offset: Int, limit: Int) throws -> FileReadOutcome {
        let path = try requireAbsoluteFilePath(path)
        guard offset >= 0 else {
            throw PlatformError.invalidParams("offset must be >= 0")
        }
        guard limit > 0 else {
            throw PlatformError.invalidParams("limit must be positive")
        }
        let capped = min(limit, FileLimits.maxChunkBytes)
        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 {
            throw fileErrno(errno, missing: "file")
        }
        defer { _ = Darwin.close(fd) }
        var info = stat()
        if fstat(fd, &info) != 0 {
            throw fileErrno(errno, missing: "file")
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            throw PlatformError.failed("path is a directory")
        }
        guard info.st_size >= 0, info.st_size <= Int64(Int.max) else {
            throw PlatformError.failed("file is too large")
        }
        let size = Int(info.st_size)
        if lseek(fd, off_t(offset), SEEK_SET) < 0 {
            throw fileErrno(errno, missing: "file")
        }
        var data = Data()
        var remaining = capped
        var buffer = [UInt8](repeating: 0, count: min(remaining, 16 * 1024))
        while remaining > 0 {
            let asked = min(remaining, buffer.count)
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, asked)
            }
            if n > 0 {
                data.append(contentsOf: buffer.prefix(n))
                remaining -= n
                continue
            }
            if n == 0 { break }
            if errno == EINTR { continue }
            throw fileErrno(errno, missing: "file")
        }
        return FileReadOutcome(
            path: path,
            size: size,
            offset: offset,
            nextOffset: offset + data.count,
            eof: offset + data.count >= size,
            data: data,
            sha256: sha256Hex(data)
        )
    }

    public static func write(
        path: String,
        data: Data,
        offset: Int,
        isFinal: Bool,
        sha256: String?,
        createParents: Bool,
        overwrite: Bool,
        mode: Int?
    ) throws -> FileWriteOutcome {
        let path = try requireAbsoluteFilePath(path)
        guard offset >= 0 else {
            throw PlatformError.invalidParams("offset must be >= 0")
        }
        guard data.count <= FileLimits.maxChunkBytes else {
            throw PlatformError.invalidParams("chunk larger than \(FileLimits.maxChunkBytes) bytes")
        }
        if let mode, !(0...0o777).contains(mode) {
            throw PlatformError.invalidParams("mode must be a permission mask from 0 to 0777")
        }
        let partial = partialPath(for: path)
        let lock = PathLocks.shared.lock(for: path)
        lock.lock()
        defer { lock.unlock() }
        if offset == 0 && createParents {
            let parent = (path as NSString).deletingLastPathComponent
            if parent != "/" && !parent.isEmpty {
                do {
                    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                } catch {
                    throw PlatformError.failed("could not create parent directory")
                }
            }
        }
        let flags = offset == 0 ? (O_RDWR | O_CREAT | O_TRUNC) : O_RDWR
        let fd = Darwin.open(partial, flags, mode_t(mode ?? 0o644))
        if fd < 0 {
            if errno == ENOENT {
                throw PlatformError.failed("no write in progress; start at offset 0")
            }
            throw fileErrno(errno, missing: "file")
        }
        defer { _ = Darwin.close(fd) }
        if let mode, fchmod(fd, mode_t(mode)) != 0 {
            throw fileErrno(errno, missing: "file")
        }
        let end = lseek(fd, 0, SEEK_END)
        if end < 0 {
            throw fileErrno(errno, missing: "file")
        }
        guard Int(end) == offset else {
            throw PlatformError.invalidParams("expected offset \(end), got \(offset)")
        }
        do {
            try writeAll(fd, data)
        } catch {
            _ = ftruncate(fd, off_t(offset))
            throw error
        }
        let position = lseek(fd, 0, SEEK_CUR)
        if position < 0 {
            throw fileErrno(errno, missing: "file")
        }
        let written = Int(position)
        if !isFinal {
            return FileWriteOutcome(path: path, received: written, complete: false, sha256: nil)
        }
        let digest = try sha256File(fd)
        if let sha256, sha256.lowercased() != digest {
            _ = unlink(partial)
            throw PlatformError.failed("sha256 mismatch; write discarded")
        }
        if pathExists(path) && !overwrite {
            _ = unlink(partial)
            throw PlatformError.failed("file exists and overwrite is false")
        }
        if rename(partial, path) != 0 {
            throw fileErrno(errno, missing: "file")
        }
        return FileWriteOutcome(path: path, received: written, complete: true, sha256: digest)
    }
}

private final class PathLocks: @unchecked Sendable {
    static let shared = PathLocks()
    private let gate = NSLock()
    // ponytail: one lock per path is kept for the process lifetime.
    private var locks: [String: NSLock] = [:]

    func lock(for path: String) -> NSLock {
        gate.lock()
        defer { gate.unlock() }
        if let existing = locks[path] { return existing }
        let created = NSLock()
        locks[path] = created
        return created
    }
}

private func requireAbsoluteFilePath(_ path: String) throws -> String {
    guard path.hasPrefix("/"), !path.contains("\0") else {
        throw PlatformError.invalidParams("path must be an absolute path")
    }
    let name = (path as NSString).lastPathComponent
    guard !name.isEmpty, name != "/", name != ".", name != ".." else {
        throw PlatformError.invalidParams("path must be an absolute file path")
    }
    return path
}

private func partialPath(for path: String) -> String {
    let file = path as NSString
    let directory = file.deletingLastPathComponent as NSString
    return directory.appendingPathComponent(".\(file.lastPathComponent).musemaccontrol-partial")
}

private func pathExists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

private func writeAll(_ fd: Int32, _ data: Data) throws {
    var written = 0
    try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        while written < data.count {
            let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
            if n > 0 {
                written += n
                continue
            }
            if n < 0 && errno == EINTR { continue }
            throw fileErrno(errno, missing: "file")
        }
    }
}

private func sha256File(_ fd: Int32) throws -> String {
    if lseek(fd, 0, SEEK_SET) < 0 {
        throw fileErrno(errno, missing: "file")
    }
    var hasher = SHA256()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let n = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(fd, base, raw.count)
        }
        if n > 0 {
            hasher.update(data: Data(buffer.prefix(n)))
            continue
        }
        if n == 0 { break }
        if errno == EINTR { continue }
        throw fileErrno(errno, missing: "file")
    }
    return sha256Hex(hasher.finalize())
}

private func sha256Hex(_ data: Data) -> String {
    sha256Hex(SHA256.hash(data: data))
}

private func sha256Hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}

private func fileErrno(_ code: Int32, missing: String) -> PlatformError {
    switch code {
    case ENOENT:
        return .notFound(missing)
    case EACCES, EPERM:
        return .failed("permission denied")
    case EISDIR:
        return .failed("path is a directory")
    default:
        return .failed(String(cString: strerror(code)))
    }
}
