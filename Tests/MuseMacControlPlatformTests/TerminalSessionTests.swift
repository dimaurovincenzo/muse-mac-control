import Darwin
import Foundation
import MuseProtocol
import Testing
@testable import MuseMacControlCore
@testable import MuseMacControlPlatform

@Suite(.serialized)
struct TerminalSessionTests {
    @Test func directShellMatchesBridgeEnvironment() throws {
        let command = #"test "$PWD" = "$HOME" && test "$(/usr/bin/id -u)" = "\#(getuid())" && printf '%s' "$PATH""#
        let once = CommandRegistry.run(command: "system.run", params: ["command": .string(command)], timeoutMS: 5000)
        #expect(once.payload["exit_code"] == .int(0))
        #expect(once.payload["stdout"] == .string(macCommandPath))

        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, command + " && echo")
        let path = readText(opened.id, timeout: 5) { text in
            normalizedLines(text).contains { $0.hasPrefix(macCommandPath) }
        }
        #expect(normalizedLines(path).contains { $0.hasPrefix(macCommandPath) })
    }

    @Test func shellStatePersistsAcrossWrites() throws {
        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, "cd /tmp && export FOO=bar")
        writeLine(opened.id, "pwd && echo $FOO")
        let output = readText(opened.id, timeout: 5) { text in
            let lines = normalizedLines(text)
            return (lines.contains("/tmp") || lines.contains("/private/tmp")) && lines.contains("bar")
        }
        let lines = normalizedLines(output)
        #expect(lines.contains("/tmp") || lines.contains("/private/tmp"), "\(snippet(output))")
        #expect(lines.contains("bar"), "\(snippet(output))")
    }

    @Test func resizeIsVisibleToStty() throws {
        let opened = try openShell()
        defer { closeSession(opened.id) }
        let resized = CommandRegistry.run(
            command: "terminal.resize",
            params: ["session_id": .string(opened.id), "cols": .int(100), "rows": .int(30)],
            timeoutMS: nil
        )
        #expect(resized.ok, "\(resized.error ?? "")")
        writeLine(opened.id, "/bin/stty size")
        let output = readText(opened.id, timeout: 5) { text in
            normalizedLines(text).contains("30 100")
        }
        #expect(normalizedLines(output).contains("30 100"), "\(snippet(output))")
    }

    @Test func sigintInterruptsSleepAndShellStaysUp() throws {
        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, "sleep 30")
        let child = try #require(waitForChild(opened.pid))
        #expect(processName(child).contains("sleep"))
        Thread.sleep(forTimeInterval: 0.05)
        let signaled = CommandRegistry.run(
            command: "terminal.signal",
            params: ["session_id": .string(opened.id), "signal": .string("SIGINT")],
            timeoutMS: nil
        )
        #expect(signaled.ok, "\(signaled.error ?? "")")
        #expect(waitUntilGone(child))
        #expect(kill(opened.pid, 0) == 0)
        writeLine(opened.id, "echo READY")
        let output = readText(opened.id, timeout: 4) { $0.contains("READY") }
        #expect(output.contains("READY"), "\(snippet(output))")
    }

    @Test func incrementalReadsStayUnderCapAndReconstructOutput() throws {
        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, "unsetopt PROMPT_CR PROMPT_SP MONITOR NOTIFY; PROMPT=''; RPROMPT=''; PS1=''; PS2=''; /bin/stty -echo")
        drain(opened.id)
        let primed = CommandRegistry.run(
            command: "terminal.read",
            params: ["session_id": .string(opened.id), "wait_ms": .int(0), "max_bytes": .int(96_000)],
            timeoutMS: nil
        )
        var cursor = try #require(primed.payload["next_cursor"]?.int)
        writeLine(opened.id, "/usr/bin/awk 'BEGIN{for(i=0;i<120000;i++) printf \"a\"; printf \"__END__\"}'")
        var blob = Data()
        var checkedCap = false
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            let maxBytes = checkedCap ? 4_096 : 200_000
            checkedCap = true
            let result = CommandRegistry.run(
                command: "terminal.read",
                params: [
                    "session_id": .string(opened.id),
                    "cursor": .int(cursor),
                    "max_bytes": .int(maxBytes),
                    "wait_ms": .int(300),
                ],
                timeoutMS: nil
            )
            #expect(result.ok, "\(result.error ?? "")")
            let bytes = payloadBytes(result.payload)
            #expect(bytes.count <= 96_000)
            let encoded = try JSONValue.object(result.jsonObject()).jsonData()
            #expect(encoded.count < 200_000)
            #expect(encoded.count < MuseLimits.linkControlMaxOutboundBytes)
            let next = try #require(result.payload["next_cursor"]?.int)
            #expect(result.payload["dropped_bytes"] == .int(0))
            #expect(next == cursor + bytes.count)
            blob.append(bytes)
            cursor = next
            if String(decoding: blob, as: UTF8.self).contains(String(repeating: "a", count: 120_000) + "__END__") {
                break
            }
        }
        let text = String(decoding: blob, as: UTF8.self)
        #expect(text.contains(String(repeating: "a", count: 120_000) + "__END__"), "\(snippet(text))")
    }

    @Test func droppedBytesWhenCursorIsOlderThanTheRing() throws {
        let previous = TerminalSessions.shared.ringCapacityForTesting()
        TerminalSessions.shared.setRingCapacityForTesting(4_096)
        defer { TerminalSessions.shared.setRingCapacityForTesting(previous) }
        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, "/usr/bin/awk 'BEGIN{for(i=0;i<30000;i++) printf \"a\"; printf \"__END__\"}'")
        var last = -1
        var stable = 0
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && stable < 3 {
            let produced = listField(opened.id, "next_cursor") ?? -1
            if produced == last && produced > 20_000 {
                stable += 1
            } else {
                stable = 0
            }
            last = produced
            Thread.sleep(forTimeInterval: 0.15)
        }
        let result = CommandRegistry.run(
            command: "terminal.read",
            params: [
                "session_id": .string(opened.id),
                "cursor": .int(0),
                "max_bytes": .int(96_000),
                "wait_ms": .int(0),
            ],
            timeoutMS: nil
        )
        #expect(result.ok, "\(result.error ?? "")")
        let bytes = payloadBytes(result.payload)
        let dropped = try #require(result.payload["dropped_bytes"]?.int)
        let next = try #require(result.payload["next_cursor"]?.int)
        #expect(dropped > 0)
        #expect(dropped + bytes.count == next)
        #expect(bytes.count <= 4_096)
        #expect(String(decoding: bytes, as: UTF8.self).contains("__END__"))
    }

    @Test func ringDropsBytesOlderThanItsCapacity() {
        var ring = TerminalRing(capacity: 8)
        ring.append(Array(0..<20))
        let first = ring.copy(from: 0, maxBytes: 100)
        #expect(ring.produced == 20)
        #expect(ring.buffered == 8)
        #expect(first.dropped == 12)
        #expect([UInt8](first.data) == Array(12..<20))
        #expect(first.next == 20)

        var wrapped = TerminalRing(capacity: 8)
        wrapped.append(Array(0..<5))
        wrapped.append(Array(5..<10))
        let second = wrapped.copy(from: 0, maxBytes: 100)
        #expect(second.dropped == 2)
        #expect([UInt8](second.data) == Array(2..<10))
        let middle = wrapped.copy(from: 5, maxBytes: 3)
        #expect(middle.dropped == 0)
        #expect([UInt8](middle.data) == [5, 6, 7])
        #expect(middle.next == 8)
    }

    @Test func closeHangsUpAnInteractiveShell() throws {
        let opened = try openShell()
        let closed = CommandRegistry.run(
            command: "terminal.close",
            params: ["session_id": .string(opened.id)],
            timeoutMS: nil
        )
        #expect(closed.ok, "\(closed.error ?? "")")
        #expect(closed.payload["closed"] == .bool(true))
        #expect(closed.payload["killed"] == .bool(false))
        #expect(closed.payload["signaled"] == .string("SIGHUP"))
        #expect(processGone(opened.pid))
    }

    @Test func closeReapsTheShellAndItsChild() throws {
        let opened = try openShell()
        writeLine(opened.id, "sleep 30")
        let child = try #require(waitForChild(opened.pid))
        let listed = CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil)
        #expect(listed.ok)
        let item = try #require(sessionObject(listed, opened.id))
        #expect(item["pid"] == .int(Int(opened.pid)))
        #expect(item["running"] == .bool(true))
        #expect(item["exit_code"] == .null)
        #expect(item["cols"] == .int(80))
        #expect(item["rows"] == .int(24))
        let closed = CommandRegistry.run(
            command: "terminal.close",
            params: ["session_id": .string(opened.id)],
            timeoutMS: nil
        )
        #expect(closed.ok, "\(closed.error ?? "")")
        #expect(closed.payload["closed"] == .bool(true))
        #expect(processGone(opened.pid))
        #expect(processGone(child))
        let after = CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil)
        #expect(sessionObject(after, opened.id) == nil)
    }

    @Test func exitedShellStaysListedUntilClose() throws {
        let opened = try openShell()
        defer { closeSession(opened.id) }
        writeLine(opened.id, "exit 4")
        let deadline = Date().addingTimeInterval(4)
        var exitCode: Int?
        while Date() < deadline {
            if let item = sessionObject(CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil), opened.id),
               item["running"] == .bool(false) {
                exitCode = item["exit_code"]?.int
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(exitCode == 4)
    }

    @Test func sessionLimitIsSixteen() throws {
        let existing = sessionCount()
        let room = TerminalTuning.maxSessions - existing
        #expect(room > 0)
        var ids: [String] = []
        defer {
            for id in ids { closeSession(id) }
        }
        for _ in 0..<room {
            ids.append(try openShell().id)
        }
        let extra = CommandRegistry.run(
            command: "terminal.open",
            params: [
                "shell": .string("/bin/zsh"),
                "args": .array([.string("-f")]),
            ],
            timeoutMS: nil
        )
        #expect(extra.ok == false)
        #expect(extra.error == "session_limit: at most 16 open sessions")
    }

    @Test func terminalRejectsBadParameters() {
        let badCols = CommandRegistry.run(
            command: "terminal.open",
            params: ["shell": .string("/bin/zsh"), "cols": .int(0)],
            timeoutMS: nil
        )
        #expect(badCols.error == "invalid_params: cols must be from 1 to 1024")
        let badSignal = CommandRegistry.run(
            command: "terminal.signal",
            params: ["session_id": .string("missing-session"), "signal": .string("SIGUSR1")],
            timeoutMS: nil
        )
        #expect(badSignal.error?.hasPrefix("invalid_params:") == true)
        let missingID = CommandRegistry.run(command: "terminal.read", params: [:], timeoutMS: nil)
        #expect(missingID.error == "invalid_params: session_id is required")
    }

    @Test func controlBytesStayInsideTheOutboundCapAndDoNotSkip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mmc-controls-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var payload = Data(count: 100_000)
        for index in payload.indices {
            payload[index] = index.isMultiple(of: 3) ? 0x1B : 0x00
        }
        let file = directory.appendingPathComponent("controls.bin")
        try payload.write(to: file)
        let opened = CommandRegistry.run(
            command: "terminal.open",
            params: [
                "shell": .string("/bin/sh"),
                "args": .array([.string("-c"), .string("stty raw -echo; cat \"$MMC_FILE\"")]),
                "env": .object(["MMC_FILE": .string(file.path)]),
                "cols": .int(80),
                "rows": .int(24),
            ],
            timeoutMS: nil
        )
        let id = try #require(opened.payload["session_id"]?.string)
        defer { closeSession(id) }
        #expect(opened.ok, "\(opened.error ?? "")")
        var cursor = 0
        var collected = Data()
        let deadline = Date().addingTimeInterval(8)
        while collected.count < payload.count && Date() < deadline {
            let result = CommandRegistry.run(
                command: "terminal.read",
                params: [
                    "session_id": .string(id),
                    "cursor": .int(cursor),
                    "max_bytes": .int(96_000),
                    "wait_ms": .int(400),
                ],
                timeoutMS: nil
            )
            #expect(result.ok, "\(result.error ?? "")")
            let bytes = payloadBytes(result.payload)
            let next = try #require(result.payload["next_cursor"]?.int)
            #expect(next == cursor + bytes.count)
            if !bytes.isEmpty {
                var message = result.jsonObject()
                message["method"] = .string("link.result")
                message["id"] = .string("00000000-0000-0000-0000-000000000001")
                let encoded = try JSONValue.object(message).jsonData()
                #expect(encoded.count <= MuseLimits.linkControlMaxOutboundBytes)
                #expect(encoded.count <= MuseLimits.outboundSafeBudget)
            }
            if bytes.count >= 90_000 {
                #expect(result.payload["data"] == nil)
                #expect(result.payload["encoding"] == .string("base64"))
            }
            collected.append(bytes)
            cursor = next
            if bytes.isEmpty && result.payload["eof"] == .bool(true) { break }
        }
        #expect(collected == payload)
    }
}

private func openShell() throws -> (id: String, pid: pid_t) {
    let result = CommandRegistry.run(
        command: "terminal.open",
        params: [
            "shell": .string("/bin/zsh"),
            "args": .array([.string("-f")]),
            "cols": .int(80),
            "rows": .int(24),
            "env": .object([
                "PS1": .string(""),
                "PROMPT": .string(""),
                "RPROMPT": .string(""),
            ]),
        ],
        timeoutMS: nil
    )
    #expect(result.ok, "\(result.error ?? "")")
    let id = try #require(result.payload["session_id"]?.string)
    let pid = try #require(result.payload["pid"]?.int)
    writeLine(id, "unsetopt zle promptcr promptsp; echo __UP__")
    let ready = readText(id, timeout: 5) { $0.contains("__UP__") }
    #expect(ready.contains("__UP__"), "\(snippet(ready))")
    return (id, pid_t(pid))
}

private func closeSession(_ id: String) {
    _ = CommandRegistry.run(
        command: "terminal.close",
        params: ["session_id": .string(id)],
        timeoutMS: nil
    )
}

private func writeLine(_ id: String, _ line: String) {
    let text = line + "\n"
    let result = CommandRegistry.run(
        command: "terminal.write",
        params: ["session_id": .string(id), "data": .string(text)],
        timeoutMS: nil
    )
    #expect(result.ok, "\(result.error ?? "")")
    #expect(result.payload["bytes_written"] == .int(text.utf8.count))
}

private func readText(_ id: String, timeout: TimeInterval, until predicate: (String) -> Bool) -> String {
    let deadline = Date().addingTimeInterval(timeout)
    var text = ""
    while Date() < deadline {
        let result = CommandRegistry.run(
            command: "terminal.read",
            params: ["session_id": .string(id), "wait_ms": .int(400), "max_bytes": .int(96_000)],
            timeoutMS: nil
        )
        if let chunk = result.payload["data"]?.string { text += chunk }
        if let encoded = result.payload["data_base64"]?.string, let data = Data(base64Encoded: encoded) {
            text += String(decoding: data, as: UTF8.self)
        }
        if predicate(text) || result.payload["eof"] == .bool(true) { break }
    }
    return text
}

private func drain(_ id: String) {
    for _ in 0..<8 {
        let result = CommandRegistry.run(
            command: "terminal.read",
            params: ["session_id": .string(id), "wait_ms": .int(100), "max_bytes": .int(96_000)],
            timeoutMS: nil
        )
        if payloadBytes(result.payload).isEmpty { return }
    }
}

private func payloadBytes(_ payload: [String: JSONValue]) -> Data {
    if let text = payload["data"]?.string {
        return Data(text.utf8)
    }
    if let encoded = payload["data_base64"]?.string, let data = Data(base64Encoded: encoded) {
        return data
    }
    return Data()
}

private func normalizedLines(_ text: String) -> [String] {
    // CRLF is one Character, so split on scalars or the separators stay inside the line.
    text.unicodeScalars.split { $0 == "\n" || $0 == "\r" }.map {
        String(String.UnicodeScalarView($0)).trimmingCharacters(in: .whitespaces)
    }
}

private func snippet(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
    if flat.count <= 300 { return flat }
    let head = flat.prefix(120)
    let tail = flat.suffix(120)
    return "\(head) … \(tail)"
}

private func sessionCount() -> Int {
    let listed = CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil)
    return listed.payload["sessions"]?.arrayValue?.count ?? 0
}

private func sessionObject(_ result: CommandResult, _ id: String) -> [String: JSONValue]? {
    guard case .array(let sessions) = result.payload["sessions"] else { return nil }
    for case .object(let item) in sessions where item["session_id"]?.string == id {
        return item
    }
    return nil
}

private func listField(_ id: String, _ key: String) -> Int? {
    let listed = CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil)
    return sessionObject(listed, id)?[key]?.int
}

private func waitForChild(_ parent: pid_t) -> pid_t? {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        if let child = childPIDs(parent).first { return child }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return nil
}

private func childPIDs(_ parent: pid_t) -> [pid_t] {
    // Same contract as the session manager: the return value is a pid count.
    var buffer = [pid_t](repeating: 0, count: 64)
    let written = buffer.withUnsafeMutableBytes { raw -> Int32 in
        guard let base = raw.baseAddress else { return -1 }
        return proc_listchildpids(parent, base, Int32(raw.count))
    }
    if written <= 0 { return [] }
    return Array(buffer.prefix(min(buffer.count, Int(written)))).filter { $0 > 0 }
}

private func processName(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 64)
    if proc_name(pid, &buffer, UInt32(buffer.count)) <= 0 { return "" }
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

private func waitUntilGone(_ pid: pid_t) -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        if processGone(pid) { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return processGone(pid)
}

private func processGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) != 0 && errno == ESRCH
}
