import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct Phase10Tests {
    @Test func batchRunsWaitListAndWindows() {
        let result = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("wait"), "delay_ms": .int(20)]),
                    .object(["command": .string("app.list")]),
                    .object(["command": .string("window.list")]),
                ]),
            ],
            timeoutMS: 15_000
        )
        #expect(result.ok, "\(result.error ?? "")")
        #expect(result.payload["steps_executed"] == .int(3))
        #expect(result.payload["steps_total"] == .int(3))
        #expect(result.payload["stopped_on_error"] == .bool(false))
        #expect((result.payload["total_ms"]?.int ?? -1) >= 20)
        let steps = result.payload["results"]?.arrayValue ?? []
        #expect(steps.count == 3)
        #expect(steps[0].object?["command"] == .string("wait"))
        #expect(steps[0].object?["ok"] == .bool(true))
        #expect(steps[1].object?["command"] == .string("app.list"))
        #expect(steps[1].object?["ok"] == .bool(true))
        #expect(steps[1].object?["payload"]?.object?["apps"] != nil)
        #expect(steps[2].object?["command"] == .string("window.list"))
        #expect(steps[2].object?["ok"] == .bool(true))
        #expect(CommandRegistry.capabilityCount == 22)
        #expect(CommandRegistry.specs()["action.batch"] != nil)
    }

    @Test func batchStopOnErrorTrueAndFalse() {
        let failing: JSONValue = .object([
            "command": .string("input.mouse"),
            "params": .object([:]),
        ])
        let steps: JSONValue = .array([
            .object(["command": .string("wait"), "delay_ms": .int(0)]),
            failing,
            .object(["command": .string("app.list")]),
        ])
        let stopped = CommandRegistry.run(
            command: "action.batch",
            params: ["steps": steps, "stop_on_error": .bool(true)],
            timeoutMS: 10_000
        )
        #expect(stopped.ok, "\(stopped.error ?? "")")
        #expect(stopped.payload["stopped_on_error"] == .bool(true))
        #expect(stopped.payload["steps_executed"] == .int(2))
        let stoppedResults = stopped.payload["results"]?.arrayValue ?? []
        #expect(stoppedResults.count == 2)
        #expect(stoppedResults[1].object?["ok"] == .bool(false))
        #expect(stoppedResults[1].object?["error"]?.string?.hasPrefix("invalid_params:") == true)

        let continued = CommandRegistry.run(
            command: "action.batch",
            params: ["steps": steps, "stop_on_error": .bool(false)],
            timeoutMS: 10_000
        )
        #expect(continued.ok, "\(continued.error ?? "")")
        #expect(continued.payload["stopped_on_error"] == .bool(false))
        #expect(continued.payload["steps_executed"] == .int(3))
        let continuedResults = continued.payload["results"]?.arrayValue ?? []
        #expect(continuedResults.count == 3)
        #expect(continuedResults[1].object?["ok"] == .bool(false))
        #expect(continuedResults[2].object?["ok"] == .bool(true))
    }

    @Test func batchKillSwitchInterruptsWait() {
        let box = BatchBox()
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            started.signal()
            box.result = CommandRegistry.run(
                command: "action.batch",
                params: [
                    "steps": .array([
                        .object(["command": .string("wait"), "delay_ms": .int(2_000)]),
                        .object(["command": .string("app.list")]),
                    ]),
                ],
                timeoutMS: 10_000
            )
            finished.signal()
        }
        thread.start()
        started.wait()
        Thread.sleep(forTimeInterval: 0.08)
        let interrupted = KillSwitch.shared.whileActive {
            finished.wait(timeout: .now() + 3)
        }
        #expect(interrupted == .success)
        #expect(box.result?.ok == false)
        #expect(box.result?.error == killSwitchError)
    }

    @Test func batchRejectsInvalidSteps() {
        let tooMany = (0..<31).map { _ in
            JSONValue.object(["command": .string("wait"), "delay_ms": .int(0)])
        }
        let over = CommandRegistry.run(
            command: "action.batch",
            params: ["steps": .array(tooMany)],
            timeoutMS: nil
        )
        #expect(over.ok == false)
        #expect(over.error?.hasPrefix("illegal_argument:") == true)

        let empty = CommandRegistry.run(
            command: "action.batch",
            params: ["steps": .array([])],
            timeoutMS: nil
        )
        #expect(empty.error?.hasPrefix("illegal_argument:") == true)

        let nested = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("action.batch"), "params": .object(["steps": .array([])])]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(nested.error == "illegal_argument: step 0 command action.batch is not allowed")

        let shell = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("app.list")]),
                    .object(["command": .string("system.run"), "params": .object(["command": .string("true")])]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(shell.error == "illegal_argument: step 1 command system.run is not allowed")

        let file = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("file.read"), "params": .object(["path": .string("/tmp/x")])]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(file.error == "illegal_argument: step 0 command file.read is not allowed")

        let terminal = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("terminal.list")]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(terminal.error == "illegal_argument: step 0 command terminal.list is not allowed")

        let longWait = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("wait"), "delay_ms": .int(5_001)]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(longWait.error?.contains("delay_ms") == true)
        #expect(longWait.error?.hasPrefix("illegal_argument:") == true)

        let totalWait = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("wait"), "delay_ms": .int(5_000)]),
                    .object(["command": .string("wait"), "delay_ms": .int(5_000)]),
                    .object(["command": .string("wait"), "delay_ms": .int(5_000)]),
                    .object(["command": .string("wait"), "delay_ms": .int(1)]),
                ]),
            ],
            timeoutMS: nil
        )
        #expect(totalWait.error == "illegal_argument: total wait exceeds 15000 ms")
    }

    @Test func batchFitStaysUnderOutboundCap() throws {
        let huge = String(repeating: "A", count: 300_000)
        let oversized = CommandResult.success([
            "steps_executed": .int(1),
            "steps_total": .int(1),
            "total_ms": .int(1),
            "stopped_on_error": .bool(false),
            "results": .array([
                .object([
                    "index": .int(0),
                    "command": .string("ui.tree"),
                    "ok": .bool(true),
                    "ms": .int(1),
                    "payload": .object(["blob": .string(huge)]),
                ]),
            ]),
            "screenshot": .object([
                "image_base64": .string(huge),
                "mime_type": .string("image/jpeg"),
            ]),
            "ui_tree": .object(["blob": .string(huge)]),
        ])
        #expect(OutboundBudget.linkResultSize(oversized) ?? 0 > MuseLimits.linkControlMaxOutboundBytes)
        let fitted = ActionBatch.fit(oversized)
        let size = OutboundBudget.linkResultSize(fitted) ?? Int.max
        #expect(size <= MuseLimits.linkControlMaxOutboundBytes)
        #expect(fitted.ok)

        let live = CommandRegistry.run(
            command: "action.batch",
            params: [
                "steps": .array([
                    .object(["command": .string("app.list")]),
                    .object(["command": .string("window.list")]),
                ]),
            ],
            timeoutMS: 10_000
        )
        #expect(live.ok)
        #expect((OutboundBudget.linkResultSize(live) ?? Int.max) <= MuseLimits.linkControlMaxOutboundBytes)
    }

    @Test func telemetryRecordsExecAndGap() {
        let telemetry = CommandTelemetry(capacity: 200)
        let firstStart = telemetry.begin()
        Thread.sleep(forTimeInterval: 0.02)
        let first = telemetry.finish(command: "device.health", ok: true, started: firstStart)
        #expect(first.execMS >= 15)
        #expect(first.sincePrevMS == 0)
        Thread.sleep(forTimeInterval: 0.03)
        let secondStart = telemetry.begin()
        let second = telemetry.finish(command: "app.list", ok: true, started: secondStart)
        #expect(second.sincePrevMS >= 20)
        #expect(second.command == "app.list")
        #expect(second.ok)
    }

    @Test func telemetryRingKeepsLast200() {
        let telemetry = CommandTelemetry(capacity: 200)
        for index in 0..<205 {
            let started = telemetry.begin()
            telemetry.finish(command: "cmd.\(index)", ok: index % 2 == 0, started: started)
        }
        let snapshot = telemetry.snapshot()
        #expect(snapshot.count == 200)
        #expect(telemetry.totalCommands() == 205)
        #expect(snapshot.first?.command == "cmd.5")
        #expect(snapshot.last?.command == "cmd.204")
        let summary = telemetry.summaryJSON()
        #expect(summary["total_commands"] == .int(205))
        #expect(summary["recent_count"] == .int(200))
        #expect(summary["last_commands"]?.arrayValue?.count == 10)
        #expect(summary["last_commands"]?.arrayValue?.last?.object?["command"] == .string("cmd.204"))
    }

    @Test func deviceHealthIncludesTelemetryAndRedactsSecrets() {
        let secret = "typed-secret-value-xyz"
        _ = CommandRegistry.run(
            command: "input.keyboard",
            params: ["text": .string(secret)],
            timeoutMS: nil
        )
        let health = CommandRegistry.run(command: "device.health", params: [:], timeoutMS: nil)
        #expect(health.ok)
        guard let telemetry = health.payload["telemetry"]?.object else {
            Issue.record("missing telemetry")
            return
        }
        #expect(telemetry["total_commands"] != nil)
        #expect(telemetry["recent_count"] != nil)
        #expect(telemetry["avg_exec_ms"] != nil)
        #expect(telemetry["avg_gap_ms"] != nil)
        #expect(telemetry["last_commands"]?.arrayValue != nil)
        let encoded = (try? JSONValue.object(health.payload).jsonText()) ?? ""
        #expect(encoded.contains(secret) == false)
        let snapshot = CommandTelemetry.shared.snapshot()
        #expect(snapshot.contains { $0.command == "input.keyboard" })
        let dumped = snapshot.map { "\($0.command) \($0.ok) \($0.execMS) \($0.sincePrevMS)" }.joined()
        #expect(dumped.contains(secret) == false)
        #expect(dumped.contains("type_text") == false)
        let line = "\(redactedCommandSummary(name: "input.keyboard", ok: false, secrets: [])) (exec=4ms, gap=1840ms)"
        #expect(line == "input.keyboard error (exec=4ms, gap=1840ms)")
        #expect(line.contains(secret) == false)
    }
}

private final class BatchBox: @unchecked Sendable {
    var result: CommandResult?
}
