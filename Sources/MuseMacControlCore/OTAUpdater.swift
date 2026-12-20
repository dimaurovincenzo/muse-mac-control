import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import MuseProtocol

public struct SemVer: Comparable, Sendable, Equatable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]), major >= 0, String(major) == parts[0],
              let minor = Int(parts[1]), minor >= 0, String(minor) == parts[1],
              let patch = Int(parts[2]), patch >= 0, String(patch) == parts[2]
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct OTAReleaseInfo: Sendable, Equatable {
    public var version: SemVer
    public var tagName: String
    public var title: String
    public var releaseNotes: String
    public var htmlURL: URL
    public var assetName: String
    public var downloadURL: URL
    public var assetSizeBytes: Int64?
    public var expectedSHA256: String

    public init(
        version: SemVer,
        tagName: String,
        title: String,
        releaseNotes: String,
        htmlURL: URL,
        assetName: String,
        downloadURL: URL,
        assetSizeBytes: Int64?,
        expectedSHA256: String
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.assetName = assetName
        self.downloadURL = downloadURL
        self.assetSizeBytes = assetSizeBytes
        self.expectedSHA256 = expectedSHA256
    }
}

public enum OTAError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidJSON
    case invalidVersion
    case missingAsset
    case missingChecksum
    case invalidURL
    case httpStatus(Int)
    case checksumMismatch
    case unzipFailed
    case missingAppBundle
    case codesignFailed
    case installTargetNotWritable
    case helperFailed
    case downloadFailed

    public var description: String {
        switch self {
        case .invalidJSON: return "GitHub release JSON is invalid"
        case .invalidVersion: return "release version is invalid"
        case .missingAsset: return "macOS arm64 zip asset is missing"
        case .missingChecksum: return "release is missing a SHA-256 checksum"
        case .invalidURL: return "release URL is invalid"
        case .httpStatus(let code): return "GitHub returned HTTP \(code)"
        case .checksumMismatch: return "downloaded zip SHA-256 does not match the release"
        case .unzipFailed: return "could not unzip the update"
        case .missingAppBundle: return "unzipped archive does not contain MuseMacControl.app"
        case .codesignFailed: return "staged app failed codesign verification"
        case .installTargetNotWritable: return "install location is not writable"
        case .helperFailed: return "could not start the install helper"
        case .downloadFailed: return "download failed"
        }
    }
}

public enum OTAUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(OTAReleaseInfo)
    case downloading(OTAReleaseInfo, progress: Double)
    case verifying(OTAReleaseInfo)
    case installing(OTAReleaseInfo)
    case failed(String)
}

extension OTAUpdater {
    nonisolated public static func parseGitHubRelease(_ data: Data) throws -> OTAReleaseInfo {
        try OTAReleaseParser.parseGitHubRelease(data)
    }

    nonisolated public static func currentAppVersion() -> SemVer {
        OTAReleaseParser.currentAppVersion()
    }

    nonisolated public static func sha256Hex(of fileURL: URL) throws -> String {
        try OTAReleaseParser.sha256Hex(of: fileURL)
    }
}

enum OTAReleaseParser {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/dimaurovincenzo/muse-mac-control/releases/latest")!

    static func parseGitHubRelease(_ data: Data) throws -> OTAReleaseInfo {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OTAError.invalidJSON
        }
        guard let tagName = root["tag_name"] as? String, let version = SemVer(tagName) else {
            throw OTAError.invalidVersion
        }
        let title = (root["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tagName
        let notes = root["body"] as? String ?? ""
        guard let htmlText = root["html_url"] as? String, let htmlURL = URL(string: htmlText) else {
            throw OTAError.invalidURL
        }
        guard let assets = root["assets"] as? [[String: Any]], let asset = preferredAsset(in: assets) else {
            throw OTAError.missingAsset
        }
        guard let assetName = asset["name"] as? String,
              let downloadText = asset["browser_download_url"] as? String,
              let downloadURL = URL(string: downloadText)
        else {
            throw OTAError.missingAsset
        }
        let size: Int64?
        if let number = asset["size"] as? Int64 {
            size = number
        } else if let number = asset["size"] as? Int {
            size = Int64(number)
        } else if let number = asset["size"] as? NSNumber {
            size = number.int64Value
        } else {
            size = nil
        }
        let digest = asset["digest"] as? String
        guard let checksum = sha256(fromDigest: digest) ?? sha256(fromBody: notes) else {
            throw OTAError.missingChecksum
        }
        return OTAReleaseInfo(
            version: version,
            tagName: tagName,
            title: title,
            releaseNotes: notes,
            htmlURL: htmlURL,
            assetName: assetName,
            downloadURL: downloadURL,
            assetSizeBytes: size,
            expectedSHA256: checksum
        )
    }

    static func currentAppVersion() -> SemVer {
        if let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, let parsed = SemVer(raw) {
            return parsed
        }
        return SemVer(museProtocolVersion) ?? SemVer(major: 0, minor: 0, patch: 0)
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func preferredAsset(in assets: [[String: Any]]) -> [String: Any]? {
        let named = assets.filter { asset in
            guard let name = asset["name"] as? String else { return false }
            return name.hasPrefix("MuseMacControl-") && name.hasSuffix("-macos-arm64.zip")
        }
        if let match = named.first { return match }
        return assets.first { asset in
            guard let name = asset["name"] as? String else { return false }
            let lower = name.lowercased()
            return lower.hasSuffix(".zip") && lower.contains("arm64")
        }
    }

    static func sha256(fromDigest digest: String?) -> String? {
        guard var value = digest?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("sha256:") {
            value = String(value.dropFirst(7))
        }
        return normalizedSHA256(value)
    }

    static func sha256(fromBody body: String) -> String? {
        let labeled = try? NSRegularExpression(
            pattern: #"(?i)(?:sha-?256|checksum)[:\s`]*([a-f0-9]{64})"#
        )
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        if let match = labeled?.firstMatch(in: body, range: range),
           let hexRange = Range(match.range(at: 1), in: body) {
            return normalizedSHA256(String(body[hexRange]))
        }
        for line in body.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "`'\""))
            if let hex = normalizedSHA256(trimmed) { return hex }
        }
        return nil
    }

    static func normalizedSHA256(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.count == 64, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }
}

@MainActor
public final class OTAUpdater: ObservableObject {
    public static let shared = OTAUpdater()
    public static let autoCheckKey = "io.musemaccontrol.otaAutoCheck"
    public static let launchAgentLabel = "io.musemaccontrol.app"

    @Published public private(set) var state: OTAUpdateState = .idle
    @Published public var autoCheckEnabled: Bool {
        didSet { defaults.set(autoCheckEnabled, forKey: Self.autoCheckKey) }
    }
    @Published public private(set) var lastCheckedAt: Date?

    private let defaults: UserDefaults
    private var backgroundTask: Task<Void, Never>?
    private var busy = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.autoCheckKey) == nil {
            autoCheckEnabled = true
        } else {
            autoCheckEnabled = defaults.bool(forKey: Self.autoCheckKey)
        }
    }

    public func startBackgroundChecks() {
        guard backgroundTask == nil else { return }
        backgroundTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                guard let self else { return }
                if self.autoCheckEnabled {
                    await self.checkForUpdates(userInitiated: false)
                }
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    public func checkForUpdates(userInitiated: Bool) async {
        if busy { return }
        switch state {
        case .downloading, .verifying, .installing:
            return
        default:
            break
        }
        busy = true
        defer { busy = false }
        let previous = state
        state = .checking
        do {
            var request = URLRequest(url: OTAReleaseParser.latestReleaseURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue(Self.userAgent(), forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw OTAError.httpStatus(status) }
            let release = try OTAReleaseParser.parseGitHubRelease(data)
            lastCheckedAt = Date()
            if release.version > OTAReleaseParser.currentAppVersion() {
                state = .available(release)
            } else {
                state = .upToDate(checkedAt: lastCheckedAt ?? Date())
            }
        } catch {
            if userInitiated {
                state = .failed(Self.message(for: error))
            } else if case .available = previous {
                state = previous
            } else {
                state = .idle
            }
        }
    }

    public func downloadAndInstall(_ release: OTAReleaseInfo) async {
        if busy { return }
        busy = true
        defer { busy = false }
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("muse-ota-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            state = .downloading(release, progress: 0)
            let zipURL = workDir.appendingPathComponent(release.assetName)
            try await download(release, to: zipURL)
            state = .verifying(release)
            let digest = try await Task.detached(priority: .userInitiated) {
                try OTAReleaseParser.sha256Hex(of: zipURL)
            }.value
            guard digest.caseInsensitiveCompare(release.expectedSHA256) == .orderedSame else {
                throw OTAError.checksumMismatch
            }
            let staging = workDir.appendingPathComponent("staging", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try await Task.detached(priority: .userInitiated) {
                try Self.runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, staging.path])
            }.value
            guard let stagedApp = Self.findApp(in: staging) else { throw OTAError.missingAppBundle }
            _ = try? await Task.detached(priority: .userInitiated) {
                try Self.runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])
            }.value
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])
                }.value
            } catch {
                throw OTAError.codesignFailed
            }
            let target = try Self.installTarget()
            state = .installing(release)
            let helper = workDir.appendingPathComponent("install.sh")
            try Self.helperScript.write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
            try Self.spawnDetached([
                "/bin/sh",
                helper.path,
                String(ProcessInfo.processInfo.processIdentifier),
                target.path,
                stagedApp.path,
                workDir.path,
            ])
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            state = .failed(Self.message(for: error))
        }
    }

    public static func userAgent() -> String {
        "MuseMacControl/\(OTAReleaseParser.currentAppVersion()) (macOS)"
    }

    private func download(_ release: OTAReleaseInfo, to destination: URL) async throws {
        var request = URLRequest(url: release.downloadURL)
        request.setValue(Self.userAgent(), forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120
        let sink = OTADownloadSink(destination: destination) { [weak self] progress in
            Task { @MainActor in
                guard let self else { return }
                if case .downloading = self.state {
                    self.state = .downloading(release, progress: progress)
                }
            }
        }
        try await sink.download(request)
    }

    nonisolated private static func findApp(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("MuseMacControl.app")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == "MuseMacControl.app" { return url }
        }
        return nil
    }

    nonisolated private static func installTarget() throws -> URL {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            let parent = bundle.deletingLastPathComponent()
            if FileManager.default.isWritableFile(atPath: parent.path) {
                return bundle
            }
        }
        let applications = URL(fileURLWithPath: "/Applications/MuseMacControl.app")
        let parent = applications.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw OTAError.installTargetNotWritable
        }
        return applications
    }

    nonisolated private static func runTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw OTAError.helperFailed
        }
    }

    nonisolated private static func spawnDetached(_ arguments: [String]) throws {
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer {
            for pointer in argv { free(pointer) }
        }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)
        defer { posix_spawnattr_destroy(&attr) }
        let launched = argv.withUnsafeMutableBufferPointer { buffer in
            posix_spawn(&pid, arguments[0], nil, &attr, buffer.baseAddress, environ)
        }
        guard launched == 0 else { throw OTAError.helperFailed }
    }

    private static func message(for error: Error) -> String {
        if let ota = error as? OTAError { return ota.description }
        return error.localizedDescription
    }

    nonisolated private static let helperScript = """
    #!/bin/sh
    set -eu
    trap '' HUP
    PID="$1"
    TARGET="$2"
    STAGED="$3"
    WORKDIR="$4"
    BACKUP="${TARGET}.prev"
    i=0
    while [ "$i" -lt 15 ]; do
      if ! kill -0 "$PID" 2>/dev/null; then
        break
      fi
      i=$((i + 1))
      sleep 1
    done
    if [ -e "$TARGET" ]; then
      rm -rf "$BACKUP"
      mv "$TARGET" "$BACKUP"
    fi
    if mv "$STAGED" "$TARGET"; then
      rm -rf "$BACKUP"
      rm -rf "$WORKDIR"
    else
      if [ -e "$BACKUP" ]; then
        rm -rf "$TARGET"
        mv "$BACKUP" "$TARGET"
      fi
      exit 1
    fi
    LABEL="io.musemaccontrol.app"
    if /bin/launchctl print "gui/$(id -u)/${LABEL}" >/dev/null 2>&1; then
      /bin/launchctl kickstart -k "gui/$(id -u)/${LABEL}"
    else
      /usr/bin/open -a "$TARGET"
    fi
    """
}

private final class OTADownloadSink: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?

    init(destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func download(_ request: URLRequest) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: location, to: destination)
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                finish(.failure(OTAError.httpStatus(http.statusCode)))
                return
            }
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return }
        session?.finishTasksAndInvalidate()
        session = nil
        pending.resume(with: result)
    }
}
