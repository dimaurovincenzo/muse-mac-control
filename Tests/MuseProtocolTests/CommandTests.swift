import Foundation
import MuseMacControlPlatform
import Testing
@testable import MuseMacControlCore
@testable import MuseProtocol

struct CommandTests {
    @Test func adminRequestsFailClosedWithoutLocalGUI() {
        let request: [String: JSONValue] = ["command": .string("/usr/bin/id -u"), "as_admin": .bool(true)]
        let result = CommandRegistry.run(command: "system.run", params: request, timeoutMS: 1000)
        #expect(!result.ok)
        #expect(result.error?.hasPrefix("admin_unavailable") == true)
        #expect(result.payload.isEmpty)
        let malformed = request.merging(["as_admin": .string("yes")]) { _, new in new }
        #expect(!systemRun(params: malformed, timeoutMS: 1000).ok)
        #expect(!systemRun(params: request.merging(["cwd": .string("/")]) { _, new in new }, timeoutMS: nil).ok)
        let paused = KillSwitch.shared.whileActive {
            CommandRegistry.run(command: "system.run", params: request, timeoutMS: nil)
        }
        #expect(paused.error == killSwitchError)
        #expect(CommandRegistry.specs()["system.run"]?.object?["optional"]?.object?["as_admin"] != nil)
    }

    @Test func adminReviewShowsOneLiteralCommand() {
        #expect(LocalAdminReview.canDisplay("/usr/bin/id -u"))
        for invalid in ["", " ", "id\nwhoami", "id\r", "id\0", "id\u{202e}", String(repeating: "x", count: 161)] {
            #expect(!LocalAdminReview.canDisplay(invalid))
        }
        let script = LocalAdminReview.reviewScript(#"echo "a\b""#)
        #expect(script.hasPrefix(#"set proposal to "echo \"a\\b\"""#))
        #expect(script.contains("default button 1 cancel button 1"))
        #expect(script.contains("with administrator privileges"))
        #expect(!script.contains("with password"))
    }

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

    @Test func registryAdvertisesPhase2Commands() {
        let names = [
            "screen.capture", "input.mouse", "input.keyboard",
            "window.list", "app.list", "app.launch", "app.activate",
        ]
        let specs = CommandRegistry.specs()
        for name in names {
            #expect(specs[name] != nil)
        }
        let device = macDeviceDescription(nodeID: "mac-test", displayName: "Test Mac")
        for name in names {
            #expect(device.commandsV2[name] == specs[name])
        }
        let unknown = CommandRegistry.run(command: "nope", params: [:], timeoutMS: nil)
        #expect(unknown.ok == false)
        #expect(unknown.error == "unsupported command: nope")
    }

    @Test func registryAdvertisesPhase4Commands() {
        let names = [
            "terminal.open", "terminal.write", "terminal.read", "terminal.resize",
            "terminal.signal", "terminal.close", "terminal.list",
            "file.read", "file.write",
        ]
        let specs = CommandRegistry.specs()
        let device = macDeviceDescription(nodeID: "mac-test", displayName: "Test Mac")
        for name in names {
            #expect(specs[name] != nil)
            #expect(device.commandsV2[name] == specs[name])
        }
        #expect(specs["system.run"] != nil)
        #expect(specs["device.health"] != nil)
        #expect(specs["ui.tree"] != nil)
        #expect(specs["ui.action"] != nil)
        let unknown = CommandRegistry.run(command: "nope", params: [:], timeoutMS: nil)
        #expect(unknown.error == "unsupported command: nope")
        let relative = CommandRegistry.run(
            command: "file.read",
            params: ["path": .string("relative")],
            timeoutMS: nil
        )
        #expect(relative.error == "invalid_params: path must be an absolute path")
        let listed = CommandRegistry.run(command: "terminal.list", params: [:], timeoutMS: nil)
        #expect(listed.ok)
        #expect(listed.payload["sessions"]?.arrayValue != nil)
        let missing = CommandRegistry.run(
            command: "terminal.write",
            params: ["session_id": .string("missing-session"), "data": .string("x")],
            timeoutMS: nil
        )
        #expect(missing.error == "not_found: session")
    }

    @Test func phase2CommandsRejectInvalidParamsWithoutSideEffects() throws {
        let badFormat = CommandRegistry.run(
            command: "screen.capture",
            params: ["format": .string("bmp")],
            timeoutMS: 5_000
        )
        #expect(badFormat.error == "unsupported_format: bmp")

        let badCrop = CommandRegistry.run(
            command: "screen.capture",
            params: ["crop": .object(["x": .int(0), "y": .int(0), "width": .int(0), "height": .int(10)])],
            timeoutMS: 5_000
        )
        #expect(badCrop.ok == false)
        #expect(badCrop.error?.hasPrefix("invalid_params:") == true)

        let badMouse = CommandRegistry.run(
            command: "input.mouse",
            params: ["action": .string("explode")],
            timeoutMS: nil
        )
        #expect(badMouse.error == "invalid_params: unknown action explode")

        let badKeys = CommandRegistry.run(
            command: "input.keyboard",
            params: ["action": .string("shortcut"), "key": .string("c")],
            timeoutMS: nil
        )
        #expect(badKeys.error == "invalid_params: modifiers is required")

        let missingLaunch = CommandRegistry.run(command: "app.launch", params: [:], timeoutMS: 5_000)
        #expect(missingLaunch.error == "invalid_params: bundle_id, app_name, or path is required")

        let missingApp = CommandRegistry.run(
            command: "app.launch",
            params: ["bundle_id": .string("com.example.not-installed")],
            timeoutMS: 5_000
        )
        #expect(missingApp.error == "not_found: application")

        let missingActivate = CommandRegistry.run(
            command: "app.activate",
            params: ["pid": .int(-1)],
            timeoutMS: 5_000
        )
        #expect(missingActivate.ok == false)
        #expect(missingActivate.error == "not_found: application" || missingActivate.error?.hasPrefix("invalid_params:") == true)

        let request = try parseMouseRequest([
            "action": .string("move"),
            "x": .int(10),
            "y": .int(4),
            "from_image": .object([
                "image_width": .int(100),
                "image_height": .int(50),
                "logical_bounds": .object([
                    "x": .int(-200),
                    "y": .int(0),
                    "width": .int(200),
                    "height": .int(100),
                ]),
            ]),
        ])
        let plan = try MouseInput.plan(request)
        #expect(abs((plan.first?.position?.x ?? 0) - -180) < 0.001)
        #expect(abs((plan.first?.position?.y ?? 0) - 8) < 0.001)
    }

    @Test func listsSucceedFromBackgroundThread() async {
        let outcome = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let onMain = Thread.isMainThread
                let apps = CommandRegistry.run(command: "app.list", params: [:], timeoutMS: 10_000)
                let windows = CommandRegistry.run(command: "window.list", params: [:], timeoutMS: 10_000)
                continuation.resume(returning: (onMain, apps, windows))
            }
        }
        #expect(outcome.0 == false)
        #expect(outcome.1.ok, "\(outcome.1.error ?? "")")
        #expect(outcome.2.ok, "\(outcome.2.error ?? "")")
    }

    @Test func parallelMainThreadCommandsDoNotStarveTheCooperativePool() async {
        let count = max(ProcessInfo.processInfo.activeProcessorCount, 4)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<count {
                group.addTask {
                    let apps = CommandRegistry.run(command: "app.list", params: [:], timeoutMS: 10_000)
                    if !apps.ok { return apps.error ?? "app.list failed" }
                    let windows = CommandRegistry.run(command: "window.list", params: [:], timeoutMS: 10_000)
                    if !windows.ok { return windows.error ?? "window.list failed" }
                    return nil
                }
            }
            for await error in group {
                #expect(error == nil, "\(error ?? "")")
            }
        }
    }

    @Test func liveListsAndScreenCapturePermission() {
        let windows = CommandRegistry.run(command: "window.list", params: [:], timeoutMS: 10_000)
        #expect(windows.ok)
        guard case .array(let windowValues) = windows.payload["windows"] else {
            Issue.record("windows payload missing")
            return
        }
        #expect(!windowValues.isEmpty)
        if case .object(let window) = windowValues[0] {
            #expect(window["window_id"]?.int != nil)
            #expect(window["pid"]?.int != nil)
            #expect(window["app_name"]?.string != nil)
            #expect(window["bundle_id"]?.string != nil)
            #expect(window["title"]?.string != nil)
            #expect(window["bounds"]?.object?["width"] != nil)
            #expect(window["layer"]?.int != nil)
            #expect(window["is_on_screen"]?.bool != nil)
        } else {
            Issue.record("window is not an object")
        }
        let filtered = CommandRegistry.run(
            command: "window.list",
            params: ["app_name": .string("missing-application-name-xyz")],
            timeoutMS: 10_000
        )
        #expect(filtered.payload["windows"] == .array([]))

        let apps = CommandRegistry.run(command: "app.list", params: [:], timeoutMS: 10_000)
        #expect(apps.ok)
        guard case .array(let appValues) = apps.payload["apps"] else {
            Issue.record("apps payload missing")
            return
        }
        #expect(!appValues.isEmpty)
        if case .object(let app) = appValues[0] {
            #expect(app["pid"]?.int != nil)
            #expect(app["name"]?.string != nil)
            #expect(app["bundle_id"]?.string != nil)
            #expect(app["is_active"]?.bool != nil)
            #expect(app["is_hidden"]?.bool != nil)
        } else {
            Issue.record("app is not an object")
        }

        let capture = CommandRegistry.run(
            command: "screen.capture",
            params: ["format": .string("jpeg"), "max_width": .int(64), "max_height": .int(64)],
            timeoutMS: 20_000
        )
        if ScreenRecordingPermission.isGranted() {
            #expect(capture.ok)
            let bytes = capture.payload["byte_size"]?.int ?? Int.max
            #expect(bytes > 0)
            #expect(bytes <= ImageBudgetEncoder.maxBinaryBytes)
            #expect(capture.payload["mime_type"] == .string("image/jpeg"))
            #expect(capture.payload["logical_bounds"]?.object != nil)
            #expect(capture.payload["scale_factor"] != nil)
            #expect(capture.payload["image_to_logical_scale"] != nil)
        } else {
            #expect(capture.error == "permission_denied: screen_recording")
        }
    }
}
