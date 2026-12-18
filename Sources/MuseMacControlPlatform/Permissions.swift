import ApplicationServices
import CoreGraphics
import Foundation

public enum AutomationPermissionState: String, Sendable, Equatable {
    case granted
    case missing
    case unknown
}

public enum AutomationPermission {
    /// Does not prompt. `askUserIfNeeded` is false.
    /// Not-yet-determined (`errAEEventWouldRequireUserConsent`) is `unknown`: the system has no stored choice.
    /// The target is System Events (`com.apple.systemevents`). A target that is not running can also come back `unknown`.
    public static func state() -> AutomationPermissionState {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        let status = AEDeterminePermissionToAutomateTarget(
            target.aeDesc,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
        if status == noErr { return .granted }
        if status == OSStatus(errAEEventNotPermitted) { return .missing }
        if status == OSStatus(errAEEventWouldRequireUserConsent) { return .unknown }
        return .unknown
    }
}

public struct PermissionSnapshot: Sendable, Equatable {
    public var screenRecording: Bool
    public var accessibility: Bool
    public var automation: AutomationPermissionState

    public init(screenRecording: Bool, accessibility: Bool, automation: AutomationPermissionState) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.automation = automation
    }
}

public func currentPermissions() -> PermissionSnapshot {
    PermissionSnapshot(
        screenRecording: ScreenRecordingPermission.isGranted(),
        accessibility: AccessibilityPermission.isGranted(),
        automation: AutomationPermission.state()
    )
}

public enum ScreenRecordingPermission {
    /// Does not prompt. `CGRequestScreenCaptureAccess` is intentionally not called.
    public static func isGranted() -> Bool {
        CGPreflightScreenCaptureAccess()
    }
}

public enum AccessibilityPermission {
    /// Does not prompt. Trusted-with-options is intentionally not called.
    public static func isGranted() -> Bool {
        AXIsProcessTrusted()
    }
}
