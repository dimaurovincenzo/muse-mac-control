import Foundation
import Testing
@testable import MuseMacControlPlatform

struct WindowAppListTests {
    @Test func liveWindowListHasStructuredFields() {
        let windows = WindowList.current()
        #expect(!windows.isEmpty)
        let titled = windows.filter { !$0.title.isEmpty }.count
        let recording = ScreenRecordingPermission.isGranted()
        print("window.list count=\(windows.count) titled=\(titled) screenRecording=\(recording)")
        for window in windows {
            #expect(window.windowID > 0)
            #expect(window.pid >= 0)
            #expect(window.bounds.width >= 0)
            #expect(window.bounds.height >= 0)
            #expect(window.isOnScreen)
        }
        #expect(WindowList.current(appName: "missing-application-name-xyz").isEmpty)
    }

    @Test func liveAppListHasStructuredFields() throws {
        let apps = try MainThread.call { AppControl.list() }
        #expect(!apps.isEmpty)
        #expect(apps.contains { $0.pid > 0 && !$0.name.isEmpty })
        let finder = try MainThread.call {
            try AppControl.resolve(bundleID: "com.apple.finder", name: nil, path: nil)
        }
        #expect(finder.lastPathComponent == "Finder.app")
    }
}
