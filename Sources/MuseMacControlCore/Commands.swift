import Foundation
import MuseProtocol

public let museMacControlVersion = museProtocolVersion
public let maxCommandOutputBytes = 98_304

public struct CommandResult: Sendable, Equatable {
    public var ok: Bool
    public var payload: [String: JSONValue]
    public var error: String?

    public init(ok: Bool, payload: [String: JSONValue], error: String?) {
        self.ok = ok
        self.payload = payload
        self.error = error
    }

    public static func success(_ payload: [String: JSONValue]) -> CommandResult {
        CommandResult(ok: true, payload: payload, error: nil)
    }

    public static func failure(_ message: String) -> CommandResult {
        CommandResult(ok: false, payload: [:], error: message)
    }

    public func jsonObject() -> [String: JSONValue] {
        if ok {
            return ["ok": .bool(true), "payload": .object(payload)]
        }
        return ["ok": .bool(false), "error": .string(error ?? "command failed")]
    }
}

public enum CommandRegistry {
    public static var capabilityCount: Int { specs().count }

    public static func specs() -> [String: JSONValue] {
        var commands: [String: JSONValue] = [
            "system.run": .object([
                "description": .string(
                    "Run /bin/bash directly on this Mac as the signed-in user, with macOS tools and Homebrew. Return stdout, stderr and exit code. Output over 96 KiB per stream is truncated."
                ),
                "required": .object([
                    "command": .object([
                        "type": .string("string"),
                        "description": .string("Shell command line to run."),
                    ]),
                ]),
                "optional": .object([
                    "as_admin": field("boolean", "Propose one command for local review and macOS authentication in the GUI. No cwd, scripts with line breaks, passwords or interactive shells. Default false."),
                    "cwd": .object([
                        "type": .string("string"),
                        "description": .string("Working directory. Default: the current user's home."),
                    ]),
                    "timeout_ms": .object([
                        "type": .string("integer"),
                        "description": .string("Kill the command after this long. Default 120000, max 600000."),
                    ]),
                ]),
                "timeout_ms": .int(605_000),
            ]),
            "device.health": .object([
                "description": .string("Device status: uptime, load, CPU, memory, disk, and software version."),
                "required": .object([:]),
                "optional": .object([:]),
            ]),
            "device.guide": DeviceGuide.spec(),
        ]
        for (name, spec) in platformCommandSpecs() {
            commands[name] = spec
        }
        for (name, spec) in messagingCommandSpecs() {
            commands[name] = spec
        }
        return commands
    }

    public static func run(
        command: String,
        params: [String: JSONValue],
        timeoutMS: Int?,
        chatSession: LinkSession? = nil
    ) -> CommandResult {
        runTimed(command: command, params: params, timeoutMS: timeoutMS, chatSession: chatSession).result
    }

    public static func runTimed(
        command: String,
        params: [String: JSONValue],
        timeoutMS: Int?,
        chatSession: LinkSession? = nil
    ) -> (result: CommandResult, telemetry: TelemetryEntry) {
        let started = CommandTelemetry.shared.begin()
        let result: CommandResult
        if KillSwitch.shared.isActive() {
            result = .failure(killSwitchError)
        } else if LocalAdminReview.shared.isBusy {
            result = .failure("admin_review_pending: wait for the local user")
        } else {
            result = OutboundBudget.enforce(
                execute(command: command, params: params, timeoutMS: timeoutMS, chatSession: chatSession)
            )
        }
        let telemetry = CommandTelemetry.shared.finish(command: command, ok: result.ok, started: started)
        return (result, telemetry)
    }

    /// Runs one command without recording telemetry or applying the outer invoke budget.
    static func execute(
        command: String,
        params: [String: JSONValue],
        timeoutMS: Int?,
        chatSession: LinkSession?
    ) -> CommandResult {
        if command == "action.batch" {
            return ActionBatch.run(params: params, timeoutMS: timeoutMS)
        }
        if let result = runPlatformCommand(
            command: command,
            params: params,
            timeoutMS: timeoutMS,
            chatSession: chatSession
        ) {
            return result
        }
        if let result = runMessagingCommand(command: command, params: params, chatSession: chatSession) {
            return result
        }
        switch command {
        case "system.run":
            return systemRun(params: params, timeoutMS: timeoutMS)
        case "device.health":
            return .success(deviceHealth())
        case "device.guide":
            return .success(DeviceGuide.payload())
        default:
            return .failure("unsupported command: \(command)")
        }
    }
}

public func macDeviceDescription(
    nodeID: String,
    displayName: String,
    version: String = museMacControlVersion
) -> DeviceDescription {
    DeviceDescription(
        nodeID: nodeID,
        displayName: displayName,
        version: version,
        platform: "macos",
        deviceFamily: "mac",
        modelID: hardwareModel(),
        isWakeupSupported: false,
        commandsV2: CommandRegistry.specs()
    )
}
