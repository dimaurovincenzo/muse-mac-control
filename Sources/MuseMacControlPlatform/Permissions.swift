import ApplicationServices
import CoreGraphics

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
