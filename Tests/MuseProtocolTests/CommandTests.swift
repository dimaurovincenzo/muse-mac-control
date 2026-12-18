import Foundation
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct CommandTests {
    @Test func systemRunCapturesStreamsAndExitCode() {
        let result = systemRun(
            params: ["command": .string("printf out; printf err >&2; exit 3")],
            timeoutMS: 5_000
        )
        #expect(result.ok)
        #expect(result.payload["stdout"] == .string("out"))
        #expect(result.payload["stderr"] == .string("err"))
        #expect(result.payload["exit_code"] == .int(3))
        #expect(result.payload["timed_out"] == .bool(false))
        #expect(result.payload["truncated"] == .bool(false))
    }

    @Test func systemRunTimeout() {
        let result = systemRun(
            params: ["command": .string("sleep 5"), "timeout_ms": .int(250)],
            timeoutMS: nil
        )
        #expect(result.ok, "\(result)")
        #expect(result.payload["timed_out"] == .bool(true))
        let duration = result.payload["duration_ms"]?.int ?? 10_000
        #expect(duration < 3_000)
    }

    @Test func systemRunClipsEachStreamTo96KiB() {
        let result = systemRun(
            params: ["command": .string("awk 'BEGIN{for(i=0;i<100000;i++) printf \"a\"}'")],
            timeoutMS: 5_000
        )
        #expect(result.ok, "\(result.error ?? "")")
        let stdout = result.payload["stdout"]?.string ?? ""
        #expect(stdout.count == maxCommandOutputBytes)
        #expect(stdout.allSatisfy { $0 == "a" })
        #expect(result.payload["truncated"] == .bool(true))
    }

    @Test func systemRunRejectsEmptyCommand() {
        let result = systemRun(params: [:], timeoutMS: nil)
        #expect(!result.ok)
        #expect(result.error == "command is required")
    }

    @Test func deviceHealthReportsLiveMacMetrics() {
        let health = deviceHealth()
        #expect(health["version"] == .string(museMacControlVersion))
        #expect(!(health["hostname"]?.string?.isEmpty ?? true))
        #expect((health["uptime_s"]?.int ?? 0) > 0)
        guard case .array(let load) = health["load"] else {
            Issue.record("missing load")
            return
        }
        #expect(load.count == 3)
        for sample in load {
            guard case .double(let value) = sample else {
                Issue.record("load is not a number")
                return
            }
            #expect(value >= 0)
        }
        guard case .object(let memory) = health["memory_mb"] else {
            Issue.record("missing memory")
            return
        }
        #expect((memory["total"]?.int ?? 0) > 0)
        #expect((memory["available"]?.int ?? -1) >= 0)
        guard case .object(let disk) = health["disk_gb"] else {
            Issue.record("missing disk")
            return
        }
        guard case .double(let diskTotal) = disk["total"] else {
            Issue.record("missing disk total")
            return
        }
        #expect(diskTotal > 0)
        guard case .object(let cpu) = health["cpu"] else {
            Issue.record("missing cpu")
            return
        }
        let ticks = (cpu["user"]?.int ?? 0) + (cpu["system"]?.int ?? 0) + (cpu["idle"]?.int ?? 0)
        #expect(ticks > 0)
        #expect(!hardwareModel().isEmpty)
    }

    @Test func registryAdvertisesCommands() {
        let specs = CommandRegistry.specs()
        #expect(specs["system.run"] != nil)
        #expect(specs["device.health"] != nil)
        let device = macDeviceDescription(nodeID: "mac-test", displayName: "Test Mac")
        #expect(device.platform == "macos")
        #expect(device.deviceFamily == "mac")
        #expect(device.commandsV2["system.run"] == specs["system.run"])
        let health = CommandRegistry.run(command: "device.health", params: [:], timeoutMS: nil)
        #expect(health.ok)
        #expect(CommandRegistry.run(command: "nope", params: [:], timeoutMS: nil).ok == false)
    }
}
