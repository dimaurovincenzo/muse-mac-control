import Foundation
import Testing
@testable import MuseMacControlCore

struct Phase7Tests {
    @Test func localMachineNameIsNonEmptyWithin100ms() {
        let start = ContinuousClock.now
        let name = localMachineName()
        let elapsed = start.duration(to: .now)
        #expect(!name.isEmpty)
        #expect(elapsed < .milliseconds(100))
    }

    @Test func sourcesDoNotCallBlockingHostAPIs() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        var matches: [String] = []
        var sawSwift = false
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            Issue.record("Sources is missing")
            return
        }
        for case let url as URL in enumerator {
            guard url.pathExtension == "swift" else { continue }
            sawSwift = true
            let text = try String(contentsOf: url, encoding: .utf8)
            if !bannedHostAPILines(in: text).isEmpty {
                matches.append(url.path.replacingOccurrences(of: root.path + "/", with: ""))
            }
        }
        #expect(sawSwift)
        #expect(matches.isEmpty)
    }

    @Test func hostAPIGuardIgnoresInterfaceHostsAndComments() {
        let allowed = """
        let view = NSHostingView(rootView: Text(""))
        let controller = NSHostingController(rootView: Text(""))
        // processInfo.hostName Host.current( NSHost Host(
        /* Host.current( */
        let host = "local"
        """
        #expect(bannedHostAPILines(in: allowed).isEmpty)
        #expect(!bannedHostAPILines(in: "ProcessInfo.processInfo.hostName").isEmpty)
        #expect(!bannedHostAPILines(in: "Host.current().localizedName").isEmpty)
        #expect(!bannedHostAPILines(in: "let item = Host(name: \"x\")").isEmpty)
        #expect(!bannedHostAPILines(in: "NSHost.current()").isEmpty)
    }

    @Test func processShutdownRunsOnceAndBoundsTheWait() async {
        let gate = ShutdownGate()
        let logs = ShutdownLog()
        let hits = ShutdownHits()
        let start = ContinuousClock.now
        let code = await beginProcessShutdown(gate: gate, timeout: .milliseconds(40), log: { logs.add($0) }) {
            hits.increment()
            try? await Task.sleep(for: .seconds(30))
        }
        #expect(code == 0)
        #expect(hits.current() == 1)
        #expect(logs.text().contains("shutting down"))
        #expect(start.duration(to: .now) < .seconds(10))

        let again = await beginProcessShutdown(gate: gate, timeout: .seconds(2), log: { logs.add($0) }) {
            hits.increment()
        }
        #expect(again == nil)
        #expect(hits.current() == 1)
    }
}

private let bannedHostAPIPatterns = [
    "processInfo\\.hostName",
    "Host\\.current\\(",
    "\\bHost\\(",
    "\\bNSHost\\b",
]

private func bannedHostAPILines(in text: String) -> [String] {
    var hits: [String] = []
    var block = false
    for lineSub in text.split(separator: "\n", omittingEmptySubsequences: false) {
        var code = String(lineSub)
        if block {
            guard let end = code.range(of: "*/") else { continue }
            code = String(code[end.upperBound...])
            block = false
        }
        while let start = code.range(of: "/*") {
            let rest = code[start.upperBound...]
            if let end = rest.range(of: "*/") {
                code = String(code[..<start.lowerBound]) + String(rest[end.upperBound...])
            } else {
                code = String(code[..<start.lowerBound])
                block = true
                break
            }
        }
        if let marker = code.range(of: "//") {
            code = String(code[..<marker.lowerBound])
        }
        for pattern in bannedHostAPIPatterns {
            if code.range(of: pattern, options: .regularExpression) != nil {
                hits.append(pattern)
            }
        }
    }
    return hits
}

private final class ShutdownLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

private final class ShutdownHits: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
